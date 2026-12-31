import Foundation

/// Finds text that should not be kept or sent: passwords, keys, card numbers, recovery phrases. Fixed patterns, so it can miss some.
enum Secrets {
    private static let patterns: [(String, Int)] = [   // pattern, and which group to hide (0: all of it)
        (#"(?i)\b(?:password|passcode|passphrase|pin(?: code)?|secret|api[ _-]?key|access[ _-]?token|security code|verification code|cvv|cvc)\b\s*(?:is|=|:)\s*["“']?(\S+)"#, 1),
        (#"\b(?:sk|pk|rk|ghp|gho|ghs|github_pat|xox[abprs]|glpat|hf|AKIA|ASIA|AIza)[-_A-Za-z0-9]{12,}"#, 0),
        (#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{4,}"#, 0),
        (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)"#, 0),
        (#"\b\d{3}-\d{2}-\d{4}\b"#, 0),
        (#"\b(?:0x)?[0-9a-fA-F]{64}\b"#, 0),
        (#"(?i)\b(?:seed|recovery|secret|mnemonic) (?:phrase|words)\b\W+(?:is\W+|are\W+)?((?:[a-z]{3,8}[ ,]+){11,}[a-z]{3,8})"#, 1)]
    static func ranges(_ s: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        for (p, n) in patterns {
            guard let r = try? NSRegularExpression(pattern: p) else { continue }
            for m in r.matches(in: s, range: NSRange(s.startIndex..., in: s)) { if let x = Range(m.range(at: n), in: s) { out.append(x) } }
        }
        if let r = try? NSRegularExpression(pattern: #"\b(?:\d[ -]?){13,19}\b"#) {
            for m in r.matches(in: s, range: NSRange(s.startIndex..., in: s)) { if let x = Range(m.range, in: s), luhn(s[x]) { out.append(x) } }
        }
        return out
    }
    static func found(_ s: String) -> Bool { !ranges(s).isEmpty }
    /// For anything written to disk.
    static func scrub(_ s: String) -> String {
        var t = s
        for r in ranges(s).sorted(by: { $0.lowerBound > $1.lowerBound }) where r.upperBound <= t.endIndex { t.replaceSubrange(r, with: "[hidden]") }
        return t
    }
    private static func luhn(_ s: Substring) -> Bool {
        let d = s.compactMap(\.wholeNumberValue); guard (13...19).contains(d.count), Set(d).count > 1 else { return false }
        return d.reversed().enumerated().reduce(0) { $0 + ($1.offset % 2 == 0 ? $1.element : $1.element * 2 > 9 ? $1.element * 2 - 9 : $1.element * 2) } % 10 == 0
    }
}

/// Something the owner asked to be remembered, for every task. It informs; it never allows anything.
struct Memory: Codable, Equatable, Identifiable { var id: Int, at: Date, text: String, from: String, on = true
    // Learned by riftdrive itself: the owner's words that prove it, the text before the last change, and the assistant that already heard those words.
    var why: String?, was: String?, with: String? }
/// A task the owner taught by doing it once: their own requests, in order, as plain words.
struct Routine: Codable, Equatable, Identifiable { var id: Int, at: Date, name: String, steps: [String]
    // For what kind of request, ways that worked, whether riftdrive made it, how often it was improved. Older versions skip these.
    var when: String?, worked: [String]?, auto: Bool?, better: Int?, with: String? }

@MainActor final class Mind {
    static let most = 200, longest = 500, sendLimit = 12000
    private(set) var memories: [Memory] = [], routines: [Routine] = [], fault: String?
    var onChange: (() -> Void)?
    private var damaged = false
    private struct Stored: Codable { var version = 1, memories: [Memory], routines: [Routine], gone: [String]? }
    /// Learned things the owner deleted. Not learned again.
    fileprivate(set) var gone: [String] = []
    enum Change { case memory(Int, Memory?), routine(Int, Routine?) }
    /// What the last look back changed, for "forget that".
    var last: [Change] = []
    var fresh: Int { next }
    func put(_ m: Memory, at i: Int?) { if let i { memories[i] = m } else { memories.append(m) } }
    func put(_ r: Routine, at i: Int?) { if let i { routines[i] = r } else { routines.append(r) } }
    func cut(memory id: Int) { memories.removeAll { $0.id == id } }
    func cut(routine id: Int) { routines.removeAll { $0.id == id } }
    func bury(_ t: String) { gone = Array((gone.filter { $0 != t } + [t]).suffix(200)) }
    func store() -> String? { save() }
    private let file: SafeFile
    init(file: SafeFile = SafeFile(name: "memory.json", limit: 2_000_000)) { self.file = file }

    func load() {
        switch file.read() {
        case .missing: break
        case .refused(let why): damaged = true; fault = why
        case .data(let d):
            guard let s = try? JSONDecoder().decode(Stored.self, from: d), s.version == 1 else { damaged = true; fault = "Saved memories could not be read. They were left as they are."; return }
            memories = s.memories; routines = s.routines; gone = s.gone ?? []; fault = file.protect(d)
        }
    }
    private func save() -> String? {
        onChange?()
        if damaged { return fault }
        guard let d = try? JSONEncoder().encode(Stored(memories: memories, routines: routines, gone: gone.isEmpty ? nil : gone)) else { return "It could not be saved." }
        fault = memories.isEmpty && routines.isEmpty && gone.isEmpty ? file.remove() : file.write(d); return fault
    }
    private var next: Int { max(memories.map(\.id).max() ?? 0, routines.map(\.id).max() ?? 0) + 1 }

    /// A reason it was not kept, or nil.
    func remember(_ text: String, from: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "There was nothing to remember." }
        guard t.count <= Self.longest else { return "That is too long to remember. Try one short sentence." }
        if Secrets.found(t) { return "That looks like a password, key or card number, so it was not kept." }
        if let i = memories.firstIndex(where: { Sight.plain($0.text) == Sight.plain(t) }) { memories[i].at = Date(); memories[i].on = true; return save() }
        guard memories.count < Self.most else { return "The memory list is full. Remove some first." }
        memories.append(Memory(id: next, at: Date(), text: t, from: from)); return save()
    }
    func edit(_ m: Memory) -> String? {
        guard let i = memories.firstIndex(where: { $0.id == m.id }) else { return nil }
        if Secrets.found(m.text) { return "That looks like a password, key or card number, so it was not kept." }
        guard !m.text.isEmpty, m.text.count <= Self.longest else { return "Use one short sentence." }
        var m = m; if m.text != memories[i].text { m.with = nil; m.why = nil; m.was = nil; m.from = "You wrote" }   // the owner's own version now
        memories[i] = m; return save()
    }
    func forget(_ id: Int) -> String? { if let m = memories.first(where: { $0.id == id }), m.why != nil { bury(m.text) }; memories.removeAll { $0.id == id }; return save() }
    /// The memories that share the most telling words with `words`. More than one means the owner should choose.
    func matching(_ words: String) -> [Memory] {
        let small: Set<String> = ["that", "the", "a", "an", "to", "my", "i", "is", "about", "what", "said", "you", "in", "for", "of", "and", "always", "use"]
        func key(_ s: String) -> Set<String> { Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }).subtracting(small) }
        let want = key(words); guard !want.isEmpty else { return [] }
        let scored = memories.map { ($0, key($0.text).intersection(want).count) }, best = scored.map(\.1).max() ?? 0
        return best * 2 >= want.count && best > 0 ? scored.filter { $0.1 == best }.map(\.0) : []
    }
    func clear() -> String? { memories = []; routines = []; gone = []; last = []; damaged = false; onChange?(); fault = file.remove(); return fault }

    func learn(_ name: String, _ steps: [String]) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines), s = steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !n.isEmpty, n.count <= 60 else { return "Give the routine a short name." }
        guard (1...20).contains(s.count) else { return s.isEmpty ? "There is nothing in this task to learn yet. Do it once first." : "A routine can have at most 20 steps." }
        if (s + [n]).contains(where: Secrets.found) { return "A step looks like it contains a password, key or card number, so the routine was not kept." }
        if let i = routines.firstIndex(where: { Sight.plain($0.name) == Sight.plain(n) }) { routines[i].steps = s; routines[i].at = Date() } else { routines.append(Routine(id: next, at: Date(), name: n, steps: s)) }
        return save()
    }
    func edit(_ r: Routine) -> String? {
        guard let i = routines.firstIndex(where: { $0.id == r.id }) else { return nil }
        guard !r.name.isEmpty, (1...20).contains(r.steps.count), !(r.steps + [r.name]).contains(where: Secrets.found) else { return "Give it a name and 1 to 20 steps, without passwords or keys." }
        var r = r; if r.steps != routines[i].steps || r.name != routines[i].name { r.with = nil }
        routines[i] = r; return save()
    }
    func drop(_ id: Int) -> String? { if let r = routines.first(where: { $0.id == id }), r.auto == true { bury(r.name) }; routines.removeAll { $0.id == id }; return save() }
    func routine(_ name: String) -> Routine? { let w = Sight.plain(name); return routines.first { Sight.plain($0.name) == w } }

    nonisolated static func telling(_ s: String) -> Set<String> {
        let small: Set<String> = ["that", "the", "a", "an", "to", "my", "i", "is", "are", "about", "what", "said", "you", "in", "on", "for", "of", "and", "it", "me", "with", "please", "can", "open", "make"]
        return Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 }.map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }).subtracting(small)
    }
    /// What goes along with a request, only if the owner agreed to share it. When not everything fits, the ones that
    /// share words with the request go first, then the newest, and the assistant is told that some were left out.
    /// `from`: only what was learned with this assistant, from words it had already been sent. That needs no new question about sharing.
    /// `around`: what the owner said just before. "Do the same for the other one" says nothing by itself.
    func shared(for request: String, around: String = "", from assistant: String? = nil) -> String {
        let want = Self.telling(request), near = Self.telling(around).subtracting(want), on = memories.filter { $0.on && (assistant == nil || $0.with == assistant) }
        let ranked = on.map { m -> (Memory, Int) in let w = Self.telling(m.text); return (m, 3 * w.intersection(want).count + w.intersection(near).count) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : ($0.0.at, $0.0.id) > ($1.0.at, $1.0.id) }.map(\.0)
        var picked: [Memory] = [], size = 0
        for m in ranked where size + m.text.count + 16 <= Self.sendLimit { size += m.text.count + 16; picked.append(m) }
        let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
        var out = picked.sorted { ($0.at, $0.id) > ($1.at, $1.id) }.map { "- [\(day.string(from: $0.at))] \($0.text)" }
        if picked.count < on.count { out.append("(\(on.count - picked.count) more are saved but did not fit. If the answer may depend on one, tell the owner to check Memory.)") }
        let how = skills(for: request, around: around, from: assistant); if !how.isEmpty { out.append(how) }
        return out.joined(separator: "\n")
    }

    // MARK: Taking it along
    /// Readable text the owner can keep, move to another Mac or bring into a differently signed copy. Not encrypted.
    struct Parcel: Codable { var kind: String, version: Int, memories: [Memory], routines: [Routine] }
    func export() -> Data? { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return try? e.encode(Parcel(kind: "riftdrive memory", version: 1, memories: memories, routines: routines)) }
    /// Adds what is not there yet. Nothing is replaced or removed. Every line goes through the same rules as a spoken one.
    func bring(_ d: Data) -> String {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard d.count <= 2_000_000, let b = try? dec.decode(Parcel.self, from: d), ["riftdrive memory", "Open Dive memory"].contains(b.kind), b.version == 1 else { return "This is not a riftdrive memory file. Nothing was changed." }
        if damaged { return fault ?? "Saved memories could not be read." }
        var added = 0, skipped = 0
        for m in b.memories {
            let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if memories.contains(where: { Sight.plain($0.text) == Sight.plain(t) }) { continue }
            guard !t.isEmpty, t.count <= Self.longest, !Secrets.found(t), memories.count < Self.most else { skipped += 1; continue }
            memories.append(Memory(id: next, at: m.at, text: t, from: "Imported", on: m.on)); added += 1
        }
        for r in b.routines where !routines.contains(where: { Sight.plain($0.name) == Sight.plain(r.name) }) {
            guard !r.name.isEmpty, r.name.count <= 60, (1...20).contains(r.steps.count), !(r.steps + [r.name]).contains(where: Secrets.found) else { skipped += 1; continue }
            routines.append(Routine(id: next, at: r.at, name: r.name, steps: r.steps)); added += 1
        }
        return save() ?? "Added \(added)." + (skipped > 0 ? " Left out \(skipped) that did not fit the rules." : "")
    }

    // MARK: What was said
    enum Said: Equatable { case remember(String), forget(String), unlearn, list, learn(String), run(String), resume(String?), tasks }
    /// Read on this Mac, before any assistant. nil: not about memory.
    static func command(_ text: String, routine: (String) -> Bool, task: (String) -> Bool = { _ in true }) -> Said? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let l = t.last, ".!?".contains(l) { t.removeLast() }
        if let r = t.range(of: #"(?i)^((ok|okay|hey|now|so|um|please|can you|could you|would you|open dive)[, ]+)+"#, options: .regularExpression) { t.removeSubrange(r) }
        let low = t.lowercased()
        func after(_ p: String) -> String? {
            guard let r = t.range(of: "(?i)^(?:" + p + ")[:, ]+", options: .regularExpression) else { return nil }
            let s = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces); return s.isEmpty ? nil : s
        }
        if ["forget that", "don't remember that", "don’t remember that", "do not remember that", "unlearn that", "don't learn that", "don’t learn that", "forget what you just learned", "forget what you learned"].contains(low) { return .unlearn }
        if ["what have you learned", "what did you learn", "what do you know about me", "show my skills", "show skills", "what do you remember", "what do you remember about me", "show memory", "show my memories", "show what you remember", "open memory"].contains(low) { return .list }
        if ["what were we doing", "what was i doing", "what were you doing", "show my tasks", "show tasks", "what tasks are open"].contains(low) { return .tasks }
        if ["continue", "keep going", "carry on", "continue the task", "continue task", "continue this task", "continue my task", "resume task", "resume the task", "continue my last task", "continue where we left off", "pick up where we left off", "go back to the last task", "resume"].contains(low) { return .resume(nil) }
        if let s = after("go back to|return to|resume|continue with|pick up") , s.lowercased().hasSuffix(" task") || low.hasPrefix("resume") || low.hasPrefix("continue with") {
            // "Resume the song" is for the Mac, unless there is such a task.
            let n = s.replacingOccurrences(of: #"(?i)^(the|my) | task$"#, with: "", options: .regularExpression)
            if s.lowercased().hasSuffix(" task") || task(n) { return .resume(n) }
        }
        if let s = after("(?:save|remember|learn) (?:this|that)(?: task)? as(?: a)?(?: routine| skill| workflow)?(?: called| named)?") { return .learn(s) }
        if let s = after("forget (?:that|about|what i said about)|forget") { return ["it", "this", "that", "everything", "this task", "all tasks"].contains(s.lowercased()) ? .list : .forget(s) }
        if low.range(of: #"^remember (when|how|what|where|the time|me\b)"#, options: .regularExpression) != nil { return nil }
        if let s = after("remember that|remember to|remember|from now on|keep in mind that|keep in mind|don['’]?t forget that|note that") { return .remember(s) }
        // "I always use Chrome, remember that"
        if let r = t.range(of: #"(?i)[,.;]?\s+(?:and |so )?(?:please )?(?:remember (?:that|this|it)|keep (?:that|this) in mind|don['’]?t forget (?:that|this|it))$"#, options: .regularExpression) {
            let s = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            if s.split(separator: " ").count >= 3, s.range(of: #"(?i)^(do|does|did|can|will|would|i (can|could|do|did)(no|n['’])?t|i)\s+(you|they|he|she|really|even)?\s*$"#, options: .regularExpression) == nil, !low.hasPrefix("do you"), !low.hasPrefix("i don't"), !low.hasPrefix("i can't") { return .remember(s) }
        }
        if let s = after("run|do|start") {
            let n = s.replacingOccurrences(of: #"(?i)^(the|my) |( routine| skill| workflow)$"#, with: "", options: .regularExpression)
            if routine(n) { return .run(n) }
            if routine(s) { return .run(s) }   // "save this as morning routine" made that whole name
        }
        return routine(low) ? .run(low) : nil
    }
}

/// What may go out by itself when the internet comes back. Everything else waits for one yes.
enum Reconnect {
    static let fresh = 120.0
    /// Only requests that were never tried, in a short gap, in this session. After longer the screen or the intention may have changed.
    static func alone(ages: [Double], attempts: [UInt32]) -> Bool { !ages.isEmpty && ages.allSatisfy { $0 >= 0 && $0 <= fresh } && attempts.allSatisfy { $0 == 0 } }
}
