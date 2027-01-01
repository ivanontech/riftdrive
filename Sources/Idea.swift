import Foundation

/// Thinking aloud. Sentences that are no request used to be held back and lost. Now they are kept for a few minutes, on this Mac and only in memory, and when
/// the owner pauses they go to the assistant as one question: what is the idea, what are its parts, what is missing. The answer is a brief, never a step.
/// "I have an idea" opens it on purpose: from then on everything said is a note, until "do it", "send it to Hermes" or "never mind".
struct Ideas {
    /// Seconds of quiet before a brief is asked for, how long notes are kept without a new one, and the least time between two briefs.
    static let pause = 6.0, quick = 4.0, life = 180.0, openLife = 300.0, gap = 15.0
    /// Without "I have an idea", one short sentence is not an idea: two sentences, or this many words.
    static let fewest = 12, most = 30
    private(set) var notes: [String] = [], open = false, lastAt = -1e9, sent = 0, sentAt = -1e9
    var count: Int { notes.count }
    /// Notes the assistant has not seen yet.
    var unsent: [String] { Array(notes[min(sent, notes.count)...]) }

    enum Said: Equatable { case begin(String?), act, drop, note }
    private static let lead = #"(?:(?:hey|ok|okay|so|yes|yeah|alright|now|please|riftdrive)[, ]+)*"#
    /// Read on this Mac, before any assistant.
    static func command(_ text: String) -> Said {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        if let r = t.range(of: "(?i)^" + lead + #"(?:(?:i have|i've got|i got|here's|here is) an idea|(?:let me|let's|i want to|i am going to|i'm going to) (?:think (?:out loud|aloud)|brainstorm)|idea mode|think with me|brainstorm with me)\b[:,.! ]*"#, options: .regularExpression) {
            let rest = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces); return .begin(rest.split(separator: " ").count >= 2 ? rest : nil)
        }
        if t.range(of: "(?i)^" + lead + #"(?:do it|do that|do this|go ahead|go for it|build it|build that|make it|make that|let's do it|run it|send (?:it|that|this|the brief|the idea)(?: over)? to [a-z]+[^.!?]*)[.! ]*$"#, options: .regularExpression) != nil { return .act }
        if t.range(of: "(?i)^" + lead + #"(?:never ?mind|forget it|forget that|scrap (?:it|that)|drop (?:it|that)|cancel (?:it|that|the idea))[.! ]*$"#, options: .regularExpression) != nil { return .drop }
        return .note
    }
    mutating func begin(at: Double) { tidy(at: at); open = true; lastAt = at }
    /// False: not kept. A password is never kept, and the same sentence not twice in a row.
    mutating func hear(_ text: String, at: Double) -> Bool {
        tidy(at: at)
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !Secrets.found(t), notes.last != t else { return false }
        notes.append(String(t.prefix(600))); lastAt = at
        if notes.count > Self.most { notes.removeFirst(); sent = max(0, sent - 1) }
        return true
    }
    /// Old notes are dropped, so a sentence from ten minutes ago never joins a new idea.
    mutating func tidy(at: Double) { if open || !notes.isEmpty, at - lastAt > (open ? Self.openLife : Self.life) { end() } }
    mutating func end() { notes = []; open = false; sent = 0 }
    /// The question for the assistant, when it is time for one: the owner has paused, nothing else is going on, and there is something new that is enough.
    mutating func due(at: Double, quiet: Double, idle: Bool) -> String? {
        tidy(at: at)
        let wait = open ? Self.quick : Self.pause
        guard idle, sent < notes.count, quiet > wait, at - lastAt > wait, at - sentAt > Self.gap else { return nil }
        guard open || notes.count >= 2 || notes.joined(separator: " ").split(separator: " ").count >= Self.fewest else { return nil }
        sent = notes.count; sentAt = at; return Self.request(notes)
    }
    static let head = "I was thinking aloud. These are my sentences, in order:"
    static func request(_ n: [String]) -> String { head + "\n" + n.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n") }
    /// For "do it" before the assistant has seen the last sentences.
    static func aside(_ n: [String]) -> String { "(What I said just before, thinking aloud: " + n.joined(separator: " ") + ")" }
}
