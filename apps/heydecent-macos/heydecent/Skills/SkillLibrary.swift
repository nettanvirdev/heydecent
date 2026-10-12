import AppKit
import Foundation

/// A skill: a folder with a SKILL.md (a name and a one-line description at the top, then instructions),
/// plus any reference files. Like Claude's Agent Skills: the brain sees every skill's name and description,
/// and reads the full SKILL.md (and its files) only when a request calls for it.
nonisolated struct Skill: Identifiable, Equatable, Sendable {
    /// The folder's path.
    var id: String { folder.path }
    var name: String
    var description: String
    var folder: URL
    /// Imported into HeyDecent's own skills folder (vs. living in a folder the user added).
    var imported: Bool
    var enabled: Bool

    var skillFile: URL { folder.appendingPathComponent("SKILL.md") }
}

@MainActor
@Observable
final class SkillLibrary {
    static let shared = SkillLibrary()

    /// Marks the skill tool among the tools.
    nonisolated static let serverID = UUID(uuidString: "736B696C-6C00-4000-8000-000000000001")!

    private(set) var skills: [Skill] = []
    /// Folders the user added; every skill inside them (and the folder itself, if it is one) is listed.
    private(set) var folders: [URL] = []

    /// Where imported skills are kept: Application Support/HeyDecent/skills.
    /// Self-tests point imports at a scratch folder.
    nonisolated(unsafe) static var importedOverride: URL?

