import AppKit
import CoreGraphics

// Renders the HeyDecent app icon at 1024×1024 and writes every macOS size.
let outDir = CommandLine.arguments[1]
let S: CGFloat = 1024

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { color($0.0, $0.2) } as CFArray, locations: stops.map { $0.1 })!
}

func roundedTriangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: (a.x + c.x) / 2, y: (a.y + c.y) / 2))
    p.addArc(tangent1End: a, tangent2End: b, radius: r)
    p.addArc(tangent1End: b, tangent2End: c, radius: r)
    p.addArc(tangent1End: c, tangent2End: a, radius: r)
    p.closeSubpath()
    return p
}

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setAllowsAntialiasing(true)
ctx.interpolationQuality = .high

// macOS icon grid: 824pt body centered, ~185 corner radius, soft drop shadow.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: color(0x000000, 0.45))
ctx.addPath(squircle)
ctx.setFillColor(color(0x0B0E1F))
ctx.fillPath()
ctx.restoreGState()

// Body: deep navy to near-black, lit from the top-left.
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()
ctx.drawLinearGradient(gradient([(0x2A3170, 0, 1), (0x151A3C, 0.45, 1), (0x080A18, 1, 1)]), start: CGPoint(x: 220, y: 924), end: CGPoint(x: 820, y: 100), options: [])

// Wallpaper-like light ribbons for depth.
for (i, alpha) in [(0, 0.20), (1, 0.12)] {
    let p = CGMutablePath()
    let off = CGFloat(i) * 120
    p.move(to: CGPoint(x: 60, y: 260 + off))
    p.addCurve(to: CGPoint(x: 980, y: 720 + off), control1: CGPoint(x: 420, y: 160 + off), control2: CGPoint(x: 560, y: 900 + off))
    ctx.addPath(p)
    ctx.setLineWidth(5)
    ctx.setStrokeColor(color(0x9AA6FF, alpha))
    ctx.strokePath()
}

// Blue bloom behind the mark.
ctx.drawRadialGradient(gradient([(0x3D78FF, 0, 0.62), (0x2A5BE8, 0.35, 0.28), (0x1A2A7A, 1, 0)]), startCenter: CGPoint(x: 520, y: 500), startRadius: 0, endCenter: CGPoint(x: 520, y: 500), endRadius: 400, options: [])

// Glass sheen across the top half.
let sheen = CGMutablePath()
sheen.move(to: CGPoint(x: 100, y: 924))
sheen.addLine(to: CGPoint(x: 924, y: 924))
sheen.addLine(to: CGPoint(x: 924, y: 640))
sheen.addCurve(to: CGPoint(x: 100, y: 560), control1: CGPoint(x: 700, y: 520), control2: CGPoint(x: 360, y: 700))
sheen.closeSubpath()
ctx.saveGState()
ctx.addPath(sheen)
ctx.clip()
ctx.drawLinearGradient(gradient([(0xFFFFFF, 0, 0.13), (0xFFFFFF, 1, 0.0)]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
ctx.restoreGState()
ctx.restoreGState()

// Inner rim light.
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 3, dy: 3), cornerWidth: 183, cornerHeight: 183, transform: nil))
ctx.setLineWidth(6)
ctx.replacePathWithStrokedPath()
ctx.clip()
ctx.drawLinearGradient(gradient([(0xC9D3FF, 0, 0.55), (0x6B78C9, 0.5, 0.18), (0xFFFFFF, 1, 0.08)]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
ctx.restoreGState()

// The pointer mark: candy-gloss rounded triangle.
let a = CGPoint(x: 372, y: 752)
let b = CGPoint(x: 712, y: 510)
let c = CGPoint(x: 372, y: 268)
let tri = roundedTriangle(a, b, c, r: 46)

ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 70, color: color(0x3F7CFF, 0.95))
ctx.addPath(tri)
ctx.setFillColor(color(0x2F66F0))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tri)
ctx.clip()
ctx.drawLinearGradient(gradient([(0xB9D2FF, 0, 1), (0x6E9BFF, 0.32, 1), (0x3A72F6, 0.62, 1), (0x2350D6, 1, 1)]), start: CGPoint(x: 450, y: 752), end: CGPoint(x: 560, y: 268), options: [])
// Specular highlight on the upper edge.
let hl = CGMutablePath()
hl.move(to: CGPoint(x: 395, y: 715))
hl.addLine(to: CGPoint(x: 640, y: 545))
hl.addCurve(to: CGPoint(x: 395, y: 560), control1: CGPoint(x: 560, y: 540), control2: CGPoint(x: 470, y: 520))
hl.closeSubpath()
ctx.addPath(hl)
ctx.clip()
ctx.drawLinearGradient(gradient([(0xFFFFFF, 0, 0.75), (0xFFFFFF, 1, 0.05)]), start: CGPoint(x: 420, y: 715), end: CGPoint(x: 470, y: 540), options: [])
ctx.restoreGState()

// Thin dark rim on the triangle, like the candy buttons.
ctx.saveGState()
ctx.addPath(tri)
ctx.setLineWidth(5)
ctx.setStrokeColor(color(0x1A2380, 0.85))
ctx.strokePath()
ctx.restoreGState()

// Small sparkle top-right.
func sparkle(_ c: CGPoint, _ r: CGFloat, _ alpha: CGFloat) {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: c.x, y: c.y + r))
    p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: c)
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: c)
    p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: c)
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: c)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: color(0xBFD4FF, 0.9))
    ctx.addPath(p)
    ctx.setFillColor(color(0xFFFFFF, alpha))
    ctx.fillPath()
    ctx.restoreGState()
}
sparkle(CGPoint(x: 735, y: 735), 48, 0.95)
sparkle(CGPoint(x: 808, y: 650), 20, 0.7)

let image = ctx.makeImage()!

func write(_ px: Int, _ name: String) {
    let c2 = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c2.interpolationQuality = .high
    c2.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
    let rep = NSBitmapImageRep(cgImage: c2.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}

for (px, name) in [(16, "icon_16x16.png"), (32, "icon_16x16@2x.png"), (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
                   (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"), (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
                   (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png")] {
    write(px, name)
}
print("ok")
