import AppKit
import SwiftUI

/// Real frosted glass: blurs whatever is *behind the window* (desktop, other apps).
/// The rounded shape is applied with a mask image so the blur itself is clipped.
struct BehindWindowBlur: NSViewRepresentable {
    var cornerRadius: CGFloat
    var material: NSVisualEffectView.Material = .hudWindow
    /// Force light or dark glass regardless of the window's appearance (nil = inherit).
    var appearance: NSAppearance.Name? = nil

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        if let appearance { view.appearance = NSAppearance(named: appearance) }
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = material
        view.isEmphasized = false
        view.maskImage = Self.mask(radius: cornerRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.maskImage = Self.mask(radius: cornerRadius)
    }

    /// Stretchable rounded-rect mask (cap insets keep the corners crisp at any size).
    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// Lets a subtree opt into the translucent "glass" variant of the candy button.
private struct CandyGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var candyGlass: Bool {
        get { self[CandyGlassKey.self] }
        set { self[CandyGlassKey.self] = newValue }
    }
}

/// Soft drop shadow drawn only *outside* a shape, so it never darkens translucent glass.
struct OutsideShadow<S: Shape>: View {
    let shape: S
    var color: Color = .black.opacity(0.5)
    var radius: CGFloat = 26
    var y: CGFloat = 16

    var body: some View {
        shape
            .fill(color)
            .blur(radius: radius)
            .offset(y: y)
            .mask(
                Rectangle()
                    .padding(-radius * 4)
                    .overlay(shape.fill(Color.black).blendMode(.destinationOut))
                    .compositingGroup()
            )
            .allowsHitTesting(false)
    }
}

/// Content sitting on the light setup card: shared controls switch to their light look.
private struct LightSurfaceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var lightSurface: Bool {
        get { self[LightSurfaceKey.self] }
        set { self[LightSurfaceKey.self] = newValue }
    }
}

/// Text colors for the light setup card.
enum Ink {
    static let primary = Color(hex: 0x16141C)
    static let secondary = Color(hex: 0x6D6977)
    static let tertiary = Color(hex: 0x9A96A4)
}
