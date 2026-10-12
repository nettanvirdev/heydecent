import AppKit
import SwiftUI

/// Settings → Models & Keys: which brain, voice and ears HeyDecent uses, and the API keys
/// for the cloud ones. Keys go straight into the Keychain; nothing passes through a server.
struct ModelsPage: View {
    @Bindable private var settings = ProviderSettings.shared
    private var keys: KeyStore { KeyStore.shared }

    var body: some View {
        PageHeader(title: "Models & Keys", subtitle: "The brain, voice and ears behind \(Brand.name).")

        if settings.usesMock(settings.brain.info.id) {
            DemoBanner(text: settings.forceMock
                       ? "Demo responses are on. Replies are simulated, nothing is sent anywhere."
                       : "Demo mode. Replies are simulated until you add your \(settings.brain.info.name) key below.")
                .padding(.top, 4)
        }

        // Brain
        SectionLabel(text: "Brain").padding(.top, 8)
        if ProviderCatalog.brains.count > 1 {
            ProviderPicker(options: ProviderCatalog.brains.map(\.info), selection: $settings.brainID)
        }
        LazyVGrid(columns: Self.columns(2), spacing: 10) {
            ForEach(settings.brain.models) { model in
                let selected = settings.brainModel.id == model.id
                Button { settings.brainModels[settings.brain.info.id] = model.id } label: {
                    ModelTile(title: model.name, detail: model.detail, badge: model.speed.label, badgeColor: model.speed.color, selected: selected)
                }
                .buttonStyle(.plain)
            }
        }
        Footnote(text: settings.brainID == .anthropic
                 ? "Faster models answer sooner. For talking, Haiku keeps the wait around a second."
                 : "Faster models answer sooner, which matters most when you're talking.")

        // Voice
        SectionLabel(text: "Voice").padding(.top, 8)
        if ProviderCatalog.voices.count > 1 {
            ProviderPicker(options: ProviderCatalog.voices.map(\.info), selection: $settings.voiceID)
        }
        let voiceProvider = ProviderCatalog.voice(settings.voiceID) ?? ProviderCatalog.voices[0]
        if voiceProvider.models.count > 1 {
            LazyVGrid(columns: Self.columns(3), spacing: 10) {
                ForEach(voiceProvider.models) { model in
                    let selected = settings.voiceModel(for: voiceProvider).id == model.id
                    Button { settings.voiceModels[voiceProvider.info.id] = model.id } label: {
                        ModelTile(title: model.name, detail: model.detail, badge: nil, badgeColor: .clear, selected: selected)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        if voiceProvider.info.needsKey, !keys.hasKey(voiceProvider.info.id), !settings.forceMock {
            Footnote(text: "No \(voiceProvider.info.name) key yet, so replies show as text for now. Add one below.")
        } else {
            Footnote(text: "Pick the voice itself in Settings → Voice.")
        }

        // Ears
        SectionLabel(text: "Listening").padding(.top, 8)
        if ProviderCatalog.ears.count > 1 {
            ProviderPicker(options: ProviderCatalog.ears.map(\.info), selection: $settings.earsID)
        }
        SettingsGroup {
            let picked = ProviderCatalog.ears(settings.earsID) ?? ProviderCatalog.ears[0]
            SettingsRow(title: picked.info.name, subtitle: picked.info.blurb) {
                Text(picked.info.needsKey ? "Cloud" : "On device")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(picked.info.needsKey ? Theme.cursorBlue : Theme.cursorGreen)
            }
        }
        if let picked = ProviderCatalog.ears(settings.earsID), picked.info.needsKey, !keys.hasKey(picked.info.id), !settings.forceMock {
            Footnote(text: "No \(picked.info.name) key yet, so \(Brand.name) listens on device for now. Add one below.")
        }

        // Keys
        SectionLabel(text: "API keys").padding(.top, 8)
        SettingsGroup {
            ForEach(ProviderCatalog.keyed, id: \.id) { info in
                KeyRow(info: info)
            }
        }
        Footnote(text: "Keys are saved in your Mac's Keychain and only ever sent to that provider. There's no \(Brand.name) server in between.")

        // Advanced
        SectionLabel(text: "Advanced").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Demo responses", subtitle: "Answer with simulated replies instead of calling the APIs, even when keys are saved.") {
                Toggle("", isOn: $settings.forceMock).toggleStyle(CandyToggleStyle())
            }
            LatencyRow()
        }
    }

    private static func columns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: count)
    }
}

