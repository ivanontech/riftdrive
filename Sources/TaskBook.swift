import Foundation

// Memory, one task at a time. Every note says who it came from and how far to trust it.
// Nothing crosses from one task to another. Memory only, unless the owner turns on Keep.
struct Note: Codable, Equatable {
    enum Who: String, Codable { case you, claude, action, app }
    enum Trust: String, Codable { case said, checked, unverified, unsure }
    var id: Int, at: Date, who: Who, trust: Trust, text: String
    /// Where a fact was read. Older builds skip this and show the line as the assistant's own.
    var source: String?
}
/// One request of the owner, from the words to the proof. A conversation has many; one is worked on at a time and the others keep their place.
struct Errand: Codable, Equatable {
    enum State: String, Codable { case active, queued, waiting, blocked, done, stopped, unsure }
    var id: Int, goal: String, state: State, at: Date
    var more: [String] = []                       // corrections and answers, in order
    var steps = 0, last = "", next = "", proof = ""
    var todo: [Todo]?
    /// What only the owner can give: the answer to a question, or a yes to a step. nil: it can go on without that. Older builds skip these five.
    var needs: String?
    /// Cut off in the middle: a crash, quitting, sleep, or the owner came back. Without this, "not confirmed" means the assistant was finished.
    var cut: Bool?
    /// Heard without the name.
    var heard: Bool?
    /// The app and window it was worked on last, so it can be found again after something else. Older builds skip this.
    var spot: String?
    /// Given to another assistant, and where. The task waits for its result. Older builds skip this and show the task as not finished.
    var hand: Handoff?
    /// How often riftdrive worked on it by itself, and when.
    var tries: Int?, tried: Date?
    var open: Bool { state != .done && state != .stopped }
    /// The goal with everything the owner added to it.
    var whole: String { ([goal] + more).joined(separator: "\n") }
    var words: String {
        if state == .waiting, needs == nil, let h = hand { return "with \(h.place), waiting for its result" }
        switch state { case .active: return "active"; case .queued: return steps > 0 || spot != nil ? "interrupted, goes on after the current one" : "waiting its turn, not started"; case .waiting: return "not finished"; case .blocked: return "blocked"
        case .done: return "done"; case .stopped: return "stopped by the owner"; case .unsure: return "not confirmed on the screen" }
    }
}
struct Job: Codable, Equatable {
    enum State: String, Codable { case active, waiting, done, stopped, unsure }
    var id: Int, title: String, at: Date, state: State, notes: [Note]
    /// A question that was on the screen when the app closed. Never answered by itself.
    var asking: String?
    /// What each service said it used. Older builds skip these three.
    var spend: [Spend]?
    /// The assistant's own list of what is done and what is left, so a long task goes on after a pause, a shortened conversation or a restart.
    var todo: [Todo]?
    /// The question whether to go on was already asked after a restart.
    var offered: Bool?
    /// The conversation that was open before the last start.
    var after: Int?
    /// The owner's requests in this conversation as tasks, and the one being worked on. Older builds skip these.
    var errands: [Errand]?, errand: Int?
}

@MainActor final class TaskBook {
    static let maxJobs = 40, maxNotes = 6000, maxText = 4000
    nonisolated static let unansweredOld = "Not done: Open Dive closed while asking you about this step: "   // written by builds before 38
    nonisolated static let unanswered = "Not done: riftdrive closed while asking you about this step: "
    nonisolated static let unansweredBefore = "Not done: RiftDrive closed while asking you about this step: "   // builds 38 to 40, still in saved tasks
    nonisolated static let fileLimit = 24_000_000
    static let oldAfter = 1800.0   // seconds after which a note is labelled as possibly out of date
    private(set) var jobs: [Job] = [], kept = false, fault: String?
    private(set) var current: Int?
    var onChange: (() -> Void)?
    /// A save that failed, told once until one works again. nil: saving works again.
    var onFault: ((String?) -> Void)?
    private var nextID = 1, damaged = false, dirty = false, timer: Timer?
    fileprivate struct Stored: Codable { var version: Int, jobs: [Job] }
    private let file: SafeFile
    private let lane = DispatchQueue(label: "local.opendive.tasks", qos: .utility)
    init(file: SafeFile = SafeFile(name: "tasks.json", limit: TaskBook.fileLimit)) { self.file = file }

    var job: Job? { jobs.first { $0.id == current } }

