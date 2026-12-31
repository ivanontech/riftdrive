import Cocoa
import Carbon.HIToolbox

/// Everything riftdrive is holding down during one action, and the only way that action posts input.
/// A release is built before its press, so nothing is pressed that cannot be let go.
/// `release()` works from any thread, runs once, and closes the grip: once it returns, that action posts nothing more.
final class Grip: @unchecked Sendable {
    enum Cut: Equatable { case stopped, person, bumped, front, event }   // bumped: only the pointer moved, nothing was pressed
    enum Signal: Equatable {
        case move(CGPoint), dragged(CGPoint), button(CGMouseButton, down: Bool, at: CGPoint, clicks: Int64)
        case key(CGKeyCode, down: Bool), text(String, down: Bool), wheel(x: Int32, y: Int32)
    }
    /// `prepare` builds an event and returns the closure that posts it, or nil if macOS would not build it.
    struct Port {
        var prepare: (Signal, CGEventFlags) -> (() -> Void)?
        var person: () -> [UInt32]      // hardware: keys, left, right, other buttons, modifiers
        var pointer: () -> CGPoint?
        var front: () -> pid_t
        var sleep: (UInt32) -> Void     // microseconds
        var moves: () -> UInt32 = { 0 } // hardware: the mouse or trackpad moved
        var hits: () -> UInt32 = { 0 }  // hardware: a mouse button went down, known at once
    }
    /// Does macOS add riftdrive's own presses to the counters meant for real hardware? Apple does not say, so it is learned
    /// from the first press. nil: not known yet; then only more presses tha riftdrive made itself count as the person's.
    nonisolated(unsafe) static var countsOurs: Bool?
    /// Why an action was cut short, in numbers, for the diagnostics log.
    nonisolated(unsafe) static var onCut: ((String) -> Void)?
    static let slop: CGFloat = 12       // points the pointer may stray before it counts as the person's hand
    /// Hardware movements that count as a hand. A calm hand never gets 12 points away, because each of riftdrive's own steps pulls the
    /// pointer back; counting its movements notices it within a few hundredths of a second. One or two are a knock on the desk.
    static let few: UInt32 = 3

    private static let clock = DispatchQueue(label: "local.opendive.clock", qos: .userInteractive)
    /// A pause that is really that long. macOS may stretch usleep about fourfold for a program in the background; strict timers it keeps.
    static func rest(_ us: UInt32) {
        let done = DispatchSemaphore(value: 0), t = DispatchSource.makeTimerSource(flags: .strict, queue: clock)
        t.schedule(deadline: .now() + .microseconds(Int(us)), leeway: .nanoseconds(0)); t.setEventHandler { done.signal() }; t.resume()
        done.wait(); t.cancel()
    }
    private static let door = NSLock()
    nonisolated(unsafe) private static weak var current: Grip?
    /// Stop and Quit call this. Lets go at once instead of waiting for the action to notice.
    static func letGo() { door.lock(); let g = current; door.unlock(); g?.release() }

    /// The same question for movement. nil until the first glide has been judged.
    nonisolated(unsafe) static var countsMoves: Bool?
    nonisolated(unsafe) private static var glide: (still: UInt32, steps: UInt32, at: UInt64)?
    private let pid: pid_t, token: StopToken, port: Port, start: [UInt32], still: UInt32, calm: UInt32
    private var steps: UInt32 = 0
    private let lock = NSLock()
    private var closed = false, ours: [UInt32] = [0, 0, 0, 0, 0], trail: [CGPoint] = []
    private var lift: (() -> Void)?, back: (() -> Void)?, dragged = false       // held button
    private var keyUp: (() -> Void)?, modifiers: [() -> Void] = [], flags: CGEventFlags = []

    init(_ pid: pid_t, _ token: StopToken, _ port: Port = .live) {
        self.pid = pid; self.token = token; self.port = port; start = port.person(); still = port.moves(); calm = port.hits()
        Grip.learn(start)
        Grip.door.lock()
        if Grip.countsMoves == nil, let g = Grip.glide, DispatchTime.now().uptimeNanoseconds - g.at > 100_000_000 { let n = still &- g.still; Grip.glide = nil; if n == 0 { Grip.countsMoves = false } else if n >= g.steps, n <= g.steps &+ 2 { Grip.countsMoves = true } }
        Grip.current = self; Grip.door.unlock()
    }
    deinit { release() }