// MARK: - Pieces


private struct DemoBanner: View {
    let text: String
    @Environment(\.accent) private var accent
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(accent)
            Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(accent.opacity(0.12)))
    }
}

private struct ProviderPicker: View {
    let options: [ProviderInfo]
    @Binding var selection: ProviderID

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.id) { info in
                let selected = info.id == selection
                Button { selection = info.id } label: {
                    Text(info.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Theme.textSecondary)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background {
                            if selected { CandyCapsule(outerRing: false) } else { Capsule().fill(Color(hex: 0x333335)) }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(GroupBackground(cornerRadius: 12))
        .fixedSize()
    }
}

private struct ModelTile: View {
    let title: String
    let detail: String
    let badge: String?
    let badgeColor: Color
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Capsule().fill(badgeColor.opacity(0.14)))
                        .fixedSize()
                }
            }
            .padding(.trailing, 12) // room for the check badge
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary.opacity(1.3))
                .lineLimit(2, reservesSpace: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SelectionTileBackground(selected: selected, cornerRadius: 12))
        .overlay(alignment: .topTrailing) {
            if selected { CheckBadge(size: 18).padding(7) }
        }
        .contentShape(Rectangle())
    }
}

private struct KeyRow: View {
    let info: ProviderInfo
    // Kept in FormDrafts so a half-pasted key survives the window closing.
    private var draft: String {
        get { FormDrafts.shared.text["key.\(info.id.rawValue)"] ?? "" }
        nonmutating set { FormDrafts.shared.text["key.\(info.id.rawValue)"] = newValue }
    }
    private var editing: Bool {
        get { FormDrafts.shared.flags["key.\(info.id.rawValue)"] ?? false }
        nonmutating set { FormDrafts.shared.flags["key.\(info.id.rawValue)"] = newValue }
    }
    @State private var checking = false
    @State private var error: String?
    /// One-off confirmation after a save ("HeyDecent now speaks with ElevenLabs.").
    @State private var note: String?
    @FocusState private var fieldFocused: Bool
    private var keys: KeyStore { KeyStore.shared }
    private var settings: ProviderSettings { ProviderSettings.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    status
                }
                .layoutPriority(-1)
                Spacer(minLength: 8)
                if keys.hasKey(info.id), !editing {
                    HStack(spacing: 6) {
                        Button(checking ? "Checking…" : "Test") { Task { await check() } }
                            .disabled(checking)
                        Button("Replace") { startEditing() }
                        Button("Remove") { remove() }
                    }
                    .buttonStyle(WhitePillButtonStyle(height: 26, fontSize: 12.5, horizontalPadding: 11))
                    .fixedSize()
                } else if !editing {
                    HStack(spacing: 14) {
                        if let url = info.keyURL {
                            Button { NSWorkspace.shared.open(url) } label: {
                                HStack(spacing: 4) { Text("Get a key"); LinkArrow() }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                        }
                        Button("Add key") { startEditing() }
                            .buttonStyle(CandyButtonStyle(height: 28, fontSize: 13, horizontalPadding: 14))
                    }
                    .fixedSize()
                }
            }
            if editing {
                HStack(spacing: 8) {
                    // Always a SecureField: the key is never drawn in plain text.
                    SecureField("", text: FormDrafts.shared.binding("key.\(info.id.rawValue)"), prompt: Text(info.keyPlaceholder).foregroundStyle(Theme.textSecondary))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                        .focused($fieldFocused)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(InsetFieldBackground(focused: fieldFocused))
                        .onSubmit { Task { await save() } }
                        .disabled(checking)
                    Button("Cancel") { stopEditing() }
                        .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 11))
                        .fixedSize()
                    Button(checking ? "Checking…" : "Save") { Task { await save() } }
                        .buttonStyle(CandyButtonStyle(height: 28, fontSize: 13, horizontalPadding: 14))
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || checking)
                        .fixedSize()
                }
            }
            if let error {
                Text(error)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let note {
                Text(note)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 56)
        .onAppear { keys.loadHints() }
    }

    @ViewBuilder
    private var status: some View {
        if keys.hasKey(info.id) {
            let hint = keys.hints[info.id].map { "••••\($0)" } ?? "Saved"
            switch keys.checks[info.id] {
            case .valid?:
                label("checkmark.circle.fill", "\(hint) · Works", Theme.cursorGreen)
            case .validRestricted(let note)?:
                label("checkmark.circle.fill", "\(hint) · Works (\(note))", Theme.cursorGreen)
            case .invalid(let msg)?:
                label("xmark.octagon.fill", "\(hint) · \(msg)", Theme.destructive)
            case .unreachable(let msg)?:
                label("wifi.exclamationmark", "\(hint) · Couldn't check: \(msg)", Theme.textSecondary)
            case nil:
                label("lock.fill", "\(hint) · Saved in Keychain", Theme.textSecondary)
            }
        } else {
            Text(missingText)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary.opacity(1.3))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var missingText: String {
        switch info.role {
        case .brain: "Not set. Using demo replies."
        case .voice: "Not set. Replies show as text."
        case .ears: "Not set. Listening on device."
        }
    }

    private func label(_ icon: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10.5, weight: .semibold))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(color)
        .help(text)
    }

    private func startEditing() {
        draft = ""
        error = nil
        note = nil
        editing = true
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func stopEditing() {
        editing = false
        draft = ""
        error = nil
    }

    private func save() async {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !checking else { return }
        error = nil
        note = nil
        checking = true
        defer { checking = false }
        let result = await validate(key)
        if case .invalid(let msg) = result {
            error = msg
            return
        }
        let speakingBefore = settings.voice.info.id
        do {
            try keys.save(key, for: info.id)
            keys.checks[info.id] = result
            draft = ""
            editing = false
        } catch {
            self.error = error.localizedDescription
            return
        }
        // A new voice key is a clear "use this voice": switch to it if another voice was picked,
        // and say so when the voice that actually speaks changes.
        if info.role == .voice {
            if settings.voiceID != info.id { settings.voiceID = info.id }
            if settings.voice.info.id != speakingBefore {
                note = "\(Brand.name) now speaks with \(info.name)."
            }
        }
    }

    private func check() async {
        guard let key = keys.key(for: info.id) else { return }
        note = nil
        checking = true
        keys.checks[info.id] = await validate(key)
        checking = false
    }

    private func remove() {
        note = nil
        error = nil
        do { try keys.remove(info.id) } catch { self.error = error.localizedDescription }
    }

    private func validate(_ key: String) async -> KeyCheck {
        if let brain = ProviderCatalog.brain(info.id) { return await brain.validate(key: key) }
        if let voice = ProviderCatalog.voice(info.id) { return await voice.validate(key: key) }
        if info.id == .groq { return await GroqWhisperProvider.validate(key: key) }
        return .valid
    }
}

