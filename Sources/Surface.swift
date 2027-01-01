import Cocoa

// The everyday surface: arrow, pill, one line of facts and, only when needed, bubbles.
// It decides nothing. The app hands it a DiveFace and it draws that; clicks go back through closures.

/// Everything the pill may claim, worked out from real state in one place.
struct DiveFace: Equatable {
    enum Button { case talk, stop, stopping }
    struct Facts {
        var listening = false, checking = false, starting = false, stopping = false
        var asking = "", assistant = "Claude", slow = false, connecting = false            // asking: the question already sent for
        var watching = false, recording = false, choosing = false
        var looking = "", acting = false, yielding = false, doing = "", yourTurn = false, paused = false, hint = ""            // looking: the app being read
        var level = 0.0, outcome = "", alert = ""                     // level: microphone input, 0 to 1
        var steps = true                                              // the owner wants to watch it work: the task, each step, their own words
        var hearing = ""                                              // the owner's words as they are heard
        var task = ""                                                 // what is being worked on, in the owner's words
    }
    var aloud: String?
    var button = Button.talk, label = "Talk", line = "", micOn = false, level = 0.0, busy = false, wave = RiftWave.Mode.idle

    static func make(_ f: Facts) -> DiveFace {
        let live = f.listening || f.checking || f.starting || !f.asking.isEmpty || f.connecting || f.watching || f.recording || f.choosing || !f.looking.isEmpty || f.acting || f.yourTurn
        var o = DiveFace()
        // The work itself instead of "Thinking", "Looking" or "Working". Without a task, the old words for what the hands do.
        // Unless the owner wants to watch it work, the bar does not repeat the request, name a step or show the owner's own words: one word, "Working".
        let work = f.acting || !f.looking.isEmpty || !f.asking.isEmpty ? (!f.steps ? "Working" : !f.task.isEmpty ? f.task : f.acting ? "Working" : !f.looking.isEmpty ? "Looking" : f.asking) : ""
        o.button = f.stopping && !live ? .stopping : live ? .stop : .talk    // Talk only when nothing can be stopped
        o.micOn = f.listening; o.level = f.listening ? max(0, min(1, f.level)) : 0
        o.label = f.stopping && !live ? "Stopping…" : f.checking ? "Checking…" : f.starting ? "Starting…" : f.yourTurn ? "Your turn" : f.yielding ? "Your mouse" : f.acting || !f.looking.isEmpty ? work : f.recording ? "Recording" :
            !f.asking.isEmpty ? (f.slow ? "Slow connection" : work) : f.watching ? "Watching" : f.choosing ? "Pick a window" : 
            f.connecting ? "Connecting" : f.listening ? "Mic on" : "Talk"
        o.busy = !f.asking.isEmpty || !f.looking.isEmpty || f.acting || f.connecting || f.checking || f.starting
        o.wave = f.yourTurn ? .turn : f.acting ? .working : o.busy ? .thinking : o.micOn ? .listening : .idle
        var parts: [String] = []
        if f.listening { if o.label != "Mic on" { parts.append("Mic on") } } else if f.checking || f.starting { parts.append("Mic still off") }
        if !f.asking.isEmpty { if f.slow { parts.append("still waiting for \(f.assistant)") } else if f.steps { parts.append("asked \(f.assistant)") } }
        if f.recording { parts.append("saving your screen to a file") } else if f.watching { parts.append("seeing 1 window or display") }
        if f.yielding { parts.append("goes on when it rests") } else if f.acting { if f.steps { parts.append(f.doing.isEmpty ? "using the mouse or keyboard" : f.doing) } } else if !f.looking.isEmpty { if f.steps { parts.append("reading \(f.looking)") } }
        if f.paused { parts.append("paused, not touching your Mac") }
        if parts.isEmpty && !live && !f.stopping { parts = f.outcome.isEmpty ? [] : [f.outcome] }
        else if parts == ["Mic on"] || (parts.isEmpty && f.listening), !f.hint.isEmpty { parts.append(f.hint) }
        if f.steps, f.listening, !f.hearing.isEmpty { parts.removeAll { $0 == f.hint }; parts.append(f.hearing) }
        if !f.alert.isEmpty { parts = [f.alert] }
        let s = parts.joined(separator: " · ")
        o.line = s.prefix(1).uppercased() + s.dropFirst()
        // VoiceOver still hears each step: somebody who cannot see the pointer move has no other sign of what is being done.
        if !f.steps { var g = f; g.steps = true; o.aloud = make(g).spoken }
        return o
    }
    /// The last words of what is being said, whole words, in quotes.
    static func tail(_ s: String, _ most: Int = 44) -> String {
        let w = s.split(whereSeparator: \.isWhitespace); var out: [Substring] = [], n = 0
        for x in w.reversed() { if n + x.count + 1 > most, !out.isEmpty { break }; out.insert(x, at: 0); n += x.count + 1 }
        return "“" + (out.count < w.count ? "… " : "") + out.joined(separator: " ") + "”"
    }
    /// A request as a title for the bar: its first words, whole words only.
    static func short(_ s: String, _ most: Int = 22) -> String {
        let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " "); guard t.count > most else { return t.prefix(1).uppercased() + t.dropFirst() }
        var out = ""; for w in t.split(separator: " ") { if out.count + w.count + 1 > most { break }; out += (out.isEmpty ? "" : " ") + w }
        if out.isEmpty { out = String(t.prefix(most)) }
        return out.prefix(1).uppercased() + out.dropFirst() + "…"
    }
    var spoken: String { aloud ?? (button == .talk && label == "Talk" ? "Ready, microphone off" : label) + (line.isEmpty ? "" : ". " + line) }
}

