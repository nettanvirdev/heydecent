import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// How the companion cursor looks when it's just following you.
enum CursorStyle: String, CaseIterable, Identifiable {
    case classic, arrow, dot, ring, bird, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: "Classic"
        case .arrow: "Arrow"
        case .dot: "Dot"
        case .ring: "Ring"
        case .bird: "Bird"
        case .custom: "Your own"
        }
    }
}

enum CursorSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var scale: CGFloat {
        switch self {
        case .small: 0.78
        case .medium: 1
        case .large: 1.3
        }
    }
}

/// The cursor at rest, in the chosen style, color and size. Fits a 22-pt box at medium.
struct CursorGlyph: View {
    let style: CursorStyle
    let color: Color
    var scale: CGFloat = 1
    var custom: NSImage?

    var body: some View {
        Group {
            switch style {
            case .classic:
                PointerTriangle(cornerRadius: 2.5)
                    .fill(color)
                    .frame(width: 14, height: 16)
                    .shadow(color: color.opacity(0.75), radius: 5)
            case .arrow:
                ArrowPointerShape()
                    .fill(color)
                    .overlay(ArrowPointerShape().stroke(Color.white, style: StrokeStyle(lineWidth: 1.4, lineJoin: .round)))
                    .frame(width: 13, height: 19)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                    .shadow(color: color.opacity(0.6), radius: 5)
                    .offset(x: -1, y: -1)
            case .dot:
                Circle()
                    .fill(RadialGradient(colors: [.white, color], center: UnitPoint(x: 0.35, y: 0.35), startRadius: 0, endRadius: 8))
                    .frame(width: 12, height: 12)
                    .shadow(color: color.opacity(0.9), radius: 6)
            case .ring:
                Circle()
                    .stroke(color, lineWidth: 2.5)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(color.opacity(0.18)))
                    .shadow(color: color.opacity(0.75), radius: 5)
            case .bird:
                BrandLogo(size: 17, color: color)
                    .shadow(color: color.opacity(0.7), radius: 5)
            case .custom:
                if let custom {
                    Image(nsImage: custom)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22)
                } else {
                    PointerTriangle(cornerRadius: 2.5).fill(color).frame(width: 14, height: 16)
                }
            }
        }
        .frame(width: 22, height: 22)
        .scaleEffect(scale)
    }
}

/// The classic Mac pointer silhouette (tip at top-left).
nonisolated struct ArrowPointerShape: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        var path = Path()
        path.move(to: p(0, 0))
        path.addLine(to: p(0, 0.86))
        path.addLine(to: p(0.27, 0.65))
        path.addLine(to: p(0.45, 1))
        path.addLine(to: p(0.62, 0.92))
        path.addLine(to: p(0.45, 0.6))
        path.addLine(to: p(1, 0.6))
        path.closeSubpath()
        return path
    }
}

/// Your own cursor image: picked from disk, shrunk, kept in Application Support.
enum CustomCursor {
    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HeyDecent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cursor.png")
    }

    static func load() -> NSImage? { NSImage(contentsOf: fileURL) }

    static func remove() { try? FileManager.default.removeItem(at: fileURL) }

    enum PickResult { case picked(NSImage), cancelled, unreadable }

    /// Asks for an image, saves a copy no bigger than 128 px.
    @MainActor
    static func pick() -> PickResult {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .gif]
        panel.allowsMultipleSelection = false
        panel.message = "Pick an image for your cursor. PNGs with a transparent background look best."
        guard panel.runAboveHeyDecent() == .OK, let url = panel.url else { return .cancelled }
        guard let source = NSImage(contentsOf: url),
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .unreadable }
        let side = 128.0
        let k = min(1, side / Double(max(cg.width, cg.height)))
        let w = max(1, Int(Double(cg.width) * k)), h = max(1, Int(Double(cg.height) * k))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .unreadable }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: small).representation(using: .png, properties: [:]),
              (try? png.write(to: fileURL, options: .atomic)) != nil,
              let saved = NSImage(contentsOf: fileURL) else { return .unreadable }
        return .picked(saved)
    }
}
