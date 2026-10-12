import Foundation
import Observation

/// One line in a conversation.
nonisolated struct ChatEntry: Codable, Identifiable, Equatable {
    /// `tool` lines are an agent's tool calls (shown in the transcript, never sent as text).
    enum Role: String, Codable { case user, assistant, note, tool }

    var id = UUID()
    var role: Role
    /// What the conversation view shows (the question, or the reply without drawing tags).
    var text: String
    /// What the brain sees for this line: the user's text with its context block, or the raw reply with tags.
    var wire: String
    var date = Date()
    /// "voice" or "text" for user lines.
    var via: String?
    /// Folded into the session's memory summary; shown greyed, no longer sent.
    var compacted = false

    // Tool lines only (`text` is the tool's short input).
    /// The tool's qualified name.
    var tool: String?
    /// What the tool returned, cut for display. Nil while it's still running.
    var detail: String?
    var isError: Bool?

    /// Assistant lines: what it really did on the Mac in that answer (shown to the brain next turn, never as its words).
    var actions: [String]?

    /// Older answers kept the actions in their own text as `<did>…</did>`: move them out.
    mutating func liftActionNotes() {
        guard role == .assistant, wire.contains("<did>") || text.contains("<did>") else { return }
        var found: [String] = []
        for m in wire.matches(of: #/<did>(.*?)</did>/#.dotMatchesNewlines()) {
            found += String(m.1).components(separatedBy: " · ").filter { !$0.isEmpty }
        }
        var unique: [String] = []
        for a in found where !unique.contains(a) { unique.append(a) }
        if !unique.isEmpty { actions = (actions ?? []) + unique }
        wire = ReplyParser.stripActionNotes(wire)
        text = ReplyParser.stripActionNotes(text)
    }
}

/// Where an agent run stands.
nonisolated enum RunStatus: String, Codable {
    case idle, running, done, failed, stopped
}

/// A conversation. The main session is the one you talk to every day; temporary sessions are for agent work.
nonisolated struct ChatSession: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case main, temporary }

    var id = UUID()
    var kind: Kind
    var title: String
    var created = Date()
    var updated = Date()
    var entries: [ChatEntry] = []
    /// What compaction remembers of the older, folded lines.
    var summary = ""
    var compactions = 0
    /// The brain's prompt size on the last turn (from the API's usage report).
    var lastPromptTokens: Int?

    // Agent work (temporary sessions).
    var status: RunStatus = .idle
    /// What the agent was asked to do.
    var task = ""
    var finishedAt: Date?
    /// The final report (Markdown) and its one-line spoken summary.
    var report: String?
    var reportSummary: String?
    var error: String?
    /// The model the agent ran on.
    var model: String?
    var toolCalls = 0
    /// Tokens used by all requests (input incl. cache + output).
    var tokensUsed = 0
    /// Finished but not opened yet.
    var unread = false
    /// The agent's API conversation (`messages` with every content block) as JSON, so a follow-up can continue it.
    var wire: String?

    /// Lines still sent to the brain word for word.
    var live: [ChatEntry] { entries.filter { !$0.compacted && $0.role != .note && $0.role != .tool } }

    init(id: UUID = UUID(), kind: Kind, title: String, task: String = "") {
        self.id = id
        self.kind = kind
        self.title = title
        self.task = task
    }

    /// Fields missing on disk get their defaults, so older files still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .main
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Main"
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? created
        entries = try c.decodeIfPresent([ChatEntry].self, forKey: .entries) ?? []
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        compactions = try c.decodeIfPresent(Int.self, forKey: .compactions) ?? 0
        lastPromptTokens = try c.decodeIfPresent(Int.self, forKey: .lastPromptTokens)
        status = (try? c.decodeIfPresent(RunStatus.self, forKey: .status)) ?? .idle
        task = try c.decodeIfPresent(String.self, forKey: .task) ?? ""
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        report = try c.decodeIfPresent(String.self, forKey: .report)
        reportSummary = try c.decodeIfPresent(String.self, forKey: .reportSummary)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        toolCalls = try c.decodeIfPresent(Int.self, forKey: .toolCalls) ?? 0
        tokensUsed = try c.decodeIfPresent(Int.self, forKey: .tokensUsed) ?? 0
        unread = try c.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        wire = try c.decodeIfPresent(String.self, forKey: .wire)
    }
}

/// Keeps the sessions and saves them to Application Support (debounced; small JSON files):
/// `main.json` for the main session and `<uuid>.json` for each temporary (agent) session.
@MainActor
@Observable
final class SessionStore {
    static let shared = SessionStore()

