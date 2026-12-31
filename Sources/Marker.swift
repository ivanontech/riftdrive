import Cocoa

/// The riftdrive control pointer, drawn from its own vector artwork.
/// Hollow: "here, if you confirm". Filled with its wake: riftdrive is acting. It marks a place; it is not proof of a click.
@MainActor final class Marker {
    final class Art: NSView {
        var acting = false, words = "", flipX = false, flipY = false
        static let side: CGFloat = 58, unit = side / 56, tip = CGPoint(x: 5.4, y: 50.6)
        override var isFlipped: Bool { true }
        private func shape(_ pts: [(CGFloat, CGFloat)], _ origin: CGPoint) -> NSBezierPath {
            let p = NSBezierPath()
            for (i, q) in pts.enumerated() {
                // The hotspot is the origin; mirroring keeps it in place.
                let x = (q.0 - Self.tip.x) * Self.unit * (flipX ? -1 : 1), y = (q.1 - Self.tip.y) * Self.unit * (flipY ? -1 : 1), v = CGPoint(x: origin.x + x, y: origin.y + y)
                if i == 0 { p.move(to: v) } else { p.line(to: v) }
            }
            p.close(); p.lineJoinStyle = .miter; p.miterLimit = 6; return p
        }
        override func draw(_ dirty: NSRect) {
            let o = CGPoint(x: flipX ? bounds.maxX - 1 : 1, y: flipY ? 1 : bounds.maxY - 1)
            let ink = NSColor(srgbRed: 0.02, green: 0.025, blue: 0.035, alpha: 1), bright = NSColor(srgbRed: 0.13, green: 0.14, blue: 0.155, alpha: 1), deep = ink
            // Black, like the system arrow, so shape carries the difference: it dives down-left, is folded, about three times as large, has a wake and a name.
            let dart = shape([(10, 46), (41.47, 33.63), (25.56, 30.44), (22.37, 14.53)], o), wake = shape([(31.07, 24.93), (42.26, 27.17), (45.45, 23.99), (34.25, 21.75), (32.01, 10.55), (28.83, 13.73)], o)
            for (color, width) in [(ink, 5.2 as CGFloat), (NSColor.white, 3.8)] { color.setStroke(); for p in acting ? [dart, wake] : [dart] { p.lineWidth = width * Self.unit; p.stroke() } }
            if acting {
                bright.setFill(); shape([(10, 46), (25.56, 30.44), (22.37, 14.53)], o).fill(); shape([(31.07, 24.93), (34.25, 21.75), (32.01, 10.55), (28.83, 13.73)], o).fill()
                deep.setFill(); shape([(10, 46), (41.47, 33.63), (25.56, 30.44)], o).fill(); shape([(31.07, 24.93), (42.26, 27.17), (45.45, 23.99), (34.25, 21.75)], o).fill()
            } else {
                deep.setFill(); dart.fill()
                NSColor.white.setFill(); shape([(14.62, 41.38), (32.25, 34.45), (23.34, 32.66), (21.55, 23.75)], o).fill()
            }
            let text = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]), size = text.size()
            let w = min(size.width + 12, bounds.width - Self.side), box = NSRect(x: flipX ? bounds.maxX - Self.side - w : Self.side, y: flipY ? bounds.maxY - 20 : 0, width: w, height: 20).insetBy(dx: 0.5, dy: 0.5)
            (acting ? deep : ink).setFill(); box.fill(); NSColor.white.setStroke(); NSBezierPath(rect: box).stroke()
            text.draw(with: NSRect(x: box.minX + 6, y: box.minY + 3, width: w - 12, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
    private let art = Art()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 244, height: 76), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]; p.sharingType = .readOnly   // visible over Screen Sharing; riftdrive leaves its own windows out when it reads
        art.setAccessibilityElement(false); p.setAccessibilityElement(false); p.contentView = art; return p
    }()
    /// `at` is in global screen points measured from the top left, as Accessibility gives them.
    func show(at: CGPoint, acting: Bool, tag: String) {
        guard let first = NSScreen.screens.first else { return }
        let p = CGPoint(x: at.x, y: first.frame.maxY - at.y)
        guard let area = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) })?.frame else { hide(); return }
        art.acting = acting; art.words = tag; art.flipX = p.x + 246 > area.maxX; art.flipY = p.y + 78 > area.maxY
        // Two points clear of the exact spot, so the check of what is under it still sees the app.
        panel.setFrameOrigin(NSPoint(x: art.flipX ? p.x - 246 : p.x + 2, y: art.flipY ? p.y - 78 : p.y + 2))
        art.needsDisplay = true; panel.orderFrontRegardless()
    }
    private var timer: DispatchSourceTimer?, until = Double.infinity, shownAt = CGPoint.zero
    /// Stays beside the real pointer while riftdrive moves it. The system pointer itself is not changed.
    func follow(_ tag: String) {
        until = .infinity; shownAt = CGPoint(x: CGFloat.infinity, y: 0); step(tag); timer?.cancel()
        tick(120) { [weak self] in self?.step(tag) }
    }
    /// Strict, because macOS may stretch an ordinary timer in a background app, and the pointer would trail behind.
    private func tick(_ perSecond: Double, _ body: @escaping @MainActor () -> Void) {
        timer?.cancel(); let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        t.schedule(deadline: .now(), repeating: 1 / perSecond, leeway: .milliseconds(1)); t.setEventHandler { MainActor.assumeIsolated(body) }; t.resume(); timer = t
    }
    private func step(_ tag: String) { if let p = CGEvent(source: nil)?.location, p != shownAt { shownAt = p; show(at: p, acting: true, tag: tag) } }
    /// Ends a follow a moment later, so a quick click can still be noticed. The person's own movement ends it at once.
    func linger() {
        guard timer != nil else { hide(); return }
        let rest = CGEvent(source: nil)?.location ?? shownAt; until = ProcessInfo.processInfo.systemUptime + 0.6; timer?.cancel()
        tick(60) { [weak self] in
            guard let self else { return }
            let p = CGEvent(source: nil)?.location ?? rest
            if ProcessInfo.processInfo.systemUptime > self.until || hypot(p.x - rest.x, p.y - rest.y) > 3 { self.hide() }
        }
    }
    func hide() { timer?.cancel(); timer = nil; if panel.isVisible { panel.orderOut(nil) } }
    var frames: [NSRect] { panel.isVisible ? [panel.frame] : [] }
}
