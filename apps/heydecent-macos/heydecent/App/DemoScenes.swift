import AppKit
import AVFoundation

/// Jump straight to any screen for demos and visual QA:
/// `open heydecent.app --args -scene home` (see `all` for names).
enum DemoScenes {
    static let all = [
        "welcome", "hello",
        "live", "perm-mic", "perm-ax", "perm-screen", "allset",
        "tour1", "tour2", "tour3", "tour4", "tour5", "tour6", "tour7",
        "main", "badge", "listening", "thinking", "speaking", "textmode", "peek", "toast", "draw",
        "home", "chat", "preview", "profile", "shippy",
        "upgrade", "newbuddy", "editcharacter", "shortcuts-popover",
    ] + SettingsSection.allCases.map { "settings-\($0.rawValue)" }

    static func applyLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        // QA: type a question as if in text mode (spoken aloud): `-ask "where is the apple menu"`.
        if let i = args.firstIndex(of: "-ask"), i + 1 < args.count {
            let text = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                Brain.shared.ask(text, speakAloud: true)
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
        case "peek": main(); app.openPeek()
        case "toast": main(); app.showToast("research-buddy")
        case "draw-buddies":
            main()
            app.after(0.5) { windows.drawDemoAnnotation() }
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