    private(set) var main: ChatSession
    /// Agent sessions, newest first.
    private(set) var temporary: [ChatSession] = []
    /// The reply being written right now (shown live in the conversation view).
    var streamingReply: String?
    /// Unsent text in each conversation's box (nil key: the main session), kept while the window is closed.
    var drafts: [UUID?: String] = [:]

    private var saveTask: Task<Void, Never>?
    private var sessionSaves: [UUID: Task<Void, Never>] = [:]

    /// Self-tests point the store at a scratch folder so they never touch real conversations.
    nonisolated(unsafe) static var directoryOverride: URL?

    nonisolated static var directory: URL {
        let dir = directoryOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HeyDecent/sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated private static var mainURL: URL { directory.appendingPathComponent("main.json") }

    nonisolated static func url(for id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    private init() {
        if let data = try? Data(contentsOf: Self.mainURL),
           var session = try? Self.decoder.decode(ChatSession.self, from: data) {
            for i in session.entries.indices { session.entries[i].liftActionNotes() }
            main = session
        } else {
            main = ChatSession(kind: .main, title: "Main")
        }
        temporary = Self.loadTemporary()
    }

    /// Every `<uuid>.json` in the folder. Runs the app quit in the middle of are marked stopped.
    private static func loadTemporary() -> [ChatSession] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var sessions: [ChatSession] = []
        for file in files where file.pathExtension == "json" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            guard let data = try? Data(contentsOf: file), var session = try? decoder.decode(ChatSession.self, from: data),
                  session.kind == .temporary else { continue }
            if session.status == .running {
                session.status = .stopped
                session.entries.append(ChatEntry(role: .note, text: "Stopped when \(Brand.name) quit", wire: ""))
            }
            sessions.append(session)
        }
        return sessions.sorted { $0.created > $1.created }
    }

    // MARK: Main session

    func appendToMain(_ entry: ChatEntry) {
        main.entries.append(entry)
        main.updated = Date()
        scheduleSave()
    }

    func updateMain(_ change: (inout ChatSession) -> Void) {
        change(&main)
        main.updated = Date()
        scheduleSave()
    }

    /// Forgets the whole conversation (memory files are kept).
    func clearMain() {
        main = ChatSession(kind: .main, title: "Main")
        streamingReply = nil
        scheduleSave()
    }

    /// Recent questions and answers, newest first (for the notch hover panel).
    func recentTurns(limit: Int = 3) -> [RecentTurn] {
        var turns: [RecentTurn] = []
        var answer: ChatEntry?
        for entry in main.entries.reversed() {
            switch entry.role {
            case .assistant: answer = entry
            case .user:
                turns.append(RecentTurn(question: entry.text, answer: answer?.text ?? "", date: entry.date))
                answer = nil
            case .note, .tool: break
            }
            if turns.count == limit { break }
        }
        return turns
    }

    // MARK: Temporary sessions

    func session(_ id: UUID) -> ChatSession? { temporary.first { $0.id == id } }

    /// A new agent session, saved right away.
    @discardableResult
    func createTemporary(title: String, task: String) -> ChatSession {
        let session = ChatSession(kind: .temporary, title: title, task: task)
        temporary.insert(session, at: 0)
        scheduleSave(session.id, delay: 0)
        return session
    }

    func updateSession(_ id: UUID, _ change: (inout ChatSession) -> Void) {
        guard let i = temporary.firstIndex(where: { $0.id == id }) else { return }
        change(&temporary[i])
        temporary[i].updated = Date()
        scheduleSave(id)
    }

    /// Removes the session and its file.
    func deleteSession(_ id: UUID) {
        temporary.removeAll { $0.id == id }
        sessionSaves.removeValue(forKey: id)?.cancel()
        try? FileManager.default.removeItem(at: Self.url(for: id))
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = main
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let data = try? SessionStore.encoder.encode(snapshot) else { return }
            try? data.write(to: SessionStore.mainURL, options: .atomic)
        }
    }

    private func scheduleSave(_ id: UUID, delay: Int = 400) {
        sessionSaves[id]?.cancel()
        guard let snapshot = session(id) else { return }
        sessionSaves[id] = Task.detached(priority: .utility) {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled, let data = try? SessionStore.encoder.encode(snapshot) else { return }
            try? data.write(to: SessionStore.url(for: id), options: .atomic)
        }
    }

    /// Writes everything pending now (self-tests; quitting).
    func flush() {
        if let data = try? Self.encoder.encode(main) { try? data.write(to: Self.mainURL, options: .atomic) }
        for session in temporary where sessionSaves[session.id] != nil {
            sessionSaves[session.id]?.cancel()
            if let data = try? Self.encoder.encode(session) { try? data.write(to: Self.url(for: session.id), options: .atomic) }
        }
        sessionSaves = [:]
    }

    nonisolated static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    nonisolated static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
