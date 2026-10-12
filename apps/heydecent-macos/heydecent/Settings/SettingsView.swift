import SwiftUI

private struct SettingsSectionKey: EnvironmentKey {
    static let defaultValue: SettingsSection? = nil
}

extension EnvironmentValues {
    /// The settings page a view is on, for its header ring.
    var settingsSection: SettingsSection? {
        get { self[SettingsSectionKey.self] }
        set { self[SettingsSectionKey.self] = newValue }
    }
}

struct SettingsSidebar: View {
    let selected: SettingsSection
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                // "Back" returns to a Buddy chat, so it only exists with Buddies.
                if Features.buddies {
                    Button { app.homeRoute = .agent(app.selectedAgentID) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                            Text("Back")
                        }
                    }
                    .buttonStyle(DarkCapsuleButtonStyle(height: 26, fontSize: 12.5, horizontalPadding: 10, foreground: Theme.textSecondary, fill: Color(hex: 0x2A2A2C)))
                }
                BrandLogo(size: 20)
                Text("Settings")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(height: 26)
            // Without the Back button the title lines up with the item icons below.
            .padding(.leading, Features.buddies ? 18 : 26)
            .padding(.top, 26)
            .padding(.bottom, 18)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    SidebarRow(title: "Conversation", symbol: "text.bubble.fill", accent: Accent.blue, selected: false) {
                        app.openChat()
                    }
                    .padding(.bottom, 10)
                    item(.account)
                    item(.general)
                    item(.models)
                    item(.memory)
                    item(.tools)
                    item(.skills)
                    item(.control)
                    item(.invite)
                    groupLabel(Brand.name)
                    item(.voice)
                    item(.microphone)
                    item(.dictation)
                    item(.shortcuts)
                    item(.cursor)
                    if Features.buddies {
                        groupLabel("Work")
                        item(.agents)
                        item(.integrations)
                    }
                }
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.never)

            Text("\(Brand.name) \(Brand.version)")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textTertiary)
                .padding(.leading, 26)
                .padding(.vertical, 12)
        }
        .frame(width: 200)
    }

    private func groupLabel(_ text: String) -> some View {
        NotchLabel(text: text)
            .padding(.leading, 12)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }

    @ViewBuilder
    private func item(_ section: SettingsSection) -> some View {
        if section.isVisible { itemRow(section) }
    }

    private func itemRow(_ section: SettingsSection) -> some View {
        SettingsSidebarItem(section: section, selected: section == selected) {
            app.homeRoute = .settings(section)
        }
    }
}

private struct SettingsSidebarItem: View {
    let section: SettingsSection
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 18)
                    .foregroundStyle(section.accent.opacity(selected ? 1 : 0.75))
                Text(section.title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.62))
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.1 : hovering ? 0.05 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct SettingsContent: View {
    let section: SettingsSection

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                switch section {
                case .account: AccountPage()
                case .general: GeneralPage()
                case .invite: InvitePage()
                case .models: ModelsPage()
                case .memory: MemoryPage()
                case .tools: ToolsPage()
                case .skills: SkillsPage()
                case .control: ControlPage()
                case .voice: VoicePage()
                case .microphone: MicrophonePage()
                case .dictation: DictationPage()
                case .shortcuts: ShortcutsPage()
                case .cursor: CursorPage()
                case .agents: AgentsPage()
                case .integrations: IntegrationsPage()
                }
            }
            .padding(.leading, 28)
            .padding(.trailing, 30)
            .padding(.top, 60)
            .padding(.bottom, 30)
            .environment(\.settingsSection, section)
            Color.clear.frame(height: 1).id(Self.bottomID)
        }
        .scrollIndicators(.never)
        .onAppear {
            // Visual QA: `-settingsScroll bottom` shows the end of long pages.
            guard Self.scrollsToBottom else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        }
        }
    }

    private static let bottomID = "settings-bottom"
    private static var scrollsToBottom: Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-settingsScroll"), i + 1 < args.count else { return false }
        return args[i + 1] == "bottom"
    }
}