/// `accent` is for shapes; `solidBlue` is a step darker, because white words sit on it.
private let accent = NSColor(srgbRed: 0.24, green: 0.56, blue: 1, alpha: 1), solidBlue = NSColor(srgbRed: 0.09, green: 0.43, blue: 0.95, alpha: 1), ink = NSColor(white: 0.96, alpha: 1)

/// Round button. Drag it to move everything; click, Space or Return opens the menu.
@MainActor private final class OrbView: NSView {
    var open: (() -> Void)?
    var lit = false { didSet { if lit != oldValue { needsDisplay = true } } }
    /// A turning arc while riftdrive is working. With Reduce Motion it is a still, full ring.
    var working = false { didSet { if working != oldValue { turn() } } }
    var wave = RiftWave.Mode.idle { didSet { if wave != oldValue { needsDisplay = true; pace() } } }
    var level = 0.0
    private var link: CADisplayLink?, time = 0.0, heard = 0.0, last = 0.0
    private var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); NotificationCenter.default.removeObserver(self); NSWorkspace.shared.notificationCenter.removeObserver(self)
        guard let window else { link?.invalidate(); link = nil; return }
        NotificationCenter.default.addObserver(self, selector: #selector(pace), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(pace), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        pace()
    }
    /// 15 pictures a second at rest, 30 when something happens, none while it cannot be seen or with Reduce Motion.
    @objc private func pace() {
        guard let window, window.occlusionState.contains(.visible), !calm else { link?.invalidate(); link = nil; last = 0; needsDisplay = true; return }
        if link == nil { let l = displayLink(target: self, selector: #selector(step(_:))); l.add(to: .main, forMode: .common); link = l }
        let r: Float = wave == .idle ? 15 : 30; link?.preferredFrameRateRange = CAFrameRateRange(minimum: r / 2, maximum: r, preferred: r)
    }
    @objc private func step(_ l: CADisplayLink) {
        let gap = last == 0 ? 0 : min(0.2, l.timestamp - last); last = l.timestamp; time += gap
        // Rises quickly, sinks slowly; the numbers are per sixtieth of a second.
        let want = wave == .listening ? level : 0, part = 1 - pow(1 - (want > heard ? 0.35 : 0.12), gap * 60); heard += (want - heard) * part
        needsDisplay = true
    }
    private let ring = CAShapeLayer()
    private func turn() {
        wantsLayer = true
        guard working else { ring.removeAllAnimations(); ring.removeFromSuperlayer(); return }
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, box = bounds.isEmpty ? NSRect(x: 0, y: 0, width: 72, height: 72) : bounds
        ring.frame = box; ring.path = CGPath(ellipseIn: box.insetBy(dx: 5, dy: 5), transform: nil); ring.fillColor = nil; ring.lineCap = .round; ring.lineWidth = 3
        ring.strokeColor = NSColor(srgbRed: 0.68, green: 0.86, blue: 1, alpha: 1).cgColor; ring.strokeStart = 0; ring.strokeEnd = calm ? 1 : 0.3
        layer?.addSublayer(ring)
        guard !calm else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z"); a.fromValue = 0; a.toValue = 2 * Double.pi; a.duration = 1.1; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
        ring.add(a, forKey: "turn")
    }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ r: NSRect) {
        let s = bounds.width / 72, c = NSPoint(x: 36 * s, y: 36 * s)
        func circle(_ d: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: c.x - d * s / 2, y: c.y - d * s / 2, width: d * s, height: d * s)) }
        let glow = NSColor(srgbRed: 0.40, green: 0.68, blue: 1, alpha: 1)
        NSGradient(colors: [glow.withAlphaComponent(lit ? 0.6 : 0.22), glow.withAlphaComponent(0)], atLocations: [0.62, 1], colorSpace: .sRGB)?.draw(in: circle(72), relativeCenterPosition: .zero)
        // The riftdrive wave.
        if let g = NSGraphicsContext.current?.cgContext { RiftWave.draw(in: g, size: bounds.width, mode: wave, time: time, level: heard, calm: calm) }
        if window?.firstResponder === self && window?.isKeyWindow == true { accent.setStroke(); let f = circle(62); f.lineWidth = 2; f.stroke() }
    }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func mouseDown(with e: NSEvent) {
        guard let window else { return }
        let start = NSEvent.mouseLocation
        while let n = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if n.type == .leftMouseUp { open?(); return }
            let p = NSEvent.mouseLocation
            if hypot(p.x - start.x, p.y - start.y) > 4 { window.performDrag(with: e); return }
        }
    }
    override func rightMouseDown(with e: NSEvent) { open?() }
    override func keyDown(with e: NSEvent) {
        if [" ", "\r"].contains(e.charactersIgnoringModifiers) { if !e.isARepeat { open?() } } else { super.keyDown(with: e) }
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menuButton }
    override func accessibilityLabel() -> String? { "riftdrive menu" }
    override func accessibilityPerformPress() -> Bool { open?(); return true }
}

