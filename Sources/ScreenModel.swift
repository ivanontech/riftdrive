import Foundation

// Pure rules for one screen session. No capture, window or permission API here.
// Every session starts with a click, has one reviewed scope, a time limit and a visible indicator.
enum ScreenUse: Equatable { case observe, record }
enum ScreenScope: Equatable { case window, display }

struct ScreenModel {
    // stuck: macOS has not confirmed that capture ended. Never shown as off, never rearmed.
    enum Phase: Equatable { case off, choosing, review, starting, live, stopping, stuck }
    enum Limit {
        static let choose = 300.0, review = 60.0, start = 60.0, firstPicture = 10.0
        static let hidden = 1.5, stop = 8.0, observe = 300.0, record = 600.0
    }
    private(set) var phase = Phase.off, use = ScreenUse.observe
    private(set) var id = 0, scope = "", reason = "Screen off"
    private var since = 0.0, hiddenSince: Double?

    var busy: Bool { phase != .off }
    /// True whenever capture might be running, including while it is being stopped.
    var capturing: Bool { phase == .starting || phase == .live || phase == .stopping || phase == .stuck }
    var allowed: Double { use == .record ? Limit.record : Limit.observe }

    mutating func choose(_ next: ScreenUse, at now: Double) -> Int? {
        guard phase == .off else { return nil }
        id += 1; use = next; scope = ""; reason = ""; move(.choosing, now); return id
    }
    mutating func picked(_ token: Int, scope text: String, at now: Double) -> Bool {
        guard token == id, phase == .choosing, !text.isEmpty else { return false }
        scope = text; move(.review, now); return true
    }
    mutating func confirm(_ token: Int, at now: Double) -> Bool {
        guard token == id, phase == .review, now - since < Limit.review else { return false }
        move(.starting, now); return true
    }
    mutating func started(_ token: Int, at now: Double) -> Bool {
        guard token == id, phase == .starting else { return false }
        move(.live, now); return true
    }
    /// Invalidates every outstanding callback. Returns true if capture still has to be torn down.
    mutating func stop(_ why: String, at now: Double) -> Bool {
        switch phase {
        case .off, .stopping, .stuck: return false
        case .choosing, .review: id += 1; reason = why; scope = ""; move(.off, now); return false
        case .starting, .live: id += 1; reason = why; move(.stopping, now); return true
        }
    }
    mutating func closed(confirmed: Bool, at now: Double) {
        guard phase == .stopping || phase == .stuck else { return }
        if confirmed { scope = ""; move(.off, now) } else { move(.stuck, now) }
    }
    /// Returns a reason when the session must stop now.
    mutating func tick(at now: Double, indicatorVisible: Bool, pictures: Int) -> String? {
        let age = now - since
        switch phase {
        case .off, .stuck: return nil
        case .choosing: return age >= Limit.choose ? "Nothing chosen · screen off" : nil
        case .review: return age >= Limit.review ? "Review expired · screen off" : nil
        case .stopping:
            if age >= Limit.stop { move(.stuck, now) }
            return nil
        case .starting, .live:
            if indicatorVisible { hiddenSince = nil }
            else {
                let first = hiddenSince ?? now; hiddenSince = first
                if now - first >= Limit.hidden { return "Capture notice was hidden · stopped" }
            }
            if phase == .starting { return age >= Limit.start ? "Capture did not start · stopped" : nil }
            if pictures == 0 && age >= Limit.firstPicture { return "No picture received · stopped" }
            return age >= allowed ? "Time limit reached · stopped" : nil
        }
    }
    func elapsed(at now: Double) -> String {
        guard phase == .live else { return "" }
        func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
        return clock(max(0, now - since)) + " of " + clock(allowed)
    }
    private mutating func move(_ next: Phase, _ now: Double) { phase = next; since = now; hiddenSince = nil }
}
