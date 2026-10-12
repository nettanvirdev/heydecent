import AppKit
import Foundation
import Observation

/// The tools agents can use, from the servers and specs added in Settings → Tools.
/// Agents depend only on `agentTools()`, `call(_:input:)` and `summary`; the rest is for the page.
@MainActor
@Observable
final class ToolRegistry {
    static let shared = ToolRegistry()

    /// Everything the user added, in order.
    private(set) var servers: [ToolServer] = []
    /// Live status per server (idle until first used).
    private(set) var statuses: [UUID: ToolServerStatus] = [:]
    /// Tools seen on the current connection, per server.
    private(set) var liveTools: [UUID: [ToolDescriptor]] = [:]

    @ObservationIgnored private var connections: [UUID: ToolConnection] = [:]
    @ObservationIgnored private var connecting: [UUID: Task<Void, Never>] = [:]
    /// Bumped when a server is changed or removed, so a connection that finishes late is dropped.
    @ObservationIgnored private var generations: [UUID: Int] = [:]
    @ObservationIgnored private var lastFailure: [UUID: Date] = [:]
    @ObservationIgnored private let directory: URL
    @ObservationIgnored let secrets: ToolSecrets

    /// Output longer than this is cut, with a note.
    nonisolated static let maxOutput = 40_000
    /// How long a failed server waits before agents try it again.
    static let retryAfter: TimeInterval = 30

