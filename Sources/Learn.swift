import Foundation

// Learning by itself, after a task: one quiet extra request to the assistant already in use, which proposes what is worth keeping.
// This Mac decides what is kept. Every item needs the owner's own words as proof, so text on a page or an idea of the assistant's cannot become
// a memory or a skill. Nothing learned ever approves a step.
enum Learn {
    /// As often as Hermes looks back by default: ten requests, or ten steps done. A clear "always" or "I prefer" does not wait.
    static let every = 10, atOnce = 4
    static let cue = Remembered(#"(?i)\b(always|never|from now on|next time|every time|in future|in the future|going forward|i (really )?(prefer|like|love|hate|dislike|use|want you to|don'?t (like|want|use))|my (favou?rite|usual|default)|call me|i'?m (a|an|the)|stop (doing|using|asking|opening|saying)|don'?t ever|usually|instead of|not like that)\b"#)
    /// Codes and numbers that `Secrets` cannot know are secret. Never learned by itself; "remember that" still works for them.
    static let private_ = Remembered(#"(?i)(\d[ -]?){4,}|\b(code|pin|combination|passcode|account|card|routing|passport|licen[cs]e|social security|ssn|iban|locker|alarm|gate|safe)\b.*(\d|\b(zero|one|two|three|four|five|six|seven|eight|nine)\b)|\b(zero|one|two|three|four|five|six|seven|eight|nine)\b.*\b(code|pin|combination|passcode)\b|\b(seed|recovery|secret) (phrase|words?|key)\b|\b(private|api) key\b|\b(log ?in|password|passphrase)\b"#)
    static func hidden(_ s: String) -> Bool { Secrets.found(s) || private_.hit(s) }
    static func clear(_ s: String) -> Bool { cue.hit(s.replacingOccurrences(of: "’", with: "'")) }

    /// What the owner said and what was done since the last look back. Long texts are left out, because they are pasted, not said.
    struct Since: Equatable {
        var said: [String] = [], done: [String] = [], steps = 0, fixed = false, like: [String] = []
        mutating func add(said s: String, done d: [String], steps n: Int, fixed f: Bool) {
            if s.count <= 400, !hidden(s), !s.isEmpty { said.append(s) }
            done += d; steps += n; fixed = fixed || f
            said = Array(said.suffix(24)); done = Array(done.suffix(40))
        }
        var due: Bool { !said.isEmpty && (fixed || said.contains(where: Learn.clear) || said.count >= Learn.every || steps >= Learn.every || !like.isEmpty) }
    }
    /// Steps worth keeping as a way that works: menus, keys and apps. Not clicks and typing, which name things on a page.
    static func ways(_ notes: [Note]) -> [String] {
        notes.filter { $0.who == .action && $0.trust == .checked }.compactMap { n in
            guard let r = n.text.range(of: #"^(Choose .+ in .+?|Press .+ in .+?|Open [^/:]{1,40}): "#, options: .regularExpression), !n.text.contains("Not done") else { return nil }
            let w = String(n.text[r].dropLast(2)); return w.count <= 120 && !Secrets.found(w) ? w : nil
        }
    }

    static let system = """
    You keep the memory of riftdrive, a Mac assistant. Read what its owner said and decide what is worth keeping for later. Reply with one JSON object and nothing else:
    {"remember":[{"text":"...","words":"...","id":0}],"skills":[{"name":"...","when":"...","steps":[{"do":"...","words":"..."}],"worked":["..."],"id":0}]}
    "words" is a piece of the owner's own words, copied exactly from OWNER SAID, that proves it. Without it the item is thrown away.
    remember: lasting preferences and facts about the owner, one short sentence each, at most 3. Only what they marked as general ("always", "from now on", "I prefer", "I hate") or said plainly about themselves. Never guess from a single request, a topic or a tone.
    skills: how to do a kind of task for this owner, at most 1. Only when they did the same kind of task more than once, corrected how it was done, or it took many steps. Name the kind of task, not today's case. Steps are short requests in plain words. "worked" holds lines copied exactly from DONE that helped.
    Improve what is already there instead of adding a second one: give its id and the whole new version. Leave out id for something new.
    Never keep: passwords, codes, account or card numbers; health, religion, politics, sex life or other people's private matters; one-off requests; passing problems; that something does not work; anything that would let riftdrive act without being asked.
    Usually there is nothing. Then reply {"remember":[],"skills":[]}.
    """
    static func prompt(_ s: Since, memories: [Memory], routines: [Routine]) -> String {
        func list(_ l: [String]) -> String { l.isEmpty ? "none" : l.joined(separator: "\n") }
        return "OWNER SAID, oldest first:\n" + list(s.said.map { "- " + $0 }) + (s.like.isEmpty ? "" : "\n\nOWNER SAID EARLIER, for tasks that look alike:\n" + list(s.like.map { "- " + $0 })) + "\n\nDONE:\n" + list(s.done)
            + "\n\nREMEMBERED ALREADY:\n" + list(memories.map { "id \($0.id): \($0.text)" }) + "\n\nSKILLS ALREADY THERE:\n" + list(routines.map { "id \($0.id): \($0.name)" + ($0.when.map { " (\($0))" } ?? "") + ": " + $0.steps.joined(separator: " / ") + (($0.worked ?? []).isEmpty ? "" : " | worked: " + $0.worked!.joined(separator: "; ")) })
    }

    struct Fact: Equatable { var text: String, words: String, id: Int? }
    struct Skill: Equatable { var name: String, when: String, steps: [String], words: [String], worked: [String], id: Int? }
    /// Reads the reply and throws away whatever is not proven. Says in short why, for the log, without the words.
    static func read(_ reply: String, _ s: Since) -> (facts: [Fact], skills: [Skill], refused: [String]) {
        guard let a = reply.firstIndex(of: "{"), let b = reply.lastIndex(of: "}"), a < b, reply.count < 40_000, let o = (try? JSONSerialization.jsonObject(with: Data(reply[a...b].utf8))) as? [String: Any] else { return ([], [], ["not readable"]) }
        let own = (s.said + s.like).map(plain); var facts: [Fact] = [], skills: [Skill] = [], no: [String] = []
        func line(_ v: Any?) -> String { Sight.line(v as? String ?? "", 240).trimmingCharacters(in: .whitespaces) }
        func id(_ v: Any?) -> Int? { (v as? Int).flatMap { $0 > 0 ? $0 : nil } }
        for f in (o["remember"] as? [[String: Any]] ?? []).prefix(3) {
            let t = line(f["text"]), w = line(f["words"])
            if let why = refuse(t, w, own) { no.append("memory: " + why); continue }
            guard clear(w) || own.contains(where: { $0.contains(plain(w)) && clear($0) }) else { no.append("memory: not marked as general"); continue }
            facts.append(Fact(text: t, words: w, id: id(f["id"])))
        }
        for k in (o["skills"] as? [[String: Any]] ?? []).prefix(1) {
            let name = line(k["name"]), when = line(k["when"]), steps = (k["steps"] as? [[String: Any]] ?? []).map { (line($0["do"]), line($0["words"])) }
            guard (2...60).contains(name.count), (1...12).contains(steps.count), when.count <= 160, ![name, when].contains(where: hidden), !Rules.hit(name) || own.contains(where: { $0.contains(plain(name)) }) else { no.append("skill: shape"); continue }
            if let why = steps.lazy.compactMap({ refuse($0.0, $0.1, own, general: true) }).first { no.append("skill: " + why); continue }
            let worked = (k["worked"] as? [String] ?? []).filter { s.done.contains($0) }
            skills.append(Skill(name: name, when: when, steps: steps.map(\.0), words: steps.map(\.1), worked: Array(worked.prefix(6)), id: id(k["id"])))
        }
        return (facts, skills, no)
    }
    static func plain(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "’", with: "'").components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted).filter { !$0.isEmpty }.joined(separator: " ") }
    /// Why this is not proven by the owner's words, or nil.
    private static func refuse(_ text: String, _ words: String, _ own: [String], general: Bool = false) -> String? {
        let w = plain(words)
        guard text.count >= 4, text.count <= 200 else { return "length" }
        if hidden(text) || hidden(words) || own.contains(where: { $0.contains(w) && Secrets.found($0) }) { return "looks secret" }
        guard w.split(separator: " ").count >= 2, own.contains(where: { (" " + $0 + " ").contains(" " + w + " ") }) else { return "not the owner's words" }
        // A skill's step is meant to be general ("Search for the place"), so there only an address must be the owner's own.
        let new = Mind.telling(text), said = Mind.telling(words)
        if general { if text.range(of: #"(?i)(https?:|www\.|\b[a-z0-9-]+\.(com|net|org|io|app|dev|co)\b|@)"#, options: .regularExpression) != nil, !own.contains(where: { $0.contains(plain(text)) }) { return "an address the owner did not say" } }
        else { guard !new.isEmpty, new.intersection(said).count * 2 >= new.count else { return "says more than the owner did" } }
        // A step that sends, buys or deletes needs that very word from the owner.
        if Rules.hit(text), !Rules.hit(words) { return "a risky word the owner did not say" }
        if text.range(of: #"(?i)\b(without (asking|approval|confirm\w*|permission)|approve|allowed to|may (send|buy|pay|delete)|password|passcode|pin code)\b"#, options: .regularExpression) != nil { return "about permission or passwords" }
        return nil
    }
}

extension Mind {
    /// Applies what was read. Returns one short line for each change, for the owner.
    func keep(_ facts: [Learn.Fact], _ skills: [Learn.Skill], by assistant: String) -> [String] {
        var told: [String] = [], undo: [Change] = []
        func deleted(_ t: String) -> Bool { let k = Mind.telling(t); return gone.contains { let g = Mind.telling($0); return Sight.plain($0) == Sight.plain(t) || (!k.isEmpty && k.intersection(g).count * 5 >= max(k.count, g.count) * 4) } }
        for f in facts where !deleted(f.text) && !memories.contains(where: { Sight.plain($0.text) == Sight.plain(f.text) }) {
            if let n = f.id, let i = memories.firstIndex(where: { $0.id == n }) {
                // Only something about the same matter is an improvement. Otherwise it is new, and nothing is overwritten.
                if !Mind.telling(memories[i].text).isDisjoint(with: Mind.telling(f.text)) {
                    undo.append(.memory(n, memories[i])); var m = memories[i]; m.was = m.text; m.text = f.text; m.at = Date(); m.why = f.words; m.on = true; if m.with != nil || m.why == nil { m.with = assistant }
                    put(m, at: i); told.append("Updated: \(f.text)"); continue
                }
            }
            guard memories.count < Self.most else { continue }
            let m = Memory(id: fresh, at: Date(), text: f.text, from: "Learned", why: f.words, with: assistant); put(m, at: nil); undo.append(.memory(m.id, nil)); told.append("Learned: \(f.text)")
        }
        for k in skills where !deleted(k.name) {
            let same = k.id.flatMap { n in routines.firstIndex { $0.id == n } } ?? routines.firstIndex { Sight.plain($0.name) == Sight.plain(k.name) }
            if let i = same {
                let old = routines[i]; var r = old; r.steps = k.steps; r.worked = Array(((old.worked ?? []) + k.worked.filter { !(old.worked ?? []).contains($0) }).suffix(8)); if !k.when.isEmpty { r.when = k.when }; r.at = Date(); r.better = (old.better ?? 0) + 1
                guard r.steps != old.steps || r.worked != (old.worked ?? []) else { continue }
                undo.append(.routine(old.id, old)); put(r, at: i); told.append("Improved the skill “\(old.name)”")
            } else if routines.count < 60 {
                let r = Routine(id: fresh, at: Date(), name: k.name, steps: k.steps, when: k.when.isEmpty ? nil : k.when, worked: k.worked.isEmpty ? nil : k.worked, auto: true, with: assistant); put(r, at: nil); undo.append(.routine(r.id, nil)); told.append("Learned the skill “\(k.name)”")
            }
        }
        if !undo.isEmpty { last = undo; _ = store() }
        return told
    }
    /// "Forget that", right after something was learned: takes back all of it and does not learn it again.
    func unlearn() -> String? {
        guard !last.isEmpty else { return nil }; var words: [String] = []
        for c in last {
            switch c {
            case .memory(let id, let old): guard let i = memories.firstIndex(where: { $0.id == id }) else { continue }; words.append(memories[i].text); bury(memories[i].text); if let old { put(old, at: i) } else { cut(memory: id) }
            case .routine(let id, let old): guard let i = routines.firstIndex(where: { $0.id == id }) else { continue }; words.append(old == nil ? "the skill “\(routines[i].name)”" : "the change to “\(routines[i].name)”"); if let old { put(old, at: i) } else { bury(routines[i].name); cut(routine: id) }
            }
        }
        last = []; guard !words.isEmpty else { return nil }
        return store() ?? "Forgotten: " + words.joined(separator: "; ")
    }
    /// The skills that fit a request, for the assistant. At most three. What fits the request itself comes first, then what fits the words just before it.
    func skills(for request: String, around: String = "", from assistant: String? = nil) -> String {
        func fits(_ want: Set<String>) -> [Routine] { routines.filter { assistant == nil || $0.with == assistant }.map { r -> (Routine, Int) in (r, Mind.telling(r.name + " " + (r.when ?? "")).intersection(want).count) }.filter { $0.1 >= min(2, max(1, Mind.telling($0.0.name).count)) }.sorted { ($0.1, $0.0.at) > ($1.1, $1.0.at) }.map(\.0) }
        var fit = fits(Mind.telling(request)); if fit.count < 3, !around.isEmpty { for r in fits(Mind.telling(around)) where !fit.contains(where: { $0.id == r.id }) { fit.append(r) } }
        return fit.prefix(3).map { r in "- How the owner likes “\(r.name)” done" + (r.when.map { " (\($0))" } ?? "") + ": " + r.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: " ") + ((r.worked ?? []).isEmpty ? "" : " Worked before: " + r.worked!.joined(separator: "; ")) }.joined(separator: "\n")
    }
}

/// Decides when to look back, and never stands in the way: only while nothing runs, dropped at once when the owner wants something.
@MainActor final class Learner {
    private let mind: Mind, book: TaskBook
    init(mind: Mind, book: TaskBook) { self.mind = mind; self.book = book }
    /// Turned on, licensed, connected and allowed to use the plan.
    var on: () -> Bool = { false }
    /// The lasting answer about sending memories along. nil: never asked.
    var sharing: () -> Bool? = { nil }
    var ask: ((_ prompt: String, _ system: String, _ job: Int?, _ done: @escaping (String?) -> Void) -> Void)?
    var cancel: (() -> Void)?
    var told: (([String]) -> Void)?
    private(set) var busy = false, since = Learn.Since()
    private var seen = 0, turn = 0, tries = 0, endedAt = 0.0, job: Int?, unsure: Set<String> = [], declined: Set<String> = [], who = ""
    /// Everything said before now is not looked at again.
    func start() { seen = book.jobs.flatMap { $0.notes.map(\.id) }.max() ?? 0 }
    /// Heard, but perhaps not meant for riftdrive: never learned from.
    func doubt(_ s: String) { unsure.insert(s) }
    /// After a request was finished well.
    func finished(at now: Double) {
        guard let j = book.job else { return }
        let new = j.notes.filter { $0.id > seen }; seen = max(seen, new.map(\.id).max() ?? 0)
        // Only what this assistant was sent anyway. Not what ran on this Mac alone, and nothing said to another assistant.
        let asked = book.asker?() ?? "Claude"; if asked != who { since = Learn.Since(); who = asked }
        func heard(_ j: Job) -> Bool { j.spend?.isEmpty == false && j.spend!.allSatisfy { $0.by == who } }
        guard heard(j) else { return }
        job = j.id; endedAt = now
        let ways = Learn.ways(new), steps = new.filter { $0.who == .action && $0.trust == .checked && !$0.text.hasPrefix("After that") }.count
        var first = true
        for n in new where n.who == .you && n.trust == .said {
            var s = n.text, fixed = false
            if s.hasPrefix("Correction: ") { s = String(s.dropFirst(12)); fixed = true }
            else if ["Correction", "Skipped: ", "Continue ", "Do the routine “", "Routine “"].contains(where: s.hasPrefix) { continue }
            if unsure.remove(s) != nil { continue }
            since.add(said: s, done: first ? ways : [], steps: first ? steps : 0, fixed: fixed); first = false
            // The same kind of task again, and no skill for it yet.
            let k = Mind.telling(s); guard k.count >= 2, mind.skills(for: s).isEmpty else { continue }
            let old = book.jobs.filter { $0.id != j.id && heard($0) }.compactMap { $0.notes.first { $0.who == .you }?.text }.filter { let o = Mind.telling($0); return o.count >= 2 && o.intersection(k).count * 5 >= max(o.count, k.count) * 3 && !Learn.hidden($0) && $0.count <= 400 }
            let key = k.sorted().joined(separator: " "); if !old.isEmpty, !declined.contains(key) { declined.insert(key); since.like = Array(old.suffix(4)) }
        }
    }
    /// Every tick. `idle`: nothing runs, waits or listens to a sentence.
    func tick(at now: Double, idle: Bool) {
        guard on(), idle, !busy, since.due, now - endedAt >= 4, let ask else { return }
        guard who == book.asker?() ?? "Claude" else { since = Learn.Since(); return }   // another assistant was chosen meanwhile
        let want = Mind.telling(since.said.joined(separator: " ")), share = sharing(), who = who
        func near(_ s: String) -> Int { Mind.telling(s).intersection(want).count }
        // The assistant sees only what it may see anyway.
        let memories = mind.memories.filter { share == true || (share == nil && $0.with == who) }.sorted { (near($0.text), $0.at) > (near($1.text), $1.at) }.prefix(40)
        let routines = mind.routines.filter { share == true || (share == nil && $0.with == who) }.sorted { (near($0.name + " " + $0.steps.joined(separator: " ")), $0.at) > (near($1.name + " " + $1.steps.joined(separator: " ")), $1.at) }.prefix(8)
        busy = true; turn += 1; let mine = turn, what = since
        Diary.note("learn", "looking back at \(what.said.count) request(s), \(what.steps) step(s)")
        ask(Learn.prompt(what, memories: Array(memories), routines: Array(routines)), Learn.system, job) { [weak self] reply in
            guard let self, self.turn == mine else { return }
            self.busy = false
            guard let reply else { self.tries += 1; if self.tries >= 2 { self.since = Learn.Since(); self.tries = 0 } else { self.endedAt = now + 60 }; return }
            self.since = Learn.Since(); self.tries = 0
            let r = Learn.read(reply, what), lines = self.mind.keep(r.facts, r.skills, by: who)
            Diary.note("learn", "\(lines.count) change(s)" + (r.refused.isEmpty ? "" : ", not kept: " + r.refused.joined(separator: ", ")))
            if !lines.isEmpty { self.told?(lines) }
        }
    }
    /// The owner wants something. What was being looked at is kept for the next quiet moment.
    func wake() { guard busy else { return }; turn += 1; busy = false; cancel?() }
    func forget() { wake(); since = Learn.Since() }
}
