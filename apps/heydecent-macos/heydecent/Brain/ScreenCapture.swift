import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// A screenshot ready to send: downscaled JPEG plus what's needed to map the brain's
/// pixel coordinates back onto the screen.
nonisolated struct Screenshot: Sendable {
    var jpeg: Data
    var pixelWidth: Int
    var pixelHeight: Int
    /// Mouse position in screenshot pixels.
    var mouse: CGPoint?
    /// A sharp close-up of what the user circled (full resolution), if they drew a loop.
    var closeUp: Data?
    var frontApp: String?
    /// True when the captured display is the one HeyDecent draws on.
    var canPoint: Bool
    /// The captured display's frame in AppKit global coordinates (points).
    var screenFrame: CGRect
    /// The words on screen in screenshot pixels, read on-device in the background (for snapping marks).
    var text: ScreenText?

    /// Screenshot pixels → overlay-local points (top-left origin), the space `CursorModel` uses.
    func overlayPoint(x: Double, y: Double) -> CGPoint {
        CGPoint(x: x * screenFrame.width / Double(pixelWidth), y: y * screenFrame.height / Double(pixelHeight))
    }

    func overlayLength(_ px: Double) -> CGFloat { px * screenFrame.width / Double(pixelWidth) }

    /// Screenshot pixels → AppKit global coordinates (points, bottom-left origin).
    func globalPoint(x: Double, y: Double) -> CGPoint {
        let p = overlayPoint(x: x, y: y)
        return CGPoint(x: screenFrame.minX + p.x, y: screenFrame.maxY - p.y)
    }

    /// A rect in AppKit global coordinates → screenshot pixels (top-left origin).
    func pixelRect(global r: CGRect) -> CGRect {
        let kx = Double(pixelWidth) / screenFrame.width, ky = Double(pixelHeight) / screenFrame.height
        return CGRect(x: (r.minX - screenFrame.minX) * kx, y: (screenFrame.maxY - r.maxY) * ky,
                      width: r.width * kx, height: r.height * ky)
    }
}

/// The raw capture, taken the moment the talk keys go down (so it's ready when they come up).
nonisolated struct RawCapture: @unchecked Sendable {
    var image: CGImage
    var screenFrame: CGRect
    var mouse: CGPoint      // AppKit global
    var canPoint: Bool
    var frontApp: String?
}

enum ScreenCapture {
    /// Longest side of the image sent to the brain. Bigger = sharper small icons and text (so marks land
    /// closer) but a slower first word; 1280 stays under the size the API would scale down again.
    static let maxSide: CGFloat = 1280
    /// The API shrinks images over about 1.15 megapixels, which would throw the brain's coordinates off.
    static let maxPixels: CGFloat = 1_150_000

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    private static var cachedContent: (SCShareableContent, Date)?

    /// Captures the display under the mouse without HeyDecent's own windows. Nil without permission.
    static func grab(frontApp: String?) async -> RawCapture? {
        guard hasPermission else { return nil }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return nil }
        let displayID = CGDirectDisplayID(number.uint32Value)
        let overlayScreen = WindowRegistry.shared.metrics.screen
        let canPoint = screen == overlayScreen

