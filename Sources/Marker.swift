import Cocoa

/// The riftdrive control pointer, drawn from its own vector artwork.
/// Hollow: "here, if you confirm". Filled with its wake: riftdrive is acting. It marks a place; it is not proof of a click.
@MainActor final class Marker {
    final class Art: NSView {
        var acting = false, words = "", flipX = false, flipY = false
        /// About the size of the system pointer. It was three times that and carried a name tag; while it works there is nothing to read now.
        static let side: CGFloat = 22, unit = side / 56, tip = CGPoint(x: 5.4, y: 50.6), tagHeight: CGFloat = 18
        static let fold = NSColor(srgbRed: 0.2, green: 0.21, blue: 0.23, alpha: 1), ink = NSColor(srgbRed: 0.02, green: 0.025, blue: 0.035, alpha: 1)
        static let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white, .kern: 0.2]
        /// The window it needs: the dart alone, or with the words of a question beside it.
        static func size(_ words: String) -> NSSize {
            guard !words.isEmpty else { return NSSize(width: side + 4, height: side + 4) }
            let w = ceil((words as NSString).size(withAttributes: label).width) + 16
            return NSSize(width: side + 4 + min(w, 200), height: side + 4)
        }
        override var isFlipped: Bool { true }
        private func shape(_ pts: [(CGFloat, CGFloat)], _ origin: CGPoint) -> NSBezierPath {
            let p = NSBezierPath()
            for (i, q) in pts.enumerated() {
                // The hotspot is the origin; mirroring keeps it in place.
                let x = (q.0 - Self.tip.x) * Self.unit * (flipX ? -1 : 1), y = (q.1 - Self.tip.y) * Self.unit * (flipY ? -1 : 1), v = CGPoint(x: origin.x + x, y: origin.y + y)
                if i == 0 { p.move(to: v) } else { p.line(to: v) }
            }
            p.close(); p.lineJoinStyle = .miter; p.miterLimit = 8; return p
        }
        override func draw(_ dirty: NSRect) {
            let o = CGPoint(x: flipX ? bounds.maxX - 1 : 1, y: flipY ? 1 : bounds.maxY - 1)
            // A folded dart that dives down-left, so it is not taken for the system arrow, which points up-left and is black and white.
            // Black, as the owner asked, with one half a shade lighter so the fold shows, and a hairline of white around it so it reads on any page.
            // Hard corners, no shadow, no glow.
            // Slimmer than before and with a shallower notch, so the point at the spot is the sharpest corner and there is no doubt where it points.
            let dart = shape([(10, 46), (41.12, 31.86), (29.45, 26.55), (24.14, 14.88)], o), left = shape([(10, 46), (29.45, 26.55), (24.14, 14.88)], o), right = shape([(10, 46), (41.12, 31.86), (29.45, 26.55)], o)
            Self.ink.setStroke(); dart.lineWidth = 3.8; dart.stroke(); NSColor.white.setStroke(); dart.lineWidth = 2.4; dart.stroke()   // the white edge is what shows on a black page
            if acting {
                Self.fold.setFill(); left.fill(); Self.ink.setFill(); right.fill()
            } else {
                // A question: hollow. "Here, if you say yes."
                NSColor.white.setFill(); dart.fill(); Self.ink.setStroke(); dart.lineWidth = 1.2; dart.stroke()
            }
            guard !words.isEmpty else { return }
            let text = NSAttributedString(string: words, attributes: Self.label), size = text.size()
            let w = min(ceil(size.width) + 16, bounds.width - Self.side - 4), box = NSRect(x: flipX ? bounds.maxX - Self.side - 4 - w : Self.side + 4, y: flipY ? bounds.maxY - Self.tagHeight : 0, width: w, height: Self.tagHeight).insetBy(dx: 0.5, dy: 0.5)
            Self.ink.setFill(); box.fill(); NSColor.white.setStroke(); let edge = NSBezierPath(rect: box); edge.lineWidth = 1; edge.stroke()
            text.draw(with: NSRect(x: box.minX + 7, y: box.minY + 2.5, width: w - 12, height: 13), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
    private let art = Art()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Art.size("")), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]; p.sharingType = .readOnly   // visible over Screen Sharing; riftdrive leaves its own windows out when it reads
        art.setAccessibilityElement(false); p.setAccessibilityElement(false); p.contentView = art; return p
    }()
    /// `at` is in global screen points measured from the top left, as Accessibility gives them.
    func show(at: CGPoint, acting: Bool, tag: String) {
        guard let first = NSScreen.screens.first else { return }
        let p = CGPoint(x: at.x, y: first.frame.maxY - at.y)
        guard let area = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) })?.frame else { hide(); return }
        let size = Art.size(tag)
        art.acting = acting; art.words = tag; art.flipX = p.x + size.width + 2 > area.maxX; art.flipY = p.y + size.height + 2 > area.maxY
        // Two points clear of the exact spot, so the check of what is under it still sees the app.
        panel.setFrame(NSRect(origin: NSPoint(x: art.flipX ? p.x - size.width - 2 : p.x + 2, y: art.flipY ? p.y - size.height - 2 : p.y + 2), size: size), display: false)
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
