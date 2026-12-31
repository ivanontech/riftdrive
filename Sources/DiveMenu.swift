import Cocoa

// One menu for everything that is not Talk or Stop. The arrow opens it, and the same menu
// sits in the menu bar as "Assistant", so nothing exists only behind the arrow.
// The round menu.

/// Read each time the menu opens, so every item reflects the moment.
struct DiveMenuFacts {
    var useGrok = false, grok = 0, spend = "", reads = false, keyed: KeyMaker?, keyReady: Set<KeyMaker> = [], keyModel: [KeyMaker: String] = [:]
    var claude = "", draft = false, watching = false, screenBusy = false, live = false, working = false, voiceDetail = "", movie = false
    var handsFree = false, mode = 0, readAny = false, tone = 0, model = "", used = "", useGPT = false, stricter = false, isolate = false, useOwn = false, ownModel = "", ownPlace = "", ownControl = false, replySize = 18.0, replyBack = 0, gpt = OpenAIClient.State.off, gptEmail = "", gptModels: [OpenAIRules.Model] = [], gptModel = "", tasks: [(id: Int, title: String, current: Bool)] = [], keeping = false, routines: [String] = [], sharing = false, remembered = 0
    /// Claude through Claude Code is the one in use.
    var plain: Bool { !useGPT && !useOwn && !useGrok && keyed == nil }
}
@MainActor struct DiveMenuHost {
    var facts: () -> DiveMenuFacts
    var watch, record: (ScreenScope) -> Void
    var showLog, deleteLog: () -> Void
    var write, useDraft, handsFree, read, showMovie, history, memory, mind, newTask, keepTasks, forgetTask, forgetAll, erase, connection, setup: () -> Void
    var runRoutine: (String) -> Void
    var openTask: (Int) -> Void
    var model: (String) -> Void
    var use: (Bool) -> Void
    var useOwn, ownSetup, grok, grokOut, spend, reads, readView, hand, strict, isolate, micMode: () -> Void
    var replySize: (Double) -> Void
    var replyBack: (Int) -> Void
    var gptModel: (String) -> Void
    var gptIn, gptOut: () -> Void
    var mode: (Int) -> Void
    var readAny: () -> Void
    var tone: (Int) -> Void
    var share: () -> Void
    var useKey, setKey: (KeyMaker) -> Void
    var updates: () -> Void = {}
}

@MainActor final class DiveMenu: NSObject, NSMenuDelegate {
    /// TO-FILL (donate): the page the owner chooses, https only. nil shows the item gray, so nobody can pay to a wrong place.
    static let donate: URL? = nil
    private let host: DiveMenuHost
    init(_ host: DiveMenuHost) { self.host = host }

    /// For the arrow.
    func make() -> NSMenu { let m = NSMenu(title: "Assistant"); fill(m); return m }
    /// For the menu bar: refilled each time it opens.
    func attach(to bar: NSMenu, at index: Int) {
        let top = NSMenuItem(), m = NSMenu(title: "Assistant")
        m.delegate = self; top.submenu = m; fill(m); bar.insertItem(top, at: min(index, bar.numberOfItems))
    }
    func menuNeedsUpdate(_ m: NSMenu) { fill(m) }

