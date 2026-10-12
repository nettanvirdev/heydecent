import SwiftUI

// MARK: - Sidebar

/// Sessions on the left of the conversation window: the main session, then agent work.
struct ChatSidebar: View {
    private var app: AppState { AppState.shared }
    private var store: SessionStore { SessionStore.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                BrandLogo(size: 20)
                Text(Brand.name)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(height: 26)
            .padding(.leading, 26)
            .padding(.top, 26)
            .padding(.bottom, 18)

            VStack(alignment: .leading, spacing: 2) {
                SidebarRow(title: "Main session", symbol: "text.bubble.fill", accent: Accent.blue, selected: app.homeRoute == .chat) {
                    app.openChat()
                }
                NotchLabel(text: "Agent work")
                    .padding(.leading, 12)
                    .padding(.top, 18)
                    .padding(.bottom, 6)
            }
            .padding(.horizontal, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.temporary) { session in
                        AgentSessionRow(session: session, selected: app.homeRoute == .session(session.id))
                    }
                    if store.temporary.isEmpty {
                        Text("Research agents you start show up here.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.4))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 8)
                    }
                    SidebarRow(title: "New agent task", symbol: "plus", accent: Accent.teal, selected: false) {
                        app.modal = .newAgentTask
                    }
                }
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.never)

            SidebarRow(title: "Settings", symbol: "gearshape.fill", accent: Accent.lavender, selected: false) {
                app.openSettings(app.lastSettingsSection)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
        .frame(width: 200)
    }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    let accent: Color
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 18)
                    .foregroundStyle(accent.opacity(selected ? 1 : 0.75))
                Text(title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.62))
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.1 : hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Conversation

/// A conversation with a box to type in: the main session (everything you and HeyDecent have said)
/// or, with `sessionID`, an agent's work session (its tool calls and report).
struct ChatView: View {
    var sessionID: UUID?
    @Bindable private var app = AppState.shared
    private var store: SessionStore { SessionStore.shared }
    private var runner: AgentRunner { AgentRunner.shared }
    private var draft: String {
        get { SessionStore.shared.drafts[sessionID] ?? "" }
        nonmutating set { SessionStore.shared.drafts[sessionID] = newValue }
    }
    private var draftBinding: Binding<String> {
        Binding(get: { SessionStore.shared.drafts[sessionID] ?? "" }, set: { SessionStore.shared.drafts[sessionID] = $0 })
    }
    @State private var showEarlier = false
    @FocusState private var focused: Bool

    private static let bottomID = "chat-bottom"

    init(sessionID: UUID? = nil) {
        self.sessionID = sessionID
    }

    private var isAgent: Bool { sessionID != nil }
    private var session: ChatSession? {
        guard let sessionID else { return store.main }
        return store.session(sessionID)
    }
    private var isRunning: Bool { sessionID.map { runner.isRunning($0) } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let session, isAgent { agentHeader(session) } else { header }
            }
            // Same side margins as the messages, so the ⋯ button lines up with their right edge.
            .padding(.horizontal, 28)
            .padding(.top, 56)
            .padding(.bottom, 12)

            if let session {
                transcript(session)
            } else {
                deletedState
                Spacer()
            }