/// Only the trailing control is interactive. Status and padding never start Talk.
@MainActor private final class PillButton: NSButton {
    var kind = DiveFace.Button.talk { didSet { if kind != oldValue { needsDisplay = true } } }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        // Stop on first contact, before a focus change, drag or layout update can lose mouse-up.
        if kind == .stop { _ = sendAction(action, to: target); return }
        guard kind == .talk, event.clickCount == 1 else { return }
        super.mouseDown(with: event)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var dot: NSRect { let pad: CGFloat = kind == .talk ? 10 : 6; return bounds.insetBy(dx: pad, dy: pad) }
    override func draw(_ r: NSRect) {
        (kind == .talk ? accent : kind == .stop ? solidBlue : NSColor.gray).setFill()
        NSBezierPath(ovalIn: dot).fill()
        // Talk is blue as well, so Stop is told apart by its shape: larger, with a white ring and a square.
        if kind == .stop { NSColor.white.setStroke(); let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 1.5, dy: 1.5)); ring.lineWidth = 1.5; ring.stroke() }
        if isHighlighted { NSColor.black.withAlphaComponent(0.25).setFill(); NSBezierPath(ovalIn: dot).fill() }
        NSColor.white.setFill()
        if kind != .talk { NSBezierPath(roundedRect: dot.insetBy(dx: dot.width * 0.3, dy: dot.width * 0.3), xRadius: 1.5, yRadius: 1.5).fill(); return }
        let look = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [.white]))
        guard let mic = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return }
        mic.draw(in: NSRect(x: dot.midX - mic.size.width / 2, y: dot.midY - mic.size.height / 2, width: mic.size.width, height: mic.size.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: kind == .talk ? bounds : dot.insetBy(dx: -2, dy: -2), xRadius: 15, yRadius: 15).fill() }
    override func keyDown(with e: NSEvent) { if !e.isARepeat { super.keyDown(with: e) } }   // a held key must not go Talk, Stop, Talk
}

