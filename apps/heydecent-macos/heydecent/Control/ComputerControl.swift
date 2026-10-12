import AppKit
import ApplicationServices
import Carbon.HIToolbox

// Decent using the Mac for the user: click, type, press keys, scroll, open apps. The main brain
// calls these as tools inside an answer; every action returns a fresh screenshot and the front
// window's controls, so it can check each step worked before the next one.

/// How freely Decent may act.
enum ControlMode: String, CaseIterable, Identifiable {
    case off, ask, auto
    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .ask: "Ask first"
        case .auto: "Automatic"
        }
    }

    var detail: String {
        switch self {
        case .off: "Only shows and tells"
        case .ask: "Asks before it acts"
        case .auto: "Asks only for risky steps"
        }
    }

    var symbol: String {
        switch self {
        case .off: "hand.raised.slash.fill"
        case .ask: "questionmark.bubble.fill"
        case .auto: "cursorarrow.click.2"
        }
    }
}

/// The Control settings (Settings → Control).
enum ControlSettings {
    private static let defaults = UserDefaults.standard

    static var mode: ControlMode {
        get { defaults.string(forKey: "control.mode").flatMap(ControlMode.init) ?? .auto }
        set { defaults.set(newValue.rawValue, forKey: "control.mode") }
    }

    /// The user's own rules for using their Mac, added to the built-in ones.
    static var instructions: String {
        get { defaults.string(forKey: "control.instructions") ?? "" }
        set { defaults.set(newValue, forKey: "control.instructions") }
    }

    /// Most actions in one answer.
    static var maxSteps: Int {
        get { (defaults.object(forKey: "control.maxSteps") as? Int) ?? 12 }
        set { defaults.set(newValue, forKey: "control.maxSteps") }
    }

    static let stepRange: ClosedRange<Int> = 3...25

    /// Allowed to move the real pointer for a click it can't do through Accessibility (it's put back after).
    static var moveMouse: Bool {
        get { (defaults.object(forKey: "control.moveMouse") as? Bool) ?? true }
        set { defaults.set(newValue, forKey: "control.moveMouse") }
    }
}

@MainActor
final class ComputerControl {
    static let shared = ComputerControl()

    /// Marks the built-in Mac tools among the request's tools.
    nonisolated static let serverID = UUID(uuidString: "6D61632D-0000-4000-8000-000000000001")!

    /// The screenshot the brain is looking at right now (the turn's, then each action's).
    private(set) var shot: Screenshot?
    /// The controls from the latest look, by the id the brain sees.
    private var elements: [Int: (element: AXUIElement, frame: CGRect)] = [:]
    private var steps = 0
    /// What was done this turn, one line per action, saved with the answer so later turns know it happened.
    private(set) var log: [String] = []
    /// Something the brain asked to do that needs the user's yes, and when.
    private var pending: (what: String, at: Date)?
    /// The user said yes to the pending request: this turn may do it.
    private(set) var approvedThisTurn = false
    private(set) var approvedWhat: String?
    /// Acting right now (Esc stops it).
    private(set) var isActing = false
    /// Our own key presses, which the Esc watcher ignores.
    var postingKeys = false
    private var stoppedByUser = false

    // MARK: Turn

    /// Whether this turn gets the Mac tools: allowed, with Accessibility, and a screen to check results on.
    var available: Bool {
        ControlSettings.mode != .off && AXIsProcessTrusted() && ScreenCapture.hasPermission
    }

    var tools: [AgentTool] { available ? Self.toolList : [] }

    /// Mac info, apps, files and converting: no Accessibility or screen needed, so they're on unless Control is off.
    var basicTools: [AgentTool] { ControlSettings.mode != .off ? MacBasics.toolList : [] }

    func beginTurn(userText: String, shot: Screenshot?) {
        self.shot = shot
        elements = [:]
        steps = 0
        log = []
        stoppedByUser = false
        if let p = pending, Date().timeIntervalSince(p.at) < 180, Self.isYes(userText) || Self.isDirectCommand(userText) {
            approvedThisTurn = true
            approvedWhat = p.what
        } else if Self.isDirectCommand(userText) {
            // "Send it." is already the OK; asking again is just friction.
            approvedThisTurn = true
            approvedWhat = nil
        } else {
            approvedThisTurn = false
            approvedWhat = nil
        }
        pending = nil
    }

