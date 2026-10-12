import AppKit
import Foundation

/// Long-term memory as plain Markdown files the AI and the user both edit, loaded into every
/// conversation: USER.md (about you), DECENT.md (HeyDecent itself) and MEMORY.md (everything else).
enum MemoryFile: String, CaseIterable, Identifiable {
    case user = "USER.md"
    case decent = "DECENT.md"
    case memory = "MEMORY.md"

    /// The name the brain uses in `[[remember:<key>|…]]`.
    var key: String {
        switch self {
        case .user: "user"
        case .decent: "decent"
        case .memory: "memory"
        }
    }

    init?(key: String) {
        guard let file = Self.allCases.first(where: { $0.key == key.lowercased() }) else { return nil }
        self = file
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .user: "About you"
        case .decent: "About \(Brand.name)"
        case .memory: "Everything else"
        }
    }

    var blurb: String {
        switch self {
        case .user: "Who you are, what you're working on, what you like. \(Brand.name) adds to it when you tell it to remember something."
        case .decent: "\(Brand.name)'s own notes: how it should talk to you and things it has learned."
        case .memory: "Things worth keeping that aren't about you: project details, decisions, links, things to follow up on."
        }
    }

    static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HeyDecent/memory", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var url: URL { Self.directory.appendingPathComponent(rawValue) }

    private var starter: String {
        switch self {
        case .user:
            return "# About me\n\n<!-- Anything here is remembered in every conversation. HeyDecent adds notes below when you ask it to remember something. -->\n\n## Notes\n"
        case .decent:
            return "# About HeyDecent\n\n<!-- How HeyDecent should behave with you, and what it has learned. -->\n\n## Notes\n"
        case .memory:
            return "# Memory\n\n<!-- Anything else worth keeping: project details, decisions, links, follow-ups. -->\n\n## Notes\n"
        }
    }

    /// The file's text, created with a starter template the first time.
    func read() -> String {
        if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        write(starter)
        return starter
    }

    func write(_ text: String) {
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Adds a dated bullet to the file's notes.
    func remember(_ note: String) {
        let clean = note.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard !clean.isEmpty else { return }
        var text = read()
        if text.localizedCaseInsensitiveContains(clean) { return }
        if !text.hasSuffix("\n") { text += "\n" }
        let day = Date().formatted(.dateTime.year().month(.abbreviated).day())
        text += "- \(clean) (\(day))\n"
        write(text)
    }

    func revealInFinder() {
        _ = read()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Both files for the system prompt, without HTML comments; empty if nothing useful is in them.
    static func promptBlock() -> String {
        let parts = allCases.compactMap { file -> String? in
            let text = file.read()
                .replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Only headings left: nothing to remember yet.
            let content = text.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return content.isEmpty ? nil : "<\(file.rawValue)>\n\(text)\n</\(file.rawValue)>"
        }
        return parts.joined(separator: "\n\n")
    }
}
