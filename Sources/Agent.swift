import Cocoa

/// Runs one task: look, ask Claude, act, look again. One run at a time. Stop ends it at the next event.
/// Text on the screen can never approve anything here; only a click or the owner's own command can.
/// Whether saved memories go along with requests to an assistant. On, unless the owner said otherwise.
enum Sharing {
    static let key = "memories."
    /// Said wherever an assistant is set up. One text, so no page can say less than another.
    static let words = "What riftdrive remembers goes along from the start, without a question. To keep it on this Mac, turn off Send Along With Requests under Memory in the menu. Each assistant has its own switch."
    /// The owner's own answer for this assistant counts. Without one it is on, but whoever once chose Keep on This Mac, for any assistant, is not
    /// overruled when another assistant comes along.
    static func on(_ assistant: String, _ kept: [String: Any]) -> Bool {
        if let own = kept[key + assistant] as? Bool { return own }
        return !kept.contains { $0.key.hasPrefix(key) && ($0.value as? Bool) == false }
    }
}

@MainActor final class Agent {
    enum Mode: Int { case chat, ask, go }
    enum Card: Equatable { case app(String), reading, step(String, String?), paused(String) }
    enum State: Equatable { case idle, looking, thinking, waiting, acting }
    enum End { case done, stopped, unsure, waiting }
    typealias First = (QueueOutcome, String) -> Void

    var mode = Mode.go
    /// Every change of the card ends the question before it, also when the words are the same.
    private(set) var card: Card? {
        didSet {
            guard let c = card else { return desk.clear() }
            var words = "", hand = false
            switch c {
            case .app(let a): words = "app " + a
            case .reading: words = "reading"; hand = true
            case .step(let w, let risk): words = "step " + w; hand = risk != nil
            case .paused(let w): words = "paused " + w
            }
            desk.put(words, job: book.current, hand: hand, at: now)
        }
    }
    private let desk = Desk()
    var ticket: Ticket? { desk.ticket }
    private(set) var state = State.idle, since = 0.0, requests = 0, working = ""
    let book: TaskBook
    var onChange: (() -> Void)?
    var say: ((String) -> Void)?, ended: ((End, String) -> Void)?
    var log: ((HistoryKind, HistoryResult, String, String?, Double?) -> Void)?
    var releaseKeyboard: (() -> Void)?          // riftdrive's panel lets go of the keyboard before input is posted
    var picture: (() -> (CGImage, CGRect?, pid_t)?)?   // newest watched picture, its place on screen, and whose window it is
    var ask: ((String, String, @escaping (String?, String?, Bool) -> Void) -> Void)?
    var needsSetup: (() -> Void)?
    var assistant = "Claude"
    /// The owner's saved memories. They go along with requests unless Send Along With Requests is off. Nothing asks about it.
    var memories: ((String) -> String)?
    var shareMemories: Bool {
        get { UserDefaults.standard.object(forKey: Sharing.key + assistant) as? Bool ?? Sharing.on(assistant, UserDefaults.standard.dictionaryRepresentation()) }
        set { UserDefaults.standard.set(newValue, forKey: Sharing.key + assistant) }
    }
    /// Where riftdrive is pointing now, so the reply can stay clear of it.
    var spots: [NSRect] { marker.frames }
    var ownPresses: UInt32 = 0                  // presses delivered to riftdrive's own windows

