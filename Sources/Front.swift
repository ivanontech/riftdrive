import Cocoa

/// Shows one of riftdrive's own windows where the person can see it.
/// The floating panel never makes riftdrive the active app, so an ordinary window would otherwise
/// open behind whatever is in front, and the click would seem to do nothing.
@MainActor enum Front {
    static weak var panel: NSWindow?
    static func show(_ w: NSWindow?) {
        guard let w else { return }
        // The panel floats above, so keep the window clear of it.
        if let p = panel, p !== w, p.isVisible, let area = (p.screen ?? NSScreen.main)?.visibleFrame, w.frame.intersects(p.frame.insetBy(dx: -8, dy: -8)) {
            let right = p.frame.maxX + 16, left = p.frame.minX - 16 - w.frame.width
            if right + w.frame.width <= area.maxX { w.setFrameOrigin(NSPoint(x: right, y: w.frame.minY)) } else if left >= area.minX { w.setFrameOrigin(NSPoint(x: left, y: w.frame.minY)) }
        }
        NSApp.activate(); w.makeKeyAndOrderFront(nil); w.orderFrontRegardless()
    }
}
