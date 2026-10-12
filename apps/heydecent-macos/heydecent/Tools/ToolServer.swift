import Foundation
import Security

// What the user added in Settings → Tools, as saved in
// ~/Library/Application Support/HeyDecent/tools/servers.json. Secrets never go in that file:
// they live in the Keychain (`ToolSecrets`), keyed by the server's ID and a field name.

/// One MCP server or OpenAPI spec.
nonisolated struct ToolServer: Codable, Identifiable, Sendable, Equatable {
    var id = UUID()
    var name: String
    var kind: Kind
    var enabled = true
    /// Off: only read-only tools run. On: every tool runs.
    var trusted = false
    /// The tools seen on the last successful connection, so the UI and the prompt summary
    /// know them before the server is connected again.
    var knownTools: [KnownTool] = []

    enum Kind: Codable, Sendable, Equatable {
        case mcpURL(MCPURLSettings)
        case mcpCommand(MCPCommandSettings)
        case openAPI(OpenAPISettings)
    }

    struct KnownTool: Codable, Sendable, Equatable {
        var name: String
        var readOnly: Bool
    }

    /// "MCP · URL", "MCP · command", "OpenAPI".
    var kindLabel: String {
        switch kind {
        case .mcpURL: "MCP · URL"
        case .mcpCommand: "MCP · command"
        case .openAPI: "OpenAPI"
        }
    }

    /// Keychain field names this server's secrets are saved under.
    var secretFields: [String] {
        switch kind {
        case .mcpURL(let s): s.headers.map { HeaderSetting.field($0.name) }
        case .mcpCommand(let s): s.env.filter(\.secret).map { EnvVar.field($0.name) }
        case .openAPI(let s): s.auth == .none ? [] : [OpenAPISettings.authField]
        }
    }
}

/// An MCP server reached over Streamable HTTP.
nonisolated struct MCPURLSettings: Codable, Sendable, Equatable {
    var url: String
    /// Extra headers (e.g. Authorization). Values are in the Keychain.
    var headers: [HeaderSetting] = []
}

nonisolated struct HeaderSetting: Codable, Sendable, Equatable {
    var name: String
    static func field(_ name: String) -> String { "header.\(name.lowercased())" }
}

/// An MCP server launched as a local process (stdio).
nonisolated struct MCPCommandSettings: Codable, Sendable, Equatable {
    var command: String
    var args: [String] = []
    var env: [EnvVar] = []
}

nonisolated struct EnvVar: Codable, Sendable, Equatable {
    var name: String
    /// Kept here only when not secret; secret values are in the Keychain.
    var value: String?
    var secret: Bool
    static func field(_ name: String) -> String { "env.\(name)" }
}

/// An OpenAPI (or Swagger 2) JSON spec; each operation becomes a tool.
nonisolated struct OpenAPISettings: Codable, Sendable, Equatable {
    /// Where to fetch the spec. Nil when it was pasted (then it's saved next to servers.json).
    var specURL: String?
    /// Overrides `servers[0].url`.
    var baseURL: String?
    var auth: Auth = .none

    enum Auth: Codable, Sendable, Equatable {
        case none
        /// An API key sent in this header.
        case header(name: String)
        /// `Authorization: Bearer …`.
        case bearer
    }

    static let authField = "auth"
}

// MARK: - Keychain

/// Secrets for tool servers: one generic password per field, service `com.heydecent.tool-secrets`,
/// account `tool.<server-id>.<field>`. Kept apart from the provider keys in `KeyStore`.
nonisolated struct ToolSecrets: Sendable {
    var service = "com.heydecent.tool-secrets"

    func get(_ server: UUID, _ field: String) -> String? {
        var query = base(server, field)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    func set(_ value: String, _ server: UUID, _ field: String) throws {
        let update: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrLabel as String: "HeyDecent tool secret",
        ]
        var status = SecItemUpdate(base(server, field) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = base(server, field)
            add.merge(update) { $1 }
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    func remove(_ server: UUID, _ field: String) {
        SecItemDelete(base(server, field) as CFDictionary)
    }

    /// Every secret field of `server`, read now.
    func all(for server: ToolServer) -> [String: String] {
        var out: [String: String] = [:]
        for field in server.secretFields { out[field] = get(server.id, field) }
        return out
    }

    private func base(_ server: UUID, _ field: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "tool.\(server.uuidString).\(field)",
            kSecUseDataProtectionKeychain as String: false,
        ]
    }
}

// MARK: - Small parsing helpers for the add form

nonisolated enum ToolText {
    /// Splits a command line like a shell would for words: spaces separate, quotes group,
    /// backslash escapes. (No variables or globs.)
    static func shellWords(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for ch in line {
            if escaped { current.append(ch); escaped = false; inWord = true; continue }
            if ch == "\\" && quote != "'" { escaped = true; continue }
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" { quote = ch; inWord = true; continue }
            if ch.isWhitespace {
                if inWord { words.append(current); current = ""; inWord = false }
                continue
            }
            current.append(ch)
            inWord = true
        }
        if inWord { words.append(current) }
        return words
    }

    /// `KEY=value` lines (blank lines and `#` comments skipped).
    static func envLines(_ text: String) -> [(name: String, value: String)] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { return nil }
            var name = line[..<eq].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("export ") { name = String(name.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            var value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, f == "\"" || f == "'", value.last == f { value = String(value.dropFirst().dropLast()) }
            return name.isEmpty ? nil : (name, value)
        }
    }

    /// One line for a status label.
    static func oneLine(_ text: String, max: Int = 160) -> String {
        let flat = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return flat.count > max ? String(flat.prefix(max - 1)) + "…" : flat
    }
}

/// An error with a message meant for the user (and the model).
nonisolated struct ToolError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
