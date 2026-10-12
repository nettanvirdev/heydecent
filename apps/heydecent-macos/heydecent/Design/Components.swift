import SwiftUI

// MARK: - Key caps

struct KeyCap: View {
    let symbol: String
    let label: String
    var pressed = false
    var size: CGFloat = 84
    @Environment(\.lightSurface) private var light

    private var radius: CGFloat { size * 0.13 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let pressedTint = light ? Color(hex: 0x3D6FE8) : Color(hex: 0x7FA6FF)
        VStack(spacing: size * 0.08) {
            Text(symbol)
                .font(.system(size: size * 0.30, weight: .semibold))
            Text(label)
                .font(.system(size: max(8, size * 0.13), weight: .medium))
                .foregroundStyle(pressed ? pressedTint.opacity(0.85) : (light ? Ink.secondary : Theme.textSecondary))
        }
        .foregroundStyle(pressed ? pressedTint : (light ? Ink.primary : Theme.textPrimary))
        .frame(width: size, height: size)
        .background(
            shape.fill(light
                       ? LinearGradient(colors: [Color.white, Color(hex: 0xF1EFF5)], startPoint: .top, endPoint: .bottom)
                       : LinearGradient(colors: [Color(hex: 0x2B2B30), Color(hex: 0x1D1D21)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(shape.strokeBorder(light ? Color.black.opacity(pressed ? 0 : 0.07) : Color.white.opacity(pressed ? 0 : 0.07), lineWidth: 1))
        .overlay(shape.strokeBorder(Theme.cursorBlue.opacity(pressed ? 1 : 0), lineWidth: 1.5))
        .shadow(color: Theme.cursorBlue.opacity(pressed ? 0.45 : 0), radius: 10)
        .shadow(color: .black.opacity(light ? 0.10 : 0.45), radius: light ? 5 : 6, y: light ? 2 : 3)
        .offset(y: pressed ? 1.5 : 0)
        .animation(.easeOut(duration: 0.12), value: pressed)
    }
}

/// Inline key label used in settings rows ("⌃ control").
struct ShortcutKeyLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(hex: 0x3A3A3C)))
    }
}

// MARK: - Progress

struct ProgressDots: View {
    let count: Int
    let current: Int
    @Environment(\.lightSurface) private var light

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(color(for: i))
                    .frame(width: i == current ? 22 : 6, height: 6)
                    .overlay(
                        Capsule()
                            .strokeBorder(Theme.candyBorder.opacity(i == current ? 0.9 : 0), lineWidth: 1)
                    )
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: current)
    }

    private func color(for i: Int) -> Color {
        if i == current { return Theme.candy2 }
        if i < current { return light ? Color(hex: 0xA9B9EE) : Color(hex: 0x9DB6F5) }
        return light ? Color(hex: 0xD8D4E2) : Color(hex: 0x3A3B46)
    }
}

struct SegmentedProgress: View {
    let count: Int
    let filled: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i < filled ? Color(hex: 0x7D9DF2) : Color(hex: 0x505055))
                    .frame(width: 30, height: 5)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: filled)
    }
}

// MARK: - Peach bubbles

/// The peach chip with a small up-pointing nub ("Testing, testing, 1, 2, 3").
struct SpeechChip: View {
    let text: String
    var active = false
    @Environment(\.lightSurface) private var light

    var body: some View {
        if light { lightChip } else { peachChip }
    }

    /// On the light setup card: a white speech bubble with a gradient waveform; glows blue while listening.
    private var lightChip: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let gradient = LinearGradient(colors: [Color(hex: 0xEE8CC6), Color(hex: 0xA48BEB), Color(hex: 0x6FA8F5)],
                                      startPoint: .leading, endPoint: .trailing)
        return HStack(spacing: 9) {
            Image(systemName: "waveform")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(gradient)
                .symbolEffect(.variableColor.iterative, isActive: active)
            Text(text)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Ink.primary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(
            shape.fill(Color.white)
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        )
        .overlay(shape.strokeBorder(active ? Color(hex: 0x6FA8F5) : Color.black.opacity(0.06), lineWidth: active ? 1.5 : 1))
        .shadow(color: Color(hex: 0x6FA8F5).opacity(active ? 0.45 : 0), radius: 10)
        .overlay(alignment: .top) {
            Triangle()
                .fill(Color.white)
                .frame(width: 14, height: 7)
                .offset(y: -6.5)
        }
        .animation(.easeOut(duration: 0.2), value: active)
    }

    private var peachChip: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .semibold))
                .symbolEffect(.variableColor.iterative, isActive: active)
            Text("“\(text)”")
                .font(.system(size: 14, weight: .semibold))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(Theme.peachText)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(PeachFill(cornerRadius: 17))
        .overlay(alignment: .top) {
            Triangle()
                .fill(Theme.peachTop)
                .frame(width: 14, height: 7)
                .overlay(TriangleStroke().stroke(Theme.peachBorder, lineWidth: 1))
                .offset(y: -6.5)
        }
    }
}

