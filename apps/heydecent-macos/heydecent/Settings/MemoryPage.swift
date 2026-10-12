import AppKit
import SwiftUI

/// Settings → Memory: the conversation's working memory and the three memory notes.
struct MemoryPage: View {
    private var app: AppState { AppState.shared }
    private var store: SessionStore { SessionStore.shared }
    @State private var percent = Compactor.thresholdPercent
    @State private var file: MemoryFile = .user
    @State private var text = ""
    @State private var saveTask: Task<Void, Never>?
    @State private var compacting = false
    @Environment(\.accent) private var accent

    var body: some View {
        PageHeader(title: "Memory", subtitle: "What \(Brand.name) remembers, and how long conversations stay fast.")

        SectionLabel(text: "Conversation").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Working memory", subtitle: workingMemorySubtitle) {
                MemoryMeter(session: store.main)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Compact at")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Smaller keeps answers fast; bigger keeps more word for word.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textTertiary.opacity(1.3))
                    }
                    Spacer()
                    Text("\(Int(percent))% · \(MemoryMeter.short(Int(Double(Compactor.contextWindow) * percent / 100))) tokens")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                Slider(value: $percent, in: Compactor.percentRange, step: 1)
                    .tint(accent)
                    .onChange(of: percent) { Compactor.thresholdPercent = percent }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            SettingsRow(title: "Compact now", subtitle: "Summarize everything except the last exchange.") {
                HStack(spacing: 8) {
                    Button(compacting ? "Compacting…" : "Compact") {
                        compacting = true
                        Task {
                            await Compactor.compactMain(keep: 2)
                            compacting = false
                        }
                    }
                    .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 14))
                    .disabled(compacting || store.main.live.count <= 2)
                    Button {
                        app.modal = .confirmClearHistory
                    } label: {
                        Label("Clear history", systemImage: "trash")
                    }
                    .buttonStyle(DarkCapsuleButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 12, foreground: Theme.cursorRed, fill: Color.white.opacity(0.08)))
                    .disabled(store.main.entries.isEmpty)
                }
            }
        }
        Footnote(text: "When the conversation passes this size, older messages are folded into a summary that keeps facts, decisions and open threads. The last few exchanges always stay word for word.")

        SectionLabel(text: "Notes").padding(.top, 8)
        HStack(spacing: 6) {
            ForEach(MemoryFile.allCases) { f in
                let selected = file == f
                Button { switchTo(f) } label: {
                    Text(f.rawValue)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(selected ? Color.black : Theme.textSecondary)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background { if selected { CandyCapsule(outerRing: false) } else { Capsule().fill(Color.white.opacity(0.08)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button("Show in Finder") { file.revealInFinder() }
                .buttonStyle(DarkCapsuleButtonStyle(height: 26, fontSize: 12, horizontalPadding: 12, foreground: Theme.textSecondary, fill: Color.white.opacity(0.08)))
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(file.blurb)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.88))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 230)
                .background(InsetFieldBackground(cornerRadius: 12))
                .onChange(of: text) { scheduleSave() }
        }
        .padding(14)
        .background(GroupBackground())
        .onAppear { text = file.read() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
        Footnote(text: "\(Brand.name) reads these in every conversation and adds to them when you ask it to remember something. Edits save automatically.")
    }

    private var workingMemorySubtitle: String {
        let live = store.main.live.count, done = store.main.compactions
        let messages = live == 1 ? "1 message" : "\(live) messages"
        let compactions = done == 0 ? "no compactions yet" : done == 1 ? "1 compaction so far" : "\(done) compactions so far"
        return "\(messages) word for word, \(compactions)."
    }

    private func switchTo(_ f: MemoryFile) {
        flush()
        file = f
        text = f.read()
    }

    private func reload() {
        guard saveTask == nil else { return }
        let fresh = file.read()
        if fresh != text { text = fresh }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let target = file, value = text
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            if target.read() != value { target.write(value) }
            saveTask = nil
        }
    }

    private func flush() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        if file.read() != text { file.write(text) }
    }
}
