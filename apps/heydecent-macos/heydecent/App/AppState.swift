import AppKit
import AVFoundation
import SwiftUI

enum Phase: String {
    case onboarding   // centered window: welcome → hello
    case notchSetup   // notch cards: live in notch → permissions → all set
    case intro        // founder video next to the cursor
    case tour         // 7-step hands-on tour
    case main         // everyday use
}

enum OnboardingStep: Int, CaseIterable {
    case welcome, source, style, hello
}

enum CharacterStyle: String {
    case dreamyCloud, puffPals
}

enum PermissionStep: Int, CaseIterable {
    case microphone, accessibility, screen
}

enum NotchCard: Equatable {
    case liveInNotch
    case permission(PermissionStep)
    case allSet
    case showAround
}

enum NotchMode: Equatable {
    case idle
    case card(NotchCard)
    case textMode
    case peek
    case home
}

enum VoiceState: Equatable {
    case idle, listening, thinking, speaking

    var title: String {
        switch self {
        case .idle: ""
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        }
    }

    var glow: Color {
        switch self {
        case .idle: .clear
        case .listening: Theme.listening
        case .thinking: Theme.thinking
        case .speaking: Theme.speaking
        }
    }
}

enum TourStep: Int, CaseIterable {
    case hear, talk, curious, draw, circle, type, oneMore
}

enum HomeRoute: Equatable {
    case agent(String)
    case settings(SettingsSection)
}

enum HomeModal: Equatable {
    case upgrade
    case newBuddy
    case editCharacter(String)
    case customConnector
    case whatsNew
    case feedback(isBug: Bool)
    case confirmLogout
    case confirmDelete
    case comingSoon(String)
}

enum ShortcutID: String, CaseIterable {
    case pushToTalk, textMode, dictate, handsFree
}

@Observable
final class AppState {
    static let shared = AppState()

    // MARK: Phase & onboarding
    var phase: Phase = .onboarding
    var onboardingStep: OnboardingStep = .welcome
    var selectedSource: SourceKind?
    var characterStyle: CharacterStyle = .dreamyCloud
    var onboardingVisible = false
    var onboardingFlyAway = false
    var signingIn = false

    // MARK: Notch
    var notchMode: NotchMode = .idle
    var voice: VoiceState = .idle
    var voiceLevels: [CGFloat] = [0.35, 0.6, 0.9, 0.6, 0.35]
    var permissionGranted: Set<PermissionStep> = []
    var permissionOpened: Set<PermissionStep> = []
    var showAccessibilityHelper = false
    var textInput = ""
    var voiceReplies = false

    // MARK: Intro video
    var introVisible = false
    var introCaption = 0
    var introProgress: Double = 0

    // MARK: Tour
    var tourVisible = false
    var tourStep: TourStep = .hear
    var tourCompleted: Set<TourStep> = []
    var tourStatus = "waiting for you..."
    var musicOn = true
    var interviewBubbles: [String] = []
    var interviewIndex = 0
    var interviewFinished = false
    var interviewSpeaking = false
    var interviewTyped = ""
    var heldControl = false
    var heldOption = false

    // MARK: Home
    var agents: [Agent] = []
    var selectedAgentID = "suggestions"
    var homeRoute: HomeRoute = .agent("suggestions")
    var profileOpen = false
    var previewArtifact: Artifact?
    var sidebarCollapsed = false
    var homeSearch = ""
    var showShortcutsPopover = false
    var modal: HomeModal?
    var suggestionIndex = 0
    var acceptedSuggestions: Set<Int> = []
    var chatDraft = ""

    // MARK: Top-right
    var stackIDs: [String] = []
    var stackCollapsed = false
    var toastAgentID: String?
    var toastHistoryOpen = false