    private let lane = DispatchQueue(label: "local.opendive.hands", qos: .userInitiated), marker = Marker()
    private var into: Item?, wrote: Set<String> = [], refusals: [String: Int] = [:], lapsed: [String: Int] = [:], detour: Step?, typed = false, sought = false, acted = 0, actedAtLook = 0, sure = true, page = false
    /// When a key was last typed into riftdrive itself.
    var ownKeyAt = -100.0
    /// macOS counts keys up to half a second late. The words just typed into riftdrive must not look like somebody typing elsewhere.
    private func settled(_ t: StopToken) async { let left = 0.6 - (now - ownKeyAt); if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)); if t.live { baseline = Hands.presses() &- ownPresses } } }
    /// The owner's own hand on the mouse. A value, so a test can play one.
    struct Hand: Sendable {
        var moves: @Sendable () -> UInt32, quiet: @Sendable (Double, StopToken) -> Bool
        static let live = Hand(moves: { Hands.moves() &+ Hands.hits() &* Grip.few }, quiet: { Hands.quiet($0, $1) })
    }
    var hand = Hand.live
    /// True while riftdrive stands back because the owner has the mouse.
    private(set) var yielding = false
    private var movedAt: UInt32 = 0
    /// Another program that just posted input, if macOS names it. For the message only.
    var intruder: (() -> String?)?
    private(set) var readings = Readings()
    /// The text of the newest screen, for the owner to look at. In memory only.
    private(set) var newest: Sight?
    private var progress = Progress(), dead: (place: String, step: String, n: Int) = ("", "", 0), newLines = 0, readFor: Int?, doubt = false, pushes = 0, listed = false, proved = false, reasked = Set<Int>(), swept = false, closed = false
    /// The assistant judged that the words were not meant for riftdrive.
    var notForMe: ((String) -> Void)?
    /// A sentence that was only asked about got an answer or a step, so it was meant for riftdrive.
    var wasForMe: (() -> Void)?
    /// The assistant answered or gave steps for words of the owner, whatever kind they were.
    var tookUp: (() -> Void)?
    private var token: StopToken?
    private var session: Set<String> = [], allowed: [Int: Set<String>] = [:], redo: [Step]?, unsent: First?, request = "", corrected = false, reading = false
    /// riftdrive's own menu as a list, and one line of it being used. The second gives back what happened.
    var ownMenu: (() -> [Item])?, useOwn: ((Item) -> Did)?
    /// True while the owner has riftdrive's menu open.
    var menuUp: (() -> Bool)?
    private var barOn = false, opened: pid_t?   // the menu bar is listed in this task; the app whose icon was clicked last
    /// Seconds this round waited for a newer picture, for the log.
    private var likely = false, heeded = false, wantPicture = false, waited = 0.0
    private var frontSince = 0.0, last: NSRunningApplication?, baseline: UInt32 = 0
    private let me = ProcessInfo.processInfo.processIdentifier, own = Bundle.main.bundleIdentifier ?? ""
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(book: TaskBook) {
        self.book = book
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // The same app coming forward again, as after each of riftdrive's own steps, is no reason to wait for a newer picture of it.
            MainActor.assumeIsolated { if let self, let app, app.processIdentifier != self.me { if self.last?.processIdentifier != app.processIdentifier { self.frontSince = self.now }; self.last = app } }
        }
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != me { last = f }
    }
    var busy: Bool { token != nil }
    var target: NSRunningApplication? {
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != me { return f }
        if let l = last, !l.isTerminated { return l }
        // riftdrive itself is in front and no other app has been used since it opened: take the window right behind it.
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            if let n = w[kCGWindowOwnerPID as String] as? Int, pid_t(n) != me, let app = NSRunningApplication(processIdentifier: pid_t(n)), app.activationPolicy == .regular { return app }
        }
        return nil
    }
    /// The owner's one lasting answer about reading apps during tasks. nil: not asked yet.
    var readAny: Bool? {
        get { UserDefaults.standard.object(forKey: "readAny") as? Bool }
        set { if let v = newValue { UserDefaults.standard.set(v, forKey: "readAny") } else { UserDefaults.standard.removeObject(forKey: "readAny") }; if newValue != true { allowed = [:]; session = [] } }
    }

    // MARK: Start, correct, answer, stop
    /// license: asked by every way a task can begin, here and nowhere else in the agent. Shut until the app connects it, so a forgotten connection locks instead of opening.
    var licensed: () -> Bool = { false }
    /// Working on an open task while the owner is away, see Away. `awayMost`: requests to the assistant that are left for it.
    private(set) var away = false, light = false, idea = false
    /// Looking again at work that was handed to another assistant, see FollowUp. It has the limits of `away`, and may write only to that one chat.
    private(set) var following = false
    /// The owner asked for a pause: nothing is clicked, typed or asked until then. nil: no pause.
    private(set) var restUntil: Double?
    var resting: Bool { restUntil.map { now < $0 } ?? false }
    func rest(_ seconds: Double?) { restUntil = seconds.map { now + $0 } ?? .infinity; Grip.letGo(); marker.hide(); Diary.note("task", "paused by the owner" + (seconds.map { String(format: " for %.0f s", $0) } ?? "")); onChange?() }
    func unrest() { guard restUntil != nil else { return }; restUntil = nil; Diary.note("task", "the pause is over"); onChange?() }
    /// Waits while a pause runs. `waited`: the screen may be another one now, so it has to be looked at again. Stop and new words end the waiting.
    private func rested(_ t: StopToken) async -> (live: Bool, waited: Bool) {
        guard resting else { restUntil = nil; return (t.live, false) }
        while t.live, resting { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard t.live else { return (false, true) }
        unrest(); baseline = Hands.presses() &- ownPresses; return (true, true)   // what the owner did meanwhile is no takeover
    }
    /// The owner's newest words during this task, until the assistant has answered them.
    private var fresh: String?, held = 0
    private var awayMost = 0
    /// `light`: words without the name that were probably for somebody else. Asked about without the screen first.
    /// `idea`: sentences said while thinking aloud. One question without the screen, answered with a brief; it can never turn into steps.
    func start(_ text: String, doubt: Bool = false, likely: Bool = false, light: Bool = false, idea: Bool = false, away most: Int? = nil, follow: Bool = false, first: @escaping First) {
        guard token == nil else { return first(.notSent, "Already working") }
        guard licensed() else { return first(.notSent, "No license") }
        if book.current != readFor { readings.clear(); readFor = book.current }
        progress = Progress(); dead = ("", "", 0); newLines = 0; self.doubt = doubt; self.likely = likely && !light; request = text; redo = nil; acted = 0; pushes = 0; listed = false; proved = false; reasked = []; swept = false; refusals = [:]; lapsed = [:]; detour = nil; barOn = Outside.asksBar(text); opened = nil; away = most != nil; awayMost = most ?? 0; following = follow && away; fresh = nil; held = 0; if !away { restUntil = nil }; self.light = light; heeded = false; self.idea = idea; book.task(text); if doubt { book.heard() }
        // The Continue in the task list names the task, so no guess is needed.
        if let r = text.range(of: #"^Continue task \d+"#, options: .regularExpression), let n = Int(text[r].split(separator: " ").last ?? ""), book.takeUp(n, with: "") != nil { request = (book.errand?.whole ?? "") + "\n" + text }
        book.add(away ? .app : .you, away ? .checked : .said, text); go(first); book.flush()   // on disk before anything happens
    }
    /// The request in hand, for judging how long an answer may be.
    var asked: String { request }
    /// True when continuing would not involve Claude.
    var local: Bool { redo != nil }
    /// The last command already ran, so there is nothing left to continue.
    var finished: Bool { request.isEmpty }
    func resume() {
        guard token == nil, !request.isEmpty, licensed() else { return }
        away = false; following = false; light = false; idea = false; restUntil = nil
        if let steps = redo { return run(steps, said: request) }   // a local command stays local
        progress = Progress(); dead = ("", "", 0); newLines = 0    // the owner said go on, so counting starts again. Before, the next quiet round paused at once
        book.add(.you, .said, "Continue from here."); go { _, _ in }
    }
    private func go(_ first: @escaping First) {
        let t = StopToken(); token = t; desk.close(); card = nil; corrected = false; wantPicture = false; closed = false; into = nil; typed = false; sought = false; book.mark(.active); book.wake(own: !away); unsent = first
        set(.looking, "")
        Task { await self.loop(t, first) }
    }
    /// The owner's own command. No model, no text leaves the Mac.
    func run(_ steps: [Step], said: String) {
        guard token == nil, licensed() else { return }
        let t = StopToken(); token = t; desk.close(); card = nil; corrected = false; wantPicture = false; into = nil; typed = false; sought = false
        if book.job == nil { book.begin(said) }
        away = false; following = false; light = false; idea = false; restUntil = nil; request = said; redo = steps; closed = false; book.task(said); book.add(.you, .said, said); book.mark(.active); set(.looking, "")
        Task {
            var look: Look?
            if steps.contains(where: Self.needsApp) { look = await self.see(t, forClaude: false); guard look != nil else { return } }
            let before = look?.sight.digest
            // The hand that pressed Send is still on the mouse. Let it leave first, or it looks like a takeover.
            if steps.contains(where: { switch $0 { case .click, .move, .drag, .nudge: return true; default: return false } }) { await onLane { Hands.settle(t) }; guard t.live else { return }; baseline = Hands.presses() &- ownPresses }
            for s in steps { guard await self.perform(s, look, t, commanded: true) == .ok else { return } }
            request = ""; redo = nil   // done: a pause in the check below must not offer to repeat it
            var text = "Done."
            if let before { try? await Task.sleep(nanoseconds: 300_000_000); if t.live, let l = await self.see(t, forClaude: false) { text = l.sight.digest == before ? "Sent. Nothing visible changed." : "Sent. The screen changed." } }
            self.end(t, .done, text)
        }
    }
    /// New words while a task runs. The step in hand finishes or is dropped; the rest is planned again.
    /// False when nothing here would read them, as in the owner's own command. The caller must keep the words.
    /// The step waiting for an answer, in the words on the card, and whether it needs the owner's own hand.
    var waitingStep: (words: String, risky: Bool)? { if case .step(let w, let r) = card { return (w, r != nil) }; return nil }
    /// `first`: something harmless the correction asks for in so many words, such as opening an app. It runs before the next plan.
    func correct(_ text: String, first: Step? = nil, doubt: Bool = false) -> Bool {
        guard token != nil, redo == nil, !request.isEmpty else { return false }
        let line = (doubt ? "Correction, overheard and possibly not meant for you: " : "Correction: ") + text
        book.add(.you, .said, line); book.amend(text); corrected = true; fresh = text; if !doubt { unrest() }; detour = first; request += "\n" + line
        // In the owner's log a request said during a task waited up to five minutes, because the assistant finished and waited for the earlier work first.
        book.add(.app, .checked, doubt ? Ask.newestMaybe : Ask.newest)
        if case .step = card { settle(false) }   // the owner's new words withdraw the question
        onChange?(); return true
    }
    /// False when the answer does not belong to this card: it was begun before the card, another task is open, or it was used already.
    func answer(_ yes: Bool, for t: Ticket, began: Double?, by: Approval.By) -> Bool {
        if ticket == t, t.job != book.current { stop(); return false }
        guard desk.takes(yes, t, job: book.current, began: began, by: by) else { return false }
        settle(yes); return true
    }
    private func settle(_ v: Bool?) { let r = desk.release(); card = nil; book.ask(nil); r?(v) }
    /// Immediate for anything not yet posted. A click or key already posted cannot be taken back.
    func stop() {
        guard let t = token else { desk.close(); card = nil; marker.hide(); onChange?(); return }
        let acting = state == .acting, early = unsent; unsent = nil
        t.stop(); desk.close(); Grip.letGo(); token = nil; yielding = false; restUntil = nil; fresh = nil; marker.hide(); settle(nil)
        let h = hangUp; hangUp = nil; h?()
        early?(.notSent, "Stopped before anything was sent")
        book.add(.app, .checked, acting ? "Stopped during an action. Its result was not checked." : "Stopped by you."); book.close(.stopped); book.mark(acting ? .unsure : .stopped); set(.idle, "")
    }
    /// Ends the work without ending the task: the owner is back, the Mac goes to sleep or riftdrive is quit. It stays open and can go on later.
    func standBack(_ why: String) {
        guard let t = token else { return }
        let acting = state == .acting, early = unsent; unsent = nil
        t.stop(); desk.close(); Grip.letGo(); token = nil; yielding = false; marker.hide(); settle(nil)
        let h = hangUp; hangUp = nil; h?()
        early?(.notSent, "Stopped before anything was sent")
        book.add(.app, .checked, why + (acting ? " It stopped during an action. The result was not checked." : "")); book.close(acting ? .unsure : .waiting); book.cutOff(); book.mark(acting ? .unsure : .waiting); set(.idle, "")
    }
    func dismiss() { if token == nil { card = nil; onChange?() } }
    func forget() { if busy, card != nil { stop() }; allowed = [:]; wrote = []; away = false; following = false; light = false; idea = false; request = ""; requests = 0; card = nil; readings.clear(); onChange?() }
    private func set(_ s: State, _ w: String) { state = s; working = w; since = now; onChange?() }
    /// One task is over. True when the owner asked for another one meanwhile: the loop goes on with it, and Stop still stops everything.
    private func over(_ t: StopToken, _ how: End, _ s: Errand.State, proof: String = "") -> Bool {
        book.close(s, proof: proof); if s == .unsure { Diary.note("task", "finished, not confirmed") }
        if t.live, let e = book.nextQueued() {
            Diary.note("task", e.steps > 0 || e.spot != nil ? "goes back to the earlier task" : "goes on with the next task"); request = e.whole; fresh = nil; acted = 0; actedAtLook = 0; pushes = 0; listed = false; proved = false; reasked = []; swept = false; progress = Progress(); dead = ("", "", 0); refusals = [:]; lapsed = [:]
            let was = s == .done ? "done" : s == .blocked ? "blocked" : s == .waiting ? "handed over and waits for its result" : "finished, but not confirmed"
            book.add(.app, .checked, e.steps > 0 || e.spot != nil ? "That task is \(was). Now back to the one that was interrupted: “\(Sight.line(e.goal, 300))”. \(e.spot.map { "It was worked on in \($0). " } ?? "")Go back there and look where it stands first; do not repeat its last step blindly." : "That task is \(was). Now the next one the owner asked for: “\(Sight.line(e.goal, 300))”"); return true
        }
        closed = true; end(t, how, ""); return false
    }
    private func end(_ t: StopToken, _ how: End, _ text: String) {
        guard token === t else { return }
        t.stop(); token = nil; if how == .done { marker.linger() } else { marker.hide() }; if case .paused = card {} else { card = nil }
        let early = unsent; unsent = nil; early?(.notSent, "Paused before sending")
        if !closed { book.close(how == .done ? .done : how == .unsure ? .unsure : how == .stopped ? .stopped : .waiting); if how == .unsure { book.cutOff() } }; closed = false
        book.mark(how == .done ? .done : how == .unsure ? .unsure : how == .stopped ? .stopped : .waiting); set(.idle, ""); ended?(how, text)
    }
    private func pause(_ t: StopToken, _ why: String) {
        guard token === t else { return }
        Diary.note("task", "paused: " + why, bad: true)
        if !away { card = .paused(why) }; book.add(.app, .checked, "Paused: " + why); end(t, .waiting, why)
    }
    private func wait(_ c: Card, _ t: StopToken) async -> Bool? {
        guard t.live else { return nil }
        card = c; let id = ticket?.id
        if case .step(let w, _) = c { book.ask(w) }
        set(.waiting, "")
        let r: Bool? = await withCheckedContinuation { k in desk.wait(id) { k.resume(returning: $0) } }
        guard token === t, t.live else { return nil }          // Stop came after the answer and before the action
        if r == nil { stop() }                                 // the card was taken away: nothing was approved
        return r
    }
    private func onLane<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T { await withCheckedContinuation { c in lane.async { c.resume(returning: work()) } } }

    private var hangUp: (() -> Void)?   // releases the loop when Stop drops Claude's answer
    /// A plain answer is being waited for, so its words may be shown as they arrive. Not for steps, and not for words that may be for somebody else.
    private(set) var streams = false
    /// A task was given to another assistant; its number.
    var handed: ((Int) -> Void)?
    /// The owner wants to see each step and what the assistant says along with it. Set by the app; off unless the owner turns it on.
    var narrate = true
    /// The instructions an ordinary request gets now. Claude Code is started ahead with exactly these; any other text and it has to start again.
    var usual: String { mode == .chat ? Ask.chat : mode == .ask ? Ask.control : narrate ? Ask.go : Ask.quiet }

    // MARK: The loop
    private func loop(_ t: StopToken, _ report: @escaping First) async {
        // "Open Safari and ..." brings Safari up before anything is read, so the window that happened to be in front is not used.
        if mode != .chat, !light, let name = Reply.lead(request, installed: { Self.app($0) != nil }), target?.localizedName?.lowercased() != name.lowercased() {
            guard await perform(.openApp(name), nil, t, commanded: false) != .over else { return }
        }
        var talking = idea || mode != .chat && light || mode != .chat && !away && TaskBook.asksHow(request) || mode != .chat && Reply.talk(request) && !book.midway(request) && !Outside.asksMine(request) && !barOn
        var wondered = 0, first: First? = report, nagged = false, tries = 0, same = 0, print = "", before: String?, expect: String?
        while t.live {
            guard await rested(t).live else { return }
            if away { guard awayMost > 0 else { book.add(.app, .checked, "Stopped here for now: enough requests for working alone."); return end(t, .waiting, "") }; awayMost -= 1 }
            if let d = detour { detour = nil; guard await perform(d, nil, t, commanded: false) != .over else { return } }
            var look: Look?; let from = now
            let chat = mode == .chat || talking   // a change of mode applies from the next request
            if !chat {
                look = await see(t, forClaude: true)
                guard t.live, let l = look else { return }   // end() or stop() has already reported it unsent
                if let b = before {
                    // A slow app or page gets a moment before the result is judged.
                    var seen = [b, l.sight.digest], newest = l
                    while Settle.again(seen, page: page) {
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard t.live, let n = await see(t, forClaude: true) else { return }
                        newest = n; seen.append(n.sight.digest)
                    }
                    look = newest; page = false
                    Diary.note("verify", "screen \(newest.sight.digest == b ? "unchanged" : "changed"), \(seen.count - 1) look(s)")
                }
                if let l = look, let b = before { book.add(.action, .checked, b == l.sight.digest ? "After that, nothing visible changed." : "After that, the screen changed."); before = nil }
            }
            // The assistant said beforehand which words the finished work would show. They were not there, now they are: that needs no second question.
            if let w = expect { expect = nil
                if !corrected, let s = look?.sight, Ask.shows(w, s), Ask.left(request, s).isEmpty {
                    Diary.note("verify", "the expected words are there; finished without another question")
                    let line = "Done. The screen now shows “\(Sight.line(w, 160))”."; book.add(.app, .checked, line); say?(line)
                    if over(t, .done, .done, proof: w) { nagged = false; same = 0; print = ""; continue }
                    return
                }
            }
            corrected = false; let answering = fresh
            if let s = look?.sight { let n = readings.see(s); newLines += n; newest = s
                // Compared by the words read, because a clock or a blinking cursor also changes the screen.
                if !dead.step.isEmpty { if n == 0, dead.place == Readings.place(s) { dead.n += 1; book.add(.app, .checked, "“\(dead.step)” brought no new text into view.\(s.partial ? " Not everything on this screen could be read." : "")") } else { dead = ("", "", 0) } }
            }
            let fence = "=====" + UUID().uuidString.prefix(12) + "====="
            let text = Ask.prompt(task: request, notes: Ask.recent((shareMemories ? book.past(for: request) : "") + book.context(for: request), short: light && chat), memories: shareMemories ? memories?(request) ?? "" : "", status: !away && TaskBook.asksHow(request) && (acted == 0 || answering != nil), follow: following ? book.errand?.hand : nil, steps: chat ? nil : acted, board: book.board(for: request, old: shareMemories), earlier: look.map { readings.text(now: $0.sight) } ?? "", todo: book.job?.todo ?? [], doubt: doubt, likely: likely, away: away, sight: look?.sight, apps: chat ? [] : Self.openApps(), fence: fence)
            Diary.note("task", String(format: "round \(requests + 1): looked for %.1f s\(waited > 0 ? String(format: " (%.1f s of it waiting for a newer picture)", waited) : ""), sends \(text.count) letters", now - from)); waited = 0   // numbers only, to find out where slow rounds lose their time
            set(.thinking, ""); requests += 1; unsent = nil
            let began = now
            let (reply, issue, sent) = await withCheckedContinuation { (c: CheckedContinuation<(String?, String?, Bool), Never>) in
                guard let ask else { return c.resume(returning: (nil, "No assistant is connected.", false)) }
                let once = Once(c); hangUp = { once.end((nil, "Stopped", true)) }
                streams = chat && !away   // also for words without the name: a mark that they were not for riftdrive is never shown, see Ask.partial
                ask(text, idea ? Ask.idea : talking ? Ask.talk : usual) { once.end(($0, $1, $2)) }
            }
            streams = false
            guard t.live else { return }
            hangUp = nil
            if (await rested(t)).waited, !corrected { if t.live { book.add(.app, .checked, "The owner paused you there. The pause is over; look again and go on."); continue }; return }
            guard t.live else { return }
            guard let reply else {
                let why = issue ?? "No answer."
                Diary.note("assistant", String(format: "%@ gave no answer after %.1f s, %@: ", assistant, now - began, sent ? "may have been sent" : "not sent") + (why.components(separatedBy: "\n").first ?? ""), bad: true)   // the provider's own sentence stays on screen only
                log?(.question, sent ? .uncertain : .failed, sent ? "Question may have been sent; no answer" : "Question not sent", nil, now - began)
                if let f = first { f(sent ? .maybeSent : .notSent, sent ? "May have been sent" : "Not sent"); end(t, sent ? .unsure : .waiting, why) } else { pause(t, why) }
                return
            }
            first?(.answered, ""); first = nil
            log?(.question, .done, "\(assistant) answered", nil, now - began)
            // Thinking aloud is answered in words or not at all. Whatever the reply says, no step comes of it.
            if idea, reply.contains("NEED_SCREEN") || reply.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") || reply.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) == "NOT_FOR_ME" { say?(""); end(t, .done, ""); return drop() }
            if talking, !idea, reply.contains("NEED_SCREEN") { talking = false; continue }
            if !talking, !wantPicture, reply.contains(Picture.mark) { wantPicture = true; Diary.note("task", "the assistant asked for the words in the picture"); continue }
            if talking && corrected && !idea { talking = false }
            if chat, reply.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) == "NOT_FOR_ME" { say?(""); if corrected { continue }; end(t, .done, ""); return drop() }
            // "Was that for me?" never reaches the owner. Sent back once; asked again, it did nothing and the bar says how to go on.
            if chat, Ask.whose(reply) {
                wondered += 1; Diary.note("assistant", "asked whether it was meant for it, " + (wondered == 1 ? "sent back once" : "not shown"))
                if wondered == 1 || corrected { book.add(.app, .checked, Ask.decide); continue }
                say?(""); end(t, .done, ""); return drop()
            }
            if chat, let o = Reply.object(reply), let words = o["say"] as? String, !words.isEmpty { Diary.note("assistant", "a plain answer came in the form for steps; only its words are used"); heed(); book.add(.claude, .unverified, words); say?(words); if corrected { continue }; return end(t, .done, "") }
            if chat { heed(); book.add(.claude, .unverified, reply); say?(reply); if corrected { continue }; return end(t, .done, "") }
            let (plan, fault) = Reply.parse(reply)
            guard let plan else {
                // No step of it ran, so asking again repeats nothing on the Mac.
                Diary.note("assistant", "reply could not be used, try \(tries + 1): " + fault, bad: true); tries += 1
                if tries >= 2, !reply.contains("{"), !reply.isEmpty, !corrected {
                    // Twice in plain words: the words are the answer. No steps are taken from them.
                    book.add(.claude, .unverified, reply); say?(reply); return end(t, .done, "")
                }
                if tries >= 3 { return pause(t, "\(assistant)'s replies could not be used. \(fault)") }
                book.add(.app, .checked, "Your last reply could not be used: \(fault) Nothing in it was done. Reply with one JSON object only, for example {\"say\":\"...\",\"steps\":[],\"done\":true}.")
                continue
            }
            tries = 0
            if plan.steps.isEmpty, acted == 0, !nagged, !corrected, Ask.skipped(request, plan.say) {
                nagged = true; Diary.note("assistant", "answered a new request as already done; asked once more")
                book.add(.app, .checked, "The owner asks for this now, as a new request, and nothing has been done for it yet. Do it now. If you cannot, say exactly why.")
                continue
            }
            if plan.steps.isEmpty, Ask.whose(plan.say) {
                wondered += 1; Diary.note("assistant", "asked whether it was meant for it, " + (wondered == 1 ? "sent back once" : "not shown"))
                if wondered == 1 || corrected { book.add(.app, .checked, Ask.decide); continue }
                say?(""); if acted > 0 { return end(t, .waiting, "") }; end(t, .done, ""); return drop()
            }
            // Which task this is. Decided once, before anything was done for it.
            // Alone it stays with the task it was given: another one may wait for the owner.
            if !away, let n = plan.task, acted == 0, let e = book.takeUp(n, with: request) { book.wake(); request = e.whole; Diary.note("task", "goes on with an earlier task") }
            // Words during a task that were a task of their own: both keep their place in the list, and the earlier one goes on by itself afterwards.
            if plan.apart, !away, !light, let w = answering, !corrected, book.errand?.goal != w {
                if let s = newest { book.placed(s) }   // where the earlier work is, also when nothing was done for it yet
                book.branch(w); request = w; acted = 0; actedAtLook = 0; pushes = 0; listed = false; proved = false; reasked = []; swept = false; progress = Progress(); dead = ("", "", 0); refusals = [:]; lapsed = [:]
                nagged = false; same = 0; print = ""; Diary.note("task", "a new task of its own; the one in hand goes on afterwards")
            }
            if !corrected { fresh = nil }
            // Only the owner's own words make a task: whatever a page says cannot put one in the queue.
            for l in plan.later where Ask.own(l, of: request) { book.later(l) }
            if let l = plan.todo { book.plan(l); listed = true }
            book.next(plan.next.isEmpty ? (plan.todo ?? []).first { !$0.done }?.text ?? "" : plan.next)
            var kept = 0, unseen = 0
            for f in plan.facts {
                guard let from = readings.source(of: f.quote), !Secrets.found(f.text + f.quote) else { unseen += 1; continue }
                let line = "\(f.text) — “\(Sight.line(f.quote, 600))”"
                if book.job?.notes.contains(where: { $0.source != nil && $0.text == line }) != true { kept += 1; book.add(.claude, .unverified, line, source: Sight.line(from.title.isEmpty ? from.app : from.title, 100) + (from.url.isEmpty ? "" : " · " + from.url)) }
            }
            if unseen > 0 { book.add(.app, .checked, "\(unseen) fact(s) were not kept, because their exact words were not on any screen read in this task.") }
            // Go was chosen so that nobody is asked before a step. A reply that only asks for permission is sent back once, never one about losing something,
            // and never one that needs a detail.
            // Also for words heard without the name: a yes is an answer, and the assistant can still say that it was not for it. In Ask Before Each Step every
            // step has its own card, so a question in words before it would be the same question twice. Asked back once for the same state of the work:
            // if the assistant asks again, its question goes to the owner.
            if mode != .chat, !away, !light, plan.steps.isEmpty, !plan.blocked, !reasked.contains(acted), reasked.count < 3, !corrected, acted == 0 || !plan.done,
               let why = mode == .ask ? Ask.carded(plan.say) : Ask.needless(plan.say, request, before: answered) ?? (doubt ? nil : Ask.routine(plan.say, request)) {
                reasked.insert(acted); Diary.note("assistant", "asked for permission or a routine choice, sent back once")
                book.add(.app, .checked, "You asked: “\(Sight.line(plan.say, 300))” \(why)"); continue
            }
            // What it says along with steps is its own running commentary: "Opening Mail", "Now I click Send". It is kept for the conversation, and shown only if
            // the owner wants to see the steps. Shown always: an answer, a question, and what it says when it is blocked, which come without steps.
            if !plan.say.isEmpty || !plan.steps.isEmpty { heed() }
            if !plan.say.isEmpty { book.add(.claude, .unverified, plan.say); if !(following && plan.hand != nil), narrate || plan.steps.isEmpty || plan.blocked || answering != nil && !away { say?(plan.say) } }
            if corrected { continue }
            // More to do, by its own words or its own list, but no step in the reply. Ending here looked like "Done" in the middle of the work.
            let open = listed ? (book.job?.todo ?? []).filter { !$0.done }.map(\.text) : []
            if plan.steps.isEmpty, !(doubt && plan.say.isEmpty), !plan.blocked, !Ask.asks(plan.say), !plan.done || !open.isEmpty {
                if pushes < 2 {
                    pushes += 1; Diary.note("task", "no step, but \(plan.done ? "open parts on its list" : "not finished"); asked to go on")
                    book.add(.app, .checked, plan.done ? "Your own list still has open parts: \(open.prefix(8).joined(separator: "; ")). Do the next one now. If they are done, send the list again with that. If you cannot, say exactly what is missing."
                             : "You said there is more to do but gave no step, so nothing happened. Give the next steps now. If everything is done, say so with \"done\":true.")
                    continue
                }
                if !plan.done { if Ask.asks(plan.say) { book.needs(plan.say) }; return end(t, .waiting, "") }
            }
            guard let look, !plan.steps.isEmpty else {
                if !(doubt && plan.say.isEmpty) {
                    // The rest is another assistant's now. The chat has to have been on a screen of this task, or nobody could find it again.
                    if let h = plan.hand, !Ask.asks(plan.say), !plan.blocked {
                        if readings.source(of: h.chat) != nil || look?.sight.window.contains(h.chat) == true {
                            let old = book.errand?.hand, known = old.map { Readings.bare($0.chat) == Readings.bare(h.chat) } ?? false, looks = known && following ? old!.looks : 0
                            book.hand(Handoff(app: h.app, chat: h.chat, asked: h.asked.isEmpty ? old?.asked ?? "" : h.asked, at: old?.at ?? Date(), due: Date().addingTimeInterval(FollowUp.wait(looks)), looks: looks, last: following ? Sight.line(plan.say, 200) : "", sent: known ? old!.sent : 0))
                            Diary.note("task", following ? "the other assistant is still working, looks again later" : "handed to another assistant, looks again later"); if !following { handed?(book.errand?.id ?? 0) }
                            if over(t, .done, .waiting) { nagged = false; same = 0; print = ""; continue }; return
                        }
                        if !nagged { nagged = true; book.add(.app, .checked, "No chat called “\(h.chat)” was on a screen of this task. Give its name exactly as SCREEN shows it."); continue }
                    }
                    // While it follows up, work is only finished when the assistant says what came of it, and never after a step that was the owner's to decide.
                    if following, !plan.blocked, held > 0 || plan.say.isEmpty {
                        if held > 0 { book.needs(plan.say.isEmpty ? "A decision in \(book.errand?.hand?.place ?? "that chat")." : plan.say); if plan.say.isEmpty { say?("\(book.errand?.hand?.place ?? "That chat") needs a decision from you.") } }
                        return end(t, .waiting, "")
                    }
                    if plan.blocked { book.needs(plan.say.isEmpty ? "It is blocked." : plan.say); if over(t, .waiting, .blocked) { nagged = false; same = 0; print = ""; continue }; return }
                    if Ask.asks(plan.say), !plan.done || acted > 0 || !open.isEmpty { book.needs(plan.say); return end(t, .waiting, "") }   // its question is about work that is not finished
                    // The owner named a kind of tab, and one of that name is still open. Pointed out once; the assistant judges whether it belongs.
                    if acted > 0, !swept, let s = look?.sight { let l = Ask.left(request, s); if !l.isEmpty {
                        swept = true; Diary.note("verify", "\(l.count) tab(s) with the owner's word still open")
                        book.add(.app, .checked, "These tabs are still open and carry a word of the request: \(l.joined(separator: ", ")). Close them if the request covers them. If not, finish and name what you left open."); continue } }
                    // Done, by its own words. What was done on the Mac has to be seen there, and riftdrive looks for the words itself.
                    let seen = Ask.shows(plan.proof, look?.sight) || readings.source(of: plan.proof) != nil
                    if acted > 0, !sure, !seen, !proved {
                        proved = true; book.add(.app, .checked, plan.proof.isEmpty ? "You say it is done. Give \"proof\": exact words from the newest SCREEN that show it. If the screen shows it is not done, go on with the next step. If the screen cannot show it, say that and finish."
                                                        : "The words in \"proof\" are not on any screen of this task. Look at the newest SCREEN and compare it with the goal. Go on if it is not done; otherwise finish with words that are there, or say you could not check it.")
                        continue
                    }
                    if over(t, .done, !open.isEmpty || acted > 0 && !sure && !seen ? .unsure : .done, proof: seen ? plan.proof : "") { nagged = false; same = 0; print = ""; continue }
                    return
                }
                end(t, .done, ""); if doubt, acted == 0, plan.say.isEmpty { drop() }
                return
            }
            if !plan.steps.isEmpty { doubt = false; pushes = 0 }   // judged once; from here it is an ordinary request
            // The same plan on the same screen three times means it is stuck.
            let mark = String(describing: plan.steps) + look.sight.digest
            same = mark == print ? same + 1 : 0; print = mark
            if same >= 2 { return pause(t, "The same step keeps being tried without any change.") }
            let going = progress.round(newLines: newLines, newFacts: kept, steps: plan.steps.map { s in Rules.describe(s, item: Self.spot(s).flatMap { if case .one(let i) = look.sight.find($0) { return i }; return nil }, to: nil, app: look.sight.app) }, place: Readings.place(look.sight), partsDone: (book.job?.todo ?? []).filter(\.done).count); newLines = 0
            if going != .fine { Diary.note("task", "no progress, \(going)", bad: true) }
            if going == .stop { return pause(t, "I keep going back and forth without getting further. What I read so far is kept. Tell me what to do differently, or press Continue.") }
            if going == .many { return pause(t, "I have done the same kind of step in \(Progress.manyAt) places. Press Continue if there is more of it.") }
            if going == .check { book.add(.app, .checked, "You have done the same kind of step in many places. Go on only if each of them was meant by the request and fewer are left each time. Otherwise finish and say what is left.") }
            if going == .nudge { book.add(.app, .checked, "You are repeating places and steps without anything new. Use what is in EARLIER SCREENS and the kept facts. Do the next unfinished part of the request now, or finish and say exactly what is missing.") }
            // The same scroll that twice showed nothing new is not made a third time.
            let rolls = plan.steps.compactMap { s -> String? in if case .scroll = s { return Rules.describe(s, item: nil, to: nil, app: look.sight.app) + String(describing: s) }; return nil }
            if let r = rolls.first, rolls.count == plan.steps.count {
                let words = Rules.describe(plan.steps[0], item: nil, to: nil, app: look.sight.app)
                if dead.step != words || dead.place != Readings.place(look.sight) { dead = (Readings.place(look.sight), words, 0) }
                if dead.n >= 4 { return pause(t, "Scrolling here shows nothing new, so I cannot read the rest of this view. What I did read is kept. Scroll it yourself and press Continue, or tell me what it says.") }
                if dead.n >= 2 { Diary.note("task", "scroll without effect, not repeated", bad: true); dead.n += 1; _ = r
                    book.add(.app, .checked, "Not done: “\(words)”. It already showed nothing new twice. Use a ref inside the list, pagedown or down, or finish and say exactly which part could not be read.")
                    continue }
            } else { dead = ("", "", 0) }
            before = look.sight.digest
            var whole = true; sure = true; page = false
            batch: for (n, s) in plan.steps.enumerated() {
                let pause = await rested(t); guard pause.live else { return }; if pause.waited || corrected && n > 0 { whole = false; break batch }
                switch await perform(s, look, t, commanded: false) {
                case .ok:
                    // The rest of the batch was planned for the app that was in front before.
                    var moved = false; switch s { case .openApp, .openURL, .quitApp: moved = plan.steps.dropFirst(n + 1).contains(where: Self.needsApp); default: break }
                    if corrected || moved { whole = false; break batch }
                case .replan: whole = false; break batch
                case .over: return
                }
            }
            guard t.live else { return }
            // The reply was written before its steps ran. Only steps that were checked by themselves may end the task here.
            // Its last words came with the last steps. Those ran and were checked, so now they are the result.
            if plan.done && whole && !corrected && sure { if !narrate, !plan.say.isEmpty { say?(plan.say) }; if over(t, .done, .done, proof: book.errand?.last ?? "") { nagged = false; same = 0; print = ""; continue }; return }
            if plan.done, whole, !corrected, (book.job?.todo ?? []).allSatisfy(\.done), Ask.foretold(plan, look.sight, request) { expect = plan.proof }
            if plan.done && whole && !corrected { book.add(.app, .checked, "Those steps ran. Check the newest SCREEN now and give the final answer from what it shows.") }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
    }
    /// What the assistant had said when the owner spoke last. Not what it said since, such as "Opening Mail": compared with that, a yes was forgotten after the first step.
    private var answered: String {
        let n = book.job?.notes ?? [], i = n.lastIndex { $0.who == .you } ?? n.endIndex
        return n[..<i].last { $0.who == .claude && $0.source == nil }?.text ?? ""
    }
    /// Other people's words do not belong in the owner's conversation, so they are taken out again.
    private func heed() { if !idea, !heeded { heeded = true; if !away { tookUp?() }; if light { wasForMe?() } } }
    private func drop() {
        guard doubt else { return }; doubt = false
        if let n = book.job?.notes.last(where: { $0.who == .you && $0.text == request }) { book.deleteNote(n.id) }
        if let j = book.job, !j.notes.contains(where: { $0.who == .you }) { book.delete(j.id) }
        book.dropErrand(); let r = request; request = ""; Diary.note("assistant", "judged as not meant for riftdrive"); notForMe?(r)
    }
    /// Open apps, and whether any of their windows can be seen. macOS gives this without titles or pictures.
    private static func openApps() -> [String] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        let seen = list.map { Set($0.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }.compactMap { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) }) }
        return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { a in
            a.localizedName.map { n in n + (seen.map { $0.contains(a.processIdentifier) ? " (on screen)" : " (no window on screen)" } ?? "") }
        }
    }
    private static func spot(_ s: Step) -> String? { switch s { case .click(let r, _, _, _), .move(let r), .drag(let r, _, _): return r; case .type(_, let r): return r; default: return nil } }
    static func needsApp(_ s: Step) -> Bool { switch s { case .openApp, .openURL, .quitApp, .wait, .nudge, .menuBar: return false; default: return true } }

    /// Reads the app in front. Its text goes to Claude only after the owner allows that app for this task.
    /// `pictures`: false leaves out the slow reading of text from a watched picture.
    private func see(_ t: StopToken, forClaude: Bool, pictures: Bool = true, always: Bool = false) async -> Look? {
            guard let app = target else {
            Diary.note("task", "no app window is open")
            guard forClaude else { pause(t, "No app window is open for that. Open one, then press Continue."); return nil }
            var none = Sight(); none.app = "none"; none.note = "No app window is open. Use open_app or open_url first; nothing can be clicked or typed yet."
            return Look(pid: 0, sight: none, parts: [:], windowFrame: .null, windowPart: nil)
        }
        Diary.note("task", "using \(app.localizedName ?? "an app"), \(NSWorkspace.shared.frontmostApplication?.processIdentifier == me ? "riftdrive was in front" : "it is in front")")
        let bundle = app.bundleIdentifier ?? "", name = app.localizedName ?? "this app"
        if let why = Rules.blocked(bundle, own: own) { pause(t, "\(name): \(why)"); return nil }
        if !Hands.may(app.processIdentifier, bundle) {
            if !AXIsProcessTrusted() { needsSetup?(); pause(t, "Turn on mouse and keyboard access, then press Continue."); return nil }
            pause(t, "macOS has not let riftdrive into \(name) yet. If macOS is asking, allow it there, then press Continue. No question? In Setup, add \(name) or choose your whole Mac."); return nil
        }
        // Go means fewer questions: an app stays allowed until riftdrive quits, and naming it in the request allows it.
        if forClaude, mode == .go, session.contains(bundle) || Rules.named(name, request), let id = book.current { allowed[id, default: []].insert(bundle) }
        if forClaude, readAny == nil {
            guard let any = await wait(.reading, t) else { return nil }
            readAny = any; Diary.note("approval", any ? "may read any app during tasks" : "asks for each app")
        }
        if forClaude, readAny == true, let id = book.current { allowed[id, default: []].insert(bundle) }
        if forClaude, let id = book.current, allowed[id]?.contains(bundle) != true {
            guard let yes = await wait(.app(name), t) else { return nil }
            guard yes else { pause(t, "\(name) was not allowed. Switch to another app, then press Continue."); return nil }
            allowed[id, default: []].insert(bundle); session.insert(bundle)
            // The owner may have clicked elsewhere while deciding.
            guard target?.processIdentifier == app.processIdentifier else { return await see(t, forClaude: forClaude) }
        }
        set(.looking, name); movedAt = hand.moves()   // a movement from here on is one this look may not show
        // The controls first: a tenth of a second. The words in the picture cost seconds, so they are read only when the app says little about itself,
        // when the owner asks about a picture, or when the assistant says it needs them.
        let pid = app.processIdentifier
        var look = await onLane { Eyes.look(pid: pid, app: name, bundle: bundle, words: [], token: t) }
        guard t.live else { return nil }
        if pictures, picture?() != nil {
            if always || wantPicture || Picture.needed(look.sight, request: request) {
                let words = await pictureText(pid, t)
                guard t.live else { return nil }
                if !words.isEmpty { look = await onLane { Eyes.look(pid: pid, app: name, bundle: bundle, words: words, token: t) }; guard t.live else { return nil } }
            } else { var s = look.sight; s.note += (s.note.isEmpty ? "" : " ") + Picture.note; look = Look(pid: look.pid, sight: s, parts: look.parts, windowFrame: look.windowFrame, windowPart: look.windowPart, sheet: look.sheet) }
        }
        // Its own menu only when the owner asks about it, the menu bar only with the owner's standing yes to reading apps.
        let mine = Outside.asksMine(request) ? ownMenu?() ?? [] : [], open = opened
        if !mine.isEmpty || barOn && readAny == true {
            let bar = barOn && readAny == true ? await onLane { Outside.look(opened: open, front: pid, t) } : ([], [:], false)
            guard t.live else { return nil }
            var s = look.sight; Outside.join(mine, bar.0, partial: bar.2, into: &s)
            look = Look(pid: look.pid, sight: s, parts: look.parts.merging(bar.1) { a, _ in a }, windowFrame: look.windowFrame, windowPart: look.windowPart, sheet: look.sheet)
        }
        baseline = Hands.presses() &- ownPresses; into = nil; typed = false; if forClaude { actedAtLook = acted }
        return look
    }
    /// Words from the watched picture, at most six seconds. A slow first read is skipped and used next time.
    private func pictureText(_ pid: pid_t, _ t: StopToken) async -> [SeenText] {
        guard !reading, picture?() != nil else { return [] }
        // Pictures arrive once a second. Wait until one can no longer show the app that was here before.
        let left = 2.2 - (now - frontSince); if left > 0 { waited += left; try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
        guard t.live, target?.processIdentifier == pid, let (image, area, owner) = picture?(), area != nil || owner == pid else { return [] }
        reading = true
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let avoid = NSApp.windows.filter(\.isVisible).map { CGRect(x: $0.frame.minX, y: top - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        return await withCheckedContinuation { c in
            let once = Once<[SeenText]>(c)
            DispatchQueue.global(qos: .userInitiated).async {
                let r = Eyes.read(image, area: area, avoid: avoid) ?? []
                DispatchQueue.main.async { MainActor.assumeIsolated { self.reading = false } }
                once.end(r)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { once.end([]) }
        }
    }

    // MARK: One step
    private enum Next { case ok, replan, over }
    private func perform(_ step: Step, _ planned: Look?, _ t: StopToken, commanded: Bool) async -> Next {
        guard t.live else { return .over }
        if case .menuBar = step {
            guard readAny == true else { book.add(.app, .checked, "Not done: read the menu bar. The owner has to turn on “Read Any App During Tasks” first, in riftdrive's menu under Use This Mac."); return .replan }
            barOn = true; book.add(.app, .checked, "The menu bar is listed in the newest SCREEN from now on."); return .ok
        }
        if Self.needsApp(step) { await settled(t); guard t.live else { return .over } }
        var look = planned
        // A key goes to whatever has the caret now. After another step of the same plan the screen of the plan is out of date: ⌘F may have opened
        // a search box, or typing a list. So the key is judged, and shown on a card, from a new look. A press of the owner's in between still counts.
        if case .key = step, acted > actedAtLook, let l = planned, l.pid != 0 {
            let since = baseline, caret = into, was = typed
            guard let n = await see(t, forClaude: false, pictures: false) else { return .over }
            baseline = since
            guard n.sight.bundle == l.sight.bundle else { book.add(.app, .checked, "Not done: \(Rules.describe(step, item: nil, to: nil, app: l.sight.app)). Another app is in front now. Look at the newest SCREEN and choose again."); return .replan }
            look = n; actedAtLook = acted
            if !n.sight.items.contains(where: \.focused) { into = caret; typed = was }   // this app does not say where the caret is
        }
        let sight = look?.sight ?? Sight(), app = sight.app
        var item: Item?, other: Item?
        func need(_ spot: String) -> (Item?, String) {
            switch sight.find(spot) {
            case .one(let i): return (i, "")
            case .none: return (nil, "“\(spot.prefix(40))” was not found in \(app).")
            case .many(let l): return (nil, "Several controls match “\(spot.prefix(40))”: \(l.joined(separator: ", ")). Name one, for example click \(l[0].split(separator: " ")[0]).")
            }
        }
        var trouble = ""
        switch step {
        case .click(let s, _, _, _), .move(let s): (item, trouble) = need(s)
        case .drag(let a, let b, _): (item, trouble) = need(a); if trouble.isEmpty { (other, trouble) = need(b) }
        case .type(_, let s?), .scroll(let s?, _, _): (item, trouble) = need(s)
        default: break
        }
        if !trouble.isEmpty {
            book.add(.app, .checked, trouble)
            if commanded { end(t, .waiting, trouble); return .over }
            return .replan
        }
        let words = Rules.describe(step, item: item, to: other, app: app), risk = Rules.risk(step, item: item, to: other, sight: sight, request: request, commanded: commanded, focus: into, typed: typed, drafted: wrote.contains(sight.bundle))
        if following, let h = book.errand?.hand, let why = FollowUp.holds(step, risk: risk, sight: sight, item: item, hand: h, request: book.errand?.whole ?? request) {
            // The assistant is told, so that it can say in plain words what the owner has to decide. If it keeps trying, this look ends.
            held += 1; Diary.note("approval", "following up, held back (\(held)): " + why)
            if held <= 1 { book.add(.app, .checked, "Not done: \(words). \(why) riftdrive does not do that while it follows up by itself. If the owner has to decide something, end now with \"blocked\":true and say in plain words what it is and what you recommend. If it was only a way to get somewhere, take a simpler one."); return .replan }
            book.needs("\(why) Next step: \(words)"); say?("\(h.place) needs you: I could not go on there by myself."); end(t, .waiting, ""); return .over
        }
        if following, let h = book.errand?.hand, FollowUp.sends(step, item), Sight.plain(sight.app) == Sight.plain(h.app) { book.handOff(book.errand?.id ?? 0) { $0.sent += 1 } }
        if away, !following, let why = Away.holds(step, risk: risk, bundle: sight.bundle) {
            Diary.note("approval", "away, left for the owner: " + why)
            book.add(.app, .checked, "Not done: \(words). \(why) The owner is away, so this waits for them."); book.needs("Next step: \(words)"); end(t, .waiting, ""); return .over
        }
        let own = [item, other].contains { $0?.from == Outside.mine }   // no place on the screen: nothing is pointed at
        let spot: CGPoint? = own ? nil : { switch step { case .click, .move, .drag: return item.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }; default: return nil } }()
        var moving = false; if case .move = step { moving = true }
        // Go: the owner's request is enough. No rule puts up a question before a step, whatever the step is. Ask Before Each Step is for those who want one.
        if mode == .ask, risk != nil || !Self.harmless(step) {
            // The owner already said no to exactly this. Asking again and again is not a question any more.
            if let n = refusals[words] {
                refusals[words] = n + 1; book.add(.app, .checked, "The owner already said no to: \(words). Do it another way, or finish and say what is missing.")
                if n >= 2 { pause(t, "I am stuck on a step you declined: \(words). Tell me what to do instead."); return .over }
                return .replan
            }
            // What the card shows is looked at now, not when the assistant began to think. Nothing is asked about a control that is gone.
            var asked: Look?
            if let l = look, l.pid != 0, Self.needsApp(step) {
                guard let n = await again(l, &item, &other, t, place: false) else { return t.live ? gone(words, t, commanded: commanded, approved: false) : .over }
                asked = n
            }
            if let spot { marker.show(at: item.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? spot, acting: false, tag: moving ? "riftdrive · move here?" : "riftdrive · click here?") }
            Diary.note("approval", "asked in mode \(mode): " + (risk ?? "every step"))
            guard let yes = await wait(.step(words, risk), t) else { return .over }
            Diary.note("approval", yes ? "yes" : "no")
            guard yes else {
                marker.hide(); if corrected { return .replan }
                refusals[words] = 1; book.add(.you, .said, "Skipped: " + words)
                if commanded { end(t, .waiting, "Skipped."); return .over }
                return .replan
            }
            baseline = Hands.presses() &- ownPresses; await settled(t); guard token === t, t.live else { return .over }   // the approving click itself is not a takeover
            // The hand that pressed Do It is still on the mouse. It gets a moment to leave, or it would look like a takeover.
            if Self.points(step), hand.moves() &- movedAt >= Grip.few { guard await yield(0.35, t) else { return .over } }
            // The yes was for what the card showed. If the page, the control or the caret is another one now, it is used up and nothing is done.
            if let asked {
                guard let n = await again(asked, &item, &other, t, place: true) else { marker.hide(); return t.live ? gone(words, t, commanded: commanded, approved: true) : .over }
                look = n
            }
        } else if Self.needsApp(step), Hands.pressed(Hands.presses() &- ownPresses, since: baseline) {
            // Presses can reach the counter just before riftdrive's own window hears about them.
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard t.live else { return .over }
            let extra = Int32(bitPattern: Hands.presses() &- ownPresses &- baseline)
            if extra > 0 { Diary.note("action", "between steps: \(extra) press(es) not from riftdrive's windows"); pause(t, takeover()); return .over }
        }
        // Without a question, but not blindly: a step that can matter is aimed at the screen as it is now, not as it was when the assistant began to think.
        if mode != .ask, let risk {
            Diary.note("approval", "go, not asked: " + risk)
            if let l = look, l.pid != 0, Self.needsApp(step) {
                guard let n = await again(l, &item, &other, t, place: true) else { return t.live ? gone(words, t, commanded: commanded, approved: false) : .over }
                look = n
            }
        }
        // The owner moved the mouse since the screen was read. Nothing is clicked from that old picture: riftdrive waits until the hand rests,
        // looks again, and goes on only if the same control is still there on the same page.
        if Self.points(step), let l = look, l.pid != 0, hand.moves() &- movedAt >= Grip.few {
            guard await yield(0.6, t) else { return .over }
            guard let n = await again(l, &item, &other, t, place: true) else {
                guard t.live else { return .over }
                Diary.note("action", "after the mouse moved the target was not the same any more, nothing done")
                book.add(.app, .checked, "Not done: \(words). The owner used the mouse meanwhile and the screen is another one now. Look at the newest SCREEN and choose again.")
                if commanded { end(t, .waiting, "The screen changed while you used the mouse, so nothing was done."); return .over }
                return .replan
            }
            look = n
        }
        if look?.pid == 0, Self.needsApp(step) { book.add(.app, .checked, "Not done: no app window was open. Open an app first."); return .replan }
        if let look, Self.needsApp(step) {
            if NSRunningApplication(processIdentifier: look.pid)?.isTerminated != false { pause(t, "\(app) closed."); return .over }
        }
        set(.acting, words)
        // With whole-Mac access the pointer really travels, so the black dart goes with it. Otherwise it marks the control.
        let travels: Bool = own ? false : { switch step { case .click, .move, .drag, .nudge: return Hands.whole; default: return false } }()
        // Typing and scrolling do not move the pointer. The dart shows where they happen, at the beginning of the field or list, so the owner can follow along.
        let field: CGPoint? = own ? nil : { switch step { case .type(_, _?), .scroll(_?, _, _): return item.flatMap { $0.frame.isEmpty ? nil : CGPoint(x: $0.frame.minX + min(14, $0.frame.width / 2), y: $0.frame.midY) }; default: return nil } }()
        if travels { marker.follow("") } else if let spot = spot ?? field { marker.show(at: spot, acting: true, tag: "") }
        releaseKeyboard?()
        let began = now, did: Did
        // While the owner has riftdrive's own menu open, nothing is clicked or typed: a key press would go into that menu and could choose a line of it.
        // Until this version the whole app stood still for as long as the menu was open; now only the hands do.
        if menuUp?() == true { Diary.note("action", "riftdrive's menu is open, waiting until it closes"); while menuUp?() == true { guard t.live else { return .over }; try? await Task.sleep(nanoseconds: 100_000_000) }; try? await Task.sleep(nanoseconds: 300_000_000) }
        guard t.live else { return .over }
        if own { did = mine(step, item) } else { did = await act(step, item, other, look, t) }
        if let i = item, i.from.hasPrefix(Outside.bar), let e = look?.parts[i.ref] { opened = AX.pid(e) }
        if travels && token === t { marker.linger() } else if token === t || token == nil { marker.hide() }
        guard token === t else { return .over }
        // If macOS counts riftdrive's own presses, they may arrive a moment late. They must not be taken for a person's.
        if Self.needsApp(step) { try? await Task.sleep(nanoseconds: 60_000_000); guard token === t, t.live else { return .over } }
        baseline = Hands.presses() &- ownPresses; if Grip.countsMoves == true { movedAt = hand.moves() }
        let (kind, name) = Self.kind(step)
        switch did {
        case .sent(let r):
            if Self.needsApp(step) { book.placed(sight) }; acted += 1; book.did(words); if !did.checked { sure = false }; if case .openURL = step { page = true }
            if case .type = step { typed = true; wrote.insert(sight.bundle) } else { typed = false }   // Hands only types into a real text field
            if case .key(let k) = step { sought = k == KeyPress(key: "f", command: true) } else { sought = false }
            switch step { case .click, .type: if let item { into = Rules.fields.contains(item.role) ? item : nil }; default: break }
            book.add(.action, did.checked ? .checked : .unverified, "\(words): \(r)" + ((item?.nth ?? 0) > 0 ? ". It was picture \(item!.nth) on the screen." : "")); log?(kind, did.checked ? .done : .uncertain, "\(name): \(did.checked ? "checked" : "sent, result not confirmed")", look == nil ? nil : app, now - began)
            return .ok
        case .unsure(let r):
            if Self.needsApp(step) { book.placed(sight) }; acted += 1; sure = false; book.did(words + " (not confirmed)"); if case .type = step { wrote.insert(sight.bundle) }
            book.add(.action, .unsure, "\(words): \(r)"); log?(kind, .uncertain, name + ": not sure", app, now - began)
            if commanded { end(t, .waiting, r); return .over }
            return .replan   // look again before anything else; never repeated blindly
        case .refused(let r):
            Diary.note("action", "\(name) refused: \(r)", bad: true)
            book.add(.action, .checked, "Not done: \(words). \(r)"); log?(kind, .refused, name + ": nothing sent", app, now - began)
            if commanded { end(t, .waiting, r); return .over }
            if r.contains("macOS has not allowed") || r.contains("yourself") { pause(t, r); return .over }
            return .replan
        case .taken(let r):
            // Never planned again on its own: the person is using the Mac, so wait for Continue.
            book.add(.action, .unsure, "\(words): \(r)"); log?(kind, .uncertain, name + ": you took over", app, now - began)
            if commanded, !Self.harmless(step) || (redo?.count ?? 0) > 1 { request = ""; redo = nil }   // part of it may have happened, so Continue must not run it again
            pause(t, r.replacingOccurrences(of: "You used the mouse or keyboard, so riftdrive stepped back.", with: takeover())); return .over
        case .bumped:
            // The owner took the mouse on the way to the target. That click is dropped for good. Nothing had been pressed.
            book.add(.action, .checked, "Not done: \(words). The owner moved the mouse first, so nothing was pressed. Look at the newest SCREEN before choosing again.")
            log?(kind, .stopped, name + ": you had the mouse, nothing sent", app, now - began)
            guard await yield(1.2, t) else { return .over }
            // A resting mouse in the same window means "go on". Another window in front means the owner is doing something else, and that is not read unasked.
            guard look == nil || target?.processIdentifier == look?.pid else { pause(t, "You moved to another window, so riftdrive stopped using the mouse. Go back to \(app) and press Continue."); return .over }
            if commanded {
                guard look == nil else { guard let n = await see(t, forClaude: false) else { return .over }; return await perform(step, n, t, commanded: true) }
                end(t, .waiting, "You had the mouse, so the pointer was not moved."); return .over
            }
            return .replan
        case .stopped: return .over
        }
    }
    /// A line of riftdrive's own menu. The owner's request has to be about that menu, and a plain click is all there is.
    private func mine(_ s: Step, _ i: Item?) -> Did {
        guard case .click(_, false, 1, let held) = s, held.isEmpty, let i else { return .refused("In riftdrive's own menu only a plain click works.") }
        guard Outside.asksMine(request) else { return .refused("The owner did not ask for a change in riftdrive's menu.") }
        guard i.enabled else { return .refused("That line is gray now. " + i.value) }
        return useOwn?(i) ?? .refused("That line is not there any more.")
    }
    private static func points(_ s: Step) -> Bool { switch s { case .click, .move, .drag, .scroll: return true; default: return false } }
    /// Stands back until the owner's hand has rested for `rest` seconds. False when it paused instead: something was clicked or typed, or the mouse stayed in use.
    private func yield(_ rest: Double, _ t: StopToken) async -> Bool {
        if away { pause(t, takeover()); return false }   // the owner is back
        yielding = true; marker.hide(); set(.looking, ""); Diary.note("action", "the owner has the mouse, waiting until it rests")
        let h = hand, ok = await onLane { h.quiet(rest, t) }
        if token === t || token == nil { yielding = false; onChange?() }
        guard token === t, t.live else { return false }
        if !ok || Hands.pressed(Hands.presses() &- ownPresses, since: baseline) { pause(t, takeover()); return false }
        movedAt = h.moves(); return true
    }
    /// Looks again and finds the same controls there. nil when one is gone or, with `place`, when the page, the window or the caret changed.
    private func again(_ l: Look, _ a: inout Item?, _ b: inout Item?, _ t: StopToken, place: Bool) async -> Look? {
        let caret = into, was = typed, shot = [a, b].contains { $0?.role == "text in picture" }
        guard let n = await see(t, forClaude: false, pictures: shot, always: shot) else { return nil }
        into = caret; typed = was
        guard n.sight.bundle == l.sight.bundle, !place || (Recheck.place(l.sight, n.sight) && Recheck.caret(l.sight, n.sight)) else { return nil }
        func find(_ i: Item) -> Item? { Recheck.find(i, in: n.sight, before: l.sight) { x, y in if let p = l.parts[x.ref], let q = n.parts[y.ref] { return CFEqual(p, q) }; return false } }
        if let i = a { guard let f = find(i) else { return nil }; a = f }
        if let i = b { guard let f = find(i) else { return nil }; b = f }
        return n
    }
    /// The target is not there any more. A second time the owner does it, because the click on the answer is what closes a menu.
    private func gone(_ words: String, _ t: StopToken, commanded: Bool, approved: Bool) -> Next {
        let n = (lapsed[words] ?? 0) + 1; lapsed[words] = n
        Diary.note("action", "the target \(approved ? "changed while the question was open" : "was gone or changed before the step"), nothing done", bad: true)
        book.add(.app, .checked, approved ? "Not done: \(words). The owner said yes, but the page or control had changed by then, and an open menu closes when the question is answered. That yes is used up. Look at the newest SCREEN and choose again, if possible with a menu bar command or key instead of a menu that closes."
                                          : "Not done: \(words). The page or control is another one now, or no longer on the screen. Look at the newest SCREEN and choose again.")
        if commanded { end(t, .waiting, "That is no longer on the screen, so nothing was done."); return .over }
        // In Go nothing is asked, so it may simply look and choose again a few times before it gives up.
        if n >= (mode == .ask ? 2 : 4) { pause(t, "\(words): it was gone before I could do it, \(n == 2 ? "twice" : "\(n) times"). Nothing was clicked. Please do that one step yourself, then press Continue."); return .over }
        return .replan
    }
    private func takeover() -> String {
        if let who = intruder?() { return "\(who) used the mouse or keyboard, so riftdrive stepped back. Let only one of them control the Mac at a time." }
        return "The mouse or keyboard was used, so riftdrive stepped back."
    }
    private static func harmless(_ s: Step) -> Bool { switch s { case .wait, .scroll, .nudge, .menuBar: return true; default: return false } }
    private static func kind(_ s: Step) -> (HistoryKind, String) {
        switch s {
        case .click: return (.pointer, "Click"); case .move: return (.pointer, "Move"); case .drag: return (.pointer, "Drag"); case .scroll: return (.pointer, "Scroll")
        case .type: return (.keyboard, "Typing"); case .key: return (.keyboard, "Key press"); case .menu: return (.shortcut, "Menu command")
        case .openApp: return (.shortcut, "Open app"); case .openURL: return (.shortcut, "Open web address"); case .quitApp: return (.shortcut, "Quit app"); case .wait: return (.shortcut, "Wait"); case .nudge: return (.pointer, "Move"); case .menuBar: return (.shortcut, "Read menu bar")
        }
    }
    private func act(_ s: Step, _ a: Item?, _ b: Item?, _ look: Look?, _ t: StopToken) async -> Did {
            switch s {
        case .wait(let n, let still):
            // Only the app that was just read for this step is looked at again, and nothing of it is sent or kept.
            guard still, let look, look.pid != 0, target?.processIdentifier == look.pid, let app = target else {
                for _ in 0..<Int(n * 10) { guard t.live else { return .stopped }; try? await Task.sleep(nanoseconds: 100_000_000) }
                return .sent("Waited")
            }
            let pid = look.pid, name = app.localizedName ?? "", bundle = app.bundleIdentifier ?? "", began = now
            var w = Waiting(look.sight.digest), next = Waiting.every
            while now - began < n {
                guard t.live else { return .stopped }; try? await Task.sleep(nanoseconds: 100_000_000)
                guard now - began >= next else { continue }; next += Waiting.every
                let d = await onLane { Eyes.look(pid: pid, app: name, bundle: bundle, words: [], token: t) }.sight.digest
                guard t.live else { return .stopped }
                if w.seen(d, at: now - began) { Diary.note("task", String(format: "wait ended early: %.1f of %.0f s", now - began, n)); return .sent(Waiting.report(now - began, of: n, early: true, changed: true)) }
            }
            Diary.note("task", String(format: "wait lasted all %.0f s: ", n) + (w.changed ? "the screen was still changing" : "nothing visible changed")); return .sent(Waiting.report(n, of: n, early: false, changed: w.changed))
        case .openApp(let name): return await launch(name, t)
        case .quitApp(let name): return await quit(name, t)
        case .nudge(let n): return await onLane { Hands.nudge(n, t) }
        case .openURL(let u, let name):
            guard let name else { return NSWorkspace.shared.open(u) ? .sent("Asked macOS to open it") : .refused("macOS would not open that address.") }
            guard let at = Self.app(name) else { return .refused("No app named “\(name.prefix(40))” was found.") }
            let ok: Bool = await withCheckedContinuation { c in NSWorkspace.shared.open([u], withApplicationAt: at, configuration: NSWorkspace.OpenConfiguration()) { app, _ in c.resume(returning: app != nil) } }
            return ok ? .sent("Asked \(name) to open it") : .refused("macOS would not open that address there.")
        default: break
        }
        guard let look else { return .refused("No app was read.") }
        let map = KeyMap.current(), find = sought, spare = sought ? Rules.searchField(look.sight) : nil
        return await onLane {
            switch s {
            case .click(_, let right, let count, let h): return a.map { Hands.click($0, look, right: right, count: count, holding: Hands.flags(h), t) } ?? .refused("No target.")
            case .move: return a.map { Hands.move($0, look, t) } ?? .refused("No target.")
            case .drag(_, _, let h): if let a, let b { return Hands.drag(a, b, look, holding: Hands.flags(h), t) }; return .refused("No target.")
            case .type(let text, _): return Hands.type(text, into: a, find: find, spare: spare, look, t)
            case .key(let k): return Hands.key(k, map, look, t)
            case .scroll(_, let x, let y): return Hands.scroll(a, x, y, look, t)
            case .menu(let p): return Hands.menu(p, look, t)
            default: return .refused("Not supported.")
            }
        }
    }
    static func app(_ name: String) -> URL? {
        let want = name.lowercased().replacingOccurrences(of: ".app", with: "")
        var url = NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == want }?.bundleURL
        if url == nil {
            for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"] {
                if let hit = (try? FileManager.default.contentsOfDirectory(atPath: dir))?.first(where: { $0.lowercased() == want + ".app" }) { url = URL(fileURLWithPath: dir + "/" + hit); break }
            }
        }
        return url
    }
    /// The same as choosing Quit in the app: it can still ask about unsaved work. Never forced.
    private func quit(_ name: String, _ t: StopToken) async -> Did {
        let want = name.lowercased().replacingOccurrences(of: ".app", with: "")
        let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && ($0.localizedName?.lowercased() == want || $0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == want) }
        guard !open.isEmpty else { return .sent("It was not open") }
        for a in open {
            if let why = Rules.blocked(a.bundleIdentifier ?? "", own: own) { return .refused(why) }
            guard t.live else { return .stopped }
            guard a.terminate() else { return .refused("macOS would not ask it to quit.") }
        }
        // Four seconds, not fifteen: an app that has not quit by then is nearly always asking about unsaved work, and the next look shows that question.
        for _ in 0..<40 { if open.allSatisfy(\.isTerminated) { return .sent(Did.quit) }; guard t.live else { return .unsure("Stopped while it was quitting.") }; try? await Task.sleep(nanoseconds: 100_000_000) }
        return .unsure("\(name) has not quit after 4 s. It may be asking about unsaved work, or still be closing. Look at SCREEN.")
    }
    private func launch(_ name: String, _ t: StopToken) async -> Did {
        let url = Self.app(name)
        guard let url else { return .refused("No app named “\(name.prefix(40))” was found.") }
        let setup = NSWorkspace.OpenConfiguration(); setup.activates = true
        let pid: pid_t = await withCheckedContinuation { c in NSWorkspace.shared.openApplication(at: url, configuration: setup) { app, _ in c.resume(returning: app?.processIdentifier ?? 0) } }
        guard pid != 0 else { return .refused("macOS would not open that app.") }
        for _ in 0..<50 { guard t.live else { return .stopped }; if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { try? await Task.sleep(nanoseconds: 400_000_000); return .sent(Did.front) }; try? await Task.sleep(nanoseconds: 100_000_000) }
        return .unsure("It opened, but did not come to the front.")
    }
}
