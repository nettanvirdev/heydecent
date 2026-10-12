import AppKit
import SwiftUI

// MARK: - Account

struct AccountPage: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        PageHeader(title: "Account", subtitle: "Your plan, usage, and sign-in.")
        SectionLabel(text: "Plan").padding(.top, 8)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("You're on the Free plan.")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Talk to \(Brand.name) 25 times a month and send 25 agent messages. Your current usage resets in 30d 23h.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: 24) {
                usage("Talk to \(Brand.name)", used: app.talksUsed)
                usage("Agent messages", used: app.agentMessagesUsed)
            }
            Button("Upgrade \(Brand.name)") { app.modal = .upgrade }
                .buttonStyle(CandyButtonStyle(height: 36, fontSize: 14.5, horizontalPadding: 22))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GroupBackground())

        SectionLabel(text: "Referrals").padding(.top, 8)
        SettingsGroup {
            Button { app.homeRoute = .settings(.invite) } label: {
                SettingsRow(title: "Invite & Earn", subtitle: "Get paid a share of every payment your friends make.") {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        SectionLabel(text: "Account").padding(.top, 8)
        SettingsGroup {
            Button { app.modal = .confirmLogout } label: {
                SettingsRow(title: "Log out", subtitle: DemoData.email).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { app.modal = .confirmDelete } label: {
                SettingsRow(title: "Delete account", subtitle: "Permanently erase your account and all its data.", titleColor: Theme.destructive).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { NSApp.terminate(nil) } label: {
                SettingsRow(title: "Quit \(Brand.name)", titleColor: Theme.destructive).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func usage(_ label: String, used: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.textTertiary.opacity(1.3))
            Text("\(used) / 25").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(Color.white.opacity(0.9)).frame(width: max(4, g.size.width * CGFloat(used) / 25))
                }
            }
            .frame(height: 4)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - General

struct GeneralPage: View {
    @Bindable private var app = AppState.shared
    @State private var openAtLogin = LoginItem.isOn
    @State private var loginNote: String?

    var body: some View {
        PageHeader(title: "General", subtitle: "How \(Brand.name) behaves on your Mac.")
        SectionLabel(text: "Behavior").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Open at login", subtitle: loginNote ?? "Start \(Brand.name) when you log in to your Mac.") {
                Toggle("", isOn: $openAtLogin).toggleStyle(CandyToggleStyle())
            }
            .onChange(of: openAtLogin) {
                loginNote = LoginItem.set(openAtLogin)
                openAtLogin = LoginItem.isOn
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                openAtLogin = LoginItem.isOn
            }
            SettingsRow(title: "Show in Dock", subtitle: "Turn off to keep \(Brand.name) notch only.") {
                Toggle("", isOn: $app.showInDock).toggleStyle(CandyToggleStyle())
            }
            SettingsRow(title: "Show in screen recordings", subtitle: "Let screen sharing and recording tools capture \(Brand.name).") {
                Toggle("", isOn: $app.showInRecordings).toggleStyle(CandyToggleStyle())
            }
            SettingsRow(title: "Quick peek on notch hover",
                        subtitle: Features.buddies
                            ? "Hovering the notch shows your \(Brand.agents) and their latest files. Turn off to open Home straight away."
                            : "Hovering the notch shows your recent questions and shortcuts.") {
                Toggle("", isOn: $app.quickPeek).toggleStyle(CandyToggleStyle())
            }
        }

        SectionLabel(text: "Updates").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "App updates", subtitle: app.updateCheckState == 2 ? "You're up to date." : "You're on version \(Brand.version).") {
                Button(app.updateCheckState == 1 ? "Checking…" : "Check for updates") { app.checkForUpdates() }
                    .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 13, horizontalPadding: 14))
                    .disabled(app.updateCheckState == 1)
            }
            linkRow("What's new", "The changelog of everything shipping in \(Brand.name).") { app.modal = .whatsNew }
        }

        SectionLabel(text: "Community").padding(.top, 8)
        SettingsGroup {
            iconLinkRow("WhatsApp community", icon: "message.circle.fill", color: Color(hex: 0x25D366)) { app.modal = .comingSoon("WhatsApp community") }
            iconLinkRow("Reddit", icon: "face.smiling.inverse", color: Color(hex: 0xFF4500)) { app.modal = .comingSoon("Reddit") }
        }

        SectionLabel(text: "Welcome tour").padding(.top, 8)
        SettingsGroup {
            Button { app.replayTour() } label: {
                SettingsRow(title: "Replay the welcome tour", subtitle: replayTourSubtitle) {
                    Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        SectionLabel(text: "Support").padding(.top, 8)
        SettingsGroup {
            linkRow("Request a feature", nil) { app.modal = .feedback(isBug: false) }
            Button { app.modal = .feedback(isBug: true) } label: {
                SettingsRow(title: "Report a bug", subtitle: "Sends diagnostics along so we can actually fix it.").contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        // Quit lives on the Account page when accounts exist.
        if !Features.accounts {
            SettingsGroup {
                Button { NSApp.terminate(nil) } label: {
                    SettingsRow(title: "Quit \(Brand.name)", titleColor: Theme.destructive).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 8)
        }
    }

    private var replayTourSubtitle: String {
        Features.buddies
            ? "Redo the hands-on tour and the interview. \(Brand.name) makes three new \(Brand.agents) from your answers; the ones you have stay."
            : "Redo the hands-on tour: talking, drawing, circling and typing."
    }

    private func linkRow(_ title: String, _ subtitle: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsRow(title: title, subtitle: subtitle) { LinkArrow() }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func iconLinkRow(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 15)).foregroundStyle(color)
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                LinkArrow()
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Invite & Earn

struct InvitePage: View {
    @State private var copied = false
    private let link = "heydecent.app/r/\(DemoData.firstName.lowercased())"

    var body: some View {
        PageHeader(title: "Invite & Earn", subtitle: "Get paid a share of every payment your friends make.")
        SectionLabel(text: "Your link").padding(.top, 8)
        HStack(spacing: 10) {
            Image(systemName: "link").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            Text(link)
                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
            Spacer()
            Button(copied ? "Copied" : "Copy link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("https://\(link)", forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
            }
            .buttonStyle(CandyButtonStyle(tint: .mint, height: 30, fontSize: 13, horizontalPadding: 14))
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
        .background(GroupBackground())

        HStack(spacing: 10) {
            stat("Friends invited", "0")
            stat("Paying friends", "0")
            stat("You've earned", "$0.00")
        }
        .padding(.top, 4)

        SectionLabel(text: "How it works").padding(.top, 8)
        SettingsGroup {
            step(1, "Share your link", "Send it to friends, post it, put it in your bio.")
            step(2, "They try \(Brand.name)", "Anyone who signs up with your link is yours for good.")
            step(3, "You get paid", "Earn 30% of every payment they make, every month, for as long as they stay.")
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.textPrimary)
            Text(label).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GroupBackground())
    }

    private func step(_ n: Int, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 12) {
            Text("\(n)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color(hex: 0xC8EDD3)))
            SettingsRow(title: title, subtitle: subtitle).padding(.leading, -14)
        }
        .padding(.leading, 14)
    }
}

// MARK: - Voice

struct VoicePage: View {
    @Bindable private var settings = ProviderSettings.shared
    @State private var voices: [TTSVoice] = []
    @State private var voicesProvider: ProviderID?
    /// Bumped when the app comes back to the front (e.g. after downloading voices in System Settings).
    @State private var reloadToken = 0
    private let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5]
    /// ElevenLabs only renders roughly this range; faster/slower picks play at the nearest limit.
    private static let elevenLabsSpeeds: ClosedRange<Double> = 0.7...1.2

    /// The voice provider (ElevenLabs).
    private var provider: any TTSProvider { settings.voice }
    private var isElevenLabs: Bool { provider.info.id == .elevenLabs }

    var body: some View {
        PageHeader(title: "Voice", subtitle: "The voice \(Brand.name) answers in, and how fast it talks.")
        SectionLabel(text: "Speech speed").padding(.top, 8)
        HStack(spacing: 6) {
            ForEach(speeds, id: \.self) { speed in
                let selected = settings.speechSpeed == speed
                let clamped = isClamped(speed)
                Button { settings.speechSpeed = speed } label: {
                    Text(label(speed))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Theme.textSecondary.opacity(clamped ? 0.5 : 1))
                        .frame(width: 40, height: 24)
                        .background {
                            if selected { CandyCapsule(outerRing: false) } else { Capsule().fill(Color(hex: 0x333335)) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(clamped ? "\(provider.info.name) plays this at \(label(clampedSpeed(speed)))" : "")
            }
        }
        .padding(8)
        .background(GroupBackground(cornerRadius: 12))
        .fixedSize()
        Footnote(text: isElevenLabs
                 ? "\(provider.info.name) only goes from \(label(Self.elevenLabsSpeeds.lowerBound)) to \(label(Self.elevenLabsSpeeds.upperBound)), so dimmed speeds play at the nearest limit."
                 : "Takes effect on the next spoken reply.")

        SectionLabel(text: "Voice").padding(.top, 8)
        SettingsGroup {
            Button { AppState.shared.homeRoute = .settings(.models) } label: {
                SettingsRow(title: sourceTitle, subtitle: sourceSubtitle) {
                    HStack(spacing: 4) {
                        Text("Models & Keys").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                    }
                    .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !settings.voiceAvailable {
                SettingsRow(title: "Add your \(provider.info.name) key to hear \(Brand.name)",
                            subtitle: "Until then, replies show as text next to the cursor.") {
                    Button("Add key") { AppState.shared.homeRoute = .settings(.models) }
                        .buttonStyle(CandyButtonStyle(height: 28, fontSize: 13, horizontalPadding: 14))
                }
            } else if provider.info.needsKey, case .invalid(let message)? = KeyStore.shared.checks[provider.info.id] {

                SettingsRow(title: "\(provider.info.name) can't speak right now",
                            subtitle: "\(message.prefix(1).uppercased() + message.dropFirst()). Until this works, replies show as text.",
                            titleColor: Theme.destructive) {
                    Button("Try again") {
                        Brain.shared.retryVoice(provider.info.id)
                        let name = voices.first { $0.id == settings.voiceChoice(for: provider) }?.name ?? provider.info.name
                        VoicePreview.play("hi! i'm \(name.lowercased()) (ˆ▽ˆ)")
                    }
                    .buttonStyle(WhitePillButtonStyle(height: 26, fontSize: 12.5, horizontalPadding: 11))
                }
            }
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
            ForEach(settings.voices(for: provider)) { voice in
                let selected = settings.voiceChoice(for: provider) == voice.id
                let isCustom = !provider.builtInVoices.contains { $0.id == voice.id }
                let look = VoiceLook(voiceID: voice.id)
                Button {
                    settings.voiceChoices[provider.info.id] = voice.id
                    VoicePreview.play("hi! i'm \(voice.name.lowercased()) (ˆ▽ˆ)")
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: look.symbol)
                            .font(.system(size: 20))
                            .foregroundStyle(look.color)
                            .frame(height: 26)
                        Text(voice.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(voice.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary.opacity(1.3))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .frame(height: 112)
                    .background(SelectionTileBackground(selected: selected, cornerRadius: 14))
                    .overlay(alignment: .topTrailing) {
                        if selected { CheckBadge(size: 20).padding(7) }
                    }
                    .contentShape(Rectangle())
                    .help(voice.detail.isEmpty ? voice.name : "\(voice.name) · \(voice.detail)")
                }
                .buttonStyle(.plain)
                .overlay(alignment: .topLeading) {
                    if isCustom {
                        Button { settings.removeCustomVoice(voice.id, from: provider) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color(hex: 0x3A3A3C)))
                        }
                        .buttonStyle(.plain)
                        .padding(7)
                        .help("Remove \(voice.name)")
                    }
                }
            }
        }
        AddVoiceRow(provider: provider)
        .task(id: "\(provider.info.id.rawValue)#\(reloadToken)") { await loadVoices() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadToken += 1
        }
        Footnote(text: "Tap a voice to hear it. The pick applies to future spoken replies. Find voice IDs in \(provider.info.name) → Voices → ⋯ → Copy voice ID.")

    }

    private var sourceTitle: String {
        provider.info.needsKey ? "Voices from \(provider.info.name)" : provider.info.name
    }

    private var sourceSubtitle: String {
        if let picked = ProviderCatalog.voice(settings.voiceID), picked.info.id != provider.info.id {
            return "Add your \(picked.info.name) key in Models & Keys to use its voices."
        }
        return provider.info.blurb
    }

    private func loadVoices() async {
        let current = provider
        if voicesProvider != current.info.id {
            voices = current.builtInVoices
            voicesProvider = current.info.id
        }
        let fetched = await current.voices(key: settings.key(for: current.info.id))
        guard !Task.isCancelled else { return }
        voices = fetched.isEmpty ? current.builtInVoices : fetched
    }

    private func isClamped(_ speed: Double) -> Bool {
        isElevenLabs && !Self.elevenLabsSpeeds.contains(speed)
    }

    private func clampedSpeed(_ speed: Double) -> Double {
        min(max(speed, Self.elevenLabsSpeeds.lowerBound), Self.elevenLabsSpeeds.upperBound)
    }

    private func label(_ speed: Double) -> String {
        var text = String(format: "%.2f", speed)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return "\(text)x"
    }
}

/// A stable icon and color for a voice, so the same voice always looks the same.
private struct VoiceLook {
    let symbol: String
    let color: Color

    private static let palette: [(String, Color)] = [
        ("tree.fill", Color(hex: 0x6FCF7F)),
        ("water.waves", Color(hex: 0x6EA8FF)),
        ("circle.grid.cross.fill", Color(hex: 0xB9BCC6)),
        ("cloud.fill", Color(hex: 0x9EA3AE)),
        ("music.note", Color(hex: 0xB57CF2)),
        ("heart.fill", Color(hex: 0xF26B6B)),
        ("dot.radiowaves.left.and.right", Color(hex: 0x6EA8FF)),
        ("leaf.fill", Color(hex: 0x7ED38B)),
        ("sparkle", Color(hex: 0xF2D16B)),
        ("text.bubble.fill", Color(hex: 0xF5A04B)),
        ("moon.stars.fill", Color(hex: 0x8FA2F5)),
        ("sun.max.fill", Color(hex: 0xF5C04B)),
    ]

    /// The team's built-in voices each get their own look.
    private static let fixed: [String: (String, Color)] = [
        "yj30vwTGJxSHezdAGsv9": ("heart.fill", Color(hex: 0xF58DC4)),     // Jessa
        "WtA85syCrJwasGeHGH2p": ("sun.max.fill", Color(hex: 0xF5C04B)),   // Ember
        "tQ4MEZFJOzsahSEEZtHK": ("moon.stars.fill", Color(hex: 0x8FA2F5)), // Ivana
        "cjVigY5qzO86Huf0OWal": ("water.waves", Color(hex: 0x6EA8FF)),    // Eric
        "bIHbv24MWmeRgasZH58o": ("leaf.fill", Color(hex: 0x7ED38B)),      // Will
    ]

    init(voiceID: String) {
        if let pick = Self.fixed[voiceID] {
            symbol = pick.0
            color = pick.1
            return
        }
        // FNV-1a: stable across launches (Swift's hashValue is not).
        var hash: UInt32 = 2_166_136_261
        for byte in voiceID.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        let pick = Self.palette[Int(hash % UInt32(Self.palette.count))]
        symbol = pick.0
        color = pick.1
    }
}

/// Small grey note under a settings block.
struct Footnote: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary.opacity(1.3))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 4)
    }
}

// MARK: - Microphone

struct MicrophonePage: View {
    @Bindable private var app = AppState.shared
    /// Mirrors `MicMonitor.shared.selectedDeviceUID` so the checkmark redraws right away.
    @State private var selectedUID: String? = MicMonitor.shared.selectedDeviceUID

    var body: some View {
        PageHeader(title: "Microphone", subtitle: "Which microphone \(Brand.name) listens through.")
        SectionLabel(text: "Input device").padding(.top, 8)
        SettingsGroup {
            ForEach(MicChoices.all) { choice in
                let selected = MicChoices.effectiveUID(selectedUID) == choice.uid
                Button {
                    MicMonitor.shared.selectedDeviceUID = choice.uid
                    selectedUID = choice.uid
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            if selected {
                                CheckBadge(size: 18)
                            } else {
                                Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1.5)
                            }
                        }
                        .frame(width: 18, height: 18)
                        Text(choice.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if choice.uid == nil, let device = MicChoices.systemDefaultDevice {
                            Text(device.name)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary.opacity(1.3))
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 41)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear { selectedUID = MicMonitor.shared.selectedDeviceUID }
        SettingsGroup {
            SettingsRow(title: "Use the Mac's mic with Bluetooth headphones",
                        subtitle: "Keeps AirPods and other headsets in full-quality mode, so replies play at full volume right away. Their own mic switches them into a quieter, low-quality headset mode.") {
                Toggle("", isOn: Binding(get: { MicMonitor.shared.preferBuiltInWithBluetooth },
                                         set: { MicMonitor.shared.preferBuiltInWithBluetooth = $0 }))
                    .toggleStyle(CandyToggleStyle())
            }
        }
        .padding(.top, 4)
        Footnote(text: "Built-in and wired mics work best. Bluetooth headsets can sound muffled while they listen.")

        SectionLabel(text: "Test").padding(.top, 8)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Button(app.micTestActive ? "Listening…" : "Test microphone") { app.testMicrophone() }
                    .buttonStyle(WhitePillButtonStyle(height: 30, fontSize: 13, horizontalPadding: 16))
                    .disabled(app.micTestActive)
                MicMeter(level: app.micTestActive ? app.micLevel : 0, barCount: 16, barWidth: 4, spacing: 3, idleHeight: 16, maxHeight: 16)
                    .frame(height: 16)
            }
            Text("Tap to test selected input")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary.opacity(1.3))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GroupBackground())
        Text("Speak normally — the bars should move as \(Brand.name) hears you.")
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary.opacity(1.3))
            .padding(.leading, 4)
    }
}