private struct LatencyRow: View {
    @State private var running = false
    @State private var report: LatencyReport?

    var body: some View {
        SettingsRow(title: "Test latency", subtitle: subtitle) {
            Button(running ? "Testing…" : "Run test") {
                running = true
                Task {
                    report = await LatencyProbe.run()
                    running = false
                }
            }
            .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 13, horizontalPadding: 14))
            .disabled(running)
        }
    }

    private var subtitle: String {
        guard let r = report else { return "Times one short question to the brain and one sentence of voice." }
        if let e = r.error { return e }
        var parts: [String] = []
        if let b = r.brainFirstWord { parts.append("First word \(Int(b * 1000)) ms") }
        if let v = r.voiceFirstAudio { parts.append("first sound \(Int(v * 1000)) ms") }
        if r.mocked { parts.append("(demo)") }
        return parts.joined(separator: " · ")
    }
}

extension LLMModel.Speed {
    var label: String {
        switch self {
        case .fastest: "FASTEST"
        case .fast: "FAST"
        case .balanced: "BALANCED"
        case .slow: "SLOWER"
        }
    }

    var color: Color {
        switch self {
        case .fastest, .fast: Theme.cursorGreen
        case .balanced: Theme.cursorBlue
        case .slow: Color(hex: 0xF5A04B)
        }
    }
}
