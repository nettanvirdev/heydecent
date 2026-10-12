import AppKit
import SwiftUI

/// Borderless panel that can sit over the menu bar and pass clicks through
/// everywhere except its interactive regions.
final class FloatingPanel: NSPanel {
    var allowsKey = false

    init(frame: NSRect, level: NSWindow.Level, nonActivating: Bool = true) {
        var style: NSWindow.StyleMask = [.borderless, .fullSizeContentView]
        if nonActivating { style.insert(.nonactivatingPanel) }
        super.init(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Size of the hardware notch (or a stand-in on screens without one).
struct NotchMetrics {
    let screen: NSScreen
    let size: CGSize
    let hasNotch: Bool

    static func current() -> NotchMetrics {
        let screens = NSScreen.screens
        let screen = screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? screens[0]
        let top = screen.safeAreaInsets.top
        if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - left.width - right.width
            return NotchMetrics(screen: screen, size: CGSize(width: width, height: top), hasNotch: true)
        }
        return NotchMetrics(screen: screen, size: CGSize(width: 185, height: 32), hasNotch: false)
    }
}

/// Shared geometry so views and hit-testing agree on where the notch shape is.
enum NotchLayout {
    static let canvasWidth: CGFloat = 1000
    static let homeBody = CGSize(width: 874, height: 560)
    static let earRadius: CGFloat = 6
    /// The setup cards that drop out of the notch (welcome home, permissions, all set).
    static let setupCardSize = CGSize(width: 470, height: 214)
    /// Text mode: the close/speaker row beside the notch, then the field clear of the notch's bottom edge.
    static func textModeHeight(_ notch: CGFloat) -> CGFloat { max(100, notch + 8 + 40 + 16) }
    /// The hover panel: Buddies and their files, or (without Buddies) recent questions.
    static var peekSize: CGSize { Features.buddies ? CGSize(width: 440, height: 477) : CGSize(width: 420, height: 330) }

    static func shapeSize(_ app: AppState, _ m: NotchMetrics) -> CGSize {
        let n = m.size
        switch app.notchMode {
        case .idle:
            if app.voice != .idle { return CGSize(width: n.width + 158, height: n.height) }
            if app.phase == .main, app.unreadCount > 0 { return CGSize(width: n.width + 70, height: n.height) }
            return n
        case .card:
            return setupCardSize
        case .textMode: return CGSize(width: 406, height: textModeHeight(n.height))
        case .peek: return peekSize
        case .home: return CGSize(width: homeBody.width, height: n.height + homeBody.height)
        }
    }

    static var canvasHeight: CGFloat { 40 + 600 + 40 }

    /// Interactive rect in canvas-local, top-left coordinates.
    static func hitRect(_ app: AppState, _ m: NotchMetrics) -> CGRect {
        let s = shapeSize(app, m)
        let pad: CGFloat = app.notchMode == .idle ? 2 : 0
        return CGRect(x: (canvasWidth - s.width) / 2 - earRadius - pad, y: 0, width: s.width + earRadius * 2 + pad * 2, height: s.height + pad)
    }
}

@MainActor
final class WindowRegistry {
    static let shared = WindowRegistry()

    private(set) var metrics = NotchMetrics.current()
    private var notchPanel: FloatingPanel!
    private var overlayPanel: FloatingPanel!
    private var topRightPanel: FloatingPanel!
    private var onboardingPanel: FloatingPanel!
    private var helperPanel: FloatingPanel!
    private var timer: Timer?
    private var hoverStart: TimeInterval?
    private var leaveStart: TimeInterval?
    private var clickMonitor: Any?
    private var localClickMonitor: Any?

    static let topRightSize = CGSize(width: 340, height: 760)
    static let onboardingSize = CGSize(width: 900, height: 760)
    static let helperSize = CGSize(width: 440, height: 160)

    private var screenFrame: NSRect { metrics.screen.frame }

    /// The cursor/drawing overlay. Screenshots for the brain leave it out (it would see its own bubble).
    var overlayWindowID: CGWindowID { CGWindowID(overlayPanel?.windowNumber ?? 0) }

    func setUp() {
        metrics = NotchMetrics.current()
        let app = AppState.shared

        // Notch
        let canvas = CGSize(width: NotchLayout.canvasWidth, height: NotchLayout.canvasHeight)
        notchPanel = FloatingPanel(frame: .zero, level: NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1))
        notchPanel.contentView = host(NotchRootView())
        notchPanel.setFrame(NSRect(x: screenFrame.midX - canvas.width / 2, y: screenFrame.maxY - canvas.height, width: canvas.width, height: canvas.height), display: true)
        notchPanel.orderFrontRegardless()

        // Cursor + drawing overlay (never takes clicks)
        overlayPanel = FloatingPanel(frame: screenFrame, level: NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3))
        overlayPanel.ignoresMouseEvents = true
        overlayPanel.contentView = host(CursorOverlayView())
        overlayPanel.setFrame(screenFrame, display: true)
        overlayPanel.orderFrontRegardless()

        // Agent stack + toast in the top-right corner
        let tr = Self.topRightSize
        topRightPanel = FloatingPanel(frame: .zero, level: .statusBar)
        topRightPanel.contentView = host(TopRightView())
        topRightPanel.setFrame(NSRect(x: screenFrame.maxX - tr.width, y: screenFrame.maxY - tr.height, width: tr.width, height: tr.height), display: true)
        topRightPanel.orderFrontRegardless()

        // Onboarding / tour window
        let ob = Self.onboardingSize
        onboardingPanel = FloatingPanel(frame: .zero, level: .floating, nonActivating: false)
        onboardingPanel.allowsKey = true
        onboardingPanel.contentView = host(OnboardingRootView())
        let visible = metrics.screen.visibleFrame
        onboardingPanel.setFrame(NSRect(x: visible.midX - ob.width / 2, y: visible.midY - ob.height / 2 + 10, width: ob.width, height: ob.height), display: true)


        // "Drag me into the list" helper
        helperPanel = FloatingPanel(frame: NSRect(origin: .zero, size: Self.helperSize), level: NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2))
        helperPanel.contentView = host(AccessibilityHelperView())

