import Foundation

/// An answer belongs to the card that was on screen when the owner began to give it, and to no other.
/// Speech is recognised seconds after it was said and a button acts when it is let go, so the arrival of an answer proves nothing.
enum Approval {
    enum By { case click, typed, voice }
    /// Seconds a card must have been visible before an answer to it can begin.
    static let settle = 0.5
    /// `began`: the button went down, the first key of the typed words, or the first spoken word. nil: not known, so it does not count.
    static func fresh(_ began: Double?, shown: Double) -> Bool {
        guard let began else { return false }
        return began > shown + settle
    }
}

/// One card, shown once. Two cards with the same words are still two tickets.
struct Ticket: Equatable {
    let id: UUID, run: UUID, job: Int?, question: String, shown: Double
    /// Only the owner's own hand can say yes. A voice does not prove who is speaking.
    let hand: Bool
}

/// Holds the one open question of a task and whoever waits for its answer. Every answer is used once.
final class Desk {
    private(set) var ticket: Ticket?
    private var run = UUID(), reply: ((Bool?) -> Void)?

    /// A new card takes the place of the old one. Whoever waited on the old one hears that it is gone, never a yes.
    func put(_ question: String, job: Int?, hand: Bool, at: Double) {
        clear()
        ticket = Ticket(id: UUID(), run: run, job: job, question: question, shown: at, hand: hand)
    }
    func clear() { let old = reply; reply = nil; ticket = nil; old?(nil) }
    /// Stop, and the start of every run. No ticket from before is worth anything afterwards.
    func close() { run = UUID(); clear() }
    func wait(_ id: UUID?, _ then: @escaping (Bool?) -> Void) {
        guard let t = ticket, t.id == id, reply == nil else { return then(nil) }
        reply = then
    }
    func takes(_ yes: Bool, _ t: Ticket, job: Int?, began: Double?, by: Approval.By) -> Bool {
        guard ticket == t, t.run == run, t.job == job, Approval.fresh(began, shown: t.shown) else { return false }
        return !(yes && by == .voice && t.hand)
    }
    /// The one waiting for the answer. The ticket is used up before anyone hears it.
    func release() -> ((Bool?) -> Void)? { let r = reply; reply = nil; ticket = nil; return r }
}

/// Turns a place in the sound into the time it was heard, in the seconds of ProcessInfo.systemUptime.
struct SoundClock {
    private var marks: [(at: Double, up: Double)] = []
    /// When the microphone delivered its first sound. Nothing in this recording was said before it.
    private(set) var since: Double?
    mutating func heard(_ at: Double, _ up: Double) {
        if since == nil { since = up }
        if let m = marks.last, abs(m.up + at - m.at - up) < 0.02 { return }   // no gap
        marks.append((at, up))
        if marks.count > 2000 { marks.removeFirst(1000) }
    }
    func time(_ at: Double) -> Double? {
        guard at >= 0, let m = marks.last(where: { $0.at <= at }) else { return nil }
        return m.up + at - m.at
    }
}
