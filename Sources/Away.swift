import Cocoa
import IOKit.pwr_mgt

// Goes on with open tasks by itself while the owner is away. Off until the owner ticks it in the menu, and only in Go.
// Only what the owner asked for and did not stop. It never sends, buys, deletes, confirms or quits anything, and never runs a command:
// before such a step it leaves the task for the owner. Any sign of the owner ends it at once.
enum Away {
    static let key = "tasks.away"
    static let rest = 180.0                        // seconds without the owner's hand or words
    static let rounds = 25, daily = 100            // requests to the AI, for one task in one go and for one day
    static let tries = 2, pause = 1800.0, days = 7.0
    /// Off until the owner turns it on. From 0.23.13 test 2 to test 4 it was on from the start, and riftdrive began to use the Mac by itself after a few
    /// minutes without the owner. That was a mistake. Whoever never touched the switch has it off again.
    static var on: Bool { get { UserDefaults.standard.object(forKey: key) as? Bool ?? false } set { UserDefaults.standard.set(newValue, forKey: key) } }

    /// The task worked on last among those that can go on without the owner.
    static func pick(_ jobs: [Job], by service: String, now: Date = Date()) -> (job: Int, errand: Errand)? {
        var best: (job: Int, errand: Errand, at: Date)?
        for j in jobs where j.state != .stopped && j.asking == nil && !(j.spend ?? []).isEmpty && (j.spend ?? []).allSatisfy({ $0.by == service }) {
            let at = j.notes.last?.at ?? j.at; guard now.timeIntervalSince(at) < days * 86400 else { continue }
            for e in j.errands ?? [] where fit(e, now) { if best == nil || (at, e.id) > (best!.at, best!.errand.id) { best = (j.id, e, at) } }
        }
        return best.map { ($0.job, $0.errand) }
    }
    static func fit(_ e: Errand, _ now: Date) -> Bool {
        guard e.state == .waiting || e.state == .queued || e.state == .unsure && e.cut == true, e.needs == nil, (e.tries ?? 0) < tries else { return false }
        if let t = e.tried, now.timeIntervalSince(t) < pause { return false }
        // Heard without the name and nothing done for it yet: perhaps it was never meant for riftdrive.
        return (e.steps > 0 || e.heard != true) && !Before.dropped(e.whole)
    }
    /// Why this step has to wait for the owner, or nil. `risk` is what Ask Before Each Step would have asked about.
    static func holds(_ s: Step, risk: String?, bundle: String) -> String? {
        if case .quitApp = s { return "Quitting an app can lose something." }
        if Rules.shells.contains(bundle) { switch s { case .wait, .scroll, .nudge, .menuBar, .openApp, .openURL: return nil; default: return "This app can run commands." } }
        guard let risk else { return nil }
        // Only not knowing what an ordinary control does is not enough to stop. Everything with a known danger is.
        return risk.range(of: #"^(I do not know for certain what|I cannot (tell whether|see where)|.{1,80} often only opens something)"#, options: .regularExpression) != nil ? nil : risk
    }
    static func request(_ e: Errand) -> String { "Continue task \(e.id). First look at what is already done." + (e.state == .unsure || e.last.hasSuffix("(not confirmed)") ? " The last action was not confirmed: do not repeat it." : "") }
    /// For the message when the owner is back.
    static func news(_ e: Errand) -> String {
        let t = "“\(Sight.line(e.goal, 70))”"
        if e.state == .done { return "Done: \(t)" }
        if e.state == .stopped { return "Stopped: \(t)" }
        if let n = e.needs { return "Needs you: \(t). \(n)" }
        return e.state == .unsure && e.cut != true ? "Done, but not confirmed on the screen: \(t)" : "Not finished yet: \(t), \(e.steps) step\(e.steps == 1 ? "" : "s") so far"
    }

    struct Facts { var go = true, connected = true, online = true, reads = true, control = true, asking = false, busy = false, hold = false, locked = false, dark = false, awake: String?, quiet = 0.0, left = Away.daily }
    /// Why nothing is done now, in words for the menu. nil: it may begin.
    static func waits(_ f: Facts) -> String? {
        if !f.go { return "Only while Go is chosen under Use This Mac" }
        if !f.reads || !f.control { return "Needs Read Any App During Tasks and access to the Mac" }
        if !f.connected { return "Waiting for your AI model" }
        if !f.online { return "Waiting for the internet" }
        if f.asking { return "Waiting for your answer on the screen" }
        if f.hold { return "You pressed Stop. Goes on after your next request" }
        if f.left <= 0 { return "Used its \(daily) AI requests for today" }
        if f.locked || f.dark { return "Cannot work while the screen is locked or off" }
        if let a = f.awake { return "Waiting: \(a) keeps the screen on, perhaps a video or a call" }
        if f.busy || f.quiet < rest { return "Starts when you have been away for 3 minutes" }
        return nil
    }

    // MARK: The Mac
    static var locked: Bool { ((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool) ?? false }
    static var dark: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    /// Their only purpose is to keep the Mac awake, so they say nothing about a video or a call.
    static let keepers: Set<String> = ["caffeinate", "amphetamine", "keepingyouawake", "lungo", "theine", "caffeine"]
    /// Seconds since anybody, or any program, used the mouse or keyboard.
    static var still: Double { let any = CGEventType(rawValue: ~0)!; return min(CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any), CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)) }
    /// The same for the owner's own hand, without what programs post.
    static var hand: Double { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) }
    /// A program that keeps the screen on: a video, a call, a presentation. Nothing is started over that.
    static var awake: String? {
        var got: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&got) == kIOReturnSuccess, let all = got?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        for (pid, l) in all where pid.int32Value != getpid() { for a in l where ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains(a["AssertType"] as? String ?? "") && (a["AssertLevel"] as? Int ?? 0) > 0 {
            let name = NSRunningApplication(processIdentifier: pid.int32Value)?.localizedName ?? a["Process Name"] as? String ?? "another program"
            if !keepers.contains(name.lowercased()) { return name } } }
        return nil
    }
    /// Requests used today. Kept, so quitting does not start it over.
    private static func day() -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }
    static var used: Int { let p = (UserDefaults.standard.string(forKey: "tasks.away.used") ?? "").split(separator: " "); return p.count == 2 && p[0] == day() ? Int(p[1]) ?? 0 : 0 }
    static func count() { UserDefaults.standard.set("\(day()) \(used + 1)", forKey: "tasks.away.used") }
}
