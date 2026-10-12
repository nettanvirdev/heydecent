import AppKit
import AVFoundation
import SwiftUI

enum Phase: String {
    case onboarding   // centered window: welcome → hello
    case notchSetup   // notch cards: live in notch → permissions → all set
    case tour         // 7-step hands-on tour
    case main         // everyday use
}

enum OnboardingStep: Int, CaseIterable {
    case welcome, hello
}

/// The mascot look. Always Dreamy Cloud (the style picker was removed from setup; Puff Pals art is kept in Mascots).
enum CharacterStyle: String {
    case dreamyCloud, puffPals
}

enum PermissionStep: Int, CaseIterable, Hashable {
    case microphone, accessibility, screen
}

enum NotchCard: Hashable {
    case liveInNotch
    case permission(PermissionStep)
    case allSet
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
        case .listening: AppState.shared.dictationActive ? "Dictating" : "Listening"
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
    /// The main session's conversation.
    case chat
    /// A temporary (agent) session.
    case session(UUID)

    /// A conversation route (main or agent session): shows the chat sidebar.
    var isChat: Bool {
        switch self {
        case .chat, .session: true
        default: false
        }
    }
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
    case confirmClearHistory
    /// Start an agent task by hand.
    case newAgentTask
    /// Delete an agent session that's still running.
    case confirmDeleteSession(UUID)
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
    let characterStyle: CharacterStyle = .dreamyCloud
    var onboardingVisible = false
    var onboardingFlyAway = false
    var signingIn = false

    // MARK: Notch
    var notchMode: NotchMode = .idle
    var voice: VoiceState = .idle {
        didSet {
            if phase == .tour, voice == .speaking, oldValue != .speaking, tourStep != .curious { tourStatus = "speaking..." }
        }
    }
    var voiceLevels: [CGFloat] = [0.35, 0.6, 0.9, 0.6, 0.35]
    var permissionGranted: Set<PermissionStep> = []
    var permissionOpened: Set<PermissionStep> = []
    var showAccessibilityHelper = false
    var textInput = ""
    /// Speak text-mode replies out loud (the speaker toggle in the text box).
    var voiceReplies = true { didSet { UserDefaults.standard.set(voiceReplies, forKey: "settings.speakTypedReplies") } }
    /// Hold-to-dictate (or hands-free dictation) is running.
    var dictationActive = false
    var handsFreeDictation = false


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
    var homeRoute: HomeRoute = .agent("suggestions") {
        didSet { if case .settings(let section) = homeRoute { lastSettingsSection = section } }
    }
    /// The settings page you were last on; reopening Settings from the notch goes back there.
    var lastSettingsSection: SettingsSection = .general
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
    var showInDock = true {
        didSet {
            NSApp.setActivationPolicy(showInDock ? .regular : .accessory)
            UserDefaults.standard.set(showInDock, forKey: "settings.showInDock")
        }
    }
    var showInRecordings = true {
        didSet {
            WindowRegistry.shared.applySharing(showInRecordings)
            UserDefaults.standard.set(showInRecordings, forKey: "settings.showInRecordings")
        }
    }
    var quickPeek = true
    var autoDetectLanguage = true
    var language = "English"
    var languageSearch = ""
    var cursorColor: CursorColor = .blue { didSet { UserDefaults.standard.set(cursorColor.rawValue, forKey: "settings.cursorColor") } }
    var hideCursor = false { didSet { UserDefaults.standard.set(hideCursor, forKey: "settings.hideCursor") } }
    var cursorStyle: CursorStyle = .classic { didSet { UserDefaults.standard.set(cursorStyle.rawValue, forKey: "settings.cursorStyle") } }
    var cursorSize: CursorSize = .small { didSet { UserDefaults.standard.set(cursorSize.rawValue, forKey: "settings.cursorSize") } }
    /// The uploaded cursor image, if any.
    var customCursorImage: NSImage? = CustomCursor.load()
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
    static let defaultShortcutLabels: [ShortcutID: [String]] = [
        .pushToTalk: ["⌃ control", "⌥ option"],
        .textMode: ["⌃ control", "⌃ control"],
        .dictate: ["⌃ control", "fn"],
        .handsFree: ["⌃ control", "fn", "⌃ control", "fn"],
    ]
    /// Key labels per shortcut. The keys `InputMonitor` listens for are derived from these.
    var shortcutLabels: [ShortcutID: [String]] = AppState.defaultShortcutLabels {
        didSet {
            let raw = Dictionary(uniqueKeysWithValues: shortcutLabels.map { ($0.key.rawValue, $0.value) })
            UserDefaults.standard.set(raw, forKey: "settings.shortcuts")
        }
    }