            if session != nil {
                composer
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
            }
        }
        .onAppear { focused = true }
    }

    private func transcript(_ session: ChatSession) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !isAgent, session.entries.isEmpty, store.streamingReply == nil {
                        emptyState
                    }
                    if !isAgent { earlier }
                    ForEach(session.entries.filter { !$0.compacted }) { entry in
                        ChatRow(entry: entry, markdown: isAgent)
                    }
                    if isAgent {
                        if isRunning { WorkingRow(toolCalls: session.toolCalls) }
                    } else if let live = store.streamingReply {
                        ChatRow(entry: ChatEntry(role: .assistant, text: live, wire: ""), streaming: true)
                    } else if app.voice == .thinking {
                        ThinkingRow()
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.never)
            .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .onChange(of: session.entries.count) { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
            .onChange(of: store.streamingReply) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            StepRing(symbol: "text.bubble.fill", accent: Accent.blue, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                NotchLabel(text: "Main session")
                Text("Conversation")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Everything you've talked about. It remembers across restarts.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.58))
            }
            Spacer(minLength: 8)
            MemoryMeter(session: store.main)
            Menu {
                Button("Compact now") { Task { await Compactor.compactMain(keep: 2) } }
                    .disabled(store.main.live.count <= 2 || Compactor.running)
                Button("Memory settings…") { app.openSettings(.memory) }
                Divider()
                Button("Clear history…", role: .destructive) { app.modal = .confirmClearHistory }
                    .disabled(store.main.entries.isEmpty)
            } label: {
                moreIcon
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func agentHeader(_ session: ChatSession) -> some View {
        HStack(alignment: .center, spacing: 16) {
            StepRing(symbol: RunStatusGlyph.symbol(session.status), accent: RunStatusGlyph.color(session.status),
                     progress: isRunning ? 0.7 : 1, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                NotchLabel(text: "Agent work")
                Text(session.title)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(statusLine(session))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if isRunning, let id = sessionID {
                Button("Stop") { runner.stop(id) }
                    .buttonStyle(NotchPillButtonStyle())
            }
            Menu {
                Button("Copy report") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.report ?? "", forType: .string)
                }
                .disabled(session.report == nil)
                Divider()
                Button("Delete…", role: .destructive) {
                    guard let id = sessionID else { return }
                    if isRunning { app.modal = .confirmDeleteSession(id) } else { app.deleteSession(id) }
                }
            } label: {
                moreIcon
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private var moreIcon: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Color.white.opacity(0.6))
            .frame(width: 30, height: 30)
            .background(Circle().fill(Color.white.opacity(0.08)))
            .contentShape(Circle())
    }

    private func statusLine(_ session: ChatSession) -> String {
        let model = session.model.flatMap { AnthropicProvider.config(for: $0)?.model.name } ?? ""
        let calls = session.toolCalls == 1 ? "1 tool call" : "\(session.toolCalls) tool calls"
        let status: RunStatus = isRunning ? .running : session.status
        switch status {
        case .running: return "Working · \(calls)" + (model.isEmpty ? "" : " · \(model)")
        case .done: return "Finished \(AgentRunner.ago(session.finishedAt ?? session.updated)) · \(calls)" + (model.isEmpty ? "" : " · \(model)")
        case .failed: return "Couldn't finish: \(session.error ?? "something went wrong")"
        case .stopped: return "Stopped · send a message to pick it up again"
        case .idle: return "Not started"
        }
    }

    // MARK: Earlier (compacted)

    @ViewBuilder
    private var earlier: some View {
        let folded = store.main.entries.filter { $0.compacted && $0.role != .note }
        if !folded.isEmpty || !store.main.summary.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showEarlier.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "archivebox.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Accent.peach)
                        Text("\(folded.count) earlier messages are summarized in memory")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.7))
                        Spacer()
                        Text(showEarlier ? "Hide" : "Show")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showEarlier {
                    if !store.main.summary.isEmpty {
                        Text(store.main.summary)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.35)))
                    }
                    ForEach(folded) { entry in
                        ChatRow(entry: entry).opacity(0.55)
                    }
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.05)))
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nothing here yet.")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            Text("Hold ⌃⌥ and talk, double-tap ⌃, or type below. Everything you say shows up here, and \(Brand.name) remembers it.")
                .font(.system(size: 12.5))
                .foregroundStyle(Color.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 30)
    }

    private var deletedState: some View {
        Text("This agent task was deleted.")
            .font(.system(size: 13))
            .foregroundStyle(Color.white.opacity(0.5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 30)
    }

    // MARK: Composer

    private var composer: some View {
        HStack(spacing: 10) {
            TextField("", text: draftBinding, prompt: Text(placeholder).foregroundStyle(Color.white.opacity(0.4)), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit(send)
            if !isAgent {
                Button { app.voiceReplies.toggle() } label: {
                    Image(systemName: app.voiceReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(app.voiceReplies ? 0.75 : 0.4))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(app.voiceReplies ? "Replies are spoken. Click to read only." : "Replies are silent. Click to hear them.")
            }
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(canSend ? Color(hex: 0x111114) : Color.white.opacity(0.35))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(canSend ? Color.white : Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
        .padding(.leading, 16)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.07)))
    }

    private var placeholder: String {
        guard isAgent else { return "Message \(Brand.name)…" }
        return isRunning ? "Working… you can follow up when it's done" : "Ask a follow-up…"
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isRunning }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        draft = ""
        if let id = sessionID {
            runner.followUp(id, text: text)
            return
        }
        CursorModel.shared.clearAnnotation()
        Brain.shared.ask(text, speakAloud: app.voiceReplies)
    }
}

