import Cocoa
import ApplicationServices
import Carbon.HIToolbox

/// What happened, in words that never claim more than was seen.
enum Did: Equatable {
    case sent(String), refused(String), stopped, unsure(String), taken(String), bumped   // taken: the person used the mouse or keyboard. bumped: the pointer was moved before anything was pressed
    static let there = "Pointer is there", typed = "Typed and read back", front = "It is in front", quit = "It quit"
    /// Only two results are proven by the action itself. Everything else is judged by looking again.
    var checked: Bool { [Did.there, Did.typed, Did.front, Did.quit].contains { self == .sent($0) } }
}

/// Real mouse and keyboard, for the app that was reviewed and no other. Off the main thread, one action at a time.
/// Each event is preceded by a check that the same app is in front and Stop has not been pressed.
enum Hands {
    static let mark: Int64 = 0x4F444956   // "ODIV", carried by every event riftdrive posts

    // MARK: The person's own input
    /// Hardware key and button presses. riftdrive posts into the session, not the hardware state, so its own events should not count here.
    static func presses() -> UInt32 {
        person().dropLast().reduce(0, &+)
    }
    /// Keys, left, right and other buttons, modifiers. Buttons come from the watch, at once. macOS's own counters are up to half a second
    /// late, so the owner's click on "Do It" used to arrive in the middle of the approved action and could look like a takeover.
    static func person() -> [UInt32] {
        var c = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .flagsChanged].map { CGEventSource.counterForEventType(.hidSystemState, eventType: $0) }
        let w = HandWatch.shared; if w.ready() { c.replaceSubrange(1...3, with: w.buttons) }
        return c
    }
    static func held() -> Bool {
        !CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]).isEmpty ||
            [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.hidSystemState, button: $0) }
    }
    /// From macOS 27.3 the owner can allow single apps, and "trusted" then only means "for at least one".
    static func trusted(_ bundle: String) -> Bool {
        if #available(macOS 27.3, *) { return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: bundle] as CFDictionary) }
        return AXIsProcessTrusted()
    }
    /// Allowed for the whole Mac, whether or not this running copy has picked that up yet.
    static var everywhere: Bool {
        if #available(macOS 27.3, *) { return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications] as CFDictionary) }
        return AXIsProcessTrusted()
    }
    /// True when input may go anywhere. With Choose Apps it stays false, even for the chosen apps.
    static var whole: Bool { CGPreflightPostEventAccess() }
    /// May this app be used right now? The silent check says no for an app set to Ask First, and macOS shows its question
    /// only when the app is really asked something. So ask once, for real. Never call this on a timer.
    static func may(_ pid: pid_t, _ bundle: String) -> Bool {
        if trusted(bundle) { return true }
        guard AXIsProcessTrusted() else { return false }
        let app = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(app, 0.6)
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) != .apiDisabled
    }
    static func allowed(_ look: Look, posting: Bool = true) -> String? {
        if !may(look.pid, look.sight.bundle) { return "macOS has not allowed riftdrive to use \(look.sight.app). If macOS is asking, answer there." }
        if posting && !whole && everywhere { return "macOS has allowed this, but riftdrive must be quit and opened again before it can click and type." }
        if posting && !whole { return "That needs access to your whole Mac. You can choose it in Setup. Press a named control, or use a menu or key instead." }
        return nil
    }

    // MARK: Checks
    static func front() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
    static func bring(_ look: Look, _ token: StopToken) -> Bool {
        let app = AXUIElementCreateApplication(look.pid)
        for n in 0..<20 {
            guard token.live else { return false }
            if front() == look.pid { break }
            if n % 5 == 0 { AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) }
            usleep(50_000)
        }
        guard front() == look.pid else { return false }
        if let w = look.windowPart, let now = AX.part(AX.get(app, kAXFocusedWindowAttribute)), !CFEqual(w, now) { AXUIElementPerformAction(w, kAXRaiseAction as CFString); usleep(80_000) }
        return true
    }
    /// The control still exists, still says the same thing, and where it is now.
    private static func fresh(_ item: Item, _ look: Look) -> CGRect? {
        guard let e = look.parts[item.ref] else { return item.role == "text in picture" && item.clickable ? item.frame : nil }
        guard let a = AX.many(e, AX.wanted), let p = AX.point(a[7]), let s = AX.size(a[8]), Eyes.kind(AX.words(a[0]), AX.words(a[1])) == item.role else { return nil }
        let title = AX.title(a)
        if !title.isEmpty && !["row", "cell"].contains(item.role) && title != item.label { return nil }
        return CGRect(origin: p, size: s)
    }
    private static func onScreen(_ p: CGPoint) -> Bool { var n: UInt32 = 0; var d: CGDirectDisplayID = 0; return CGGetDisplaysWithPoint(p, 1, &d, &n) == .success && n > 0 }
    /// Web pages can live in a helper process, so follow the control up to the app that owns it.
    private static func belongs(_ e: AXUIElement, _ pid: pid_t) -> Bool {
        var at: AXUIElement? = e
        for _ in 0..<60 { guard let c = at else { return false }; if AX.pid(c) == pid { return true }; at = AX.part(AX.get(c, kAXParentAttribute)) }
        return false
    }
    /// What macOS says is under a point must be the reviewed app, and for a known control, that control or something inside or around it.
    private static func under(_ p: CGPoint, _ look: Look, _ want: AXUIElement?, quiet: Bool = false) -> Bool {
        var hit: AXUIElement?
        let r = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit)
        // Only the Screenshot toolbar is read from a program other than the reviewed app, and then its own button must be there.
        let guest = want.map { w in look.sight.items.contains { !$0.from.isEmpty && look.parts[$0.ref].map { CFEqual($0, w) } == true } ? AX.pid(w) : look.pid } ?? look.pid
        guard r == .success, let hit, belongs(hit, guest) else {
            if quiet { return false }
            let who = hit.map { AX.pid($0) } ?? 0
            Grip.onCut?("under the target: \(r != .success ? "nothing readable, code \(r.rawValue)" : who == getpid() ? "riftdrive's own window" : NSRunningApplication(processIdentifier: who)?.localizedName ?? "another program")")
            return false
        }
        guard let want else { return true }
        func climbs(_ from: AXUIElement, to: AXUIElement) -> Bool {
            var e: AXUIElement? = from
            for _ in 0..<14 { guard let c = e else { return false }; if CFEqual(c, to) { return true }; e = AX.part(AX.get(c, kAXParentAttribute)) }
            return false
        }
        let ok = climbs(hit, to: want) || climbs(want, to: hit) && AX.words(AX.get(hit, kAXRoleAttribute)) != kAXWindowRole
        if !ok { Grip.onCut?("under the target: the same app, but a different control (\(AX.words(AX.get(hit, kAXRoleAttribute))) instead of \(AX.words(AX.get(want, kAXRoleAttribute))))") }
        return ok
    }

    /// Is the menu this command belongs to still open? A closed menu can go on answering with its last place on screen.
    static func open(_ e: AXUIElement) -> Bool {
        var at: AXUIElement? = e
        for _ in 0..<8 {
            guard let c = at, let up = AX.part(AX.get(c, kAXParentAttribute)) else { return false }
            guard AX.parts(AX.get(up, kAXChildrenAttribute)).contains(where: { CFEqual($0, c) }) else { return false }
            if AX.words(AX.get(c, kAXRoleAttribute)) == kAXMenuRole, AX.words(AX.get(up, kAXRoleAttribute)) != kAXMenuItemRole { return (AX.frame(c)?.height ?? 0) > 2 }
            at = up
        }
        return false
    }

    // MARK: Events
    /// All input goes through a Grip, which lets go of everything on Stop, takeover, an app change or any early return.
    /// Like a hand: slow start, slow finish, longer for a longer way. 0.26 s for a short hop, 0.7 s at most. Reduce Motion: quick and straight.
    static func pace(_ far: CGFloat, calm: Bool) -> Double { far < 4 ? 0 : calm ? 0.09 : min(0.7, 0.245 + Double(far) / 2000) }
    static func ease(_ k: Double) -> Double { k * k * k * (10 + k * (6 * k - 15)) }
    /// A gentle curve. It bends most in the middle and is gone at the end, so the last point is exactly the target.
    static func path(_ a: CGPoint, _ b: CGPoint, _ k: Double, bend: Bool) -> CGPoint {
        if k >= 1 { return b }
        let dx = b.x - a.x, dy = b.y - a.y, far = hypot(dx, dy); guard bend, far > 60 else { return CGPoint(x: a.x + dx * k, y: a.y + dy * k) }
        let out = min(34, far * 0.07) * 4 * k * (1 - k) * (dx >= 0 ? 1 : -1)
        return CGPoint(x: a.x + dx * k + dy / far * out, y: a.y + dy * k - dx / far * out)
    }
    /// The place comes from the clock, not from counting pauses: macOS can stretch a pause fourfold for an app in the background.
    private static func glide(to p: CGPoint, _ g: Grip) -> Grip.Cut? {
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let from = CGEvent(source: nil)?.location ?? p, time = pace(hypot(p.x - from.x, p.y - from.y), calm: calm), began = ProcessInfo.processInfo.systemUptime
        // A curve near an edge could leave the screen and be clamped, which looks like a hand on the mouse. Then it goes straight.
        let middle = path(from, p, 0.5, bend: true), bend = !calm && NSScreen.screens.contains { s in let top = NSScreen.screens[0].frame.maxY; return CGRect(x: s.frame.minX, y: top - s.frame.maxY, width: s.frame.width, height: s.frame.height).insetBy(dx: 40, dy: 40).contains(middle) }
        while true {
            let done = time <= 0 ? 1 : min(1, (ProcessInfo.processInfo.systemUptime - began + 0.008) / time)
            if let c = g.move(path(from, p, done == 1 ? 1 : ease(done), bend: bend)) ?? g.wait(8) { return c }
            if done == 1 { break }
        }
        return g.wait(40)
    }
    /// `begun`: something other than pointer movement was already posted.
    private static func ended(_ c: Grip.Cut, begun: Bool, _ part: String) -> Did {
        switch c {
        case .stopped: return begun ? .unsure("Stopped. \(part)") : .stopped
        case .person: return .taken("You used the mouse or keyboard, so riftdrive stepped back.\(begun ? " " + part : "")")
        case .bumped: return begun ? .unsure("The owner moved the mouse, so riftdrive let go. \(part) Check what is on the screen before anything else.") : .bumped
        case .front: return begun ? .unsure("The app in front changed. \(part)") : .refused("The app in front changed.")
        case .event: return begun ? .unsure("macOS would not create the next event. \(part)") : .refused("macOS would not create that input.")
        }
    }

    static func flags(_ h: Held) -> CGEventFlags {
        var f: CGEventFlags = []
        if h.contains(.shift) { f.insert(.maskShift) }; if h.contains(.command) { f.insert(.maskCommand) }; if h.contains(.option) { f.insert(.maskAlternate) }
        return f
    }

    // MARK: Actions
    /// Finds the reviewed spot again. Returns nil with a reason when it is no longer certain.
    private static func spot(_ item: Item, _ look: Look, _ token: StopToken) -> (CGPoint?, String) {
        guard item.clickable else { return (nil, "The place of that text on screen is not known.") }
        guard bring(look, token) else { return (nil, token.live ? "\(look.sight.app) did not come to the front." : "Stopped") }
        guard var f = fresh(item, look) else { return (nil, "That control changed or is gone.") }
        if let e = look.parts[item.ref], !look.windowFrame.isNull, item.role != "menu item", !look.windowFrame.contains(CGPoint(x: f.midX, y: f.midY)), AX.actions(e).contains("AXScrollToVisible") {
            AXUIElementPerformAction(e, "AXScrollToVisible" as CFString); usleep(200_000)
            guard let again = fresh(item, look) else { return (nil, "That control changed or is gone.") }
            f = again
        }
        if !look.windowFrame.isNull && item.role != "menu item" { let shown = f.intersection(look.windowFrame); if !shown.isNull && shown.width > 2 && shown.height > 2 { f = shown } }
        let p = CGPoint(x: f.midX.rounded(), y: f.midY.rounded())
        guard f.width > 2, f.height > 2, onScreen(p) else { return (nil, "That control is not visible on screen.") }
        return (p, "")
    }
    static func click(_ item: Item, _ look: Look, right: Bool, count: Int, holding: CGEventFlags = [], _ token: StopToken) -> Did {
        if let why = allowed(look, posting: false) { return .refused(why) }
        if held() { return .refused("A key or mouse button is being held down.") }
        let g = Grip(look.pid, token); defer { g.release() }
        guard item.enabled else { return .refused("That control is turned off.") }
        let (found, why) = spot(item, look, token)
        guard let p = found else { return token.live ? .refused(why) : .stopped }
        let e = look.parts[item.ref], closed = "That menu closed before the click, so nothing was clicked."
        if item.role == "menu item" { guard let e, open(e) else { return .refused(closed) } }
        if whole, under(p, look, e) {
            if let c = glide(to: p, g) { return ended(c, begun: false, "") }
            guard under(p, look, e) else { return .refused(item.role == "menu item" ? closed : "Something else moved over that control.") }
            if let c = g.hold(holding) { return ended(c, begun: false, "") }
            for n in 1...max(1, count) {
                if let c = g.press(right ? .right : .left, p, clicks: Int64(n)) { return ended(c, begun: n > 1, "Only part of the click was sent.") }
                let c = g.wait(35); g.up()   // the button always comes up where it went down
                if let c { return ended(c, begun: true, "The click may have gone through.") }
                if n < count, let c = g.wait(60) { return ended(c, begun: true, "Only part of the click was sent.") }
            }
            return .sent("Clicked")
        }
        // Covered, for example by riftdrive's own panel: press the exact control through Accessibility instead.
        let act = right ? kAXShowMenuAction : kAXPressAction
        if !whole, !right, count == 1, holding.isEmpty, item.role == "row", let e, token.live,
           AXUIElementSetAttributeValue(e, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { return .sent("Selected") }
        guard count == 1, holding.isEmpty, let e, AX.actions(e).contains(act) else { return .refused(whole ? "Another window covers that control." : "That control cannot be pressed with access to chosen apps only. Try a menu or key.") }
        guard token.live else { return .stopped }
        let r = AXUIElementPerformAction(e, act as CFString)
        // Some apps answer late because the press opened a menu or dialog.
        return r == .success ? .sent("Pressed") : r == .cannotComplete ? .unsure("The app did not confirm the press.") : .refused("The app refused the press.")
    }
    static func move(_ item: Item, _ look: Look, _ token: StopToken) -> Did {
        if let why = allowed(look) { return .refused(why) }
        if held() { return .refused("A key or mouse button is being held down.") }
        let g = Grip(look.pid, token); defer { g.release() }
        let (found, why) = spot(item, look, token)
        guard let p = found else { return token.live ? .refused(why) : .stopped }
        if let c = glide(to: p, g) { return ended(c, begun: false, "") }
        let q = CGEvent(source: nil)?.location ?? .zero
        return hypot(q.x - p.x, q.y - p.y) <= 2 ? .sent(Did.there) : .unsure("The pointer is not where it was sent.")
    }
    /// Hardware presses that riftdrive's own windows did not receive. Fewer than before is no one's hand.
    static func pressed(_ now: UInt32, since before: UInt32) -> Bool { Int32(bitPattern: now &- before) > 0 }
    /// Movement of a real mouse or trackpad since some earlier moment: only differences mean anything. riftdrive's own steps are not in it.
    static func moves() -> UInt32 { let w = HandWatch.shared; return w.ready() ? w.moves : counted() }
    /// Presses of a real mouse button, at once. 0 without the watch; then `presses` notices them, up to half a second late.
    static func hits() -> UInt32 { let w = HandWatch.shared; return w.ready() ? w.buttons.reduce(0, &+) : 0 }
    private static func counted() -> UInt32 { [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].reduce(0) { $0 &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1) } }
    /// Waits until the owner's hand has left the mouse for `rest` seconds. True at once if it left that long ago. False after 30 s.
    static func quiet(_ rest: Double, _ token: StopToken) -> Bool {
        let w = HandWatch.shared, watched = w.ready(); var last = CGEvent(source: nil)?.location, since = 0.0
        for _ in 0..<600 {
            guard token.live else { return false }
            if watched { since = ProcessInfo.processInfo.systemUptime - w.last }
            if since >= rest, !held() { return true }
            usleep(50_000)
            if !watched { let p = CGEvent(source: nil)?.location; since = p == last ? since + 0.05 : 0; last = p }
        }
        return false
    }
    /// Waits until the hand that clicked Send has left the mouse: still for 0.2 s, for 2 s at most.
    static func settle(_ token: StopToken) {
        var last = CGEvent(source: nil)?.location, still = 0
        for _ in 0..<40 where token.live && still < 4 {
            usleep(50_000); let p = CGEvent(source: nil)?.location
            still = p == last && !held() ? still + 1 : 0; last = p
        }
    }
    /// Moves only the pointer. Works whatever app is in front, because nothing is pressed.
    static func nudge(_ n: Nudge, _ token: StopToken) -> Did {
        if !whole { return .refused(everywhere ? "macOS has allowed this, but riftdrive must be quit and opened again before it can move the pointer." : "Moving the pointer needs access to your whole Mac. You can choose it in Setup.") }
        if held() { return .refused("A key or mouse button is being held down.") }
        guard let from = CGEvent(source: nil)?.location, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return .refused("macOS did not say where the pointer is.") }
        var id = CGDirectDisplayID(), count: UInt32 = 0
        let area = CGGetDisplaysWithPoint(from, 1, &id, &count) == .success && count > 0 ? CGDisplayBounds(id) : CGDisplayBounds(CGMainDisplayID())
        let g = Grip(front, token); defer { g.release() }
        let path = n.path(from: from, in: area)
        for p in path { if let c = glide(to: p, g) { return ended(c, begun: false, "") } }
        guard let q = CGEvent(source: nil)?.location, let p = path.last else { return .unsure("macOS did not say where the pointer is.") }
        return hypot(q.x - p.x, q.y - p.y) <= 2 ? .sent(Did.there) : .unsure("The pointer is not where it was sent.")
    }
    static func drag(_ a: Item, _ b: Item, _ look: Look, holding: CGEventFlags = [], _ token: StopToken) -> Did {
        if let why = allowed(look) { return .refused(why) }
        if held() { return .refused("A key or mouse button is being held down.") }
        let g = Grip(look.pid, token); defer { g.release() }
        let (p1, w1) = spot(a, look, token); guard let from = p1 else { return token.live ? .refused(w1) : .stopped }
        let (p2, w2) = spot(b, look, token); guard let to = p2 else { return token.live ? .refused(w2) : .stopped }
        // Bringing the end into view can move the start. A known control is found again below; words in a picture cannot be.
        if look.parts[a.ref] == nil, !look.windowFrame.isNull, !look.windowFrame.contains(CGPoint(x: b.frame.midX, y: b.frame.midY)) { return .refused("Both ends must be visible at once.") }
        guard under(from, look, look.parts[a.ref]) else { return .refused("The start is covered or moved.") }
        guard under(to, look, look.parts[b.ref]) else { return .refused("The place to drop it is covered or moved.") }
        if let c = glide(to: from, g) { return ended(c, begun: false, "") }
        guard under(from, look, look.parts[a.ref]) else { return .refused("Something else moved over the start.") }
        if let c = g.hold(holding) { return ended(c, begun: false, "") }
        let undone = "The drag was not finished. riftdrive went back to the start and let go."
        if let c = g.press(.left, from, clicks: 1) { return ended(c, begun: false, "") }
        if let c = g.wait(120) { return ended(c, begun: true, undone) }
        for i in 1...24 {
            let k = Double(i) / 24
            if let c = g.drag(CGPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)) ?? g.wait(14) { return ended(c, begun: true, undone) }
        }
        if let c = g.wait(80) ?? g.drop(to) { return ended(c, begun: true, undone) }
        return .sent("Dragged")
    }
    static func scroll(_ item: Item?, _ x: Int, _ y: Int, _ look: Look, _ token: StopToken) -> Did {
        if let why = allowed(look) { return .refused(why) }
        if held() { return .refused("A key or mouse button is being held down.") }   // for example Control, which zooms
        let g = Grip(look.pid, token); defer { g.release() }
        // With a sheet open, the middle of the window can lie outside it, and the wheel would turn for the window behind.
        let field = look.sheet.map { $0.intersection(look.windowFrame) }.flatMap { $0.isNull || $0.height < 40 ? nil : $0 } ?? look.windowFrame
        var p = CGPoint(x: field.midX, y: field.midY)
        if let item { let (q, why) = spot(item, look, token); guard let q else { return token.live ? .refused(why) : .stopped }; p = q }
        else {
            guard !look.windowFrame.isNull, bring(look, token) else { return token.live ? .refused("There is no window to scroll.") : .stopped }
            // The wheel turns whatever is under the pointer. The middle of the window can be under riftdrive's own panel, or on a part that does not
            // scroll, and then nothing moved. So: a place in this window that is not covered, and if there is one, a place on the part that scrolls.
            if let q = choose(places(field), free: { under($0, look, nil, quiet: true) }, scrolls: { scrollable($0) }) {
                if q != p { Grip.onCut?("scroll: the middle of the window was covered or does not scroll, using another place in it") }
                p = q
            }
        }
        guard under(p, look, nil) else { return .refused("Another window covers that place.") }
        if let c = glide(to: p, g) { return ended(c, begun: false, "") }
        // The wheel goes to whatever is under the pointer, not to the app in front, so that is what is checked.
        for n in 0..<max(abs(x), abs(y)) {
            if n % 5 == 0, !under(p, look, nil) { return n == 0 ? .refused("Another window covers that place.") : .unsure("Another window appeared while scrolling.") }
            if let c = g.wheel(x: Int32(x.signum()) * 3, y: Int32(y.signum()) * 3) ?? g.wait(18) { return ended(c, begun: true, "It scrolled part of the way.") }
        }
        return .sent("Scrolled")
    }

    /// Places in a window where the wheel may be turned, the middle first. All well inside, away from title bar, toolbar and edges.
    static func places(_ f: CGRect) -> [CGPoint] {
        guard f.width >= 120, f.height >= 120 else { return [CGPoint(x: f.midX, y: f.midY)] }
        return [(0.5, 0.5), (0.5, 0.66), (0.5, 0.36), (0.33, 0.5), (0.67, 0.5), (0.33, 0.66), (0.67, 0.66), (0.33, 0.36), (0.67, 0.36), (0.5, 0.8), (0.2, 0.5), (0.8, 0.5)].map { CGPoint(x: (f.minX + f.width * $0.0).rounded(), y: (f.minY + f.height * $0.1).rounded()) }
    }
    /// The first place that is free and on something that scrolls. Without one, the first that is free. nil: every place is covered.
    static func choose(_ places: [CGPoint], free: (CGPoint) -> Bool, scrolls: (CGPoint) -> Bool) -> CGPoint? {
        let open = places.filter(free)
        return open.first(where: scrolls) ?? open.first
    }
    /// True when what is under this point lies in a web page or a scrolling list or text.
    private static func scrollable(_ p: CGPoint) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success, var e = hit else { return false }
        for _ in 0..<30 {
            let role = AX.words(AX.get(e, kAXRoleAttribute)); if role == "AXScrollArea" || role == "AXWebArea" { return true }
            guard let up = AX.part(AX.get(e, kAXParentAttribute)) else { return false }; e = up
        }
        return false
    }
    /// The control that would receive typing now, if it belongs to the reviewed app and is not a password field.
    static func focus(_ look: Look) -> (AXUIElement?, String) {
        guard front() == look.pid else { return (nil, "\(look.sight.app) is not in front.") }
        if IsSecureEventInputEnabled() { return (nil, "A password field or secure prompt is active. Please do that part yourself.") }
        let app = AXUIElementCreateApplication(look.pid); AXUIElementSetMessagingTimeout(app, 0.6)
        guard let e = AX.part(AX.get(app, kAXFocusedUIElementAttribute)) else { return (nil, "") }
        if AX.words(AX.get(e, kAXSubroleAttribute)) == "AXSecureTextField" { return (nil, "That is a password field. Please type it yourself.") }
        return (e, "")
    }
    /// `find`: ⌘F was the step before. `spare`: the window's only search field, for when ⌘F did not put the caret anywhere.
    static func type(_ text: String, into item: Item?, find: Bool = false, spare: Item? = nil, _ look: Look, _ token: StopToken) -> Did {
        if let why = allowed(look, posting: false) { return .refused(why) }
        if held() { return .refused("A key or mouse button is being held down.") }
        guard bring(look, token) else { return token.live ? .refused("\(look.sight.app) did not come to the front.") : .stopped }
        if let item {
            if item.secure { return .refused("That is a password field. Please type it yourself.") }
            guard let e = look.parts[item.ref] else { return .refused("Text cannot be typed into words in a picture. Click there first.") }
            if AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success || (AX.get(e, kAXFocusedAttribute) as? Bool) != true {
                let c = click(item, look, right: false, count: 1, token); guard case .sent = c else { return c }
                usleep(150_000)
            }
        }
        func ready(_ e: AXUIElement?) -> Bool { e.map { f in let r = AX.words(AX.get(f, kAXRoleAttribute)); return Eyes.typing.contains(r) || (r != "AXWebArea" && AX.get(f, kAXSelectedTextRangeAttribute) != nil) } ?? false }
        var (field, why) = focus(look)
        // An app moves the caret a moment after a key such as ⌘F. Looking only once was too early in Maps. Up to 1.2 s, and nothing is typed before
        // a field really has the caret. After ⌘F a document that still has it gets the same time, or the search words could land in the document.
        if item == nil {
            let hand = hits()
            for _ in 0..<12 {
                let paper = find && field.map { AX.words(AX.get($0, kAXRoleAttribute)) } == kAXTextAreaRole
                if !why.isEmpty || (ready(field) && !paper) { break }
                guard token.live else { return .stopped }
                usleep(100_000)
                if hits() != hand { return .taken("You used the mouse or keyboard, so riftdrive stepped back.") }
                (field, why) = focus(look)
            }
            if why.isEmpty, !ready(field), let spare { return type(text, into: spare, look, token) }
        }
        // On a slide one click selects the box; a double-click opens its text.
        if why.isEmpty, !ready(field), let item, Rules.slides.contains(look.sight.bundle) {
            let c = click(item, look, right: false, count: 2, token); guard case .sent = c else { return c }
            usleep(300_000); (field, why) = focus(look)
        }
        if !why.isEmpty { return .refused(why) }
        // Maps hides its search box behind an open place card, and ⌘F does nothing then. The assistant must hear why, or it only tries the same again.
        let none = Rules.noField(look.sight)
        // A web page or a button can also have focus, and there plain letters are commands. Only editable text counts.
        guard let field else { return .refused(Rules.slides.contains(look.sight.bundle) ? "No text is open for editing. Double-click the title or body box, or use View > Outline." : none) }
        let role = AX.words(AX.get(field, kAXRoleAttribute))
        guard Eyes.typing.contains(role) || (role != "AXWebArea" && AX.get(field, kAXSelectedTextRangeAttribute) != nil) else { return .refused(Rules.slides.contains(look.sight.bundle) ? "No text is open for editing. Double-click the title or body box, or use View > Outline." : none) }
        if !whole {
            guard token.live else { return .stopped }
            if AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
                usleep(200_000)
                return (AX.get(field, kAXValueAttribute) as? String)?.contains(text) == true ? .sent(Did.typed) : .unsure("Text was inserted, but the field does not show exactly that text.")
            }
        }
        let g = Grip(look.pid, token, whole ? .live : .only(look.pid)); defer { g.release() }
        var started = false
        for piece in pieces(text) {
            if IsSecureEventInputEnabled() { return started ? .unsure("A password field became active part-way through typing.") : .refused("A password field or secure prompt is active. Please do that part yourself.") }
            if let c = piece == "\n" ? g.tap(CGKeyCode(kVK_Return)) : g.text(piece) { return ended(c, begun: started, "Only part of the text was typed.") }
            started = true
            if let c = g.wait(12) { return ended(c, begun: true, "Only part of the text may have been typed.") }
        }
        usleep(200_000)
        // Read back what can be read. Only an exact match counts as checked.
        if let now = AX.get(field, kAXValueAttribute) as? String { return now.contains(text) ? .sent(Did.typed) : .unsure("Typed, but the field does not show exactly that text.") }
        return .unsure("Typed, but this app does not let riftdrive read it back.")
    }
    /// Pieces of at most 16 units that never split a character. New lines stand alone.
    static func pieces(_ text: String) -> [String] {
        var out: [String] = [], part = ""
        for c in text {
            if c.isNewline { if !part.isEmpty { out.append(part); part = "" }; out.append("\n"); continue }
            if part.utf16.count + String(c).utf16.count > 16 && !part.isEmpty { out.append(part); part = "" }
            part.append(c)
        }
        if !part.isEmpty { out.append(part) }
        return out
    }
    static func key(_ k: KeyPress, _ map: [String: KeyMap.Key], _ look: Look, _ token: StopToken) -> Did {
        if let why = allowed(look, posting: false) { return .refused(why) }
        if held() { return .refused("A key or mouse button is being held down.") }
        let g = Grip(look.pid, token, whole ? .live : .only(look.pid)); defer { g.release() }
        guard let known = KeyMap.named[k.key] ?? map[k.key] else { return .refused("That key is not on this keyboard layout.") }
        guard bring(look, token) else { return token.live ? .refused("\(look.sight.app) did not come to the front.") : .stopped }
        let (_, why) = focus(look); if !why.isEmpty { return .refused(why) }
        guard token.live else { return .stopped }
        var f: CGEventFlags = []
        if k.command { f.insert(.maskCommand) }; if k.option { f.insert(.maskAlternate) }; if k.control { f.insert(.maskControl) }; if k.shift || known.shift { f.insert(.maskShift) }
        if let c = g.hold(f) ?? g.tap(known.code, extra: KeyMap.function.contains(k.key) ? .maskSecondaryFn : []) { return ended(c, begun: false, "") }
        return .sent("Pressed \(k.shown)")
    }
    /// Chooses a command by its names in the live menu bar, so changed shortcuts do not matter.
    static func menu(_ path: [String], _ look: Look, _ token: StopToken) -> Did {
        if let why = allowed(look, posting: false) { return .refused(why) }
        guard bring(look, token) else { return token.live ? .refused("\(look.sight.app) did not come to the front.") : .stopped }
        let app = AXUIElementCreateApplication(look.pid); AXUIElementSetMessagingTimeout(app, 1)
        guard var at = AX.part(AX.get(app, kAXMenuBarAttribute)) else { return .refused("This app's menus cannot be read.") }
        for name in path {
            guard token.live else { return .stopped }
            var kids = AX.parts(AX.get(at, kAXChildrenAttribute))
            if kids.count == 1, AX.words(AX.get(kids[0], kAXRoleAttribute)) == kAXMenuRole { kids = AX.parts(AX.get(kids[0], kAXChildrenAttribute)) }
            let hits = kids.filter { Sight.plain(AX.words(AX.get($0, kAXTitleAttribute))) == Sight.plain(name) }
            guard hits.count == 1 else { return .refused(hits.isEmpty ? "There is no “\(name)” in that menu." : "“\(name)” appears more than once in that menu.") }
            at = hits[0]
        }
        guard (AX.get(at, kAXEnabledAttribute) as? Bool) == true else { return .refused("That menu command is not available now.") }
        guard token.live, front() == look.pid else { return token.live ? .refused("The app in front changed.") : .stopped }
        func ticked() -> Bool { !AX.words(AX.get(at, "AXMenuItemMarkChar")).isEmpty }
        let was = ticked(), r = AXUIElementPerformAction(at, kAXPressAction as CFString)
        // A tick says that the choice is in effect, so the assistant need not look for another way to make it.
        if r == .success { usleep(150_000); if ticked() { return .sent("Chose \(path.last ?? ""). It is \(was ? "still" : "now") ticked in the menu, so it is in effect") } }
        return r == .success ? .sent("Chose \(path.last ?? "")") : r == .cannotComplete ? .unsure("The app did not confirm the command.") : .refused("The app refused the command.")
    }
}

