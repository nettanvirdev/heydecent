import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Skills: the skills Decent can use, importing a .zip or .skill, and adding skills folders.
struct SkillsPage: View {
    var library = SkillLibrary.shared
    @State private var note: (text: String, isError: Bool)?
    @State private var importing = false
    @Environment(\.accent) private var accent

    var body: some View {
        PageHeader(title: "Skills", subtitle: "Teach \(Brand.name) how to do things your way. It reads a skill whenever a request matches it.")

        SectionLabel(text: "Your skills").padding(.top, 8)
        if library.skills.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(accent)
                Text("No skills yet")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Import a skill file or add a folder of skills below.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary.opacity(1.3))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .background(GroupBackground())
        } else {
            SettingsGroup {
                ForEach(library.skills) { skill in
                    SkillRow(skill: skill, library: library)
                }
            }
        }

        SectionLabel(text: "Add skills").padding(.top, 8)
        SettingsGroup {
            SettingsRow(title: "Import a skill", subtitle: "A .zip or .skill file with a SKILL.md inside. It's copied into \(Brand.name).") {
                Button(importing ? "Importing…" : "Choose file…") { chooseArchive() }
                    .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 14))
                    .disabled(importing)
            }
            SettingsRow(title: "Add a skills folder", subtitle: "A skill folder, or a folder full of them. Changes there show up here.") {
                Button("Choose folder…") { chooseFolder() }
                    .buttonStyle(DarkCapsuleButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 14, foreground: Theme.textPrimary, fill: Color.white.opacity(0.1)))
            }
            if let suggested = SkillLibrary.suggestedFolder, !library.folders.contains(suggested) {
                SettingsRow(title: "Use ~/.claude/skills", subtitle: "Found skills you use with Claude. Add them here too.") {
                    Button("Add") { show(library.addFolder(suggested), success: "Added ~/.claude/skills.") }
                        .buttonStyle(DarkCapsuleButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 14, foreground: Theme.textPrimary, fill: Color.white.opacity(0.1)))
                }
            }
        }

        if let note {
            Text(note.text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(note.isError ? Theme.cursorRed : accent)
                .padding(.leading, 4)
                .transition(.opacity)
        }

        if !library.folders.isEmpty {
            SectionLabel(text: "Folders").padding(.top, 8)
            SettingsGroup {
                ForEach(library.folders, id: \.self) { folder in
                    SettingsRow(title: folder.lastPathComponent, subtitle: (folder.path as NSString).abbreviatingWithTildeInPath) {
                        HStack(spacing: 6) {
                            SkillIconButton(symbol: "folder", help: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                            SkillIconButton(symbol: "xmark", help: "Stop using this folder (its files stay)") { library.removeFolder(folder) }
                        }
                    }
                }
            }
        }

        Footnote(text: "A skill is a folder with a SKILL.md: a name and a one-line description at the top, then instructions and any reference files. \(Brand.name) and your agents see every skill's name and description, and read the rest only when it's needed, so answers stay fast. Scripts inside skills aren't run.")
            .onAppear { library.reload() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in library.reload() }
    }

    private func show(_ error: String?, success: String) {
        withAnimation(.easeOut(duration: 0.2)) { note = error.map { ($0, true) } ?? (success, false) }
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip] + [UTType(filenameExtension: "skill")].compactMap { $0 }
        panel.allowsMultipleSelection = true
        panel.message = "Choose skill files (.zip or .skill)"
        guard panel.runAboveHeyDecent() == .OK, !panel.urls.isEmpty else { return }
        importing = true
        Task {
            var errors: [String] = []
            for url in panel.urls {
                if let error = await library.importArchive(url) { errors.append(error) }
            }
            importing = false
            let count = panel.urls.count - errors.count
            show(errors.isEmpty ? nil : errors.joined(separator: " "),
                 success: count == 1 ? "Imported \(panel.urls[0].deletingPathExtension().lastPathComponent)." : "Imported \(count) skills.")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a skill folder, or a folder of skills"
        guard panel.runAboveHeyDecent() == .OK, let url = panel.url else { return }
        show(library.addFolder(url), success: "Added \(url.lastPathComponent).")
    }
}

private struct SkillRow: View {
    let skill: Skill
    let library: SkillLibrary
    @State private var hovering = false
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "doc.text.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(skill.enabled ? accent : Color.white.opacity(0.35))
                .frame(width: 30, height: 30)
                .background(Circle().fill((skill.enabled ? accent : Color.white).opacity(0.12)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(skill.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(skill.enabled ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                    Text(skill.imported ? "Imported" : skill.folder.deletingLastPathComponent().lastPathComponent)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                        .lineLimit(1)
                }
                Text(skill.description.isEmpty ? "No description" : skill.description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary.opacity(1.3))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if hovering {
                SkillIconButton(symbol: "folder", help: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([skill.skillFile]) }
                if skill.imported {
                    SkillIconButton(symbol: "trash", help: "Remove (moves it to the Trash)") { Task { await library.remove(skill) } }
                }
            }
            Toggle("", isOn: Binding(get: { skill.enabled }, set: { library.setEnabled(skill, $0) }))
                .toggleStyle(CandyToggleStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// A small round icon button for rows.
private struct SkillIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.6))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
