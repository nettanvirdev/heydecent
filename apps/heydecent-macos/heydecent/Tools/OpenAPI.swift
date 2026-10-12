import Foundation

// OpenAPI 3 (and Swagger 2) JSON specs as tools: each operation becomes one tool whose input is
// its path/query/header parameters plus a `body` for the JSON request body.

nonisolated struct OpenAPISpec: Sendable {
    var title: String?
    /// `servers[0].url` (or Swagger's scheme + host + basePath), resolved against the spec's URL.
    var serverURL: String?
    var operations: [Operation]

    struct Operation: Sendable {
        /// Tool name: `operationId`, else `method_path`.
        var name: String
        var method: String
        var path: String
        var description: String
        var parameters: [Parameter]
        /// The content type of the request body, when there is one.
        var bodyType: String?
        var inputSchema: Data
        var readOnly: Bool { method == "GET" || method == "HEAD" }
    }

    struct Parameter: Sendable {
        /// Property name in the tool input.
        var key: String
        /// Name on the wire.
        var name: String
        /// "path", "query" or "header".
        var location: String
        var required: Bool
    }

    /// The input property that holds the request body.
    static let bodyKey = "body"
    private static let methods = ["get", "put", "post", "delete", "options", "head", "patch", "trace"]
    private static let maxRefDepth = 5

    /// Parses a JSON spec. `url` is where it came from, for relative server URLs.
    static func parse(_ data: Data, url: URL? = nil) throws -> OpenAPISpec {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("openapi:") || text.hasPrefix("swagger:") || text.hasPrefix("---") {
                throw ToolError("This looks like YAML. Only JSON specs are supported for now; convert it to JSON first.")
            }
            throw ToolError("That isn't a JSON OpenAPI spec.")
        }
        guard root["openapi"] != nil || root["swagger"] != nil, let paths = root["paths"] as? [String: Any] else {
            throw ToolError("No `openapi` version or `paths` found. Is this an OpenAPI spec?")
        }
        let resolver = Resolver(root: root)
        var ops: [Operation] = []
        var used: Set<String> = []
        for path in paths.keys.sorted() {
            guard let item = resolver.deref(paths[path]) as? [String: Any] else { continue }
            let shared = item["parameters"] as? [Any] ?? []
            for method in methods {
                guard let op = item[method] as? [String: Any] else { continue }
                var name = clean(op["operationId"] as? String ?? "")
                if name.isEmpty { name = clean("\(method)_\(path)") }
                var unique = name, n = 2
                while used.contains(unique) { unique = "\(name)_\(n)"; n += 1 }
                used.insert(unique)
                ops.append(operation(op, name: unique, method: method.uppercased(), path: path,
                                     shared: shared, resolver: resolver, consumes: root["consumes"] as? [String]))
            }
        }
        let info = root["info"] as? [String: Any]
        return OpenAPISpec(title: info?["title"] as? String, serverURL: serverURL(root, specURL: url), operations: ops)
    }

    private static func operation(_ op: [String: Any], name: String, method: String, path: String, shared: [Any],
                                  resolver: Resolver, consumes: [String]?) -> Operation {
        // Operation parameters override path-level ones with the same name and location.
        var raw: [[String: Any]] = []
        for p in shared + (op["parameters"] as? [Any] ?? []) {
            guard let param = resolver.deref(p) as? [String: Any], let pname = param["name"] as? String else { continue }
            raw.removeAll { $0["name"] as? String == pname && $0["in"] as? String == param["in"] as? String }
            raw.append(param)
        }
        var properties: [String: Any] = [:]
        var required: [String] = []
        var params: [Parameter] = []
        var bodyType: String?
        var bodySchema: Any?
        var bodyRequired = false
        let skippedHeaders: Set<String> = ["authorization", "content-type", "accept"]
        for p in raw {
            let pname = p["name"] as! String
            let location = p["in"] as? String ?? ""
            if location == "body" { // Swagger 2
                bodyType = (op["consumes"] as? [String] ?? consumes)?.first ?? "application/json"
                bodySchema = resolver.resolve(p["schema"] ?? [String: Any]())
                bodyRequired = p["required"] as? Bool ?? false
                continue
            }
            guard ["path", "query", "header"].contains(location) else { continue }
            if location == "header", skippedHeaders.contains(pname.lowercased()) { continue }
            var key = pname
            if properties[key] != nil || key == bodyKey { key = "\(location)_\(pname)" }
            var schema = (resolver.resolve(p["schema"] ?? swaggerSchema(p)) as? [String: Any]) ?? [:]
            if let d = p["description"] as? String, schema["description"] == nil { schema["description"] = d }
            properties[key] = schema
            let isRequired = location == "path" || (p["required"] as? Bool ?? false)
            if isRequired { required.append(key) }
            params.append(Parameter(key: key, name: pname, location: location, required: isRequired))
        }
        if let body = resolver.deref(op["requestBody"]) as? [String: Any], let content = body["content"] as? [String: Any] {
            let type = content.keys.first { $0.contains("json") } ?? content.keys.first { $0 == "application/x-www-form-urlencoded" } ?? content.keys.sorted().first
            if let type {
                bodyType = type
                bodySchema = resolver.resolve((content[type] as? [String: Any])?["schema"] ?? [String: Any]())
                bodyRequired = body["required"] as? Bool ?? false
            }
        }
        if bodyType != nil {
            properties[bodyKey] = bodySchema ?? [String: Any]()
            if bodyRequired { required.append(bodyKey) }
        }
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        let summary = op["summary"] as? String ?? ""
        let details = op["description"] as? String ?? ""
        var text = [summary, details].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if text.count > 1000 { text = String(text.prefix(1000)) + "…" }
        text += (text.isEmpty ? "" : "\n\n") + "\(method) \(path)"
        return Operation(name: name, method: method, path: path, description: text, parameters: params,
                         bodyType: bodyType, inputSchema: HTTP.jsonData(schema))
    }

    /// Swagger 2 keeps the schema keys on the parameter itself.
    private static func swaggerSchema(_ p: [String: Any]) -> [String: Any] {
        var s: [String: Any] = [:]
        for k in ["type", "format", "items", "enum", "default", "minimum", "maximum"] { s[k] = p[k] }
        if s["type"] as? String == "file" { s["type"] = "string" }
        return s
    }

    private static func serverURL(_ root: [String: Any], specURL: URL?) -> String? {
        var raw: String?
        if let servers = root["servers"] as? [[String: Any]], let first = servers.first, var url = first["url"] as? String {
            for (name, v) in first["variables"] as? [String: Any] ?? [:] {
                if let d = (v as? [String: Any])?["default"] { url = url.replacingOccurrences(of: "{\(name)}", with: "\(d)") }
            }
            raw = url
        } else if let host = root["host"] as? String {
            let scheme = (root["schemes"] as? [String])?.first ?? "https"
            raw = "\(scheme)://\(host)\(root["basePath"] as? String ?? "")"
        } else if let base = root["basePath"] as? String {
            raw = base
        }
        guard let raw, !raw.isEmpty else { return specURL.flatMap { URL(string: "/", relativeTo: $0)?.absoluteString } }
        if raw.contains("://") { return raw }
        guard let specURL else { return nil }
        return URL(string: raw, relativeTo: specURL)?.absoluteURL.absoluteString
    }

    /// Letters, digits, `_` and `-`; everything else becomes `_`.
    static func clean(_ s: String) -> String {
        var out = String(s.unicodeScalars.map { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") ? Character($0) : "_" })
        while out.contains("__") { out = out.replacingOccurrences(of: "__", with: "_") }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    // MARK: Requests

    /// The HTTP request for `op` with `input` (the tool's JSON object).
    static func request(for op: Operation, input: [String: Any], baseURL: String, headers: [String: String]) throws -> URLRequest {
        var path = op.path
        var query: [URLQueryItem] = []
        var extraHeaders: [String: String] = [:]
        for p in op.parameters {
            guard let value = input[p.key], !(value is NSNull) else {
                if p.required { throw ToolError("Missing required parameter `\(p.key)`.") }
                continue
            }
            switch p.location {
            case "path":
                var allowed = CharacterSet.urlPathAllowed
                allowed.remove(charactersIn: "/?#")
                let text = string(value).addingPercentEncoding(withAllowedCharacters: allowed) ?? string(value)
                path = path.replacingOccurrences(of: "{\(p.name)}", with: text)
            case "query":
                if let list = value as? [Any] { query += list.map { URLQueryItem(name: p.name, value: string($0)) } }
                else { query.append(URLQueryItem(name: p.name, value: string(value))) }
            default:
                extraHeaders[p.name] = string(value)
            }
        }
        let base = baseURL.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: base + (path.hasPrefix("/") ? path : "/" + path)), components.scheme != nil else {
            throw ToolError("The base URL “\(baseURL)” isn't a full URL. Set one in Settings → Tools.")
        }
        if !query.isEmpty { components.queryItems = (components.queryItems ?? []) + query }
        // `+` in a query value means a space to many servers.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw ToolError("Couldn't build a URL for \(op.name).") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = op.method
        request.setValue("application/json, */*;q=0.5", forHTTPHeaderField: "Accept")
        for (k, v) in extraHeaders { request.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let type = op.bodyType, let body = input[bodyKey], !(body is NSNull) {
            if type == "application/x-www-form-urlencoded", let fields = body as? [String: Any] {
                var form = URLComponents()
                form.queryItems = fields.keys.sorted().map { URLQueryItem(name: $0, value: string(fields[$0]!)) }
                request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
                request.setValue(type, forHTTPHeaderField: "Content-Type")
            } else if let text = body as? String, !type.contains("json") {
                request.httpBody = Data(text.utf8)
                request.setValue(type, forHTTPHeaderField: "Content-Type")
            } else {
                request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed, .withoutEscapingSlashes])
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        return request
    }

    /// A parameter value as it goes in a URL or header.
    private static func string(_ value: Any) -> String {
        switch value {
        case let s as String: return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return n.stringValue
        default:
            return String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])) ?? Data(), as: UTF8.self)
        }
    }

    // MARK: $ref

    /// Resolves local `$ref`s (`#/components/...`, `#/definitions/...`), at most `maxRefDepth` deep.
    private struct Resolver {
        let root: [String: Any]

        /// Follows a `$ref` at the top of `node` only (for parameters, path items, bodies).
        func deref(_ node: Any?, hops: Int = 0) -> Any? {
            guard let dict = node as? [String: Any], let ref = dict["$ref"] as? String else { return node }
            guard hops < 8, let target = lookup(ref) else { return nil }
            return deref(target, hops: hops + 1)
        }

        func resolve(_ node: Any, depth: Int = 0, seen: Set<String> = []) -> Any {
            if let dict = node as? [String: Any] {
                if let ref = dict["$ref"] as? String {
                    let name = ref.split(separator: "/").last.map(String.init) ?? ref
                    guard depth < OpenAPISpec.maxRefDepth, !seen.contains(ref), let target = lookup(ref) else {
                        return ["description": "A \(name) object (not expanded)."]
                    }
                    return resolve(target, depth: depth + 1, seen: seen.union([ref]))
                }
                var out: [String: Any] = [:]
                for (k, v) in dict where !Self.dropped.contains(k) && !k.hasPrefix("x-") {
                    out[k] = resolve(v, depth: depth, seen: seen)
                }
                return out
            }
            if let list = node as? [Any] { return list.map { resolve($0, depth: depth, seen: seen) } }
            return node
        }

        /// Keys that only make the schema longer.
        static let dropped: Set<String> = ["example", "examples", "xml", "externalDocs", "discriminator"]

        private func lookup(_ ref: String) -> Any? {
            guard ref.hasPrefix("#/") else { return nil }
            var node: Any? = root
            for raw in ref.dropFirst(2).split(separator: "/") {
                let key = raw.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
                node = (node as? [String: Any])?[key.removingPercentEncoding ?? key]
            }
            return node
        }
    }
}

