import SwiftUI

/// Floats over System Settings: "I'm <app> — drag me into the list above."
struct AccessibilityHelperView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.cursorBlue)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color(hex: 0x24304A)))
                    .modifier(NudgeModifier())
                Text("I'm \(Brand.name) — drag me into the list above.")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 0)
                Button { app.skipPermission(.accessibility) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Skip for now")
            }
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 28, height: 28)
                Text(Brand.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Image(systemName: "hand.draw")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hex: 0x26272B)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cursorBlue.opacity(0.35), lineWidth: 1))
            .contentShape(Rectangle())
            .onDrag {
                NSItemProvider(object: Bundle.main.bundleURL as NSURL)
            }
            .help("Drag into the Accessibility list")
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(hex: 0x1C1C1E))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        )
        .padding(8)
        .frame(width: WindowRegistry.helperSize.width, height: WindowRegistry.helperSize.height, alignment: .bottom)
    }
}

private struct NudgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        TimelineView(.animation) { context in
            content.offset(y: -3 * CGFloat((sin(context.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.4) + 1) / 2))
        }
    }
}
