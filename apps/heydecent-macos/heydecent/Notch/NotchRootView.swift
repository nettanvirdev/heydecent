import SwiftUI

struct NotchRootView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        let m = WindowRegistry.shared.metrics
        let size = NotchLayout.shapeSize(app, m)
        ZStack(alignment: .top) {
            if app.notchMode == .home {
                HomeContainer(metrics: m)
                    .transition(.homeGrow)
            } else {
                NotchBody(size: size, metrics: m)
                    .transition(.opacity)
            }
        }
        .frame(width: NotchLayout.canvasWidth, height: NotchLayout.canvasHeight, alignment: .top)
    }
}

extension AnyTransition {
    /// The home window grows down out of the notch.
    static var homeGrow: AnyTransition {
        .modifier(
            active: GrowModifier(progress: 0),
            identity: GrowModifier(progress: 1)
        )
    }
}

private struct GrowModifier: ViewModifier, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: 0.25 + 0.75 * progress, y: 0.06 + 0.94 * progress, anchor: .top)
            .opacity(Double(min(1, progress * 2.5)))
            .blur(radius: (1 - progress) * 8)
    }
}

private struct NotchBody: View {
    let size: CGSize
    let metrics: NotchMetrics
    private var app: AppState { AppState.shared }

    /// While collapsing back to idle we keep the old content mounted (masked by the
    /// shrinking shape) and fade it out ourselves, so the shape visibly swallows it.
    @State private var lingering: NotchMode?
    @State private var lingerOpacity: Double = 1

    private var bottomRadius: CGFloat {
        switch app.notchMode {
        case .idle: 10
        case .card: 14
        case .textMode: 18
        case .peek: 20
        case .home: 20
        }
    }

    private var expanded: Bool {
        if case .idle = app.notchMode { return false }
        return true
    }

    /// Opening springs out; collapsing uses a fast-start ease-out with no bounce,
    /// so the shape "swallows" its content like a Dynamic Island.
    private var sizeAnimation: Animation {
        if case .idle = app.notchMode {
            return .timingCurve(0.25, 0.8, 0.25, 1.0, duration: 0.36)
        }
        return .spring(response: 0.42, dampingFraction: 0.8)
    }

    var body: some View {
        let ear = NotchLayout.earRadius
        let outer = CGSize(width: size.width + ear * 2, height: size.height)
        ZStack(alignment: .top) {
            shapeFill
                .frame(width: outer.width, height: outer.height)
            // Content keeps its own final size and is only ever revealed/hidden by the
            // moving notch mask — it never reflows or escapes the shape mid-animation.
            if let lingering {
                expandedContent(for: lingering)
                    .opacity(lingerOpacity)
                    .allowsHitTesting(false)
            }
            content
        }
        .frame(width: outer.width, height: outer.height, alignment: .top)
        .mask(alignment: .top) {
            NotchShape(bottomRadius: bottomRadius)
                .frame(width: outer.width, height: outer.height)
        }
        .background(alignment: .top) {
            NotchShape(bottomRadius: bottomRadius)
                .fill(Color.black)
                .frame(width: outer.width, height: outer.height)
                .shadow(color: .black.opacity(expanded ? 0.45 : 0), radius: 22, y: 10)
        }
        .contentShape(NotchShape(bottomRadius: bottomRadius))
        .onTapGesture {
            if case .idle = app.notchMode { app.notchClicked() }
        }
        .animation(sizeAnimation, value: size)
        .animation(sizeAnimation, value: bottomRadius)
        .onChange(of: app.notchMode) { old, new in
            guard new == .idle, old != .idle, old != .home else { return }
            lingering = old
            lingerOpacity = 1
            withAnimation(.easeIn(duration: 0.24)) { lingerOpacity = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if app.notchMode == .idle { lingering = nil }
            }
        }
    }

    @ViewBuilder
    private func expandedContent(for mode: NotchMode) -> some View {
        let ear = NotchLayout.earRadius
        switch mode {
        case .card(let card):
            let s = NotchLayout.setupCardSize
            NotchCardView(card: card, notchHeight: metrics.size.height)
                .frame(width: s.width, height: s.height, alignment: .top)
                .padding(.horizontal, ear)
        case .textMode:
            TextModeView(notchHeight: metrics.size.height)
                .frame(width: 406, height: NotchLayout.textModeHeight(metrics.size.height), alignment: .top)
                .padding(.horizontal, ear)
        case .peek:
            PeekView()
                .frame(width: NotchLayout.peekSize.width, height: NotchLayout.peekSize.height, alignment: .top)
                .padding(.horizontal, ear)
        default:
            EmptyView()
        }
    }

