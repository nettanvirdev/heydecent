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
        ToolForm(model: ToolForms.shared.add, registry: registry)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GroupBackground())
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
    private var editing: Bool { ToolForms.shared.edit?.editing == server.id }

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
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        ToolForms.shared.edit = editing ? nil : ToolFormModel(editing: server, registry: registry)
                    }
                } label: {
                    Label(editing ? "Close" : "Edit", systemImage: "pencil")
                }
                .buttonStyle(DarkCapsuleButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 12, foreground: Theme.textSecondary, fill: Color.white.opacity(0.08)))
                .help("Change \(server.name)'s settings")
                Button { registry.remove(server.id) } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(DarkCapsuleButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 12, foreground: Theme.cursorRed, fill: Color.white.opacity(0.08)))
                .help("Remove \(server.name) and its saved secrets")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            if editing, let model = ToolForms.shared.edit {
                ToolForm(model: model, registry: registry)
                    .padding(14)
                    .transition(.opacity)
            }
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

enum NewToolKind: String, CaseIterable, Identifiable {
    case url = "MCP · URL"
    case command = "MCP · command"
    case openAPI = "OpenAPI"
    var id: String { rawValue }
}

enum SpecSource: String, CaseIterable, Identifiable {
    case url = "From a URL"
    case paste = "Paste JSON"
    var id: String { rawValue }
}

enum AuthChoice: String, CaseIterable, Identifiable {
    case none = "No auth"
    case header = "API key header"
    case bearer = "Bearer token"
    var id: String { rawValue }
}

/// The add/edit form's contents. Lives outside the view, so a half-filled form survives the window
/// closing (for example to copy a key from a browser).
@MainActor
@Observable
final class ToolFormModel {
    /// The server being edited; nil when adding a new one.
    let editing: UUID?
    var kind: NewToolKind = .url
    var name = ""
    // MCP · URL
    var url = ""
    var headerName = ""
    var headerValue = ""
    // MCP · command
    var commandLine = ""
    var envText = ""
    var envSecret = true
    // OpenAPI
    var specSource: SpecSource = .url
    var specURL = ""
    var specText = ""
    var baseURL = ""
    var auth: AuthChoice = .none
    var authHeader = ""
    var authValue = ""

    var working = false
    var error: String?
    var added: String?
    /// The last test failed, so "Save anyway" is offered.
    var canSaveAnyway = false

    init() { editing = nil }

