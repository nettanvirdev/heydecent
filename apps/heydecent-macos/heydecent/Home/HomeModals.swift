import SwiftUI

struct HomeModalView: View {
    let modal: HomeModal
    private var app: AppState { AppState.shared }

    var body: some View {
        Group {
            switch modal {
            case .upgrade: UpgradeModal()
            case .newBuddy: NewBuddyModal()
            case .editCharacter(let id): EditCharacterModal(agentID: id)
            case .customConnector: CustomConnectorModal()
            case .whatsNew: WhatsNewModal()
            case .feedback(let isBug): FeedbackModal(isBug: isBug)
            case .confirmLogout:
                ConfirmModal(title: "Log out?", message: "You'll go back to the welcome screen. Your \(Brand.agents) stay on this Mac.", confirm: "Log out", destructive: false) {
                    app.logOut()
                }
            case .confirmDelete:
                ConfirmModal(title: "Delete your account?", message: "This permanently erases your account and all its data. This is a demo, so nothing is actually deleted.", confirm: "Delete account", destructive: true) {
                    app.modal = nil
                    CursorModel.shared.say("demo mode: nothing was deleted (ˆ▽ˆ)", hold: 2.5)
                }
            case .confirmClearHistory:
                ConfirmModal(title: "Clear the conversation?", message: "\(Brand.name) forgets everything you've talked about, including the compacted summary. Your memory notes (USER.md, DECENT.md, MEMORY.md) are kept.", confirm: "Clear history", destructive: true) {
                    SessionStore.shared.clearMain()
                    app.modal = nil
                }
            case .newAgentTask:
                NewAgentTaskModal()
            case .confirmDeleteSession(let id):
                ConfirmModal(title: "Delete this agent task?", message: "It's still working. Deleting stops it and removes its conversation and report.", confirm: "Delete", destructive: true) {
                    app.deleteSession(id)
                    app.modal = nil
                }
            case .comingSoon(let what):
                ConfirmModal(title: what, message: "This opens in your browser in the full version.", confirm: "OK", destructive: false, showsCancel: false) {
                    app.modal = nil
                }
            }
        }
        .padding(24)
        .background(
            NotchSurface(accent: accent, reach: 1.4, anchor: 0.4, intensity: 0.45, hotspot: false)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.6), radius: 30, y: 12)
        )
        .environment(\.accent, accent)
    }

    /// Each dialog gets a color, like the notch cards.
    private var accent: Color {
        switch modal {
        case .whatsNew, .newBuddy, .editCharacter: Accent.lavender
        case .upgrade: Accent.amber
        case .feedback: Accent.blue
        case .confirmDelete, .confirmDeleteSession: Accent.peach
        case .newAgentTask: Accent.teal
        default: Accent.blue
        }
    }
}

private struct ModalHeader: View {
    let title: String
    var subtitle: String?
    private var app: AppState { AppState.shared }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                if let subtitle {
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.58))
                }
            }
            Spacer()
            IconButton(systemName: "xmark", size: 12, frame: 26) { app.modal = nil }
        }
    }
}

private struct UpgradeModal: View {
    @State private var yearly = true
    @State private var chosen: String?
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ModalHeader(title: "Upgrade \(Brand.name)", subtitle: "More talks, more \(Brand.agents), longer tasks.")
            Picker("", selection: $yearly) {
                Text("Monthly").tag(false)
                Text("Yearly · save 20%").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)

            HStack(spacing: 12) {
                plan(name: "Free", price: "$0", detail: ["25 talks / month", "25 agent messages", "3 \(Brand.agents)"], current: true)
                plan(name: "Plus", price: yearly ? "$12" : "$15", detail: ["500 talks / month", "500 agent messages", "Unlimited \(Brand.agents)", "Routines"], current: false)
                plan(name: "Pro", price: yearly ? "$29" : "$36", detail: ["Unlimited talks", "Unlimited agent messages", "Computer use", "Priority models"], current: false)
            }
            if let chosen {
                Text("Checkout for \(chosen) isn't connected in this demo.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: 560)
    }

    private func plan(name: String, price: String, detail: [String], current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.textPrimary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(price).font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.textPrimary)
                Text("/mo").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(detail, id: \.self) { line in
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.cursorBlue)
                        Text(line).font(.system(size: 12)).foregroundStyle(Color(hex: 0xC9C9CE))
                    }
                }
            }
            Spacer(minLength: 6)
            if current {
                Text("Current plan")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
            } else {
                Button("Choose \(name)") { chosen = name }
                    .buttonStyle(CandyButtonStyle(height: 32, fontSize: 13.5, fullWidth: true))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        .background(SelectionTileBackground(selected: name == "Plus"))
    }
}