// MARK: - Dictation

struct DictationPage: View {
    @Bindable private var app = AppState.shared
    @Bindable private var settings = ProviderSettings.shared
    @State private var newWord = ""
    @FocusState private var fieldFocused: Bool
    /// Only English (US) for now. The language grid stays here for when more languages ship.
    private let showsLanguagePicker = false

    private var languages: [LanguageOption] {
        let q = app.languageSearch.lowercased()
        return q.isEmpty ? LanguageOption.all : LanguageOption.all.filter { $0.name.lowercased().contains(q) || $0.native.lowercased().contains(q) }
    }

    var body: some View {
        PageHeader(title: "Dictation", subtitle: "The language \(Brand.name) listens for, and the words it should spell right.")
        SectionLabel(text: "Language").padding(.top, 8)
        if showsLanguagePicker {
            languagePicker
        } else {
            SettingsGroup {
                SettingsRow(title: "Language", subtitle: "More languages are on the way.") {
                    Text("English (US)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }

        SectionLabel(text: "Words to spell right").padding(.top, 8)
        VStack(alignment: .leading, spacing: 12) {
            Text("Names, products and jargon \(Brand.name) should hear and spell right.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary.opacity(1.3))
                .fixedSize(horizontal: false, vertical: true)
            if settings.vocabulary.isEmpty {
                Text("No words yet. Try your name, your company or a product you use.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            } else {
                ChipFlow(spacing: 6) {
                    ForEach(settings.vocabulary, id: \.self) { word in
                        WordChip(word: word) { settings.vocabulary.removeAll { $0 == word } }
                    }
                }
            }
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    TextField("", text: $newWord, prompt: Text("Add a word, then press Return").foregroundStyle(Theme.textSecondary))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textPrimary)
                        .focused($fieldFocused)
                        .onSubmit(addWord)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(InsetFieldBackground(focused: fieldFocused))
                Button("Add", action: addWord)
                    .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 13, horizontalPadding: 14))
                    .disabled(cleaned(newWord).isEmpty)
                    .opacity(cleaned(newWord).isEmpty ? 0.5 : 1)
                    .fixedSize()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GroupBackground())
    }

    private var languagePicker: some View {
        VStack(spacing: 0) {
            SettingsRow(title: "Auto-detect language", subtitle: "\(Brand.name) figures out the language as you speak.") {
                Toggle("", isOn: $app.autoDetectLanguage).toggleStyle(CandyToggleStyle())
            }
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.horizontal, 14)
            VStack(spacing: 10) {
                DarkSearchField(placeholder: "Search languages", text: $app.languageSearch)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(languages) { lang in
                        let selected = app.language == lang.name
                        Button { app.language = lang.name } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(lang.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                                    Text(lang.native).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                                }
                                Spacer(minLength: 0)
                                if selected { CheckBadge(size: 16) }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 46)
                            .background(SelectionTileBackground(selected: selected, cornerRadius: 9))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .opacity(app.autoDetectLanguage ? 0.38 : 1)
                .disabled(app.autoDetectLanguage)
            }
            .padding(14)
        }
        .background(GroupBackground())
    }

    private func cleaned(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func addWord() {
        let word = cleaned(newWord)
        guard !word.isEmpty else { return }
        if !settings.vocabulary.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            settings.vocabulary.append(word)
        }
        newWord = ""
    }
}

private struct WordChip: View {
    let word: String
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(word)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(hovering ? 0.14 : 0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Remove “\(word)”")
        }
        .padding(.leading, 11)
        .padding(.trailing, 5)
        .frame(height: 26)
        .background(Capsule().fill(Color(hex: 0x333335)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }
}

/// Lays chips out left to right, wrapping onto new lines.
private struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row(y: current.y + current.height + spacing)
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Shortcuts

struct ShortcutsPage: View {
    @Environment(\.accent) private var accent
    @Bindable private var app = AppState.shared

    var body: some View {
        PageHeader(title: "Shortcuts", subtitle: "The keys that summon \(Brand.name).")
        SectionLabel(text: "Talk to \(Brand.name)").padding(.top, 8)
        SettingsGroup {
            row(.pushToTalk, "Push to talk", "Hold to talk to \(Brand.name). Release to send.")
            row(.textMode, "Text mode", "Press to type to \(Brand.name) instead of talking.")
        }
        SectionLabel(text: "Dictation").padding(.top, 8)
        SettingsGroup {
            row(.dictate, "Dictate", "Hold and speak. Release to insert what you said at your cursor.")
            row(.handsFree, "Hands-free dictation", "Dictate without holding a key down. Press to start, press again to stop.")
        }
        Button {
            app.shortcutLabels = [
                .pushToTalk: ["⌃ control", "⌥ option"],
                .textMode: ["⌃ control", "⌃ control"],
                .dictate: ["⌃ control", "fn"],
                .handsFree: ["⌃ control", "fn", "⌃ control", "fn"],
            ]
            app.recordingShortcut = nil
        } label: {
            HStack {
                Text("Reset to defaults").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(GroupBackground())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
    }

    private func row(_ id: ShortcutID, _ title: String, _ subtitle: String) -> some View {
        SettingsRow(title: title, subtitle: subtitle) {
            HStack(spacing: 5) {
                if app.recordingShortcut == id {
                    Text("Press keys…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.15)))
                } else {
                    ForEach(Array((app.shortcutLabels[id] ?? []).enumerated()), id: \.offset) { ShortcutKeyLabel(text: $0.element) }
                }
                Button(app.recordingShortcut == id ? "Cancel" : "Change") {
                    app.recordingShortcut = app.recordingShortcut == id ? nil : id
                }
                .buttonStyle(WhitePillButtonStyle(height: 26, fontSize: 12.5, horizontalPadding: 11))
                .padding(.leading, 4)
            }
            .fixedSize()
        }
    }
}

// MARK: - Cursor

struct CursorPage: View {
    @Bindable private var app = AppState.shared
    @State private var uploadFailed = false

    var body: some View {
        PageHeader(title: "Cursor", subtitle: "The \(Brand.name) cursor that lives on your screen.")

        SectionLabel(text: "Style").padding(.top, 8)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
            ForEach(CursorStyle.allCases) { style in
                styleTile(style)
            }
        }
        if app.cursorStyle == .custom || app.customCursorImage != nil {
            HStack(spacing: 10) {
                Button(app.customCursorImage == nil ? "Upload an image" : "Replace image") { upload() }
                    .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 14))
                if app.customCursorImage != nil {
                    Button {
                        CustomCursor.remove()
                        app.customCursorImage = nil
                        if app.cursorStyle == .custom { app.cursorStyle = .classic }
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                    .buttonStyle(DarkCapsuleButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 12, foreground: Theme.cursorRed, fill: Color.white.opacity(0.08)))
                    .help("Remove your cursor image")
                }
                Text(uploadFailed ? "Couldn't read that image. Try a PNG." : "PNG with a transparent background works best. It's shrunk to fit.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(uploadFailed ? Theme.cursorRed : Color.white.opacity(0.45))
            }
            .padding(.leading, 4)
        }

        SectionLabel(text: "Size").padding(.top, 8)
        HStack(spacing: 6) {
            ForEach(CursorSize.allCases) { size in
                let selected = app.cursorSize == size
                Button { app.cursorSize = size } label: {
                    Text(size.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Theme.textSecondary)
                        .frame(width: 70, height: 26)
                        .background { if selected { CandyCapsule(outerRing: false) } else { Capsule().fill(Color.white.opacity(0.08)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(GroupBackground(cornerRadius: 14))
        .fixedSize()

        SectionLabel(text: "Color").padding(.top, 8)
        HStack(spacing: 10) {
            ForEach(CursorColor.allCases) { color in
                let selected = app.cursorColor == color
                Button { app.cursorColor = color } label: {
                    CursorGlyph(style: app.cursorStyle == .custom ? .classic : app.cursorStyle, color: color.color, scale: 1.2)
                        .frame(width: 72, height: 56)
                        .background(SelectionTileBackground(selected: selected, cornerRadius: 14))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        Footnote(text: app.cursorStyle == .custom ? "Your own image keeps its colors; the color is used for drawings and the listening wave." : "The color is also used for drawings and the listening wave.")

        SectionLabel(text: "Visibility").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Hide floating cursor", subtitle: "Hides the cursor and stops it from following you.") {
                Toggle("", isOn: $app.hideCursor).toggleStyle(CandyToggleStyle())
            }
        }
    }

    private func styleTile(_ style: CursorStyle) -> some View {
        let selected = app.cursorStyle == style
        return Button {
            if style == .custom, app.customCursorImage == nil { upload() } else { app.cursorStyle = style }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    if style == .custom, app.customCursorImage == nil {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.6))
                    } else {
                        CursorGlyph(style: style, color: app.cursorColor.color, scale: 1.25, custom: app.customCursorImage)
                    }
                }
                .frame(height: 34)
                Text(style.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.6))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 86)
            .background(SelectionTileBackground(selected: selected, cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(style == .custom ? "Use any image as your cursor" : style.title)
    }

    private func upload() {
        switch CustomCursor.pick() {
        case .picked(let image):
            app.customCursorImage = image
            app.cursorStyle = .custom
            uploadFailed = false
        case .unreadable: uploadFailed = true
        case .cancelled: break
        }
    }
}

// MARK: - Agents

struct AgentsPage: View {
    @Bindable private var app = AppState.shared

    var body: some View {
        PageHeader(title: "Agents", subtitle: "Where agents work and how much rope they get.")
        SectionLabel(text: "Workspace").padding(.top, 8)
        SettingsGroup {
            Button(action: chooseFolder) {
                SettingsRow(title: "Agent folder", subtitle: "Where agents spawn and put the things they make.") {
                    HStack(spacing: 6) {
                        Text(app.agentFolder).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        SectionLabel(text: "Autonomy").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Auto-approve extra usage", subtitle: "Let long tasks keep running without asking each time. Uses more of your plan's agent messages.") {
                Toggle("", isOn: $app.autoApproveUsage).toggleStyle(CandyToggleStyle())
            }
            SettingsRow(title: "Always allow computer use", subtitle: "Let \(Brand.agents) click and type on your Mac without asking first. Off means each turn asks with an Allow card.") {
                Toggle("", isOn: $app.alwaysAllowComputerUse).toggleStyle(CandyToggleStyle())
            }
            SettingsRow(title: "Suggest agent tasks", subtitle: "Fresh task suggestions every 24 hours, announced through the morning notch.") {
                Toggle("", isOn: $app.suggestTasks).toggleStyle(CandyToggleStyle())
            }
        }
        SectionLabel(text: "Announcements").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Speak when a \(Brand.agent) starts or finishes", subtitle: "\(Brand.name)'s voice tells you what a \(Brand.agent) got done.") {
                Toggle("", isOn: $app.speakOnStartFinish).toggleStyle(CandyToggleStyle())
            }
            SettingsRow(title: "Show updates beside the cursor", subtitle: "A \(Brand.agent)'s reply streams in a bubble next to your cursor when it finishes.") {
                Toggle("", isOn: $app.showUpdatesBesideCursor).toggleStyle(CandyToggleStyle())
            }
        }
        Text("\(Brand.name) stays quiet while you're on a call or sharing your screen, and in Do Not Disturb your scheduled routines finish quietly. Finished work waits in the chat and the notch shows how many \(Brand.agents) have something new.")
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary.opacity(1.3))
            .padding(.horizontal, 4)
        SectionLabel(text: "Legacy agents").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "See legacy agents", subtitle: "Show agents from older versions of \(Brand.name) that were never part of a \(Brand.agent) in your \(Brand.agents) list, with their original title and history.") {
                Toggle("", isOn: $app.seeLegacyAgents).toggleStyle(CandyToggleStyle())
            }
        }
        Text("No legacy agents on this Mac. Everything already lives in a \(Brand.agent).")
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary.opacity(1.3))
            .padding(.leading, 4)
        SectionLabel(text: "What agents can reach").padding(.top, 8)
        SettingsGroup {
            Button { SystemSettings.open(.filesAndFolders) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    SettingsRow(title: "Files & Folders", subtitle: "Manage Desktop, Documents, Downloads, and full-disk access") { LinkArrow() }
                        .padding(.leading, -14)
                }
                .padding(.leading, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        if panel.runAboveHeyDecent() == .OK, let url = panel.url {
            app.agentFolder = url.lastPathComponent
        }
    }
}

// MARK: - Integrations

struct IntegrationsPage: View {
    @Bindable private var app = AppState.shared

    private var items: [IntegrationKind] {
        let q = app.integrationSearch.lowercased()
        return q.isEmpty ? IntegrationKind.allCases : IntegrationKind.allCases.filter { $0.rawValue.lowercased().contains(q) || $0.blurb.lowercased().contains(q) }
    }

    var body: some View {
        PageHeader(title: "Integrations", subtitle: "Apps your agents can reach into.")
        HStack(spacing: 10) {
            DarkSearchField(placeholder: "Search integrations", text: $app.integrationSearch, height: 32)
            Button("Add custom connector") { app.modal = .customConnector }
                .buttonStyle(WhitePillButtonStyle(height: 32, fontSize: 13, horizontalPadding: 14))
        }
        .padding(.top, 8)

        if !app.customConnectors.isEmpty {
            SectionLabel(text: "Custom connectors").padding(.top, 8)
            SettingsGroup {
                ForEach(app.customConnectors, id: \.self) { name in
                    HStack(spacing: 12) {
                        Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 14)).foregroundStyle(Theme.cursorBlue).frame(width: 26)
                        Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Button("Remove") {
                            app.customConnectors.removeAll { $0 == name }
                            app.connectedIntegrations.remove(name)
                        }
                        .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 12.5))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 52)
                }
            }
        }

        SectionLabel(text: "Available integrations").padding(.top, 8)
        SettingsGroup {
            ForEach(items) { kind in
                let connected = app.connectedIntegrations.contains(kind.rawValue)
                HStack(alignment: .center, spacing: 12) {
                    IntegrationIcon(kind: kind, size: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(kind.rawValue).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                            if connected {
                                Text("Connected").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.cursorGreen)
                            }
                        }
                        Text(kind.blurb).font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary.opacity(1.3)).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if connected {
                        Button("Disconnect") { app.connectedIntegrations.remove(kind.rawValue) }
                            .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 12.5))
                    } else {
                        Button("Connect") { app.connectedIntegrations.insert(kind.rawValue) }
                            .buttonStyle(CandyButtonStyle(height: 28, fontSize: 13, horizontalPadding: 14))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }
}

/// Settings → Voice → add any voice by its ID (paid plans can use any voice).
private struct AddVoiceRow: View {
    let provider: any TTSProvider
    private var voiceID: String {
        get { FormDrafts.shared.text["voice.id"] ?? "" }
        nonmutating set { FormDrafts.shared.text["voice.id"] = newValue }
    }
    private var name: String {
        get { FormDrafts.shared.text["voice.name"] ?? "" }
        nonmutating set { FormDrafts.shared.text["voice.name"] = newValue }
    }
    @State private var adding = false
    @State private var message: String?
    private var settings: ProviderSettings { ProviderSettings.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add a voice")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            HStack(spacing: 8) {
                TextField("", text: FormDrafts.shared.binding("voice.id"), prompt: Text("Voice ID").foregroundStyle(Theme.textSecondary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(InsetFieldBackground())
                    .onSubmit { add() }
                TextField("", text: FormDrafts.shared.binding("voice.name"), prompt: Text("Name (optional)").foregroundStyle(Theme.textSecondary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(width: 150, height: 30)
                    .background(InsetFieldBackground())
                    .onSubmit { add() }
                Button(adding ? "Adding…" : "Add") { add() }
                    .buttonStyle(CandyButtonStyle(height: 28, fontSize: 13, horizontalPadding: 14))
                    .disabled(adding || trimmedID.isEmpty)
            }
            if let message {
                Text(message).font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary.opacity(1.3))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GroupBackground())
        .padding(.top, 4)
    }

    private var trimmedID: String { voiceID.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func add() {
        let id = trimmedID
        guard !id.isEmpty, !adding else { return }
        guard id.range(of: "^[A-Za-z0-9]{10,40}$", options: .regularExpression) != nil else {
            message = "That doesn't look like a voice ID (letters and numbers, like yj30vwTGJxSHezdAGsv9)."
            return
        }
        adding = true
        message = nil
        let typedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let found = await ElevenLabsProvider.lookUpVoice(id: id, key: settings.key(for: provider.info.id))
            var voice = found ?? TTSVoice(id: id, name: typedName.isEmpty ? "Custom voice" : typedName, detail: "Custom")
            if !typedName.isEmpty { voice.name = typedName }
            settings.addCustomVoice(voice, to: provider)
            settings.voiceChoices[provider.info.id] = voice.id
            message = found == nil
                ? "Added. Couldn't look up its name with this key, but it'll be used as-is."
                : "Added \(voice.name)."
            voiceID = ""
            name = ""
            adding = false
            VoicePreview.play("hi! i'm \(voice.name.lowercased()) (ˆ▽ˆ)")
        }
    }
}