    /// A form filled in from a saved server, secrets read back from the Keychain.
    init(editing server: ToolServer, registry: ToolRegistry) {
        editing = server.id
        name = server.name
        switch server.kind {
        case .mcpURL(let s):
            kind = .url
            url = s.url
            if let header = s.headers.first {
                headerName = header.name
                headerValue = registry.secrets.get(server.id, HeaderSetting.field(header.name)) ?? ""
            }
        case .mcpCommand(let s):
            kind = .command
            commandLine = ([s.command] + s.args).map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
            envSecret = s.env.contains { $0.secret } || s.env.isEmpty
            envText = s.env.map { "\($0.name)=\($0.secret ? registry.secrets.get(server.id, EnvVar.field($0.name)) ?? "" : $0.value ?? "")" }
                .joined(separator: "\n")
        case .openAPI(let s):
            kind = .openAPI
            if let specURL = s.specURL {
                specSource = .url
                self.specURL = specURL
            } else {
                specSource = .paste
                specText = registry.pastedSpec(server.id) ?? ""
            }
            baseURL = s.baseURL ?? ""
            switch s.auth {
            case .none: auth = .none
            case .header(let header): auth = .header; authHeader = header
            case .bearer: auth = .bearer
            }
            if s.auth != .none { authValue = registry.secrets.get(server.id, OpenAPISettings.authField) ?? "" }
        }
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isComplete: Bool {
        switch kind {
        case .url: !trimmed(url).isEmpty
        case .command: !ToolText.shellWords(commandLine).isEmpty
        case .openAPI:
            (specSource == .url ? !trimmed(specURL).isEmpty : !trimmed(specText).isEmpty)
                && (auth != .header || !trimmed(authHeader).isEmpty)
        }
    }

    /// The name typed, or one made up from the address or command.
    var resolvedName: String {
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

    func makeDraft() -> ToolServerDraft {
        var secrets: [String: String] = [:]
        let serverKind: ToolServer.Kind
        var specTextValue: String?
        switch kind {
        case .url:
            var headers: [HeaderSetting] = []
            let header = trimmed(headerName).isEmpty && !trimmed(headerValue).isEmpty ? "Authorization" : trimmed(headerName)
            if !header.isEmpty {
                headers.append(HeaderSetting(name: header))
                secrets[HeaderSetting.field(header)] = trimmed(headerValue)
            }
            serverKind = .mcpURL(MCPURLSettings(url: trimmed(url), headers: headers))
        case .command:
            let words = ToolText.shellWords(commandLine)
            var env: [EnvVar] = []
            for (key, value) in ToolText.envLines(envText) {
                env.append(EnvVar(name: key, value: envSecret ? nil : value, secret: envSecret))
                if envSecret { secrets[EnvVar.field(key)] = value }
            }
            serverKind = .mcpCommand(MCPCommandSettings(command: words.first ?? "", args: Array(words.dropFirst()), env: env))
        case .openAPI:
            let authSetting: OpenAPISettings.Auth = switch auth {
            case .none: .none
            case .header: .header(name: trimmed(authHeader))
            case .bearer: .bearer
            }
            if auth != .none { secrets[OpenAPISettings.authField] = trimmed(authValue) }
            if specSource == .paste { specTextValue = specText }
            serverKind = .openAPI(OpenAPISettings(specURL: specSource == .url ? trimmed(specURL) : nil,
                                                  baseURL: trimmed(baseURL).isEmpty ? nil : trimmed(baseURL), auth: authSetting))
        }
        var server = ToolServer(name: resolvedName, kind: serverKind)
        if let editing { server.id = editing }
        return ToolServerDraft(server: server, secrets: secrets, specText: specTextValue)
    }

    /// Tests and saves (adds, or saves the edit). Returns true when it's done.
    @discardableResult
    func submit(_ registry: ToolRegistry) async -> Bool {
        guard !working, isComplete else { return false }
        let draft = makeDraft()
        working = true
        clearResult()
        defer { working = false }
        let failure = editing == nil ? await registry.add(draft) : await registry.update(draft)
        if let failure {
            error = "Couldn't connect: \(failure)"
            canSaveAnyway = true
            return false
        }
        let count = registry.tools(of: draft.server).count
        let tools = count == 1 ? "1 tool" : "\(count) tools"
        if editing == nil {
            reset()
            added = "Added \(draft.server.name) · \(tools)."
        } else {
            added = "Saved · \(tools)."
        }
        return true
    }

    /// Saves without a working connection.
    func saveAnyway(_ registry: ToolRegistry) async {
        guard isComplete else { return }
        let draft = makeDraft()
        if editing == nil {
            registry.addWithoutTesting(draft)
            reset()
            added = "Saved \(draft.server.name). It'll connect when it can."
        } else {
            _ = await registry.update(draft, test: false)
            clearResult()
            added = "Saved. It'll connect when it can."
        }
    }

    func reset() {
        name = ""; url = ""; headerName = ""; headerValue = ""
        commandLine = ""; envText = ""
        specURL = ""; specText = ""; baseURL = ""; authHeader = ""; authValue = ""; auth = .none
        clearResult()
    }

    func clearResult() {
        error = nil
        canSaveAnyway = false
        added = nil
    }
}

/// The add form, plus the one server being edited. Survives the Settings window closing.
@MainActor
@Observable
final class ToolForms {
    static let shared = ToolForms()
    var add = ToolFormModel()
    var edit: ToolFormModel?
}

private struct ToolForm: View {
    @Bindable var model: ToolFormModel
    let registry: ToolRegistry
    @Environment(\.accent) private var accent

    private var isEditing: Bool { model.editing != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !isEditing { pills(NewToolKind.allCases, selection: $model.kind) }

            field("Name", placeholder: namePlaceholder, text: $model.name)

            switch model.kind {
            case .url:
                field("Server URL", placeholder: "https://example.com/mcp", text: $model.url, mono: true)
                HStack(alignment: .top, spacing: 8) {
                    field("Header (optional)", placeholder: "Authorization", text: $model.headerName, mono: true)
                        .frame(width: 180)
                    field("Value", placeholder: "Bearer …", text: $model.headerValue, mono: true, secure: true)
                }
            case .command:
                field("Command", placeholder: "npx -y @modelcontextprotocol/server-everything", text: $model.commandLine, mono: true)
                VStack(alignment: .leading, spacing: 5) {
                    caption("Environment (optional, one KEY=value per line)")
                    editor($model.envText, placeholder: "API_KEY=…", height: 64)
                    Toggle(isOn: $model.envSecret) {
                        Text("Keep these values in the Keychain")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .toggleStyle(.checkbox)
                    .tint(accent)
                }
            case .openAPI:
                pills(SpecSource.allCases, selection: $model.specSource, small: true)
                if model.specSource == .url {
                    field("Spec URL (JSON)", placeholder: "https://api.example.com/openapi.json", text: $model.specURL, mono: true)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        caption("Spec (JSON; convert YAML first)")
                        editor($model.specText, placeholder: "{ \"openapi\": \"3.1.0\", … }", height: 120)
                    }
                }
                field("Base URL (optional)", placeholder: "Uses the spec's first server", text: $model.baseURL, mono: true)
                VStack(alignment: .leading, spacing: 5) {
                    caption("Auth")
                    pills(AuthChoice.allCases, selection: $model.auth, small: true)
                }
                switch model.auth {
                case .none: EmptyView()
                case .header:
                    HStack(alignment: .top, spacing: 8) {
                        field("Header", placeholder: "X-API-Key", text: $model.authHeader, mono: true).frame(width: 180)
                        field("Key", placeholder: "Your API key", text: $model.authValue, mono: true, secure: true)
                    }
                case .bearer:
                    field("Token", placeholder: "Your token", text: $model.authValue, mono: true, secure: true)
                }
            }

            if let error = model.error {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                Button(model.working ? "Testing…" : isEditing ? "Save changes" : "Add") { submit() }
                    .buttonStyle(WhitePillButtonStyle(height: 30, fontSize: 13, horizontalPadding: 18))
                    .disabled(model.working || !model.isComplete)
                    .opacity(model.isComplete ? 1 : 0.5)
                if model.canSaveAnyway, !model.working {
                    Button("Save anyway") { Task { await model.saveAnyway(registry); if isEditing, model.error == nil { close() } } }
                        .buttonStyle(DarkCapsuleButtonStyle(height: 30, fontSize: 12.5, horizontalPadding: 14, foreground: Theme.textSecondary, fill: Color.white.opacity(0.08)))
                }
                if isEditing {
                    Button("Cancel") { close() }
                        .buttonStyle(DarkCapsuleButtonStyle(height: 30, fontSize: 12.5, horizontalPadding: 14, foreground: Theme.textSecondary, fill: Color.white.opacity(0.08)))
                }
                if let added = model.added {
                    Text(added)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.cursorGreen)
                }
                Spacer()
                if !isEditing {
                    Text(kindHint)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.38))
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .onChange(of: model.kind) { model.clearResult() }
    }

    private func submit() {
        Task {
            let done = await model.submit(registry)
            if done, isEditing { close() }
        }
    }

    private func close() {
        withAnimation(.easeInOut(duration: 0.2)) { ToolForms.shared.edit = nil }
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
            .onSubmit { if model.isComplete { submit() } }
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
        switch model.kind {
        case .url: "Brave Search"
        case .command: "Filesystem"
        case .openAPI: "Docs API"
        }
    }

    private var kindHint: String {
        switch model.kind {
        case .url: "Streamable HTTP MCP servers."
        case .command: "Runs through your login shell's PATH (npx, uvx, node…)."
        case .openAPI: "Each operation becomes a tool; GET ones count as read-only."
        }
    }
}
