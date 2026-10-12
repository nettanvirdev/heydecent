import SwiftUI

/// The Home window: grows out of the notch and stays attached to it.
struct HomeContainer: View {
    let metrics: NotchMetrics
    private var app: AppState { AppState.shared }

    var body: some View {
        let body = NotchLayout.homeBody
        let column = metrics.size
        let silhouette = HomeSilhouette(columnWidth: column.width, columnHeight: column.height, cornerRadius: 20, fillet: 10)
        ZStack(alignment: .top) {
            silhouette
                .fill(Color.black)
                .shadow(color: .black.opacity(0.5), radius: 26, y: 14)

            HStack(spacing: 0) {
                if case .settings(let section) = route {
                    SettingsSidebar(selected: section)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                } else if route.isChat {
                    ChatSidebar()
                        .transition(.move(edge: .leading).combined(with: .opacity))
                } else if !app.sidebarCollapsed, app.previewArtifact == nil {
                    HomeSidebar()
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                ZStack(alignment: .topTrailing) {
                    detailBackground
                    detail
                    windowControls
                }
            }
            .frame(width: body.width, height: body.height)
            .background {
                if case .settings(let section) = route {
                    NotchSurface(accent: section.accent, reach: 2.4, anchor: 0.5, intensity: 0.32, hotspot: false)
                } else if route.isChat {
                    NotchSurface(accent: settingsAccent, reach: 2.4, anchor: 0.5, intensity: 0.32, hotspot: false)
                }
            }
            .environment(\.accent, settingsAccent)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.top, column.height)

            if let modal = app.modal {
                ZStack {
                    Color.black.opacity(0.45)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .onTapGesture { app.modal = nil }
                    HomeModalView(modal: modal)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                }
                .frame(width: body.width, height: body.height)
                .padding(.top, column.height)
            }
        }
        .frame(width: body.width, height: column.height + body.height)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: app.homeRoute)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: app.sidebarCollapsed)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: app.previewArtifact)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: app.modal)
        .onExitCommand {
            if app.modal != nil { app.modal = nil } else { app.closeHome() }
        }
    }

    @ViewBuilder
    private var detailBackground: some View {
        if case .settings = route {
            Color.clear
        } else if route.isChat {
            Color.clear
        } else {
            homeGradient
        }
    }

    private var homeGradient: some View {
        LinearGradient(stops: [
            .init(color: .black, location: 0),
            .init(color: Color(hex: 0x141414), location: 0.18),
            .init(color: Color(hex: 0x1C1C1C), location: 0.5),
            .init(color: Color(hex: 0x1E1E1E), location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    private var settingsAccent: Color {
        if case .settings(let section) = route { return section.accent }
        if case .session = route { return Accent.teal }
        return Accent.blue
    }

    /// Without Buddies, Home is only Settings: any Buddy route shows General instead.
    private var route: HomeRoute {
        if !Features.buddies, case .agent = app.homeRoute { return .settings(.general) }
        return app.homeRoute
    }

    @ViewBuilder
    private var detail: some View {
        switch route {
        case .agent(let id):
            if id == "suggestions" {
                SuggestionsView()
            } else if let agent = app.agent(id) {
                AgentDetailView(agent: agent)
                    .id(agent.id)
            } else {
                SuggestionsView()
            }
        case .settings(let section):
            SettingsContent(section: section)
                .id(section)
        case .chat:
            ChatView()
        case .session(let id):
            ChatView(sessionID: id)
                .id(id)
        }
    }

    private var windowControls: some View {
        HStack(spacing: 4) {
            if app.sidebarCollapsed, case .agent = route {
                IconButton(systemName: "sidebar.left", size: 14, frame: 30, color: Theme.textSecondary) {
                    app.sidebarCollapsed = false
                }
                .help("Show sidebar")
            }
            Spacer()
            if !(app.profileOpen || app.previewArtifact != nil) {
                // The compact view is the Buddies peek.
                if Features.buddies {
                    IconButton(systemName: "rectangle.on.rectangle", size: 14, frame: 30, color: Theme.textSecondary) {
                        app.closeHome()
                        app.after(0.35) { app.openPeek() }
                    }
                    .help("Compact view")
                }
                IconButton(systemName: "xmark", size: 15, frame: 30, color: Theme.textSecondary) {
                    app.closeHome()
                }
                .help("Close")
            }
        }
        .padding(.top, 14)
        .padding(.horizontal, 16)
    }
}

// MARK: - Sidebar

struct HomeSidebar: View {
    @Bindable private var app = AppState.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BrandLogo(size: 20)
                Spacer()
                Button { app.modal = .upgrade } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkle").font(.system(size: 12, weight: .bold))
                        Text("Upgrade")
                    }
                }
                .buttonStyle(CandyButtonStyle(height: 30, fontSize: 14.5, horizontalPadding: 16))
            }
            .padding(.leading, 26)
            .padding(.trailing, 20)
            .padding(.top, 24)

            HStack(spacing: 8) {
                IconButton(systemName: "sidebar.left", size: 15, frame: 30, color: Theme.textSecondary) {
                    app.sidebarCollapsed = true
                }
                .help("Hide sidebar")
                DarkSearchField(placeholder: "Search", text: $app.homeSearch)
                Button { app.modal = .newBuddy } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
                }
                .buttonStyle(.plain)
                .help("New \(Brand.agent)")
            }
            .padding(.leading, 20)
            .padding(.trailing, 20)
            .padding(.top, 18)

            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(app.visibleAgents.enumerated()), id: \.element.id) { index, agent in
                        SidebarAgentRow(
                            agent: agent,
                            selected: app.homeRoute == .agent(agent.id),
                            showsDivider: index < app.visibleAgents.count - 1 && app.homeRoute != .agent(agent.id) && app.homeRoute != .agent(app.visibleAgents[index + 1].id)
                        )
                        .id(agent.id)
                    }
                    if app.visibleAgents.isEmpty {
                        Text("No \(Brand.agents) match “\(app.homeSearch)”")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.top, 30)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.top, 10)
            }
            .scrollIndicators(.never)
            .onAppear { proxy.scrollTo(app.selectedAgentID, anchor: .center) }
            .onChange(of: app.selectedAgentID) { proxy.scrollTo(app.selectedAgentID, anchor: .center) }
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))

            HStack(spacing: 8) {
                Button { app.openSettings(.integrations) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 11, weight: .medium))
                        Text("Apps")
                        Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                    }
                }
                .buttonStyle(DarkCapsuleButtonStyle(height: 31, fontSize: 13, horizontalPadding: 11, foreground: Theme.textSecondary, fill: Color(hex: 0x2A2A2C)))
                .fixedSize()

                Button { app.openSettings(.invite) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gift.fill").font(.system(size: 11))
                        Text("Invite & Earn")
                    }
                }
                .buttonStyle(CandyButtonStyle(tint: .mint, height: 31, fontSize: 13, horizontalPadding: 11))
                .fixedSize()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.top, 6)

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                .padding(.horizontal, 25)
                .padding(.top, 12)

            HStack(spacing: 10) {
                UserAvatar(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(DemoData.shortName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    HStack(spacing: 5) {
                        Text("Free")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                        UsageRing(progress: Double(app.talksUsed) / 25)
                    }
                }
                Spacer()
                Button { app.showShortcutsPopover.toggle() } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $app.showShortcutsPopover, arrowEdge: .bottom) {
                    ShortcutsPopover()
                }
                IconButton(systemName: "gearshape.fill", size: 16, frame: 28, color: Theme.textPrimary) {
                    app.openSettings(.general)
                }
                .help("Settings")
            }
            .padding(.leading, 25)
            .padding(.trailing, 18)
            .frame(height: 62)
        }
        .frame(width: 257)
        .background(Theme.sidebar)
    }
}