    private func fill(_ m: NSMenu) {
        let f = host.facts()
        m.removeAllItems(); m.autoenablesItems = false
        @discardableResult func add(_ title: String, _ symbol: String = "", on: Bool = true, tick: Bool = false, to menu: NSMenu? = nil, _ job: @escaping () -> Void) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: ""); i.target = self; i.representedObject = Job(job); i.isEnabled = on; i.state = tick ? .on : .off
            if !symbol.isEmpty { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            (menu ?? m).addItem(i); return i
        }
        @discardableResult func sub(_ title: String, _ symbol: String, _ build: (NSMenu) -> Void) -> NSMenuItem {
            let s = NSMenu(title: title); s.autoenablesItems = false; build(s)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: ""); holder.submenu = s; holder.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); m.addItem(holder); return holder
        }
        add("Type…", "keyboard", host.write)
        if f.draft { add("Use Spoken Draft", "text.quote", host.useDraft) }
        let free = add("Hands-Free", tick: f.handsFree, host.handsFree); free.subtitle = "Sends what you say without pressing Send"; if !f.voiceDetail.isEmpty { free.toolTip = f.voiceDetail }
        add("Stricter While Others Talk", tick: f.stricter, host.strict).subtitle = "Fewer TV mistakes, but more of your requests are missed"
        sub("Background Sound", "waveform.badge.minus") { s in
            add("Reduce It With macOS (Try It)", tick: f.isolate, to: s, host.isolate).subtitle = "Other sound may get quieter while Talk is on"
            add("Choose Voice Isolation…", on: f.isolate && f.live, to: s, host.micMode).subtitle = f.isolate ? "While Talk is on. Opens the macOS microphone menu" : "Turn the first one on, then press Talk"
        }.subtitle = f.isolate ? "Reduced by macOS" : "Off"
        let modes = ["Off, Chat Only", "Ask Before Each Step", "Go, No Questions Before Steps"]
        sub("Use This Mac", "cursorarrow.motionlines") { s in
            for (n, t) in modes.enumerated() { add(t, tick: f.mode == n, to: s) { [host] in host.mode(n) } }
            s.addItem(.separator()); add("Read Any App During Tasks", tick: f.readAny, to: s, host.readAny)
        }.subtitle = modes.indices.contains(f.mode) ? modes[f.mode] : ""
        m.addItem(.separator())
        add("New Task", "square.and.pencil", on: !f.live, host.newTask)
        add("This Task's Use", "gauge.with.dots.needle.33percent", host.spend).subtitle = f.spend
        sub("Tasks", "checklist") { s in
            for t in f.tasks.reversed().prefix(15) { add(t.title, on: !f.live, tick: t.current, to: s) { [host] in host.openTask(t.id) } }
            if !f.tasks.isEmpty { s.addItem(.separator()) }
            add("Review Conversations…", to: s, host.memory)
            add("Keep Tasks After Quitting", tick: f.keeping, to: s, host.keepTasks)
            s.addItem(.separator())
            add("Erase Typed Text and Drafts", on: !f.live, to: s, host.erase)
            add("Forget This Task", on: !f.live, to: s, host.forgetTask)
            add("Forget All Tasks…", on: !f.live, to: s, host.forgetAll)
        }
        sub("Memory", "brain") { s in
            add("What You Asked Me to Remember…", to: s, host.mind)
            add("Learn by Itself", tick: !UserDefaults.standard.bool(forKey: "learn.off"), to: s) { UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "learn.off"), forKey: "learn.off") }.subtitle = "Asks your assistant once more, after some tasks"
            add("Send Along With Requests", tick: f.sharing, to: s, host.share).subtitle = f.sharing ? "Your assistant gets what is remembered here" : "Kept on this Mac"
            if !f.routines.isEmpty { s.addItem(NSMenuItem.sectionHeader(title: "Run a Routine")) }
            for r in f.routines.prefix(20) { add(r, on: !f.working, to: s) { [host] in host.runRoutine(r) } }
        }.subtitle = f.remembered == 0 ? "Say “remember that…”" : "\(f.remembered) kept on this Mac"
        m.addItem(.separator())
        sub("Text Color", "circle.lefthalf.filled") { s in
            for (n, w) in ["Automatic", "White on Dark", "Black on Light"].enumerated() { add(w, tick: f.tone == n, to: s) { [host] in host.tone(n) } }
        }.subtitle = f.tone == 0 ? "Bar: dark, unless Watch shows a light page. Replies: like macOS" : "Your choice, on any background"
        sub("Reply Background", "rectangle.dashed") { s in
            for (n, w) in ReplyPanel.backs.enumerated() { add(w, tick: f.replyBack == n, to: s) { [host] in host.replyBack(n) } }
        }.subtitle = f.replyBack == 0 ? "See-through; its shade follows the page. Needs no Watch" : ReplyPanel.backs[f.replyBack]
        sub("Reply Text Size", "textformat.size") { s in
            for (w, v) in ReplyPanel.sizes { add(w, tick: f.replySize == v, to: s) { [host] in host.replySize(v) } }
        }
        sub("Watch", "eye") { s in
            add("Entire Display", on: !f.screenBusy, to: s) { [host] in host.watch(.display) }
            add("A Window…", on: !f.screenBusy, to: s) { [host] in host.watch(.window) }
        }
        if f.watching { add("Read Its Text", "text.viewfinder", host.read) }
        sub("Record", "record.circle") { s in
            add("Entire Display", on: !f.screenBusy, to: s) { [host] in host.record(.display) }
            add("A Window…", on: !f.screenBusy, to: s) { [host] in host.record(.window) }
        }
        if f.movie { add("Show Last Recording", "film", host.showMovie) }
        m.addItem(.separator())
        add("History", "clock", host.history)
        sub("Diagnostics", "stethoscope") { s in
            add("Show Log in Finder", to: s, host.showLog).subtitle = "Times and errors only, never your words"
            add("Delete Log", to: s, host.deleteLog)
            s.addItem(.separator())
            add("Check Taking Over…", on: !f.live, to: s, host.hand).subtitle = "Does macOS see your own click? Takes 10 seconds"
            add("Developer: Offer What It Read", tick: f.reads, to: s, host.reads).subtitle = "Optional. Stays on this Mac"
            if f.reads { add("Show What It Read…", to: s, host.readView) }
        }
        m.addItem(.separator())
        let claude = sub("Claude", "bubble.left.and.bubble.right") { s in
            add("Use Claude", on: !f.working, tick: f.plain, to: s) { [host] in host.use(false) }
            s.addItem(NSMenuItem.sectionHeader(title: "Model"))
            for (t, v) in [("Claude Code Decides", ""), ("Haiku, fastest", "haiku"), ("Sonnet", "sonnet"), ("Opus", "opus")] { add(t, tick: f.model == v, to: s) { [host] in host.model(v) } }
            if f.plain { used(s) }
            s.addItem(.separator()); add("Connection…", to: s, host.connection)
            keys(.anthropic, s)
        }
        func keys(_ m: KeyMaker, _ s: NSMenu) {
            s.addItem(.separator()); s.addItem(NSMenuItem.sectionHeader(title: "API Key"))
            if f.keyReady.contains(m) { add("Use \(m.name)", on: !f.working, tick: f.keyed == m, to: s) { [host] in host.useKey(m) }.subtitle = (f.keyModel[m] ?? "") + ", billed to your key"; if f.keyed == m { used(s) } }
            add(f.keyReady.contains(m) ? "Change or Remove API Key…" : "Set Up an API Key…", on: !f.working, to: s) { [host] in host.setKey(m) }
        }
        func used(_ s: NSMenu) { let i = NSMenuItem(title: f.used.isEmpty ? "Actual model: shown after the next reply" : "Last reply: \(f.used)", action: nil, keyEquivalent: ""); i.isEnabled = false; s.addItem(i) }
        let words = f.claude.replacingOccurrences(of: "Claude: ", with: ""); claude.subtitle = f.keyed == .anthropic ? "Your API key" : f.plain && !f.used.isEmpty ? f.used : words.prefix(1).uppercased() + words.dropFirst()
        sub("ChatGPT", "circle.hexagongrid") { s in
            switch f.gpt {
            case .off: add("Set Up ChatGPT…", to: s, host.gptIn)
            case .signingIn: add("Finish in Your Browser…", to: s, host.gptIn)
            case .ready, .noPlan:
                if f.gpt == .ready {
                    add("Use ChatGPT", on: !f.working, tick: f.useGPT, to: s) { [host] in host.use(true) }
                    s.addItem(NSMenuItem.sectionHeader(title: "Model"))
                    for g in f.gptModels { add(g.name, tick: f.gptModel == g.id, to: s) { [host] in host.gptModel(g.id) } }
                    if f.gptModels.isEmpty, !f.gptModel.isEmpty { add(f.gptModel, on: false, tick: true, to: s) {} }
                    if f.useGPT { used(s) }
                } else { add("Allow Plan Use…", to: s, host.gptIn) }
                s.addItem(.separator())
                add("Manage Usage…", to: s) { if let u = URL(string: "https://chatgpt.com/settings/usage") { NSWorkspace.shared.open(u) } }
                add("Disconnect ChatGPT", to: s, host.gptOut)
            }
            keys(.openai, s)
        }.subtitle = f.keyed == .openai ? "Your API key" : f.gpt == .off ? "Not connected" : f.gpt == .signingIn ? "Signing in" : f.gpt == .noPlan ? "Plan use is off" : f.useGPT && !f.used.isEmpty ? f.used : f.gptEmail
        sub("Grok", "sparkles") { s in
            add(f.grok == 0 ? "Set Up…" : f.grok == 1 ? "Sign In…" : "Use Grok", on: !f.working, tick: f.useGrok, to: s, host.grok)
            if f.useGrok { used(s) }
            if f.grok == 2 { s.addItem(.separator()); add("Stop Using Grok", on: !f.working, to: s, host.grokOut) }
        }.subtitle = f.grok == 0 ? "Through xAI's Grok Build" : f.grok == 1 ? "Not signed in" : f.useGrok && !f.used.isEmpty ? f.used : "Signed in, not checked yet"
        sub("Your Own Model", "cpu") { s in
            if !f.ownPlace.isEmpty {
                add("Use \(f.ownModel)", on: !f.working, tick: f.useOwn, to: s, host.useOwn).subtitle = "On \(f.ownPlace)" + (f.ownControl ? "" : ", chat only recommended")
                s.addItem(.separator())
            }
            add(f.ownPlace.isEmpty ? "Set Up…" : "Change or Remove…", on: !f.working, to: s, host.ownSetup)
        }.subtitle = f.ownPlace.isEmpty ? "Any compatible server" : f.ownModel
        add("Setup & Permissions…", "gearshape", host.setup)
        add("Check for Updates…", "arrow.down.circle", host.updates)
        let gift = add("Donate…", "heart", on: Self.donate != nil) { if let u = Self.donate { NSWorkspace.shared.open(u) } }
        gift.subtitle = Self.donate == nil ? "Placeholder: no donation page chosen yet" : "Opens \(Self.donate?.host ?? "") in your browser. Optional"
        m.addItem(.separator())
        let quit = NSMenuItem(title: "Quit riftdrive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""); quit.isEnabled = true; m.addItem(quit)
    }
    /// Each item carries its own action, so refilling one copy of the menu cannot change what an open copy does.
    private final class Job: NSObject { let go: () -> Void; init(_ go: @escaping () -> Void) { self.go = go } }
    @objc private func run(_ i: NSMenuItem) {
        // How it was chosen, not which: task names are the owner's own words.
        let e = NSApp.currentEvent?.type
        Diary.note("menu", "item chosen by " + (e == .keyDown || e == .keyUp ? "keyboard" : e == .leftMouseUp || e == .leftMouseDown || e == .rightMouseUp ? "mouse" : "other (\(e?.rawValue ?? 0))"))
        (i.representedObject as? Job)?.go()
    }
}