        do {
            let content = try await shareableContent()
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
            // The brain sees the screen as the user does (including HeyDecent's cards and Settings),
            // minus the cursor overlay with its bubble and drawings.
            let overlayID = WindowRegistry.shared.overlayWindowID
            let hidden = content.windows.filter { $0.windowID == overlayID }
            let filter = SCContentFilter(display: display, excludingWindows: hidden)
            let config = SCStreamConfiguration()
            let frame = screen.frame
            // Full resolution: the brain gets a 1280-px copy, and a sharp close-up of anything circled.
            let scale = screen.backingScaleFactor
            config.width = Int(frame.width * scale)
            config.height = Int(frame.height * scale)
            config.showsCursor = false
            config.ignoreShadowsDisplay = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return RawCapture(image: image, screenFrame: frame, mouse: mouse, canPoint: canPoint, frontApp: frontApp)
        } catch {
            cachedContent = nil
            return nil
        }
    }

    private static func shareableContent() async throws -> SCShareableContent {
        if let (content, at) = cachedContent, Date().timeIntervalSince(at) < 20 { return content }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cachedContent = (content, Date())
        return content
    }

    /// Warms the shareable-content cache so the next grab is quicker.
    static func warmUp() {
        guard hasPermission else { return }
        Task { _ = try? await shareableContent() }
    }

    /// Downscales the capture for the brain, draws the user's loop (overlay-local points) on it,
    /// and cuts a full-resolution close-up of the loop's area.
    nonisolated static func finalize(_ raw: RawCapture, loop: [CGPoint]) async -> Screenshot? {
        await Task.detached(priority: .userInitiated) {
            let full = raw.image
            let frame = raw.screenFrame
            let landscape = frame.width >= frame.height
            var w = Int((landscape ? maxSide : maxSide * frame.width / frame.height).rounded())
            var h = Int((landscape ? maxSide * frame.height / frame.width : maxSide).rounded())
            if CGFloat(w * h) > maxPixels {
                let k = (maxPixels / CGFloat(w * h)).squareRoot()
                w = Int(CGFloat(w) * k); h = Int(CGFloat(h) * k)
            }
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
            else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
            let hasLoop = raw.canPoint && loop.count > 3
            if hasLoop {
                let sx = CGFloat(w) / frame.width, sy = CGFloat(h) / frame.height
                // Overlay points are top-left origin; CGContext is bottom-left.
                let path = CGMutablePath()
                path.addLines(between: loop.map { CGPoint(x: $0.x * sx, y: CGFloat(h) - $0.y * sy) })
                path.closeSubpath()
                ctx.setStrokeColor(CGColor(red: 0.16, green: 0.45, blue: 1, alpha: 1))
                ctx.setLineWidth(max(4, CGFloat(w) / 300))
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
            }
            guard let small = ctx.makeImage(), let jpeg = encodeJPEG(small, quality: 0.72) else { return nil }

            // Close-up: the loop's bounds plus a margin, at full resolution (capped at 1024 px).
            var closeUp: Data?
            if hasLoop {
                let xs = loop.map(\.x), ys = loop.map(\.y)
                var box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                let pad = max(24, max(box.width, box.height) * 0.18)
                box = box.insetBy(dx: -pad, dy: -pad)
                if box.width < 160 { box = box.insetBy(dx: -(160 - box.width) / 2, dy: 0) }
                if box.height < 120 { box = box.insetBy(dx: 0, dy: -(120 - box.height) / 2) }
                box = box.intersection(CGRect(origin: .zero, size: frame.size))
                let px = CGFloat(full.width) / frame.width
                let crop = CGRect(x: box.minX * px, y: box.minY * px, width: box.width * px, height: box.height * px).integral
                if !crop.isEmpty, let cut = full.cropping(to: crop) {
                    let longSide = max(cut.width, cut.height)
                    if longSide > Int(maxSide) {
                        let k = maxSide / CGFloat(longSide)
                        let cw = Int(CGFloat(cut.width) * k), ch = Int(CGFloat(cut.height) * k)
                        if let c2 = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
                            c2.interpolationQuality = .high
                            c2.draw(cut, in: CGRect(x: 0, y: 0, width: cw, height: ch))
                            closeUp = c2.makeImage().flatMap { encodeJPEG($0, quality: 0.8) }
                        }
                    } else {
                        closeUp = encodeJPEG(cut, quality: 0.8)
                    }
                }
            }

            let m = raw.mouse
            let local = CGPoint(x: m.x - frame.minX, y: frame.maxY - m.y)
            let mousePx = CGPoint(x: local.x * CGFloat(w) / frame.width, y: local.y * CGFloat(h) / frame.height)
            let inside = local.x >= 0 && local.y >= 0 && local.x <= frame.width && local.y <= frame.height
            return Screenshot(jpeg: jpeg, pixelWidth: w, pixelHeight: h, mouse: inside ? mousePx : nil, closeUp: closeUp,
                              frontApp: raw.frontApp, canPoint: raw.canPoint, screenFrame: frame,
                              text: raw.canPoint ? ScreenText.read(full, width: w, height: h) : nil)
        }.value
    }

    nonisolated static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
