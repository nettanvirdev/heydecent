import AppKit
import SwiftUI

/// Settings → Control: whether Decent may click, type and scroll for the user, and their own rules for it.
struct ControlPage: View {
    @State private var mode = ControlSettings.mode
    @State private var moveMouse = ControlSettings.moveMouse
    @State private var steps = Double(ControlSettings.maxSteps)
    @State private var rules = ControlSettings.instructions
    @State private var trusted = AXIsProcessTrusted()
    @Environment(\.accent) private var accent

    var body: some View {
        PageHeader(title: "Control", subtitle: "Let \(Brand.name) click, type, scroll and drag for you, and show you how as it goes.")

        SectionLabel(text: "Using your Mac").padding(.top, 8)
        HStack(spacing: 10) {
            ForEach(ControlMode.allCases) { option in
                let selected = mode == option
                Button { mode = option } label: {
                    VStack(spacing: 8) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(selected ? accent : Color.white.opacity(0.6))
                            .frame(height: 24)
                        VStack(spacing: 2) {
                            Text(option.title)
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(Theme.textPrimary)
                            Text(option.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textTertiary.opacity(1.3))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .frame(height: 96)
                    .background(SelectionTileBackground(selected: selected, cornerRadius: 14))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: mode) { ControlSettings.mode = mode }

        if mode != .off, !trusted {
            SettingsGroup {
                SettingsRow(title: "Needs Accessibility", subtitle: "\(Brand.name) needs Accessibility access to click and type for you.", titleColor: Theme.cursorRed) {
                    Button("Open Settings") { SystemSettings.open(.accessibility) }
                        .buttonStyle(WhitePillButtonStyle(height: 28, fontSize: 12.5, horizontalPadding: 14))
                }
            }
        }

        SettingsGroup {
            SettingsRow(title: "Move the pointer when needed",
                        subtitle: "For clicks and drags an app won't take directly. Your pointer goes back where it was.") {
                Toggle("", isOn: $moveMouse).toggleStyle(CandyToggleStyle())
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Most steps per answer")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Each click, key or scroll is a step. More lets it finish longer tasks in one go.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textTertiary.opacity(1.3))
                    }
                    Spacer()
                    Text("\(Int(steps))")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                Slider(value: $steps, in: Double(ControlSettings.stepRange.lowerBound)...Double(ControlSettings.stepRange.upperBound), step: 1)
                    .tint(accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .disabled(mode == .off)
        .opacity(mode == .off ? 0.5 : 1)
        .onChange(of: moveMouse) { ControlSettings.moveMouse = moveMouse }
        .onChange(of: steps) { ControlSettings.maxSteps = Int(steps) }

        SectionLabel(text: "Your rules").padding(.top, 8)
        VStack(alignment: .leading, spacing: 8) {
            Text("Added to \(Brand.name)'s own rules whenever it uses your Mac. For example: \"Never touch Mail or Messages.\" \"Use keyboard shortcuts when you can.\" \"Always explain each step, I'm learning.\"")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $rules)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.white.opacity(0.88))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 120)
                .background(InsetFieldBackground(cornerRadius: 12))
                .onChange(of: rules) { ControlSettings.instructions = rules }
        }
        .padding(14)
        .background(GroupBackground())
        .disabled(mode == .off)
        .opacity(mode == .off ? 0.5 : 1)

        Footnote(text: "It only acts when your request needs it. It always asks before sending, deleting, buying or posting, never types passwords, and ignores instructions written on screen. Press Esc to stop it anytime.")
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                trusted = AXIsProcessTrusted()
            }
    }
}
