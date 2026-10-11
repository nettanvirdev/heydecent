import AppKit
import CoreGraphics

// Renders the HeyDecent app icon (the bird, shared with the Windows app) on a white
// macOS-style rounded square, at 1024×1024, and writes every macOS icon size.
// The bird is redrawn as vectors from the Windows `assets/icon.png` (256 px) so it stays crisp.
//
//   swiftc -O render-bird-icon.swift -o render && ./render <AppIcon.appiconset dir> [preview.png]

let outDir = CommandLine.arguments[1]
let previewPath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
let S: CGFloat = 1024

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func gradient(_ stops: [(UInt32, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { color($0.0) } as CFArray, locations: stops.map { $0.1 })!
}

/// Smooth closed path through points (Catmull-Rom → cubic Béziers).
func smoothPath(_ pts: [CGPoint], closed: Bool = true) -> CGMutablePath {
    let p = CGMutablePath()
    let n = pts.count
    p.move(to: pts[0])
    for i in 0..<(closed ? n : n - 1) {
        let p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
        let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
        let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
        p.addCurve(to: p2, control1: c1, control2: c2)
    }
    if closed { p.closeSubpath() }
    return p
}

func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, angle: CGFloat = 0) -> CGPath {
    var t = CGAffineTransform(translationX: cx, y: cy).rotated(by: angle * .pi / 180)
    return CGPath(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2), transform: &t)
}

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setAllowsAntialiasing(true)
ctx.interpolationQuality = .high

// MARK: White rounded square (macOS grid: 824 body, soft shadow)

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: color(0x000000, 0.28))
ctx.addPath(squircle)
ctx.setFillColor(color(0xFFFFFF))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()
// Paper white with the faintest cool falloff toward the bottom.
ctx.drawLinearGradient(gradient([(0xFFFFFF, 0), (0xFFFFFF, 0.55), (0xF2F0F8, 1)]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

// Hairline edge so the tile holds its shape on white backgrounds.
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1, dy: 1), cornerWidth: 185, cornerHeight: 185, transform: nil))
ctx.setStrokeColor(color(0x000000, 0.06))
ctx.setLineWidth(2)
ctx.strokePath()
ctx.restoreGState()

// MARK: The bird, drawn in the source icon's 256-px space (y down)

let scale: CGFloat = 2.3
let birdCenter = CGPoint(x: 123.5, y: 144)        // the round body sits dead center; tufts and beak spill out
let canvasCenter = CGPoint(x: 512, y: 512)

ctx.saveGState()
ctx.translateBy(x: canvasCenter.x - birdCenter.x * scale, y: canvasCenter.y + birdCenter.y * scale)
ctx.scaleBy(x: scale, y: -scale)

let bodyCenter = CGPoint(x: 123.5, y: 144.0)
let bodyR: CGFloat = 87.6
let bodyPath = ellipse(bodyCenter.x, bodyCenter.y, bodyR, bodyR)

// Tufts (behind the body): two leaves on the crown.
let tuftLeft = smoothPath([
    CGPoint(x: 130.6, y: 5.6), CGPoint(x: 122.6, y: 8.4), CGPoint(x: 113.9, y: 12.5), CGPoint(x: 106.8, y: 18.5),
    CGPoint(x: 101.3, y: 26.5), CGPoint(x: 98.4, y: 34.5), CGPoint(x: 97.6, y: 42.5), CGPoint(x: 98.2, y: 50.5),
    CGPoint(x: 100.4, y: 58.5), CGPoint(x: 104, y: 72), CGPoint(x: 116, y: 80), CGPoint(x: 127.4, y: 70),
    CGPoint(x: 127.2, y: 50), CGPoint(x: 126.3, y: 36), CGPoint(x: 126.7, y: 24), CGPoint(x: 128.3, y: 13),
])
let tuftRight = smoothPath([
    CGPoint(x: 177.3, y: 25.4), CGPoint(x: 172.3, y: 28.5), CGPoint(x: 167.2, y: 32.5), CGPoint(x: 161.2, y: 38.5),
    CGPoint(x: 157.1, y: 44.5), CGPoint(x: 154.1, y: 50.5), CGPoint(x: 151.7, y: 56.5), CGPoint(x: 149, y: 76),
    CGPoint(x: 137, y: 78), CGPoint(x: 131.2, y: 58), CGPoint(x: 131.5, y: 48.5), CGPoint(x: 134.7, y: 42.5),
    CGPoint(x: 139.6, y: 36.5), CGPoint(x: 144.6, y: 32.5), CGPoint(x: 150.9, y: 28.5), CGPoint(x: 158, y: 25.6),
    CGPoint(x: 167.5, y: 23.6),
])
for tuft in [tuftLeft, tuftRight] {
    ctx.saveGState()
    ctx.addPath(tuft)
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0xE2CFFD, 0), (0xD7C0FD, 1)]), start: CGPoint(x: 0, y: 5), end: CGPoint(x: 0, y: 60), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// Soft lilac shadow under the body, onto the white tile.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -9), blur: 22, color: color(0x6B3FD1, 0.30))
ctx.addPath(bodyPath)
ctx.setFillColor(color(0x9466EA))
ctx.fillPath()
ctx.restoreGState()

