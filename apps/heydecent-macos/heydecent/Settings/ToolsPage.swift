import SwiftUI

/// Settings → Tools: MCP servers and OpenAPI specs that agents can use.
struct ToolsPage: View {
    var registry = ToolRegistry.shared

    var body: some View {
        PageHeader(title: "Tools", subtitle: "Servers and APIs your agents can use while they work.")

        if !registry.servers.isEmpty {
            SectionLabel(text: "Your tools").padding(.top, 8)
            ForEach(registry.servers) { server in
                ToolServerCard(server: server, registry: registry)
            }
        }

        SectionLabel(text: "Add a tool").padding(.top, 8)
        AddToolForm(registry: registry)
        Footnote(text: "Agents use these tools in the background without asking. Read-only tools (search, fetch) always run; turn on Trusted to let every tool of a server run. Local commands run with your Mac account's permissions, so only add ones you trust.")
            .onAppear { registry.connectIdle() }
    }
}

// MARK: - A saved server

private struct ToolServerCard: View {
    let server: ToolServer
    let registry: ToolRegistry
    @State private var showTools = false
    @State private var testing = false
    @Environment(\.accent) private var accent
    private var status: ToolServerStatus { registry.status(server.id) }
    private var tools: [ToolServer.KnownTool] { registry.tools(of: server) }