    /// For the turn's context: what the user said yes to, their Shortcuts, and which music apps are open.
    var turnContext: String {
        var lines: [String] = []
        if let approval = contextLine { lines.append(approval) }
        let shortcuts = UserShortcuts.shared.names
        if !shortcuts.isEmpty {
            lines.append("The user's Shortcuts (mac__shortcut runs them): \(shortcuts.prefix(40).joined(separator: ", ")).")
        }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.localizedName))
        let music = ["Spotify", "Music"].filter(running.contains)
        if !music.isEmpty { lines.append("Open music apps (mac__media works in the background): \(music.joined(separator: ", ")).") }
        UserShortcuts.shared.refreshIfStale()
        return lines.joined(separator: "\n")
    }

    /// What the user just said yes to.
    var contextLine: String? {
        guard approvedThisTurn else { return nil }
        if let what = approvedWhat, !what.isEmpty {
            return "You asked to \(what) and the user said yes: go ahead and do it now (set irreversible where it applies)."
        }
        return "The user said yes to what you asked: go ahead and do it now."
    }

    /// The user pressed Esc while Decent was acting.
    func stopByUser() {
        guard isActing else { return }
        stoppedByUser = true
        Brain.shared.cancelTurn()
        CursorModel.shared.endActing()
        CursorModel.shared.say("stopped.", hold: 2)
        isActing = false
    }

    // MARK: Running a tool

    func run(name: String, input: Data) async -> ToolCallResult {
        let args = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
        let action = name.replacingOccurrences(of: "mac__", with: "")
        guard !stoppedByUser else { return .error("The user stopped you. Don't act again this answer.") }
        guard action == "look" || steps < ControlSettings.maxSteps else {
            return .error("That's the most steps allowed in one answer (\(ControlSettings.maxSteps)). Stop and tell the user what's done and what's left.")
        }
        isActing = true
        defer { isActing = false }
        if ["media", "applescript", "shortcut", "info", "apps", "files", "convert"].contains(action) {
            let result = await background(action, args)
            switch result {
            case .done(let m): steps += 1; log.append(m); return ToolCallResult(text: m, isError: false)
            case .failed(let m): log.append("tried to \(action), didn't work: \(m)"); return .error(m)
            case .refused(let m): log.append("asked before \(action) (not done)"); return .error(m)
            }
        }
        let outcome: Outcome
        switch action {
        case "look":
            // Give loading content a moment (1 s unless asked otherwise).
            let wait = min(max(Self.number(args["wait"]) ?? 1, 0), 5)
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            outcome = .done("Here's the screen now.")
        case "click": outcome = await click(args)
        case "type": outcome = await type(args)
        case "keys": outcome = await keys(args)
        case "scroll": outcome = await scroll(args)
        case "drag": outcome = await drag(args)
        case "open_app": outcome = await openApp(args)
        default: return .error("There's no Mac tool called \(name).")
        }
        if case .done = outcome, action != "look" { steps += 1 }
        if action != "look" {
            switch outcome {
            case .done(let m): log.append(m)
            case .failed(let m): log.append("tried to \(action), didn't work: \(m)")
            case .refused: log.append("asked before \(action) (not done)")
            }
        }
        CursorModel.shared.endActing()
        guard !stoppedByUser, !Task.isCancelled else { return .error("Stopped.") }
        switch outcome {
        case .refused(let message): return .error(message)
        case .failed(let message):
            return await observe(prefix: "Didn't work: \(message)", isError: true)
        case .done(let message):
            return await observe(prefix: message, isError: false)
        }
    }

    private enum Outcome {
        case done(String)
        /// Tried and it didn't work (the screen still comes back so the brain can see why).
        case failed(String)
        /// Not allowed (needs the user's OK, a password field…): nothing happened.
        case refused(String)
    }

    /// A fresh screenshot and the front window's controls, as the tool's result.
    private func observe(prefix: String, isError: Bool) async -> ToolCallResult {
        // Let animations and page loads settle.
        try? await Task.sleep(for: .milliseconds(350))
        var text = prefix
        if let raw = await ScreenCapture.grab(frontApp: Self.frontApp()?.localizedName),
           let fresh = await ScreenCapture.finalize(raw, loop: []) {
            shot = fresh
            let listing = await Self.listControls(in: fresh)
            elements = listing.elements
            text += "\n" + listing.text
            var result = ToolCallResult(text: text, isError: isError)
            result.image = fresh.jpeg
            return result
        }
        text += "\n(Couldn't take a new screenshot.)"
        return ToolCallResult(text: text, isError: isError)
    }

    // MARK: Actions

    private func click(_ args: [String: Any]) async -> Outcome {
        let label = (args["label"] as? String) ?? ""
        let double = (args["double"] as? Bool) ?? false
        let right = (args["right"] as? Bool) ?? false
        guard let target = resolve(args, label: label) else {
            return .failed("couldn't find \(label.isEmpty ? "that" : "\"\(label)\"") on screen. Element ids only come from the latest controls list; otherwise give x,y from the latest screenshot.")
        }
        let name = target.element.flatMap(Self.name) ?? ""
        if let refusal = gate(what: "click \(label.isEmpty ? name : label)", flagged: args["irreversible"] as? Bool ?? false,
                              words: [label, name]) {
            return .refused(refusal)
        }
        await fly(to: target.point)
        // Press it directly when the app lets us: exact, and the pointer doesn't move.
        if !double, !right, let element = target.element, Self.canPress(element),
           AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
            return .done("Clicked \(Self.describe(label: label, name: name)).")
        }
        guard ControlSettings.moveMouse else {
            return .refused("Can't click there without moving the pointer, and the user turned that off. Ask the user to click it, or try a keyboard shortcut.")
        }
        Self.mouseClick(at: target.point, right: right, count: double ? 2 : 1)
        return .done("Clicked \(Self.describe(label: label, name: name))\(double ? " twice" : "").")
    }

    private func type(_ args: [String: Any]) async -> Outcome {
        guard let text = args["text"] as? String, !text.isEmpty else { return .refused("Nothing to type.") }
        let submit = (args["submit"] as? Bool) ?? false
        let label = (args["label"] as? String) ?? ""
        // Click into the field first when one is named.
        if args["element"] != nil || args["x"] != nil {
            guard let target = resolve(args, label: label) else { return .failed("couldn't find the field to type in.") }
            await fly(to: target.point)
            if let element = target.element, Self.isSecure(element) {
                return .refused("That's a password field. Never type into password fields; ask the user to do it.")
            }
            if let element = target.element,
               AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                // Focused through Accessibility; click as well so web fields get the caret.
                if ControlSettings.moveMouse { Self.mouseClick(at: target.point, right: false, count: 1) }
            } else if ControlSettings.moveMouse {
                Self.mouseClick(at: target.point, right: false, count: 1)
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        let focused = Self.focusedElement()
        if let focused, Self.isSecure(focused) {
            return .refused("The focused field is a password field. Never type passwords; ask the user to do it.")
        }
        let fieldName = focused.flatMap(Self.name) ?? ""
        if submit, let refusal = gate(what: "type \"\(text.prefix(40))\" and press Return", flagged: args["irreversible"] as? Bool ?? false,
                                      words: [fieldName, label], sendingField: focused.map(Self.isMessageField) ?? false) {
            return .refused(refusal)
        }
        if !submit, let refusal = gate(what: "type \"\(text.prefix(40))\"", flagged: false, words: []) {
            return .refused(refusal)
        }
        await typeText(text)
        if submit {
            try? await Task.sleep(for: .milliseconds(60))
            postKey(KeyCombo(code: CGKeyCode(kVK_Return), flags: []))
        }
        return .done("Typed \(text.count) characters\(submit ? " and pressed Return" : "").")
    }

    private func keys(_ args: [String: Any]) async -> Outcome {
        guard let spec = args["keys"] as? String, let combo = KeyCombo.parse(spec) else {
            return .refused("Didn't understand the keys. Use names like cmd+n, cmd+shift+t, esc, tab, return, down, space.")
        }
        let times = min(max((args["repeat"] as? Int) ?? 1, 1), 20)
        if let refusal = gate(what: "press \(spec)", flagged: (args["irreversible"] as? Bool ?? false) || combo.isRisky, words: []) {
            return .refused(refusal)
        }
        for _ in 0..<times {
            postKey(combo)
            try? await Task.sleep(for: .milliseconds(40))
        }
        return .done("Pressed \(spec)\(times > 1 ? " \(times) times" : "").")
    }

    private func scroll(_ args: [String: Any]) async -> Outcome {
        let direction = (args["direction"] as? String)?.lowercased() ?? "down"
        let amount = min(max((args["amount"] as? Int) ?? 5, 1), 30)
        if let refusal = gate(what: "scroll", flagged: false, words: []) { return .refused(refusal) }
        var at: CGPoint?
        if let shot, let x = Self.number(args["x"]), let y = Self.number(args["y"]) {
            at = shot.globalPoint(x: x, y: y)
        }
        if let at { await fly(to: at) }
        Self.scrollWheel(direction: direction, lines: amount * 3, at: ControlSettings.moveMouse ? at : nil)
        return .done("Scrolled \(direction).")
    }

    private func drag(_ args: [String: Any]) async -> Outcome {
        let fromLabel = (args["from_label"] as? String) ?? ""
        let toLabel = (args["to_label"] as? String) ?? ""
        // Each end as its own element / x / y.
        func end(_ prefix: String) -> [String: Any] {
            var d: [String: Any] = [:]
            for key in ["element", "x", "y"] { if let v = args["\(prefix)_\(key)"] { d[key] = v } }
            return d
        }
        let from = resolve(end("from"), label: fromLabel)
        let to = resolve(end("to"), label: toLabel)
        guard let from, let to else { return .failed("couldn't find where to drag from or to. Look again and use ids or exact x,y.") }
        let toName = to.element.flatMap(Self.name) ?? ""
        if let refusal = gate(what: "drag \(fromLabel.isEmpty ? "that" : fromLabel) to \(toLabel.isEmpty ? "there" : toLabel)",
                              flagged: args["irreversible"] as? Bool ?? false, words: [toLabel, toName]) {
            return .refused(refusal)
        }
        guard ControlSettings.moveMouse else {
            return .refused("Dragging needs the pointer, and the user turned that off. Ask the user to drag it.")
        }
        await fly(to: from.point)
        let local = WindowRegistry.shared.overlayLocal(to.point)
        CursorModel.shared.act(at: local)
        Self.mouseDrag(from: from.point, to: to.point)
        CursorModel.shared.pulse(at: local)
        return .done("Dragged \(fromLabel.isEmpty ? "it" : "\"\(fromLabel)\"") to \(toLabel.isEmpty ? "the spot" : "\"\(toLabel)\"").")
    }

    private func openApp(_ args: [String: Any]) async -> Outcome {
        if let link = args["url"] as? String, !link.isEmpty {
            guard let url = URL(string: link.hasPrefix("http") ? link : "https://" + link),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .refused("Only web links (http or https) can be opened.") }
            if let refusal = gate(what: "open \(url.host ?? link)", flagged: false, words: []) { return .refused(refusal) }
            NSWorkspace.shared.open(url)
            try? await Task.sleep(for: .milliseconds(900))
            return .done("Opened \(url.absoluteString).")
        }
        guard let name = args["name"] as? String, !name.isEmpty else { return .refused("Say which app (name) or website (url) to open.") }
        guard let appURL = Self.findApp(name) else { return .failed("there's no app called \(name) on this Mac.") }
        if let refusal = gate(what: "open \(name)", flagged: false, words: []) { return .refused(refusal) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let appName = appURL.deletingPathExtension().lastPathComponent
        let launched = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        // Wait until it's actually in front with a window (big apps take a few seconds to start).
        let deadline = Date().addingTimeInterval(6)
        var front = false
        while Date() < deadline {
            if let app = launched ?? NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL == appURL }) {
                if !app.isActive { app.activate() }
                if app.isFinishedLaunching, app.isActive, Self.hasWindow(app.processIdentifier) { front = true; break }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        if front {
            try? await Task.sleep(for: .milliseconds(350))
            return .done("\(appName) is open and in front.")
        }
        return .failed("\(appName) is starting but isn't in front with a window yet. Look again (wait 2) before saying it's open.")
    }

    // MARK: In the background (no clicking)

    private func background(_ action: String, _ args: [String: Any]) async -> Outcome {
        switch action {
        case "media": return await media(args)
        case "info": return .done(await MacBasics.info())
        case "apps": return .done(MacBasics.apps(args))
        case "files":
            let result = await MacBasics.files(args)
            return result.ok ? .done(result.text) : .failed(result.text)
        case "convert":
            if let refusal = gate(what: "convert \((args["inputs"] as? [String])?.first ?? "the file")", flagged: false, words: []) {
                return .refused(refusal)
            }
            let result = MacBasics.convert(args)
            return result.ok ? .done(result.text) : .failed(result.text)
        case "applescript":
            guard let script = args["script"] as? String, !script.trimmingCharacters(in: .whitespaces).isEmpty else {
                return .refused("No script given.")
            }
            if let reason = AppleScriptRunner.forbidden(script) { return .refused(reason) }
            let changes = (args["irreversible"] as? Bool ?? false) || AppleScriptRunner.changesThings(script)
            if let refusal = gate(what: "run this on \((args["app"] as? String) ?? "the app"): \(script.prefix(80))", flagged: changes, words: []) {
                return .refused(refusal)
            }
            let result = await AppleScriptRunner.run(script)
            return Self.scriptOutcome(result, app: args["app"] as? String)
        case "shortcut":
            guard let name = args["name"] as? String, !name.isEmpty else { return .refused("Say which shortcut to run.") }
            if let refusal = gate(what: "run the shortcut \(name)", flagged: args["irreversible"] as? Bool ?? false, words: [name]) {
                return .refused(refusal)
            }
            let result = await UserShortcuts.shared.run(name, input: args["input"] as? String)
            return result.ok ? .done(result.text) : .failed(result.text)
        default:
            return .refused("Unknown action.")
        }
    }

    private func media(_ args: [String: Any]) async -> Outcome {
        let action = (args["action"] as? String ?? "play_pause").lowercased()
        let value = (args["value"] as? String) ?? (Self.number(args["value"]).map { String(Int($0)) })
        if let refusal = gate(what: "\(action.replacingOccurrences(of: "_", with: " ")) the music", flagged: false, words: []) {
            return .refused(refusal)
        }
        // Spotify or Music by their own commands: exact (play, not toggle) and they can say what's playing.
        if let app = MusicApps.appName(args["app"] as? String), let script = MusicApps.script(app: app, action: action, value: value) {
            let result = await AppleScriptRunner.run(script)
            if result.ok {
                if action == "now_playing" { return .done(Self.nowPlaying(app: app, result.output)) }
                var done = "\(app): \(action.replacingOccurrences(of: "_", with: " "))\(value.map { " \($0)" } ?? "") done."
                // What it's doing now (next track starts playing even after a pause): only say what's true.
                try? await Task.sleep(for: .milliseconds(250))
                if let check = MusicApps.script(app: app, action: "now_playing", value: nil) {
                    let state = await AppleScriptRunner.run(check, timeout: 4)
                    if state.ok { done += " Now: " + Self.nowPlaying(app: app, state.output) }
                }
                return .done(done)
            }
            if AppleScriptRunner.isPermissionError(result.error) { return Self.scriptOutcome(result, app: app) }
            // Fall through to the media keys.
        }
        let keys: [String: MediaKeys.Key] = ["play": .playPause, "pause": .playPause, "play_pause": .playPause, "next": .next,
                                             "previous": .previous, "volume_up": .volumeUp, "volume_down": .volumeDown, "mute": .mute]
        guard let key = keys[action] else {
            return .failed(action == "now_playing" ? "Spotify and Music aren't open, so there's no way to read what's playing; look at the screen instead."
                           : "\(action) needs Spotify or Music open (or use the media actions: play_pause, next, previous, volume_up, volume_down, mute).")
        }
        MediaKeys.press(key)
        return .done("Pressed the \(action.replacingOccurrences(of: "_", with: " ")) media key (it controls whatever is playing).")
    }

    /// "playing: X by Y (Z)" → a sentence that can't be misread.
    static func nowPlaying(app: String, _ output: String) -> String {
        if output == "stopped" { return "\(app) isn't playing anything (stopped)." }
        let state = output.prefix { $0 != ":" }
        let track = output.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
        switch state {
        case "playing": return "\(app) is PLAYING right now (this is current, newer than anything said before): \(track)."
        case "paused": return "\(app) is PAUSED right now (this is current, newer than anything said before) on: \(track)."
        default: return "\(app): \(output)"
        }
    }

    private static func scriptOutcome(_ result: AppleScriptRunner.Result, app: String?) -> Outcome {
        if result.ok { return .done(result.output.isEmpty ? "Done." : "Done. It returned: \(result.output.prefix(3000))") }
        if AppleScriptRunner.isPermissionError(result.error) {
            return .failed("macOS didn't let \(Brand.name) control \(app ?? "that app"). The user can allow it in System Settings → Privacy & Security → Automation → \(Brand.name). Tell them, or do it by clicking instead.")
        }
        return .failed(result.error.isEmpty ? "the script didn't work." : String(result.error.prefix(600)))
    }

    // MARK: Permission

    /// Nil when the action may go ahead; otherwise why not (and the request is remembered so a
    /// "yes" next turn allows it).
    private func gate(what: String, flagged: Bool, words: [String], sendingField: Bool = false) -> String? {
        if approvedThisTurn { return nil }
        let risky = flagged || sendingField || words.contains(where: Self.soundsRisky)
        switch ControlSettings.mode {
        case .off:
            return "Using the Mac is turned off."
        case .ask:
            pending = (what, Date())
            return "The user wants to OK actions first. Nothing was done. Tell them in one short sentence what you'll do (all the steps), ask if that's ok, and stop."
        case .auto:
            guard risky else { return nil }
            pending = (what, Date())
            return "This one needs the user's OK (it may send, submit, delete, buy or be hard to undo). Nothing was done. Ask them in one short sentence, then stop."
        }
    }

    static let riskyWords: [String] = ["send", "submit", "delete", "remove", "trash", "erase", "buy", "purchase", "pay", "checkout",
                                       "check out", "place order", "order now", "post", "publish", "tweet", "reply all", "confirm",
                                       "sign out", "log out", "logout", "uninstall", "discard", "don't save", "transfer", "unsubscribe",
                                       "deactivate", "close account", "empty", "reset", "format", "sign in", "log in", "accept", "agree", "allow"]

    nonisolated static func soundsRisky(_ text: String) -> Bool {
        let t = " " + text.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        return riskyWords.contains { word in
            // Whole words only ("posted" in a title is fine; "post" the button isn't).
            t.range(of: "(?<![a-z])\(NSRegularExpression.escapedPattern(for: word))(?![a-z])", options: .regularExpression) != nil
        }
    }

    /// The user plainly told it to do the risky thing ("send it", "delete that email", "post it"),
    /// not a question about it ("how do I delete…?").
    nonisolated static func isDirectCommand(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains("?") else { return false }
        return t.range(of: #"^(ok,? |okay,? |yes,? |yeah,? |now |go ahead and |please |just )*(send|submit|post|publish|delete|remove|trash|buy|order|pay|reply|confirm|sign out|log out|accept|unsubscribe|empty)\b"#,
                       options: .regularExpression) != nil
    }

    nonisolated static func isYes(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if t.isEmpty { return false }
        if t.range(of: #"^(no|nope|nah|don't|do not|stop|wait|cancel|never)\b"#, options: .regularExpression) != nil { return false }
        return t.range(of: #"^(yes|yeah|yea|yep|yup|ya|sure|ok|okay|k|go|go ahead|go for it|do it|please do|please|confirm|confirmed|approved|sounds good|alright|all right|of course|definitely|absolutely|send it|yes please)\b"#,
                       options: .regularExpression) != nil
    }

    // MARK: Finding things

    /// Where to act: a control from the latest list, or the brain's x,y snapped onto the real words or button.
    private func resolve(_ args: [String: Any], label: String) -> (point: CGPoint, element: AXUIElement?)? {
        if let id = Self.number(args["element"]).map({ Int($0) }), let hit = elements[id] {
            // Global AppKit point at its middle.
            return (CGPoint(x: hit.frame.midX, y: hit.frame.midY), hit.element)
        }
        guard let shot else { return nil }
        guard let x = Self.number(args["x"]), let y = Self.number(args["y"]) else {
            // No usable id or x,y: find the label's words anywhere on screen.
            let words = shot.text?.words ?? []
            let middle = CGPoint(x: Double(shot.pixelWidth) / 2, y: Double(shot.pixelHeight) / 2)
            guard !label.isEmpty,
                  let rect = MarkSnapper.findLabel(label, near: middle, in: words, width: Double(shot.pixelWidth) * 20)
            else { return nil }
            let point = shot.globalPoint(x: rect.midX, y: rect.midY)
            return (point, Self.element(at: point))
        }
        let tag = PointTag(shape: .tap, x: x, y: y, label: label)
        let snapped = MarkSnapper.snap(tag, words: shot.text?.words, width: Double(shot.pixelWidth)) { px in
            ControlFinder.control(near: shot.globalPoint(x: px.x, y: px.y)).map { shot.pixelRect(global: $0) }
        }
        let point = shot.globalPoint(x: snapped.x, y: snapped.y)
        return (point, Self.element(at: point))
    }

    /// The Accessibility element at a global AppKit point (not one of ours).
    static func element(at point: CGPoint) -> AXUIElement? {
        guard let primary = NSScreen.screens.first else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(primary.frame.maxY - point.y), &element) == .success,
              let element else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid == ProcessInfo.processInfo.processIdentifier ? nil : element
    }

    /// Whether the app has a window on screen.
    static func hasWindow(_ pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    }

    static func frontApp() -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me { return front }
        if let owner = NSWorkspace.shared.menuBarOwningApplication, owner.processIdentifier != me { return owner }
        return nil
    }

    /// An installed app by (roughly) its name.
    static func findApp(_ name: String) -> URL? {
        let wanted = name.lowercased().replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces)
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName?.lowercased() == wanted }),
           let url = running.bundleURL { return url }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", home + "/Applications"]
        var apps: [URL] = []
        for folder in folders {
            let items = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            apps += items.filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: folder).appendingPathComponent($0) }
        }
        func base(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent.lowercased() }
        return apps.first { base($0) == wanted }
            ?? apps.first { base($0).hasPrefix(wanted) }
            ?? apps.first { base($0).contains(wanted) }
    }

    // MARK: The controls list

    nonisolated private static let listedRoles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuItemRole,
        "AXLink", kAXDisclosureTriangleRole, "AXTab", kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXSliderRole,
        kAXRowRole, kAXCellRole, "AXSearchField", kAXIncrementorRole, "AXSegmentedControl",
    ]

    /// The front window's controls (buttons, links, fields, rows…) with ids and screenshot positions.
    /// Electron and Chrome apps only build this tree when asked, so ask.
    static func listControls(in shot: Screenshot) async -> (text: String, elements: [Int: (element: AXUIElement, frame: CGRect)]) {
        guard let app = frontApp() else { return ("No app in front.", [:]) }
        let pid = app.processIdentifier
        let appName = app.localizedName ?? "the app"
        let found: [(AXUIElement, String, String, CGRect, Bool)] = await Task.detached(priority: .userInitiated) {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.15)
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            var windowRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &windowRef) == .success
                    || AXUIElementCopyAttributeValue(root, kAXMainWindowAttribute as CFString, &windowRef) == .success,
                  let windowRef, CFGetTypeID(windowRef) == AXUIElementGetTypeID() else { return [] }
            let window = windowRef as! AXUIElement
            let windowFrame = frame(window) ?? .infinite
            var out: [(AXUIElement, String, String, CGRect, Bool)] = []
            var queue: [(AXUIElement, Int)] = [(window, 0)]
            var visited = 0
            let deadline = Date().addingTimeInterval(0.4)
            while !queue.isEmpty, visited < 3000, out.count < 90, Date() < deadline {
                let (element, depth) = queue.removeFirst()
                visited += 1
                let role = string(element, kAXRoleAttribute) ?? ""
                let subrole = string(element, kAXSubroleAttribute) ?? ""
                if listedRoles.contains(role) || subrole == "AXSearchField", let f = frame(element),
                   f.width >= 4, f.height >= 4, f.intersects(windowFrame), f.height < 400 {
                    let label = name(element) ?? ""
                    // Unnamed rows and cells say nothing; skip them.
                    if !(label.isEmpty && (role == kAXRowRole || role == kAXCellRole)) {
                        let shown = subrole == "AXSearchField" ? "search field" : roleName(role, subrole: subrole)
                        out.append((element, shown, label, f, subrole == "AXSecureTextField"))
                    }
                    // A named button or link is enough; its insides are just its label.
                    if role != kAXRowRole, role != kAXCellRole, !label.isEmpty { continue }
                }
                guard depth < 30 else { continue }
                var children: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
                   let list = children as? [AXUIElement] {
                    queue += list.prefix(200).map { ($0, depth + 1) }
                }
            }
            return out
        }.value

        guard let primary = NSScreen.screens.first else { return ("", [:]) }
        var lines: [String] = []
        var elements: [Int: (element: AXUIElement, frame: CGRect)] = [:]
        let screenRect = CGRect(x: 0, y: 0, width: shot.pixelWidth, height: shot.pixelHeight)
        // Reading order: top to bottom, left to right.
        let sorted = found.map { item -> (AXUIElement, String, String, CGRect, Bool, CGRect) in
            let topLeft = item.3
            let global = CGRect(x: topLeft.minX, y: primary.frame.maxY - topLeft.maxY, width: topLeft.width, height: topLeft.height)
            return (item.0, item.1, item.2, global, item.4, shot.pixelRect(global: global))
        }
        .filter { $0.5.intersects(screenRect) }
        .sorted { ($0.5.minY.rounded() / 8, $0.5.minX) < ($1.5.minY.rounded() / 8, $1.5.minX) }
        for (index, item) in sorted.enumerated() {
            let id = index + 1
            elements[id] = (item.0, item.3)
            let px = item.5
            let label = item.2.isEmpty ? "" : " \"\(item.2.prefix(60))\""
            lines.append("[\(id)] \(item.4 ? "password field" : item.1)\(label) at \(Int(px.midX)),\(Int(px.midY))")
        }
        var text = "Front app: \(appName)."
        if lines.isEmpty {
            text += " It doesn't list its controls; click by x,y and the thing's visible text."
        } else {
            text += " Controls in its window (id, kind, name, center in screenshot px):\n" + lines.joined(separator: "\n")
        }
        if let focused = focusedElement(), let role = string(focused, kAXRoleAttribute) {
            let label = name(focused).map { " \"\($0.prefix(40))\"" } ?? ""
            text += "\nTyping goes to: \(isSecure(focused) ? "a password field" : roleName(role, subrole: string(focused, kAXSubroleAttribute) ?? ""))\(label)."
        }
        return (text, elements)
    }

    nonisolated private static func roleName(_ role: String, subrole: String) -> String {
        switch role {
        case kAXButtonRole: return subrole == "AXCloseButton" ? "close button" : "button"
        case kAXCheckBoxRole: return subrole == "AXSwitch" || subrole == "AXToggle" ? "switch" : "checkbox"
        case kAXRadioButtonRole: return subrole == "AXTabButton" ? "tab" : "option"
        case kAXPopUpButtonRole: return "pop-up menu"
        case kAXMenuButtonRole: return "menu button"
        case kAXMenuItemRole: return "menu item"
        case "AXLink": return "link"
        case kAXDisclosureTriangleRole: return "disclosure"
        case "AXTab": return "tab"
        case kAXTextFieldRole: return subrole == "AXSecureTextField" ? "password field" : "text field"
        case kAXTextAreaRole: return "text area"
        case kAXComboBoxRole: return "combo box"
        case kAXSliderRole: return "slider"
        case kAXRowRole: return "row"
        case kAXCellRole: return "cell"
        default: return role.replacingOccurrences(of: "AX", with: "").lowercased()
        }
    }

    // MARK: Accessibility helpers

    nonisolated static func string(_ e: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// Top-left-origin frame (Accessibility's coordinates).
    nonisolated static func frame(_ e: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    /// What a control is called: its title, description, placeholder, or (for rows and cells) the text inside.
    nonisolated static func name(_ e: AXUIElement) -> String? {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] {
            if let s = string(e, attribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        }
        let role = string(e, kAXRoleAttribute) ?? ""
        if role == kAXRowRole || role == kAXCellRole || role == kAXButtonRole || role == "AXLink" {
            // The first bit of text inside (sidebar rows, web buttons).
            var queue: [AXUIElement] = [e]
            var looked = 0
            while !queue.isEmpty, looked < 12 {
                let next = queue.removeFirst()
                looked += 1
                if next != e, string(next, kAXRoleAttribute) == kAXStaticTextRole,
                   let s = string(next, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
                var children: CFTypeRef?
                if AXUIElementCopyAttributeValue(next, kAXChildrenAttribute as CFString, &children) == .success,
                   let list = children as? [AXUIElement] { queue += list.prefix(6) }
            }
        }
        if role == kAXCheckBoxRole || role == kAXRadioButtonRole || role == kAXTextFieldRole { return nil }
        if let s = string(e, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s.count < 60 { return s }
        return nil
    }

    static func canPress(_ e: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(e, &names) == .success, let list = names as? [String] else { return false }
        // Rows, cells and text don't really "press"; a real click is more reliable there.
        let role = string(e, kAXRoleAttribute) ?? ""
        return list.contains(kAXPressAction) && ![kAXRowRole, kAXCellRole, kAXStaticTextRole, kAXTextFieldRole, kAXTextAreaRole].contains(role)
    }

    nonisolated static func isSecure(_ e: AXUIElement) -> Bool {
        string(e, kAXSubroleAttribute) == "AXSecureTextField" || string(e, kAXRoleAttribute) == "AXSecureTextField"
    }

    /// A field whose Return probably sends something to someone (a message, a reply, a comment).
    static func isMessageField(_ e: AXUIElement) -> Bool {
        if string(e, kAXSubroleAttribute) == "AXSearchField" { return false }
        let n = (name(e) ?? "").lowercased()
        return ["message", "reply", "comment", "chat", "tweet", "post", "write", "compose", "send"].contains { n.contains($0) }
    }

    static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func describe(label: String, name: String) -> String {
        let shown = label.isEmpty ? name : label
        return shown.isEmpty ? "there" : "\"\(shown)\""
    }

    nonisolated static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    // MARK: Pointer, keys, scrolling

    /// The companion flies over and pulses where it's about to act.
    private func fly(to global: CGPoint) async {
        let local = WindowRegistry.shared.overlayLocal(global)
        CursorModel.shared.act(at: local)
        try? await Task.sleep(for: .milliseconds(320))
        CursorModel.shared.pulse(at: local)
    }

    /// A real click at a global AppKit point; the pointer goes back where it was.
    static func mouseClick(at point: CGPoint, right: Bool, count: Int) {
        guard let primary = NSScreen.screens.first else { return }
        let target = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        let saved = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        let (downType, upType): (CGEventType, CGEventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        let button: CGMouseButton = right ? .right : .left
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: button)?.post(tap: .cghidEventTap)
        usleep(30_000)
        for i in 1...max(1, count) {
            let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: target, mouseButton: button)
            let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: target, mouseButton: button)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            down?.post(tap: .cghidEventTap)
            usleep(15_000)
            up?.post(tap: .cghidEventTap)
            usleep(40_000)
        }
        if let saved {
            usleep(30_000)
            CGWarpMouseCursorPosition(saved)
        }
    }

    /// Press at one global point, glide to another, let go; the pointer goes back where it was.
    static func mouseDrag(from start: CGPoint, to end: CGPoint) {
        guard let primary = NSScreen.screens.first else { return }
        func cg(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primary.frame.maxY - p.y) }
        let a = cg(start), b = cg(end)
        let saved = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: a, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(40_000)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)?.post(tap: .cghidEventTap)
        // Hold a moment so the app treats it as a drag, then move in small steps (apps miss one big jump).
        usleep(120_000)
        let steps = max(12, Int(hypot(b.x - a.x, b.y - a.y) / 12))
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let p = CGPoint(x: a.x + (b.x - a.x) * eased, y: a.y + (b.y - a.y) * eased)
            CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(12_000)
        }
        usleep(120_000)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left)?.post(tap: .cghidEventTap)
        if let saved {
            usleep(60_000)
            CGWarpMouseCursorPosition(saved)
        }
    }

    static func scrollWheel(direction: String, lines: Int, at point: CGPoint?) {
        let saved = CGEvent(source: nil)?.location
        if let point, let primary = NSScreen.screens.first {
            CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primary.frame.maxY - point.y))
            usleep(30_000)
        }
        let vertical = direction == "up" ? Int32(lines) : direction == "down" ? -Int32(lines) : 0
        let horizontal = direction == "left" ? Int32(lines) : direction == "right" ? -Int32(lines) : 0
        // A few smaller ticks scroll more smoothly (and more reliably) than one big one.
        let ticks: Int32 = 3
        for _ in 0..<ticks {
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: vertical / ticks, wheel2: horizontal / ticks, wheel3: 0)?
                .post(tap: .cghidEventTap)
            usleep(20_000)
        }
        if point != nil, let saved {
            usleep(30_000)
            CGWarpMouseCursorPosition(saved)
        }
    }

    private func postKey(_ combo: KeyCombo) {
        postingKeys = true
        defer { postingKeys = false }
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: combo.code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: combo.code, keyDown: false)
        down?.flags = combo.flags
        up?.flags = combo.flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// Types text as keystrokes (the clipboard is left alone); long text is pasted instead.
    private func typeText(_ text: String) async {
        if text.count > 300 {
            TextInserter.insert(text)
            return
        }
        postingKeys = true
        defer { postingKeys = false }
        let source = CGEventSource(stateID: .hidSystemState)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 12, units.count)])
            i += chunk.count
            let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            down?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            up?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(12))
        }
    }

    // MARK: Tool definitions

    nonisolated static let toolList: [AgentTool] = {
        func tool(_ name: String, _ description: String, _ schema: [String: Any]) -> AgentTool {
            AgentTool(serverID: serverID, serverName: "Mac", name: name, qualifiedName: "mac__" + name,
                      description: description, inputSchema: HTTP.jsonData(schema), readOnly: false)
        }
        let irreversible: [String: Any] = ["type": "boolean", "description": "True if this sends, submits, posts, deletes, buys, signs in or out, or can't easily be undone."]
        let x: [String: Any] = ["type": "number", "description": "X in the latest screenshot's pixels."]
        let y: [String: Any] = ["type": "number", "description": "Y in the latest screenshot's pixels."]
        let element: [String: Any] = ["type": "integer", "description": "A control's id from the latest controls list (best when you have one)."]
        return [
            tool("click", "Click something on screen: a control by id from the latest list, or x,y from the latest screenshot. The result has a fresh screenshot and the controls list.", [
                "type": "object",
                "properties": ["element": element, "x": x, "y": y,
                               "label": ["type": "string", "description": "The thing's visible text or name, e.g. \"New chat\". Used to land exactly on it."],
                               "double": ["type": "boolean"], "right": ["type": "boolean", "description": "Right-click."],
                               "irreversible": irreversible],
                "required": ["label"],
            ]),
            tool("type", "Type text where the cursor is, or click into a field first (element or x,y). submit presses Return after.", [
                "type": "object",
                "properties": ["text": ["type": "string"], "element": element, "x": x, "y": y,
                               "label": ["type": "string", "description": "The field's name or placeholder."],
                               "submit": ["type": "boolean", "description": "Press Return after typing."],
                               "irreversible": irreversible],
                "required": ["text"],
            ]),
            tool("keys", "Press a key or shortcut: cmd+n, cmd+shift+t, cmd+l, esc, tab, return, space, up, down, left, right, delete, pageup, pagedown, f1-f12.", [
                "type": "object",
                "properties": ["keys": ["type": "string"], "repeat": ["type": "integer", "description": "How many times (default 1)."],
                               "irreversible": irreversible],
                "required": ["keys"],
            ]),
            tool("scroll", "Scroll at x,y (or wherever the pointer is) to see more.", [
                "type": "object",
                "properties": ["direction": ["type": "string", "enum": ["up", "down", "left", "right"]], "x": x, "y": y,
                               "amount": ["type": "integer", "description": "1 to 30, about three lines each (default 5)."]],
                "required": ["direction"],
            ]),
            tool("drag", "Drag from one thing to another (move a file, a slider, a window, reorder a list). Each end is an id from the latest list or x,y.", [
                "type": "object",
                "properties": ["from_element": element, "from_x": x, "from_y": y,
                               "from_label": ["type": "string", "description": "What's being dragged (its visible text)."],
                               "to_element": element, "to_x": x, "to_y": y,
                               "to_label": ["type": "string", "description": "Where it goes (its visible text)."],
                               "irreversible": irreversible],
                "required": ["from_label", "to_label"],
            ]),
            tool("media", "Control music and video in the background, without opening anything: play, pause, next, previous, volume, shuffle, what's playing, or play a Spotify link/URI (or an Apple Music playlist by name). Spotify and Music use their own commands; anything else (YouTube, podcasts) gets the media keys.", [
                "type": "object",
                "properties": ["action": ["type": "string", "enum": ["play", "pause", "play_pause", "next", "previous", "volume_up", "volume_down", "mute",
                                                                     "set_volume", "shuffle_on", "shuffle_off", "play_uri", "now_playing"]],
                               "app": ["type": "string", "description": "Spotify or Music (optional: whichever is open)."],
                               "value": ["type": "string", "description": "play_uri: a spotify: URI or open.spotify.com link (Music: a playlist name). set_volume: 0-100."]],
                "required": ["action"],
            ]),
            tool("applescript", "Run AppleScript to control a scriptable app in the background (Safari, Chrome, Notes, Reminders, Calendar, Mail, Finder, Messages, Spotify, Music…), e.g. tell application \"Safari\" to get name of current tab of front window. Prefer this over clicking when the app supports it. No shell commands.", [
                "type": "object",
                "properties": ["script": ["type": "string"], "app": ["type": "string", "description": "The app it controls."],
                               "irreversible": irreversible],
                "required": ["script", "app"],
            ]),
            tool("shortcut", "Run one of the user's Shortcuts (listed in the context) in the background, with optional text input; returns its output.", [
                "type": "object",
                "properties": ["name": ["type": "string"], "input": ["type": "string"], "irreversible": irreversible],
                "required": ["name"],
            ]),
            tool("open_app", "Open or switch to an app by name (\"Safari\", \"Notes\"), or open a website by url.", [
                "type": "object",
                "properties": ["name": ["type": "string"], "url": ["type": "string"]],
            ]),
            tool("look", "Wait a moment, then take a fresh screenshot and list the front window's controls. Use when something is still loading (wait longer each time), or to get control ids.", [
                "type": "object",
                "properties": ["wait": ["type": "number", "description": "Seconds to wait first, 0 to 5 (default 1)."]],
            ]),
        ]
    }()
}

