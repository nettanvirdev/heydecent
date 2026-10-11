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
            let s = card == .showAround ? CGSize(width: 460, height: 166) : CGSize(width: 420, height: 202)
            NotchCardView(card: card, notchHeight: metrics.size.height)
                .frame(width: s.width, height: s.height, alignment: .top)
                .padding(.horizontal, ear)
        case .textMode:
            TextModeView(notchHeight: metrics.size.height)
                .frame(width: 406, height: max(93, metrics.size.height + 60), alignment: .top)
                .padding(.horizontal, ear)
        case .peek:
            PeekView()
                .frame(width: 440, height: 477, alignment: .top)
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
            let s = card == .showAround ? CGSize(width: 460, height: 166) : CGSize(width: 420, height: 202)
            NotchCardView(card: card, notchHeight: metrics.size.height)
                .frame(width: s.width, height: s.height, alignment: .top)
                .padding(.horizontal, ear)
                .transition(.notchContent)
        case .textMode:
            TextModeView(notchHeight: metrics.size.height)
                .frame(width: 406, height: max(93, metrics.size.height + 60), alignment: .top)
                .padding(.horizontal, ear)
                .transition(.notchContent)
        case .peek:
            PeekView()
                .frame(width: 440, height: 477, alignment: .top)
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

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                switch card {
                case .liveInNotch:
                    cardBody(title: "I live in your notch now.", subtitle: "Need permissions to get started.", button: "Let's start", topPadding: 58) {
                        app.letsStart()
                    }
                case .permission(let step):
                    VStack(spacing: 0) {
                        SegmentedProgress(count: 3, filled: step.rawValue + 1)
                            .padding(.top, notchHeight + 16)
                        permissionBody(step)
                    }
                case .allSet:
                    cardBody(title: "All set.", subtitle: "Turn your sound on and tap the button below.", button: "Meet \(Brand.name)", topPadding: 58) {
                        app.meet()
                    }
                case .showAround:
                    cardBody(title: "Okay, let me show you around", subtitle: "I'm sorry my CEO yaps so much.", button: "Show me", icon: "play.fill", topPadding: 42) {
                        app.showMeAround()
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)

            if showsControls {
                HStack(spacing: 12) {
                    Menu {
                        Button("Skip this step") { skip() }
                        Button("Start setup over") { app.beginOnboarding() }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.textSecondary)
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
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 8)
                .padding(.trailing, 22)
            }
        }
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

    @ViewBuilder
    private func permissionBody(_ step: PermissionStep) -> some View {
        let opened = app.permissionOpened.contains(step)
        switch step {
        case .microphone:
            texts(title: "I need to hear you.", subtitle: "Allow microphone access so I can listen while you hold the keys.", top: 14)
            Button(opened ? "Continue" : "Allow") { app.permissionAction(.microphone) }
                .buttonStyle(CandyButtonStyle(height: 38, fontSize: 15, horizontalPadding: 26))
                .padding(.top, 20)
        case .accessibility:
            texts(title: "I need accessibility permissions.", subtitle: "Drag me into the Accessibility list.", top: 14)
            Button(opened ? "Continue" : "Open") { app.permissionAction(.accessibility) }
                .buttonStyle(CandyButtonStyle(height: 38, fontSize: 15, horizontalPadding: 26))
                .padding(.top, 20)
        case .screen:
            texts(title: "Let me see your screen.", subtitle: "So I can point at things and draw on it for you.", top: 14)
            Button(opened ? "Continue" : "Open") { app.permissionAction(.screen) }
                .buttonStyle(CandyButtonStyle(height: 38, fontSize: 15, horizontalPadding: 26))
                .padding(.top, 20)
        }
    }

    private func texts(title: String, subtitle: String, top: CGFloat) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, top)
        .padding(.horizontal, 30)
    }

    private func cardBody(title: String, subtitle: String, button: String, icon: String? = nil, topPadding: CGFloat, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            texts(title: title, subtitle: subtitle, top: topPadding)
            Button(action: action) {
                HStack(spacing: 6) {
                    if let icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
                    Text(button)
                }
            }
            .buttonStyle(CandyButtonStyle(height: 38, fontSize: 15, horizontalPadding: 24))
            .padding(.top, 20)
        }
    }
}
