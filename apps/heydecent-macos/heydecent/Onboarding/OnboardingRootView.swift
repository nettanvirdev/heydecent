import SwiftUI

/// Hosts the centered onboarding card (welcome → hello) and the 7-step tour.
struct OnboardingRootView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        let size = app.onboardingCardSize
        ZStack {
            GlassCardBackground(cornerRadius: 14, frosted: true)
            Group {
                if app.phase == .tour {
                    TourView()
                } else {
                    OnboardingFlowView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .frame(width: size.width, height: size.height)
        .environment(\.candyGlass, true)
        .scaleEffect(app.onboardingFlyAway ? 0.12 : 1, anchor: .center)
        .offset(y: app.onboardingFlyAway ? -WindowRegistry.onboardingSize.height * 0.62 : 0)
        .opacity(app.onboardingFlyAway ? 0 : 1)
        .frame(width: WindowRegistry.onboardingSize.width, height: WindowRegistry.onboardingSize.height)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: size)
    }
}

// MARK: - Phase A

struct OnboardingFlowView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        ZStack {
            switch app.onboardingStep {
            case .welcome: WelcomeStep().transition(.stepTransition)
            case .source: SourceStep().transition(.stepTransition)
            case .style: StyleStep().transition(.stepTransition)
            case .hello: HelloStep().transition(.stepTransition)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: app.onboardingStep)
    }
}

extension AnyTransition {
    static var stepTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(x: 18)).animation(.easeOut(duration: 0.3).delay(0.08)),
            removal: .opacity.combined(with: .offset(x: -18)).animation(.easeIn(duration: 0.18))
        )
    }
}

private struct StepTitle: View {
    let title: String
    let subtitle: String
    var titleSize: CGFloat = 21

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BackLink: View {
    let action: () -> Void
    var body: some View {
        TextLinkButton(title: "Back", systemImage: "chevron.left", fontSize: 13.5, action: action)
    }
}

private struct WelcomeStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            StepTitle(title: "Welcome to \(Brand.name).", subtitle: "A tiny AI buddy that lives on your Mac.")
                .padding(.top, 70)
            HeroTriangle(size: 34, glowRadius: 44)
                .frame(height: 90)
                .padding(.top, 10)
            Spacer(minLength: 0)
            Group {
                if Features.accounts {
                    Button {
                        app.signIn()
                    } label: {
                        HStack(spacing: 8) {
                            if app.signingIn {
                                ProgressView().controlSize(.small).tint(.black)
                            }
                            Text(app.signingIn ? "Signing in…" : "Sign in with Google")
                        }
                    }
                    .disabled(app.signingIn)
                } else {
                    Button("Get started") { app.onboardingStep = .source }
                }
            }
            .buttonStyle(CandyButtonStyle(height: 40, fontSize: 16.5, horizontalPadding: 24))
            .padding(.bottom, 44)
        }
    }
}

private struct SourceStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackLink { app.onboardingBack() }
                Spacer()
            }
            .padding(.leading, 28)
            .padding(.top, 34)

            StepTitle(title: "How'd you find this?", subtitle: "We're a tiny team, and knowing where you heard about us helps a ton.")
                .padding(.horizontal, 36)
                .padding(.top, 18)

            VStack(spacing: 9) {
                ForEach(SourceKind.rows, id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(row) { kind in
                            SourceChip(kind: kind, selected: app.selectedSource == kind) {
                                app.pickSource(kind)
                            }
                        }
                    }
                }
            }
            .padding(.top, 22)
            Spacer(minLength: 0)
        }
    }
}

private struct SourceChip: View {
    let kind: SourceKind
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SourceIcon(kind: kind, size: 18)
                Text(kind.rawValue)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
            .padding(.horizontal, 13)
            .frame(height: 35)
            .background(
                Capsule()
                    .fill(selected ? Color(hex: 0x2E3550) : Color(hex: 0x1E1F26).opacity(hovering ? 1 : 0.85))
                    .brightness(hovering ? 0.04 : 0)
            )
            .overlay(Capsule().strokeBorder(selected ? Color(hex: 0xC4D6FB) : Color.white.opacity(0.09), lineWidth: selected ? 1.5 : 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct StyleStep: View {
    @Bindable private var app = AppState.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackLink { app.onboardingBack() }
                Spacer()
            }
            .padding(.leading, 28)
            .padding(.top, 34)

            StepTitle(title: "Pick the style you like", subtitle: "Choose a look.")
                .padding(.top, 18)

            HStack(spacing: 14) {
                styleCard(.dreamyCloud, title: "Dreamy Cloud") {
                    ZStack {
                        CloudMascot(palette: .blue, width: 70, glow: false).offset(x: -46, y: 6)
                        CloudMascot(palette: .green, width: 70, glow: false).offset(x: 46, y: 6)
                        CloudMascot(palette: .coral, width: 82, glow: false).offset(y: -4)
                    }
                }
                styleCard(.puffPals, title: "Puff Pals") {
                    ZStack {
                        PuffPal(color: Color(hex: 0xF6D9C6), tuft: Color(hex: 0x4FA3D9), size: 54).offset(x: -46, y: 6)
                        PuffPal(color: Color(hex: 0xF6D9C6), tuft: Color(hex: 0x3BBF8A), size: 54).offset(x: 46, y: 6)
                        PuffPal(color: Color(hex: 0xF8DCC8), tuft: Color(hex: 0xF2B940), size: 64).offset(y: -2)
                    }
                }
            }
            .padding(.top, 26)
            .padding(.horizontal, 26)

            Spacer(minLength: 0)
            Button("Continue") { app.onboardingStep = .hello }
                .buttonStyle(CandyButtonStyle(height: 40, fontSize: 16, horizontalPadding: 24))
                .padding(.bottom, 40)
        }
    }

    private func styleCard<Art: View>(_ style: CharacterStyle, title: String, @ViewBuilder art: () -> Art) -> some View {
        let selected = app.characterStyle == style
        return Button { app.characterStyle = style } label: {
            VStack(spacing: 0) {
                art()
                    .frame(height: 120)
                    .padding(.top, 34)
                Spacer(minLength: 0)
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.bottom, 26)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 208)
            .background(SelectionTileBackground(selected: selected, cornerRadius: 16))
            .overlay(alignment: .topTrailing) {
                if selected { CheckBadge(size: 22).padding(9) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HelloStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            StepTitle(title: Features.accounts ? "Hi, \(DemoData.firstName)." : "Hi there.", subtitle: "I'm \(Brand.name).")
                .padding(.top, 70)
            HeroTriangle(size: 40, glowRadius: 70)
                .frame(height: 160)
                .padding(.top, 42)
            Spacer(minLength: 0)
            Button("Give me a home") { app.giveMeAHome() }
                .buttonStyle(CandyButtonStyle(height: 40, fontSize: 16, horizontalPadding: 24))
                .padding(.bottom, 42)
        }
    }
}
