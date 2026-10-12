import Foundation

/// Folds older lines of a conversation into a running summary, so every turn stays fast.
/// The last few exchanges always stay word for word; facts are kept in their own section.
@MainActor
enum Compactor {
    private(set) static var running = false

    /// Compact when the prompt passes this share of the model's context window.
    static var thresholdPercent: Double {
        get { UserDefaults.standard.object(forKey: "memory.compactPercent") as? Double ?? 10 }
        set { UserDefaults.standard.set(newValue, forKey: "memory.compactPercent") }
    }

    static let percentRange: ClosedRange<Double> = 2...80

    static var contextWindow: Int { ProviderSettings.shared.brainModel.contextWindow }

    static var thresholdTokens: Int { Int(Double(contextWindow) * thresholdPercent / 100) }

    /// The prompt size: what the API reported last turn, or a rough count before the first turn.
    static func promptTokens(_ session: ChatSession) -> Int {
        if let reported = session.lastPromptTokens { return reported }
        let chars = session.live.reduce(0) { $0 + $1.wire.count } + session.summary.count + 6000
        return chars / 4
    }

    static func shouldCompact(_ session: ChatSession) -> Bool {
        !running && session.live.count > 8 && promptTokens(session) > thresholdTokens
    }

    /// Folds all but the last `keep` lines of the main session into its summary. Returns false if
    /// there was nothing to fold or the brain couldn't be reached (nothing is lost then).
    @discardableResult
    static func compactMain(keep: Int = 6) async -> Bool {
        let store = SessionStore.shared
        let live = store.main.live
        guard !running, live.count > keep else { return false }
        running = true
        defer { running = false }

        let fold = Array(live.dropLast(keep))
        let transcript = fold.map { entry -> String in
            let who = entry.role == .user ? "User" : Brand.name
            let day = entry.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            return "\(who) (\(day)): \(entry.text)"
        }.joined(separator: "\n")
        let previous = store.main.summary
        let prompt = """
        <previous_summary>
        \(previous.isEmpty ? "(none yet)" : previous)
        </previous_summary>

        <new_lines>
        \(transcript)
        </new_lines>
        """

        let settings = ProviderSettings.shared
        let brain = settings.brain
        let model = brain.models.first { $0.speed == .fastest } ?? settings.brainModel
        let request = LLMRequest(model: model.id, system: Self.instructions,
                                 messages: [LLMMessage(role: .user, parts: [.text(prompt)])], maxTokens: 1500)
        var summary = ""
        do {
            for try await event in brain.stream(request, key: settings.key(for: brain.info.id)) {
                if case .text(let t) = event { summary += t }
            }
        } catch {
            return false
        }
        summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return false }

        let folded = Set(fold.map(\.id))
        store.updateMain { session in
            session.summary = summary
            session.compactions += 1
            for i in session.entries.indices where folded.contains(session.entries[i].id) {
                session.entries[i].compacted = true
            }
            session.lastPromptTokens = nil
            session.entries.append(ChatEntry(role: .note, text: "Compacted \(fold.count) earlier messages into memory", wire: ""))
        }
        return true
    }

    private static let instructions = """
    You keep the memory of an ongoing conversation between a user and \(Brand.name), a voice assistant that lives on \
    their Mac and can see their screen. Merge the previous summary and the new lines into one updated summary that \
    replaces both.

    Keep: facts about the user (name, work, projects, preferences, people, tools they use), decisions and conclusions, \
    things promised or left open, and specifics they might refer back to later ("that error", "the second option", \
    file names, numbers, links). Drop greetings, small talk and repetition. Never invent anything. Refer to the \
    user by name or as "they"; never guess anyone's pronouns.

    Write plain Markdown with exactly these sections:
    ## Facts
    ## What we talked about
    (short bullets, oldest first, each with its day)
    ## Open threads
    Stay under 600 words. Write it as notes, not as a reply to anyone.
    """
}