    /// One shape instance for every mode so size changes always morph from the
    /// hardware notch (never pop in). The graphite body of the peek fades in on top.
    private var shapeFill: some View {
        NotchShape(bottomRadius: bottomRadius)
            .fill(Color.black)
            .overlay(
                NotchShape(bottomRadius: bottomRadius)
                    .fill(LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.10),
                        .init(color: Color(hex: 0x1D1D1D), location: 0.24),
                        .init(color: Color(hex: 0x1F1F1F), location: 1),
                    ], startPoint: .top, endPoint: .bottom))
                    .opacity(app.notchMode == .peek ? 1 : 0)
            )
    }

    @ViewBuilder
    private var content: some View {
        let ear = NotchLayout.earRadius
        switch app.notchMode {
        case .idle:
            IdleNotchContent(metrics: metrics)
                .frame(width: size.width, height: size.height)
        case .card(let card):
            let s = NotchLayout.setupCardSize
            NotchCardView(card: card, notchHeight: metrics.size.height)
                .frame(width: s.width, height: s.height, alignment: .top)
                .padding(.horizontal, ear)
                .transition(.notchContent)
        case .textMode:
            TextModeView(notchHeight: metrics.size.height)
                .frame(width: 406, height: NotchLayout.textModeHeight(metrics.size.height), alignment: .top)
                .padding(.horizontal, ear)
                .transition(.notchContent)
        case .peek:
            PeekView()
                .frame(width: NotchLayout.peekSize.width, height: NotchLayout.peekSize.height, alignment: .top)
                .padding(.horizontal, ear)
                .transition(.notchContent)
        case .home:
            EmptyView()
        }
    }
}

extension AnyTransition {
    static var notchContent: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.97, anchor: .top)).animation(.easeOut(duration: 0.22).delay(0.08)),
            removal: .identity
        )
    }
}

// MARK: - Idle: voice wings and unread badge

private struct IdleNotchContent: View {
    let metrics: NotchMetrics
    private var app: AppState { AppState.shared }

    var body: some View {
        ZStack {
            if app.voice != .idle {
                VoiceWings(state: app.voice, levels: app.voiceLevels)
                    .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.08)))
            } else if app.phase == .main, app.unreadCount > 0 {
                HStack {
                    UnreadBadge(count: app.unreadCount)
                        .padding(.leading, 16)
                    Spacer()
                }
                .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.08)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct VoiceWings: View {
    let state: VoiceState
    let levels: [CGFloat]

    var body: some View {
        ZStack {
            // Colored light leaking out of the right end, breathing slowly.
            // Lives in an overlay so its size never affects the notch layout.
            Color.clear
                .overlay(alignment: .trailing) {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        Ellipse()
                            .fill(RadialGradient(colors: [state.glow.opacity(0.62), state.glow.opacity(0.22), state.glow.opacity(0)], center: .center, startRadius: 0, endRadius: 52))
                            .frame(width: 120, height: 84)
                            .opacity(0.86 + 0.14 * sin(t * 2 * .pi / 2.4))
                    }
                    .frame(width: 120, height: 84)
                    .offset(x: 26, y: 22)
                    .animation(.easeInOut(duration: 0.3), value: state)
                }

            HStack {
                Text(state.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.opacity)
                    .padding(.leading, 22)
                Spacer()
                glyph
                    .frame(width: 26, height: 16)
                    .padding(.trailing, 22)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: state)
    }

    @ViewBuilder
    private var glyph: some View {
        switch state {
        case .listening:
            BarsGlyph(color: Theme.listeningBars, levels: Array(levels.prefix(4)).enumerated().map { i, v in v * (0.55 + CGFloat(i) * 0.15) }, barWidth: 2.5, spacing: 2, maxHeight: 12)
        case .thinking:
            ThinkingDots(color: Theme.thinkingDots)
        case .speaking:
            BarsGlyph(color: Theme.speakingBars, levels: levels, barWidth: 2.5, spacing: 2.2, maxHeight: 14)
        case .idle:
            EmptyView()
        }
    }
}

struct ThinkingDots: View {
    var color: Color
    var size: CGFloat = 4.5

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: size * 0.8) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = (sin(t * 6 - Double(i) * 0.9) + 1) / 2
                    Circle()
                        .fill(color)
                        .frame(width: size, height: size)
                        .opacity(0.35 + 0.65 * phase)
                        .offset(y: -1.5 * phase)
                }
            }
        }
    }
}

struct UnreadBadge: View {
    let count: Int
    var body: some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 17, height: 17)
            .background(Circle().fill(LinearGradient(colors: [Color(hex: 0xDCE7FB), Color(hex: 0xB4CCF4)], startPoint: .top, endPoint: .bottom)))
            .overlay(Circle().strokeBorder(Color(hex: 0x4E6FE0), lineWidth: 1.2))
            .contentTransition(.numericText())
    }
}

// MARK: - Setup cards

private struct NotchCardView: View {
    let card: NotchCard
    let notchHeight: CGFloat
    private var app: AppState { AppState.shared }

