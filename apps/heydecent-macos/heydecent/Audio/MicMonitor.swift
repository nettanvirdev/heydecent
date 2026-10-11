import AVFoundation
import AppKit

/// Reads the real microphone level when permission exists; otherwise AppState
/// simulates a level so the meters still animate.
nonisolated struct AudioInputDevice: Identifiable, Hashable, Sendable {
    /// CoreAudio device UID (stable across launches).
    var id: String
    var name: String
    var isDefault: Bool
}

final class MicMonitor {
    static let shared = MicMonitor()

    /// Input devices currently connected (kept up to date as devices come and go).
    private(set) var devices: [AudioInputDevice] = []
    /// The device to listen through; nil means the system default. Persisted.
    var selectedDeviceUID: String?
    /// Receives every captured buffer on the audio thread while running (speech recognition hooks in here).
    var bufferConsumer: (@Sendable (AVAudioPCMBuffer) -> Void)?

    private let engine = AVAudioEngine()
    private(set) var isRunningReal = false

    func start() {
        guard !isRunningReal, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let data = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += data[i] * data[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            let level = CGFloat(min(1, max(0, (20 * log10(max(rms, 0.000_01)) + 50) / 40)))
            DispatchQueue.main.async {
                let app = AppState.shared
                let next = app.micLevel * 0.6 + level * 0.4
                if abs(next - app.micLevel) > 0.01 { app.micLevel = next }
            }
        }
        do {
            try engine.start()
            isRunningReal = true
        } catch {
            input.removeTap(onBus: 0)
        }
    }

    func stop() {
        guard isRunningReal else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunningReal = false
        AppState.shared.micLevel = 0
    }
}
