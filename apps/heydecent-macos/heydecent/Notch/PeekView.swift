import SwiftUI

/// Quick peek: hovering the notch shows every Buddy and its latest files.
struct PeekView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BrandLogo(size: 16)
                Button {
                    app.openHome(agentID: app.selectedAgentID)
                    app.modal = .upgrade
                } label: {
                    Text("Upgrade")
                }
                .buttonStyle(CandyButtonStyle(height: 22, fontSize: 12.5, horizontalPadding: 11))
                Spacer()
                IconButton(systemName: "info.circle", size: 15, frame: 26, color: Theme.textPrimary) {
                    app.openHome(agentID: app.selectedAgentID)
                    app.showShortcutsPopover = true
                }
                IconButton(systemName: "gearshape.fill", size: 15, frame: 26, color: Theme.textPrimary) {
                    app.openSettings(.general)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .frame(height: 38)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(app.agents.enumerated()), id: \.element.id) { index, agent in
                        PeekRow(agent: agent, showsDivider: index < app.agents.count - 1)
                    }
                }
                .padding(.top, 4)
            }
            .scrollIndicators(.never)

            HStack(spacing: 8) {
                Button { app.openSettings(.integrations) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 11, weight: .medium))
                        Text("Apps")
                        Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                    }
                }
                .buttonStyle(DarkCapsuleButtonStyle(height: 30, fontSize: 13, horizontalPadding: 12, foreground: Theme.textSecondary, fill: Color(hex: 0x2A2A2C)))

                Button { app.openSettings(.invite) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gift.fill").font(.system(size: 11))
                        Text("Invite & Earn")
                    }
                }
                .buttonStyle(CandyButtonStyle(tint: .mint, height: 30, fontSize: 13, horizontalPadding: 12))

                Spacer()

                Button { app.openHome(agentID: app.firstUnreadOrSuggestions) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color(hex: 0x2A2A2C)))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Open Home")
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
    }
}

private struct PeekRow: View {
    let agent: Agent
    let showsDivider: Bool
    private var app: AppState { AppState.shared }
    @State private var hovering = false

    var body: some View {
        Button { app.openHome(agentID: agent.id) } label: {
            HStack(spacing: 14) {
                AgentAvatar(agent: agent, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(agent.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        if let badge = agent.badge, badge > 0 {
                            Text("\(badge)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Theme.textPrimary)
                                .padding(.horizontal, 7)
                                .frame(height: 18)
                                .background(Capsule().fill(Color(hex: 0x3A3A3C)))
                        }
                        Spacer(minLength: 4)
                        if let time = agent.time {
                            Text(time)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    Text(agent.summary)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                if !agent.artifacts.isEmpty, !agent.isSuggestions {
                    ThumbnailStack(artifacts: agent.artifacts)
                }
            }
            .padding(.leading, 26)
            .padding(.trailing, 22)
            .padding(.vertical, 8)
            .background(Color.white.opacity(hovering ? 0.05 : 0))
            .overlay(alignment: .leading) {
                if agent.unread {
                    Circle().fill(Theme.unreadDot).frame(width: 8, height: 8).padding(.leading, 10)
                }
            }
            .overlay(alignment: .bottom) {
                if showsDivider {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).padding(.leading, 86).padding(.trailing, 22)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Small overlapping file cards on the right of a row.
struct ThumbnailStack: View {
    let artifacts: [Artifact]
    var size = CGSize(width: 34, height: 42)

    var body: some View {
        ZStack {
            ForEach(Array(artifacts.prefix(3).enumerated().reversed()), id: \.element.id) { i, artifact in
                ArtifactThumbnail(kind: artifact.kind)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .rotationEffect(.degrees(Double(i) * -6))
                    .offset(x: CGFloat(i) * -12)
            }
        }
        .frame(width: size.width + CGFloat(min(artifacts.count, 3) - 1) * 12, height: size.height + 6, alignment: .trailing)
    }
}