    /// What each setup card says and how it looks.
    private struct Look {
        var label: String
        var title: String
        var subtitle: String
        var symbol: String
        var accent: Color
        var progress: CGFloat
        var button: String
        var action: () -> Void
    }

    private var look: Look {
        switch card {
        case .liveInNotch:
            return Look(label: "WELCOME HOME", title: "I live in your notch now.",
                        subtitle: "Three quick permissions and we're set.",
                        symbol: "sparkles", accent: Color(hex: 0xB49BEE), progress: 0.06,
                        button: "Let's start", action: { app.letsStart() })
        case .permission(let step):
            let opened = app.permissionOpened.contains(step)
            switch step {
            case .microphone:
                return Look(label: "STEP 1 OF 3 · MICROPHONE", title: "I need to hear you.",
                            subtitle: "Allow the microphone so I can listen while you hold the keys.",
                            symbol: "mic.fill", accent: Color(hex: 0xF7B955), progress: 1.0 / 3,
                            button: opened ? "Continue" : "Allow", action: { app.permissionAction(.microphone) })
            case .accessibility:
                return Look(label: "STEP 2 OF 3 · ACCESSIBILITY", title: "Let my shortcuts work everywhere.",
                            subtitle: "Drag me into the Accessibility list in System Settings.",
                            symbol: "accessibility", accent: Color(hex: 0xF58DC4), progress: 2.0 / 3,
                            button: opened ? "Continue" : "Open", action: { app.permissionAction(.accessibility) })
            case .screen:
                return Look(label: "STEP 3 OF 3 · SCREEN", title: "Let me see your screen.",
                            subtitle: "So I can point at things and draw on it for you.",
                            symbol: "rectangle.dashed", accent: Color(hex: 0x7FB2FF), progress: 1,
                            button: opened ? "Continue" : "Open", action: { app.permissionAction(.screen) })
            }
        case .allSet:
            return Look(label: "ALL SET", title: "You're all set.",
                        subtitle: "Turn your sound on. I'll show you around.",
                        symbol: "checkmark", accent: Color(hex: 0x7EE0A6), progress: 1,
                        button: "Meet \(Brand.name)", action: { app.meet() })
        }
    }

    var body: some View {
        let look = look
        ZStack(alignment: .topLeading) {
            EdgeGlow(color: look.accent)

            // Ring sits top-left, beside the hardware notch.
            StepRing(symbol: look.symbol, accent: look.accent, progress: look.progress)
                .padding(.leading, 26)
                .padding(.top, 16)

            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                Text(look.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(Color.white.opacity(0.5))
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(look.title)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text(look.subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 270, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                    Button(look.button, action: look.action)
                        .buttonStyle(NotchPillButtonStyle())
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .id(card)
            .transition(.opacity.combined(with: .offset(y: 6)))

            if showsControls {
                HStack(spacing: 12) {
                    Menu {
                        Button("Skip this step") { skip() }
                        Button("Start setup over") { app.beginOnboarding() }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()

                    Button(action: skip) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 10)
                .padding(.trailing, 22)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: card)
    }

    private var showsControls: Bool {
        switch card {
        case .permission, .allSet: true
        default: false
        }
    }

    private func skip() {
        switch card {
        case .permission(let step): app.skipPermission(step)
        case .allSet: app.meet()
        default: break
        }
    }
}

/// Light bleeding in from the card's lower-left edge.
private struct EdgeGlow: View {
    let color: Color

    var body: some View {
        GeometryReader { g in
            ZStack {
                Ellipse()
                    .fill(color)
                    .frame(width: 150, height: g.size.height * 1.15)
                    .offset(x: -g.size.width / 2 - 20, y: g.size.height * 0.28)
                    .blur(radius: 34)
                    .opacity(0.75)
                Ellipse()
                    .fill(Color.white)
                    .frame(width: 40, height: g.size.height * 0.55)
                    .offset(x: -g.size.width / 2 - 6, y: g.size.height * 0.36)
                    .blur(radius: 16)
                    .opacity(0.35)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .allowsHitTesting(false)
    }
}

/// Progress ring with the step's symbol, like an activity gauge.
private struct StepRing: View {
    let symbol: String
    let accent: Color
    let progress: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.12), lineWidth: 5)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: accent.opacity(0.6), radius: 5)
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
        }
        .frame(width: 42, height: 42)
        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: progress)
    }
}

/// White pill for the notch setup cards.
private struct NotchPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration)
    }

    private struct PillBody: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(hex: 0x111114))
                .lineLimit(1)
                .padding(.horizontal, 20)
                .frame(height: 34)
                .background(Capsule().fill(Color.white.opacity(hovering ? 1 : 0.94)))
                .shadow(color: .white.opacity(hovering ? 0.25 : 0), radius: 8)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .fixedSize()
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
    }
}
