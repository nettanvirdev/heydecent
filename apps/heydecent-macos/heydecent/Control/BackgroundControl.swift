import AppKit
import Foundation

// Controlling apps without bringing them forward: the media keys (whatever is playing), apps' own
// AppleScript commands (Spotify, Music, Safari, Notes…), and the user's Shortcuts.

/// The play/pause, next and previous keys, as if pressed on the keyboard.
enum MediaKeys {
    enum Key: String, CaseIterable {
        case playPause = "play_pause", next, previous, volumeUp = "volume_up", volumeDown = "volume_down", mute

        /// NX_KEYTYPE_* values.
        var code: Int32 {
            switch self {
            case .playPause: 16
            case .next: 17
            case .previous: 18
            case .volumeUp: 0
            case .volumeDown: 1
            case .mute: 7
            }
        }
    }

    static func press(_ key: Key) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((key.code << 16) | ((down ? 0xA : 0xB) << 8))
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// Runs AppleScript through `osascript` (off the main thread, with a time limit).
enum AppleScriptRunner {
    struct Result { var output: String; var error: String; var ok: Bool }

    static func run(_ script: String, timeout: TimeInterval = 15) async -> Result {
        await run("/usr/bin/osascript", ["-e", script], timeout: timeout)
    }

    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async -> Result {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            do { try process.run() } catch { return Result(output: "", error: error.localizedDescription, ok: false) }
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning, Date() < deadline { usleep(50_000) }
            if process.isRunning {
                process.terminate()
                return Result(output: "", error: "It took longer than \(Int(timeout)) seconds, so it was stopped. The first time, macOS asks the user to allow \(Brand.name) to control the app; if that's showing, ask them to click Allow and try again.", ok: false)
            }
            let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let error = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return Result(output: output.trimmingCharacters(in: .whitespacesAndNewlines),
                          error: error.trimmingCharacters(in: .whitespacesAndNewlines),
                          ok: process.terminationStatus == 0)
        }.value
    }

    /// The user turned off HeyDecent's permission to control that app (or hasn't answered the prompt).
    static func isPermissionError(_ message: String) -> Bool {
        message.contains("-1743") || message.lowercased().contains("not authorized") || message.lowercased().contains("not allowed")
    }

    /// Scripts that could do anything at all (shell commands, other scripts) are never run.
    static func forbidden(_ script: String) -> String? {
        let s = script.lowercased()
        for word in ["do shell script", "administrator privileges", "run script", "load script", "store script", "with password"]
            where s.contains(word) {
            return "Scripts can't use \"\(word)\". Do it another way (an app's own commands, a shortcut or clicks)."
        }
        return nil
    }

    /// Scripts that change or send things (vs. reading or playing), which need the user's OK in Automatic mode.
    static func changesThings(_ script: String) -> Bool {
        let s = " " + script.lowercased() + " "
        let verbs = ["delete", "send", "make new", "move ", "duplicate", "save", "close", "quit", "empty", "remove",
                     "reply", "forward", "set password", "log out", "restart", "shut down", "erase", "keystroke", "key code"]
        return verbs.contains { s.contains($0) }
    }
}

/// Spotify and Music, by their own commands (in the background).
enum MusicApps {
    static func appName(_ requested: String?) -> String? {
        let running = NSWorkspace.shared.runningApplications.compactMap(\.localizedName)
        switch requested?.lowercased() {
        case "spotify": return "Spotify"
        case "music", "apple music", "itunes": return "Music"
        case nil, "":
            // Whichever is open; Spotify first.
            if running.contains("Spotify") { return "Spotify" }
            if running.contains("Music") { return "Music" }
            return nil
        default: return nil
        }
    }

    static func script(app: String, action: String, value: String?) -> String? {
        let tell = "tell application \"\(app)\""
        let v = (value ?? "").replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        switch action {
        case "play": return "\(tell) to play"
        case "pause": return "\(tell) to pause"
        case "play_pause": return "\(tell) to playpause"
        case "next": return "\(tell) to next track"
        case "previous": return "\(tell) to previous track"
        case "set_volume":
            guard let n = Int(v), (0...100).contains(n) else { return nil }
            return "\(tell) to set sound volume to \(n)"
        case "shuffle_on", "shuffle_off":
            let on = action == "shuffle_on"
            return app == "Spotify" ? "\(tell) to set shuffling to \(on)" : "\(tell) to set shuffle enabled to \(on)"
        case "play_uri":
            guard !v.isEmpty else { return nil }
            if app == "Spotify" { return "\(tell) to play track \"\(Self.spotifyURI(v))\"" }
            // Music: a playlist by name.
            return "\(tell) to play playlist \"\(v)\""
        case "now_playing":
            return """
            \(tell)
                if player state is stopped then return "stopped"
                set t to current track
                return (player state as text) & ": " & (name of t) & " by " & (artist of t) & " (" & (album of t) & ")"
            end tell
            """
        default: return nil
        }
    }

    /// open.spotify.com links → spotify: URIs ("https://open.spotify.com/playlist/37i9…?si=…" → "spotify:playlist:37i9…").
    static func spotifyURI(_ value: String) -> String {
        guard let url = URL(string: value), url.host?.contains("spotify.com") == true else { return value }
        let parts = url.path.split(separator: "/").map(String.init).filter { !$0.hasPrefix("intl-") }
        guard parts.count >= 2 else { return value }
        return "spotify:\(parts[0]):\(parts[1])"
    }
}

/// The user's Shortcuts (Shortcuts app), listed and run through the `shortcuts` command.
@MainActor
final class UserShortcuts {
    static let shared = UserShortcuts()
    private(set) var names: [String] = []
    private var loadedAt: Date?

    /// Refreshes the list in the background now and then.
    func refreshIfStale() {
        if let at = loadedAt, Date().timeIntervalSince(at) < 300 { return }
        loadedAt = Date()
        Task {
            let result = await AppleScriptRunner.run("/usr/bin/shortcuts", ["list"], timeout: 10)
            guard result.ok else { return }
            names = result.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    /// Runs a shortcut by name (closest match), with optional text input; returns its text output.
    func run(_ name: String, input: String?) async -> (ok: Bool, text: String) {
        if names.isEmpty { loadedAt = nil; refreshIfStale(); try? await Task.sleep(for: .milliseconds(800)) }
        let wanted = name.lowercased()
        guard let match = names.first(where: { $0.lowercased() == wanted })
                ?? names.first(where: { $0.lowercased().hasPrefix(wanted) })
                ?? names.first(where: { $0.lowercased().contains(wanted) }) else {
            return (false, "There's no shortcut called \(name). The user's shortcuts: \(names.prefix(40).joined(separator: ", ")).")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HeyDecent-shortcut-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let outFile = folder.appendingPathComponent("output.txt")
        var args = ["run", match, "--output-path", outFile.path]
        if let input, !input.isEmpty {
            let inFile = folder.appendingPathComponent("input.txt")
            try? input.write(to: inFile, atomically: true, encoding: .utf8)
            args += ["--input-path", inFile.path]
        }
        let result = await AppleScriptRunner.run("/usr/bin/shortcuts", args, timeout: 45)
        let output = (try? String(contentsOf: outFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard result.ok else { return (false, "\"\(match)\" didn't finish: \(result.error.isEmpty ? "no reason given" : result.error)") }
        return (true, "Ran \"\(match)\"." + (output.isEmpty ? "" : " It returned: \(output.prefix(2000))"))
    }
}
