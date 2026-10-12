import Foundation
import Observation

/// One line in a conversation.
struct ChatEntry: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant, note }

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
}

/// A conversation. The main session is the one you talk to every day; temporary sessions are for agent work.
struct ChatSession: Codable, Identifiable, Equatable {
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

    /// Lines still sent to the brain word for word.
    var live: [ChatEntry] { entries.filter { !$0.compacted && $0.role != .note } }
}

/// Keeps the sessions and saves them to Application Support (debounced; small JSON files).
@MainActor
@Observable
final class SessionStore {
    static let shared = SessionStore()

    private(set) var main: ChatSession
    /// The reply being written right now (shown live in the conversation view).
    var streamingReply: String?

    private var saveTask: Task<Void, Never>?

    nonisolated static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HeyDecent/sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated private static var mainURL: URL { directory.appendingPathComponent("main.json") }

    private init() {
        if let data = try? Data(contentsOf: Self.mainURL),
           let session = try? Self.decoder.decode(ChatSession.self, from: data) {
            main = session
        } else {
            main = ChatSession(kind: .main, title: "Main")
        }
    }

    // MARK: Changes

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
            case .note: break
            }
            if turns.count == limit { break }
        }
        return turns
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