        applySharing(app.showInRecordings)

        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { _ in
            MainActor.assumeIsolated { WindowRegistry.shared.tick() }
        }
        RunLoop.main.add(timer!, forMode: .common)

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            MainActor.assumeIsolated { WindowRegistry.shared.handleOutsideClick() }
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WindowRegistry.shared.relayout() }
        }
    }

    private func host<V: View>(_ view: V) -> NSView {
        let hosting = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        return hosting
    }

    func relayout() {
        metrics = NotchMetrics.current()
        let canvas = CGSize(width: NotchLayout.canvasWidth, height: NotchLayout.canvasHeight)
        notchPanel.setFrame(NSRect(x: screenFrame.midX - canvas.width / 2, y: screenFrame.maxY - canvas.height, width: canvas.width, height: canvas.height), display: true)
        overlayPanel.setFrame(screenFrame, display: true)
        let tr = Self.topRightSize
        topRightPanel.setFrame(NSRect(x: screenFrame.maxX - tr.width, y: screenFrame.maxY - tr.height, width: tr.width, height: tr.height), display: true)
    }

    func applySharing(_ visible: Bool) {
        for panel in [notchPanel, overlayPanel, topRightPanel, onboardingPanel, helperPanel] {
            panel?.sharingType = visible ? .readOnly : .none
        }
    }

    // MARK: Show / hide

    func showOnboarding() {
        let ob = Self.onboardingSize
        let visible = metrics.screen.visibleFrame
        onboardingPanel.setFrame(NSRect(x: visible.midX - ob.width / 2, y: visible.midY - ob.height / 2 + 10, width: ob.width, height: ob.height), display: true)
        onboardingPanel.alphaValue = 1
        onboardingPanel.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func hideOnboarding() {
        onboardingPanel.orderOut(nil)
    }

    func showAccessibilityHelper(attempt: Int = 0) {
        let s = Self.helperSize
        if let frame = Self.systemSettingsFrame() {
            // Sit inside the bottom of the right-hand content pane.
            let x = frame.maxX - s.width - 14
            let y = frame.minY + 10
            helperPanel.setFrame(NSRect(x: x, y: y, width: s.width, height: s.height), display: true)
            helperPanel.orderFrontRegardless()
        } else if attempt < 20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard AppState.shared.showAccessibilityHelper else { return }
                WindowRegistry.shared.showAccessibilityHelper(attempt: attempt + 1)
            }
        } else {
            let v = metrics.screen.visibleFrame
            helperPanel.setFrame(NSRect(x: v.midX - s.width / 2, y: v.minY + 40, width: s.width, height: s.height), display: true)
            helperPanel.orderFrontRegardless()
        }
    }

    func hideAccessibilityHelper() {
        helperPanel.orderOut(nil)
    }

    /// Frame of the front System Settings window in AppKit coordinates.
    private static func systemSettingsFrame() -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for info in list {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  owner == "System Settings" || owner == "System Preferences",
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"], w > 300, h > 300
            else { continue }
            return NSRect(x: x, y: primaryHeight - y - h, width: w, height: h)
        }
        return nil
    }

    func focusNotch() {
        notchPanel.allowsKey = true
        NSApp.activate()
        notchPanel.makeKeyAndOrderFront(nil)
    }

    /// Circles the tour's progress dots ("you are here").
    func drawTourAnnotation() {
        let card = AppState.shared.onboardingCardSize
        let frame = onboardingPanel.frame
        let cardTop = frame.midY + card.height / 2
        let globalCenter = CGPoint(x: frame.midX, y: cardTop - 44)
        let local = toOverlay(globalCenter)
        CursorModel.shared.draw(around: local, radius: CGSize(width: 92, height: 24), label: "you are here")
    }

    /// Main-mode demo: circle the Buddy stack in the top-right corner (or the notch if empty).
    func drawDemoAnnotation() {
        let app = AppState.shared
        let f = topRightPanel.frame
        if !app.stackIDs.isEmpty, !app.stackCollapsed {
            let count = CGFloat(app.stackIDs.count)
            let top = f.maxY - 54 - 18 - 8          // below the collapse capsule
            let height = count * 40 + (count - 1) * 8
            let center = CGPoint(x: f.maxX - 24 - 21, y: top - height / 2)
            CursorModel.shared.draw(around: toOverlay(center), radius: CGSize(width: 34, height: height / 2 + 14), label: "your buddies")
        } else {
            let center = CGPoint(x: screenFrame.midX, y: screenFrame.maxY - metrics.size.height - 40)
            CursorModel.shared.draw(around: toOverlay(center), radius: CGSize(width: 110, height: 26), label: "i live up here")
        }
    }

    // MARK: Coordinates

    private func toOverlay(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y)
    }

    /// A global AppKit point in the cursor overlay's coordinates (top-left origin).
    func overlayLocal(_ p: CGPoint) -> CGPoint { toOverlay(p) }

    private func notchHitRectGlobal() -> NSRect {
        let r = NotchLayout.hitRect(AppState.shared, metrics)
        let f = notchPanel.frame
        return NSRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    private func topRightRectsGlobal() -> [NSRect] {
        let app = AppState.shared
        let f = topRightPanel.frame
        var rects: [NSRect] = []
        let stackCount = app.stackCollapsed ? 0 : app.stackIDs.count
        if !app.stackIDs.isEmpty {
            let h = 34 + CGFloat(stackCount) * 48 + 10
            rects.append(NSRect(x: f.maxX - 70, y: f.maxY - 52 - h, width: 70, height: h))
        }
        if app.toastAgentID != nil {
            let h: CGFloat = app.toastHistoryOpen ? 520 : 360
            rects.append(NSRect(x: f.maxX - 300, y: f.maxY - 60 - h, width: 300, height: h))
        }
        return rects
    }

    private func onboardingRectGlobal() -> NSRect {
        let s = AppState.shared.onboardingCardSize
        let f = onboardingPanel.frame
        return NSRect(x: f.midX - s.width / 2, y: f.midY - s.height / 2, width: s.width, height: s.height)
    }

    // MARK: Tick

    private func tick() {
        let app = AppState.shared
        let mouse = NSEvent.mouseLocation

        // Only touch the window server when click-through actually changes.
        setIgnores(notchPanel, !notchHitRectGlobal().contains(mouse))
        setIgnores(topRightPanel, !topRightRectsGlobal().contains { $0.contains(mouse) })
        if onboardingPanel.isVisible {
            setIgnores(onboardingPanel, !onboardingRectGlobal().contains(mouse) || app.onboardingFlyAway)
        }

        if !(app.notchMode == .home || app.notchMode == .textMode), notchPanel.allowsKey {
            notchPanel.allowsKey = false
        }

        // Companion cursor follows the pointer on the notch screen. Inclusive of the top
        // edge: `contains` excludes maxY, which froze the cursor right at the notch.
        if screenFrame.insetBy(dx: -1, dy: -1).contains(mouse) {
            CursorModel.shared.update(mouse: toOverlay(mouse))
        }

        // Over an open notch panel (peek, Settings, text box) the real pointer is enough.
        let overNotch = app.notchMode != .idle && notchHitRectGlobal().contains(mouse)
        if CursorModel.shared.overNotch != overNotch {
            withAnimation(.easeOut(duration: 0.15)) { CursorModel.shared.overNotch = overNotch }
        }

        updatePeek(mouse: mouse)
        app.tick()
    }

    private func setIgnores(_ panel: NSPanel, _ ignore: Bool) {
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
    }

    private func updatePeek(mouse: CGPoint) {
        let app = AppState.shared
        let now = ProcessInfo.processInfo.systemUptime
        guard app.phase == .main else { return }

        switch app.notchMode {
        case .idle:
            leaveStart = nil
            guard app.quickPeek, app.voice == .idle else { hoverStart = nil; return }
            let n = metrics.size
            let hot = NSRect(x: screenFrame.midX - n.width / 2 - 40, y: screenFrame.maxY - n.height - 2, width: n.width + 80, height: n.height + 4)
            if hot.contains(mouse) {
                if hoverStart == nil { hoverStart = now }
                if let s = hoverStart, now - s > 0.15 {
                    hoverStart = nil
                    app.openPeek()
                }
            } else {
                hoverStart = nil
            }
        case .peek:
            hoverStart = nil
            if notchHitRectGlobal().insetBy(dx: -14, dy: -14).contains(mouse) {
                leaveStart = nil
            } else {
                if leaveStart == nil { leaveStart = now }
                if let s = leaveStart, now - s > 0.35 {
                    leaveStart = nil
                    app.closePeek()
                }
            }
        case .home:
            hoverStart = nil
            // Conversations fold back into the notch once the pointer leaves; Settings stays open
            // (you may be copying something from another app to paste in).
            guard collapsesOnLeave(app) else { leaveStart = nil; return }
            if notchHitRectGlobal().insetBy(dx: -14, dy: -14).contains(mouse) {
                leaveStart = nil
            } else {
                if leaveStart == nil { leaveStart = now }
                if let s = leaveStart, now - s > 0.6 {
                    leaveStart = nil
                    app.closeHome()
                }
            }
        default:
            hoverStart = nil
            leaveStart = nil
        }
    }

    /// The Home window folds away on its own only for conversations, and never with a dialog up.
    private func collapsesOnLeave(_ app: AppState) -> Bool {
        guard app.modal == nil else { return false }
        switch app.homeRoute {
        case .settings: return false
        case .agent: return Features.buddies   // without Buddies this shows Settings
        case .chat, .session: return true
        }
    }

    private func handleOutsideClick() {
        let app = AppState.shared
        let mouse = NSEvent.mouseLocation
        guard !notchHitRectGlobal().contains(mouse) else { return }
        switch app.notchMode {
        // Settings stays open while you work in other apps (to copy something, say) and closes
        // with ✕ or Esc; conversations close like the peek.
        case .home: if collapsesOnLeave(app) { app.closeHome() }
        case .textMode: app.closeTextMode()
        case .peek: app.closePeek()
        default: break
        }
    }
}

extension NSOpenPanel {
    /// Runs the picker above HeyDecent's floating panels (Settings, the notch, the cursor overlay),
    /// which otherwise sit on top of it and swallow the clicks.
    @MainActor
    func runAboveHeyDecent() -> NSApplication.ModalResponse {
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 5)
        NSApp.activate(ignoringOtherApps: true)
        return runModal()
    }
}
