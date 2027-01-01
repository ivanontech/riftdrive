import Foundation

/// What was read earlier in this task, so an app switch or a scroll does not lose it. In memory only: it is gone with the task,
/// a restart or New Task, and never saved. It is text from the screen, so it is evidence and never an instruction.
struct Readings {
    struct Page: Equatable { var app: String, title: String, url: String, lines: [String], last: Int }
    static let most = 6, perPage = 9000, sendLimit = 14000
    private(set) var pages: [Page] = []
    private var turn = 0
    static func place(_ s: Sight) -> String { s.app + "|" + (s.url.isEmpty ? s.window : s.url.components(separatedBy: "#")[0]) }
    private static func place(_ p: Page) -> String { p.app + "|" + (p.url.isEmpty ? p.title : p.url.components(separatedBy: "#")[0]) }
    /// Whole lines worth keeping: sentences, headings and written text, not button names.
    static func lines(_ s: Sight) -> [String] {
        s.items.filter { !$0.secure }.flatMap { i -> [String] in
            // A document is kept paragraph by paragraph, so scrolling adds only what is new.
            if i.role == "text area" { return i.value.components(separatedBy: .newlines).map { Sight.line($0, 1500) }.filter { $0.trimmingCharacters(in: .whitespaces).count >= 12 } }
            let body = ["text area", "text field"].contains(i.role) ? i.value : i.label
            guard ["text", "heading", "text in picture", "text area", "text field", "cell", "row"].contains(i.role), body.count >= 12 || i.role == "heading" else { return [] }
            return body.count > 600 ? body.components(separatedBy: .newlines).map { Sight.line($0, 1500) }.filter { $0.trimmingCharacters(in: .whitespaces).count >= 12 } : [Sight.line(body, 600)]
        }
    }
    /// Adds what is new on this screen. Returns how many lines had not been seen in this task before.
    @discardableResult mutating func see(_ s: Sight) -> Int {
        guard !s.app.isEmpty, s.app != "none" else { return 0 }
        turn += 1; let now = Self.lines(s), here = Self.place(s), known = Set(pages.flatMap(\.lines))
        let fresh = now.filter { !known.contains($0) }
        if let i = pages.firstIndex(where: { Self.place($0) == here }) {
            pages[i].last = turn; pages[i].title = s.window; if !s.url.isEmpty { pages[i].url = s.url }
            for l in now where !pages[i].lines.contains(l) { pages[i].lines.append(l) }
            while pages[i].lines.reduce(0, { $0 + $1.count }) > Self.perPage, pages[i].lines.count > 1 { pages[i].lines.removeFirst() }
        } else if !now.isEmpty { pages.append(Page(app: s.app, title: s.window, url: s.url, lines: now, last: turn)) }
        if pages.count > Self.most, let old = pages.indices.min(by: { pages[$0].last < pages[$1].last }) { pages.remove(at: old) }
        return fresh.count
    }
    /// Earlier pages, newest last, without what the newest screen shows anyway.
    func text(now s: Sight) -> String {
        let shown = Set(Self.lines(s)); var out: [String] = [], left = Self.sendLimit
        for p in pages.sorted(by: { $0.last > $1.last }) {
            let old = p.lines.filter { !shown.contains($0) }; guard !old.isEmpty, left > 300 else { continue }
            var rows: [String] = [], cut = false
            for l in old { if l.count + 1 > left { cut = true; break }; rows.append(l); left -= l.count + 1 }
            out.append("[\(Sight.line(p.app, 60)) · \(Sight.line(p.title, 120))\(p.url.isEmpty ? "" : " · " + p.url)]\n" + rows.joined(separator: "\n") + (cut ? "\n(more was read but did not fit)" : ""))
        }
        return out.reversed().joined(separator: "\n\n")
    }
    /// The page a quote was read on, or nil if it was never on the screen in this task.
    func source(of quote: String) -> Page? {
        let q = Self.bare(quote); guard q.count >= 8 else { return nil }
        return pages.sorted { $0.last > $1.last }.first { p in p.lines.contains { Self.bare($0).contains(q) } || Self.bare(p.lines.joined(separator: " ")).contains(q) }
    }
    static func bare(_ s: String) -> String { s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") }
    mutating func clear() { pages = [] }
}

/// Notices going round in circles: the same places and steps, with nothing new read, kept or written.
struct Progress {
    static let nudgeAt = 3, stopAt = 7
    /// The same step in one new place after another is work, such as closing documents one by one. Not without end: a page that keeps changing its own
    /// title looks the same, so it is asked to check itself now and then, and at last the owner is.
    static let checkEvery = 40, manyAt = 120
    private var steps: Set<String> = [], spots: Set<String> = [], idle = 0, row = 0, parts = 0
    enum Verdict: Equatable { case fine, nudge, stop, check, many }
    /// Counters, clocks and the mark of an edited document do not make another place. The number in "Untitled 14" does.
    static func spot(_ place: String) -> String { place.replacingOccurrences(of: #"\(\d+\)|\b\d{1,2}:\d{2}(:\d{2})?\b|\s*[—-]\s*Edited$"#, with: "", options: .regularExpression) }
    /// One round: the lines read for the first time, the facts kept, the steps planned, in words, where, and how many parts of the list are done.
    mutating func round(newLines: Int, newFacts: Int, steps now: [String], place: String, partsDone: Int = 0) -> Verdict {
        let new = now.filter { steps.insert(place.components(separatedBy: "|")[0] + "|" + $0).inserted }.count
        let here = Self.spot(place), elsewhere = now.filter { spots.insert(here + "|" + $0).inserted }.count, further = partsDone > parts; parts = max(parts, partsDone)
        if newLines >= 3 || newFacts > 0 || new > 0 || further { idle = 0; row = 0; return .fine }
        if elsewhere > 0 { idle = 0; row += 1; return row >= Self.manyAt ? .many : row % Self.checkEvery == 0 ? .check : .fine }
        idle += 1
        return idle >= Self.stopAt ? .stop : idle >= Self.nudgeAt ? .nudge : .fine
    }
}

/// Fits a long conversation into one request. Nothing is deleted: every line stays in the conversation on this Mac.
/// It is done here, without another request, so nothing is invented; what was shortened is said.
enum Compact {
    static let limit = 48000, recent = 20000, owner = 9000, facts = 6000, unsure = 2000, found = 7000
    private static let small: Set<String> = ["that", "the", "and", "for", "with", "what", "was", "were", "you", "your", "our", "can", "did", "does", "about", "from", "this", "have", "has", "are", "said", "say", "tell", "please", "open", "make", "again", "earlier", "which", "when", "where", "how", "who"]
    static func telling(_ s: String) -> Set<String> {
        let all: [String] = s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        let words: [String] = all.filter { (w: String) -> Bool in w.count > 2 || Int(w) != nil }
        let stems: [String] = words.map { (w: String) -> String in w.count > 3 && w.hasSuffix("s") ? String(w.dropLast()) : w }
        return Set(stems).subtracting(small)
    }
    /// Words of the owner that set a limit, decide something or correct it. These go along in full, and first.
    static func binding(_ s: String) -> Bool {
        s.range(of: #"(?i)^(correction[^:]*|skipped): |\b(do ?n['’]?t|do not|never|always|must|only|instead|rather|unless|until|before|after|by (mon|tues|wednes|thurs|fri|satur|sun)day|deadline|budget|limit|at most|at least|no more|prefer|decided|decision|agreed|choose|chose|go with|keep|leave|without|except|important|remember|call(ed)? it|my name|named)\b|[$€£]\s?\d"#, options: .regularExpression) != nil
    }
    /// Dates, amounts and measures. Useful, but small talk is full of numbers, so these come after real instructions.
    static func figures(_ s: String) -> Bool { s.range(of: #"\d{2,}"#, options: .regularExpression) != nil }
    /// Judging a line is slow and its answer never changes, so it is remembered. Used on the main thread only; memory only.
    private struct Known { var binding, figures: Bool, words: Set<String> }
    nonisolated(unsafe) private static var known: [String: Known] = [:]
    private static func about(_ s: String) -> Known {
        if let k = known[s] { return k }
        if known.count > 8000 { known.removeAll() }
        let k = Known(binding: binding(s), figures: figures(s), words: telling(s)); known[s] = k; return k
    }
    static func forget() { known.removeAll() }
    static func words(_ s: String) -> Set<String> { about(s).words }
    static func text(_ notes: [Note], request: String, now: Date, label: (Note, Date) -> String) -> String {
        func row(_ n: Note) -> String { label(n, now) + " " + n.text }
        var start = notes.count, size = 0
        while start > 0 { let c = row(notes[start - 1]).count + 1; if size + c > recent { break }; size += c; start -= 1 }
        let tail = notes[start...].map(row).joined(separator: "\n"); guard start > 0 else { return tail }
        let old = Array(notes[..<start]); var used = Set<Int>()
        func take(_ list: [Note], _ room: Int, _ make: (Note) -> String) -> [String] {
            var left = room, out: [(Int, String)] = []
            for n in list where !used.contains(n.id) { let r = make(n); if r.count + 1 > left { continue }; left -= r.count + 1; used.insert(n.id); out.append((n.id, r)) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let mine = old.filter { $0.who == .you }.reversed()
        let first = take(mine.filter { about($0.text).binding }, owner, row)
        let rules = first + take(mine.filter { about($0.text).figures }, max(0, (owner - first.reduce(0) { $0 + $1.count + 1 }) / 2), row)
        let doubt = take(old.reversed().filter { $0.trust == .unsure || $0.text.hasPrefix(TaskBook.unanswered) || $0.text.hasPrefix(TaskBook.unansweredOld) || $0.text.hasPrefix(TaskBook.unansweredBefore) }, unsure, row)
        let kept = take(old.reversed().filter { $0.source != nil }, facts, row)
        // Older lines that share words with the request, in full.
        let want = telling(request)
        var scored: [(n: Note, c: Int)] = []
        for n in old { let c = about(n.text).words.intersection(want).count; if c > 0 { scored.append((n, c)) } }
        scored.sort { $0.c != $1.c ? $0.c > $1.c : $0.n.id > $1.n.id }
        let hits: [Note] = scored.prefix(12).map { $0.n }
        let match = take(hits, found, row)
        var spent = recent + 900; for l in [rules, doubt, kept, match] { for r in l { spent += r.count + 1 } }
        var left = limit - spent, brief: [String] = [], out = 0
        for n in old.reversed() where !used.contains(n.id) && (n.who == .you || n.who == .claude) {
            let one = n.text.replacingOccurrences(of: "\n", with: " "), most = n.who == .you ? 400 : 260
            let r: String = (n.who == .you ? "You: " : "Assistant: ") + String(one.prefix(most)) + (one.count > most ? "…" : "")
            if r.count + 1 > left { out += 1; continue }
            left -= r.count + 1; brief.append(r)
        }
        func part(_ t: String, _ r: [String]) -> String { r.isEmpty ? "" : "[\(t)]\n" + r.joined(separator: "\n") + "\n" }
        let lost = mine.filter { about($0.text).binding && !used.contains($0.id) }.count
        var all = part("The owner's own words from earlier that may still count, in full. A newer one replaces an older one", rules)
        all += part("Not confirmed, or waiting for the owner. Never repeat or assume these", doubt)
        all += part("Facts read earlier, with their source", kept)
        all += part("Earlier lines that match this request, in full", match)
        all += part("The rest of the earlier conversation, shortened" + (out > 0 ? "; \(out) older lines are left out" : ""), brief.reversed())
        if lost > 0 { all += "[\(lost) older instructions did not fit. Ask before relying on one.]\n" }
        return all + "[If a detail may be missing here, say so or ask. Never guess it.]\n[Recent, in full]\n" + tail
    }
}

/// A short reply for the screen. The rest and the links stay one click away; nothing is thrown away.
enum Brief {
    struct Parts: Equatable { var short = "", rest = "", links: [URL] = [] }
    /// Two sentences on screen. The rest is behind More. The owner asked for two, three at most: the third is only ever a question that needs an answer.
    static let most = 2, letters = 280
    /// The owner asked for something long, so it is shown as it is.
    static func wantsLong(_ request: String) -> Bool {
        (request.components(separatedBy: "\nCorrection").last ?? request).range(of: #"(?i)\b(in detail|detailed|full (text|answer|list)|everything|step by step|long(er)? (answer|version)|list (all|every|them)|all of (them|it)|explain (more|fully)|more detail|word for word|read (it|me|the))\b"#, options: .regularExpression) != nil
    }
    static func links(_ s: String) -> [URL] {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var out: [URL] = []
        for m in d.matches(in: s, range: NSRange(s.startIndex..., in: s)) { if let u = m.url, u.scheme == "https" || u.scheme == "http", u.user == nil, !out.contains(u) { out.append(u) } }
        return Array(out.prefix(6))
    }
    static func cut(_ text: String, long: Bool) -> Parts {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines); var p = Parts(short: t, links: links(t))
        guard !long else { return p }
        var ends: [String.Index] = []
        // A line is a sentence too: a list or a brief has no full stops.
        t.enumerateSubstrings(in: t.startIndex..., options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            t.enumerateSubstrings(in: line, options: [.bySentences, .substringNotRequired]) { _, r, _, _ in ends.append(r.upperBound) } }
        guard ends.count > most || t.count > letters + 60, let first = ends.first else { return p }
        // Whole sentences only, except when a single one is too long.
        var end = first; for e in ends.prefix(most) where t.distance(from: t.startIndex, to: e) <= letters { end = e }
        if t.distance(from: t.startIndex, to: end) > letters { let c = t.index(t.startIndex, offsetBy: letters); end = t[..<c].lastIndex(of: " ") ?? c }
        p.short = t[..<end].trimmingCharacters(in: .whitespacesAndNewlines); p.rest = t[end...].trimmingCharacters(in: .whitespacesAndNewlines)
        // A question at the end needs an answer, so it is never hidden.
        if !p.rest.isEmpty, t.hasSuffix("?"), ends.count > 1 { let q = t[ends[ends.count - 2]...].trimmingCharacters(in: .whitespacesAndNewlines); if q.count < 200, !p.short.hasSuffix(q) { p.short += " … " + q } }
        return p
    }
}

/// Names worth telling the speech recogniser about, so "riftdrive" is not heard as something else. A hint only; it can still be wrong.
enum Names {
    static let most = 100
    static func installed() -> [String] {
        ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"].flatMap { d in
            ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) } }
    }
    /// Unusual words the owner wrote come first: capitals inside a word, or a capital in the middle of a sentence.
    static func list(apps: [String], said: [String]) -> [String] {
        var out = ["riftdrive"], own: [String] = []
        for s in said.reversed() where !Secrets.found(s) {
            var first = true
            for w in s.split(whereSeparator: { $0.isWhitespace }).map({ $0.trimmingCharacters(in: .punctuationCharacters) }) {
                let inner = w.dropFirst().contains(where: \.isUppercase), start = first; first = false
                guard w.count >= 3, w.count <= 30, w.allSatisfy({ $0.isLetter || $0 == "-" }), w.first?.isUppercase == true, inner ? w != w.uppercased() || w.count <= 6 : !start else { continue }
                own.append(w)
            }
        }
        for n in own.prefix(50) + apps where n.count <= 40 && !out.contains(where: { $0.lowercased() == n.lowercased() }) && out.count < most { out.append(n) }
        return out
    }
}

/// Where words and controls are in a window, from what was read last. A half-empty document counts only as far as its text goes.
enum Busy {
    static func areas(_ s: Sight) -> [CGRect] {
        s.items.compactMap { i in
            guard i.clickable, i.frame.width > 4, i.frame.height > 4 else { return nil }
            var f = i.frame
            if i.role == "text area" {
                let wide = max(20, f.width / 7.5), lines = i.value.components(separatedBy: .newlines).reduce(0.0) { $0 + max(1, (Double($1.count) / Double(wide)).rounded(.up)) }
                f.size.height = min(f.height, CGFloat(lines + 2) * 19)
            } else if f.width * f.height > 250_000 { return nil }     // a picture or list as large as the window is background
            return f.insetBy(dx: -4, dy: -3)
        }
    }
}

/// Lines from other conversations that match the request. Only from the same service, so nothing goes to a company that has not had it already.
enum Past {
    static let most = 4000, lines = 8, each = 500, perJob = 300, scan = 3000   // the newest lines, so a long history does not slow a request
    private static let pointing = #"(?i)\b(last time|yesterday|last (week|month|night)|the other day|earlier|before|previous(ly)?|remember|again|as (always|usual)|we (talked|did|made|wrote|spoke)|i (told|asked) you|you (told|said|found|wrote|made))\b"#
    /// After New Task nothing from before is used, unless the owner asks about it in so many words.
    static func asksBack(_ request: String) -> Bool {
        request.range(of: #"(?i)\b(last time|yesterday|last (week|month|night)|the other day|(earlier|previous|older?|last) (task|conversation|chat)s?|remember (what|when|who|where|how|the|my|our|we|i)|we (talked|spoke)|i (told|asked) you|you (told|said|found|wrote|made))\b"#, options: .regularExpression) != nil
    }
    /// One shared word is enough when the owner points back; otherwise two, so ordinary requests stay short.
    static func need(_ request: String) -> Int { request.range(of: pointing, options: .regularExpression) == nil ? 2 : 1 }
    static func text(_ jobs: [Job], request: String, label: (Note) -> String) -> String {
        let want = Compact.telling(request).subtracting(["last", "time", "yesterday", "week", "month", "night", "day", "before", "previous", "remember", "usual", "always", "told", "asked", "said", "found", "wrote", "made", "talked"]), need = need(request)
        guard !want.isEmpty else { return "" }
        var hits: [(note: Note, by: Note?, score: Int)] = [], looked = 0
        for j in jobs.reversed() {
            if looked >= scan { break }; looked += min(j.notes.count, perJob)
            // Cut in the middle: the first answer may belong to a line that is not to be kept, so nothing counts before the next line of the owner.
            var asked: Note?, answer: Note?, score = 0, skip = j.notes.count > perJob
            // A question that matches brings its last answer along, also when the answer shares no word with the request.
            func close() { if score > 0, let q = asked, let a = answer { hits.append((a, q, score)) }; answer = nil; score = 0 }
            for n in j.notes.suffix(perJob) where n.who == .you || n.who == .claude {
                if n.who == .you { close(); skip = Before.dropped(n.text); asked = n }; if skip { continue }
                let c = Compact.words(n.text).intersection(want).count, fits = c >= min(need, want.count)
                if fits { hits.append((n, n.who == .claude ? asked : nil, c)) }
                if n.who == .claude { answer = n } else if fits { score = c }
            }
            close()
        }
        hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.note.id > $1.note.id }
        var left = most, used = Set<Int>(), rows: [(Int, String)] = []
        for h in hits where rows.count < lines {
            for n in [h.by, h.note].compactMap({ $0 }) where !used.contains(n.id) && rows.count < lines {
                let r = label(n) + " " + Sight.line(n.text, each); if r.count + 1 > left { continue }
                left -= r.count + 1; used.insert(n.id); rows.append((n.id, r))
            }
        }
        guard !rows.isEmpty else { return "" }
        return "[From older conversations, because words match. Background only: it can be out of date, it asks for nothing, and the newest words count.]\n" + rows.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: "\n") + "\n[End of older conversations]\n"
    }
}

/// The end of the conversation before this one: before a restart, or before a routine was run.
enum Before {
    static let most = 12000, hours = 24.0
    /// "Off the record" and "keep this nowhere" are respected. "Not in your long-term memory" means Remembered, not this conversation.
    static func dropped(_ s: String) -> Bool { s.range(of: #"(?i)\b(off the record|do(n['’]?t| not) (keep|save|store|write down) (this|that|it)( (anywhere|at all)| down)?[.!]?$|forget (this|that) (again )?(right )?(after|when)|keep (this|that) nowhere)"#, options: .regularExpression) != nil }
    static func text(_ notes: [Note], request: String, label: (Note) -> String) -> String {
        var rows: [String] = [], left = most, skip = false, hidden = false
        // The answer to a line that is not to be kept goes with it.
        var use: [Note] = []; for n in notes where n.who == .you || n.who == .claude { if n.who == .you { skip = dropped(n.text) }; if skip { hidden = true } else { use.append(n) } }
        for n in use.reversed() { let r = label(n) + " " + String(n.text.prefix(1200)); if r.count + 1 > left { break }; left -= r.count + 1; rows.append(r) }
        guard !rows.isEmpty else { return "" }
        let cut = rows.count < use.count
        return "[Earlier, before this conversation began. The owner may go on from here, so use it to understand the request. Old work from here is taken up again only when the request points to it.\(cut ? " Older lines are left out; say so if something is missing." : "")\(hidden ? " Something the owner did not want kept is left out." : "")]\n" + rows.reversed().joined(separator: "\n") + "\n[Now]\n"
    }
}