    // MARK: May it go on?
    func why() -> Cut? { lock.lock(); defer { lock.unlock() }; return reason() }
    private func reason() -> Cut? {
        if closed || !token.live { return .stopped }
        let now = port.person()
        guard now.count == start.count, start.count == ours.count else { return .person }
        for i in now.indices {
            let extra = now[i] &- start[i], mine = Grip.countsOurs == false ? 0 : ours[i]
            if extra > mine { note("\(["key", "left button", "right button", "other button", "modifier key"][i]) \(extra) times, own \(ours[i]), own counted \(Grip.countsOurs.map { $0 ? "yes" : "no" } ?? "unknown")"); return .person }
        }
        if port.hits() != calm { note("a mouse button was pressed"); return .person }
        // Only while the pointer is in use; typing does not mind it. Should a later macOS count riftdrive's own steps too, they are taken off.
        if !trail.isEmpty { let n = port.moves() &- still; if n >= Grip.few, Grip.countsMoves == false || n > steps &+ 2 || (Grip.countsMoves == nil && n < steps) { note("the mouse moved \(n) times, own steps \(steps)"); return .bumped } }
        if let p = port.pointer(), !trail.isEmpty { let far = Grip.stray(p, trail); if far > Grip.slop { note("pointer \(Int(far)) points off the path, step \(trail.count)"); return .bumped } }
        return port.front() == pid ? nil : .front
    }
    private var noted = false
    private func note(_ s: String) { if !noted { noted = true; Grip.onCut?(s) } }
    private var pressedAt: UInt64 = 0
    private struct Pending { var start, ours: [UInt32], at: UInt64 }
    nonisolated(unsafe) private static var pending: Pending?
    /// Judged when the next action begins, at least 0.1 s later, because a counter may be late. Mixed numbers teach nothing.
    private static func learn(_ now: [UInt32]) {
        door.lock(); let p = pending; pending = nil; door.unlock()
        guard countsOurs == nil, let p, DispatchTime.now().uptimeNanoseconds - p.at > 100_000_000, now.count == p.start.count else { return }
        let used = p.ours.indices.filter { p.ours[$0] > 0 }
        if used.allSatisfy({ now[$0] == p.start[$0] }) { countsOurs = false } else if used.allSatisfy({ now[$0] &- p.start[$0] == p.ours[$0] }) { countsOurs = true }
        if let c = countsOurs { onCut?("learned: macOS \(c ? "counts" : "does not count") riftdrive's own presses as hardware") }
    }
    private func own(_ i: Int) { ours[i] &+= 1; if pressedAt == 0 { pressedAt = DispatchTime.now().uptimeNanoseconds } }
    /// How far the pointer is from the path just travelled, corner by corner.
    static func stray(_ p: CGPoint, _ path: [CGPoint]) -> CGFloat {
        guard let first = path.first else { return 0 }
        return zip(path, path.dropFirst()).map { distance(p, $0, $1) }.min() ?? distance(p, first, first)
    }
    /// Distance to the stretch just travelled, because macOS may report the pointer a few steps late.
    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, n = dx * dx + dy * dy
        let k = n == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / n))
        return hypot(p.x - a.x - k * dx, p.y - a.y - k * dy)
    }
    /// Sleeps in short slices so an interruption is seen within about 10 ms.
    func wait(_ ms: UInt32) -> Cut? {
        var left = ms
        while left > 0 { if let c = why() { return c }; let n = min(left, 10); port.sleep(n * 1000); left -= n }
        return why()
    }

    // MARK: Actions. nil means posted; otherwise nothing was posted.
    private func act(_ body: () -> Bool) -> Cut? {
        lock.lock(); defer { lock.unlock() }
        if let c = reason() { return c }
        return body() ? nil : .event
    }
    private func went(_ p: CGPoint) { steps &+= 1; trail.append(p); if trail.count > 6 { trail.removeFirst() } }
    func move(_ p: CGPoint) -> Cut? {
        act {
            guard lift == nil, let go = port.prepare(.move(p), flags) else { return false }
            // The path begins where the pointer was. Without this, a report that is one event late looks like a hand on the mouse.
            if trail.isEmpty, let from = port.pointer() { trail.append(from) }
            go(); went(p); return true
        }
    }
    func press(_ b: CGMouseButton, _ p: CGPoint, clicks: Int64) -> Cut? {
        act {
            guard lift == nil, let down = port.prepare(.button(b, down: true, at: p, clicks: clicks), flags), let up = port.prepare(.button(b, down: false, at: p, clicks: clicks), flags),
                  let home = port.prepare(.dragged(p), flags) else { return false }
            lift = up; back = home; dragged = false
            own(b == .left ? 1 : b == .right ? 2 : 3); down(); went(p); return true
        }
    }
    /// Left button only, after press().
    func drag(_ p: CGPoint) -> Cut? {
        act { guard lift != nil, let go = port.prepare(.dragged(p), flags) else { return false }; dragged = true; go(); went(p); return true }
    }
    /// Ends a click where it began. Does nothing if Stop already let go.
    func up() { lock.lock(); defer { lock.unlock() }; lift?(); lift = nil; back = nil; dragged = false }
    /// Ends a drag at its destination.
    func drop(_ p: CGPoint) -> Cut? {
        act {
            guard lift != nil, let there = port.prepare(.button(.left, down: false, at: p, clicks: 1), flags) else { return false }
            there(); lift = nil; back = nil; dragged = false; went(p); return true
        }
    }
    /// Really presses the modifier keys, as CGEvent.h asks, and marks later events with them.
    func hold(_ want: CGEventFlags) -> Cut? {
        let all: [(CGEventFlags, Int)] = [(.maskControl, kVK_Control), (.maskAlternate, kVK_Option), (.maskShift, kVK_Shift), (.maskCommand, kVK_Command)]
        for (flag, code) in all where want.contains(flag) && !flags.contains(flag) {
            let c = act {
                let before = flags, after = flags.union(flag)
                guard let down = port.prepare(.key(CGKeyCode(code), down: true), after), let up = port.prepare(.key(CGKeyCode(code), down: false), before) else { return false }
                modifiers.append(up); flags = after; own(4); down(); return true
            }
            if let c { return c }
        }
        return want.isEmpty ? nil : wait(10)
    }
    /// One key, down and up. `extra` adds flags that are not held keys, such as fn for arrows.
    func tap(_ code: CGKeyCode, extra: CGEventFlags = []) -> Cut? { strike(.key(code, down: true), .key(code, down: false), extra, 20) }
    func text(_ s: String) -> Cut? { strike(.text(s, down: true), .text(s, down: false), [], 0) }
    private func strike(_ d: Signal, _ u: Signal, _ extra: CGEventFlags, _ ms: UInt32) -> Cut? {
        let c = act {
            guard keyUp == nil, let down = port.prepare(d, flags.union(extra)), let up = port.prepare(u, flags.union(extra)) else { return false }
            keyUp = up; own(0); down(); return true
        }
        if let c { return c }
        // An interruption here still ends in the same key-up, so it is reported by the next call.
        if ms > 0 { _ = wait(ms) }
        lock.lock(); keyUp?(); keyUp = nil; lock.unlock(); return nil
    }
    func wheel(x: Int32, y: Int32) -> Cut? {
        act { guard let go = port.prepare(.wheel(x: x, y: y), flags) else { return false }; go(); return true }
    }

    // MARK: Let go
    /// Key, then button, then modifiers. An unfinished drag goes back to where it began first, because letting go
    /// there usually changes nothing, while letting go part-way drops the item on whatever is underneath.
    func release() {
        lock.lock(); defer { lock.unlock() }
        if !closed, Grip.countsOurs == nil, pressedAt > 0 { Grip.door.lock(); Grip.pending = Pending(start: start, ours: ours, at: DispatchTime.now().uptimeNanoseconds); Grip.door.unlock() }
        if !closed, steps >= 5 { Grip.door.lock(); if Grip.countsMoves == nil { Grip.glide = (still, steps, DispatchTime.now().uptimeNanoseconds) }; Grip.door.unlock() }
        closed = true
        keyUp?(); keyUp = nil
        if dragged { back?() }
        lift?(); lift = nil; back = nil; dragged = false
        for up in modifiers.reversed() { up() }
        modifiers = []; flags = []
    }
}