struct SidebarAgentRow: View {
    let agent: Agent
    let selected: Bool
    let showsDivider: Bool
    private var app: AppState { AppState.shared }
    @State private var hovering = false

    var body: some View {
        Button { app.selectAgent(agent.id) } label: {
            HStack(spacing: 12) {
                AgentAvatar(agent: agent, size: 39)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.name)
                            .font(.system(size: 14.5, weight: .semibold))
                            .lineLimit(1)
                            .layoutPriority(1)
                        if let badge = agent.badge, badge > 0 {
                            Text("\(badge)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(selected ? Color.black : Theme.textPrimary)
                                .padding(.horizontal, 6)
                                .frame(height: 17)
                                .background(Capsule().fill(selected ? Color.black.opacity(0.12) : Color(hex: 0x3A3A3C)))
                        }
                        Spacer(minLength: 2)
                        if let time = agent.time {
                            Text(time)
                                .font(.system(size: 12.5))
                                .foregroundStyle(selected ? Color.black.opacity(0.6) : Theme.textSecondary)
                                .fixedSize()
                        }
                    }
                    Text(agent.summary)
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? Color.black.opacity(0.62) : Theme.textSecondary)
                        .lineLimit(1)
                }
                .foregroundStyle(selected ? Color.black : Theme.textPrimary)
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .frame(height: 57)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [Theme.candy0, Theme.candy1, Theme.candy2], startPoint: .top, endPoint: .bottom))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.candyBorder, lineWidth: 1))
                        .overlay(alignment: .top) {
                            Capsule().fill(Color.white.opacity(0.85)).frame(height: 3).padding(.horizontal, 18).padding(.top, 2)
                        }
                } else {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(hovering ? 0.05 : 0))
                }
            }
            .overlay(alignment: .leading) {
                if agent.unread {
                    Circle().fill(Theme.unreadDot).frame(width: 8, height: 8).padding(.leading, 4)
                }
            }
            .overlay(alignment: .bottom) {
                if showsDivider {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).padding(.leading, 70).padding(.trailing, 14)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct UserAvatar: View {
    var size: CGFloat = 30
    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(hex: 0x5B6B8C), Color(hex: 0x2B3245)], startPoint: .top, endPoint: .bottom))
            .overlay(
                Text(String(DemoData.firstName.prefix(1)))
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .frame(width: size, height: size)
    }
}

struct UsageRing: View {
    var progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.2), lineWidth: 2)
            Circle().trim(from: 0, to: max(0.02, progress)).stroke(Theme.cursorBlue, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13)
        .help("\(Int(progress * 25)) of 25 talks used this month")
    }
}

struct ShortcutsPopover: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "keyboard").font(.system(size: 12))
                Text("Shortcuts").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    app.showShortcutsPopover = false
                    app.openSettings(.shortcuts)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "gearshape").font(.system(size: 10))
                        Text("Edit")
                    }
                }
                .buttonStyle(WhitePillButtonStyle(height: 22, fontSize: 11.5, horizontalPadding: 10))
            }
            row("Talk", "Hold", app.shortcutLabels[.pushToTalk] ?? [])
            row("Text", "Double-tap", Array((app.shortcutLabels[.textMode] ?? []).prefix(1)))
            row("Dictate", "Hold", app.shortcutLabels[.dictate] ?? [])
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(14)
        .frame(width: 300)
    }

    private func row(_ title: String, _ verb: String, _ keys: [String]) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold))
            Spacer()
            Text(verb).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
            ForEach(Array(keys.enumerated()), id: \.offset) { ShortcutKeyLabel(text: $0.element) }
        }
    }
}