    var body: some View {
        SettingsGroup {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(server.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text("\(server.kindLabel) · \(statusText)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(isFailed ? Theme.destructive : Theme.textTertiary.opacity(1.3))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .help(statusText)
                }
                Spacer(minLength: 8)
                Text("Enabled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Toggle("", isOn: Binding(get: { server.enabled }, set: { registry.setEnabled(server.id, $0) }))
                    .toggleStyle(CandyToggleStyle())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            SettingsRow(title: "Trusted", subtitle: server.trusted
                        ? "Every tool runs, including ones that change things."
                        : "Only read-only tools like search and fetch run.") {
                Toggle("", isOn: Binding(get: { server.trusted }, set: { registry.setTrusted(server.id, $0) }))
                    .toggleStyle(CandyToggleStyle())
            }

            if !tools.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Button { withAnimation(.easeInOut(duration: 0.2)) { showTools.toggle() } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .rotationEffect(.degrees(showTools ? 90 : 0))
                            Text(tools.count == 1 ? "1 tool" : "\(tools.count) tools")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(readOnlyNote)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textTertiary.opacity(1.3))
                            Spacer()
                        }
                        .foregroundStyle(Theme.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showTools {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(tools, id: \.name) { tool in
                                HStack(spacing: 8) {
                                    Text(tool.name)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(Color.white.opacity(server.trusted || tool.readOnly ? 0.85 : 0.4))
                                        .lineLimit(1)
                                    if tool.readOnly {
                                        Text("READ-ONLY")
                                            .font(.system(size: 9, weight: .bold))
                                            .tracking(0.8)
                                            .foregroundStyle(accent)
                                            .padding(.horizontal, 6)
                                            .frame(height: 16)
                                            .background(Capsule().fill(accent.opacity(0.14)))
                                    }
                                }
                            }
                        }
                        .padding(.leading, 16)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            HStack(spacing: 8) {
                Button(testButtonTitle) {
                    testing = true
                    Task {
                        await registry.reconnect(server.id)
                        testing = false
                    }
                }
                .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 14))
                .disabled(testing || !server.enabled || status == .connecting)
                .opacity(server.enabled ? 1 : 0.5)
                Text(detail)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button { registry.remove(server.id) } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(DarkCapsuleButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 12, foreground: Theme.cursorRed, fill: Color.white.opacity(0.08)))
                .help("Remove \(server.name) and its saved secrets")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var icon: String {
        switch server.kind {
        case .mcpURL: "network"
        case .mcpCommand: "terminal.fill"
        case .openAPI: "curlybraces"
        }
    }

    /// Where it lives: the URL, the command line or the spec.
    private var detail: String {
        switch server.kind {
        case .mcpURL(let s): s.url
        case .mcpCommand(let s): ([s.command] + s.args).joined(separator: " ")
        case .openAPI(let s): s.baseURL ?? s.specURL ?? "Pasted spec"
        }
    }

    private var isFailed: Bool {
        if server.enabled, case .failed = status { return true }
        return false
    }

    private var statusText: String {
        guard server.enabled else { return "off" }
        switch status {
        case .idle: return tools.isEmpty ? "not connected yet" : "not connected"
        case .connecting: return "connecting…"
        case .connected(let n): return n == 1 ? "connected · 1 tool" : "connected · \(n) tools"
        case .failed(let message): return message
        }
    }

    private var statusColor: Color {
        guard server.enabled else { return Theme.textTertiary }
        switch status {
        case .idle: return Theme.textTertiary
        case .connecting: return Theme.cursorYellow
        case .connected: return Theme.cursorGreen
        case .failed: return Theme.destructive
        }
    }

    private var testButtonTitle: String {
        if testing || status == .connecting { return "Connecting…" }
        return status == .idle ? "Test" : "Reconnect"
    }

    private var readOnlyNote: String {
        let readOnly = tools.filter(\.readOnly).count
        if server.trusted { return "· all run" }
        return readOnly == 0 ? "· none read-only, so none run" : "· \(readOnly) read-only run"
    }
}

// MARK: - Adding

private enum NewToolKind: String, CaseIterable, Identifiable {
    case url = "MCP · URL"
    case command = "MCP · command"
    case openAPI = "OpenAPI"
    var id: String { rawValue }
}

private enum SpecSource: String, CaseIterable, Identifiable {
    case url = "From a URL"
    case paste = "Paste JSON"
    var id: String { rawValue }
}

private enum AuthChoice: String, CaseIterable, Identifiable {
    case none = "No auth"
    case header = "API key header"
    case bearer = "Bearer token"
    var id: String { rawValue }
}

private struct AddToolForm: View {
    let registry: ToolRegistry
    @State private var kind: NewToolKind = .url
    @State private var name = ""
    // MCP · URL
    @State private var url = ""
    @State private var headerName = ""
    @State private var headerValue = ""
    // MCP · command
    @State private var commandLine = ""
    @State private var envText = ""
    @State private var envSecret = true
    // OpenAPI
    @State private var specSource: SpecSource = .url
    @State private var specURL = ""
    @State private var specText = ""
    @State private var baseURL = ""
    @State private var auth: AuthChoice = .none
    @State private var authHeader = ""
    @State private var authValue = ""

    @State private var adding = false
    @State private var error: String?
    @State private var added: String?
    /// The last test failed, so "Save anyway" is offered.
    @State private var canSaveAnyway = false
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            pills(NewToolKind.allCases, selection: $kind)

            field("Name", placeholder: namePlaceholder, text: $name)

            switch kind {
            case .url:
                field("Server URL", placeholder: "https://example.com/mcp", text: $url, mono: true)
                HStack(alignment: .top, spacing: 8) {
                    field("Header (optional)", placeholder: "Authorization", text: $headerName, mono: true)
                        .frame(width: 180)
                    field("Value", placeholder: "Bearer …", text: $headerValue, mono: true, secure: true)
                }
            case .command:
                field("Command", placeholder: "npx -y @modelcontextprotocol/server-everything", text: $commandLine, mono: true)
                VStack(alignment: .leading, spacing: 5) {
                    caption("Environment (optional, one KEY=value per line)")
                    editor($envText, placeholder: "API_KEY=…", height: 64)
                    Toggle(isOn: $envSecret) {
                        Text("Keep these values in the Keychain")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .toggleStyle(.checkbox)
                    .tint(accent)
                }
            case .openAPI:
                pills(SpecSource.allCases, selection: $specSource, small: true)
                if specSource == .url {
                    field("Spec URL (JSON)", placeholder: "https://api.example.com/openapi.json", text: $specURL, mono: true)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        caption("Spec (JSON; convert YAML first)")
                        editor($specText, placeholder: "{ \"openapi\": \"3.1.0\", … }", height: 120)
                    }
                }
                field("Base URL (optional)", placeholder: "Uses the spec's first server", text: $baseURL, mono: true)
                VStack(alignment: .leading, spacing: 5) {
                    caption("Auth")
                    pills(AuthChoice.allCases, selection: $auth, small: true)
                }
                switch auth {
                case .none: EmptyView()
                case .header:
                    HStack(alignment: .top, spacing: 8) {
                        field("Header", placeholder: "X-API-Key", text: $authHeader, mono: true).frame(width: 180)
                        field("Key", placeholder: "Your API key", text: $authValue, mono: true, secure: true)
                    }
                case .bearer:
                    field("Token", placeholder: "Your token", text: $authValue, mono: true, secure: true)
                }
            }

            if let error {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                Button(adding ? "Testing…" : "Add") { add() }
                    .buttonStyle(WhitePillButtonStyle(height: 30, fontSize: 13, horizontalPadding: 18))
                    .disabled(adding || !isComplete)
                    .opacity(isComplete ? 1 : 0.5)
                if canSaveAnyway, !adding {
                    Button("Save anyway") { saveAnyway() }
                        .buttonStyle(DarkCapsuleButtonStyle(height: 30, fontSize: 12.5, horizontalPadding: 14, foreground: Theme.textSecondary, fill: Color.white.opacity(0.08)))
                }
                if let added {
                    Text(added)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.cursorGreen)
                }
                Spacer()
                Text(kindHint)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.38))
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GroupBackground())
        .onChange(of: kind) { clearResult() }
    }

    // MARK: Pieces

    private func pills<T: Identifiable & RawRepresentable & Hashable>(_ options: [T], selection: Binding<T>, small: Bool = false) -> some View where T.RawValue == String {
        HStack(spacing: 6) {
            ForEach(options) { option in
                let selected = selection.wrappedValue == option
                Button { selection.wrappedValue = option } label: {
                    Text(option.rawValue)
                        .font(.system(size: small ? 12 : 12.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Theme.textSecondary)
                        .padding(.horizontal, small ? 11 : 14)
                        .frame(height: small ? 24 : 28)
                        .background { if selected { CandyCapsule(outerRing: false) } else { Capsule().fill(Color.white.opacity(0.08)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.55))
    }

    private func field(_ label: String, placeholder: String, text: Binding<String>, mono: Bool = false, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            caption(label)
            Group {
                if secure {
                    SecureField("", text: text, prompt: Text(placeholder).foregroundStyle(Theme.textSecondary))
                } else {
                    TextField("", text: text, prompt: Text(placeholder).foregroundStyle(Theme.textSecondary))
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 13, design: mono ? .monospaced : .default))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(InsetFieldBackground())
            .onSubmit { if isComplete { add() } }
        }
    }

    private func editor(_ text: Binding<String>, placeholder: String, height: CGFloat) -> some View {
        TextEditor(text: text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.88))
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(height: height)
            .background(InsetFieldBackground())
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
    }

    private var namePlaceholder: String {
        switch kind {
        case .url: "Brave Search"
        case .command: "Filesystem"
        case .openAPI: "Docs API"
        }
    }

    private var kindHint: String {
        switch kind {
        case .url: "Streamable HTTP MCP servers."
        case .command: "Runs through your login shell's PATH (npx, uvx, node…)."
        case .openAPI: "Each operation becomes a tool; GET ones count as read-only."
        }
    }

    // MARK: Saving

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isComplete: Bool {
        switch kind {
        case .url: !trimmed(url).isEmpty
        case .command: !ToolText.shellWords(commandLine).isEmpty
        case .openAPI:
            (specSource == .url ? !trimmed(specURL).isEmpty : !trimmed(specText).isEmpty)
                && (auth != .header || !trimmed(authHeader).isEmpty)
        }
    }

    /// The name typed, or one made up from the address or command.
    private var resolvedName: String {
        let typed = trimmed(name)
        if !typed.isEmpty { return typed }
        switch kind {
        case .url:
            return URL(string: trimmed(url))?.host ?? "MCP server"
        case .command:
            let words = ToolText.shellWords(commandLine)
            let last = words.last { !$0.hasPrefix("-") } ?? words.first ?? "Command"
            return (last as NSString).lastPathComponent
        case .openAPI:
            let source = specSource == .url ? trimmed(specURL) : trimmed(baseURL)
            return URL(string: source)?.host ?? "API"
        }
    }

    private func makeDraft() -> ToolServerDraft {
        var secrets: [String: String] = [:]
        let kind: ToolServer.Kind
        var specTextValue: String?
        switch self.kind {
        case .url:
            var headers: [HeaderSetting] = []
            let header = trimmed(headerName).isEmpty && !trimmed(headerValue).isEmpty ? "Authorization" : trimmed(headerName)
            if !header.isEmpty {
                headers.append(HeaderSetting(name: header))
                secrets[HeaderSetting.field(header)] = trimmed(headerValue)
            }
            kind = .mcpURL(MCPURLSettings(url: trimmed(url), headers: headers))
        case .command:
            let words = ToolText.shellWords(commandLine)
            var env: [EnvVar] = []
            for (key, value) in ToolText.envLines(envText) {
                env.append(EnvVar(name: key, value: envSecret ? nil : value, secret: envSecret))
                if envSecret { secrets[EnvVar.field(key)] = value }
            }
            kind = .mcpCommand(MCPCommandSettings(command: words.first ?? "", args: Array(words.dropFirst()), env: env))
        case .openAPI:
            let authSetting: OpenAPISettings.Auth = switch auth {
            case .none: .none
            case .header: .header(name: trimmed(authHeader))
            case .bearer: .bearer
            }
            if auth != .none { secrets[OpenAPISettings.authField] = trimmed(authValue) }
            if specSource == .paste { specTextValue = specText }
            kind = .openAPI(OpenAPISettings(specURL: specSource == .url ? trimmed(specURL) : nil,
                                            baseURL: trimmed(baseURL).isEmpty ? nil : trimmed(baseURL), auth: authSetting))
        }
        return ToolServerDraft(server: ToolServer(name: resolvedName, kind: kind), secrets: secrets, specText: specTextValue)
    }

    private func add() {
        guard !adding else { return }
        let draft = makeDraft()
        adding = true
        clearResult()
        Task {
            if let message = await registry.add(draft) {
                error = "Couldn't connect: \(message)"
                canSaveAnyway = true
            } else {
                let count = registry.tools(of: draft.server).count
                finish("Added \(draft.server.name) · \(count == 1 ? "1 tool" : "\(count) tools").")
            }
            adding = false
        }
    }

    private func saveAnyway() {
        guard isComplete else { return }
        let draft = makeDraft()
        registry.addWithoutTesting(draft)
        finish("Saved \(draft.server.name). It'll connect when it can.")
    }

    private func finish(_ message: String) {
        name = ""; url = ""; headerName = ""; headerValue = ""
        commandLine = ""; envText = ""
        specURL = ""; specText = ""; baseURL = ""; authHeader = ""; authValue = ""; auth = .none
        error = nil
        canSaveAnyway = false
        added = message
    }

    private func clearResult() {
        error = nil
        canSaveAnyway = false
        added = nil
    }
}
