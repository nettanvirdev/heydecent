import SwiftUI

/// Top-right corner: the docked stack of Buddy avatars and the "Done" toast.
struct TopRightView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if !app.stackIDs.isEmpty {
                AgentStack()
                    .padding(.top, 54)
                    .padding(.trailing, 24)
                    .transition(.opacity)
            }
            if let id = app.toastAgentID, let agent = app.agent(id) {
                AgentToast(agent: agent)
                    .padding(.top, 62)
                    .padding(.trailing, 26)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing))
                    ))
                    .id(id)
            }
        }
        .frame(width: WindowRegistry.topRightSize.width, height: WindowRegistry.topRightSize.height, alignment: .topTrailing)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: app.stackIDs)
        .animation(.spring(response: 0.4, dampingFraction: 0.82), value: app.toastAgentID)
    }
}

private struct AgentStack: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 8) {
            Button {
                app.stackCollapsed.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: app.stackCollapsed ? "chevron.down" : "chevron.up")
                        .font(.system(size: 9, weight: .bold))
                    if app.stackCollapsed {
                        Text("\(app.stackIDs.count)").font(.system(size: 10, weight: .bold))
                    }
                }
                .foregroundStyle(Color(hex: 0x6E9BFF))
                .frame(width: 42, height: 18)
                .background(Capsule().fill(Color(hex: 0x15161C).opacity(0.92)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(app.stackCollapsed ? "Show \(Brand.agents)" : "Hide \(Brand.agents)")

            if !app.stackCollapsed {
                ForEach(app.stackIDs, id: \.self) { id in
                    if let agent = app.agent(id) {
                        StackAvatar(agent: agent)
                            .transition(.scale(scale: 0.3).combined(with: .opacity))
                    }
                }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: app.stackCollapsed)
    }
}

private struct StackAvatar: View {
    let agent: Agent
    @State private var hovering = false
    private var app: AppState { AppState.shared }

    var body: some View {
        Button {
            if app.toastAgentID == agent.id { app.dismissToast() } else { app.showToast(agent.id) }
        } label: {
            AgentAvatar(agent: agent, size: 40, ring: true)
                .overlay(alignment: .topTrailing) {
                    if agent.unread {
                        Circle().fill(Theme.unreadDot)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1))
                            .offset(x: 1, y: -1)
                    }
                }
                .scaleEffect(hovering ? 1.08 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(agent.name)
    }
}

private struct AgentToast: View {
    let agent: Agent
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AgentAvatar(agent: agent, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .layoutPriority(1)
                    HStack(spacing: 5) {
                        Circle().fill(agent.status.color).frame(width: 6, height: 6)
                        Text(agent.status.label)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(agent.status.color)
                    }
                }
                Spacer(minLength: 4)
                Button("Open") {
                    app.dismissToast()
                    app.openHome(agentID: agent.id)
                }
                .buttonStyle(DarkCapsuleButtonStyle(height: 24, fontSize: 12.5, horizontalPadding: 10, fill: Color(hex: 0x37373A)))
                .fixedSize()
                Button {
                    app.markRead(agent.id)
                    app.dismissToast()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color(hex: 0x37373A)))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Text(agent.latestUpdate)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if let artifact = agent.artifacts.first {
                Button {
                    app.dismissToast()
                    app.openHome(agentID: agent.id)
                    app.previewArtifact = artifact
                } label: {
                    HStack(spacing: 12) {
                        ArtifactThumbnail(kind: artifact.kind)
                            .frame(width: 46, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.8), lineWidth: 1.5))
                            .rotationEffect(.degrees(-3))
                            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(agent.artifacts.count) file\(agent.artifacts.count == 1 ? "" : "s")")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text("Click to open")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let next = agent.nextSteps.first {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Suggested next:")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary.opacity(1.3))
                    Button(next) {
                        app.dismissToast()
                        app.openHome(agentID: agent.id)
                        app.sendChat(to: agent.id, text: next)
                    }
                    .buttonStyle(DarkCapsuleButtonStyle(height: 24, fontSize: 11.5, horizontalPadding: 9, fill: Color(hex: 0x3A3A3D)))
                }
            }

            HStack(spacing: 8) {
                Button {
                    CursorModel.shared.say("hold control + option and talk to \(agent.name.lowercased())", hold: 3)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "mic.fill").font(.system(size: 12, weight: .semibold))
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Follow up").font(.system(size: 13, weight: .bold))
                            Text("hold control + option").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.black.opacity(0.55)).fixedSize()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .foregroundStyle(.black)
                    .background(CandyCapsule())
                }
                .buttonStyle(.plain)

                Button {
                    app.dismissToast()
                    app.openTextMode()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "keyboard").font(.system(size: 11))
                        Text("Type...")
                    }
                    .fixedSize()
                }
                .buttonStyle(DarkCapsuleButtonStyle(height: 40, fontSize: 13, horizontalPadding: 12, foreground: Theme.textSecondary, fill: Color(hex: 0x2A2A2C)))
                .fixedSize()
            }

            if app.toastHistoryOpen {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(agent.messages.suffix(4)) { message in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: message.role == .user ? "person.fill" : (message.role == .activity ? "checkmark.circle" : "bubble.left.fill"))
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.textTertiary)
                                .padding(.top, 2)
                            Text(message.text)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(2)
                        }
                    }
                }
                .transition(.opacity)
            }

            HStack {
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { app.toastHistoryOpen.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Text("History")
                        Image(systemName: app.toastHistoryOpen ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary.opacity(1.3))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 272)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.toast)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
        )
    }
}