    /// The modifier set a shortcut uses (text mode / hands-free repeat it).
    func shortcutFlags(_ id: ShortcutID) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for label in shortcutLabels[id] ?? [] {
            if label.contains("control") { flags.insert(.control) }
            if label.contains("option") { flags.insert(.option) }
            if label.contains("shift") { flags.insert(.shift) }
            if label.contains("command") { flags.insert(.command) }
            if label == "fn" { flags.insert(.function) }
        }
        return flags
    }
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
        case .welcome, .hello: return CGSize(width: 432, height: 372)
        }
    }

    // MARK: - Lifecycle

    private static let completedKey = "onboardingCompleted"
    /// Which notch setup card to come back to if the app quits mid-setup (Screen Recording makes macOS
    /// quit and reopen the app). Permission raw value, or `allSetSpot`.
    private static let resumeKey = "setup.resumeAt"
    private static let allSetSpot = 99

    private func loadSettings() {
        let d = UserDefaults.standard
        if d.object(forKey: "settings.showInDock") != nil { showInDock = d.bool(forKey: "settings.showInDock") }
        if d.object(forKey: "settings.showInRecordings") != nil { showInRecordings = d.bool(forKey: "settings.showInRecordings") }
        voiceReplies = d.object(forKey: "settings.speakTypedReplies") as? Bool ?? true
        hideCursor = d.bool(forKey: "settings.hideCursor")
        if let c = d.string(forKey: "settings.cursorColor").flatMap(CursorColor.init(rawValue:)) { cursorColor = c }
        if let s = d.string(forKey: "settings.cursorStyle").flatMap(CursorStyle.init(rawValue:)) { cursorStyle = s }
        if let s = d.string(forKey: "settings.cursorSize").flatMap(CursorSize.init(rawValue:)) { cursorSize = s }
        if cursorStyle == .custom, customCursorImage == nil { cursorStyle = .classic }
        if let raw = d.dictionary(forKey: "settings.shortcuts") as? [String: [String]] {
            var labels = AppState.defaultShortcutLabels
            for (k, v) in raw { if let id = ShortcutID(rawValue: k), !v.isEmpty { labels[id] = v } }
            shortcutLabels = labels
        }
    }

    func start() {
        loadSettings()
        Brain.shared.start()
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-resetOnboarding") {
            UserDefaults.standard.removeObject(forKey: Self.completedKey)
            UserDefaults.standard.removeObject(forKey: Self.resumeKey)
        }
        if UserDefaults.standard.bool(forKey: Self.completedKey) {
            enterMain(openHome: false)
        } else if UserDefaults.standard.object(forKey: Self.resumeKey) != nil {
            resumeSetup(at: UserDefaults.standard.integer(forKey: Self.resumeKey))
        } else {
            beginOnboarding()
        }
    }

    /// Back on the notch card setup stopped at. Steps already allowed are skipped.
    private func resumeSetup(at spot: Int) {
        phase = .notchSetup
        var card: NotchCard = .allSet
        if spot != Self.allSetSpot, var step = PermissionStep(rawValue: spot) {
            while isAllowed(step), let next = PermissionStep(rawValue: step.rawValue + 1) { step = next }
            card = isAllowed(step) ? .allSet : .permission(step)
        }
        for step in PermissionStep.allCases where isAllowed(step) { permissionGranted.insert(step) }
        after(0.6) { [self] in
            withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { notchMode = .card(card) }
            saveSetupSpot(card)
        }
    }

    private func isAllowed(_ step: PermissionStep) -> Bool {
        switch step {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: AXIsProcessTrusted()
        case .screen: CGPreflightScreenCaptureAccess()
        }
    }

    private func saveSetupSpot(_ card: NotchCard?) {
        let d = UserDefaults.standard
        switch card {
        case .permission(let step): d.set(step.rawValue, forKey: Self.resumeKey)
        case .allSet: d.set(Self.allSetSpot, forKey: Self.resumeKey)
        default: d.removeObject(forKey: Self.resumeKey)
        }
    }

    /// True while macOS may quit HeyDecent to apply Screen Recording; the app reopens itself then.
    var relaunchOnQuit: Bool {
        phase == .notchSetup && notchMode == .card(.permission(.screen)) && permissionOpened.contains(.screen)
    }

    func beginOnboarding() {
        generation += 1
        saveSetupSpot(nil)
        phase = .onboarding
        onboardingStep = .welcome
        onboardingFlyAway = false
        agents = []
        stackIDs = []
        toastAgentID = nil
        notchMode = .idle
        tourVisible = false
        onboardingVisible = true
        WindowRegistry.shared.showOnboarding()
    }

    // MARK: - Phase A

    func signIn() {
        signingIn = true
        after(0.9) { [self] in
            signingIn = false
            onboardingStep = .hello
        }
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
        saveSetupSpot(.permission(.microphone))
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
                pollScreen(generation: generation)
            }
        }
    }

    /// Moves on by itself if macOS applies Screen Recording without a relaunch.
    private func pollScreen(generation gen: Int) {
        after(1.0) { [self] in
            guard gen == generation, notchMode == .card(.permission(.screen)) else { return }
            if CGPreflightScreenCaptureAccess() {
                permissionGranted.insert(.screen)
                advancePermission(from: .screen)
            } else {
                pollScreen(generation: gen)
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
        let card: NotchCard = PermissionStep(rawValue: step.rawValue + 1).map { .permission($0) } ?? .allSet
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { notchMode = .card(card) }
        saveSetupSpot(card)
    }

    /// "Meet HeyDecent" on the All set card: straight into the hands-on tour.
    func meet() {
        saveSetupSpot(nil)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { notchMode = .idle }
        if Features.buddies {
            spawnAgent("shippy")
            spawnAgent("research-buddy")
        }
        startTour()
    }

    private func spawnAgent(_ id: String) {
        guard !agents.contains(where: { $0.id == id }), let a = DemoData.agents().first(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) {
            agents.append(a)
            if a.unread { stackIDs.append(id) }
        }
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
        enterMain(openHome: Features.buddies)
        after(0.8) { [self] in
            speak("(^_^)v hold control + option and i'll help you with anything")
        }
    }

    func enterMain(openHome: Bool) {
        phase = .main
        guard Features.buddies else {
            agents = []
            stackIDs = []
            MicMonitor.shared.stop()
            return
        }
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

    // MARK: - Voice (push to talk)

    var pushToTalkAllowed: Bool {
        switch phase {
        case .tour, .main: return true
        default: return false
        }
    }

    func pushToTalkBegan() {
        guard pushToTalkAllowed, !dictationActive else { return }
        if phase == .tour, tourStep == .curious, interviewSpeaking || interviewFinished { return }
        if phase == .tour, tourStep == .oneMore { return }
        generation += 1
        CursorModel.shared.clearAnnotation()
        CursorModel.shared.hideBubble()
        CursorModel.shared.beginStroke()
        CursorModel.shared.mode = .listening
        voice = .listening
        tourStatus = "listening..."
        if phase == .tour, tourStep == .curious {
            // The interview stays scripted (it creates Buddies).
            MicMonitor.shared.start()
            return
        }
        Brain.shared.beginListening()
    }

    func pushToTalkEnded() {
        guard voice == .listening, !dictationActive else { return }
        let length = CursorModel.shared.endStroke()
        let path = CursorModel.shared.lastDrawnPath
        let loop = length > 140 ? (Self.extractLoop(path) ?? []) : []
        if phase == .main, !micTestActive { MicMonitor.shared.stop() }

        if phase == .tour, tourStep == .curious {
            think { [self] in
                answerInterview(DemoData.interviewDemoAnswers[min(interviewIndex, DemoData.interviewDemoAnswers.count - 1)])
            }
            return
        }
        if phase == .tour, tourStep == .circle, loop.isEmpty {
            Brain.shared.cancelListening()
            voice = .idle
            CursorModel.shared.mode = .pointer
            tourStatus = "waiting for you..."
            speak("try drawing a little loop with the mouse while you hold the keys")
            return
        }
        voice = .thinking
        CursorModel.shared.mode = .thinking
        if phase == .tour { tourStatus = "thinking..." }
        let step: TourStep? = phase == .tour ? tourStep : nil
        Brain.shared.endListening(loop: loop, tourHint: tourHint(step), observer: turnObserver(step))
    }

    /// The loop the user drew, without the mouse travel before or after it.
    /// Finds the largest stretch of the path that comes back to where it started; falls back to the
    /// whole path when it circles around without quite closing. Nil for plain sweeps of the mouse.
    static func extractLoop(_ path: [CGPoint]) -> [CGPoint]? {
        guard path.count > 8 else { return nil }
        var cumulative: [CGFloat] = [0]
        for i in 1..<path.count {
            cumulative.append(cumulative[i - 1] + hypot(path[i].x - path[i - 1].x, path[i].y - path[i - 1].y))
        }
        var best: (start: Int, end: Int, length: CGFloat)?
        for end in stride(from: path.count - 1, through: 8, by: -1) {
            // The earliest point the path comes back to gives the biggest loop ending here.
            for start in 0..<(end - 8) where hypot(path[end].x - path[start].x, path[end].y - path[start].y) < 24 {
                let length = cumulative[end] - cumulative[start]
                if length > 120, length > (best?.length ?? 0) { best = (start, end, length) }
                break
            }
        }
        if let best {
            let loop = Array(path[best.start...best.end])
            let xs = loop.map(\.x), ys = loop.map(\.y)
            if min(xs.max()! - xs.min()!, ys.max()! - ys.min()!) > 18 { return loop }
        }
        return isLoop(path) ? path : nil
    }

    /// True when a drawn path roughly closes on itself (a circle/loop), not just a sweep of the mouse.
    static func isLoop(_ path: [CGPoint]) -> Bool {
        guard path.count > 8, let first = path.first, let last = path.last else { return false }
        let xs = path.map(\.x), ys = path.map(\.y)
        let w = (xs.max() ?? 0) - (xs.min() ?? 0), h = (ys.max() ?? 0) - (ys.min() ?? 0)
        guard min(w, h) > 24 else { return false }  // a line, not a loop
        // Ends near where it started, relative to its size…
        if hypot(last.x - first.x, last.y - first.y) < 0.45 * max(w, h) { return true }
        // …or turns most of the way around its center.
        let cx = (xs.max()! + xs.min()!) / 2, cy = (ys.max()! + ys.min()!) / 2
        var total: CGFloat = 0
        for i in 1..<path.count {
            let a = atan2(path[i - 1].y - cy, path[i - 1].x - cx), b = atan2(path[i].y - cy, path[i].x - cx)
            var d = b - a
            if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
            total += d
        }
        return abs(total) > 1.5 * .pi
    }

    /// Extra instructions for the brain during the hands-on tour.
    private func tourHint(_ step: TourStep?) -> String? {
        guard let step else { return nil }
        switch step {
        case .talk:
            return "Onboarding tour: they were asked to say hi or tell you their name. Greet them back warmly in one short sentence, using their name if they said it."
        case .draw:
            return "Onboarding tour: they asked you to find and draw something interesting on their screen. Pick one genuinely interesting or useful thing you can see, point at it with a tag, and say one short sentence about it."
        case .circle:
            return "Onboarding tour: they're trying circle-to-ask. Answer about what's inside the blue loop in one or two short sentences."
        default:
            return "Onboarding tour in progress. Keep it to one short sentence."
        }
    }

    private func turnObserver(_ step: TourStep?) -> TurnObserver {
        var observer = TurnObserver()
        observer.onPointed = { [self] in
            if phase == .tour, step == .draw { tourCompleted.insert(.draw) }
        }
        observer.onFinished = { [self] ok, pointed in
            guard phase == .tour, let step, tourStep == step else { return }
            switch step {
            case .talk:
                if ok { tourCompleted.insert(.talk) }
                tourStatus = ok ? "nice! hit continue" : "waiting for you..."
            case .draw:
                if pointed { tourStatus = "nice! hit continue" } else { tourStatus = ok ? "ask me to draw something on your screen" : "waiting for you..." }
            case .circle:
                if ok { tourCompleted.insert(.circle) }
                tourStatus = ok ? "nice! hit continue" : "waiting for you..."
            default:
                tourStatus = "waiting for you..."
            }
        }
        return observer
    }

    /// Scripted beat used by the interview (which stays on demo data with Buddies).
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

    /// Says a fixed line out loud with the current voice, synced to the cursor bubble.
    func speak(_ text: String, then: (() -> Void)? = nil) {
        CursorModel.shared.mode = .pointer
        Brain.shared.say(text, then: then)
    }

    // MARK: - Dictation (hold ⌃ fn, or tap it twice for hands-free)

    func dictationBegan(handsFree: Bool = false) {
        guard phase == .main, !dictationActive, voice == .idle || voice == .speaking else { return }
        dictationActive = true
        handsFreeDictation = handsFree
        CursorModel.shared.clearAnnotation()
        CursorModel.shared.mode = .listening
        voice = .listening
        Brain.shared.beginDictation()
    }

    /// `insert` false throws the dictation away (a quick tap, not a hold).
    func dictationEnded(insert: Bool) {
        guard dictationActive else { return }
        dictationActive = false
        handsFreeDictation = false
        if !micTestActive { MicMonitor.shared.stop() }
        guard insert else {
            Brain.shared.cancelListening()
            voice = .idle
            CursorModel.shared.mode = .pointer
            return
        }
        voice = .thinking
        Brain.shared.endDictation { [self] _ in
            if voice == .thinking { voice = .idle }
            CursorModel.shared.mode = .pointer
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
        CursorModel.shared.clearAnnotation()
        let step: TourStep? = phase == .tour ? tourStep : nil
        Brain.shared.ask(text, speakAloud: voiceReplies, tourHint: tourHint(step), observer: turnObserver(step))
    }

    // MARK: - Notch / Home navigation

    func notchClicked() {
        guard phase == .main else { return }
        switch notchMode {
        case .idle, .peek: openHome(agentID: firstUnreadOrSuggestions)
        default: break
        }
    }

    /// Without Buddies, Home is just Settings.
    var homeShowsSettingsOnly: Bool { !Features.buddies }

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
        guard Features.buddies else {
            openSettings(.general)
            return
        }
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

    /// The main session's conversation, in the notch window.
    func openChat() {
        openConversation(.chat)
    }

    /// An agent session's conversation, in the notch window.
    func openSession(_ id: UUID) {
        SessionStore.shared.updateSession(id) { $0.unread = false }
        openConversation(.session(id))
    }

    private func openConversation(_ route: HomeRoute) {
        if notchMode == .peek { closePeek() }
        if notchMode != .home {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { notchMode = .home }
            WindowRegistry.shared.focusNotch()
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            homeRoute = route
            profileOpen = false
            previewArtifact = nil
        }
    }

    /// Deletes an agent session (stopping it first); shows the main session if it was open.
    func deleteSession(_ id: UUID) {
        if homeRoute == .session(id) { homeRoute = .chat }
        AgentRunner.shared.delete(id)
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
        startTour()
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
        case .speaking:
            // Follow what the voice is actually doing; scripted lines without audio still move a bit.
            let out = CGFloat(SpeechPlayer.shared.outputLevel)
            base = SpeechPlayer.shared.isPlaying ? max(0.22, min(1, out * 1.8)) : (interviewSpeaking ? 0.75 : 0.3)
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