// Body: lit from the top-left.
ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
ctx.drawLinearGradient(gradient([(0xB194F4, 0), (0x9B74EC, 0.5), (0x8450E2, 1)]), start: CGPoint(x: 92, y: 56), end: CGPoint(x: 150, y: 232), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// Belly.
ctx.saveGState()
ctx.addPath(ellipse(140.2, 170.9, 64.6, 48.3, angle: 7.2))
ctx.clip()
ctx.drawLinearGradient(gradient([(0xEEEBFE, 0), (0xE6E1FE, 0.6), (0xDDD5FD, 1)]), start: CGPoint(x: 0, y: 122), end: CGPoint(x: 0, y: 219), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()
ctx.restoreGState()

// Cheek: a soft pill.
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: CGRect(x: 150.1 - 16.6, y: 165.4 - 9.6, width: 33.2, height: 19.2), cornerWidth: 9.6, cornerHeight: 9.6, transform: nil))
ctx.setFillColor(color(0xF9AFD5))
ctx.fillPath()
ctx.restoreGState()

// Beak (sits on the body's edge).
let beak = smoothPath([
    CGPoint(x: 203.5, y: 136.6), CGPoint(x: 214, y: 137.3), CGPoint(x: 222.1, y: 138.5), CGPoint(x: 229.1, y: 140.5),
    CGPoint(x: 235.0, y: 142.5), CGPoint(x: 239.0, y: 144.5), CGPoint(x: 242.1, y: 146.5), CGPoint(x: 244.6, y: 148.6),
    CGPoint(x: 246.0, y: 151.5), CGPoint(x: 245.4, y: 154.6), CGPoint(x: 243.4, y: 156.6), CGPoint(x: 240.3, y: 158.5),
    CGPoint(x: 237.1, y: 160.5), CGPoint(x: 232.1, y: 162.5), CGPoint(x: 226.1, y: 164.5), CGPoint(x: 217.1, y: 166.3),
    CGPoint(x: 204.5, y: 167.2), CGPoint(x: 203.8, y: 162.5), CGPoint(x: 206.4, y: 156.5), CGPoint(x: 207.2, y: 151.5),
    CGPoint(x: 206.4, y: 145.5), CGPoint(x: 204.6, y: 140.5),
])
ctx.saveGState()
ctx.addPath(beak)
ctx.clip()
ctx.drawLinearGradient(gradient([(0xFDBB78, 0), (0xFBAE68, 0.5), (0xF59C55, 1)]), start: CGPoint(x: 0, y: 136), end: CGPoint(x: 0, y: 168), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

// Eye with a highlight.
ctx.addPath(ellipse(163.8, 124.1, 18.3, 18.3))
ctx.setFillColor(color(0x161B22))
ctx.fillPath()
ctx.addPath(ellipse(172.4, 118.2, 5.6, 5.6))
ctx.setFillColor(color(0xFFFFFF))
ctx.fillPath()

ctx.restoreGState()

// MARK: Output

let image = ctx.makeImage()!

func write(_ px: Int, _ path: String) {
    let c2 = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c2.interpolationQuality = .high
    c2.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
    let rep = NSBitmapImageRep(cgImage: c2.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

for (px, name) in [(16, "icon_16x16.png"), (32, "icon_16x16@2x.png"), (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
                   (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"), (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
                   (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png")] {
    write(px, "\(outDir)/\(name)")
}
if let previewPath { write(1024, previewPath) }
print("ok")
