import AppKit
import AVFoundation

/// Watches modifier keys for the push-to-talk chord (⌃⌥), the ⌃ double-tap,
/// and shortcut recording. Local monitors work while the app is active; global
/// monitors start delivering once Accessibility access is granted.
final class InputMonitor {
    static let shared = InputMonitor()

    private var localFlags: Any?
    private var globalFlags: Any?
    private var localKeys: Any?
    private var globalKeys: Any?

    private var chordDown = false
    private var lastControlDown: TimeInterval = 0
    private var lastControlUp: TimeInterval = 0
    private var controlTapCount = 0
    private var keyPressedSinceControl = false
    private var recordedFlags: NSEvent.ModifierFlags = []
    private var previousFlags: NSEvent.ModifierFlags = []

    func start() {
        localFlags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            MainActor.assumeIsolated { InputMonitor.shared.handle(event) }
            return event
        }
        globalFlags = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
            MainActor.assumeIsolated { InputMonitor.shared.handle(event) }
        }
        localKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { InputMonitor.shared.keyPressedSinceControl = true }
            return event
        }
        globalKeys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { _ in
            MainActor.assumeIsolated { InputMonitor.shared.keyPressedSinceControl = true }
        }
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .command, .shift, .function])
        let app = AppState.shared
        app.heldControl = flags.contains(.control)
        app.heldOption = flags.contains(.option)

        if let recording = app.recordingShortcut {
            if flags.isEmpty {
                if !recordedFlags.isEmpty {
                    app.shortcutLabels[recording] = Self.labels(for: recordedFlags)
                    app.recordingShortcut = nil
                    recordedFlags = []
                }
            } else {
                recordedFlags.formUnion(flags)
            }
            return
        }

        // Push to talk: exactly control + option.
        let chord = flags == [.control, .option]
        if chord, !chordDown {
            chordDown = true
            controlTapCount = 0
            app.pushToTalkBegan()
        } else if !chord, chordDown, !flags.contains(.control) || !flags.contains(.option) {
            chordDown = false
            app.pushToTalkEnded()
        }

        // Double-tap control alone (only counts presses that start from no modifiers).
        let now = ProcessInfo.processInfo.systemUptime
        defer { previousFlags = flags }
        if flags == [.control], !previousFlags.isEmpty {
            lastControlDown = 0
            controlTapCount = 0
        } else if flags == [.control] {
            lastControlDown = now
            keyPressedSinceControl = false
        } else if flags.isEmpty, previousFlags == [.control], lastControlDown > lastControlUp, !chordDown {
            if now - lastControlDown < 0.3, !keyPressedSinceControl {
                if controlTapCount == 1, now - lastControlUp < 0.4 {
                    controlTapCount = 0
                    app.controlDoubleTapped()
                } else {
                    controlTapCount = 1
                }
            } else {
                controlTapCount = 0
            }
            lastControlUp = now
        } else if !flags.isEmpty, flags != [.control] {
            controlTapCount = 0
        }
    }

    private static func labels(for flags: NSEvent.ModifierFlags) -> [String] {
        var out: [String] = []
        if flags.contains(.control) { out.append("⌃ control") }
        if flags.contains(.option) { out.append("⌥ option") }
        if flags.contains(.shift) { out.append("⇧ shift") }
        if flags.contains(.command) { out.append("⌘ command") }
        if flags.contains(.function) { out.append("fn") }
        return out
    }
}

/// Reads the real microphone level when permission exists; otherwise AppState
/// simulates a level so the meters still animate.
final class MicMonitor {
    static let shared = MicMonitor()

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
