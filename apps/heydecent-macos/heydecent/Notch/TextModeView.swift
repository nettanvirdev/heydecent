import SwiftUI

/// Double-tap ⌃: a text box drops out of the notch.
struct TextModeView: View {
    let notchHeight: CGFloat
    @Bindable private var app = AppState.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Spacer()
                Image(systemName: app.voiceReplies ? "speaker.wave.2.fill" : "speaker.wave.2")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .help("Speak replies out loud")
                Toggle("", isOn: $app.voiceReplies)
                    .toggleStyle(CandyToggleStyle())
                    .scaleEffect(0.62)
                    .frame(width: 30, height: 18)
                Rectangle().fill(Color.white.opacity(0.15)).frame(width: 1, height: 14)
                Button { app.closeTextMode() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color(hex: 0x2C2C2E)))
                }
                .buttonStyle(.plain)
            }
            .frame(height: max(notchHeight - 4, 26))
            .padding(.trailing, 16)

            HStack(spacing: 10) {
                TextField("", text: $app.textInput, prompt: Text("ask \(Brand.name)...").foregroundStyle(Theme.textSecondary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($focused)
                    .onSubmit { app.submitText() }
                Button {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        app.textInput += (app.textInput.isEmpty ? "" : " ") + "[\(url.lastPathComponent)]"
                    }
                    focused = true
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Attach a file")
                Button { app.submitText() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: 0x1B2233))
                        .frame(width: 26, height: 26)
                        .background(
                            Circle().fill(app.textInput.isEmpty
                                          ? AnyShapeStyle(Color(hex: 0x8D9AB3))
                                          : AnyShapeStyle(LinearGradient(colors: [Theme.candy0, Theme.candy2], startPoint: .top, endPoint: .bottom)))
                        )
                }
                .buttonStyle(.plain)
                .disabled(app.textInput.isEmpty)
            }
            .padding(.leading, 12)
            .padding(.trailing, 7)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(hex: 0x1C1C1E))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.13), lineWidth: 1))
            )
            .padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true }
        }
        .onExitCommand { app.closeTextMode() }
    }
}
