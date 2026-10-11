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
    var frontApp: String?
    /// True when the captured display is the one HeyDecent draws on.
    var canPoint: Bool
    /// The captured display's frame in AppKit global coordinates (points).
    var screenFrame: CGRect

    /// Screenshot pixels → overlay-local points (top-left origin), the space `CursorModel` uses.
    func overlayPoint(x: Double, y: Double) -> CGPoint {
        CGPoint(x: x * screenFrame.width / Double(pixelWidth), y: y * screenFrame.height / Double(pixelHeight))
    }

    func overlayLength(_ px: Double) -> CGFloat { px * screenFrame.width / Double(pixelWidth) }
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
    /// Longest side of the image sent to the brain. Smaller = faster first word.
    static let maxSide: CGFloat = 1024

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
            // Long side = maxSide pixels, aspect kept.
            let landscape = frame.width >= frame.height
            let w = Int((landscape ? maxSide : maxSide * frame.width / frame.height).rounded())
            let h = Int((landscape ? maxSide * frame.height / frame.width : maxSide).rounded())
            config.width = w
            config.height = h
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

    /// Draws the user's loop (overlay-local points) onto the capture and encodes it.
    nonisolated static func finalize(_ raw: RawCapture, loop: [CGPoint]) async -> Screenshot? {
        await Task.detached(priority: .userInitiated) {
            let image = raw.image
            let w = image.width, h = image.height
            var output = image
            if raw.canPoint, loop.count > 3,
               let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                let sx = CGFloat(w) / raw.screenFrame.width, sy = CGFloat(h) / raw.screenFrame.height
                // Overlay points are top-left origin; CGContext is bottom-left.
                let path = CGMutablePath()
                path.addLines(between: loop.map { CGPoint(x: $0.x * sx, y: CGFloat(h) - $0.y * sy) })
                ctx.setStrokeColor(CGColor(red: 0.16, green: 0.45, blue: 1, alpha: 1))
                ctx.setLineWidth(max(4, CGFloat(w) / 320))
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
                if let composited = ctx.makeImage() { output = composited }
            }
            guard let jpeg = encodeJPEG(output, quality: 0.72) else { return nil }
            let m = raw.mouse
            let local = CGPoint(x: m.x - raw.screenFrame.minX, y: raw.screenFrame.maxY - m.y)
            let mousePx = CGPoint(x: local.x * CGFloat(w) / raw.screenFrame.width, y: local.y * CGFloat(h) / raw.screenFrame.height)
            let inside = local.x >= 0 && local.y >= 0 && local.x <= raw.screenFrame.width && local.y <= raw.screenFrame.height
            return Screenshot(jpeg: jpeg, pixelWidth: w, pixelHeight: h, mouse: inside ? mousePx : nil,
                              frontApp: raw.frontApp, canPoint: raw.canPoint, screenFrame: raw.screenFrame)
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
