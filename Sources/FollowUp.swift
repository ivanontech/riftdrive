import Foundation

// Work that riftdrive handed to another assistant, such as a chat in Hermes, and the going back to it. Different from Away: the owner is there, Talk is on,
// and only what was handed over at the owner's request is looked at again. Stop ends all of it. Nothing of this starts by itself after a start of riftdrive.

/// Where the work went, in the words on the screen, and when to look again. Kept with the task.
struct Handoff: Codable, Equatable {
    var app: String, chat: String, asked: String, at: Date, due: Date
    /// How often it was looked at, what was seen last, and how many messages riftdrive sent there while following up.
    var looks = 0, last = "", sent = 0
    var place: String { chat.isEmpty ? app : "“\(chat)” in \(app)" }
}

enum FollowUp {
    /// Seconds until the first look, and the most between two. Each look costs two or three requests to the AI, so the pauses grow.
    static let first = 60.0, longest = 600.0, looks = 12, rounds = 10, mostSent = 2, hours = 6.0
    /// Seconds the owner's hand and voice have to rest before the pointer is used for a look.
    static let rest = 6.0
    static func wait(_ looks: Int) -> Double { min(longest, first * pow(1.6, Double(looks))) }

    /// The handed-over task whose time has come, the longest due first. `ids`: handed over since Talk was pressed.
    static func pick(_ jobs: [Job], ids: Set<Int>, by service: String, now: Date = Date()) -> (job: Int, errand: Errand)? {
        var best: (job: Int, errand: Errand, due: Date)?
        for j in jobs where j.asking == nil && (j.spend ?? []).allSatisfy({ $0.by == service }) {
            for e in j.errands ?? [] { guard let h = e.hand, ids.contains(e.id), e.state == .waiting, e.needs == nil, h.looks < looks, h.due <= now, now.timeIntervalSince(h.at) < hours * 3600 else { continue }
                if best == nil || h.due < best!.due { best = (j.id, e, h.due) } } }
        return best.map { ($0.job, $0.errand) }
    }
    struct Facts { var listening = true, go = true, ready = true, asking = false, busy = false, hold = false, resting = false, speaking = false, dark = false, hand = 100.0, said = 100.0, left = 100 }
    /// Why no look is taken now. nil: it may begin.
    static func waits(_ f: Facts) -> String? {
        if !f.listening { return "Talk is off" }
        if !f.go { return "only in Go" }
        if f.hold { return "stopped" }
        if f.resting { return "paused" }
        if !f.ready { return "the AI, the internet or access to the Mac is missing" }
        if f.asking { return "a question is open" }
        if f.busy { return "working on something else" }
        if f.speaking || f.said < rest { return "the owner is speaking" }
        if f.hand < rest { return "the owner has the mouse or keyboard" }
        if f.dark { return "the screen is locked or off" }
        if f.left <= 0 { return "used its requests for today" }
        return nil
    }
    static func request(_ e: Errand) -> String { "Continue task \(e.id). Look at \(e.hand?.place ?? "the chat") now and see how far it is." }