    private convenience init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.init(directory: support.appendingPathComponent("HeyDecent/tools", isDirectory: true), secrets: ToolSecrets())
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            LiveProcesses.terminateAll()
        }
    }

    /// A registry saving to `directory` (the self-test uses a temporary one).
    init(directory: URL, secrets: ToolSecrets) {
        self.directory = directory
        self.secrets = secrets
        load()
    }

    // MARK: Agents

    /// Tools agents may call right now: every tool on enabled, trusted servers, and only the
    /// read-only ones on enabled servers that aren't trusted. Connects lazily.
    func agentTools() async -> [AgentTool] {
        let wanted = servers.filter { $0.enabled && needsConnection($0.id) }
        await withTaskGroup(of: Void.self) { group in
            for server in wanted { group.addTask { await self.connect(server.id) } }
        }
        var taken: Set<String> = []
        var out: [AgentTool] = []
        for server in servers where server.enabled {
            for tool in liveTools[server.id] ?? [] where server.trusted || tool.readOnly {
                let name = Self.qualifiedName(server: server.name, tool: tool.name, taken: taken)
                taken.insert(name)
                out.append(AgentTool(serverID: server.id, serverName: server.name, name: tool.name, qualifiedName: name,
                                     description: tool.description, inputSchema: tool.inputSchema, readOnly: tool.readOnly))
            }
        }
        // The user's skills (read on demand).
        out += SkillLibrary.shared.tools
        return out
    }

    /// The tools agents may call that are connected right now, without waiting to connect anything
    /// (for voice answers, which can't wait). Same trust rules as `agentTools()`.
    func readyTools() -> [AgentTool] {
        var taken: Set<String> = []
        var out: [AgentTool] = []
        for server in servers where server.enabled && connections[server.id] != nil {
            for tool in liveTools[server.id] ?? [] where server.trusted || tool.readOnly {
                let name = Self.qualifiedName(server: server.name, tool: tool.name, taken: taken)
                taken.insert(name)
                out.append(AgentTool(serverID: server.id, serverName: server.name, name: tool.name, qualifiedName: name,
                                     description: tool.description, inputSchema: tool.inputSchema, readOnly: tool.readOnly))
            }
        }
        out += SkillLibrary.shared.tools
        return out
    }

    /// Runs a tool. Never throws: failures come back as an error result the model can read.
    func call(_ tool: AgentTool, input: Data) async -> ToolCallResult {
        if tool.serverID == SkillLibrary.serverID { return SkillLibrary.shared.read(input) }
        guard let server = server(tool.serverID), server.enabled else {
            return .error("Tool \(tool.name) isn't available: its server was removed or turned off.")
        }
        guard server.trusted || isReadOnly(tool.name, on: server) else {
            return .error("Tool \(tool.name) isn't allowed: \(server.name) isn't trusted, so only read-only tools run.")
        }
        if connections[server.id] == nil { await connect(server.id) }
        guard let connection = connections[server.id] else {
            if case .failed(let message) = statuses[server.id] { return .error("\(server.name) isn't connected: \(message)") }
            return .error("\(server.name) isn't connected.")
        }
        guard liveTools[server.id]?.contains(where: { $0.name == tool.name }) ?? false else {
            return .error("\(server.name) no longer has a tool named \(tool.name).")
        }
        let generation = generations[server.id]
        do {
            let result = try await withTimeout(120, tool.name) { try await connection.call(tool.name, arguments: input) }
            return Self.truncated(result)
        } catch {
            // The connection broke (process quit, network gone, timeout): reconnect next time.
            if generations[server.id] == generation { drop(server.id, status: .failed(ToolText.oneLine(error.localizedDescription))) }
            return .error("\(tool.name) failed: \(error.localizedDescription)")
        }
    }

    /// One line for the main AI's prompt, e.g. "Agents can use: Brave Search (web search), Docs API (3 tools)."
    var summary: String {
        let parts = servers.filter(\.enabled).compactMap { server -> String? in
            let usable = tools(of: server).filter { server.trusted || $0.readOnly }.map(\.name)
            guard !usable.isEmpty else { return nil }
            let detail = usable.count <= 3 ? usable.joined(separator: ", ") : "\(usable.count) tools"
            return "\(server.name) (\(detail))"
        }
        return parts.isEmpty ? "" : "Agents can use: \(parts.joined(separator: ", "))."
    }

    // MARK: Servers

    func server(_ id: UUID) -> ToolServer? { servers.first { $0.id == id } }

    /// The server's tools: live if connected, else the ones seen last time.
    func tools(of server: ToolServer) -> [ToolServer.KnownTool] {
        if let live = liveTools[server.id] { return live.map { .init(name: $0.name, readOnly: $0.readOnly) } }
        return server.knownTools
    }

    func status(_ id: UUID) -> ToolServerStatus { statuses[id] ?? .idle }

    /// Tests a new server and saves it if it connects. Returns the error otherwise (nothing saved).
    func add(_ draft: ToolServerDraft) async -> String? {
        let server = draft.server
        do {
            let (connection, tools) = try await Self.open(server, secrets: draft.secrets, specText: draft.specText)
            do { try save(draft) } catch { connection.close(); throw error }
            var saved = server
            saved.knownTools = tools.map { .init(name: $0.name, readOnly: $0.readOnly) }
            replace(saved)
            connections[server.id] = connection
            liveTools[server.id] = tools
            statuses[server.id] = .connected(tools.count)
            return nil
        } catch {
            return ToolText.oneLine(error.localizedDescription, max: 300)
        }
    }

    /// Changes a saved server (same id; Enabled and Trusted kept). Tests the new settings first unless
    /// `test` is false; returns the error and changes nothing if the test fails.
    func update(_ draft: ToolServerDraft, test: Bool = true) async -> String? {
        guard let old = server(draft.server.id) else { return "That tool was removed." }
        var draft = draft
        draft.server.enabled = old.enabled
        draft.server.trusted = old.trusted
        draft.server.knownTools = old.knownTools
        var opened: (ToolConnection, [ToolDescriptor])?
        if test {
            do {
                opened = try await Self.open(draft.server, secrets: draft.secrets, specText: draft.specText)
            } catch {
                return ToolText.oneLine(error.localizedDescription, max: 300)
            }
        }
        drop(old.id, status: nil)
        // Secrets and a pasted spec the new settings no longer use.
        for field in Set(old.secretFields).subtracting(draft.server.secretFields) { secrets.remove(old.id, field) }
        if draft.specText?.isEmpty ?? true { try? FileManager.default.removeItem(at: specFile(old.id)) }
        do { try save(draft) } catch {
            opened?.0.close()
            return error.localizedDescription
        }
        if let (connection, tools) = opened {
            update(old.id) { $0.knownTools = tools.map { .init(name: $0.name, readOnly: $0.readOnly) } }
            if draft.server.enabled {
                connections[old.id] = connection
                liveTools[old.id] = tools
                statuses[old.id] = .connected(tools.count)
            } else {
                connection.close()
            }
        } else if draft.server.enabled {
            Task { await connect(old.id) }
        }
        return nil
    }

    /// The pasted OpenAPI spec saved for a server, if any (for editing).
    func pastedSpec(_ id: UUID) -> String? { try? String(contentsOf: specFile(id), encoding: .utf8) }

    /// Saves a server without a working connection ("Save anyway").
    func addWithoutTesting(_ draft: ToolServerDraft) {
        do { try save(draft) } catch { statuses[draft.server.id] = .failed(error.localizedDescription) }
    }

    func remove(_ id: UUID) {
        guard let server = server(id) else { return }
        drop(id, status: nil)
        for field in server.secretFields { secrets.remove(id, field) }
        try? FileManager.default.removeItem(at: specFile(id))
        servers.removeAll { $0.id == id }
        liveTools[id] = nil
        statuses[id] = nil
        persist()
    }

    func setEnabled(_ id: UUID, _ on: Bool) {
        update(id) { $0.enabled = on }
        if on { Task { await connect(id) } } else { drop(id, status: nil) }
    }

    func setTrusted(_ id: UUID, _ on: Bool) { update(id) { $0.trusted = on } }

    /// Closes the connection and opens a new one.
    func reconnect(_ id: UUID) async {
        drop(id, status: nil)
        await connect(id)
    }

    /// Connects every enabled server that hasn't been tried yet (the page calls this on open).
    func connectIdle() {
        for server in servers where server.enabled && statuses[server.id] == nil {
            Task { await connect(server.id) }
        }
    }

    // MARK: Connecting

    private func needsConnection(_ id: UUID) -> Bool {
        if connections[id] != nil { return false }
        if case .failed = statuses[id], let last = lastFailure[id], Date().timeIntervalSince(last) < Self.retryAfter { return false }
        return true
    }

    /// Opens a connection (or waits for the one already opening).
    private func connect(_ id: UUID) async {
        if let task = connecting[id] { await task.value; return }
        guard let server = server(id), server.enabled, connections[id] == nil else { return }
        let generation = generations[id, default: 0]
        let secretValues = secrets.all(for: server)
        let specText = try? String(contentsOf: specFile(id), encoding: .utf8)
        statuses[id] = .connecting
        let task = Task {
            let result: Result<(ToolConnection, [ToolDescriptor]), Error>
            do { result = .success(try await Self.open(server, secrets: secretValues, specText: specText)) }
            catch { result = .failure(error) }
            self.finish(id, generation: generation, result)
        }
        connecting[id] = task
        await task.value
    }

    private func finish(_ id: UUID, generation: Int, _ result: Result<(ToolConnection, [ToolDescriptor]), Error>) {
        connecting[id] = nil
        guard generations[id, default: 0] == generation, server(id)?.enabled == true else {
            if case .success(let (connection, _)) = result { connection.close() }
            return
        }
        switch result {
        case .success(let (connection, tools)):
            connections[id] = connection
            liveTools[id] = tools
            statuses[id] = .connected(tools.count)
            lastFailure[id] = nil
            let known = tools.map { ToolServer.KnownTool(name: $0.name, readOnly: $0.readOnly) }
            if server(id)?.knownTools != known { update(id) { $0.knownTools = known } }
        case .failure(let error):
            statuses[id] = .failed(ToolText.oneLine(error.localizedDescription, max: 300))
            lastFailure[id] = Date()
        }
    }

    /// Closes a connection and forgets its live tools.
    private func drop(_ id: UUID, status: ToolServerStatus?) {
        generations[id, default: 0] += 1
        connecting[id] = nil
        connections.removeValue(forKey: id)?.close()
        liveTools[id] = nil
        statuses[id] = status
        if status != nil { lastFailure[id] = Date() }
    }

    /// Builds the connection for a server and lists its tools.
    nonisolated static func open(_ server: ToolServer, secrets: [String: String], specText: String?) async throws -> (ToolConnection, [ToolDescriptor]) {
        switch server.kind {
        case .mcpURL(let s):
            guard let url = URL(string: s.url.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true, url.host != nil else {
                throw ToolError("“\(s.url)” isn't an http(s) URL.")
            }
            var headers: [String: String] = [:]
            for h in s.headers { headers[h.name] = secrets[HeaderSetting.field(h.name)] ?? "" }
            let client = MCPClient(transport: MCPHTTPTransport(url: url, headers: headers))
            return try await handshake(client, timeout: 15)
        case .mcpCommand(let s):
            var env: [String: String] = [:]
            for v in s.env { env[v.name] = v.secret ? secrets[EnvVar.field(v.name)] ?? "" : v.value ?? "" }
            let transport = try await MCPStdioTransport.launch(command: s.command, args: s.args, env: env)
            // First runs of npx/uvx download the server, so commands get longer than URLs.
            let client = MCPClient(transport: transport, connectTimeout: 60)
            return try await handshake(client, timeout: 60)
        case .openAPI(let s):
            let spec = try await OpenAPIConnection.load(text: specText, url: s.specURL)
            guard !spec.operations.isEmpty else { throw ToolError("The spec has no operations.") }
            var headers: [String: String] = [:]
            let secret = secrets[OpenAPISettings.authField] ?? ""
            switch s.auth {
            case .none: break
            case .header(let name): headers[name] = secret
            case .bearer: headers["Authorization"] = "Bearer \(secret)"
            }
            let base = s.baseURL?.trimmingCharacters(in: .whitespaces)
            let connection = OpenAPIConnection(spec: spec, baseURL: base?.isEmpty == false ? base : nil, headers: headers)
            if connection.baseURL == nil, spec.serverURL == nil {
                throw ToolError("The spec doesn't say where the API lives. Add a base URL.")
            }
            return (connection, try await connection.tools())
        }
    }

    private nonisolated static func handshake(_ client: MCPClient, timeout: Double) async throws -> (ToolConnection, [ToolDescriptor]) {
        do {
            let tools = try await withTimeout(timeout, "Connecting") {
                try await client.start()
                return try await client.tools()
            }
            return (client, tools)
        } catch {
            client.close()
            throw error
        }
    }

    // MARK: Names and output

    /// `server__tool`, only `[a-zA-Z0-9_-]`, at most 64 characters, unique among `taken`.
    static func qualifiedName(server: String, tool: String, taken: Set<String>) -> String {
        let ascii = String(AgentTool.qualify(server: server, tool: tool).unicodeScalars.map {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") ? Character($0) : "_"
        })
        var name = ascii.isEmpty ? "tool" : ascii
        var n = 2
        while taken.contains(name) {
            let suffix = "_\(n)"
            name = String(ascii.prefix(64 - suffix.count)) + suffix
            n += 1
        }
        return name
    }

    nonisolated static func truncated(_ result: ToolCallResult) -> ToolCallResult {
        guard result.text.count > maxOutput else { return result }
        let note = "\n\n[Output cut: showed the first \(maxOutput) of \(result.text.count) characters.]"
        return ToolCallResult(text: String(result.text.prefix(maxOutput)) + note, isError: result.isError)
    }

    private func isReadOnly(_ name: String, on server: ToolServer) -> Bool {
        tools(of: server).first { $0.name == name }?.readOnly ?? false
    }

    // MARK: Saving

    private var file: URL { directory.appendingPathComponent("servers.json") }
    private func specFile(_ id: UUID) -> URL { directory.appendingPathComponent("specs/\(id.uuidString).json") }

    private func load() {
        guard let data = try? Data(contentsOf: file) else { return }
        servers = (try? JSONDecoder().decode([ToolServer].self, from: data)) ?? []
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(servers).write(to: file, options: .atomic)
        } catch {
            print("tools: couldn't save servers.json: \(error.localizedDescription)")
        }
    }

    /// Writes a draft's secrets and pasted spec, then adds its server.
    private func save(_ draft: ToolServerDraft) throws {
        let id = draft.server.id
        for (field, value) in draft.secrets where !value.isEmpty { try secrets.set(value, id, field) }
        if let text = draft.specText, !text.isEmpty {
            try FileManager.default.createDirectory(at: specFile(id).deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: specFile(id), atomically: true, encoding: .utf8)
        }
        replace(draft.server)
    }

    private func replace(_ server: ToolServer) {
        if let i = servers.firstIndex(where: { $0.id == server.id }) { servers[i] = server } else { servers.append(server) }
        persist()
    }

    private func update(_ id: UUID, _ change: (inout ToolServer) -> Void) {
        guard let i = servers.firstIndex(where: { $0.id == id }) else { return }
        change(&servers[i])
        persist()
    }
}

/// A server's connection state, for the page.
enum ToolServerStatus: Equatable {
    case idle, connecting
    case connected(Int)
    case failed(String)
}

/// A server being added: the config plus the secrets and pasted spec that go elsewhere.
nonisolated struct ToolServerDraft: Sendable {
    var server: ToolServer
    /// Field name → value, saved to the Keychain.
    var secrets: [String: String] = [:]
    /// A pasted OpenAPI spec.
    var specText: String?
}