/// Hears the owner's mouse the moment it moves. macOS's counters of hardware input are refreshed only about twice a second (measured on
/// macOS 27.3), too late to give way at once. It listens only, changes no event, hears no keys, and keeps nothing but two numbers and a time.
/// It runs while a task uses the mouse and goes to sleep a minute later.
final class HandWatch: @unchecked Sendable {
    static let shared = HandWatch()
    private let lock = NSLock(); private var tap: CFMachPort?, tried = -100.0, used = 0.0, on = false
    private var m: UInt32 = 0, h: [UInt32] = [0, 0, 0], at = -100.0
    var moves: UInt32 { lock.lock(); defer { lock.unlock() }; return m }
    var buttons: [UInt32] { lock.lock(); defer { lock.unlock() }; return h }
    var last: Double { lock.lock(); defer { lock.unlock() }; return at }
    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    /// Starts or wakes it. False when macOS does not allow it; then the counters are used.
    func ready() -> Bool {
        lock.lock(); defer { lock.unlock() }; let t = Self.now; used = t
        if let tap { if !on { CGEvent.tapEnable(tap: tap, enable: true); on = true; at = t }; return true }
        guard t - tried > 10 else { return false }; tried = t
        guard AXIsProcessTrusted() else { return false }
        let kinds: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        guard let made = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: kinds.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) }, callback: { _, type, e, me in
            Unmanaged<HandWatch>.fromOpaque(me!).takeUnretainedValue().hear(type, e); return Unmanaged.passUnretained(e)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()), let source = CFMachPortCreateRunLoopSource(nil, made, 0) else { return false }
        tap = made; on = true; at = t; Grip.countsMoves = false
        let thread = Thread { CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes); CFRunLoopRun() }; thread.qualityOfService = .userInteractive; thread.name = "riftdrive hand"; thread.start()
        return true
    }
    private func hear(_ type: CGEventType, _ e: CGEvent) {
        lock.lock(); defer { lock.unlock() }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let tap { CGEvent.tapEnable(tap: tap, enable: true) }; return }
        // Hardware, or something that says it is. Not riftdrive's own events, and not those another program posts under its own name.
        guard e.getIntegerValueField(.eventSourceUserData) != Hands.mark, e.getIntegerValueField(.eventSourceUnixProcessID) == 0 || e.getIntegerValueField(.eventSourceStateID) == Int64(CGEventSourceStateID.hidSystemState.rawValue) else { return }
        at = Self.now; if let b = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].firstIndex(of: type) { h[b] &+= 1 } else { m &+= 1 }
        if at - used > 60, let tap { CGEvent.tapEnable(tap: tap, enable: false); on = false }
    }
}

