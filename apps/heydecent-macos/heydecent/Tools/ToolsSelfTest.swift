import Foundation

/// `-selftest tools`: OpenAPI → tools, name cleaning, the trust filter, a real stdio MCP server
/// (a small python3 script written to a temp folder) and an HTTP MCP server mocked in-process.
/// Nothing touches the internet or the user's saved tools.
enum ToolsSelfTest {
    static func run() async -> Bool {
        var ok = true
        ok = names() && ok
        ok = openAPIConversion() && ok
        ok = await openAPICalls() && ok
        ok = await httpMCP() && ok
        ok = await stdioMCP() && ok
        ok = await registryOpenAPI() && ok
        return ok
    }

    @discardableResult
    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") -> Bool { SelfTest.check(name, ok, ToolText.oneLine(detail)) }

    private static func valid(_ name: String) -> Bool {
        name.range(of: "^[a-zA-Z0-9_-]{1,64}$", options: .regularExpression) != nil
    }

    // MARK: Names

    static func names() -> Bool {
        var ok = true
        let a = ToolRegistry.qualifiedName(server: "Brave Search", tool: "web.search", taken: [])
        ok = check("names: server__tool, cleaned", a == "Brave_Search__web_search", a) && ok
        let b = ToolRegistry.qualifiedName(server: "Café ☕️ Docs", tool: "größe/lesen", taken: [])
        ok = check("names: non-ASCII becomes _", valid(b), b) && ok
        let long = ToolRegistry.qualifiedName(server: String(repeating: "s", count: 50), tool: String(repeating: "t", count: 90), taken: [])
        ok = check("names: at most 64", long.count == 64 && valid(long), "\(long.count)") && ok
        let dup = ToolRegistry.qualifiedName(server: "Brave Search", tool: "web.search", taken: [a])
        ok = check("names: duplicates get a suffix", dup == "Brave_Search__web_search_2", dup) && ok
        let dupLong = ToolRegistry.qualifiedName(server: String(repeating: "s", count: 50), tool: String(repeating: "t", count: 90), taken: [long])
        ok = check("names: suffix stays within 64", dupLong.count == 64 && dupLong.hasSuffix("_2") && valid(dupLong), dupLong) && ok
        ok = check("names: shell words", ToolText.shellWords(#"npx -y "@scope/my server" --dir '/a b' x\ y"#)
                   == ["npx", "-y", "@scope/my server", "--dir", "/a b", "x y"]) && ok
        let env = ToolText.envLines("# comment\nAPI_KEY=abc=def\n\nexport NAME = \"quoted value\"\nbad line")
        ok = check("names: env lines", env.map(\.name) == ["API_KEY", "NAME"] && env.map(\.value) == ["abc=def", "quoted value"]) && ok
        return ok
    }

    // MARK: OpenAPI

    static let petSpec = """
    {"openapi":"3.0.3","info":{"title":"Pets"},
     "servers":[{"url":"https://{region}.pets.selftest.invalid/v1","variables":{"region":{"default":"eu"}}}],
     "paths":{
      "/pets/{petId}":{
        "parameters":[{"name":"petId","in":"path","required":true,"schema":{"type":"string"}}],
        "get":{"operationId":"getPet","summary":"Get a pet","parameters":[
          {"name":"fields","in":"query","schema":{"type":"array","items":{"type":"string"}}},
          {"name":"verbose","in":"query","schema":{"type":"boolean"}},
          {"$ref":"#/components/parameters/Trace"},
          {"name":"Authorization","in":"header","schema":{"type":"string"}}]},
        "delete":{"summary":"Delete a pet"}},
      "/pets":{"post":{"operationId":"createPet","requestBody":{"required":true,
        "content":{"application/json":{"schema":{"$ref":"#/components/schemas/Pet"}}}}}}},
     "components":{
      "parameters":{"Trace":{"name":"X-Trace","in":"header","description":"Trace ID","schema":{"type":"string"}}},
      "schemas":{
       "Pet":{"type":"object","required":["name"],"example":{"name":"Rex"},"properties":{
         "name":{"type":"string"},"owner":{"$ref":"#/components/schemas/Owner"},
         "friends":{"type":"array","items":{"$ref":"#/components/schemas/Pet"}}}},
       "Owner":{"type":"object","properties":{"name":{"type":"string"}}}}}}
    """

    static func openAPIConversion() -> Bool {
        var ok = true
        do {
            let spec = try OpenAPISpec.parse(Data(petSpec.utf8))
            let names = spec.operations.map(\.name)
            ok = check("openapi: one tool per operation", Set(names) == ["getPet", "delete_pets_petId", "createPet"], names.joined(separator: ",")) && ok
            ok = check("openapi: server variables filled", spec.serverURL == "https://eu.pets.selftest.invalid/v1", spec.serverURL ?? "nil") && ok
            let get = spec.operations.first { $0.name == "getPet" }!
            let del = spec.operations.first { $0.name == "delete_pets_petId" }!
            let post = spec.operations.first { $0.name == "createPet" }!
            ok = check("openapi: GET is read-only, others aren't", get.readOnly && !del.readOnly && !post.readOnly) && ok
            let gs = HTTP.json(get.inputSchema) ?? [:]
            let gp = gs["properties"] as? [String: Any] ?? [:]
            ok = check("openapi: path + query + header params", Set(gp.keys) == ["petId", "fields", "verbose", "X-Trace"], gp.keys.sorted().joined(separator: ",")) && ok
            ok = check("openapi: path params required", (gs["required"] as? [String]) == ["petId"]) && ok
            ok = check("openapi: $ref parameter + description", ((gp["X-Trace"] as? [String: Any])?["description"] as? String) == "Trace ID") && ok
            ok = check("openapi: description names the endpoint", get.description.contains("Get a pet") && get.description.hasSuffix("GET /pets/{petId}")) && ok
            let ps = HTTP.json(post.inputSchema) ?? [:]
            let body = (ps["properties"] as? [String: Any])?["body"] as? [String: Any] ?? [:]
            let bodyProps = body["properties"] as? [String: Any] ?? [:]
            let owner = bodyProps["owner"] as? [String: Any] ?? [:]
            ok = check("openapi: body $ref resolved", (body["required"] as? [String]) == ["name"] && (owner["properties"] as? [String: Any])?["name"] != nil) && ok
            ok = check("openapi: body required", (ps["required"] as? [String]) == ["body"]) && ok
            ok = check("openapi: examples dropped", body["example"] == nil) && ok
            // Recursion stops instead of looping.
            var depth = 0
            var node: [String: Any]? = body
            while let n = node, let items = ((n["properties"] as? [String: Any])?["friends"] as? [String: Any])?["items"] as? [String: Any] {
                depth += 1
                node = items
            }
            ok = check("openapi: recursive $ref is cut", depth >= 1 && depth <= 6, "depth \(depth)") && ok

            var request = try OpenAPISpec.request(for: get, input: ["petId": "a b/c", "fields": ["x", "y+z"], "verbose": true, "X-Trace": "t1"],
                                                  baseURL: spec.serverURL!, headers: ["Authorization": "Bearer tok"])
            ok = check("openapi: URL with path + query", request.url?.absoluteString == "https://eu.pets.selftest.invalid/v1/pets/a%20b%2Fc?fields=x&fields=y%2Bz&verbose=true",
                       request.url?.absoluteString ?? "nil") && ok
            ok = check("openapi: header param + auth", request.value(forHTTPHeaderField: "X-Trace") == "t1"
                       && request.value(forHTTPHeaderField: "Authorization") == "Bearer tok" && request.httpMethod == "GET") && ok
            request = try OpenAPISpec.request(for: post, input: ["body": ["name": "Rex", "owner": ["name": "Tanvir"]]],
                                              baseURL: "https://override.selftest.invalid/api/", headers: ["X-Api-Key": "k"])
            let sent = HTTP.json(request.httpBody ?? Data()) ?? [:]
            ok = check("openapi: JSON body + base override", request.url?.absoluteString == "https://override.selftest.invalid/api/pets"
                       && request.httpMethod == "POST" && sent["name"] as? String == "Rex"
                       && request.value(forHTTPHeaderField: "Content-Type") == "application/json"
                       && request.value(forHTTPHeaderField: "X-Api-Key") == "k", request.url?.absoluteString ?? "nil") && ok
            do {
                _ = try OpenAPISpec.request(for: get, input: [:], baseURL: spec.serverURL!, headers: [:])
                ok = check("openapi: missing path param is an error", false) && ok
            } catch { ok = check("openapi: missing path param is an error", error.localizedDescription.contains("petId")) && ok }

            let swagger = """
            {"swagger":"2.0","info":{"title":"Old"},"host":"old.selftest.invalid","basePath":"/api","schemes":["https"],
             "paths":{"/notes":{"post":{"parameters":[{"name":"note","in":"body","required":true,"schema":{"$ref":"#/definitions/Note"}}]},
                                 "get":{"parameters":[{"name":"limit","in":"query","type":"integer"}]}}},
             "definitions":{"Note":{"type":"object","properties":{"text":{"type":"string"}}}}}
            """
            let old = try OpenAPISpec.parse(Data(swagger.utf8))
            let oldPost = old.operations.first { $0.method == "POST" }
            let oldBody = ((HTTP.json(oldPost?.inputSchema ?? Data()) ?? [:])["properties"] as? [String: Any])?["body"] as? [String: Any]
            ok = check("openapi: Swagger 2 host, body and query types", old.serverURL == "https://old.selftest.invalid/api"
                       && (oldBody?["properties"] as? [String: Any])?["text"] != nil
                       && old.operations.contains { $0.name == "get_notes" }, old.serverURL ?? "nil") && ok
        } catch {
            ok = check("openapi: parses", false, error.localizedDescription) && ok
        }
        do {
            _ = try OpenAPISpec.parse(Data("openapi: 3.0.0\ninfo:\n  title: x\n".utf8))
            ok = check("openapi: YAML is explained", false) && ok
        } catch { ok = check("openapi: YAML is explained", error.localizedDescription.contains("YAML")) && ok }
        return ok
    }

    static func openAPICalls() async -> Bool {
        var ok = true
        ToolsMock.reset { request, _ in
            if request.url?.path == "/v1/pets/7" {
                return (200, ["Content-Type": "application/json"], Data(#"{"id":"7","name":"Rex"}"#.utf8))
            }
            return (404, ["Content-Type": "text/plain"], Data("no such pet".utf8))
        }
        guard let spec = try? OpenAPISpec.parse(Data(petSpec.utf8)) else { return check("openapi calls: spec", false) }
        let connection = OpenAPIConnection(spec: spec, baseURL: nil, headers: ["X-Api-Key": "key-1"], session: ToolsMock.session)
        do {
            let good = try await connection.call("getPet", arguments: Data(#"{"petId":"7"}"#.utf8))
            ok = check("openapi calls: response text", !good.isError && good.text.contains("Rex"), good.text) && ok
            ok = check("openapi calls: auth header sent", ToolsMock.captured.last?.headers["x-api-key"] == "key-1") && ok
            let bad = try await connection.call("getPet", arguments: Data(#"{"petId":"8"}"#.utf8))
            ok = check("openapi calls: HTTP errors are error results", bad.isError && bad.text.hasPrefix("HTTP 404") && bad.text.contains("no such pet"), bad.text) && ok
            let missing = try await connection.call("getPet", arguments: Data("{}".utf8))
            ok = check("openapi calls: bad input is an error result", missing.isError) && ok
        } catch {
            ok = check("openapi calls: no transport errors", false, error.localizedDescription) && ok
        }
        return ok
    }

    // MARK: HTTP MCP (mocked)

    static func httpMCP() async -> Bool {
        var ok = true
        let state = MockMCPState()
        ToolsMock.reset { request, body in state.handle(request, body) }
        let url = URL(string: "https://mcp.selftest.invalid/mcp")!
        let client = MCPClient(transport: MCPHTTPTransport(url: url, headers: ["Authorization": "Bearer tok-1"], session: ToolsMock.session))
        do {
            try await client.start()
            let tools = try await client.tools()
            ok = check("http mcp: tools over SSE + JSON pages", tools.map(\.name) == ["search", "delete_all"], tools.map(\.name).joined(separator: ",")) && ok
            ok = check("http mcp: readOnlyHint", tools.first?.readOnly == true && tools.last?.readOnly == false) && ok
            let result = try await client.call("search", arguments: Data(#"{"q":"swift"}"#.utf8))
            ok = check("http mcp: call skips notifications in the stream", !result.isError && result.text.hasPrefix("found: swift"), result.text) && ok
            ok = check("http mcp: images become a note", result.text.contains("[image: image/png")) && ok
            let failed = try await client.call("boom", arguments: Data())
            ok = check("http mcp: JSON-RPC error is an error result", failed.isError && failed.text.contains("kaboom"), failed.text) && ok
            let flagged = try await client.call("delete_all", arguments: Data())
            ok = check("http mcp: isError passes through", flagged.isError && flagged.text == "not allowed", flagged.text) && ok
            let renewed = try await client.call("search", arguments: Data(#"{"q":"after"}"#.utf8))
            ok = check("http mcp: expired session re-initializes", !renewed.isError && renewed.text.hasPrefix("found: after") && state.initializeCount == 2,
                       "inits=\(state.initializeCount) \(renewed.text)") && ok
        } catch {
            ok = check("http mcp: round trip", false, error.localizedDescription) && ok
        }
        let posts = ToolsMock.captured.filter { $0.method == "POST" }
        ok = check("http mcp: session ID sent after initialize", posts.filter { !$0.method(of: "initialize") }.allSatisfy { $0.headers["mcp-session-id"] != nil } && posts.count >= 6, "\(posts.count) posts") && ok
        ok = check("http mcp: custom header on every request", posts.allSatisfy { $0.headers["authorization"] == "Bearer tok-1" }) && ok
        ok = check("http mcp: accepts JSON and SSE", posts.allSatisfy { ($0.headers["accept"] ?? "").contains("text/event-stream") }) && ok
        ok = check("http mcp: protocol version header", posts.dropFirst().allSatisfy { $0.headers["mcp-protocol-version"] != nil || $0.method(of: "initialize") }) && ok
        client.close()

        // A server that refuses the token.
        ToolsMock.reset { _, _ in (401, ["Content-Type": "application/json"], Data(#"{"error":"bad token"}"#.utf8)) }
        let refused = MCPClient(transport: MCPHTTPTransport(url: url, headers: [:], session: ToolsMock.session))
        do {
            try await refused.start()
            ok = check("http mcp: 401 explained", false) && ok
        } catch { ok = check("http mcp: 401 explained", error.localizedDescription.contains("refused access"), error.localizedDescription) && ok }
        return ok
    }

    // MARK: stdio MCP (real process)

    static let serverScript = #"""
    import sys, json, os
    TOOLS = [
        {"name": "echo", "description": "Echo text", "annotations": {"readOnlyHint": True},
         "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}, "required": ["text"]}},
        {"name": "env", "description": "Read an env var", "annotations": {"readOnlyHint": True},
         "inputSchema": {"type": "object", "properties": {"name": {"type": "string"}}}},
        {"name": "big", "description": "Lots of output", "annotations": {"readOnlyHint": True}, "inputSchema": {"type": "object"}},
        {"name": "write_note", "description": "Writes", "inputSchema": {"type": "object"}},
        {"name": "crash", "description": "Quits", "inputSchema": {"type": "object"}},
    ]
    def send(m):
        sys.stdout.write(json.dumps(m) + "\n"); sys.stdout.flush()
    for line in sys.stdin:
        msg = json.loads(line); mid = msg.get("id"); method = msg.get("method"); p = msg.get("params") or {}
        if mid is None:
            continue
        if method == "initialize":
            sys.stderr.write("selftest server starting\n"); sys.stderr.flush()
            send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": p.get("protocolVersion"), "capabilities": {"tools": {}}, "serverInfo": {"name": "selftest", "version": "1"}}})
        elif method == "tools/list":
            page = TOOLS[:2] if "cursor" not in p else TOOLS[2:]
            result = {"tools": page}
            if "cursor" not in p: result["nextCursor"] = "page2"
            send({"jsonrpc": "2.0", "id": mid, "result": result})
        elif method == "tools/call":
            name = p.get("name"); args = p.get("arguments") or {}
            if name == "crash":
                sys.stderr.write("crashing on purpose\n"); sys.stderr.flush(); sys.exit(3)
            send({"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "working"}})
            text = {"echo": lambda: "echo: " + args.get("text", ""), "env": lambda: os.environ.get(args.get("name", ""), "(unset)"),
                    "big": lambda: "x" * 50000, "write_note": lambda: "wrote it"}.get(name, lambda: None)()
            if text is None:
                send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": "Unknown tool " + str(name)}})
            else:
                send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": text}], "isError": False}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "Method not found"}})
    """#

    static func stdioMCP() async -> Bool {
        var ok = true
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heydecent-tools-selftest-\(UUID().uuidString)")
        let script = dir.appendingPathComponent("mcp_server.py")
        let secrets = ToolSecrets(service: "com.heydecent.selftest.tools.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try serverScript.write(to: script, atomically: true, encoding: .utf8)
        } catch { return check("stdio mcp: write the test server", false, error.localizedDescription) }

        let path = await Task.detached { LoginShell.path() }.value
        ok = check("stdio mcp: login shell PATH", path.contains("/usr/bin"), String(path.prefix(120))) && ok
        ok = check("stdio mcp: finds python3 on it", LoginShell.find("python3", path: path) != nil) && ok

        // The bare transport stops its process on close.
        do {
            let transport = try await MCPStdioTransport.launch(command: "python3", args: [script.path], env: [:])
            let pid = transport.pid
            let client = MCPClient(transport: transport)
            try await client.start()
            client.close()
            try? await Task.sleep(for: .seconds(1.2))
            ok = check("stdio mcp: close stops the process", kill(pid, 0) != 0) && ok
        } catch {
            ok = check("stdio mcp: bare transport", false, error.localizedDescription) && ok
        }

        let registry = ToolRegistry(directory: dir.appendingPathComponent("tools"), secrets: secrets)
        let server = ToolServer(name: "Local Test", kind: .mcpCommand(MCPCommandSettings(
            command: "python3", args: [script.path],
            env: [EnvVar(name: "HD_SECRET", value: nil, secret: true), EnvVar(name: "HD_PLAIN", value: "plain", secret: false)])))
        let error = await registry.add(ToolServerDraft(server: server, secrets: [EnvVar.field("HD_SECRET"): "s3cret-value"]))
        ok = check("stdio mcp: add connects", error == nil, error ?? "") && ok
        let saved = (try? String(contentsOf: dir.appendingPathComponent("tools/servers.json"), encoding: .utf8)) ?? ""
        ok = check("stdio mcp: secret kept out of servers.json", saved.contains("HD_SECRET") && !saved.contains("s3cret-value")) && ok
        ok = check("stdio mcp: secret in the Keychain", secrets.get(server.id, EnvVar.field("HD_SECRET")) == "s3cret-value") && ok
        ok = check("stdio mcp: new servers are on, not trusted", registry.server(server.id).map { $0.enabled && !$0.trusted } == true) && ok

        var tools = await registry.agentTools()
        ok = check("stdio mcp: untrusted → read-only tools only", Set(tools.map(\.name)) == ["echo", "env", "big"], tools.map(\.name).joined(separator: ",")) && ok
        ok = check("stdio mcp: qualified names", tools.allSatisfy { valid($0.qualifiedName) && $0.qualifiedName.hasPrefix("Local_Test__") }) && ok
        func tool(_ name: String) -> AgentTool {
            tools.first { $0.name == name } ?? AgentTool(serverID: server.id, serverName: server.name, name: name,
                                                         qualifiedName: "Local_Test__\(name)", description: "", inputSchema: Data(), readOnly: false)
        }
        var r = await registry.call(tool("echo"), input: Data(#"{"text":"hi"}"#.utf8))
        ok = check("stdio mcp: call echo", !r.isError && r.text == "echo: hi", r.text) && ok
        r = await registry.call(tool("env"), input: Data(#"{"name":"HD_SECRET"}"#.utf8))
        ok = check("stdio mcp: secret env reaches the process", r.text == "s3cret-value", r.isError ? r.text : "") && ok
        r = await registry.call(tool("env"), input: Data(#"{"name":"HD_PLAIN"}"#.utf8))
        ok = check("stdio mcp: plain env reaches the process", r.text == "plain", r.text) && ok
        r = await registry.call(tool("write_note"), input: Data())
        ok = check("stdio mcp: untrusted refuses write tools", r.isError && r.text.contains("isn't trusted"), r.text) && ok
        r = await registry.call(tool("big"), input: Data())
        ok = check("stdio mcp: huge output truncated", r.text.count < 40_200 && r.text.contains("[Output cut"), "\(r.text.count) chars") && ok
        ok = check("stdio mcp: summary lists read-only tools", registry.summary == "Agents can use: Local Test (echo, env, big).", registry.summary) && ok

        registry.setTrusted(server.id, true)
        tools = await registry.agentTools()
        ok = check("stdio mcp: trusted → every tool", tools.count == 5, "\(tools.count)") && ok
        r = await registry.call(tool("write_note"), input: Data())
        ok = check("stdio mcp: trusted runs write tools", r.text == "wrote it", r.text) && ok
        ok = check("stdio mcp: summary counts tools", registry.summary == "Agents can use: Local Test (5 tools).", registry.summary) && ok

        r = await registry.call(tool("crash"), input: Data())
        ok = check("stdio mcp: a crash is an error with stderr", r.isError && r.text.contains("crashing on purpose"), r.text) && ok
        r = await registry.call(tool("echo"), input: Data(#"{"text":"again"}"#.utf8))
        ok = check("stdio mcp: reconnects after a crash", r.text == "echo: again", r.text) && ok

        // Another registry on the same folder knows the tools before connecting.
        let reloaded = ToolRegistry(directory: dir.appendingPathComponent("tools"), secrets: secrets)
        ok = check("stdio mcp: tools remembered across launches", reloaded.summary == "Agents can use: Local Test (5 tools).", reloaded.summary) && ok

        ok = check("stdio mcp: one live process", LiveProcesses.count == 1, "\(LiveProcesses.count)") && ok
        registry.setEnabled(server.id, false)
        tools = await registry.agentTools()
        ok = check("stdio mcp: disabled → no tools, process stopped", tools.isEmpty && LiveProcesses.count == 0 && registry.summary.isEmpty) && ok
        r = await registry.call(tool("echo"), input: Data(#"{"text":"x"}"#.utf8))
        ok = check("stdio mcp: disabled server refuses calls", r.isError) && ok

        registry.remove(server.id)
        ok = check("stdio mcp: remove deletes the secret", registry.servers.isEmpty && secrets.get(server.id, EnvVar.field("HD_SECRET")) == nil) && ok

        // A command that doesn't exist fails clearly.
        let missing = ToolServer(name: "Nope", kind: .mcpCommand(MCPCommandSettings(command: "hd-no-such-command-\(UUID().uuidString.prefix(6))")))
        let missingError = await registry.add(ToolServerDraft(server: missing))
        ok = check("stdio mcp: unknown command explained", missingError?.contains("PATH") == true && registry.servers.isEmpty, missingError ?? "nil") && ok
        return ok
    }

    // MARK: Registry + OpenAPI

    static func registryOpenAPI() async -> Bool {
        var ok = true
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heydecent-tools-selftest-\(UUID().uuidString)")
        let secrets = ToolSecrets(service: "com.heydecent.selftest.tools.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let registry = ToolRegistry(directory: dir, secrets: secrets)
        ok = check("registry: empty summary", registry.summary.isEmpty) && ok
        let server = ToolServer(name: "Pets API", kind: .openAPI(OpenAPISettings(specURL: nil, baseURL: nil, auth: .bearer)))
        let error = await registry.add(ToolServerDraft(server: server, secrets: [OpenAPISettings.authField: "tok-xyz"], specText: petSpec))
        ok = check("registry: pasted spec adds", error == nil, error ?? "") && ok
        let tools = await registry.agentTools()
        ok = check("registry: untrusted spec → GET only", tools.map(\.name) == ["getPet"], tools.map(\.name).joined(separator: ",")) && ok
        ok = check("registry: spec summary", registry.summary == "Agents can use: Pets API (getPet).", registry.summary) && ok
        ok = check("registry: spec saved beside servers.json", FileManager.default.fileExists(atPath: dir.appendingPathComponent("specs/\(server.id.uuidString).json").path)) && ok
        let saved = (try? String(contentsOf: dir.appendingPathComponent("servers.json"), encoding: .utf8)) ?? ""
        ok = check("registry: token kept out of servers.json", !saved.contains("tok-xyz") && secrets.get(server.id, OpenAPISettings.authField) == "tok-xyz") && ok
        registry.setTrusted(server.id, true)
        let all = await registry.agentTools()
        ok = check("registry: trusted spec → every operation", all.count == 3) && ok
        registry.remove(server.id)
        ok = check("registry: removed", registry.servers.isEmpty && secrets.get(server.id, OpenAPISettings.authField) == nil) && ok
        return ok
    }
}

// MARK: - In-process HTTP mock

/// Answers requests to `*.selftest.invalid` from a handler, for the tools self-test.
nonisolated enum ToolsMock {
    typealias Handler = @Sendable (URLRequest, Data) -> (Int, [String: String], Data)

    struct Captured: Sendable {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: Data
        func method(of rpc: String) -> Bool { HTTP.json(body)?["method"] as? String == rpc }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var log: [Captured] = []

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ToolsMockProtocol.self]
        return URLSession(configuration: config)
    }()

    static func reset(_ h: @escaping Handler) { lock.withLock { handler = h; log = [] } }
    static var captured: [Captured] { lock.withLock { log } }

    fileprivate static func answer(_ request: URLRequest, _ body: Data) -> (Int, [String: String], Data) {
        var headers: [String: String] = [:]
        for (k, v) in request.allHTTPHeaderFields ?? [:] { headers[k.lowercased()] = v }
        let h = lock.withLock { () -> Handler? in
            log.append(Captured(method: request.httpMethod ?? "GET", url: request.url!, headers: headers, body: body))
            return handler
        }
        return h?(request, body) ?? (500, [:], Data())
    }
}

nonisolated final class ToolsMockProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".selftest.invalid") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        let (status, headers, data) = ToolsMock.answer(request, body)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A Streamable HTTP MCP server, just enough for the self-test.
nonisolated final class MockMCPState: @unchecked Sendable {
    private let lock = NSLock()
    private var inits = 0
    private var session: String?
    private var expiredOnce = false

    var initializeCount: Int { lock.withLock { inits } }

    func handle(_ request: URLRequest, _ body: Data) -> (Int, [String: String], Data) {
        guard request.httpMethod == "POST" else { return (200, [:], Data()) }
        let message = HTTP.json(body) ?? [:]
        let method = message["method"] as? String ?? ""
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        let sent = request.value(forHTTPHeaderField: "Mcp-Session-Id")
        func json(_ result: [String: Any], headers: [String: String] = [:]) -> (Int, [String: String], Data) {
            (200, headers.merging(["Content-Type": "application/json"]) { $1 }, HTTP.jsonData(["jsonrpc": "2.0", "id": id ?? 0, "result": result]))
        }
        func sse(_ messages: [[String: Any]]) -> (Int, [String: String], Data) {
            let text = messages.map { "event: message\ndata: \(String(decoding: HTTP.jsonData($0), as: UTF8.self))\n\n" }.joined()
            return (200, ["Content-Type": "text/event-stream"], Data((": keep-alive\n\n" + text).utf8))
        }
        if method == "initialize" {
            let sid = lock.withLock { () -> String in
                inits += 1
                session = "sess-\(inits)"
                return session!
            }
            return json(["protocolVersion": MCPClient.protocolVersion, "capabilities": ["tools": [String: Any]()],
                         "serverInfo": ["name": "mock", "version": "1"]], headers: ["Mcp-Session-Id": sid])
        }
        let current = lock.withLock { session }
        guard let sent, sent == current else {
            return sent == nil ? (400, ["Content-Type": "text/plain"], Data("missing session".utf8)) : (404, [:], Data())
        }
        if method == "notifications/initialized" { return (202, [:], Data()) }
        if method == "tools/list" {
            if params["cursor"] == nil {
                return sse([["jsonrpc": "2.0", "id": id ?? 0, "result": [
                    "tools": [["name": "search", "description": "Search", "inputSchema": ["type": "object"], "annotations": ["readOnlyHint": true]]],
                    "nextCursor": "c2"]]])
            }
            return json(["tools": [["name": "delete_all", "inputSchema": ["type": "object"]]]])
        }
        guard method == "tools/call" else { return json([:]) }
        let name = params["name"] as? String ?? ""
        let q = (params["arguments"] as? [String: Any])?["q"] as? String ?? ""
        switch name {
        case "search":
            // The second search finds its session gone once, like after a server restart.
            if q == "after", lock.withLock({ () -> Bool in defer { expiredOnce = true }; return !expiredOnce }) {
                lock.withLock { session = nil }
                return (404, [:], Data())
            }
            return sse([
                ["jsonrpc": "2.0", "method": "notifications/progress", "params": ["progress": 1]],
                ["jsonrpc": "2.0", "id": 999, "method": "ping"],
                ["jsonrpc": "2.0", "id": id ?? 0, "result": ["content": [
                    ["type": "text", "text": "found: \(q)"], ["type": "image", "mimeType": "image/png", "data": "iVBORw0KGgo="]]]],
            ])
        case "boom":
            return (200, ["Content-Type": "application/json"], HTTP.jsonData(["jsonrpc": "2.0", "id": id ?? 0, "error": ["code": -32000, "message": "kaboom"]]))
        default:
            return json(["content": [["type": "text", "text": "not allowed"]], "isError": true])
        }
    }
}
