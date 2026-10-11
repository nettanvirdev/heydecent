import SwiftUI

struct AgentDetailView: View {
    let agent: Agent
    private var app: AppState { AppState.shared }

    var body: some View {
        HStack(spacing: 0) {
            AgentChatColumn(agent: agent)
            if let artifact = app.previewArtifact {
                DocumentPreview(artifact: artifact) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { app.previewArtifact = nil }
                }
                .padding(.vertical, 12)
                .padding(.trailing, 12)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if app.profileOpen {
                AgentProfilePanel(agent: agent)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: app.previewArtifact)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: app.profileOpen)
    }
}

private struct AgentChatColumn: View {
    let agent: Agent
    @Bindable private var app = AppState.shared
    @State private var typing = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(agent.messages) { message in
                            MessageView(message: message)
                                .id(message.id)
                        }
                        if !agent.nextSteps.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionLabel(text: "Next steps")
                                FlowChips(items: agent.nextSteps) { step in
                                    app.sendChat(to: agent.id, text: step)
                                }
                            }
                            .padding(.top, 6)
                        }
                        Color.clear.frame(height: 4).id("bottom")
                    }
                    .padding(.horizontal, 44)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.never)
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: agent.messages.count) {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            composer
        }
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        ZStack(alignment: .topLeading) {
            headerCenter
                .frame(maxWidth: .infinity)
            if app.previewArtifact != nil {
                // Sidebar is hidden while previewing; keep the brand + upgrade visible.
                HStack(spacing: 16) {
                    BrandLogo(size: 20)
                    Button { app.modal = .upgrade } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkle").font(.system(size: 12, weight: .bold))
                            Text("Upgrade")
                        }
                    }
                    .buttonStyle(CandyButtonStyle(height: 30, fontSize: 14.5, horizontalPadding: 16))
                }
                .padding(.leading, 26)
                .padding(.top, 26)
                .transition(.opacity)
            }
        }
    }

    private var headerCenter: some View {
        VStack(spacing: 6) {
            AgentAvatar(agent: agent, size: 36)
            Button {
                app.previewArtifact = nil
                app.profileOpen.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(agent.name)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                }
            }
            .buttonStyle(DarkCapsuleButtonStyle(height: 24, fontSize: 13, horizontalPadding: 10, fill: Color(hex: 0x262628)))
        }
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 12) {
                ZStack(alignment: .topLeading) {
                    HoldToTalkButton(title: app.voice == .listening ? "Listening… release to send" : (app.previewArtifact == nil && !app.profileOpen ? "Hold Control + Option to talk" : "Hold Control + Option"), agentID: agent.id)
                        .padding(.top, 34)
                    CloudMascot(palette: agent.palette, width: 92, showPaws: true, bob: true)
                        .padding(.leading, -12)
                        .allowsHitTesting(false)
                }
                .frame(maxWidth: 330)

                if app.profileOpen {
                    EmptyView()
                } else if typing {
                    HStack(spacing: 8) {
                        TextField("", text: $app.chatDraft, prompt: Text("Type…").foregroundStyle(Theme.textSecondary))
                            .textFieldStyle(.plain)
                            .font(.system(size: 14))
                            .focused($fieldFocused)
                            .onSubmit(send)
                        Button(action: send) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Theme.candy2))
                        }
                        .buttonStyle(.plain)
                        .disabled(app.chatDraft.isEmpty)
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 6)
                    .frame(height: 40)
                    .background(Capsule().fill(Color(hex: 0x1E1F22)).overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)))
                    .transition(.opacity)
                } else {
                    Button {
                        typing = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { fieldFocused = true }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "keyboard").font(.system(size: 13))
                            Text("Type…")
                            Spacer(minLength: 0)
                        }
                        .frame(width: 118)
                    }
                    .buttonStyle(DarkCapsuleButtonStyle(height: 40, fontSize: 14, horizontalPadding: 16, foreground: Theme.textSecondary, fill: Color(hex: 0x1E1F22)))
                }
            }
            Text("Release to send")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textTertiary.opacity(1.4))
                .padding(.leading, 16)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .animation(.easeOut(duration: 0.2), value: typing)
    }

    private func send() {
        app.sendChat(to: agent.id, text: app.chatDraft)
        app.chatDraft = ""
    }
}