/// Which key gives which character on the keyboard layout in use. Build on the main thread.
enum KeyMap {
    struct Key { var code: CGKeyCode, shift = false }
    static let function: Set<String> = ["up", "down", "left", "right", "home", "end", "pageup", "pagedown", "forwarddelete", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12"]
    static let named: [String: Key] = [("return", kVK_Return), ("tab", kVK_Tab), ("space", kVK_Space), ("escape", kVK_Escape), ("delete", kVK_Delete), ("forwarddelete", kVK_ForwardDelete),
        ("up", kVK_UpArrow), ("down", kVK_DownArrow), ("left", kVK_LeftArrow), ("right", kVK_RightArrow), ("home", kVK_Home), ("end", kVK_End), ("pageup", kVK_PageUp), ("pagedown", kVK_PageDown),
        ("f1", kVK_F1), ("f2", kVK_F2), ("f3", kVK_F3), ("f4", kVK_F4), ("f5", kVK_F5), ("f6", kVK_F6), ("f7", kVK_F7), ("f8", kVK_F8), ("f9", kVK_F9), ("f10", kVK_F10), ("f11", kVK_F11), ("f12", kVK_F12)]
        .reduce(into: [:]) { $0[$1.0] = Key(code: CGKeyCode($1.1)) }
    @MainActor static func current() -> [String: Key] {
        guard let s = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let raw = TISGetInputSourceProperty(s, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var out: [String: Key] = [:]
        data.withUnsafeBytes { buffer in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for shift in [false, true] {
                for code in 0..<128 where !named.values.contains(where: { Int($0.code) == code }) {
                    var dead: UInt32 = 0, n = 0, chars = [UniChar](repeating: 0, count: 4)
                    guard UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), shift ? 2 : 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &n, &chars) == noErr, n == 1 else { continue }
                    let c = String(utf16CodeUnits: chars, count: 1).lowercased()
                    if out[c] == nil { out[c] = Key(code: CGKeyCode(code), shift: shift && c.uppercased() == c) }
                }
            }
        }
        return out
    }
}