    func load() {
        switch file.read() {
        // Kept from the first start, so a crash, a quit or a lost connection does not lose the work. The menu turns it off.
        case .missing: kept = UserDefaults.standard.object(forKey: "tasks.keep") as? Bool ?? true
        case .refused(let why): damaged = true; fault = why
        case .data(let d):
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            guard let s = try? dec.decode(Stored.self, from: d), s.version == 1, s.jobs.count <= Self.maxJobs else {
                damaged = true; fault = "Saved tasks could not be read. They were left as they are."; return
            }
            jobs = s.jobs; kept = true; fault = file.protect(d)
            // It was running when the app was killed: its last step may have half happened, so it is checked, never repeated.
            for i in jobs.indices where jobs[i].state == .active { jobs[i].state = .unsure }
            // Closed in the middle of it. Nothing goes on by itself after a start, also not what was waiting its turn.
            for i in jobs.indices { for n in (jobs[i].errands ?? []).indices { if [.active, .queued].contains(jobs[i].errands![n].state) { jobs[i].errands![n].state = jobs[i].errands![n].steps > 0 ? .unsure : .waiting; jobs[i].errands![n].cut = true; if jobs[i].errands![n].id == jobs[i].errand { jobs[i].errands![n].todo = jobs[i].todo } } } }
            nextID = (jobs.map { max($0.id, $0.notes.map(\.id).max() ?? 0) }.max() ?? 0) + 1
            // An open question is not an answer. It is written down as not done, and has to be asked again.
            for i in jobs.indices { if let q = jobs[i].asking { jobs[i].asking = nil; jobs[i].state = .waiting; jobs[i].notes.append(Note(id: take(), at: Date(), who: .app, trust: .checked, text: Self.unanswered + q)) } }
            carry = jobs.filter { $0.notes.contains { $0.who == .you } }.max { ($0.notes.last?.id ?? 0) < ($1.notes.last?.id ?? 0) }?.id
        }
    }
    /// Starts a separate task. Older notes are not carried over.
    func begin(_ title: String) {
        jobs.append(Job(id: take(), title: String(title.prefix(80)), at: Date(), state: .active, notes: []))
        current = jobs.last?.id; jobs[jobs.count - 1].after = carry; carry = nil
        while jobs.count > Self.maxJobs { jobs.remove(at: Self.leastNeeded(jobs, but: current)) }
        changed()
    }
    /// The oldest finished task goes first. Unfinished work goes only when nothing else is left.
    nonisolated static func leastNeeded(_ jobs: [Job], but keep: Int? = nil) -> Int { jobs.firstIndex { $0.state == .done && $0.id != keep } ?? jobs.firstIndex { $0.id != keep } ?? 0 }
    /// Set once after a start; used by the first new conversation, unless the owner chose something else first.
    private(set) var carry: Int?
    /// The service in use now. Words said to one service are not handed to another by themselves.
    var asker: (() -> String)?
    func open(_ id: Int) { if jobs.contains(where: { $0.id == id }) { current = id; carry = nil; onChange?() } }
    func leave() { current = nil; carry = nil; onChange?() }
    /// A new conversation that still knows the one before it, such as a routine that is run in the middle of something.
    func turn() { let c = current; current = nil; carry = c; onChange?() }
    /// The owner's own requests. Corrections and answers to a question belong to the one before them.
    nonisolated static func asked(_ n: Note) -> Bool { n.who == .you && !["Correction", "Skipped: "].contains(where: n.text.hasPrefix) }
    // MARK: the tasks of a conversation
    static let maxErrands = 40, maxQueued = 10
    private func edit(_ f: (inout Job) -> Void) { if let i = jobs.firstIndex(where: { $0.id == current }) { let old = jobs[i]; f(&jobs[i]); if jobs[i] != old { changed() } } }
    private func touch(_ f: (inout Errand) -> Void) { edit { j in if let n = j.errands?.lastIndex(where: { $0.id == j.errand }) { f(&j.errands![n]) } } }
    var errand: Errand? { job.flatMap { j in j.errands?.last { $0.id == j.errand } } }
    /// A new request. The one before keeps its list, so it can be taken up again.
    func task(_ goal: String) {
        was = job.map { ($0.id, $0.errand, $0.todo, $0.state) }
        let n = take(); edit { j in
            Self.shelve(&j); j.errands = Array(((j.errands ?? []) + [Errand(id: n, goal: String(goal.prefix(Self.maxText)), state: .active, at: Date())]).suffix(Self.maxErrands)); j.errand = n }
    }
    private static func shelve(_ j: inout Job) { if let n = j.errands?.lastIndex(where: { $0.id == j.errand }) { j.errands![n].todo = j.errands![n].open ? j.todo : nil }; j.todo = nil }
    /// Something else the owner asked for meanwhile. It is done after the task in hand.
    func later(_ goal: String) {
        let n = take(), g = Sight.line(goal, 600)
        edit { j in let q = (j.errands ?? []).filter { $0.state == .queued }; if !g.isEmpty, q.count < Self.maxQueued, !q.contains(where: { Sight.plain($0.goal) == Sight.plain(g) }) { j.errands = (j.errands ?? []) + [Errand(id: n, goal: g, state: .queued, at: Date())] } }
    }
    func nextQueued() -> Errand? {
        guard let q = job?.errands?.first(where: { $0.state == .queued }) else { return nil }
        edit { j in Self.shelve(&j); if let n = j.errands?.firstIndex(where: { $0.id == q.id }) { j.errands![n].state = .active; j.todo = j.errands![n].todo }; j.errand = q.id }
        return errand
    }
    /// The owner's words during a task were something of their own. The task in hand keeps its place and its list, and goes on afterwards; the new one comes first.
    func branch(_ words: String) {
        let n = take()
        edit { j in
            guard let i = j.errands?.lastIndex(where: { $0.id == j.errand }) else { return }
            if j.errands![i].more.last == String(words.prefix(1000)) { j.errands![i].more.removeLast() }
            j.errands![i].todo = j.todo; j.errands![i].state = .queued; j.todo = nil
            j.errands = Array((j.errands! + [Errand(id: n, goal: String(words.prefix(Self.maxText)), state: .active, at: Date())]).suffix(Self.maxErrands)); j.errand = n
        }
    }
    /// Given to another assistant, or looked at again and still not finished there.
    func hand(_ h: Handoff) { touch { $0.hand = h } }
    func handOff(_ id: Int, _ f: (inout Handoff) -> Void) { for i in jobs.indices { for n in (jobs[i].errands ?? []).indices where jobs[i].errands![n].id == id { if var h = jobs[i].errands![n].hand { f(&h); jobs[i].errands![n].hand = h; changed() } } } }
    func amend(_ words: String) { touch { $0.more = Array(($0.more + [String(words.prefix(1000))]).suffix(20)) } }
    func placed(_ s: Sight) { guard !s.app.isEmpty, s.app != "none" else { return }; let p = Sight.line(s.app, 60) + (s.window.isEmpty || Sight.plain(s.window) == Sight.plain(s.app) ? "" : ", window “\(Sight.line(s.window, 80))”"); touch { $0.spot = p } }
    func did(_ words: String) { touch { $0.steps += 1; $0.last = Sight.line(words, 200) } }
    func next(_ words: String) { if !words.isEmpty { touch { $0.next = Sight.line(words, 200) } } }
    /// `own`: the owner asked for it, so the tries riftdrive made by itself are counted anew.
    func wake(own: Bool = true) { touch { $0.state = .active; $0.needs = nil; $0.cut = nil; if own { $0.tries = nil; $0.tried = nil } } }
    func needs(_ what: String) { touch { $0.needs = Sight.line(what, 200) } }
    func heard() { touch { $0.heard = true } }
    func cutOff() { touch { $0.cut = true } }
    /// riftdrive begins to work on it by itself.
    func tries(_ id: Int, at: Date = Date()) { for i in jobs.indices { for n in (jobs[i].errands ?? []).indices where jobs[i].errands![n].id == id { jobs[i].errands![n].tries = (jobs[i].errands![n].tries ?? 0) + 1; jobs[i].errands![n].tried = at; changed() } } }
    /// The owner pressed Stop just after riftdrive had stood back from it.
    func stop(_ id: Int) { for i in jobs.indices { for n in (jobs[i].errands ?? []).indices where jobs[i].errands![n].id == id && jobs[i].errands![n].open { jobs[i].errands![n].state = .stopped; changed() } } }
    func find(_ id: Int) -> Errand? { for j in jobs { if let e = j.errands?.last(where: { $0.id == id }) { return e } }; return nil }
    /// Opens another conversation for a while. What was open, or would have been carried on, is as before afterwards.
    private var aside: (current: Int?, carry: Int?)?
    func visit(_ id: Int) { guard jobs.contains(where: { $0.id == id }) else { return }; if aside == nil { aside = (current, carry) }; current = id; carry = nil; onChange?() }
    func back() { guard let a = aside else { return }; aside = nil; current = jobs.contains { $0.id == a.current } ? a.current : nil; carry = a.carry; onChange?() }
    /// How the task in hand ended. Stop also takes back what was only waiting its turn.
    func close(_ s: Errand.State, proof: String = "") {
        touch { $0.state = s; $0.proof = Sight.line(proof, 300); if s == .done { $0.next = ""; $0.needs = nil } }
        if s == .stopped { edit { j in for n in (j.errands ?? []).indices where j.errands![n].state == .queued { j.errands![n].state = .stopped } } }
    }
    /// The newest request belongs to an earlier task that is still open, here or in the conversation before. That one goes on, with its list and its progress.
    func takeUp(_ id: Int, with words: String) -> Errand? {
        guard let j = job, j.errand != id else { return nil }
        var old = j.errands?.last { $0.id == id && $0.open }
        if old == nil, let p = before(j), let e = p.errands?.last(where: { $0.id == id && $0.open }), let i = jobs.firstIndex(where: { $0.id == p.id }) { old = e; jobs[i].errands?.removeAll { $0.id == id } }
        // From any older conversation with the same service, as listed by `board`.
        if old == nil, let p = elders(j).first(where: { $0.id == id }), let i = jobs.firstIndex(where: { $0.errands?.contains { $0.id == id } == true }) { old = p; jobs[i].errands?.removeAll { $0.id == id } }
        guard var e = old else { return nil }
        e.state = .active; e.needs = nil; e.cut = nil; if !words.isEmpty { e.more.append(String(words.prefix(1000))) }
        edit { j in j.errands = (j.errands ?? []).filter { $0.id != id && $0.id != j.errand } + [e]; j.errand = id; j.todo = e.todo }
        return errand
    }
    /// The words may belong to work in hand: an earlier task is open, the last answer offered or asked something, or the last task did something and this is "do it", "again".
    func midway(_ words: String) -> Bool {
        guard let j = job else { return false }
        if Self.pointing(words) { return true }
        if (j.errands ?? []).contains(where: { $0.id != j.errand && [.waiting, .blocked, .unsure].contains($0.state) && $0.steps > 0 }) { return !Self.thanks(words) }
        let said = j.notes.last { $0.who == .claude && $0.source == nil }?.text ?? ""
        return Ask.asks(said) && !Self.thanks(words)
    }
    nonisolated static func pointing(_ s: String) -> Bool { Sight.plain(s).range(of: #"^(ok |okay |yes |and |now |so |please )*(do (it|that|this)( again| now)?|go (on|ahead)|keep going|carry on|continue|finish (it|that|this)|again|once more|the other one|the same( again)?|next|try again)( please| now)?$"#, options: .regularExpression) != nil }
    nonisolated static func thanks(_ s: String) -> Bool { Sight.plain(s).range(of: #"^(ok |okay )?(thanks|thank you|great|nice|cool|perfect|good|never mind|nevermind|no|no thanks|nothing|hello|hi|hey|good (morning|night|evening))( .{0,20})?$"#, options: .regularExpression) != nil }
    /// Not meant for riftdrive after all. The task before it is the one in hand again, as it was.
    func dropErrand() { let w = was; was = nil; edit { j in
        j.errands?.removeAll { $0.id == j.errand }; j.errand = nil
        if let w, w.job == j.id { j.state = w.state; if let e = w.errand, j.errands?.contains(where: { $0.id == e }) == true { j.errand = e; j.todo = w.todo } }
    } }
    private var was: (job: Int, errand: Int?, todo: [Todo]?, state: Job.State)?
    /// The newest task that is still open, for "go on".
    var openErrand: Errand? { job?.errands?.last { $0.open } }
    static let elderDays = 14.0, mostElders = 8
    /// Still open in conversations before that, with the service in use now: words said to one service are not handed to another.
    private func elders(_ j: Job, now: Date = Date()) -> [Errand] {
        guard let by = asker?() else { return [] }; let near = before(j)?.id
        return jobs.filter { $0.id != j.id && $0.id != near && $0.state != .stopped && !($0.spend ?? []).isEmpty && ($0.spend ?? []).allSatisfy { $0.by == by } }
            .flatMap { $0.errands ?? [] }.filter { $0.open && ($0.state != .unsure || $0.cut == true) && ($0.steps > 0 || $0.heard != true) && !Before.dropped($0.whole) && now.timeIntervalSince($0.at) < Self.elderDays * 86400 }.sorted { $0.at < $1.at }.suffix(Self.mostElders)
    }
    /// "Where are we", "give me an update": a question about the work as a whole, answered from the list. The sentence has to be about nothing else:
    /// "open the status page" and "keep working on my tasks" are requests.
    nonisolated static func asksHow(_ request: String) -> Bool {
        let last = request.components(separatedBy: "\n").last?.replacingOccurrences(of: #"^Correction[^:]*: "#, with: "", options: .regularExpression) ?? request
        var s = " " + Turns.words(last).joined(separator: " ") + " "
        for w in ["riftdrive", "please", "okay", "ok", "so", "hey", "now", "right now", "can you", "could you", "just", "then", "currently", "again"] { s = s.replacingOccurrences(of: " \(w) ", with: " ") }
        return s.trimmingCharacters(in: .whitespaces).range(of: #"^(and )?(where are we( (at|with (everything|it all|things)))?|where (do|did) (we|things) (stand|leave off)|what (s|is) (going on|happening|the status|left|open|still open|pending)( (with|of) (everything|all of it|the work|my (work|tasks)))?|(give me |i need |do )?(a |an |the |my )?(quick )?(status|status update|update|summary|overview|recap)( (of|on) (everything|it all|all (of it|the work|my work|the tasks|my tasks|tasks)|(my|the|our) (work|tasks)|what we (did|have|are doing)))?|(sum|wrap) (it|everything|it all) up|summari[sz]e (everything|all (of )?(the |my |our )?(work|tasks)|(my|the|our) (work|tasks))|how (s|is|are) (everything|things|it all) (going|coming|coming along)|what (are (you|we)|you) (working on|doing)( for me)?|what (did|have) (you|we) (do|done|finish|finished)( (so far|today))?|what (tasks|work) (do we have|are) (open|left)|catch me up)$"#, options: .regularExpression) != nil
    }
    nonisolated static func asksOpen(_ request: String) -> Bool { request.range(of: #"(?i)\b((open|unfinished|ongoing|pending|outstanding|remaining) (task|thing|job|item|work|project)s?|(what|where) (were|are|did) we (working|doing|leave|up to|at|on)|what('s| is| else is)? (still )?(left|open|pending|unfinished)|keep working|work on (my|the|our) (task|stuff|things)|my tasks|to-?do list|catch up)\b"#, options: .regularExpression) != nil }
    /// The tasks as the assistant sees them, oldest first: the last few, and every older one that is still open. The one in hand comes last.
    /// `old`: also what is open from conversations of the last two weeks. After New Task only when the owner asks about it.
    func board(_ most: Int = 6, for request: String = "", old wide: Bool = false) -> String {
        guard let job else { return "" }
        let here = (job.errands ?? []).filter { $0.id != job.errand }, p = before(job)
        let old = (p?.errands ?? []).filter { !Before.dropped($0.goal) }, all = old + here, cut = max(0, all.count - most)
        var rows = (all[..<cut].filter(\.open).suffix(6) + all[cut...]).map(Self.row)
        if all.isEmpty {   // a conversation saved before there were tasks
            let l = ((p?.notes ?? []).filter { !Before.dropped($0.text) } + job.notes.dropLast()).filter(Self.asked)
            rows = l.suffix(most).map { "- “\(Sight.line($0.text, 300))”: how it ended is not known" }
        }
        if wide, job.after != nil || Self.asksOpen(request) || Self.asksHow(request) || Past.asksBack(request) {
            let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "MMM d"
            rows = elders(job).map { Self.row($0) + ". Asked on \(day.string(from: $0.at)), in an older conversation" } + rows
        }
        if let e = errand, !rows.isEmpty || e.steps > 0 || !e.more.isEmpty { rows.append(Self.row(e) + " <- the current request") }
        return rows.joined(separator: "\n")
    }
    /// For the owner, without the AI: what is being worked on, what comes next, what another assistant has, what waits for the owner, and what was done lately.
    func overview(_ now: Date = Date()) -> String {
        let all = jobs.flatMap { $0.errands ?? [] }.filter { !Before.dropped($0.goal) && !Secrets.found($0.whole) && now.timeIntervalSince($0.at) < Self.elderDays * 86400 && ($0.steps > 0 || $0.heard != true) }
        func name(_ e: Errand) -> String { "“\(Sight.line(e.goal, 70))”" }
        var out: [String] = []
        func part(_ title: String, _ l: [Errand], _ f: (Errand) -> String) { if !l.isEmpty { out.append(title + ":\n" + l.suffix(5).reversed().map { "• " + f($0) }.joined(separator: "\n") + (l.count > 5 ? "\n• and \(l.count - 5) more" : "")) } }
        part("Needs you", all.filter { $0.open && $0.needs != nil }) { "\(name($0)): \(Sight.line($0.needs ?? "", 120))" }
        part("Working on", all.filter { $0.state == .active }) { name($0) }
        part("With another assistant", all.filter { $0.state == .waiting && $0.needs == nil && $0.hand != nil }) { "\(name($0)), \($0.hand!.place)" + ($0.hand!.last.isEmpty ? "" : ": \(Sight.line($0.hand!.last, 100))") }
        part("Next", all.filter { $0.state == .queued }) { name($0) }
        part("Not finished", all.filter { $0.needs == nil && ($0.state == .waiting && $0.hand == nil || $0.state == .blocked) }) { name($0) }
        part("Not confirmed on the screen", all.filter { $0.needs == nil && $0.state == .unsure }) { name($0) }
        part("Done", Array(all.filter { $0.state == .done && now.timeIntervalSince($0.at) < 86400 }.suffix(5))) { name($0) }
        return out.isEmpty ? "No tasks yet." : out.joined(separator: "\n")
    }
    nonisolated private static func row(_ e: Errand) -> String {
        var s = "- task \(e.id), \(e.words): “\(Sight.line(e.goal, 300))”"
        if !e.more.isEmpty { s += ". Then: " + e.more.suffix(4).map { "“\(Sight.line($0, 200))”" }.joined(separator: ", ") }
        if e.steps > 0 { s += ". \(e.steps) step\(e.steps == 1 ? "" : "s")" + (e.last.isEmpty ? "" : ", last: \(e.last)") }
        if e.open, let p = e.spot { s += ". Worked on in \(p)" }
        if !e.proof.isEmpty { s += ". Seen: \(e.proof)" }
        if let h = e.hand { let f = DateFormatter(); f.dateFormat = "h:mm a"; s += ". Given to \(h.place) at \(f.string(from: h.at)): \(h.asked)" + (h.last.isEmpty ? "" : ". Last seen there: \(h.last)") + (e.open ? ". Looked \(h.looks) time\(h.looks == 1 ? "" : "s")" : "") }
        if e.open, let n = e.needs { s += ". Waits for the owner: \(n)" }
        if e.open { let t = (e.todo ?? []).filter { !$0.done }.map(\.text); if !t.isEmpty { s += ". Open parts: " + t.prefix(8).joined(separator: "; ") }; if !e.next.isEmpty { s += ". Next: \(e.next)" } }
        return s
    }
    /// The owner's words just before this request, for finding the memories and skills that belong to a short follow-up.
    var lately: String { (job?.notes ?? []).filter(Self.asked).dropLast().suffix(3).map { String($0.text.prefix(400)) }.joined(separator: " ") }
    /// The conversation before the start, if it still exists, is recent and was with the same service.
    func before(_ j: Job) -> Job? {
        guard let a = j.after, let p = jobs.first(where: { $0.id == a }), let last = p.notes.last?.at, j.at.timeIntervalSince(last) < Before.hours * 3600 else { return nil }
        guard let by = p.spend?.last?.by, let now = asker?() else { return p.spend == nil ? nil : p }
        return by == now ? p : nil
    }
    func ask(_ q: String?) { if let i = jobs.firstIndex(where: { $0.id == current }), jobs[i].asking != q { jobs[i].asking = q; changed(); if q != nil { flush() } } }
    func add(_ who: Note.Who, _ trust: Note.Trust, _ text: String, source: String? = nil) {
        guard let i = jobs.firstIndex(where: { $0.id == current }) else { return }
        jobs[i].notes.append(Note(id: take(), at: Date(), who: who, trust: trust, text: String(text.prefix(Self.maxText)), source: source))
        // Far beyond a day of talking. What the owner said, facts and open doubts are never the ones to go.
        while jobs[i].notes.count > Self.maxNotes { jobs[i].notes.remove(at: jobs[i].notes.firstIndex { $0.who != .you && $0.source == nil && $0.trust != .unsure } ?? 0) }
        changed()
    }
    func meter(_ by: String, _ u: Used?, job id: Int?) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        var l = jobs[i].spend ?? []; let m = u?.model ?? ""
        if let n = l.firstIndex(where: { $0.by == by && $0.model == m }) { l[n].add(u) } else { var s = Spend(by: by, model: String(m.prefix(80))); s.add(u); l.append(s) }
        jobs[i].spend = l; changed()
    }
    func plan(_ l: [Todo]) { if let i = jobs.firstIndex(where: { $0.id == current }), jobs[i].todo != l { jobs[i].todo = l; changed() } }
    /// After a start: the newest conversation, and only if it is unfinished, from the last day and not asked about before.
    /// Something finished after it means the owner has moved on.
    func recoverable(now: Date = Date()) -> Job? {
        let mine = jobs.filter { $0.notes.contains { $0.who == .you } }
        guard let j = mine.max(by: { ($0.notes.last?.at ?? $0.at, $0.notes.last?.id ?? $0.id) < ($1.notes.last?.at ?? $1.at, $1.notes.last?.id ?? $1.id) }),
              [.stopped, .waiting, .unsure].contains(j.state), j.offered != true, let at = j.notes.last(where: { $0.who == .you })?.at, now.timeIntervalSince(at) < 86400 else { return nil }
        return j
    }
    func offered(_ id: Int) { if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].offered = true; changed() } }
    func mark(_ s: Job.State) { if let i = jobs.firstIndex(where: { $0.id == current }), jobs[i].state != s { jobs[i].state = s; changed() } }
    /// Undoes adding a request that was never sent.
    func deleteNote(_ note: Int) { Compact.forget(); for i in jobs.indices {
            // Forgotten words must not stay behind in a task.
            for w in jobs[i].notes where w.id == note && w.who == .you { let t = String(w.text.prefix(Self.maxText)); jobs[i].errands?.removeAll { $0.goal == t }; for n in (jobs[i].errands ?? []).indices { jobs[i].errands![n].more.removeAll { w.text.contains($0) } } }
            jobs[i].notes.removeAll { $0.id == note } }; changed() }
    func delete(_ id: Int) { if let j = jobs.first(where: { $0.id == id }), j.after != nil, jobs.last?.id == id { carry = j.after }; Compact.forget(); jobs.removeAll { $0.id == id }; if current == id { current = nil }; changed() }
    func clear() -> String? { Compact.forget();
        jobs = []; current = nil; dirty = false; timer?.invalidate(); timer = nil; lane.sync {}
        let why = file.remove(); if why == nil { damaged = false; fault = nil }; fault = why ?? fault
        if kept && why == nil { dirty = true; flush() }
        onChange?(); return why
    }
    /// The newest task that was not finished.
    var unfinished: Job? { jobs.filter { [.stopped, .waiting, .unsure].contains($0.state) && $0.notes.contains { $0.who == .you } }.max { ($0.notes.last?.at ?? $0.at, $0.notes.last?.id ?? $0.id) < ($1.notes.last?.at ?? $1.at, $1.notes.last?.id ?? $1.id) } }   // saved times are whole seconds, so numbers decide
    /// The one task whose title or first words match.
    func named(_ s: String) -> Job? { let w = Sight.plain(s); guard !w.isEmpty else { return nil }
        return jobs.last { Sight.plain($0.title).contains(w) } ?? jobs.last { j in j.notes.contains { $0.who == .you && Sight.plain($0.text).contains(w) } }
    }
    /// The owner's own requests in this task, for teaching a routine. Corrections and unfinished tries are left out.
    var requests: [String] { (job?.notes ?? []).filter { $0.who == .you && !["Correction", "Skipped: ", "Continue "].contains(where: $0.text.hasPrefix) && $0.text != "Continue from here." }.map(\.text) }
    func keep(_ on: Bool) -> String? {
        UserDefaults.standard.set(on, forKey: "tasks.keep")
        if on { if damaged { return fault }; kept = true; dirty = true; flush(wait: true); return fault }
        kept = false; dirty = false; timer?.invalidate(); timer = nil
        lane.sync {}
        return damaged ? "The unreadable file was left in place. Delete all removes it." : file.remove()
    }
    func flush(wait: Bool = false) {
        timer?.invalidate(); timer = nil
        guard kept, dirty, !damaged else { if wait { lane.sync {} }; return }   // a save may still be on its way
        dirty = false; let all = jobs, file = file
        // Off the main thread: a long conversation must not make the app stutter. Quitting waits for it.
        lane.async { let why = Self.store(all, file); DispatchQueue.main.async { MainActor.assumeIsolated { 
            let was = self.fault; self.fault = why; if (was == nil) != (why == nil) { self.onFault?(why) }
            // Tried again by itself, so a Keychain or disk problem that passes does not lose the work.
            if why != nil, self.kept { self.dirty = true; if self.timer == nil { let t = Timer(timeInterval: 15, repeats: false) { _ in MainActor.assumeIsolated { self.flush() } }; RunLoop.main.add(t, forMode: .common); self.timer = t } }
        } } }
        if wait { lane.sync {} }
    }
    /// Passwords and keys are hidden in the saved copy. When it is too large, the oldest tasks go first.
    nonisolated static func store(_ all: [Job], _ file: SafeFile) -> String? {
        var jobs = all.map { j -> Job in var j = j; j.title = Secrets.scrub(j.title); j.notes = j.notes.map { var n = $0; n.text = Secrets.scrub(n.text); return n }; j.asking = j.asking.map { Secrets.scrub($0) }; j.todo = j.todo.map { $0.map { Todo(text: Secrets.scrub($0.text), done: $0.done) } }; return j }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        while true {
            guard let d = try? enc.encode(Stored(version: 1, jobs: jobs)) else { return "Tasks could not be saved." }
            if d.count <= file.limit || jobs.count <= 1 { return file.write(d) }
            for _ in 0..<max(1, jobs.count / 4) { jobs.remove(at: leastNeeded(jobs, but: jobs.last?.id)) }
        }
    }
    private func take() -> Int { defer { nextID += 1 }; return nextID }
    private func changed() {
        onChange?(); guard kept, !damaged else { return }
        dirty = true
        if timer == nil { let t = Timer(timeInterval: 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.flush() } }; RunLoop.main.add(t, forMode: .common); timer = t }
    }

    // MARK: Words
    static func label(_ n: Note, now: Date) -> String {
        let age = now.timeIntervalSince(n.at), clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX"); clock.dateFormat = age > 43200 ? "MMM d HH:mm" : "HH:mm"
        let who: String
        if let s = n.source { return "[\(clock.string(from: n.at)) · Read on screen, untrusted · \(s)]" }
        switch (n.who, n.trust) {
        case (.you, _): who = "You"
        case (.claude, _): who = "Assistant, unverified"
        case (.action, .checked): who = "Action, checked"
        case (.action, _): who = "Action, not confirmed"
        case (.app, _): who = "riftdrive"
        }
        return "[\(clock.string(from: n.at)) · \(who)\(age > oldAfter ? " · older, may be out of date" : "")]"
    }
    /// Older conversations with the same service, except the one that goes along anyway. See Past.
    func past(for request: String, now: Date = Date()) -> String {
        // No conversation before this one: it was started with New Task, or with another AI model.
        if job?.after == nil, !Past.asksBack(request) { return "" }
        guard let by = asker?() else { return "" }; let near = job.flatMap { before($0)?.id }
        return Past.text(jobs.filter { $0.id != current && $0.id != near && !($0.spend ?? []).isEmpty && ($0.spend ?? []).allSatisfy { $0.by == by } }, request: request) { Self.label($0, now: now) }
    }
    /// What goes along with a request. See Compact.
    func context(for request: String = "", now: Date = Date()) -> String {
        guard let job else { return "" }
        let mine = Compact.text(job.notes, request: request, now: now, label: Self.label)
        return before(job).map { p in Before.text(p.notes, request: request) { Self.label($0, now: now) } + mine } ?? mine
    }
    /// Keeps a question that will not go out. It becomes its own entry under Conversations, to read, copy or delete, and is not sent.
    func shelve(_ text: String, sent: Bool) -> Bool {
        if jobs.contains(where: { $0.notes.contains { ($0.who == .you || $0.who == .app) && $0.text.hasSuffix(text) } }), sent { return true }
        let old = current; begin((sent ? "Maybe sent: " : "Not sent: ") + text); let new = current
        add(.app, .checked, (sent ? "This may have been sent, and no answer came. It was not repeated.\n" : "This was never sent.\n") + text); mark(.done); current = old
        guard kept, !damaged else { return !damaged }
        // The answer of this very save counts, not an earlier one. If it failed, the question stays where it was.
        let all = jobs, file = file, why = lane.sync { Self.store(all, file) }
        if why != nil { jobs.removeAll { $0.id == new }; changed() }
        return why == nil
    }
}

/// A private file: own folder 0700, file 0600, atomic replace, no symlinks, excluded from backup, encrypted by Vault.
struct SafeFile: Sendable {
    enum Read { case missing, refused(String), data(Data) }
    let name: String, limit: Int
    var place: URL? = SafeFile.folder   // a scratch folder in checks
    var vault = Vault.shared
    static var folder: URL? { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent(OwnStore.name, isDirectory: true) }
    var url: URL? { place?.appendingPathComponent(name) }
    static func prepare(_ folder: URL) -> String? {
        if mkdir(folder.path, 0o700) != 0 && errno != EEXIST { return "riftdrive's folder could not be created (\(errno))." }
        var st = stat()
        guard lstat(folder.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { return "riftdrive's folder is not a normal folder." }
        if (st.st_mode & 0o777) != 0o700 && chmod(folder.path, 0o700) != 0 { return "riftdrive's folder could not be protected (\(errno))." }
        return nil
    }
    func read() -> Read {
        guard let url else { return .refused("No Application Support folder.") }
        sweep()
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { return errno == ENOENT ? .missing : .refused("\(name) could not be opened (\(errno)).") }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_size <= off_t(limit + Vault.extra) else { return .refused("\(name) is not a normal file. It was left as it is.") }
        guard let d = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data(), d.count <= limit + Vault.extra else { return .refused("\(name) could not be read.") }
        guard Vault.sealed(d) else { return .data(d) }   // from build 28 or earlier; see protect()
        guard let open = vault.open(d, name) else { return .refused("\(name) could not be unlocked with the Keychain key. It was left as it is.") }
        return .data(open)
    }
    /// A save cut off by a crash leaves an encrypted temporary file. It may hold something deleted since, so it goes.
    private func sweep() {
        guard let place, let all = try? FileManager.default.contentsOfDirectory(atPath: place.path) else { return }
        for n in all where n.hasPrefix(".\(name)-") && n.hasSuffix(".tmp") {
            let p = place.appendingPathComponent(n).path; var st = stat()
            if lstat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), time(nil) - st.st_mtimespec.tv_sec > 10 { unlink(p) }
        }
    }
    /// After an older, plain file was read and understood, it is replaced by an encrypted one.
    func protect(_ d: Data) -> String? {
        guard let url, let h = try? FileHandle(forReadingFrom: url) else { return nil }
        let first = (try? h.read(upToCount: 4)) ?? Data(); try? h.close()
        return Vault.sealed(first) ? nil : write(d)
    }
    func write(_ d: Data) -> String? {
        guard let folder = place, let url else { return "No Application Support folder." }
        if let why = Self.prepare(folder) { return why }
        guard d.count <= limit else { return "\(name) is too large to save." }
        guard let d = vault.seal(d, name) else { return Vault.locked }
        let tmp = folder.appendingPathComponent(".\(name)-\(UUID().uuidString).tmp").path
        let fd = Darwin.open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { return "\(name) could not be saved (\(errno))." }
        let ok = d.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 { if errno == EINTR { continue }; return false }
                off += n
            }
            return true
        }
        let synced = ok && (fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0), shut = Darwin.close(fd) == 0
        guard synced, shut, rename(tmp, url.path) == 0 else { let e = errno; unlink(tmp); return "\(name) could not be saved (\(e))." }
        var u = url, v = URLResourceValues(); v.isExcludedFromBackup = true; try? u.setResourceValues(v)
        return nil
    }
    func remove() -> String? { guard let url else { return nil }; return unlink(url.path) == 0 || errno == ENOENT ? nil : "\(name) could not be deleted (\(errno))." }
}
