import AppKit
import SwiftUI
import AVFoundation

/// Jump straight to any screen for demos and visual QA:
/// `open heydecent.app --args -scene home` (see `all` for names).
enum DemoScenes {
    static let all = [
        "welcome", "hello",
        "live", "perm-mic", "perm-ax", "perm-screen", "allset",
        "tour1", "tour2", "tour3", "tour4", "tour5", "tour6", "tour7",
        "main", "chat", "agent-session", "agent-new", "marks", "marks2", "crowd", "badge", "listening", "thinking", "speaking", "textmode", "peek", "toast", "draw",
        "home", "chat", "preview", "profile", "shippy",
        "upgrade", "newbuddy", "editcharacter", "shortcuts-popover",
    ] + SettingsSection.allCases.map { "settings-\($0.rawValue)" }

    static func applyLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        // QA: type a question as if in text mode (spoken aloud): `-ask "where is the apple menu"`.
        if let i = args.firstIndex(of: "-ask"), i + 1 < args.count {
            let text = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                Task {
                    // Like a long-running app: give the user's tool servers a moment to connect.
                    let start = Date()
                    while ToolRegistry.shared.readyTools().filter({ $0.serverID != SkillLibrary.serverID }).isEmpty,
                          !ToolRegistry.shared.servers.filter(\.enabled).isEmpty, Date().timeIntervalSince(start) < 15 {
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                    Brain.shared.ask(text, speakAloud: true)
                }
            }
        }
        // QA: compact the main session right away (like Settings → Memory → Compact): `-compactNow`.
        if args.contains("-compactNow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                Task {
                    let ok = await Compactor.compactMain(keep: 2)
                    FileHandle.standardError.write(Data("compact: \(ok)\n".utf8))
                }
            }
        }
        // QA: try connecting to an MCP URL and print the result (nothing saved): `-probeMCP <url>`.
        if let i = args.firstIndex(of: "-probeMCP"), i + 1 < args.count {
            // Optional auth from the environment (never a launch argument): HD_PROBE_AUTH="Bearer …".
            let auth = ProcessInfo.processInfo.environment["HD_PROBE_AUTH"]
            let headers = auth == nil ? [] : [HeaderSetting(name: "Authorization")]
            let server = ToolServer(name: "probe", kind: .mcpURL(MCPURLSettings(url: args[i + 1], headers: headers)))
            Task {
                do {
                    let (connection, tools) = try await ToolRegistry.open(server, secrets: auth.map { [HeaderSetting.field("Authorization"): $0] } ?? [:], specText: nil)
                    connection.close()
                    print("probe: connected, \(tools.count) tools")
                } catch {
                    print("probe: \(error.localizedDescription)")
                }
                exit(0)
            }
        }
        // QA: open the edit form of the first saved tool: `-editFirstTool`.
        if args.contains("-editFirstTool") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                let registry = ToolRegistry.shared
                if let first = registry.servers.first { ToolForms.shared.edit = ToolFormModel(editing: first, registry: registry) }
            }
        }
        // QA: open the cursor image picker over Settings, to check it comes up in front: `-pickCursor`.
        if args.contains("-pickCursor") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if case .picked(let image) = CustomCursor.pick() {
                    AppState.shared.customCursorImage = image
                    AppState.shared.cursorStyle = .custom
                }
            }
        }
        // QA: switch settings section after launch, like clicking the sidebar: `-thenSection microphone`.
        if let i = args.firstIndex(of: "-thenSection"), i + 1 < args.count, let section = SettingsSection(rawValue: args[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { AppState.shared.homeRoute = .settings(section) }
        }
        // QA: run Settings → Microphone → Test (asks for mic access first if needed): `-micTest`.
        if args.contains("-micTest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        MicMonitor.log("permission granted=\(granted)")
                        AppState.shared.testMicrophone()
                    }
                }
            }
        }
        // QA: print brain/voice latency with the current settings: `-latency 3`.
        if let i = args.firstIndex(of: "-latency") {
            let runs = i + 1 < args.count ? Int(args[i + 1]) ?? 3 : 3
            Task {
                for n in 1...runs {
                    let r = await LatencyProbe.run()
                    let model = ProviderSettings.shared.brainModel.id
                    let voice = ProviderSettings.shared.voice.info.name
                    print("latency run \(n): model=\(model) brain=\(r.brainFirstWord.map { Int($0 * 1000) } ?? -1)ms voice(\(voice))=\(r.voiceFirstAudio.map { Int($0 * 1000) } ?? -1)ms mocked=\(r.mocked) error=\(r.error ?? "-")")
                    fflush(stdout)
                }
            }
        }
        // QA: open text mode, type, send: `-typeAsk "what's this"`.
        if let i = args.firstIndex(of: "-typeAsk"), i + 1 < args.count {
            let text = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                AppState.shared.openTextMode()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    AppState.shared.textInput = text
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { AppState.shared.submitText() }
                }
            }
        }
        // QA: hold the talk keys while an audio file plays into the recognizer: `-pttFile /tmp/q.aiff`.
        if let i = args.firstIndex(of: "-pttFile"), i + 1 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                let app = AppState.shared
                app.heldControl = true
                app.heldOption = true
                Brain.shared.qaFeedingFile = true
                app.pushToTalkBegan()
                Task {
                    await Brain.shared.feedTestAudio(url)
                    try? await Task.sleep(for: .milliseconds(300))
                    app.heldControl = false
                    app.heldOption = false
                    app.pushToTalkEnded()
                }
            }
        }
        guard let i = args.firstIndex(of: "-scene"), i + 1 < args.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { apply(args[i + 1]) }
        // QA hooks: simulate holding ⌃⌥ for 1.5 s, or a ⌃ double-tap, without real key events.
        if args.contains("-ptt") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { AppState.shared.heldControl = true; AppState.shared.heldOption = true; AppState.shared.pushToTalkBegan() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { AppState.shared.heldControl = false; AppState.shared.heldOption = false; AppState.shared.pushToTalkEnded() }
        }
        if args.contains("-doubletap") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { AppState.shared.controlDoubleTapped() }
        }
    }

    static func apply(_ name: String) {
        let app = AppState.shared
        let windows = WindowRegistry.shared

        func leaveOnboarding() {
            app.onboardingVisible = false
            app.tourVisible = false
            windows.hideOnboarding()
        }
        func main() {
            leaveOnboarding()
            app.enterMain(openHome: false)
        }
        func setup(_ card: NotchCard) {
            leaveOnboarding()
            app.phase = .notchSetup
            app.notchMode = .card(card)
        }
        func tour(_ step: TourStep) {
            app.startTour()
            app.tourStep = step
            if step == .curious { app.startInterview() }
        }

        switch name {
        case "welcome": app.beginOnboarding()
        case "hello": app.beginOnboarding(); app.onboardingStep = .hello
        case "live": setup(.liveInNotch)
        case "perm-mic": setup(.permission(.microphone))
        case "perm-ax": setup(.permission(.accessibility))
        case "perm-screen": setup(.permission(.screen))
        case "allset": setup(.allSet)
        case "tour1": tour(.hear)
        case "tour2": tour(.talk)
        case "tour3": tour(.curious)
        case "tour4": tour(.draw)
        case "tour5": tour(.circle)
        case "tour6": tour(.type)
        case "tour7": tour(.oneMore)
        case "main": main()
        case "badge": main()
        case "listening": main(); app.voice = .listening; CursorModel.shared.mode = .listening
        case "thinking": main(); app.voice = .thinking; CursorModel.shared.mode = .thinking
        case "speaking": main(); app.speak("(^_^)v hold control + option and i'll help you with anything")
        case "textmode": main(); app.openTextMode()
        case "chat": main(); app.openChat()
        case "agent-session":
            main()
            if let latest = SessionStore.shared.temporary.first { app.openSession(latest.id) } else { app.openChat() }
        case "agent-new": main(); app.openChat(); app.modal = .newAgentTask
        case "peek": main(); app.openPeek()
        case "toast": main(); app.showToast("research-buddy")
        case "draw-buddies":
            main()
            app.after(0.5) { windows.drawDemoAnnotation() }
        case "marks":
            // QA: every drawing shape, numbered, like a step-by-step answer.
            main()
            let f = WindowRegistry.shared.metrics.screen.frame
            let c = CursorModel.shared
            c.draw(.circle(center: CGPoint(x: f.width * 0.22, y: f.height * 0.3), radius: CGSize(width: 50, height: 36)), label: "this icon", holdUntilReleased: true)
            c.draw(.box(CGRect(x: f.width * 0.42, y: f.height * 0.22, width: 260, height: 120)), label: "settings panel", holdUntilReleased: true)
            c.draw(.underline(from: CGPoint(x: f.width * 0.2, y: f.height * 0.62), to: CGPoint(x: f.width * 0.2 + 240, y: f.height * 0.62)), label: "this line", holdUntilReleased: true)
            c.draw(.arrow(from: CGPoint(x: f.width * 0.55, y: f.height * 0.72), to: CGPoint(x: f.width * 0.78, y: f.height * 0.5)), label: "drag it here", holdUntilReleased: true)
        case "crowd":
            // QA: marks on things close together; later ones should turn into arrows and labels shouldn't collide.
            main()
            let f = WindowRegistry.shared.metrics.screen.frame
            let c = CursorModel.shared
            let y = f.height * 0.8
            c.draw(.box(CGRect(x: f.width * 0.3, y: y - 20, width: 420, height: 40)), label: "type your question here", holdUntilReleased: true)
            c.draw(.box(CGRect(x: f.width * 0.3 - 10, y: y - 60, width: 300, height: 30)), label: "working folder", holdUntilReleased: true)
            c.draw(.circle(center: CGPoint(x: f.width * 0.3 + 380, y: y), radius: CGSize(width: 30, height: 18)), label: "pick a different model", holdUntilReleased: true)
        case "marks2":
            // QA: the rest of the kit.
            main()
            let f = WindowRegistry.shared.metrics.screen.frame
            let c = CursorModel.shared
            c.draw(.spotlight(CGRect(x: f.width * 0.08, y: f.height * 0.18, width: f.width * 0.5, height: f.height * 0.6)), label: "focus here", holdUntilReleased: true)
            c.draw(.highlight(CGRect(x: f.width * 0.12, y: f.height * 0.25, width: 260, height: 20)), label: "read this", holdUntilReleased: true)
            c.draw(.tap(CGPoint(x: f.width * 0.3, y: f.height * 0.4)), label: "click", holdUntilReleased: true)
            c.draw(.check(center: CGPoint(x: f.width * 0.45, y: f.height * 0.5), size: 36), label: "this one", color: Color(hex: 0x5FD08F), holdUntilReleased: true)
            c.draw(.cross(center: CGPoint(x: f.width * 0.52, y: f.height * 0.62), size: 40), label: "not this", color: Color(hex: 0xF26B6B), holdUntilReleased: true)
            c.draw(.path([CGPoint(x: f.width * 0.15, y: f.height * 0.7), CGPoint(x: f.width * 0.25, y: f.height * 0.6), CGPoint(x: f.width * 0.35, y: f.height * 0.72), CGPoint(x: f.width * 0.45, y: f.height * 0.66)]), label: "this way", holdUntilReleased: true)
            c.draw(.note(CGPoint(x: f.width * 0.62, y: f.height * 0.3)), label: "tip: save before you close the window", holdUntilReleased: true)
        case "draw":
            main()
            let frame = windows.metrics.screen.frame
            CursorModel.shared.draw(around: CGPoint(x: frame.width * 0.3, y: frame.height * 0.45), radius: CGSize(width: 60, height: 40), label: "photos app")
        case "home": main(); app.openHome(agentID: "suggestions")
        case "chat": main(); app.openHome(agentID: "research-buddy")
        case "shippy": main(); app.openHome(agentID: "shippy")
        case "preview": main(); app.openHome(agentID: "research-buddy"); app.previewArtifact = DemoData.competitorBrief
        case "profile": main(); app.openHome(agentID: "research-buddy"); app.profileOpen = true
        case "upgrade": main(); app.openHome(agentID: "suggestions"); app.modal = .upgrade
        case "newbuddy": main(); app.openHome(agentID: "suggestions"); app.modal = .newBuddy
        case "editcharacter": main(); app.openHome(agentID: "research-buddy"); app.modal = .editCharacter("research-buddy")
        case "shortcuts-popover":
            main(); app.openHome(agentID: "suggestions")
            app.after(0.8) { app.showShortcutsPopover = true }
        case "ax-helper":
            setup(.permission(.accessibility))
            app.showAccessibilityHelper = true
            windows.showAccessibilityHelper()
        default:
            if name.hasPrefix("settings-"), let section = SettingsSection(rawValue: String(name.dropFirst("settings-".count))) {
                main()
                app.openSettings(section)
            }
        }
    }
}
