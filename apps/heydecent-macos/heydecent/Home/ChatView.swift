import SwiftUI

// MARK: - Sidebar

/// Sessions on the left of the conversation window. Agent sessions arrive with agents.
struct ChatSidebar: View {
    private var app: AppState { AppState.shared }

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
                SidebarRow(title: "Main session", symbol: "text.bubble.fill", accent: Accent.blue, selected: true) {}
                NotchLabel(text: "Agent work")
                    .padding(.leading, 12)
                    .padding(.top, 18)
                    .padding(.bottom, 6)
                Text("Research agents you start show up here.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .padding(.horizontal, 12)
            }
            .padding(.horizontal, 14)

            Spacer(minLength: 0)

            SidebarRow(title: "Settings", symbol: "gearshape.fill", accent: Accent.lavender, selected: false) {
                app.openSettings(.general)
            }
            .padding(.horizontal, 14)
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

/// The main session: everything you and HeyDecent have said, with a box to type in.
struct ChatView: View {
    @Bindable private var app = AppState.shared
    private var store: SessionStore { SessionStore.shared }
    @State private var draft = ""
    @State private var showEarlier = false
    @FocusState private var focused: Bool

    private static let bottomID = "chat-bottom"

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.leading, 28)
                .padding(.trailing, 70)
                .padding(.top, 56)
                .padding(.bottom, 12)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if store.main.entries.isEmpty, store.streamingReply == nil {
                            emptyState
                        }
                        earlier
                        ForEach(store.main.entries.filter { !$0.compacted }) { entry in
                            ChatRow(entry: entry)
                        }
                        if let live = store.streamingReply {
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
                .onChange(of: store.main.entries.count) { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
                .onChange(of: store.streamingReply) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }

            composer
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 20)
        }
        .onAppear { focused = true }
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
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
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

    // MARK: Composer

    private var composer: some View {
        HStack(spacing: 10) {
            TextField("", text: $draft, prompt: Text("Message \(Brand.name)…").foregroundStyle(Color.white.opacity(0.4)), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit(send)
            Button { app.voiceReplies.toggle() } label: {
                Image(systemName: app.voiceReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(app.voiceReplies ? 0.75 : 0.4))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(app.voiceReplies ? "Replies are spoken. Click to read only." : "Replies are silent. Click to hear them.")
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

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        CursorModel.shared.clearAnnotation()
        Brain.shared.ask(text, speakAloud: app.voiceReplies)
    }
}

/// One line of the conversation.
private struct ChatRow: View {
    let entry: ChatEntry
    var streaming = false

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
                BrandLogo(size: 14, color: Accent.blue)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Accent.blue.opacity(0.14)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.text + (streaming ? " ▍" : ""))
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !streaming { caption }
                }
                Spacer(minLength: 60)
            }
        case .note:
            HStack {
                Spacer()
                Text(entry.text.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(Color.white.opacity(0.4))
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