/// Four bars that follow the real input level. Still when the microphone hears nothing.
@MainActor private final class LevelView: NSView {
    var level = 0.0 { didSet { if abs(level - oldValue) > 0.02 { needsDisplay = true } } }
    var tone = Tone.dark { didSet { needsDisplay = true } }
    override func draw(_ r: NSRect) {
        tone.link.setFill()
        for (i, k) in [0.7, 1.0, 0.85, 0.6].enumerated() {
            let h = 4 + (bounds.height - 4) * level * k
            NSBezierPath(roundedRect: NSRect(x: CGFloat(i) * 4.5, y: bounds.midY - h / 2, width: 2.5, height: h), xRadius: 1.2, yRadius: 1.2).fill()
        }
    }
}

@MainActor final class Plate: NSView {   // see-through, rounded, dark or light
    override var isFlipped: Bool { true }
    var tone = Tone.dark { didSet { if tone != oldValue { paint() } } }
    /// Nothing drawn behind the words.
    var bare = false { didSet { if bare != oldValue { paint() } } }
    /// White paper with a dark rim: nothing shines through, so the words are the same on every page.
    var paper = false { didSet { if paper != oldValue { paint() } } }
    private let dim: Float
    init(radius: CGFloat, shadow: Float = 0.2) {
        dim = shadow; super.init(frame: .zero); wantsLayer = true
        layer?.cornerRadius = radius; layer?.borderWidth = 1
        layer?.shadowOpacity = shadow; layer?.shadowRadius = 7; layer?.shadowOffset = CGSize(width: 0, height: -2); paint()
    }
    private func paint() {
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer?.backgroundColor = bare ? NSColor.clear.cgColor : paper ? NSColor.white.cgColor : tone.plate.withAlphaComponent(solid ? 1 : Tone.cover).cgColor
        layer?.borderColor = bare ? NSColor.clear.cgColor : paper ? NSColor(white: 0, alpha: 0.55).cgColor : tone.edge.cgColor
        layer?.shadowOpacity = bare ? 0 : dim
    }
    required init?(coder: NSCoder) { nil }
}

/// Borderless, floating and non-activating, so using it does not take over the app you are in.
final class DivePanel: NSPanel {
    var typing = true                            // off for a moment while keys are sent to another app
    override var canBecomeKey: Bool { typing }
    override var canBecomeMain: Bool { false }
}

