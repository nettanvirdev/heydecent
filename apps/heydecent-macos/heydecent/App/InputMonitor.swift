import AppKit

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
            MainActor.assumeIsolated { InputMonitor.shared.keyDown(event) }
            return event
        }
        globalKeys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { InputMonitor.shared.keyDown(event) }
        }
    }

    private func keyDown(_ event: NSEvent) {
        keyPressedSinceControl = true
        // Esc stops Decent while it's clicking and typing (but not its own key presses).
        let control = ComputerControl.shared
        if event.keyCode == 53, control.isActing, !control.postingKeys { control.stopByUser() }
    }

    // Dictation chord state.
    private var dictateDown = false
    private var dictateDownAt: TimeInterval = 0
    private var lastDictateTapUp: TimeInterval = 0
    private var dictateConsumed = false

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .command, .shift, .function])
        let app = AppState.shared
        app.heldControl = flags.contains(.control)
        app.heldOption = flags.contains(.option)

        if let recording = app.recordingShortcut {
            if flags.isEmpty {
                if !recordedFlags.isEmpty {
                    var labels = Self.labels(for: recordedFlags)
                    // Text mode is a double tap of one key; hands-free is the dictation chord twice.
                    if recording == .textMode { labels = Array(labels.prefix(1)) + Array(labels.prefix(1)) }
                    if recording == .handsFree { labels = labels + labels }
                    app.shortcutLabels[recording] = labels
                    app.recordingShortcut = nil
                    recordedFlags = []
                }
            } else {
                recordedFlags.formUnion(flags)
            }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        defer { previousFlags = flags }

        // Push to talk: exactly the configured chord.
        let talkChord = app.shortcutFlags(.pushToTalk)
        let chord = !talkChord.isEmpty && flags == talkChord
        if chord, !chordDown {
            chordDown = true
            controlTapCount = 0
            app.pushToTalkBegan()
        } else if !chord, chordDown, !flags.isSuperset(of: talkChord) {
            chordDown = false
            app.pushToTalkEnded()
        }

        handleDictation(flags: flags, now: now)

        // Double-tap of the text-mode key alone (only counts presses that start from no modifiers).
        let tapKey = app.shortcutFlags(.textMode)
        guard tapKey.rawValue != 0 else { return }
        if flags == tapKey, !previousFlags.isEmpty {
            lastControlDown = 0
            controlTapCount = 0
        } else if flags == tapKey {
            lastControlDown = now
            keyPressedSinceControl = false
        } else if flags.isEmpty, previousFlags == tapKey, lastControlDown > lastControlUp, !chordDown {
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
        } else if !flags.isEmpty, flags != tapKey {
            controlTapCount = 0
        }
    }

    /// Hold the dictation chord to dictate; tap it twice quickly for hands-free, tap again to stop.
    private func handleDictation(flags: NSEvent.ModifierFlags, now: TimeInterval) {
        let app = AppState.shared
        let dictateChord = app.shortcutFlags(.dictate)
        guard !dictateChord.isEmpty, dictateChord != app.shortcutFlags(.pushToTalk) else { return }
        let down = flags == dictateChord
        if down, !dictateDown {
            dictateDown = true
            dictateDownAt = now
            dictateConsumed = false
            if app.handsFreeDictation {
                // Tap while hands-free: stop and type it out.
                dictateConsumed = true
                app.dictationEnded(insert: true)
            } else if !chordDown {
                app.dictationBegan()
            }
        } else if !down, dictateDown, !flags.isSuperset(of: dictateChord) {
            dictateDown = false
            guard !dictateConsumed else { return }
            let held = now - dictateDownAt
            if held < 0.3 {
                // A tap: discard what little was heard; two taps start hands-free.
                app.dictationEnded(insert: false)
                if now - lastDictateTapUp < 0.45 {
                    lastDictateTapUp = 0
                    app.dictationBegan(handsFree: true)
                } else {
                    lastDictateTapUp = now
                }
            } else {
                app.dictationEnded(insert: true)
            }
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
