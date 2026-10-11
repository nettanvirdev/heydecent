import AVFoundation
import AppKit
import AudioToolbox
import CoreAudio
import Observation
import os

/// Reads the real microphone level when permission exists; otherwise AppState
/// simulates a level so the meters still animate.
nonisolated struct AudioInputDevice: Identifiable, Hashable, Sendable {
    /// CoreAudio device UID (stable across launches).
    var id: String
    var name: String
    var isDefault: Bool
}

/// Owns the microphone.
///
/// One `AVAudioEngine` is kept for the app's lifetime so `start()` is cheap (the user is about to
/// talk); only the tap and the engine's running state change per turn. Starting an input engine can
/// block for hundreds of ms (e.g. AirPods switching profiles), so `start()`/`stop()` return at once
/// and the engine work happens on a serial queue; `isRunningReal` turns true when capture is live.
///
/// Speech recognition hooks in through `bufferConsumer`, which receives every captured buffer on
/// the audio thread (in the device's native format; STT sessions convert).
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
    /// Receives every captured buffer on the audio thread while running (speech recognition hooks in here).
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
    @ObservationIgnored private var configObserver: NSObjectProtocol?

    private static let deviceKey = "audio.inputDeviceUID"

    init() {
        selectedDeviceUID = UserDefaults.standard.string(forKey: Self.deviceKey)
        devices = CoreAudioDevices.inputDevices()
        CoreAudioDevices.observeChanges {
            MainActor.assumeIsolated { MicMonitor.shared.devicesChanged() }
        }
    }

    /// Re-reads the device list now (normally kept fresh by CoreAudio listeners).
    func refreshDevices() {
        devices = CoreAudioDevices.inputDevices()
    }

    func start() {
        guard !wantsRunning, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        wantsRunning = true
        request += 1
        let id = request
        if configObserver == nil {
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: capture.engine, queue: .main
            ) { _ in
                MainActor.assumeIsolated { MicMonitor.shared.configurationChanged() }
            }
        }
        let preferred = selectedDeviceUID
        let capture = self.capture
        capture.queue.async {
            let ok = capture.start(preferredUID: preferred)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { MicMonitor.shared.started(ok, request: id) }
            }
        }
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

    // MARK: Private

    private func started(_ ok: Bool, request id: Int) {
        guard id == request else { return }  // a stop/restart came in meanwhile; it's queued after us
        isRunningReal = ok
        if !ok { wantsRunning = false }
    }

    private func restart() {
        guard wantsRunning else { return }
        stop()
        start()
    }

    private func devicesChanged() {
        devices = CoreAudioDevices.inputDevices()
        guard wantsRunning else { return }
        // Follow the default when no device is pinned; fall back when the pinned one vanished.
        let desired: AudioDeviceID? = {
            if let uid = selectedDeviceUID, let id = CoreAudioDevices.deviceID(forUID: uid) { return id }
            return CoreAudioDevices.defaultInputDeviceID()
        }()
        if desired != capture.appliedDevice.withLock({ $0 }) { restart() }
    }

    private func configurationChanged() {
        // The engine stops itself on a configuration change (sample rate, route…). Re-tap.
        guard wantsRunning else { return }
        capture.appliedDevice.withLock { $0 = nil }
        restart()
    }
}

/// The capture engine. Every method except the locks runs on `queue`.
nonisolated final class MicCapture: @unchecked Sendable {
    let queue = DispatchQueue(label: "app.heydecent.mic", qos: .userInteractive)
    let engine = AVAudioEngine()
    let consumer = OSAllocatedUnfairLock<(@Sendable (AVAudioPCMBuffer) -> Void)?>(initialState: nil)
    /// Bumped on every start/stop so late level updates from an old tap are dropped.
    let generation = OSAllocatedUnfairLock(initialState: 0)
    let appliedDevice = OSAllocatedUnfairLock<AudioDeviceID?>(initialState: nil)
    private var tapped = false

    /// Starts capture through the preferred device, falling back to the system default.
    func start(preferredUID: String?) -> Bool {
        if run(preferredUID: preferredUID) { return true }
        return preferredUID != nil && run(preferredUID: nil)
    }

    func stop() {
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        engine.stop()
    }

    private func run(preferredUID: String?) -> Bool {
        stop()
        let input = engine.inputNode
        let wanted: AudioDeviceID? = {
            if let uid = preferredUID { return CoreAudioDevices.deviceID(forUID: uid) }
            return CoreAudioDevices.defaultInputDeviceID()
        }()
        if preferredUID != nil, wanted == nil { return false }
        if let wanted, wanted != appliedDevice.withLock({ $0 }) {
            let status: OSStatus = input.withAudioUnit { unit in
                guard let au = copy unit else { return kAudioUnitErr_Uninitialized }
                var id = wanted
                return AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                            &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            }
            guard status == noErr else { return false }
            appliedDevice.withLock { $0 = wanted }
        }

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        let gen = generation.withLock { $0 += 1; return $0 }
        // Deprecated in macOS 27 in favor of an error-reporting variant whose Swift refinement isn't
        // usable in this SDK yet; this one still works.
        input.installTap(onBus: 0, bufferSize: 1024, format: format,
                         block: Self.makeTap(consumer: consumer, generation: generation, expected: gen))
        tapped = true
        do {
            engine.prepare()
            try engine.start()
            return true
        } catch {
            stop()
            appliedDevice.withLock { $0 = nil }
            return false
        }
    }

    private static func makeTap(
        consumer: OSAllocatedUnfairLock<(@Sendable (AVAudioPCMBuffer) -> Void)?>,
        generation: OSAllocatedUnfairLock<Int>,
        expected: Int
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            consumer.withLock { $0 }?(buffer)
            guard let data = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += data[i] * data[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            let level = CGFloat(min(1, max(0, (20 * log10(max(rms, 0.000_01)) + 50) / 40)))
            DispatchQueue.main.async {
                guard generation.withLock({ $0 }) == expected else { return }
                MainActor.assumeIsolated {
                    let app = AppState.shared
                    let next = app.micLevel * 0.6 + level * 0.4
                    if abs(next - app.micLevel) > 0.01 { app.micLevel = next }
                }
            }
        }
    }
}