struct PeachFill: View {
    var cornerRadius: CGFloat = 12
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(LinearGradient(colors: [Theme.peachTop, Theme.peachBottom], startPoint: .top, endPoint: .bottom))
            .overlay(
                shape.fill(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0)], startPoint: .top, endPoint: .center))
                    .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 14)
                    .blendMode(.screen)
            )
            .overlay(shape.strokeBorder(Theme.peachBorder.opacity(0.85), lineWidth: 1))
    }
}

/// Interview chat bubble.
struct PeachBubble: View {
    let text: String
    var tail = false

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.peachText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(PeachFill(cornerRadius: 12))
            .overlay(alignment: .bottomLeading) {
                if tail {
                    BubbleTail()
                        .fill(Theme.peachBottom)
                        .overlay(BubbleTail().stroke(Theme.peachBorder.opacity(0.85), lineWidth: 1))
                        .frame(width: 12, height: 10)
                        .offset(x: 8, y: 7)
                }
            }
    }
}

nonisolated struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Only the two slanted edges, so the nub merges into the chip.
nonisolated struct TriangleStroke: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        return p
    }
}

nonisolated struct BubbleTail: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.3, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY), control: CGPoint(x: r.minX + r.width * 0.25, y: r.maxY * 0.7))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.width * 0.6, y: r.maxY * 0.8))
        return p
    }
}

// MARK: - Meters

/// 14-bar microphone level meter: center bars light up with the level.
struct MicMeter: View {
    var level: CGFloat // 0...1
    var barCount = 14
    var barWidth: CGFloat = 9
    var spacing: CGFloat = 7
    var idleHeight: CGFloat = 26
    var maxHeight: CGFloat = 52
    @Environment(\.lightSurface) private var light

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { i in
                let center = CGFloat(barCount - 1) / 2
                let distance = abs(CGFloat(i) - center) / center // 0 center ... 1 edge
                let lit = level > distance * 0.95
                let boost = lit ? (1 - distance * 0.6) * level : 0
                Capsule()
                    .fill(lit ? Theme.meterBlue : (light ? Color(hex: 0xDCD8E6) : Theme.meterIdle))
                    .frame(width: barWidth, height: idleHeight + (maxHeight - idleHeight) * boost)
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.09), value: level)
    }
}

/// Small animated bars used in the notch and the "is speaking…" button.
struct BarsGlyph: View {
    var color: Color
    var levels: [CGFloat] // 0...1 each
    var barWidth: CGFloat = 2.5
    var spacing: CGFloat = 2
    var maxHeight: CGFloat = 13

    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(color)
                    .frame(width: barWidth, height: max(barWidth, maxHeight * levels[i]))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.1), value: levels)
    }
}

// MARK: - Toggle

struct CandyToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                if configuration.isOn {
                    CandyCapsule(tint: .blue, outerRing: false)
                } else {
                    Capsule().fill(Theme.toggleOff)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
                }
                Circle()
                    .fill(configuration.isOn
                          ? AnyShapeStyle(RadialGradient(colors: [Color(hex: 0x2A2A2A), .black], center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 12))
                          : AnyShapeStyle(LinearGradient(colors: [Color(hex: 0xF2F2F2), Color(hex: 0xC9C9CB)], startPoint: .top, endPoint: .bottom)))
                    .frame(width: 20, height: 20)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                    .padding(3)
            }
            .frame(width: 48, height: 26)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.28, dampingFraction: 0.75), value: configuration.isOn)
    }
}

// MARK: - Selection

struct CheckBadge: View {
    var size: CGFloat = 22
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: size * 0.48, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: [Theme.candy0, Theme.candy2], startPoint: .top, endPoint: .bottom)))
            .overlay(Circle().strokeBorder(Theme.candyBorder, lineWidth: 1))
    }
}

struct SelectionTileBackground: View {
    var selected: Bool
    var cornerRadius: CGFloat = 14

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(LinearGradient(colors: [Color(hex: 0x26262C), Color(hex: 0x1A1A1F)], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(Color.white.opacity(selected ? 0 : 0.08), lineWidth: 1))
            .overlay(shape.strokeBorder(Color(hex: 0xC4D6FB).opacity(selected ? 1 : 0), lineWidth: 2))
            .overlay(shape.strokeBorder(Theme.candyBorder.opacity(selected ? 0.8 : 0), lineWidth: 1).padding(2))
            .shadow(color: Color(hex: 0x9DB8FF).opacity(selected ? 0.25 : 0), radius: 8)
    }
}

// MARK: - Settings scaffolding

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(1.3)
            .foregroundStyle(Color(hex: 0x76767C))
            .padding(.leading, 4)
    }
}

struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                    if index > 0 {
                        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.horizontal, 14)
                    }
                    subview
                }
            }
        }
        .background(GroupBackground())
    }
}

struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var titleColor: Color = Theme.textPrimary
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(titleColor)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary.opacity(1.3))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 56)
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, titleColor: Color = Theme.textPrimary) {
        self.init(title: title, subtitle: subtitle, titleColor: titleColor) { EmptyView() }
    }
}

struct LinkArrow: View {
    var body: some View {
        Image(systemName: "arrow.up.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.textTertiary)
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Search field styled like the dark rounded inputs in the reference.
struct DarkSearchField: View {
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = 30

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.textSecondary))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 10)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
    }
}