/// A key and its modifiers, from "cmd+shift+t".
nonisolated struct KeyCombo: Equatable {
    var code: CGKeyCode
    var flags: CGEventFlags

    static func parse(_ spec: String) -> KeyCombo? {
        let parts = spec.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init)
        guard let keyName = parts.last, !keyName.isEmpty else { return nil }
        var flags: CGEventFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmd", "command", "⌘", "meta": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: return nil
            }
        }
        guard let code = keyCodes[keyName] else { return nil }
        return KeyCombo(code: CGKeyCode(code), flags: flags)
    }

    /// Shortcuts that usually send, delete, quit or log out.
    var isRisky: Bool {
        let cmd = flags.contains(.maskCommand)
        if cmd, [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete, kVK_ANSI_Q].contains(Int(code)) { return true }
        if cmd, flags.contains(.maskShift), Int(code) == kVK_ANSI_Q { return true }
        if cmd, flags.contains(.maskControl), Int(code) == kVK_ANSI_Q { return true }
        return false
    }

    private static let keyCodes: [String: Int] = {
        var map: [String: Int] = [
            "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "esc": kVK_Escape, "escape": kVK_Escape,
            "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete, "del": kVK_ForwardDelete,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
            "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
        ]
        let letters: [(String, Int)] = [("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J), ("k", kVK_ANSI_K),
            ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O), ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q),
            ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T), ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W),
            ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y), ("z", kVK_ANSI_Z),
            ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
            ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9)]
        for (k, v) in letters { map[k] = v }
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, code) in functionKeys.enumerated() { map["f\(i + 1)"] = code }
        return map
    }()
}
