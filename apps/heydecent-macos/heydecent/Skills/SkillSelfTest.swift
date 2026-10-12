import Foundation

/// `-selftest skills`: SKILL.md parsing, finding skills in folders, importing a zip, and reading skill files
/// (never outside the skill). Works in a scratch folder; the user's skills aren't touched.
enum SkillSelfTest {
    @MainActor
    static func run() async -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") { ok = SelfTest.check(name, pass, detail) && ok }
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("HeyDecent-skills-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }
        SkillLibrary.importedOverride = scratch.appendingPathComponent("imported", isDirectory: true)
        defer { SkillLibrary.importedOverride = nil }

        // Front matter.
        let meta = SkillLibrary.frontMatter("""
        ---
        name: pdf-helper
        description: >
          Fill and summarize PDF forms.
          Use when the user mentions PDFs.
        license: MIT
        ---
        # PDF helper
        """)
        check("skills: front matter with a folded description", meta["name"] == "pdf-helper"
              && meta["description"] == "Fill and summarize PDF forms. Use when the user mentions PDFs." && meta["license"] == "MIT", "\(meta)")
        check("skills: quoted values", SkillLibrary.frontMatter("---\nname: \"brand-voice\"\ndescription: 'Write like us: short.'\n---\n")["description"] == "Write like us: short.")

        // A folder of skills (one nested a level deeper), and a folder that is itself a skill.
        let folder = scratch.appendingPathComponent("my-skills", isDirectory: true)
        func write(_ path: String, _ text: String) {
            let url = folder.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
        write("brand/SKILL.md", "---\nname: brand-voice\ndescription: How we write emails and posts.\n---\nAlways sign off with \"cheers\". See reference/tone.md.")
        write("brand/reference/tone.md", "Warm, short, no jargon.")
        write("group/travel/SKILL.md", "---\nname: travel-planner\ndescription: Plan trips with budgets.\n---\nAsk for dates first.")
        write("notes.txt", "not a skill")
        let found = SkillLibrary.scan(folder, imported: false).map(\.name).sorted()
        check("skills: finds skills in a folder, one level nested too", found == ["brand-voice", "travel-planner"], "\(found)")
        check("skills: a skill folder by itself", SkillLibrary.scan(folder.appendingPathComponent("brand"), imported: false).map(\.name) == ["brand-voice"])

        // Reading: SKILL.md lists its files; files outside the skill are refused.
        let skills = SkillLibrary.scan(folder, imported: false)
        let main = SkillLibrary.read(Data(#"{"name":"brand-voice"}"#.utf8), in: skills)
        check("skills: read SKILL.md and its file list", !main.isError && main.text.contains("cheers") && main.text.contains("reference/tone.md"))
        let ref = SkillLibrary.read(Data(#"{"name":"brand-voice","file":"reference/tone.md"}"#.utf8), in: skills)
        check("skills: read a file inside the skill", !ref.isError && ref.text.contains("Warm"))
        let escape = SkillLibrary.read(Data(#"{"name":"brand-voice","file":"../group/travel/SKILL.md"}"#.utf8), in: skills)
        let escape2 = SkillLibrary.read(Data(#"{"name":"brand-voice","file":"/etc/hosts"}"#.utf8), in: skills)
        check("skills: nothing outside the skill can be read", escape.isError && escape2.isError, escape.text)
        check("skills: unknown name lists what exists", SkillLibrary.read(Data(#"{"name":"nope"}"#.utf8), in: skills).text.contains("brand-voice"))

        // Importing a zip (made with ditto, like Finder's Compress).
        let zip = scratch.appendingPathComponent("brand.zip")
        _ = await AppleScriptRunner.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", folder.appendingPathComponent("brand").path, zip.path], timeout: 20)
        let error = await SkillLibrary.shared.importArchive(zip)
        let imported = SkillLibrary.scan(SkillLibrary.importedDirectory, imported: true)
        check("skills: imports a zip", error == nil && imported.map(\.name) == ["brand-voice"]
              && fm.fileExists(atPath: imported.first?.folder.appendingPathComponent("reference/tone.md").path ?? ""), error ?? "")
        let notSkill = scratch.appendingPathComponent("plain.zip")
        _ = await AppleScriptRunner.run("/usr/bin/ditto", ["-c", "-k", folder.appendingPathComponent("notes.txt").path, notSkill.path], timeout: 20)
        check("skills: a zip without SKILL.md is refused", await SkillLibrary.shared.importArchive(notSkill) != nil)
        SkillLibrary.importedOverride = nil
        SkillLibrary.shared.reload()

        // What the brain is told.
        let block = SystemPrompt.make(vocabulary: [])
        check("skills: listed in the instructions when there are any",
              SkillLibrary.shared.enabledSkills.isEmpty ? !block.contains("Available skills:") : block.contains("Available skills:"))
        return ok
    }
}