/// One line of the conversation.
private struct ChatRow: View {
    let entry: ChatEntry
    var streaming = false
    /// Agent sessions: replies are Markdown reports.
    var markdown = false

    var body: some View {
        switch entry.role {
        case .user:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(entry.text)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.1)))
                    caption
                }
            }
        case .assistant:
            HStack(alignment: .top, spacing: 10) {
                BrandLogo(size: 14, color: markdown ? Accent.teal : Accent.blue)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill((markdown ? Accent.teal : Accent.blue).opacity(0.14)))
                VStack(alignment: .leading, spacing: 4) {
                    if markdown {
                        MarkdownText(text: entry.text)
                    } else {
                        Text(entry.text + (streaming ? " ▍" : ""))
                            .font(.system(size: 13.5))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !streaming { caption }
                }
                Spacer(minLength: markdown ? 20 : 60)
            }
        case .tool:
            ToolCallRow(entry: entry)
        case .note:
            HStack {
                Spacer()
                Text(entry.text.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(Color.white.opacity(0.4))
                    .multilineTextAlignment(.center)
                Spacer()
            }
            .padding(.vertical, 4)
        }
    }

    private var caption: some View {
        let time = entry.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        let via = entry.via == "voice" ? "spoken · " : ""
        return Text(via + time)
            .font(.system(size: 10.5))
            .foregroundStyle(Color.white.opacity(0.32))
    }
}

/// Dots while the brain works on an answer.
private struct ThinkingRow: View {
    var body: some View {
        HStack(spacing: 10) {
            BrandLogo(size: 14, color: Accent.blue)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Accent.blue.opacity(0.14)))
            ThinkingDotsRow()
        }
    }
}

private struct ThinkingDotsRow: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(Color.white)
                        .frame(width: 5, height: 5)
                        .opacity(0.3 + 0.7 * max(0, sin(t * 6 - Double(i) * 0.9)))
                }
            }
        }
    }
}

/// An agent at work: dots and how many tools it has used.
private struct WorkingRow: View {
    let toolCalls: Int

    var body: some View {
        HStack(spacing: 10) {
            BrandLogo(size: 14, color: Accent.teal)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Accent.teal.opacity(0.14)))
            ThinkingDotsRow()
            Text("Working")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }
}

/// How full the session's working memory is, against the compaction threshold.
struct MemoryMeter: View {
    let session: ChatSession

    var body: some View {
        let used = Compactor.promptTokens(session)
        let limit = max(1, Compactor.thresholdTokens)
        let fraction = min(1, Double(used) / Double(limit))
        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(fraction > 0.85 ? Accent.amber : Accent.blue)
                    .frame(width: max(4, 56 * fraction))
            }
            .frame(width: 56, height: 5)
            Text("\(Self.short(used)) / \(Self.short(limit))")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .help("Working memory: compacts automatically at \(Self.short(limit)) tokens (Settings → Memory).")
    }

    static func short(_ n: Int) -> String {
        n >= 1000 ? String(format: n >= 10_000 ? "%.0fK" : "%.1fK", Double(n) / 1000) : "\(n)"
    }
}