    // MARK: Settings
    var showInDock = true { didSet { NSApp.setActivationPolicy(showInDock ? .regular : .accessory) } }
    var showInRecordings = true { didSet { WindowRegistry.shared.applySharing(showInRecordings) } }
    var quickPeek = true
    var speechSpeed: Double = 1.0
    var voiceName = "Cedar"
    var inputDevice = "MacBook Pro Microphone"
    var autoDetectLanguage = true
    var language = "English"
    var languageSearch = ""
    var cursorColor: CursorColor = .blue
    var hideCursor = false
    var agentFolder = "\(Brand.name) default"
    var autoApproveUsage = false
    var alwaysAllowComputerUse = false
    var suggestTasks = true
    var speakOnStartFinish = true
    var showUpdatesBesideCursor = true
    var seeLegacyAgents = false
    var connectedIntegrations: Set<String> = []
    var customConnectors: [String] = []
    var integrationSearch = ""
    var updateCheckState = 0 // 0 idle, 1 checking, 2 up to date
    var micTestActive = false
    var shortcutLabels: [ShortcutID: [String]] = [
        .pushToTalk: ["⌃ control", "⌥ option"],
        .textMode: ["⌃ control", "⌃ control"],
        .dictate: ["⌃ control", "fn"],
        .handsFree: ["⌃ control", "fn", "⌃ control", "fn"],
    ]
    var recordingShortcut: ShortcutID?
    var talksUsed = 0
    var agentMessagesUsed = 0

    // MARK: Live mic level (0...1)
    var micLevel: CGFloat = 0

    private var generation = 0
    private var listeningContextStroke = false

    // MARK: - Derived

    var unreadCount: Int { agents.filter { $0.unread }.count }

