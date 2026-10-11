import AVFoundation
import AppKit
import CoreAudio
import CoreMedia
import Observation
import os

nonisolated struct AudioInputDevice: Identifiable, Hashable, Sendable {
    /// CoreAudio device UID (stable across launches; equals `AVCaptureDevice.uniqueID`).
    var id: String
    var name: String
    var isDefault: Bool
}

/// Owns the microphone.
///
/// Capture runs on an `AVCaptureSession`, which copes with Bluetooth headsets switching into
/// headset mode (format and route change) on its own. An `AVAudioEngine` input tap doesn't: it
/// stops on every such change, and re-tapping it with a stale format throws an exception that
/// kills the app. Starting a session can block for hundreds of ms (AirPods switching profiles), so
/// `start()`/`stop()` return at once and the work happens on a serial queue; `isRunningReal`
/// turns true once audio is actually arriving.
///
/// Speech recognition hooks in through `bufferConsumer`, which receives every captured buffer on
/// the capture queue (Float32, the device's own rate and channel count; STT sessions convert).
/// When mic permission is missing, `start()` is a no-op and AppState simulates a level.
@Observable
final class MicMonitor {
    static let shared = MicMonitor()

    /// Input devices currently connected (kept up to date as devices come and go).
    private(set) var devices: [AudioInputDevice] = []
    /// The device to listen through; nil means the system default. Persisted.
    /// Changing it while running switches devices live.
    var selectedDeviceUID: String? {
        didSet {
            guard oldValue != selectedDeviceUID else { return }
            UserDefaults.standard.set(selectedDeviceUID, forKey: Self.deviceKey)
            if wantsRunning { restart() }
        }
    }
    /// With Bluetooth headphones as the default mic, listen through the Mac's built-in mic instead.
    /// Opening a headset's mic switches it to low-quality "headset" mode, and switching back after the
    /// mic closes makes the first second of the spoken reply quiet. Persisted, on by default.
    var preferBuiltInWithBluetooth: Bool = UserDefaults.standard.object(forKey: "audio.preferBuiltIn") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(preferBuiltInWithBluetooth, forKey: "audio.preferBuiltIn")
            if wantsRunning { restart() }
        }
    }
    /// Receives every captured buffer on the capture queue while running (speech recognition hooks in here).
    /// Thread-safe: may be set from any thread.
    nonisolated var bufferConsumer: (@Sendable (AVAudioPCMBuffer) -> Void)? {
        get { capture.consumer.withLock { $0 } }
        set { capture.consumer.withLock { $0 = newValue } }
    }

    /// True while the real microphone is capturing.
    private(set) var isRunningReal = false

    @ObservationIgnored private nonisolated let capture = MicCapture()
    @ObservationIgnored private var wantsRunning = false
    @ObservationIgnored private var request = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var recoverRequest = 0
    @ObservationIgnored private var recentRecoveries: [TimeInterval] = []

    private static let deviceKey = "audio.inputDeviceUID"

    init() {
        selectedDeviceUID = UserDefaults.standard.string(forKey: Self.deviceKey)
        devices = CoreAudioDevices.inputDevices()
        CoreAudioDevices.observeChanges {
            MainActor.assumeIsolated { MicMonitor.shared.devicesChanged() }
        }
        capture.onFirstAudio = {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if MicMonitor.shared.wantsRunning { MicMonitor.shared.isRunningReal = true }
                }
            }
        }
        capture.onLevel = { level, generation in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard MicMonitor.shared.capture.generation.withLock({ $0 }) == generation else { return }
                    let app = AppState.shared
                    let next = app.micLevel * 0.6 + level * 0.4
                    if abs(next - app.micLevel) > 0.01 { app.micLevel = next }
                }
            }
        }
    }

    /// Re-reads the device list now (normally kept fresh by CoreAudio listeners).
    func refreshDevices() {
        devices = CoreAudioDevices.inputDevices()
    }

    func start() {
        guard !wantsRunning, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        wantsRunning = true
        observeSessionIfNeeded()
        launch()
    }

    func stop() {
        guard wantsRunning else { return }
        wantsRunning = false
        request += 1
        isRunningReal = false
        let capture = self.capture
        capture.generation.withLock { $0 += 1 }
        capture.queue.async { capture.stop() }
        AppState.shared.micLevel = 0
    }

    nonisolated static func log(_ s: String) {
        FileHandle.standardError.write(Data("mic: \(s)\n".utf8))
    }

    // MARK: Private

    private func launch() {
        request += 1
        let id = request
        let preferred = selectedDeviceUID ?? (preferBuiltInWithBluetooth ? MicCapture.builtInInsteadOfBluetooth() : nil)
        let capture = self.capture
        capture.queue.async {
            let ok = capture.start(preferredUID: preferred)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { MicMonitor.shared.started(ok, request: id) }
            }
        }
    }

    private func started(_ ok: Bool, request id: Int) {
        Self.log("started ok=\(ok)")
        guard id == request else { return }  // a stop/restart came in meanwhile; it's queued after us
        if !ok {
            isRunningReal = false
            wantsRunning = false
        }
    }

    private func restart() {
        guard wantsRunning else { return }
        isRunningReal = false
        capture.generation.withLock { $0 += 1 }
        launch()
    }

    private func observeSessionIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // A session stops on runtime errors (device vanished, media services reset). Recover gently.
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: nil, queue: .main) { note in
            let source = note.object as AnyObject?
            let message = (note.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription ?? "unknown"
            MainActor.assumeIsolated {
                guard let source, source === MicMonitor.shared.capture.session else { return }
                MicMonitor.log("session error: \(message)")
                MicMonitor.shared.recoverSoon()
            }
        })
    }

    private func devicesChanged() {
        devices = CoreAudioDevices.inputDevices()
        guard wantsRunning else { return }
        // Follow the default when no device is pinned; fall back when the pinned one vanished.
        // Only switch when the device we should use actually differs from the one in use.
        let desired = (selectedDeviceUID.flatMap { uid in devices.first { $0.id == uid } }?.id)
            ?? (preferBuiltInWithBluetooth ? MicCapture.builtInInsteadOfBluetooth() : nil)
            ?? devices.first(where: \.isDefault)?.id
        if let desired, desired != capture.activeUID.withLock({ $0 }) {
            recoverSoon()
        }
    }

    /// Coalesces bursts of notifications, and allows at most 4 restarts per 5 s.
    private func recoverSoon() {
        guard wantsRunning else { return }
        recoverRequest += 1
        let id = recoverRequest
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            MainActor.assumeIsolated {
                let monitor = MicMonitor.shared
                guard id == monitor.recoverRequest, monitor.wantsRunning else { return }
                let now = ProcessInfo.processInfo.systemUptime
                monitor.recentRecoveries.removeAll { now - $0 > 5 }
                guard monitor.recentRecoveries.count < 4 else {
                    MicMonitor.log("too many changes; waiting")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        MainActor.assumeIsolated { MicMonitor.shared.recoverSoon() }
                    }
                    return
                }
                monitor.recentRecoveries.append(now)
                monitor.restart()
            }
        }
    }
}

