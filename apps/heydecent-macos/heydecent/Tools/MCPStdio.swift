import Foundation

// MCP over stdio: the server is a local process; newline-delimited JSON-RPC on stdin/stdout,
// stderr kept only for error messages.

nonisolated final class MCPStdioTransport: MCPTransport, @unchecked Sendable {
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let writeQueue = DispatchQueue(label: "HeyDecent.mcp.stdin")
    private let lock = NSLock()
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var cancelled: Set<Int> = []
    private var buffer = Data()
    private var stderrTail = Data()
    private var exitMessage: String?
    private let label: String

    var pid: Int32 { process.processIdentifier }

    /// Finds `command` on the login shell's PATH and starts it.
    static func launch(command: String, args: [String], env: [String: String]) async throws -> MCPStdioTransport {
        try await Task.detached(priority: .userInitiated) {
            let path = LoginShell.path()
            guard let executable = LoginShell.find(command, path: path) else {
                throw ToolError("Couldn't find “\(command)” on your PATH. Install it or use its full path.")
            }
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = path
            environment.merge(env) { $1 }
            let transport = MCPStdioTransport(label: (command as NSString).lastPathComponent)
            try transport.start(executable: executable, args: args, env: environment)
            return transport
        }.value
    }

    private init(label: String) { self.label = label }

    private func start(executable: URL, args: [String], env: [String: String]) throws {
        signal(SIGPIPE, SIG_IGN) // a server that quits mid-write must not take the app with it
        process.executableURL = executable
        process.arguments = args
        process.environment = env
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { self?.consume(data) }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            guard let self else { return }
            self.lock.withLock {
                self.stderrTail.append(data)
                if self.stderrTail.count > 4096 { self.stderrTail = self.stderrTail.suffix(4096) }
            }
        }
        process.terminationHandler = { [weak self] p in self?.exited(status: p.terminationStatus) }
        do { try process.run() } catch {
            throw ToolError("Couldn't start \(label): \(error.localizedDescription)")
        }
        LiveProcesses.add(self)
    }

    func didInitialize(protocolVersion: String) {}

    func request(_ message: Data, id: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                let refusal: Error? = lock.withLock {
                    if let exitMessage { return ToolError(exitMessage) }
                    if cancelled.remove(id) != nil { return CancellationError() }
                    pending[id] = cont
                    return nil
                }
                if let refusal { cont.resume(throwing: refusal); return }
                write(message) { [weak self] error in
                    guard let error, let self else { return }
                    if let c = self.lock.withLock({ self.pending.removeValue(forKey: id) }) { c.resume(throwing: error) }
                }
            }
        } onCancel: {
            let c = lock.withLock { () -> CheckedContinuation<Data, Error>? in
                if let c = pending.removeValue(forKey: id) { return c }
                cancelled.insert(id)
                return nil
            }
            c?.resume(throwing: CancellationError())
        }
    }

    func notify(_ message: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            write(message) { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
    }

    /// Closes stdin (well-behaved servers quit), then SIGTERM, then SIGKILL.
    func close() {
        LiveProcesses.remove(self)
        writeQueue.async { [stdinPipe] in try? stdinPipe.fileHandleForWriting.close() }
        let process = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    /// For app quit: no waiting.
    func terminateNow() {
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    // MARK: I/O

    private func write(_ message: Data, done: @escaping @Sendable (Error?) -> Void) {
        var line = message
        line.append(0x0A)
        writeQueue.async { [stdinPipe, label] in
            do {
                try stdinPipe.fileHandleForWriting.write(contentsOf: line)
                done(nil)
            } catch {
                done(ToolError("Couldn't write to \(label): it may have quit."))
            }
        }
    }

    private func consume(_ data: Data) {
        var lines: [Data] = []
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
        for line in lines { handle(line) }
    }

    private func handle(_ line: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        if let method = object["method"] as? String {
            // A request from the server: answer pings, refuse the rest (we offer no capabilities).
            guard let id = object["id"] else { return }
            let reply: [String: Any] = method == "ping"
                ? ["jsonrpc": "2.0", "id": id, "result": [String: Any]()]
                : ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]
            write(HTTP.jsonData(reply)) { _ in }
            return
        }
        guard let id = object["id"] as? Int else { return }
        if let c = lock.withLock({ pending.removeValue(forKey: id) }) { c.resume(returning: line) }
    }

    private func exited(status: Int32) {
        LiveProcesses.remove(self)
        // Let the last stderr bytes land before quoting them.
        Thread.sleep(forTimeInterval: 0.05)
        let waiting = lock.withLock { () -> [CheckedContinuation<Data, Error>] in
            let tail = ToolText.oneLine(String(decoding: stderrTail, as: UTF8.self), max: 300)
            exitMessage = "\(label) quit (exit code \(status))\(tail.isEmpty ? "." : ": \(tail)")"
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        let message = lock.withLock { exitMessage ?? "\(label) quit." }
        for c in waiting { c.resume(throwing: ToolError(message)) }
    }
}

/// Every running stdio server, so quitting the app can stop them.
nonisolated enum LiveProcesses {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var all: [ObjectIdentifier: MCPStdioTransport] = [:]

    static func add(_ t: MCPStdioTransport) { lock.withLock { all[ObjectIdentifier(t)] = t } }
    static func remove(_ t: MCPStdioTransport) { _ = lock.withLock { all.removeValue(forKey: ObjectIdentifier(t)) } }
    static var count: Int { lock.withLock { all.count } }

    static func terminateAll() {
        let running = lock.withLock { () -> [MCPStdioTransport] in
            defer { all.removeAll() }
            return Array(all.values)
        }
        for t in running { t.terminateNow() }
    }
}

/// The PATH your login shell sets up (Homebrew, nvm, uv…), which apps opened from Finder don't get.
nonisolated enum LoginShell {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: String?

    /// Blocking (runs the shell once, then cached). Call off the main thread.
    static func path() -> String {
        if let p = lock.withLock({ cached }) { return p }
        let fallback = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let shell: String = {
            let s = ProcessInfo.processInfo.environment["SHELL"] ?? ""
            return (s.hasSuffix("/zsh") || s.hasSuffix("/bash")) && FileManager.default.isExecutableFile(atPath: s) ? s : "/bin/zsh"
        }()
        // Interactive too, so PATH set up in .zshrc (nvm, etc.) counts; then login-only.
        let found = run(shell, ["-ilc", "printf '__HD_PATH__%s__HD_PATH__' \"$PATH\""])
            ?? run(shell, ["-lc", "printf '__HD_PATH__%s__HD_PATH__' \"$PATH\""])
        var dirs = (found ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
        for d in fallback.split(separator: ":").map(String.init) where !dirs.contains(d) { dirs.append(d) }
        let path = dirs.joined(separator: ":")
        lock.withLock { cached = path }
        return path
    }

    /// The executable for `command`: a path as given, else the first match on `path`.
    static func find(_ command: String, path: String) -> URL? {
        let fm = FileManager.default
        if command.contains("/") {
            let expanded = (command as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }
        for dir in path.split(separator: ":") {
            let candidate = (String(dir) as NSString).appendingPathComponent(command)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    /// Runs the shell for at most 6 s and returns what it printed between the markers.
    private static func run(_ shell: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        do { try p.run() } catch { return nil }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        let text = String(decoding: data, as: UTF8.self)
        let parts = text.components(separatedBy: "__HD_PATH__")
        guard parts.count >= 3 else { return nil }
        let path = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}
