import SwiftUI

struct SuggestionsView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        let s = DemoData.suggestions[app.suggestionIndex]
        let accepted = app.acceptedSuggestions.contains(app.suggestionIndex)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Suggested for you")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Text("\(DemoData.suggestions.count) ideas, ready when you are. Last checked 7:34 AM.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.top, 22)

            HStack(spacing: 10) {
                pagerButton("chevron.left", enabled: app.suggestionIndex > 0) {
                    app.suggestionIndex -= 1
                }
                Text("\(app.suggestionIndex + 1) of \(DemoData.suggestions.count)")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText())
                pagerButton("chevron.right", enabled: app.suggestionIndex < DemoData.suggestions.count - 1) {
                    app.suggestionIndex += 1
                }
            }
            .padding(.top, 22)
            .padding(.leading, 8)

            Spacer(minLength: 0)

            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(s.agentName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        HStack(spacing: 5) {
                            Image(systemName: "safari.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.white, Color(hex: 0x1C7CF2))
                            Text(s.source)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(Capsule().fill(Color(hex: 0x2C2C2E)))
                    }
                    Text(s.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(s.body)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color(hex: 0xC9C9CE))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 14)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Theme.suggestionCard)
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                )
                .padding(.top, 58)

                CloudMascot(palette: s.palette, width: 100, showPaws: true, bob: true)
                    .padding(.leading, 10)
            }
            .id(app.suggestionIndex)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))

            Text(accepted ? "On it. I'll ping you when it's ready." : "Want me to do it?")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 18)

            HStack(spacing: 8) {
                Button { app.respondToSuggestion(accept: false) } label: {
                    Label("No", systemImage: "xmark").labelStyle(TightLabelStyle())
                }
                .buttonStyle(CandyButtonStyle(tint: .white, height: 31, fontSize: 14, horizontalPadding: 15))
                Button { app.modal = nil; app.textInput = "Adjust: \(s.title)"; app.closeHome(); app.after(0.3) { app.openTextMode() } } label: {
                    Label("Adjust", systemImage: "slider.horizontal.3").labelStyle(TightLabelStyle())
                }
                .buttonStyle(CandyButtonStyle(tint: .white, height: 31, fontSize: 14, horizontalPadding: 15))
                Button { app.respondToSuggestion(accept: true) } label: {
                    Label(accepted ? "Started" : "Yes, do it", systemImage: "checkmark").labelStyle(TightLabelStyle())
                }
                .buttonStyle(CandyButtonStyle(height: 31, fontSize: 14, horizontalPadding: 15))
                .disabled(accepted)
            }
            .padding(.top, 12)
            .padding(.bottom, 64)
        }
        .padding(.horizontal, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: app.suggestionIndex)
    }

    private func pagerButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(enabled ? Color.black : Color(hex: 0x4A4F59))
                .frame(width: 30, height: 23)
                .background {
                    if enabled {
                        CandyCapsule(tint: .white, outerRing: false)
                    } else {
                        Capsule().fill(Color(hex: 0x8B9099))
                    }
                }
        }
        .buttonStyle(.plain)
        .allowsHitTesting(enabled)
    }
}

struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.icon.font(.system(size: 12, weight: .bold))
            configuration.title
        }
    }
}