/// The capture session. Every method except the locks runs on `queue`.
nonisolated final class MicCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "app.heydecent.mic", qos: .userInteractive)
    private let bufferQueue = DispatchQueue(label: "app.heydecent.mic.buffers", qos: .userInteractive)
    private let sessionLock = OSAllocatedUnfairLock<AVCaptureSession?>(initialState: nil)
    /// The running session (replaced on every start).
    var session: AVCaptureSession? { sessionLock.withLock { $0 } }
    let consumer = OSAllocatedUnfairLock<(@Sendable (AVAudioPCMBuffer) -> Void)?>(initialState: nil)
    /// Bumped on every start/stop so late level updates from an old session are dropped.
    let generation = OSAllocatedUnfairLock(initialState: 0)
    /// UID of the device being captured.
    let activeUID = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let sawAudio = OSAllocatedUnfairLock(initialState: false)
    private let levelClock = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)

    var onFirstAudio: (@Sendable () -> Void)?
    var onLevel: (@Sendable (CGFloat, Int) -> Void)?

    /// The built-in mic's UID when the default input is a Bluetooth device, else nil.
    static func builtInInsteadOfBluetooth() -> String? {
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
        guard let def = AVCaptureDevice.default(for: .audio),
              def.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBluetooth)
                || def.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBluetoothLE),
              let builtIn = devices.first(where: { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) })
        else { return nil }
        return builtIn.uniqueID
    }

    /// Starts capture through the preferred device (nil = system default), falling back to the default.
    func start(preferredUID: String?) -> Bool {
        stop()
        let device = preferredUID.flatMap { uid in AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
        ).devices.first { $0.uniqueID == uid } } ?? AVCaptureDevice.default(for: .audio)
        guard let device else {
            MicMonitor.log("no microphone")
            return false
        }
        let session = AVCaptureSession()
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { return false }
            session.addInput(input)
        } catch {
            MicMonitor.log("can't open \(device.localizedName): \(error.localizedDescription)")
            return false
        }
        let output = AVCaptureAudioDataOutput()
        // Float32, non-interleaved, at the device's own rate: maps 1:1 onto AVAudioPCMBuffer.
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: true,
            AVLinearPCMIsBigEndianKey: false,
        ]
        output.setSampleBufferDelegate(self, queue: bufferQueue)
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)

        sawAudio.withLock { $0 = false }
        activeUID.withLock { $0 = device.uniqueID }
        sessionLock.withLock { $0 = session }
        session.startRunning()   // blocks until running (or failed)
        MicMonitor.log("capturing from \(device.localizedName), running=\(session.isRunning)")
        return session.isRunning
    }

    func stop() {
        let old = sessionLock.withLock { s -> AVCaptureSession? in
            let old = s
            s = nil
            return old
        }
        old?.stopRunning()
        activeUID.withLock { $0 = nil }
    }

    // MARK: AVCaptureAudioDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = Self.pcmBuffer(from: sampleBuffer) else { return }
        if sawAudio.withLock({ let was = $0; $0 = true; return !was }) {
            MicMonitor.log("audio flowing (\(Int(buffer.format.sampleRate)) Hz, \(buffer.format.channelCount) ch)")
            onFirstAudio?()
        }
        consumer.withLock { $0 }?(buffer)

        // Level for the meters, ~30 times a second.
        let now = ProcessInfo.processInfo.systemUptime
        guard levelClock.withLock({ let due = now - $0 > 0.033; if due { $0 = now }; return due }),
              let data = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        let rms = sqrt(sum / Float(max(n, 1)))
        let level = CGFloat(min(1, max(0, (20 * log10(max(rms, 0.000_01)) + 50) / 40)))
        onLevel?(level, generation.withLock { $0 })
    }

    /// Copies a captured sample buffer into an AVAudioPCMBuffer in its own format.
    private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
