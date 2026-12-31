import Cocoa

/// Words with a soft edge in the opposite color, so they stay readable without a panel.
final class EdgedLayout: NSLayoutManager {
    var edge: NSColor?
    override func drawGlyphs(forGlyphRange r: NSRange, at p: NSPoint) {
        if let edge, let c = NSGraphicsContext.current?.cgContext {
            c.saveGState(); c.setShadow(offset: .zero, blur: 3, color: edge.cgColor); for _ in 0..<5 { super.drawGlyphs(forGlyphRange: r, at: p) }; c.restoreGState()
        }
        super.drawGlyphs(forGlyphRange: r, at: p)
    }
}
/// How long an ordinary reply stays: time to read it at a calm pace, longer when it asks something. It is kept under Tasks > Review Conversations.
enum Fade {
    static func after(_ s: String) -> Double { min(60, max(8, 4 + Double(s.count) / 14 + (s.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") ? 8 : 0))) }
}
/// The reply, in its own small window so it can sit clear of the work. It never takes focus or covers Stop.
@MainActor final class ReplyPanel {
    static let width: CGFloat = 560
    /// Reply text in points. The owner picks in the menu; 18 unless chosen.
    static let sizes: [(String, Double)] = [("Standard", 15), ("Large", 18), ("Largest", 23)]
    static var size: CGFloat { let v = UserDefaults.standard.double(forKey: "replySize"); return v >= 12 && v <= 30 ? v : 18 }
    /// The tallest the words may get before they scroll: a good part of the screen, never all of it.
    var room: CGFloat { max(160, min(460, ((panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) * 0.5)) }
    let panel = DivePanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    var closed: (() -> Void)?
    private final class Root: NSView { override var isFlipped: Bool { true } }
    private let root = Root(), plate = Plate(radius: 16), words = NSTextView(), edges = EdgedLayout(), scroll = NSScrollView(), who = NSTextField(labelWithString: ""), cross = NSButton(), more = NSButton(), sources = [NSButton(), NSButton(), NSButton()]
    private var full = "", parts = Brief.Parts(), open = false, name = ""
    var spot: ((NSSize, NSPoint?) -> NSPoint)?
    private var placed: NSPoint?, held = false
    var shown: Bool { panel.isVisible }
    /// The owner is on it, selected something, opened More or dragged it.
    var inUse: Bool { noticeDrag(); return shown && (held || open || words.selectedRange().length > 0 || panel.frame.contains(NSEvent.mouseLocation)) }
    var tone = Tone.dark { didSet { if tone != oldValue { recolor() } } }
    /// 0: a panel only where the background needs it. 1: never. 2: always.
    static let backs = ["Panel Only Where Needed", "Never a Panel (Hard to Read on Busy Pages)", "Always a Panel"]
    private(set) var bare = false, glass = false
    private let pane = NSGlassEffectView()
    private var spread = NSRect.zero
    private var edged = false
    /// `edge`: a soft edge around the letters, for a background that is uneven or not known. A plain one needs none.
    /// `glass`: macOS draws the panel from what is behind it, so its shade follows the page. The app itself sees nothing of the page and needs no permission.
    func paint(_ t: Tone, bare b: Bool, edge e: Bool = false, glass g: Bool) {
        if g != glass {
            glass = g; plate.onGlass = g
            if g { plate.removeFromSuperview(); pane.contentView = plate; root.addSubview(pane) } else { pane.contentView = nil; pane.removeFromSuperview(); root.addSubview(plate) }
            place(spread)
        }
        paint(t, bare: b, edge: e)
    }
    private func place(_ r: NSRect) { spread = r; if glass { pane.frame = r; plate.frame = pane.bounds } else { plate.frame = r } }
    /// Glass is for the automatic panel. Not when macOS is set to more contrast or less transparency, and not when no panel is wanted.
    static func glassy(_ want: Int, bare: Bool, solid: Bool) -> Bool { want == 0 && !bare && !solid }
    func paint(_ t: Tone, bare b: Bool, edge e: Bool = false) { if b != bare || e != edged { bare = b; edged = e; tone = t; recolor() } else { tone = t } }
    /// Which one to use. `plain`: what is behind the reply, if a picture the owner already shares shows it.
    static func choose(_ want: Int, plain: Tone?, usual: Tone, solid: Bool) -> (tone: Tone, bare: Bool) {
        if solid || want == 2 { return (usual, false) }            // macOS is set to more contrast or less transparency
        if want == 1 { return (plain ?? usual, true) }
        return plain.map { ($0, true) } ?? (usual, false)
    }
    private func recolor() {
        plate.bare = bare; edges.edge = bare && edged ? tone.plate : nil; words.needsDisplay = true
        for v in [who, more] + sources as [NSView] { v.shadow = bare && edged ? { let s = NSShadow(); s.shadowColor = tone.plate; s.shadowBlurRadius = 3; s.shadowOffset = .zero; return s }() : nil }
        // The close button keeps a small disc of its own, so it can always be found and hit.
        cross.layer?.backgroundColor = bare ? tone.plate.withAlphaComponent(Tone.cover).cgColor : NSColor.clear.cgColor
        panel.appearance = tone.look; plate.tone = tone; words.textColor = tone.ink; who.textColor = tone.faint; cross.contentTintColor = tone.faint; for b in [more] + sources { b.contentTintColor = tone.link }
    }

    init() {
        panel.level = .floating; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false; panel.isRestorable = false; panel.becomesKeyOnlyIfNeeded = true
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false; panel.title = "riftdrive reply"; panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; panel.appearance = NSAppearance(named: .darkAqua); panel.contentView = root
        words.textContainer?.replaceLayoutManager(edges); cross.wantsLayer = true; cross.layer?.cornerRadius = 14
        words.isEditable = false; words.isSelectable = true; words.drawsBackground = false; words.font = .systemFont(ofSize: Self.size); words.textColor = NSColor(white: 0.96, alpha: 1)
        words.textContainerInset = .zero; words.isVerticallyResizable = true; words.textContainer?.widthTracksTextView = true
        scroll.documentView = words; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        who.font = .systemFont(ofSize: 12); who.textColor = NSColor(white: 0.66, alpha: 1); who.lineBreakMode = .byTruncatingMiddle
        cross.title = "✕"; cross.isBordered = false; cross.font = .systemFont(ofSize: 15); cross.contentTintColor = .secondaryLabelColor; cross.target = self; cross.action = #selector(closePressed); cross.setAccessibilityLabel("Close reply")
        for b in [more] + sources { b.isBordered = false; b.font = .systemFont(ofSize: 13, weight: .medium); b.lineBreakMode = .byTruncatingMiddle; b.target = self }
        more.action = #selector(morePressed); for b in sources { b.action = #selector(sourcePressed(_:)) }
        for v in [scroll, who, cross, more] + sources as [NSView] { plate.addSubview(v) }
        pane.cornerRadius = 16; pane.style = .regular; root.addSubview(plate); recolor()
    }
    /// Lays out the words and returns the size needed. `by` is the model named by the provider, or empty.
    @discardableResult func fill(_ whole: String, by: String, long: Bool = true) -> NSSize {
        if whole != full { open = false }
        full = whole; name = by; parts = Brief.cut(whole, long: long); return lay()
    }
    private func lay() -> NSSize {
        let text = open || parts.rest.isEmpty ? full : parts.short, by = name
        let wide = Self.width - 8 - 18 - 48                     // the last 48 belong to the close button
        let style = NSMutableParagraphStyle(); style.lineSpacing = 3; words.defaultParagraphStyle = style
        words.font = .systemFont(ofSize: Self.size); words.string = text
        if let s = words.textStorage { s.setAttributes([.font: NSFont.systemFont(ofSize: Self.size), .foregroundColor: tone.ink, .paragraphStyle: style], range: NSRange(location: 0, length: s.length)) }
        who.stringValue = by; who.isHidden = by.isEmpty; who.toolTip = by
        var tall: CGFloat = 0
        if let box = words.textContainer, let flow = words.layoutManager {
            words.frame.size.width = wide; box.size = NSSize(width: wide, height: CGFloat.greatestFiniteMagnitude); flow.ensureLayout(for: box)
            tall = min(room, max(24, ceil(flow.usedRect(for: box).height) + 2))
        }
        // One row below the words: the model's name on the left, More and the sources on the right.
        more.isHidden = parts.rest.isEmpty; more.title = open ? "Less" : "More"; more.setAccessibilityLabel(open ? "Show less" : "Show the full reply")
        let two = !by.isEmpty && !parts.links.isEmpty      // sources get their own row, so the model name stays readable
        var right = Self.width - 8 - 18; let row = 18 + tall + (two ? 24 : 0)
        for (n, b) in sources.enumerated() {
            b.isHidden = n >= parts.links.count; guard !b.isHidden else { continue }
            let u = parts.links[n]; b.title = (u.host ?? "source").replacingOccurrences(of: "www.", with: "") + " ↗"; b.toolTip = u.absoluteString; b.tag = n; b.setAccessibilityLabel("Open source \(u.host ?? "")")
            let w = min(150, ceil(b.intrinsicContentSize.width) + 6); right -= w; b.frame = NSRect(x: right, y: row, width: w, height: 20); right -= 8
        }
        if two { right = Self.width - 8 - 18 }
        if !more.isHidden { let w: CGFloat = 48; right -= w; more.frame = NSRect(x: right, y: 18 + tall, width: w, height: 20); right -= 8 }
        let footer = !by.isEmpty || !more.isHidden || !parts.links.isEmpty
        let size = NSSize(width: Self.width, height: tall + (footer ? 58 : 36) + (two ? 24 : 0))
        place(NSRect(x: 4, y: 4, width: size.width - 8, height: size.height - 8))
        scroll.frame = NSRect(x: 18, y: 14, width: wide + 6, height: tall); who.frame = NSRect(x: 18, y: 20 + tall, width: max(40, min(wide, right - 18)), height: 17); cross.frame = NSRect(x: plate.frame.width - 38, y: 8, width: 30, height: 28)
        words.scrollToBeginningOfDocument(nil); return size
    }
    func say(_ text: String, by: String, long: Bool = true, spot: @escaping (NSSize, NSPoint?) -> NSPoint) {
        self.spot = spot; cleared = nil
        guard !text.isEmpty else { panel.orderOut(nil); placed = nil; held = false; return }
        noticeDrag()
        let size = fill(text, by: by, long: long), to = held ? NSPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height) : spot(size, panel.isVisible ? panel.frame.origin : nil)
        go(NSRect(origin: to, size: size), glide: panel.isVisible); panel.orderFrontRegardless()
    }
    /// Steps aside while work goes on. Stays put while the owner is on it, has selected text, or has dragged it.
    func stepAside(_ spot: (NSSize, NSPoint?) -> NSPoint) {
        noticeDrag()
        guard panel.isVisible, !held, words.selectedRange().length == 0, !panel.frame.insetBy(dx: -10, dy: -10).contains(NSEvent.mouseLocation) else { return }
        let to = spot(panel.frame.size, panel.frame.origin)
        if hypot(to.x - panel.frame.minX, to.y - panel.frame.minY) > 2 { go(NSRect(origin: to, size: panel.frame.size), glide: true) }
    }
    private var cleared: NSRect?   // tried once for each place of the bar, so it cannot hop about when there is no room at all
    /// The bar or its question needs the place. That comes before where the owner put the reply, because Stop and Continue must be reachable.
    func makeWay(for r: NSRect, _ spot: (NSSize, NSPoint?) -> NSPoint) {
        guard panel.isVisible, cleared != r else { return }
        let at = NSRect(origin: moving ? placed ?? panel.frame.origin : panel.frame.origin, size: panel.frame.size)
        guard at.intersects(r) else { return }
        cleared = r; held = false; go(NSRect(origin: spot(at.size, nil), size: at.size), glide: true)
    }
    private func noticeDrag() { if let p = placed, panel.isVisible, hypot(p.x - panel.frame.minX, p.y - panel.frame.minY) > 3, !moving { held = true } }
    private var moving = false
    private func go(_ f: NSRect, glide: Bool) {
        placed = f.origin
        guard glide, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { panel.setFrame(f, display: true); return }
        moving = true
        NSAnimationContext.runAnimationGroup({ c in c.duration = 0.22; c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); panel.animator().setFrame(f, display: true) }) { [weak self] in MainActor.assumeIsolated { self?.moving = false } }
    }
    @objc private func morePressed() {
        open.toggle(); held = true; let size = lay()      // it grows downwards from where it is, inside the screen
        var f = NSRect(x: panel.frame.minX, y: panel.frame.maxY - size.height, width: size.width, height: size.height)
        if let s = panel.screen?.visibleFrame { f.origin.y = max(s.minY + 4, min(f.minY, s.maxY - f.height)) }
        go(f, glide: false)
    }
    /// Opens only what the owner clicked. The address is in the tooltip first.
    @objc private func sourcePressed(_ b: NSButton) { if parts.links.indices.contains(b.tag) { NSWorkspace.shared.open(parts.links[b.tag]) } }
    @objc private func closePressed() { closed?() }
}
