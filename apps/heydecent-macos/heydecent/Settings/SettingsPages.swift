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

    var body: some View {
        PageHeader(title: "General", subtitle: "How \(Brand.name) behaves on your Mac.")
        SectionLabel(text: "Behavior").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Show in Dock", subtitle: "Turn off to keep \(Brand.name) notch only.") {
                Toggle("", isOn: $app.showInDock).toggleStyle(CandyToggleStyle())
            }
            SettingsRow(title: "Show in screen recordings", subtitle: "Let screen sharing and recording tools capture \(Brand.name).") {
                Toggle("", isOn: $app.showInRecordings).toggleStyle(CandyToggleStyle())
            }
            SettingsRow(title: "Quick peek on notch hover", subtitle: "Hovering the notch shows your \(Brand.agents) and their latest files. Turn off to open Home straight away.") {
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
                SettingsRow(title: "Replay the welcome tour", subtitle: "Watch the intro video again, then redo the hands-on tour and the interview. \(Brand.name) makes three new \(Brand.agents) from your answers; the ones you have stay.") {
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
    @Bindable private var app = AppState.shared
    private let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5]

    var body: some View {
        PageHeader(title: "Voice", subtitle: "The voice \(Brand.name) answers in, and how fast it talks.")
        SectionLabel(text: "Speech speed").padding(.top, 8)
        HStack(spacing: 6) {
            ForEach(speeds, id: \.self) { speed in
                let selected = app.speechSpeed == speed
                Button { app.speechSpeed = speed } label: {
                    Text(label(speed))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Theme.textSecondary)
                        .frame(width: 40, height: 24)
                        .background {
                            if selected { CandyCapsule(outerRing: false) } else { Capsule().fill(Color(hex: 0x333335)) }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(GroupBackground(cornerRadius: 12))
        .fixedSize()
        Text("Takes effect on the next spoken reply.")
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary.opacity(1.3))
            .padding(.leading, 4)

        SectionLabel(text: "Voice").padding(.top, 8)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
            ForEach(VoiceOption.all) { voice in
                let selected = app.voiceName == voice.name
                Button {
                    app.voiceName = voice.name
                    CursorModel.shared.say("hi! i'm \(voice.name.lowercased()) (ˆ▽ˆ)", hold: 1.6)
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: voice.symbol)
                            .font(.system(size: 20))
                            .foregroundStyle(voice.color)
                            .frame(height: 26)
                        Text(voice.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(voice.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary.opacity(1.3))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 112)
                    .background(SelectionTileBackground(selected: selected, cornerRadius: 14))
                    .overlay(alignment: .topTrailing) {
                        if selected { CheckBadge(size: 20).padding(7) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        Text("Tap a voice to hear it. The pick applies to future spoken replies.")
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary.opacity(1.3))
            .padding(.leading, 4)
    }

    private func label(_ speed: Double) -> String {
        speed == 1 ? "1x" : (speed.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(speed))x" : "\(speed)x".replacingOccurrences(of: "0.", with: "0."))
    }
}

// MARK: - Microphone

struct MicrophonePage: View {
    @Bindable private var app = AppState.shared
    private let devices = ["System Default", "AirPods Pro", "MacBook Pro Microphone"]

    var body: some View {
        PageHeader(title: "Microphone", subtitle: "Which microphone \(Brand.name) listens through.")
        SectionLabel(text: "Input device").padding(.top, 8)
        SettingsGroup {
            ForEach(devices, id: \.self) { device in
                Button { app.inputDevice = device } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1.5)
                            if app.inputDevice == device {
                                Circle().fill(LinearGradient(colors: [Theme.candy0, Theme.candy2], startPoint: .top, endPoint: .bottom))
                                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.candyBorder)
                            }
                        }
                        .frame(width: 18, height: 18)
                        Text(device).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 41)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }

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

    private var languages: [LanguageOption] {
        let q = app.languageSearch.lowercased()
        return q.isEmpty ? LanguageOption.all : LanguageOption.all.filter { $0.name.lowercased().contains(q) || $0.native.lowercased().contains(q) }
    }

    var body: some View {
        PageHeader(title: "Dictation", subtitle: "Languages and the words \(Brand.name) should spell right.")
        SectionLabel(text: "Language").padding(.top, 8)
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
}

// MARK: - Shortcuts

struct ShortcutsPage: View {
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
                        .foregroundStyle(Theme.cursorBlue)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.cursorBlue, lineWidth: 1))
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

    var body: some View {
        PageHeader(title: "Cursor", subtitle: "The \(Brand.name) cursor that lives on your screen.")
        SectionLabel(text: "Color").padding(.top, 8)
        HStack(spacing: 14) {
            ForEach(CursorColor.allCases) { color in
                let selected = app.cursorColor == color
                Button { app.cursorColor = color } label: {
                    PointerTriangle(cornerRadius: 2.5)
                        .fill(color.color)
                        .frame(width: 24, height: 27)
                        .shadow(color: color.color.opacity(0.6), radius: 6)
                        .frame(width: 120, height: 120)
                        .background(SelectionTileBackground(selected: selected, cornerRadius: 16))
                        .overlay(alignment: .topTrailing) {
                            if selected { CheckBadge(size: 20).padding(8) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        SectionLabel(text: "Visibility").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Hide floating cursor", subtitle: "Hides the cursor and stops it from following you.") {
                Toggle("", isOn: $app.hideCursor).toggleStyle(CandyToggleStyle())
            }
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
        if panel.runModal() == .OK, let url = panel.url {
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