    var visibleAgents: [Agent] {
        let q = homeSearch.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return agents }
        return agents.filter { $0.name.lowercased().contains(q) || $0.summary.lowercased().contains(q) }
    }

    func agent(_ id: String?) -> Agent? {
        guard let id else { return nil }
        return agents.first { $0.id == id }
    }

    func updateAgent(_ id: String, _ change: (inout Agent) -> Void) {
        guard let i = agents.firstIndex(where: { $0.id == id }) else { return }
        change(&agents[i])
    }

    var onboardingCardSize: CGSize {
        if phase == .tour {
            return tourStep == .curious ? CGSize(width: 760, height: 594) : CGSize(width: 498, height: 570)
        }
        switch onboardingStep {
        case .welcome: return CGSize(width: 440, height: 326)
        case .source, .style, .hello: return CGSize(width: 440, height: 466)
        }
    }

    // MARK: - Lifecycle

    private static let completedKey = "onboardingCompleted"

    func start() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-resetOnboarding") {
            UserDefaults.standard.removeObject(forKey: Self.completedKey)
        }
        if UserDefaults.standard.bool(forKey: Self.completedKey) {
            enterMain(openHome: false)
        } else {
            beginOnboarding()
        }
    }

    func beginOnboarding() {
        generation += 1
        phase = .onboarding
        onboardingStep = .welcome
        onboardingFlyAway = false
        selectedSource = nil
        agents = []
        stackIDs = []
        toastAgentID = nil
        notchMode = .idle
        tourVisible = false
        introVisible = false
        onboardingVisible = true
        WindowRegistry.shared.showOnboarding()
    }

    // MARK: - Phase A

    func signIn() {
        signingIn = true
        after(0.9) { [self] in
            signingIn = false
            onboardingStep = .source
        }
    }

    func pickSource(_ source: SourceKind) {
        selectedSource = source
        after(0.25) { [self] in onboardingStep = .style }
    }

    func onboardingBack() {
        guard let prev = OnboardingStep(rawValue: onboardingStep.rawValue - 1) else { return }
        onboardingStep = prev
    }

    func giveMeAHome() {
        withAnimation(.easeIn(duration: 0.5)) { onboardingFlyAway = true }
        after(0.5) { [self] in
            onboardingVisible = false
            WindowRegistry.shared.hideOnboarding()
            phase = .notchSetup
            withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) {
                notchMode = .card(.liveInNotch)
            }
        }
    }

    // MARK: - Phase B (notch setup)

    func letsStart() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
            notchMode = .card(.permission(.microphone))
        }
    }

    func permissionAction(_ step: PermissionStep) {
        switch step {
        case .microphone:
            if permissionOpened.contains(.microphone) {
                advancePermission(from: .microphone)
                return
            }
            permissionOpened.insert(.microphone)
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    let app = AppState.shared
                    if granted { app.permissionGranted.insert(.microphone) }
                    app.advancePermission(from: .microphone)
                }
            }
        case .accessibility:
            if permissionOpened.contains(.accessibility) {
                advancePermission(from: .accessibility)
                return
            }
            permissionOpened.insert(.accessibility)
            SystemSettings.open(.accessibility)
            showAccessibilityHelper = true
            WindowRegistry.shared.showAccessibilityHelper()
            pollAccessibility(generation: generation)
        case .screen:
            if permissionOpened.contains(.screen) {
                advancePermission(from: .screen)
                return
            }
            permissionOpened.insert(.screen)
            if CGPreflightScreenCaptureAccess() {
                permissionGranted.insert(.screen)
                advancePermission(from: .screen)
            } else {
                _ = CGRequestScreenCaptureAccess()
                SystemSettings.open(.screenRecording)
            }
        }
    }

    func skipPermission(_ step: PermissionStep) {
        advancePermission(from: step)
    }

    private func pollAccessibility(generation gen: Int) {
        after(1.0) { [self] in
            guard gen == generation, notchMode == .card(.permission(.accessibility)) else { return }
            if AXIsProcessTrusted() {
                permissionGranted.insert(.accessibility)
                advancePermission(from: .accessibility)
            } else {
                pollAccessibility(generation: gen)
            }
        }
    }

    private func advancePermission(from step: PermissionStep) {
        if step == .accessibility {
            showAccessibilityHelper = false
            WindowRegistry.shared.hideAccessibilityHelper()
        }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
            if let next = PermissionStep(rawValue: step.rawValue + 1) {
                notchMode = .card(.permission(next))
            } else {
                notchMode = .card(.allSet)
            }
        }
    }

    func meet() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { notchMode = .idle }
        phase = .intro
        startIntro()
    }

    // MARK: - Phase C (intro video)

    func startIntro() {
        generation += 1
        let gen = generation
        introCaption = 0
        introProgress = 0
        WindowRegistry.shared.showIntro()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { introVisible = true }
        let duration = 15.0
        let steps = 150
        for i in 1...steps {
            after(duration * Double(i) / Double(steps)) { [self] in
                guard gen == generation, introVisible else { return }
                introProgress = Double(i) / Double(steps)
                let caption = min(DemoData.introCaptions.count - 1, Int(introProgress * Double(DemoData.introCaptions.count)))
                if caption != introCaption {
                    withAnimation(.easeOut(duration: 0.2)) { introCaption = caption }
                }
                if i == steps { finishIntro() }
            }
        }
        after(6) { [self] in
            guard gen == generation else { return }
            spawnAgent("shippy")
        }
        after(9) { [self] in
            guard gen == generation else { return }
            spawnAgent("research-buddy")
        }
    }

    func skipIntro() {
        finishIntro()
    }

    private func finishIntro() {
        guard introVisible else { return }
        generation += 1
        withAnimation(.easeIn(duration: 0.25)) { introVisible = false }
        after(0.3) { WindowRegistry.shared.hideIntro() }
        spawnAgent("shippy")
        spawnAgent("research-buddy")
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            notchMode = .card(.showAround)
        }
        after(0.6) { [self] in showToast("shippy") }
    }

    private func spawnAgent(_ id: String) {
        guard !agents.contains(where: { $0.id == id }), let a = DemoData.agents().first(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) {
            agents.append(a)
            if a.unread { stackIDs.append(id) }
        }
    }

    func showMeAround() {
        toastAgentID = nil
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { notchMode = .idle }
        startTour()
    }

    // MARK: - Phase D (tour)

    func startTour() {
        phase = .tour
        tourStep = .hear
        tourCompleted = []
        tourStatus = "waiting for you..."
        resetInterview()
        onboardingFlyAway = false
        tourVisible = true
        onboardingVisible = true
        WindowRegistry.shared.showOnboarding()
        MicMonitor.shared.start()
    }

    /// Tour steps in order. Without Buddies there's no interview and no "one more thing" reveal.
    var tourSteps: [TourStep] {
        Features.buddies ? TourStep.allCases : [.hear, .talk, .draw, .circle, .type]
    }

    var tourStepIndex: Int { tourSteps.firstIndex(of: tourStep) ?? 0 }
    var isLastTourStep: Bool { tourStep == tourSteps.last }

    func tourNext() {
        let i = tourStepIndex
        guard i + 1 < tourSteps.count else {
            finishTour()
            return
        }
        goToTour(tourSteps[i + 1])
    }

    func tourBack() {
        let i = tourStepIndex
        guard i > 0 else { return }
        goToTour(tourSteps[i - 1])
    }

    private func goToTour(_ step: TourStep) {
        CursorModel.shared.clearAnnotation()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { tourStep = step }
        tourStatus = "waiting for you..."
        if step == .curious, interviewBubbles.isEmpty { startInterview() }
        if step == .type, notchMode == .textMode { closeTextMode() }
    }

    func skipTour() {
        finishTour()
    }

    func finishTour() {
        tourVisible = false
        onboardingVisible = false
        WindowRegistry.shared.hideOnboarding()
        CursorModel.shared.clearAnnotation()
        UserDefaults.standard.set(true, forKey: Self.completedKey)
        enterMain(openHome: true)
        after(0.8) {
            CursorModel.shared.say("(^_^)v hold control + option and i'll help you with anything", hold: 5)
        }
    }

    func enterMain(openHome: Bool) {
        phase = .main
        let all = DemoData.agents()
        // Keep anything created during onboarding, add the rest.
        for a in all where !agents.contains(where: { $0.id == a.id }) {
            agents.append(a)
        }
        agents.sort { a, b in
            (all.firstIndex(where: { $0.id == a.id }) ?? 0) < (all.firstIndex(where: { $0.id == b.id }) ?? 0)
        }
        stackIDs = agents.filter { $0.unread }.map(\.id)
        if openHome { self.openHome(agentID: "suggestions") }
        MicMonitor.shared.stop()
    }

    // Interview

    private func resetInterview() {
        interviewBubbles = []
        interviewIndex = 0
        interviewFinished = false
        interviewSpeaking = false
        interviewTyped = ""
    }

    func startInterview() {
        resetInterview()
        let intro = [
            "So, I'm \(Brand.name)!",
            "I'm here to help you make your first business, launch that side project, or just help out with your job.",
            "I'm totally just curious, I have four quick questions.",
            DemoData.interviewQuestions[0],
        ]
        speakBubbles(intro)
    }

    private func speakBubbles(_ lines: [String], then: (() -> Void)? = nil) {
        interviewSpeaking = true
        voice = .speaking
        let gen = generation
        for (i, line) in lines.enumerated() {
            after(0.15 + Double(i) * 0.9) { [self] in
                guard gen == generation else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    interviewBubbles.append(line)
                    if interviewBubbles.count > 5 { interviewBubbles.removeFirst(interviewBubbles.count - 5) }
                }
            }
        }
        after(0.15 + Double(lines.count) * 0.9) { [self] in
            guard gen == generation else { return }
            interviewSpeaking = false
            if voice == .speaking { voice = .idle }
            then?()
        }
    }

    func answerInterview(_ text: String) {
        guard !interviewFinished, !interviewSpeaking else { return }
        let i = interviewIndex
        interviewTyped = ""
        withAnimation(.easeOut(duration: 0.2)) { interviewBubbles = [] }
        voice = .thinking
        after(0.8) { [self] in
            if i + 1 < DemoData.interviewQuestions.count {
                interviewIndex = i + 1
                speakBubbles([DemoData.interviewAcks[i], DemoData.interviewQuestions[i + 1]])
            } else {
                speakBubbles([
                    "Nice, you've got a remix mindset.",
                    "You keep aiming for a friendly and professional feel, which is a strong compass.",
                    "Thanks for sharing this.",
                    "I'll set things up in the background while you explore the rest.",
                ]) { [self] in
                    interviewFinished = true
                    tourCompleted.insert(.curious)
                    for id in ["build-desk", "market-radar", "vibe-lab"] { spawnAgentQuietly(id) }
                }
            }
        }
        _ = text
    }

    private func spawnAgentQuietly(_ id: String) {
        guard !agents.contains(where: { $0.id == id }), let a = DemoData.agents().first(where: { $0.id == id }) else { return }
        agents.append(a)
    }

    // MARK: - Voice (push to talk, simulated)

    var pushToTalkAllowed: Bool {
        switch phase {
        case .tour, .main: return true
        default: return false
        }
    }

    func pushToTalkBegan() {
        guard pushToTalkAllowed else { return }
        if phase == .tour, tourStep == .curious, interviewSpeaking || interviewFinished { return }
        if phase == .tour, tourStep == .oneMore { return }
        generation += 1
        CursorModel.shared.clearAnnotation()
        CursorModel.shared.beginStroke()
        CursorModel.shared.mode = .listening
        voice = .listening
        tourStatus = "listening..."
        MicMonitor.shared.start()
    }

    func pushToTalkEnded() {
        guard voice == .listening else { return }
        let stroke = CursorModel.shared.endStroke()
        let drewCircle = stroke > 140
        if phase == .main { talksUsed = min(25, talksUsed + 1) }
        if phase == .main, !micTestActive { MicMonitor.shared.stop() }
        think { [self] in
            switch (phase, tourStep) {
            case (.tour, .talk):
                tourStatus = "speaking..."
                speak("nice to meet you, \(DemoData.firstName.lowercased()) (^‿^)") { [self] in
                    tourCompleted.insert(.talk)
                    tourStatus = "nice! hit continue"
                }
            case (.tour, .curious):
                answerInterview(DemoData.interviewDemoAnswers[min(interviewIndex, DemoData.interviewDemoAnswers.count - 1)])
            case (.tour, .draw):
                tourStatus = "speaking..."
                speak("found something. watch this (ˆ▽ˆ)") { [self] in
                    WindowRegistry.shared.drawTourAnnotation()
                    tourCompleted.insert(.draw)
                    tourStatus = "nice! hit continue"
                }
            case (.tour, .circle):
                if drewCircle {
                    speak("nice circle! that's how you point at anything and ask about it.") { [self] in
                        tourCompleted.insert(.circle)
                    }
                } else {
                    speak("try drawing a little loop with the mouse while you hold the keys")
                }
            case (.tour, _):
                speak("i heard you! hit continue when you're ready (^_^)")
            default:
                if drewCircle {
                    speak("got it. that circled bit looks like a good place to start (ˆ▽ˆ)")
                } else {
                    speak(DemoData.mainReplies[talksUsed % DemoData.mainReplies.count])
                }
            }
        }
    }

    private func think(_ then: @escaping () -> Void) {
        let gen = generation
        voice = .thinking
        CursorModel.shared.mode = .thinking
        if phase == .tour, tourStep != .curious { tourStatus = "thinking..." }
        after(1.0) { [self] in
            guard gen == generation else { return }
            then()
        }
    }

    /// Streams `text` into the cursor bubble while the notch shows Speaking.
    func speak(_ text: String, then: (() -> Void)? = nil) {
        let gen = generation
        voice = .speaking
        CursorModel.shared.mode = .pointer
        let duration = CursorModel.shared.say(text, hold: 3.5)
        after(duration + 0.4) { [self] in
            guard gen == generation else { return }
            voice = .idle
            then?()
        }
    }

    // MARK: - Text mode

    func controlDoubleTapped() {
        guard pushToTalkAllowed else { return }
        if notchMode == .textMode {
            closeTextMode()
            return
        }
        if notchMode == .home || notchMode == .peek { return }
        openTextMode()
        if phase == .tour, tourStep == .type {
            tourCompleted.insert(.type)
            after(0.4) {
                CursorModel.shared.say("found it. that box is always a double-tap away (ˆ▽ˆ)", hold: 4)
            }
        }
    }

    func openTextMode() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { notchMode = .textMode }
        WindowRegistry.shared.focusNotch()
    }

    func closeTextMode() {
        withAnimation(.spring(response: 0.32, dampingFraction: 1.0)) { notchMode = .idle }
        textInput = ""
    }

    func submitText() {
        let text = textInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        closeTextMode()
        generation += 1
        if phase == .main { talksUsed = min(25, talksUsed + 1) }
        let lower = text.lowercased()
        let wantsDrawing = ["draw", "show", "where", "point", "circle"].contains { lower.contains($0) }
        think { [self] in
            if wantsDrawing {
                // Demo of the AI drawing on screen. With a backend, a vision model picks the target.
                speak("here! watch this (ˆ▽ˆ)") {
                    WindowRegistry.shared.drawDemoAnnotation()
                }
            } else {
                speak(DemoData.mainReplies[(talksUsed + text.count) % DemoData.mainReplies.count])
            }
        }
    }

    // MARK: - Notch / Home navigation

    func notchClicked() {
        guard phase == .main else { return }
        switch notchMode {
        case .idle, .peek: openHome(agentID: firstUnreadOrSuggestions)
        default: break
        }
    }

    var firstUnreadOrSuggestions: String {
        agents.first(where: { $0.unread })?.id ?? "suggestions"
    }

    func openPeek() {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { notchMode = .peek }
    }

    func closePeek() {
        guard notchMode == .peek else { return }
        // Collapse back into the notch without overshoot.
        withAnimation(.spring(response: 0.34, dampingFraction: 1.0)) { notchMode = .idle }
    }

    func openHome(agentID: String) {
        selectAgent(agentID)
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { notchMode = .home }
        WindowRegistry.shared.focusNotch()
    }

    func openSettings(_ section: SettingsSection = .general) {
        if notchMode != .home {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { notchMode = .home }
            WindowRegistry.shared.focusNotch()
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            homeRoute = .settings(section)
            profileOpen = false
            previewArtifact = nil
        }
    }

    func closeHome() {
        modal = nil
        showShortcutsPopover = false
        withAnimation(.spring(response: 0.36, dampingFraction: 1.0)) { notchMode = .idle }
    }

    func selectAgent(_ id: String) {
        selectedAgentID = id
        previewArtifact = nil
        profileOpen = false
        homeRoute = .agent(id)
        if id != "suggestions" {
            updateAgent(id) { $0.unread = false }
            stackIDs.removeAll { $0 == id }
            if toastAgentID == id { toastAgentID = nil }
        }
    }

    // MARK: - Suggestions

    func respondToSuggestion(accept: Bool) {
        if accept {
            acceptedSuggestions.insert(suggestionIndex)
            let s = DemoData.suggestions[suggestionIndex]
            if let id = agents.first(where: { $0.name == s.agentName })?.id {
                updateAgent(id) {
                    $0.status = .working
                    $0.messages.append(ChatMessage(role: .agent, text: "On it! \(s.title)."))
                    $0.latestUpdate = "Working on it now."
                }
            }
            agentMessagesUsed = min(25, agentMessagesUsed + 1)
            CursorModel.shared.say("on it! i'll ping you when it's done (ˆ▽ˆ)", hold: 3)
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            suggestionIndex = (suggestionIndex + 1) % DemoData.suggestions.count
        }
        updateAgent("suggestions") { $0.badge = max(0, 3 - acceptedSuggestions.count) }
    }

    // MARK: - Chat

    func sendChat(to id: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        agentMessagesUsed = min(25, agentMessagesUsed + 1)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            updateAgent(id) {
                $0.messages.append(ChatMessage(role: .user, text: trimmed))
                $0.messages.append(ChatMessage(role: .activity, text: "Working on it…"))
                $0.status = .working
            }
        }
        after(1.6) { [self] in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                updateAgent(id) {
                    if let i = $0.messages.lastIndex(where: { $0.role == .activity }) { $0.messages.remove(at: i) }
                    $0.messages.append(ChatMessage(role: .agent, text: "Got it. I'll take care of “\(trimmed)” and drop the result here when it's ready."))
                    $0.status = .done
                    $0.latestUpdate = "I'll take care of “\(trimmed)”."
                }
            }
        }
    }

    // MARK: - Top-right toast

    func showToast(_ id: String) {
        toastHistoryOpen = false
        withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) { toastAgentID = id }
    }

    func dismissToast() {
        withAnimation(.easeIn(duration: 0.18)) { toastAgentID = nil }
    }

    func markRead(_ id: String) {
        updateAgent(id) { $0.unread = false }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { stackIDs.removeAll { $0 == id } }
    }

    // MARK: - Settings actions

    func checkForUpdates() {
        updateCheckState = 1
        after(1.4) { [self] in
            updateCheckState = 2
            after(3) { [self] in updateCheckState = 0 }
        }
    }

    func replayTour() {
        modal = nil
        closeHome()
        generation += 1
        toastAgentID = nil
        phase = .intro
        startIntro()
    }

    func logOut() {
        modal = nil
        closeHome()
        UserDefaults.standard.removeObject(forKey: Self.completedKey)
        after(0.4) { [self] in beginOnboarding() }
    }

    func testMicrophone() {
        micTestActive = true
        MicMonitor.shared.start()
        after(6) { [self] in
            micTestActive = false
            if voice != .listening, phase == .main { MicMonitor.shared.stop() }
        }
    }

    // MARK: - Animation tick (60 Hz, driven by the mouse tracker)

    private var tickCount = 0

    func tick() {
        tickCount += 1
        guard tickCount % 4 == 0 else { return }
        let meterVisible = voice == .listening || (phase == .tour && tourStep == .hear) || micTestActive
        if !MicMonitor.shared.isRunningReal {
            // Simulated level so the meters still move without mic access.
            let target: CGFloat = meterVisible ? CGFloat.random(in: 0.25...0.85) : 0
            let next = micLevel * 0.5 + target * 0.5
            if abs(next - micLevel) > 0.01 { micLevel = next } else if micLevel != target, target == 0 { micLevel = 0 }
        }
        // Bars only matter while a voice state is showing; don't redraw the notch otherwise.
        guard voice != .idle || interviewSpeaking else { return }
        let base: CGFloat
        switch voice {
        case .listening: base = max(0.25, micLevel * 1.4)
        case .speaking: base = 0.75
        default: base = 0.3
        }
        voiceLevels = voiceLevels.indices.map { i in
            let center = 1 - abs(CGFloat(i) - 2) * 0.22
            return min(1, max(0.2, base * center * CGFloat.random(in: 0.55...1.15)))
        }
    }

    // MARK: - Helpers

    func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { work() }
    }
}

enum SystemSettings {
    enum Pane {
        case accessibility, screenRecording, microphone, filesAndFolders
    }

    static func open(_ pane: Pane) {
        let anchor: String
        switch pane {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .microphone: anchor = "Privacy_Microphone"
        case .filesAndFolders: anchor = "Privacy_FilesAndFolders"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