    /// What is only the owner's to say. Another assistant asks "shall I publish it?", and a yes from riftdrive would be the owner's yes.
    static let consent = #"(?i)(^\s*(yes|yep|yeah|sure|ok(ay)?|go ahead|do it|approved?|confirmed?|agreed)\b|\b(i|we) (approve|confirm|agree|authori[sz]e)\b|\b(approved|go ahead|you (may|can|have (my|the) (ok|okay|permission|approval)))\b|\b(owner|warren) (approves?|approved|agrees?|agreed|says? yes|said yes|confirms?|confirmed)\b)"#
    static let heavy = #"(?i)\b(publish\w*|releas\w*|deploy\w*|merg(e|ing)|push(es|ing)?|pay\w*|buy\w*|purchas\w*|spend\w*|order|delet\w*|remov\w*|eras\w*|transfer\w*|withdraw\w*|sign(s|ing)?|install\w*|post(s|ing)?|tweet\w*|e-?mail\w*|password|passphrase|api key|token|secret)\b"#
    /// Why this message may not go out without the owner, or nil. Words the owner used for this task are fine: "ask it to publish" was the owner's own wish.
    static func reaches(_ text: String, _ request: String) -> String? {
        if Secrets.found(text) { return "It looks like a password or key." }
        if text.range(of: consent, options: .regularExpression) != nil { return "It would say yes in the owner's name." }
        func stems(_ s: String) -> Set<String> {
            guard let r = try? NSRegularExpression(pattern: heavy) else { return [] }
            return Set(r.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0].lowercased().replacingOccurrences(of: "-", with: "").prefix(4)) } })
        }
        // "Do not publish" only repeats a limit.
        let plain = text.replacingOccurrences(of: #"(?i)\b(do not|don['’]?t|never|without|no) (\w+ ){0,3}?(publish\w*|releas\w*|deploy\w*|merg\w*|push\w*|pay\w*|buy\w*|purchas\w*|spend\w*|order\w*|delet\w*|remov\w*|eras\w*|transfer\w*|withdraw\w*|sign\w*|install\w*|post\w*|tweet\w*|e-?mail\w*)"#, with: "", options: .regularExpression)
        return stems(plain).isSubset(of: stems(request)) ? nil : "It asks for something the owner did not ask for in this task."
    }
    /// Why this step has to wait for the owner while riftdrive follows up, or nil. A message may go to the chat the work was handed to, and nowhere else.
    static func holds(_ s: Step, risk: String?, sight: Sight, item: Item?, hand: Handoff, request: String) -> String? {
        let there = Sight.plain(sight.app) == Sight.plain(hand.app), open = shows(hand.chat, sight)
        if case .type(let text, _) = s { guard there, open else { return "This is not the chat the work was handed to." }; return reaches(text, request) }
        if sends(s, item), there {
            guard open else { return "The chat “\(hand.chat)” is not the one that is open." }
            guard hand.sent < mostSent else { return "It already wrote there \(mostSent) times by itself." }
            return nil
        }
        return Away.holds(s, risk: risk, bundle: sight.bundle)
    }
    static func sends(_ s: Step, _ item: Item?) -> Bool {
        if case .key(let k) = s { return k == KeyPress.parse("return") }
        if case .click(_, false, 1, _) = s, let i = item { return i.role == "button" && i.label.range(of: #"(?i)^\s*(send|submit)( (message|prompt))?\s*$"#, options: .regularExpression) != nil }
        return false
    }
    /// The chat's name is on the screen as a heading, as the window's title, or twice: in the list and above the chat. Its name in the list alone is not enough.
    static func shows(_ chat: String, _ s: Sight) -> Bool {
        let c = Readings.bare(chat); guard c.count >= 2 else { return false }
        func has(_ t: String) -> Bool { (" " + Readings.bare(t) + " ").contains(" " + c + " ") }
        return has(s.window) || s.items.contains { $0.role == "heading" && has($0.label) } || s.items.filter { has($0.label) }.count >= 2
    }
    /// For the owner, when riftdrive stops looking.
    static func tired(_ e: Errand) -> String { "I looked at \(e.hand?.place ?? "that chat") \(e.hand?.looks ?? 0) times and it is not finished. Say “check \(e.hand?.chat ?? "it")” when I should look again." }
}

/// "Pause for a minute", "hold on", "go on". Done by riftdrive itself, at once, without the assistant.
enum Rest: Equatable {
    case on(Double?), off                      // seconds; nil: until the owner says go on
    static let most = 3600.0
    private static let numbers = ["a": 1.0, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30, "forty five": 45, "half a": 0.5, "a few": 3, "a couple of": 2, "a couple": 2, "sixty": 60]
    /// `resting`: a pause is running, so "go on" ends it. The whole sentence has to be about the pause: "pause the video" is a request like any other.
    static func parse(_ text: String, resting: Bool, working: Bool) -> Rest? {
        var s = " " + Turns.words(text).joined(separator: " ") + " "
        for w in ["riftdrive", "rift drive", "please", "okay", "ok", "just", "now", "can you", "could you", "hey", "for me"] { s = s.replacingOccurrences(of: " \(w) ", with: " ") }
        s = s.trimmingCharacters(in: .whitespaces)
        if resting, s.range(of: #"^(go on|go ahead|resume|continue|carry on|keep going|unpause|you can (go on|continue|resume)|back to (it|work)|i m back|im back)( with (it|that|the (work|task|tasks)))?$"#, options: .regularExpression) != nil { return .off }
        let time = #"(half a|a few|a couple of|a couple|an|a|forty five|[a-z]+|\d{1,3}) (seconds?|secs?|minutes?|mins?|hours?|moments?)"#
        guard let r = s.range(of: #"^(pause|hold on|hold|wait|hang on|stand by|standby|take a break|stop working|give me|pause (it|this|that|work|working|everything|the (work|task|tasks)))( for)?( ("# + time + #"))?$"#, options: .regularExpression), r == s.startIndex..<s.endIndex else { return nil }
        if let t = s.range(of: time + "$", options: .regularExpression) {
            var p = s[t].split(separator: " ").map(String.init); let unit = p.removeLast(), n = p.joined(separator: " ")
            guard let v = numbers[n] ?? Double(n) else { return nil }
            let one = unit.hasPrefix("h") ? 3600.0 : unit.hasPrefix("m") && !unit.hasPrefix("mo") ? 60 : unit.hasPrefix("mo") ? 30 : 1
            return .on(min(most, max(5, v * one)))
        }
        // Without a time it needs something to pause, and plain words for it. "Wait" alone is said all the time.
        return working && s.range(of: #"^(pause( (it|this|that|work|working|everything|the (work|task|tasks)))?|hold on|hang on|stand by|standby|take a break)$"#, options: .regularExpression) != nil ? .on(nil) : nil
    }
    static func words(_ s: Double?) -> String {
        guard let s else { return "Paused. Say “go on” when I should continue." }
        let t = s >= 120 ? "\(Int((s / 60).rounded())) minutes" : s >= 60 ? "a minute" : "\(Int(s)) seconds"
        return "Paused for \(t). Say “go on” to continue sooner."
    }
}