private struct NewBuddyModal: View {
    @State private var name = ""
    @State private var job = ""
    @State private var palette: CloudPalette = .blue
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ModalHeader(title: "New \(Brand.agent)", subtitle: "Give it a name and a job. It starts working right away.")
            HStack(spacing: 16) {
                CloudMascot(palette: palette, width: 90, bob: true)
                VStack(alignment: .leading, spacing: 8) {
                    field("Name", text: $name, prompt: "e.g. Inbox Zero")
                    HStack(spacing: 8) {
                        ForEach(CloudPalette.allCases) { p in
                            Button { palette = p } label: {
                                Circle().fill(p.body).frame(width: 22, height: 22)
                                    .overlay(Circle().strokeBorder(Color.white, lineWidth: palette == p ? 2 : 0))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            field("What should it do?", text: $job, prompt: "e.g. Every morning, summarize my unread email")
            HStack {
                Spacer()
                Button("Cancel") { app.modal = nil }
                    .buttonStyle(DarkCapsuleButtonStyle(height: 32))
                Button("Create \(Brand.agent)") { create() }
                    .buttonStyle(CandyButtonStyle(height: 32, fontSize: 14))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .frame(width: 440)
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            TextField("", text: text, prompt: Text(prompt).foregroundStyle(Theme.textTertiary))
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
        }
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let id = "custom-\(UUID().uuidString.prefix(6))"
        let task = job.isEmpty ? "Ready when you are." : job
        let agent = Agent(
            id: id, name: trimmed, role: "Helper", summary: task, description: task,
            palette: palette, background: Color(hex: 0xEDE6F7), time: "Now", unread: false, status: .working,
            messages: [ChatMessage(role: .agent, text: "Hi! I'm \(trimmed). \(job.isEmpty ? "Tell me what you need." : "I'll get started on that now.")")],
            latestUpdate: task
        )
        app.agents.append(agent)
        app.modal = nil
        app.selectAgent(id)
    }
}

private struct EditCharacterModal: View {
    let agentID: String
    private var app: AppState { AppState.shared }

    var body: some View {
        let agent = app.agent(agentID)
        VStack(alignment: .leading, spacing: 16) {
            ModalHeader(title: "Edit character", subtitle: agent.map { "Pick a look for \($0.name)." })
            HStack(spacing: 14) {
                ForEach(CloudPalette.allCases) { p in
                    Button {
                        app.updateAgent(agentID) { $0.palette = p }
                    } label: {
                        CloudMascot(palette: p, width: 64, glow: agent?.palette == p)
                            .padding(10)
                            .background(SelectionTileBackground(selected: agent?.palette == p))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Spacer()
                Button("Done") { app.modal = nil }
                    .buttonStyle(CandyButtonStyle(height: 32, fontSize: 14))
            }
        }
        .frame(width: 470)
    }
}

private struct CustomConnectorModal: View {
    @State private var name = ""
    @State private var url = ""
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ModalHeader(title: "Add custom connector", subtitle: "Connect any MCP server your \(Brand.agents) should reach.")
            VStack(alignment: .leading, spacing: 5) {
                Text("Name").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                TextField("", text: $name, prompt: Text("My tools").foregroundStyle(Theme.textTertiary))
                    .textFieldStyle(.plain).font(.system(size: 13.5)).padding(.horizontal, 10).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Server URL").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                TextField("", text: $url, prompt: Text("https://example.com/mcp").foregroundStyle(Theme.textTertiary))
                    .textFieldStyle(.plain).font(.system(size: 13.5)).padding(.horizontal, 10).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
            }
            HStack {
                Spacer()
                Button("Cancel") { app.modal = nil }.buttonStyle(DarkCapsuleButtonStyle(height: 32))
                Button("Add") {
                    app.customConnectors.append(name)
                    app.connectedIntegrations.insert(name)
                    app.modal = nil
                }
                .buttonStyle(CandyButtonStyle(height: 32, fontSize: 14))
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !url.hasPrefix("http"))
            }
        }
        .frame(width: 420)
    }
}

private struct WhatsNewModal: View {
    private var entries: [(String, String, [String])] {
        if Features.buddies {
            return [
                (Brand.version, "Today", ["Quick peek on notch hover", "Circle anything and ask about it", "Voice speed control"]),
                ("0.9.0", "Last week", ["\(Brand.agents) can run routines", "New voices: Marin and Cedar", "Text mode with a double-tap of control"]),
            ]
        }
        return [
            (Brand.version, "Today", ["Bring your own keys: Claude for the brain, ElevenLabs for the voice", "Speech recognition runs on your Mac", "Dictate anywhere with control + fn"]),
            ("0.9.0", "Last week", ["Circle anything and ask about it", "Voice speed control", "Text mode with a double-tap of control"]),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ModalHeader(title: "What's new", subtitle: "The changelog of everything shipping in \(Brand.name).")
            ForEach(entries, id: \.0) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(entry.0).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.textPrimary)
                        Text(entry.1).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(entry.2, id: \.self) { line in
                        HStack(alignment: .top, spacing: 6) {
                            Circle().fill(Theme.cursorBlue).frame(width: 5, height: 5).padding(.top, 6)
                            Text(line).font(.system(size: 13)).foregroundStyle(Color(hex: 0xC9C9CE))
                        }
                    }
                }
            }
        }
        .frame(width: 420)
    }
}

private struct FeedbackModal: View {
    let isBug: Bool
    @State private var text = ""
    @State private var sent = false
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ModalHeader(title: isBug ? "Report a bug" : "Request a feature",
                        subtitle: isBug ? "Sends diagnostics along so we can actually fix it." : "Tell us what would make \(Brand.name) better.")
            if sent {
                Label("Thanks! We read every one of these.", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Theme.cursorGreen)
                HStack { Spacer(); Button("Close") { app.modal = nil }.buttonStyle(CandyButtonStyle(height: 32, fontSize: 14)) }
            } else {
                TextEditor(text: $text)
                    .font(.system(size: 13.5))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 120)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
                HStack {
                    if isBug {
                        Label("Diagnostics attached", systemImage: "paperclip")
                            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("Cancel") { app.modal = nil }.buttonStyle(DarkCapsuleButtonStyle(height: 32))
                    Button("Send") { withAnimation { sent = true } }
                        .buttonStyle(CandyButtonStyle(height: 32, fontSize: 14))
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .frame(width: 420)
    }
}

/// Starts an agent task by hand: what to do, an optional title, and the model.
private struct NewAgentTaskModal: View {
    @State private var title = ""
    @State private var task = ""
    @Bindable private var runner = AgentRunner.shared
    @FocusState private var taskFocused: Bool
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                StepRing(symbol: "sparkle.magnifyingglass", accent: Accent.teal, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    NotchLabel(text: "Agent work")
                    Text("New agent task").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                    Text("It researches in the background and reports back here.")
                        .font(.system(size: 12.5)).foregroundStyle(Color.white.opacity(0.58))
                }
                Spacer()
                IconButton(systemName: "xmark", size: 12, frame: 26) { app.modal = nil }
            }
            TextField("", text: $title, prompt: Text("Title (optional)").foregroundStyle(Color.white.opacity(0.4)))
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
            ZStack(alignment: .topLeading) {
                if task.isEmpty {
                    Text("What should it find out? Include every detail it needs.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.white.opacity(0.4))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $task)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white)
                    .scrollContentBackground(.hidden)
                    .focused($taskFocused)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
            }
            .frame(height: 120)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
            HStack(spacing: 10) {
                Menu {
                    ForEach(runner.models) { model in
                        Button(model.name) { runner.modelID = model.id }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "cpu").font(.system(size: 11, weight: .semibold))
                        Text(runner.models.first { $0.id == runner.modelID }?.name ?? runner.modelID)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .contentShape(Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("The model agents run on")
                Spacer()
                Button("Cancel") { app.modal = nil }
                    .buttonStyle(DarkCapsuleButtonStyle(height: 32))
                Button("Start", action: start)
                    .buttonStyle(NotchPillButtonStyle())
                    .disabled(trimmedTask.isEmpty)
            }
        }
        .frame(width: 460)
        .onAppear { taskFocused = true }
    }

    private var trimmedTask: String { task.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func start() {
        guard !trimmedTask.isEmpty else { return }
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = trimmedTask.split(separator: " ").prefix(6).joined(separator: " ") }
        let id = AgentRunner.shared.start(title: name, task: trimmedTask)
        app.modal = nil
        app.openSession(id)
    }
}

private struct ConfirmModal: View {
    let title: String
    let message: String
    let confirm: String
    let destructive: Bool
    var showsCancel = true
    let action: () -> Void
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
            Text(message).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                if showsCancel {
                    Button("Cancel") { app.modal = nil }.buttonStyle(DarkCapsuleButtonStyle(height: 32))
                }
                if destructive {
                    Button(confirm, action: action)
                        .buttonStyle(DarkCapsuleButtonStyle(height: 32, foreground: .white, fill: Color(hex: 0xB93A32)))
                } else {
                    Button(confirm, action: action).buttonStyle(CandyButtonStyle(height: 32, fontSize: 14))
                }
            }
            .padding(.top, 6)
        }
        .frame(width: 360)
    }
}
