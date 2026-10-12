import AppKit

/// Headless checks: `HeyDecent.app/Contents/MacOS/HeyDecent -selftest <suite>` runs a suite,
/// prints PASS/FAIL lines and exits 0 (all passed) or 1.
enum SelfTest {
    static func run(_ suite: String) async -> Bool {
        // Never touch the real conversations.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("HeyDecent-selftest-\(UUID().uuidString)", isDirectory: true)
        SessionStore.directoryOverride = scratch
        defer { try? FileManager.default.removeItem(at: scratch) }
        switch suite {
        case "providers": return await ProviderSelfTest.run()
        case "audio": return await AudioSelfTest.run()
        case "brain": return await BrainSelfTest.run()
        case "tools": return await ToolsSelfTest.run()
        case "agents": return await AgentSelfTest.run()
        case "agents-live": return await AgentSelfTest.live()
        case "control": return await ControlSelfTest.run()
        case "skills": return await SkillSelfTest.run()
        case "mac": return await MacBasicsSelfTest.run()
        case "stt-bench": return await SpeechBench.run()
        case "all":
            let a = await ProviderSelfTest.run()
            let b = await AudioSelfTest.run()
            let c = await BrainSelfTest.run()
            let d = await ToolsSelfTest.run()
            let e = await AgentSelfTest.run()
            let f = await ControlSelfTest.run()
            let g = await SkillSelfTest.run()
            let h = await MacBasicsSelfTest.run()
            return a && b && c && d && e && f && g && h
        default:
            print("unknown suite \(suite)")
            return false
        }
    }

    /// Prints a result line and returns `ok`.
    @discardableResult
    static func check(_ name: String, _ ok: Bool, _ detail: String = "") -> Bool {
        print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
        return ok
    }
}