/// Press and hold to talk to this Buddy (mirrors holding ⌃⌥).
struct HoldToTalkButton: View {
    let title: String
    let agentID: String
    @State private var pressing = false
    private var app: AppState { AppState.shared }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.fill").font(.system(size: 13, weight: .semibold))
            Text(title).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(.leading, 64) // leave room for the mascot sitting on the left end
        .padding(.trailing, 12)
        .font(.system(size: 14.5, weight: .semibold))
        .foregroundStyle(.black)
        .shadow(color: .white.opacity(0.65), radius: 0, y: 1)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .background(CandyCapsule(pressed: pressing))
        .scaleEffect(pressing ? 0.98 : 1)
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressing else { return }
                    pressing = true
                    app.voice = .listening
                    CursorModel.shared.mode = .listening
                }
                .onEnded { _ in
                    pressing = false
                    CursorModel.shared.mode = .pointer
                    app.voice = .thinking
                    let agent = app.agent(agentID)
                    app.after(0.6) {
                        app.voice = .idle
                        app.sendChat(to: agentID, text: agent?.nextSteps.first ?? "Can you keep going?")
                    }
                }
        )
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: pressing)
    }
}

private struct MessageView: View {
    let message: ChatMessage
    private var app: AppState { AppState.shared }

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 80)
                Text(message.text)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x2C2C2F)))
            }
        case .activity:
            HStack(spacing: 7) {
                if message.text.hasSuffix("…") {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                }
                Text(message.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
            }
        case .agent:
            VStack(alignment: .leading, spacing: 8) {
                if let artifact = message.artifact {
                    Button { app.previewArtifact = artifact } label: {
                        Text("Open \(artifact.fileName)")
                            .font(.system(size: 14.5))
                            .foregroundStyle(Color(hex: 0x5B8DEF))
                    }
                    .buttonStyle(.plain)
                    if let meta = message.meta {
                        HStack(spacing: 8) {
                            Text(meta).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(message.text, forType: .string)
                                CursorModel.shared.say("copied!", hold: 1.2)
                            } label: {
                                Image(systemName: "doc.on.doc").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                            .buttonStyle(.plain)
                            .help("Copy message")
                        }
                    }
                    Text(message.text)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textPrimary)
                    ArtifactCard(artifact: artifact) { app.previewArtifact = artifact }
                        .padding(.top, 4)
                        .padding(.leading, 4)
                } else {
                    Text(message.text)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Simple wrapping chips.
struct FlowChips: View {
    let items: [String]
    let action: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button { action(item) } label: {
                    Text(item).lineLimit(1).truncationMode(.tail)
                }
                .buttonStyle(DarkCapsuleButtonStyle(height: 28, fontSize: 13, horizontalPadding: 12, fill: Color(hex: 0x262628)))
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let rows = arrange(width: width, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let maxRow = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? maxRow, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x: CGFloat
            switch alignment {
            case .center: x = bounds.minX + (bounds.width - row.width) / 2
            case .trailing: x = bounds.maxX - row.width
            default: x = bounds.minX
            }
            for index in row.indices {
                var size = subviews[index].sizeThatFits(.unspecified)
                size.width = min(size.width, bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (i, sub) in subviews.enumerated() {
            var size = sub.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            let extra = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if extra > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(i)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Profile panel

struct AgentProfilePanel: View {
    let agent: Agent
    private var app: AppState { AppState.shared }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                HStack {
                    IconButton(systemName: "xmark", size: 13, frame: 26, color: Theme.textSecondary) {
                        app.profileOpen = false
                    }
                    Spacer()
                }
                AgentAvatar(agent: agent, size: 120)
                Button { app.modal = .editCharacter(agent.id) } label: {
                    Label("Edit character", systemImage: "pencil").labelStyle(TightLabelStyle())
                }
                .buttonStyle(WhitePillButtonStyle(height: 30, fontSize: 13.5, horizontalPadding: 16))
                .offset(y: -18)
                .padding(.bottom, -18)
                Text(agent.name)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Text(agent.role)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.textSecondary)
                Text(agent.description)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(hex: 0xC2C2C8))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Routines")
                    Text("No routines yet. Ask this \(Brand.agent) to do something “every morning”, “every few hours”, or “every Monday” and it will run here on repeat.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(GroupBackground(cornerRadius: 12))
                }
                .padding(.top, 12)

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Artifacts")
                    if agent.artifacts.isEmpty {
                        Text("Files this \(Brand.agent) makes will show up here.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        HStack(spacing: 10) {
                            ForEach(agent.artifacts) { artifact in
                                Button { app.previewArtifact = artifact } label: {
                                    ArtifactThumbnail(kind: artifact.kind)
                                        .frame(width: 112, height: 104)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .padding(4)
                                        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(hex: 0xE6E0FA)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .scrollIndicators(.never)
        .frame(width: 320)
        .background(Color(hex: 0x1A1A1A))
        .overlay(Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1), alignment: .leading)
    }
}
