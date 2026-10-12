import SwiftUI

/// Hosts the centered onboarding card (welcome → hello) and the 7-step tour.
struct OnboardingRootView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        let size = app.onboardingCardSize
        ZStack {
            if app.phase == .tour {
                SetupCardBackground(cornerRadius: SetupCardBackground.radius)
                TourView()
                    .clipShape(RoundedRectangle(cornerRadius: SetupCardBackground.radius, style: .continuous))
                    .environment(\.lightSurface, true)
            } else {
                SetupCardBackground(cornerRadius: SetupCardBackground.radius)
                OnboardingFlowView()
                    .clipShape(RoundedRectangle(cornerRadius: SetupCardBackground.radius, style: .continuous))
            }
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

// MARK: - Setup card look (light, frosted, pastel glow)

/// Light frosted card with a pink → lavender → blue glow across the top that fades to near-white.
struct SetupCardBackground: View {
    static let radius: CGFloat = 34
    var cornerRadius: CGFloat = radius

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            OutsideShadow(shape: shape, color: .black.opacity(0.35), radius: 30, y: 18)
            BehindWindowBlur(cornerRadius: cornerRadius, material: .popover, appearance: .aqua)
            // Milky base: lets a hint of what's behind through, reads as white.
            shape.fill(LinearGradient(colors: [Color(hex: 0xF4F1F8).opacity(0.80), Color(hex: 0xF3F1F5).opacity(0.94)],
                                      startPoint: .top, endPoint: .bottom))
            // The pastel glow, strongest at the top, gone by the lower third.
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                ZStack {
                    Ellipse().fill(Color(hex: 0xF5A3CF)).frame(width: w * 0.85, height: h * 0.75).offset(x: -w * 0.34, y: -h * 0.30)
                    Ellipse().fill(Color(hex: 0xB49BEE)).frame(width: w * 0.85, height: h * 0.70).offset(x: 0, y: -h * 0.36)
                    Ellipse().fill(Color(hex: 0x9EC2F4)).frame(width: w * 0.80, height: h * 0.70).offset(x: w * 0.38, y: -h * 0.32)
                }
                .frame(width: w, height: h)
                .blur(radius: 46)
                .opacity(0.82)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.55), location: 0.38),
                                             .init(color: .clear, location: 0.72)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(shape)
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0.35)], startPoint: .top, endPoint: .bottom),
                               lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// The wide white button on the setup card ("Let's go").
struct SetupButtonStyle: ButtonStyle {
    var width: CGFloat = 270

    func makeBody(configuration: Configuration) -> some View {
        SetupButton(configuration: configuration, width: width)
    }

    private struct SetupButton: View {
        let configuration: Configuration
        let width: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(Color(hex: 0x16141C).opacity(isEnabled ? 1 : 0.35))
                .frame(width: width, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.white.opacity(isEnabled ? 1 : 0.55))
                        .shadow(color: .black.opacity(isEnabled ? (hovering ? 0.12 : 0.07) : 0.02), radius: hovering && isEnabled ? 10 : 6, y: 2)
                )
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.black.opacity(0.05), lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.15), value: hovering)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
        }
    }
}

/// The app icon floating at the top of the setup card.
private struct SetupAppIcon: View {
    var size: CGFloat = 92
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .shadow(color: Color(hex: 0x3B2A6B).opacity(0.22), radius: 14, y: 8)
    }
}

private struct SetupText: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 9) {
            Text(title)
                .font(.system(size: 25, weight: .bold))
                .foregroundStyle(Color(hex: 0x16141C))
            Text(subtitle)
                .font(.system(size: 15))
                .foregroundStyle(Color(hex: 0x6D6977))
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 32)
    }
}

private struct SetupCaption: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(hex: 0x6D6977).opacity(0.85))
    }
}

private struct WelcomeStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            SetupAppIcon()
                .padding(.top, 44)
            SetupText(title: "Welcome to \(Brand.name)", subtitle: "A tiny AI buddy that lives in your notch.")
                .padding(.top, 26)
            Spacer(minLength: 0)
            Group {
                if Features.accounts {
                    Button {
                        app.signIn()
                    } label: {
                        HStack(spacing: 8) {
                            if app.signingIn { ProgressView().controlSize(.small) }
                            Text(app.signingIn ? "Signing in…" : "Sign in with Google")
                        }
                    }
                    .disabled(app.signingIn)
                } else {
                    Button("Let\u{2019}s go") { app.onboardingStep = .hello }
                }
            }
            .buttonStyle(SetupButtonStyle())
            SetupCaption(text: "Takes about a minute")
                .padding(.top, 14)
                .padding(.bottom, 34)
        }
    }
}

private struct HelloStep: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            CloudMascot(palette: .blue, width: 116, bob: true)
                .frame(height: 96)
                .padding(.top, 40)
            SetupText(title: Features.accounts ? "Hi, \(DemoData.firstName)." : "Hi there.",
                      subtitle: "I'm \(Brand.name). Let me move into your notch.")
                .padding(.top, 26)
            Spacer(minLength: 0)
            Button("Give me a home") { app.giveMeAHome() }
                .buttonStyle(SetupButtonStyle())
            SetupCaption(text: "Next: a few quick permissions")
                .padding(.top, 14)
                .padding(.bottom, 34)
        }
    }
}