/// A spec's operations as a tool connection.
nonisolated struct OpenAPIConnection: ToolConnection {
    let spec: OpenAPISpec
    let baseURL: String?
    /// Auth headers, already filled in.
    let headers: [String: String]
    var session: URLSession = ToolHTTP.session

    func tools() async throws -> [ToolDescriptor] {
        spec.operations.map { ToolDescriptor(name: $0.name, description: $0.description, inputSchema: $0.inputSchema, readOnly: $0.readOnly) }
    }

    func call(_ name: String, arguments: Data) async throws -> ToolCallResult {
        guard let op = spec.operations.first(where: { $0.name == name }) else { return .error("No operation named \(name).") }
        guard let base = baseURL ?? spec.serverURL else {
            return .error("This spec has no server URL. Add a base URL in Settings → Tools.")
        }
        guard let input = (try? JSONSerialization.jsonObject(with: arguments.isEmpty ? Data("{}".utf8) : arguments)) as? [String: Any] else {
            return .error("The input for \(name) must be a JSON object.")
        }
        let request: URLRequest
        do { request = try OpenAPISpec.request(for: op, input: input, baseURL: base, headers: headers) }
        catch { return .error(error.localizedDescription) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return .error("Not an HTTP response.") }
        let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let textual = type.isEmpty || ["json", "text", "xml", "javascript", "yaml", "html", "csv", "x-www-form-urlencoded"].contains { type.contains($0) }
        let body = textual ? String(decoding: data, as: UTF8.self) : "[\(type) response, \(data.count) bytes, not shown]"
        if (200..<300).contains(http.statusCode) {
            return ToolCallResult(text: body.isEmpty ? "HTTP \(http.statusCode) (empty body)" : body, isError: false)
        }
        let reason = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        return ToolCallResult(text: "HTTP \(http.statusCode) \(reason)\(body.isEmpty ? "" : "\n\(body)")", isError: true)
    }

    func close() {}

    /// Loads a spec from text or a URL.
    static func load(text: String?, url: String?, session: URLSession = ToolHTTP.session) async throws -> OpenAPISpec {
        // Big specs take a moment to parse: keep that off the main thread.
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await Task.detached { try OpenAPISpec.parse(Data(text.utf8)) }.value
        }
        guard let url, let u = URL(string: url.trimmingCharacters(in: .whitespaces)), u.scheme?.hasPrefix("http") == true else {
            throw ToolError("Add a spec URL or paste the spec.")
        }
        var request = URLRequest(url: u, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ToolError("Couldn't download the spec (HTTP \(http.statusCode)).")
        }
        return try await Task.detached { try OpenAPISpec.parse(data, url: u) }.value
    }
}
