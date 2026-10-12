import SwiftUI

// Pieces of the agent work UI: sidebar rows, status glyphs, tool calls in the transcript and
// the Markdown report.

/// The icon and color for an agent run's status.
enum RunStatusGlyph {
    static func symbol(_ status: RunStatus) -> String {
        switch status {
        case .running: "sparkle.magnifyingglass"
        case .done: "checkmark"
        case .failed: "exclamationmark"
        case .stopped: "stop.fill"
        case .idle: "circle"
        }
    }

    static func color(_ status: RunStatus) -> Color {
        switch status {
        case .running: Accent.teal
        case .done: Accent.mint
        case .failed: Accent.peach
        case .stopped, .idle: Color.white.opacity(0.5)
        }
    }
}

/// A spinning arc while running, a mark when it's over, and a dot when there's something new.
struct RunStatusIcon: View {
    let status: RunStatus
    var unread = false

    var body: some View {
        ZStack {
            if status == .running {
                TimelineView(.animation) { context in
                    let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
                    Circle()
                        .trim(from: 0, to: 0.7)
                        .stroke(Accent.teal, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(angle))
                        .frame(width: 13, height: 13)
                }
            } else {
                Image(systemName: RunStatusGlyph.symbol(status))
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(RunStatusGlyph.color(status))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(RunStatusGlyph.color(status).opacity(0.16)))
            }
        }
        .frame(width: 18, height: 18)
        .overlay(alignment: .topTrailing) {
            if unread, status != .running {
                Circle().fill(Accent.blue).frame(width: 7, height: 7).offset(x: 2, y: -2)
            }
        }
    }
}

/// An agent session in the chat sidebar. Hover shows a trash button.
struct AgentSessionRow: View {
    let session: ChatSession
    let selected: Bool
    private var app: AppState { AppState.shared }
    @State private var hovering = false

    private var running: Bool { AgentRunner.shared.isRunning(session.id) }

    var body: some View {
        Button { app.openSession(session.id) } label: {
            HStack(spacing: 10) {
                RunStatusIcon(status: running ? .running : session.status, unread: session.unread)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.title)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.white : Color.white.opacity(0.75))
                        .lineLimit(1)
                    Group {
                        if running {
                            Text("Working…")
                        } else {
                            Text(min(session.finishedAt ?? session.updated, Date()), format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                if hovering {
                    Button(action: delete) {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(cornerRadius: 12, opacity: 0.08)
                    .help("Delete")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.1 : hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private func delete() {
        if running { app.modal = .confirmDeleteSession(session.id) } else { app.deleteSession(session.id) }
    }
}

/// A tool call in the transcript: wrench, tool name, one-line input; click to see what it returned.
struct ToolCallRow: View {
    let entry: ChatEntry
    @State private var expanded = false

    private var name: String {
        (entry.tool ?? "tool").replacingOccurrences(of: "__", with: " · ").replacingOccurrences(of: "_", with: " ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Accent.teal)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Accent.teal.opacity(0.12)))
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 7) {
                        Text(name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.78))
                            .lineLimit(1)
                            .layoutPriority(1)
                        Text(entry.text)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        status
                    }
                    .frame(height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(entry.detail == nil)
                if expanded, let detail = entry.detail {
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(entry.isError == true ? 0.7 : 0.6))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if entry.detail == nil {
            ProgressView().controlSize(.mini).tint(.white)
        } else if entry.isError == true {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Accent.peach)
        } else {
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.35))
        }
    }
}

/// Renders a Markdown report: headings, bullets and numbered lists, code blocks, tables (as
/// monospaced rows) and inline styles/links.
struct MarkdownText: View {
    let text: String

    enum Block: Equatable {
        case heading(level: Int, text: String)
        case bullet(marker: String, text: String, indent: Int)
        case paragraph(String)
        case code(String)
        case rule
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .tint(Accent.blue)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Self.inline(text)
                .font(.system(size: level <= 1 ? 17 : level == 2 ? 15 : 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.top, 4)
        case .bullet(let marker, let text, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(marker)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.45))
                Self.inline(text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.white.opacity(0.88))
            }
            .padding(.leading, CGFloat(indent) * 14)
        case .paragraph(let text):
            Self.inline(text)
                .font(.system(size: 13.5))
                .foregroundStyle(Color.white.opacity(0.9))
        case .code(let text):
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
        case .rule:
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1).padding(.vertical, 4)
        }
    }

    private static func inline(_ s: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: s, options: options) { return Text(attributed) }
        return Text(s)
    }

    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var table: [String] = []

        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        func flushTable() {
            if !table.isEmpty { blocks.append(.code(table.joined(separator: "\n"))) }
            table = []
        }

        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let open = code {
                    blocks.append(.code(open.joined(separator: "\n")))
                    code = nil
                } else {
                    flushParagraph(); flushTable()
                    code = []
                }
                continue
            }
            if code != nil { code?.append(raw); continue }
            if line.hasPrefix("|") {
                flushParagraph()
                // Skip the |---|---| separator row.
                if line.allSatisfy({ "|-: ".contains($0) }) { continue }
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "") }
                table.append(cells.joined(separator: "  ·  "))
                continue
            }
            flushTable()
            if line.isEmpty { flushParagraph(); continue }
            if line == "---" || line == "***" || line == "___" { flushParagraph(); blocks.append(.rule); continue }
            if let match = line.firstMatch(of: #/^(#{1,6})\s+(.*)$/#) {
                flushParagraph()
                blocks.append(.heading(level: match.1.count, text: String(match.2)))
                continue
            }
            let indent = (raw.prefix { $0 == " " }.count) / 2
            if let match = line.firstMatch(of: #/^[-*•+]\s+(.*)$/#) {
                flushParagraph()
                blocks.append(.bullet(marker: "•", text: String(match.1), indent: min(indent, 3)))
                continue
            }
            if let match = line.firstMatch(of: #/^(\d+)[.)]\s+(.*)$/#) {
                flushParagraph()
                blocks.append(.bullet(marker: "\(match.1).", text: String(match.2), indent: min(indent, 3)))
                continue
            }
            paragraph.append(line)
        }
        if let open = code { blocks.append(.code(open.joined(separator: "\n"))) }
        flushParagraph()
        flushTable()
        return blocks
    }
}