    nonisolated static var importedDirectory: URL {
        let dir = importedOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HeyDecent/skills", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A folder people commonly keep skills in, offered as a one-click add when it exists.
    static var suggestedFolder: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private let defaults = UserDefaults.standard

    private init() {
        folders = (defaults.stringArray(forKey: "skills.folders") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        reload()
    }

    var enabledSkills: [Skill] { skills.filter(\.enabled) }

    // MARK: Finding skills

    func reload() {
        let disabled = Set(defaults.stringArray(forKey: "skills.disabled") ?? [])
        var found: [Skill] = []
        var seen: Set<String> = []
        func add(_ skill: Skill) {
            guard !seen.contains(skill.id) else { return }
            seen.insert(skill.id)
            var s = skill
            s.enabled = !disabled.contains(s.id)
            found.append(s)
        }
        for skill in Self.scan(Self.importedDirectory, imported: true) { add(skill) }
        for folder in folders {
            for skill in Self.scan(folder, imported: false) { add(skill) }
        }
        skills = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The folder itself if it's a skill, else every skill one or two levels inside it.
    nonisolated static func scan(_ folder: URL, imported: Bool) -> [Skill] {
        if let skill = load(folder, imported: imported) { return [skill] }
        var out: [Skill] = []
        let fm = FileManager.default
        for child in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [] {
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            if let skill = load(child, imported: imported) {
                out.append(skill)
            } else {
                // One more level (a "skills" folder grouping them).
                for grandchild in (try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [] {
                    if let skill = load(grandchild, imported: imported) { out.append(skill) }
                }
            }
        }
        return out
    }

    nonisolated static func load(_ folder: URL, imported: Bool) -> Skill? {
        let file = folder.appendingPathComponent("SKILL.md")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let meta = frontMatter(text)
        let name = meta["name"].flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
        let description = meta["description"] ?? firstParagraph(text)
        return Skill(name: name, description: description, folder: folder, imported: imported, enabled: true)
    }

    /// The `---` block at the top of SKILL.md: `key: value` lines, quoted values, and folded (`>`/`|`) values.
    nonisolated static func frontMatter(_ text: String) -> [String: String] {
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var out: [String: String] = [:]
        var key: String?
        var folded: [String] = []
        func finish() {
            if let key, !folded.isEmpty { out[key] = folded.joined(separator: " ") }
            folded = []
        }
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            if let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("\t") {
                finish()
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                var v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if v == ">" || v == "|" || v == ">-" || v == "|-" {
                    key = k
                    continue
                }
                if v.count >= 2, let f = v.first, let l = v.last, (f == "\"" && l == "\"") || (f == "'" && l == "'") {
                    v = String(v.dropFirst().dropLast())
                }
                out[k] = v
                key = nil
            } else if key != nil {
                folded.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        finish()
        return out
    }

    nonisolated private static func firstParagraph(_ text: String) -> String {
        let body = text.components(separatedBy: .newlines).filter { !$0.hasPrefix("#") && !$0.hasPrefix("---") }
        return body.joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(200).description
    }

    // MARK: Adding and removing

    func addFolder(_ url: URL) -> String? {
        let found = Self.scan(url, imported: false)
        guard !found.isEmpty else { return "No skills in \(url.lastPathComponent): a skill is a folder with a SKILL.md file inside." }
        if !folders.contains(url) {
            folders.append(url)
            defaults.set(folders.map(\.path), forKey: "skills.folders")
        }
        reload()
        return nil
    }

    func removeFolder(_ url: URL) {
        folders.removeAll { $0 == url }
        defaults.set(folders.map(\.path), forKey: "skills.folders")
        reload()
    }

    /// Unzips a .zip or .skill into HeyDecent's skills folder. Returns an error message, or nil.
    func importArchive(_ zip: URL) async -> String? {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("HeyDecent-skill-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let result = await AppleScriptRunner.run("/usr/bin/ditto", ["-x", "-k", zip.path, temp.path], timeout: 60)
        guard result.ok else { return "Couldn't unzip \(zip.lastPathComponent): \(result.error)" }
        // Skip the __MACOSX folder zips made on a Mac carry.
        try? FileManager.default.removeItem(at: temp.appendingPathComponent("__MACOSX"))
        let found = Self.scan(temp, imported: true)
        guard !found.isEmpty else { return "\(zip.lastPathComponent) has no SKILL.md inside, so it isn't a skill." }
        for skill in found {
            let safe = skill.name.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }
            var target = Self.importedDirectory.appendingPathComponent(String(safe).isEmpty ? UUID().uuidString : String(safe), isDirectory: true)
            if FileManager.default.fileExists(atPath: target.path) {
                // Same skill again: the new one replaces it (the old one goes to the Trash).
                _ = try? await NSWorkspace.shared.recycle([target])
                if FileManager.default.fileExists(atPath: target.path) { target = target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + "-" + UUID().uuidString.prefix(4)) }
            }
            do { try FileManager.default.copyItem(at: skill.folder, to: target) } catch {
                return "Couldn't save \(skill.name): \(error.localizedDescription)"
            }
        }
        reload()
        return nil
    }

    /// Imported skills go to the Trash; ones in an added folder are just switched off (their files are the user's).
    func remove(_ skill: Skill) async {
        if skill.imported {
            _ = try? await NSWorkspace.shared.recycle([skill.folder])
        } else {
            setEnabled(skill, false)
        }
        reload()
    }

    func setEnabled(_ skill: Skill, _ on: Bool) {
        var disabled = Set(defaults.stringArray(forKey: "skills.disabled") ?? [])
        if on { disabled.remove(skill.id) } else { disabled.insert(skill.id) }
        defaults.set(Array(disabled), forKey: "skills.disabled")
        reload()
    }

    // MARK: For the brain

    /// The skills list for the instructions; empty when there are none.
    var promptBlock: String {
        let list = enabledSkills.prefix(50).map { "- \($0.name): \(String($0.description.prefix(240)))" }
        guard !list.isEmpty else { return "" }
        return """
        Skills:
        - The user added skills: instructions for doing certain tasks well. When a request matches a skill's \
        description, read it first with skill__read (by name, no words before it) and follow it; it may point to \
        more files to read with skill__read too. Its scripts can't be run: do what it describes with your own tools.
        Available skills:
        """ + "\n" + list.joined(separator: "\n")
    }

    var tools: [AgentTool] {
        guard !enabledSkills.isEmpty else { return [] }
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "name": ["type": "string", "description": "The skill's name, from the skills list."],
                "file": ["type": "string", "description": "A file inside the skill to read instead of SKILL.md (a path it mentions)."],
            ],
            "required": ["name"],
        ]
        return [AgentTool(serverID: Self.serverID, serverName: "Skills", name: "read", qualifiedName: "skill__read",
                          description: "Read a skill's instructions (SKILL.md) or one of its files. Skills: " + enabledSkills.prefix(30).map(\.name).joined(separator: ", "),
                          inputSchema: HTTP.jsonData(schema), readOnly: true)]
    }

    func read(_ input: Data) -> ToolCallResult { Self.read(input, in: enabledSkills) }

    nonisolated static func read(_ input: Data, in enabledSkills: [Skill]) -> ToolCallResult {
        let args = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
        let wanted = ((args["name"] as? String) ?? "").lowercased()
        guard let skill = enabledSkills.first(where: { $0.name.lowercased() == wanted })
                ?? enabledSkills.first(where: { $0.name.lowercased().contains(wanted) && !wanted.isEmpty }) else {
            return .error("There's no skill called \(wanted). Skills: \(enabledSkills.map(\.name).joined(separator: ", ")).")
        }
        let relative = (args["file"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let file = relative.isEmpty ? skill.skillFile : skill.folder.appendingPathComponent(relative)
        // Only files inside the skill's folder.
        let root = skill.folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard file.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root) || file == skill.skillFile else {
            return .error("Only files inside the \(skill.name) skill can be read.")
        }
        guard let data = try? Data(contentsOf: file) else { return .error("\(skill.name) has no file \(relative).") }
        guard let text = String(data: data, encoding: .utf8) else { return .error("\(relative) isn't a text file.") }
        var out = String(text.prefix(40_000))
        if text.count > 40_000 { out += "\n\n(Cut here: the file goes on.)" }
        if relative.isEmpty {
            let files = Self.files(in: skill.folder).filter { $0 != "SKILL.md" }
            if !files.isEmpty { out += "\n\nFiles in this skill (read them with skill__read file):\n" + files.joined(separator: "\n") }
        }
        return ToolCallResult(text: out, isError: false)
    }

    nonisolated static func files(in folder: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        let base = folder.standardizedFileURL.path + "/"
        for case let url as URL in walker where out.count < 80 {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            out.append(url.standardizedFileURL.path.replacingOccurrences(of: base, with: ""))
        }
        return out.sorted()
    }
}
