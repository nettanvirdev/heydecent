import SwiftUI

/// Founder intro: a floating video card next to the cursor with caption bubbles.
struct IntroVideoView: View {
    private var app: AppState { AppState.shared }

    var body: some View {
        VStack(spacing: 0) {
            if app.introVisible {
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 26)
                        videoFrame
                    }
                    caption
                        .padding(.trailing, 26)
                }
                .transition(.scale(scale: 0.85, anchor: .topLeading).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .frame(width: WindowRegistry.introSize.width, height: WindowRegistry.introSize.height, alignment: .top)
    }

    private var caption: some View {
        Text(DemoData.introCaptions[app.introCaption])
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(hex: 0x3D6FF2)))
            .shadow(color: Theme.cursorBlue.opacity(0.5), radius: 8)
            .id(app.introCaption)
            .transition(.opacity)
    }

    private var videoFrame: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack(alignment: .bottomLeading) {
                // Stand-in for the founder video: warm room, soft light.
                LinearGradient(colors: [Color(hex: 0xE7C27E), Color(hex: 0xB9884A), Color(hex: 0x5C4128)], startPoint: .topTrailing, endPoint: .bottomLeading)
                Rectangle().fill(Color(hex: 0xF4E8CF).opacity(0.55)).frame(width: 110, height: 150).offset(x: 240, y: -40).blur(radius: 6)
                // Speaker silhouette with subtle "talking" motion.
                VStack(spacing: -6) {
                    Circle().fill(Color(hex: 0x3A2A1E)).frame(width: 74, height: 74)
                        .offset(y: CGFloat(sin(t * 7)) * 1.5)
                    RoundedRectangle(cornerRadius: 40, style: .continuous).fill(Color(hex: 0x1E1A18)).frame(width: 170, height: 90)
                }
                .offset(x: 80, y: 30)
                HStack(spacing: 6) {
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 10))
                    Text("Our founder says hi").font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.black.opacity(0.35)))
                .padding(10)
                .padding(.bottom, 6)
            }
            .frame(height: 196)
            .overlay(alignment: .bottomLeading) {
                GeometryReader { g in
                    Capsule().fill(Theme.cursorBlue).frame(width: g.size.width * app.introProgress, height: 3)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Button { app.skipIntro() } label: {
                    Text("Skip")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(Capsule().fill(.black.opacity(0.45)))
                }
                .buttonStyle(.plain)
                .padding(10)
                .padding(.bottom, 4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
        }
    }
}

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