@MainActor final class DiveSurface {
    static let width: CGFloat = 364, bar: CGFloat = 236, steady: CGFloat = 196   // room for the separate 336 pt cards. steady: narrowest bar while something runs
    let panel = DivePanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 130), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    var reveal: (() -> Void)?
    var press: (() -> Void)?, menu: (() -> NSMenu)?, connect: (() -> Void)?
    var stop: (() -> Void)?
    private final class Root: NSView { override var isFlipped: Bool { true } }
    private let root = Root(), orb = OrbView(), pill = Plate(radius: 15), button = PillButton(), level = LevelView()
    private let label = NSTextField(labelWithString: "Talk"), line = NSTextField(wrappingLabelWithString: "")
    private let heard = Plate(radius: 14), card = Plate(radius: 16), compose = Plate(radius: 16)
    private let saved = Plate(radius: 16), savedText = NSTextField(wrappingLabelWithString: ""), savedNote = NSTextField(labelWithString: "On this Mac, in riftdrive’s own folder."), finder = NSButton()
    private let link = NSButton(), note = NSTextField(labelWithString: "⌃⇧⌘. stops from any app")
    /// The reply lives in its own window. `around` lists what it should stay clear of right now.
    let bubble = ReplyPanel()
    var around: (() -> (hard: [NSRect], soft: [Place.Avoid], busy: [NSRect]))?
    private let cardText: NSTextField, cardWarn: NSTextField, yes: NSButton, no: NSButton
    private var asking = false
    private let entry: NSTextField, mode: NSPopUpButton, send: NSButton, transcript: NSTextField, unsure: NSButton
    private var held: CGFloat = 0   // widest bar since Stop appeared
    private var face = DiveFace(), composing = false, connected = false, said = ""

    /// The app's own controls, moved here unchanged. Their targets and rules stay with the app.
    init(entry: NSTextField, mode: NSPopUpButton, send: NSButton, transcript: NSTextField, unsure: NSButton, cardText: NSTextField, cardWarn: NSTextField, yes: NSButton, no: NSButton) {
        self.cardText = cardText; self.cardWarn = cardWarn; self.yes = yes; self.no = no
        self.entry = entry; self.mode = mode; self.send = send; self.transcript = transcript; self.unsure = unsure
        panel.level = .floating; panel.hidesOnDeactivate = false; panel.isFloatingPanel = true; panel.isReleasedWhenClosed = false; panel.isRestorable = false
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false; panel.title = "riftdrive"
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .darkAqua)  // dark in either system style
        panel.contentView = root
        orb.open = { [weak self] in self?.showMenu() }
        button.isBordered = false; button.title = ""; button.target = self; button.action = #selector(pressed)
        button.setAccessibilityElement(true); button.setAccessibilityRole(.button)
        label.font = .systemFont(ofSize: 13, weight: .medium); label.lineBreakMode = .byTruncatingTail; label.textColor = ink; label.setAccessibilityElement(false)
        line.font = .systemFont(ofSize: 12); line.textColor = NSColor(white: 0.88, alpha: 1); line.isSelectable = false; line.maximumNumberOfLines = 5; line.cell?.truncatesLastVisibleLine = true; line.setAccessibilityElement(false)
        for v in [level, label, line, button] as [NSView] { pill.addSubview(v) }
        transcript.font = .systemFont(ofSize: 13); transcript.textColor = ink; unsure.controlSize = .small
        for v in [transcript, unsure] as [NSView] { heard.addSubview(v) }
        let title = NSTextField(labelWithString: "Ask or tell")
        title.font = .systemFont(ofSize: 13, weight: .semibold); note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor
        entry.font = .systemFont(ofSize: 14); mode.font = .systemFont(ofSize: 12); send.bezelStyle = .rounded; send.bezelColor = solidBlue
        link.title = "Connect…"; link.isBordered = false; link.contentTintColor = NSColor(srgbRed: 0.45, green: 0.68, blue: 1, alpha: 1); link.font = .systemFont(ofSize: 12); link.alignment = .right
        link.target = self; link.action = #selector(connectPressed)
        for (v, f) in [(title, NSRect(x: 16, y: 12, width: 120, height: 18)), (link, NSRect(x: 196, y: 10, width: 90, height: 22)), (entry, NSRect(x: 16, y: 38, width: 304, height: 28)),
                       (mode, NSRect(x: 14, y: 71, width: 308, height: 24)), (note, NSRect(x: 16, y: 108, width: 180, height: 16)), (send, NSRect(x: 236, y: 101, width: 84, height: 30))] as [(NSView, NSRect)] {
            v.frame = f; compose.addSubview(v)
        }
        compose.addSubview(cross(#selector(closeCompose), "Close question"))
        cardText.font = .systemFont(ofSize: 13, weight: .medium); cardText.textColor = ink; cardWarn.font = .systemFont(ofSize: 12); cardWarn.textColor = NSColor(white: 0.78, alpha: 1)
        for b in [yes, no] { b.bezelStyle = .rounded; b.keyEquivalent = "" }   // a held or stray key must never approve
        yes.bezelColor = solidBlue
        for v in [cardText, cardWarn, yes, no] as [NSView] { card.addSubview(v) }
        bubble.closed = { [weak self] in self?.say("") }
        savedText.font = .systemFont(ofSize: 13, weight: .medium); savedText.textColor = ink; savedNote.font = .systemFont(ofSize: 12); savedNote.textColor = .secondaryLabelColor
        finder.title = "Show in Finder"; finder.bezelStyle = .rounded; finder.target = self; finder.action = #selector(revealPressed)
        for v in [savedText, savedNote, finder, cross(#selector(closeSaved), "Close recording message")] as [NSView] { saved.addSubview(v) }
        for v in [pill, orb, card, saved, heard, compose] as [NSView] { root.addSubview(v) }
        pill.setAccessibilityElement(true); pill.setAccessibilityRole(.group); pill.setAccessibilityLabel("riftdrive")
        recolor(); layout()
    }
    private func cross(_ a: Selector, _ name: String) -> NSButton {
        let b = NSButton(title: "✕", target: self, action: a); b.isBordered = false; b.font = .systemFont(ofSize: 12); b.contentTintColor = .secondaryLabelColor
        b.setAccessibilityLabel(name); b.frame = NSRect(x: 298, y: 8, width: 26, height: 24); return b
    }

    private static let spot = "panelTopLeft.compact"
    private var kept: NSPoint?
    /// Where the owner last left it, otherwise the right edge below toolbars.
    func open(at area: NSRect?) {
        if let area {
            var p = NSPoint(x: area.maxX - Self.width, y: area.maxY - 120)
            // Keep the menu centered where it was, without rewriting older builds' positions.
            func previous(_ key: String, width: CGFloat) -> String? {
                UserDefaults.standard.string(forKey: key).map { var q = NSPointFromString($0); q.x += (width - Self.width) / 2; return NSStringFromPoint(q) }
            }
            let old = previous("panelTopLeft.wide", width: 568) ?? previous("panelTopLeft", width: 372)
            if let s = UserDefaults.standard.string(forKey: Self.spot) ?? old {
                let q = NSPointFromString(s), grip = NSRect(x: q.x + (Self.width - 72) / 2, y: q.y - 72, width: 72, height: 72)
                if NSScreen.screens.contains(where: { $0.visibleFrame.contains(grip) }) { p = q }
            }
            panel.setFrameTopLeftPoint(Self.inside(p, area: NSScreen.screens.first { $0.frame.contains(NSPoint(x: p.x + Self.width / 2, y: p.y - 60)) }?.visibleFrame ?? area)); kept = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        }
        Front.panel = panel; panel.orderFrontRegardless()
    }
    /// Keeps the whole bar, with Stop, on one screen.
    static func inside(_ p: NSPoint, area: NSRect) -> NSPoint { NSPoint(x: max(area.minX, min(p.x, area.maxX - width)), y: max(area.minY + 190, min(p.y, area.maxY))) }
    /// Remembers a drag once the mouse is let go, and brings the bar back if part of it was left off screen.
    func remember() {
        guard NSEvent.pressedMouseButtons == 0, let k = kept, k != NSPoint(x: panel.frame.minX, y: panel.frame.maxY) else { return }
        let mid = NSPoint(x: panel.frame.midX, y: panel.frame.maxY - 60)
        if let area = (NSScreen.screens.first { $0.frame.contains(mid) } ?? panel.screen ?? NSScreen.main)?.visibleFrame { panel.setFrameTopLeftPoint(Self.inside(NSPoint(x: panel.frame.minX, y: panel.frame.maxY), area: area)) }
        let p = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        kept = p; UserDefaults.standard.set(NSStringFromPoint(p), forKey: Self.spot)
    }
    /// What can really be seen, in screen points. The window is wider and see-through around it.
    private(set) var used = NSRect.zero
    var shown: NSRect { NSRect(x: panel.frame.minX + used.minX, y: panel.frame.maxY - used.maxY, width: used.width, height: used.height) }
    /// The one word on the Connect button. Disabled while a check is running.
    func connectWord(_ s: String, on: Bool) { if link.title != s { link.title = s }; link.isEnabled = on }
    /// Opens the question bubble. Takes the keyboard only when the person asked to type.
    func write(focus: Bool) {
        composing = true; layout()
        if focus { panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(entry) }
    }
    /// White on dark or black on light, for the bar and its cards. The reply has its own, because it sits elsewhere.
    var tone = Tone.dark { didSet { if tone != oldValue { recolor() } } }
    private func recolor() {
        panel.appearance = tone.look
        for p in [pill, heard, card, compose, saved] { p.tone = tone }
        for t in [label, transcript, cardText, savedText] { t.textColor = tone.ink }
        line.textColor = tone.soft; for t in [cardWarn, savedNote, note] { t.textColor = tone.faint }
        link.contentTintColor = tone.link; level.tone = tone; root.needsDisplay = true
    }
    func doneWriting() { composing = false; layout() }
    /// A question for the owner. It sits right under the pill and never covers Stop.
    func ask(_ on: Bool) {
        if on && !asking { announce(cardText.stringValue + (cardWarn.stringValue.isEmpty ? "" : ". " + cardWarn.stringValue)) }
        asking = on; layout()
    }
    /// How a recording ended. Nil hides it.
    func recording(_ note: (text: String, saved: Bool)?) {
        let new = note?.text ?? ""
        guard new != savedText.stringValue else { return }
        savedText.stringValue = new; savedNote.isHidden = note?.saved != true; finder.isHidden = note?.saved != true; layout()
        if !new.isEmpty { announce(new) }
    }
    /// Gives the keyboard back to the app in front.
    func letGo() {
        if bubble.panel.isKeyWindow { bubble.panel.typing = false; bubble.panel.orderOut(nil); bubble.panel.orderFrontRegardless(); bubble.panel.typing = true }
        guard panel.isKeyWindow else { return }
        panel.typing = false; panel.makeFirstResponder(nil); panel.orderOut(nil); panel.orderFrontRegardless(); panel.typing = true
    }
    func say(_ s: String, by: String = "", long: Bool = true) {
        bubble.say(s, by: by, long: long, spot: spot); clearControls(); if !s.isEmpty { announce(s) }
    }
    /// A question can open after the reply was placed, and it is larger than the bar. Then the reply moves, also when nothing runs. The bar stays on top in any case.
    private func clearControls() { guard bubble.shown else { return }; bubble.makeWay(for: shown, spot); if asking { panel.orderFrontRegardless() } }
    func stepAside() { if !menuOpen { bubble.stepAside(spot) } }
    private func spot(_ size: NSSize, _ now: NSPoint?) -> NSPoint {
        let near: (hard: [NSRect], soft: [Place.Avoid], busy: [NSRect]) = around?() ?? ([], [], []), mine = shown, area = (panel.screen ?? NSScreen.main)?.visibleFrame ?? mine
        return Place.best(size, in: area, near: NSPoint(x: panel.frame.midX, y: panel.frame.maxY - 74), hard: [mine] + near.hard, avoid: near.soft, busy: near.busy, now: now)
    }
    func show(_ f: DiveFace, connected c: Bool) {
        if f != face || c != connected { face = f; connected = c; layout() }
        if f.spoken != said { said = f.spoken; announce(said) }
    }
    private func announce(_ s: String) {
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [.announcement: s, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    /// Call after the transcript or its button changes.
    func layout() {
        guard !menuOpen else { return }
        let W = Self.width
        orb.lit = face.button == .stop; orb.working = face.busy; orb.wave = face.wave; orb.level = face.level; orb.frame = NSRect(x: (W - 72) / 2, y: 0, width: 72, height: 72)
        label.stringValue = face.label; level.isHidden = !face.micOn; level.level = face.level
        func fit(_ w: CGFloat) -> CGFloat { ((W - w) / 2).rounded() }
        let lead: CGFloat = face.micOn ? 30 : 9
        func measuredTitle() -> CGFloat { ceil(max(label.intrinsicContentSize.width, label.cell?.cellSize.width ?? 0)) + lead + 1 }
        let joined = face.label + " · " + face.line
        if !face.line.isEmpty, !face.line.contains(where: \.isNewline), face.line.count < 40 {
            label.stringValue = joined
            if measuredTitle() + 44 > Self.bar { label.stringValue = face.label }
        }
        let detail = !face.line.isEmpty && label.stringValue != joined
        line.isHidden = !detail; line.stringValue = face.line; line.toolTip = face.line
        let titleWidth = measuredTitle()
        let detailWidth = detail ? ceil((face.line as NSString).size(withAttributes: [.font: line.font ?? .systemFont(ofSize: 12)]).width) + 20 : 0
        // Centered under the round button at every length. While something runs the bar only grows, from `steady` to `bar`,
        // so Stop moves at most 20 points and a pointer resting on its middle stays on it.
        let need = min(Self.bar, max(titleWidth, detailWidth) + 44)
        held = face.button == .talk ? 0 : max(held, need, Self.steady)
        let w = (max(need, held) / 2).rounded(.up) * 2, room = w - 56
        let tall: CGFloat = detail ? min(80, max(16, ceil(line.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: 200)).height ?? 16))) : 0
        let h = max(44, 28 + tall)
        let left = fit(w)
        pill.frame = NSRect(x: left, y: 72, width: w, height: h)
        level.frame = NSRect(x: 9, y: detail ? 7 : 15, width: 17, height: 14)
        label.frame = NSRect(x: lead, y: detail ? 5 : 13, width: w - lead - 44, height: 17)
        line.frame = NSRect(x: 12, y: 22, width: room, height: tall)
        pill.setAccessibilityLabel("riftdrive. " + face.spoken)
        button.kind = face.button; button.isEnabled = face.button != .stopping
        button.frame = NSRect(x: w - 44, y: 0, width: 44, height: 44)
        button.toolTip = face.button == .talk ? "Talk" : "Stop"; button.setAccessibilityLabel(face.button == .talk ? "Talk. Microphone is off." : face.button == .stop ? "Stop" : "Stopping")
        var y: CGFloat = pill.frame.maxY + 10
        func stack(_ v: NSView, _ h: CGFloat, _ on: Bool) { v.isHidden = !on; if on { v.frame = NSRect(x: fit(336), y: y, width: 336, height: h); y += h + 12 } }
        let words1 = cardText.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 304, height: 400)).height ?? 18, warn1 = cardWarn.stringValue.isEmpty ? 0 : (cardWarn.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 304, height: 200)).height ?? 16) + 6
        let textTall = min(180, ceil(words1))
        cardText.frame = NSRect(x: 16, y: 13, width: 304, height: textTall); cardWarn.frame = NSRect(x: 16, y: 19 + textTall, width: 304, height: max(0, warn1 - 6)); cardWarn.isHidden = warn1 == 0
        no.frame = NSRect(x: 96, y: 24 + textTall + warn1, width: 108, height: 30); yes.frame = NSRect(x: 210, y: 24 + textTall + warn1, width: 116, height: 30)
        stack(card, textTall + warn1 + 66, asking)
        let good = !finder.isHidden, savedTall = min(80, ceil(savedText.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 276, height: 400)).height ?? 17))
        savedText.frame = NSRect(x: 16, y: 13, width: 276, height: savedTall); savedNote.frame = NSRect(x: 16, y: 16 + savedTall, width: 304, height: 16); finder.frame = NSRect(x: 190, y: 40 + savedTall, width: 136, height: 30)
        stack(saved, savedTall + (good ? 80 : 26), !savedText.stringValue.isEmpty)
        let hearing = face.micOn && !transcript.stringValue.isEmpty
        transcript.frame = NSRect(x: 14, y: 9, width: unsure.isHidden ? 308 : 208, height: 36); unsure.frame = NSRect(x: 230, y: 12, width: 94, height: 28)
        stack(heard, 54, hearing)
        link.isHidden = connected
        stack(compose, 142, composing)
        // Grow downward from a fixed top edge.
        let top = panel.frame.maxY, size = NSSize(width: W, height: y + 8)
        if panel.frame.size != size { panel.setFrame(NSRect(x: panel.frame.minX, y: top - size.height, width: W, height: size.height), display: true) }
        used = [pill, orb, card, saved, heard, compose].filter { !$0.isHidden }.map(\.frame).reduce(orb.frame) { $0.union($1) }
        root.needsDisplay = true; clearControls()
    }

    @objc private func pressed() {
        switch button.kind {
        case .stop: stop?()
        case .talk: press?()
        case .stopping: break
        }
    }
    @objc private func revealPressed() { reveal?() }
    @objc private func closeSaved() { savedText.stringValue = ""; layout() }
    @objc private func connectPressed() { connect?() }
    @objc private func closeCompose() { composing = false; layout() }   // keeps the typed text
    /// The menu belongs to this panel, so the panel must not move, resize or redraw while it is open: over a slow
    /// connection that can lose the click. Opened after the mouse event has fully ended, for the same reason.
    private(set) var menuOpen = false
    private func showMenu() {
        guard !menuOpen else { return }
        menuOpen = true
        // Not on the main queue: a menu stays inside this call until it closes, and the main queue would stand still for that long. Answers, heard words and
        // the task loop all come through it, so with the menu open for 20 seconds they came 20 seconds late. A block of the run loop leaves the queue free.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let from = ProcessInfo.processInfo.systemUptime, picked = self.menu?().popUp(positioning: nil, at: NSPoint(x: self.orb.bounds.midX - 20, y: self.orb.bounds.maxY + 34), in: self.orb) ?? false
                Diary.note("menu", String(format: "open %.1f s, %@", ProcessInfo.processInfo.systemUptime - from, picked ? "item chosen" : "closed without a choice"))
                self.menuOpen = false; self.layout()
            }
        }
    }
}