extension Grip.Port {
    private static let source: CGEventSource? = { let s = CGEventSource(stateID: .privateState); s?.localEventsSuppressionInterval = 0; return s }()
    static let live = make(nil)
    /// With Choose Apps, macOS drops input sent to the whole session. Keys and text sent to the one allowed app can still arrive.
    static func only(_ pid: pid_t) -> Grip.Port { make(pid) }
    private static func make(_ pid: pid_t?) -> Grip.Port { Grip.Port(
        prepare: { signal, flags in
            let e: CGEvent?
            switch signal {
            case .move(let p): e = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
            case .dragged(let p): e = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)
            case .button(let b, let down, let p, let clicks):
                let t: CGEventType = b == .left ? (down ? .leftMouseDown : .leftMouseUp) : b == .right ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .otherMouseDown : .otherMouseUp)
                e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: b)
                e?.setIntegerValueField(.mouseEventClickState, value: clicks)
            case .key(let code, let down): e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            case .text(let s, let down):
                var units = Array(s.utf16)
                e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            case .wheel(let x, let y): e = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)
            }
            guard let e else { return nil }
            e.flags = flags; e.setIntegerValueField(.eventSourceUserData, value: Hands.mark)
            return { if let pid { e.postToPid(pid) } else { e.post(tap: .cgSessionEventTap) } }
        },
        person: { Hands.person() },
        pointer: { CGEvent(source: nil)?.location },
        front: { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 },
        sleep: { Grip.rest($0) },
        moves: { Hands.moves() }, hits: { Hands.hits() }) }
}
