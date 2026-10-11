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
                    Button("Get started") { app.onboardingStep = .hello }
                }
            }
            .buttonStyle(CandyButtonStyle(height: 40, fontSize: 16.5, horizontalPadding: 24))
            .padding(.bottom, 44)
        }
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
