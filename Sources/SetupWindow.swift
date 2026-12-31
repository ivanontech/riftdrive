import Cocoa
import SwiftUI

// Setup: what each click does. The look is in SetupView.swift, the wording in SetupModel.swift.
// Permission requests go only through PermissionGuide.press(), the connection only through
// SetupHost, and both only from a click: never on opening, on a page change or on a timer.

/// The app's side. Getters must never prompt.
@MainActor struct SetupHost {
    var claude: () -> ClaudeFacts
    var connect: (_ path: String, _ signIn: Bool) -> Void   // empty path: find it automatically
    var stopClaude: () -> Void
    var disconnect: () -> Void
    var tryScreen: (ScreenScope) -> String?          // opens the macOS picker for watching; returns a problem, or nil
    var sample: () -> ScreenSample
    var endTry: () -> Void                // stop watching and drop the picture
    var stopKeys: () -> String?           // the working Stop shortcut, or nil if it is not registered
    var shortcuts: () -> Void
    var gpt: () -> GPTFacts
    var gptAct: (SetupPage.Action) -> Void
    var closed: () -> Void
}

@MainActor final class SetupWindow: NSObject, NSWindowDelegate {
    private static let store = "OpenDive.setup.v1"
    /// Read once, when the app opens. Tells "just allowed" from "allowed for a while and still blocked".
    static let axAtOpen = AXIsProcessTrusted()
    /// The file name and folder, because System Settings lists this copy by its file name, such as "riftdrive 2".
    private static let copy = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
    private static let folder: String = { let f = Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent; return ["Applications", "Downloads", "Desktop", "Documents"].contains(f) ? f : "" }()
    private let guide: PermissionGuide, host: SetupHost, view = SetupState()
    private(set) var saved = SetupSaved()
    private var tried = ScreenTry.none, note = "", path = "", beside = false, pick: Bool?, placed: NSPoint?, window: NSWindow?
    private var page = SetupPage(title: ""), changedAt = 0.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(guide: PermissionGuide, host: SetupHost) {
        self.guide = guide; self.host = host
        super.init()
        if let d = UserDefaults.standard.data(forKey: Self.store), let s = try? JSONDecoder().decode(SetupSaved.self, from: d) { saved = s }
    }

    /// Opening requests nothing. Pass a step to go straight there, for example when Talk finds the microphone off.
    func show(_ step: SetupStep? = nil) {
        if window == nil { build(); window?.center() }
        if let step { saved.walking = false; go(step) }
        guide.onChange = { [weak self] in self?.refresh() }
        changedAt = now
        guide.begin(); refresh()
        Front.show(window)
    }
    var visible: Bool { window?.isVisible == true }
    /// Wire to Stop. The window stays open; only a running try ends.
    func stopped() {
        guard tried.running else { return }
        tried = .none; note = "Stopped."; refresh()
    }
    /// Call when the connection changes, so the page need not wait for the next one-second check.
    func changed() { refresh() }
    func windowWillClose(_ n: Notification) {
        if tried.running { tried = .none; host.endTry() }
        guide.onChange = nil; guide.end(); beside = false; window?.level = .normal; page.steps = []
        // Closed in the middle of the walk: come back to this page. Otherwise it does not reopen by itself.
        if !saved.walking { saved = SetupSaved(finished: true) }
        save(); host.closed()
    }

    private func go(_ s: SetupStep) { saved.step = s; pick = nil; note = ""; if s == .list { saved.walking = false }; save() }
    private func save() { if let d = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(d, forKey: Self.store) } }
    private func forward(skippingTalk: Bool = false) {
        let next = skippingTalk ? .act : SetupModel.after(saved.step, guide.snapshot)
        if saved.walking {
            if next == .list { saved.finished = true }
            go(next)
        } else { go(saved.step == .speech && next == .microphone ? .microphone : .list) }   // Talk is the only item with two pages
        refresh()
    }
    /// From 27.3 an app can be allowed for some apps or for the whole Mac, and the usual check says yes to both.
    /// Reads only; it never asks. The result is macOS's advice, not proof that an action will work.
    private var wholeMac: Bool {
        if #available(macOS 27.3, *) { return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications] as CFDictionary) }
        return AXIsProcessTrusted()
    }

    private func refresh() {
        guard window != nil else { return }
        let was = tried
        tried = tried.next(host.sample(), at: now)
        if tried != was {
            if !tried.running && tried != .none { host.endTry() }
            if tried == .none { note = "Nothing was picked." }
        }
        let s = guide.snapshot
        var p: SetupPage
        switch saved.step {
        case .list:
            p = SetupPage(title: saved.finished ? "Setup" : "Set Up riftdrive", button: saved.finished ? "Done" : "Get Started", skip: saved.finished ? "" : "Not Now")
            p.help = "You can take back a permission at any time in System Settings › Privacy & Security."
        case .claude: p = SetupModel.claude(host.claude())
        case .chatgpt: p = SetupModel.chatgpt(host.gpt())
        case .speech: p = SetupModel.speech(s.speech, guide.asked)
        case .microphone: p = SetupModel.microphone(s.microphone, guide.asked)
        case .see: p = SetupModel.see(s.screen, guide.asked, tried)
        case .act: p = SetupModel.act(s.accessibility, s.posting, guide.asked, whole: wholeMac, pick: pick, axAtOpen: Self.axAtOpen, copy: Self.copy, folder: Self.folder)
        }
        if guide.busy { p.enabled = false; p.other = ""; p.skip = ""; p.help = guide.note.isEmpty ? "Waiting for macOS…" : guide.note }
        else if saved.step == .speech, !guide.note.isEmpty { p.help = guide.note + "\n" + p.help }
        else if !note.isEmpty { p.help = note + " " + p.help }
        if p.action != page.action || p.title != page.title || p.otherAction != page.otherAction { changedAt = now }
        let speak = p.title != page.title || p.state != page.state
        page = p; paint()
        if speak, let window, window.isVisible {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: p.state.isEmpty ? p.title : p.title + ". " + p.state, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    // MARK: clicks. A double click must not carry on into the next page's macOS question.

    private var settled: Bool { now - changedAt > 0.6 }
    private func tapped(_ t: SetupTap) {
        if case .shortcuts = t { host.shortcuts(); return }
        guard settled, !guide.busy else { return }
        switch t {
        case .main:
            if saved.step != .list { if page.enabled { run(page.action) } }
            else if saved.finished { window?.close() }
            else { saved.walking = true; go(.claude); refresh() }
        case .other: run(page.otherAction)
        case .skip: if saved.step == .list { window?.close() } else { forward(skippingTalk: saved.step == .speech) }   // no model, so no microphone question
        case .back: go(.list); refresh()
        case .scope(let all): pick = all; refresh()
        case .open(let a): go(a.first); refresh()
        case .shortcuts: break
        }
    }

    private func openControl() { if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(u) } }
    private func run(_ a: SetupPage.Action) {
        switch a {
        case .control: guide.press(.control); openControl(); refresh()   // asks macOS to list riftdrive, then shows that page
        case .controlSettings: openControl()
        case .next: forward()
        case .gptIn, .gptStop, .gptOut, .gptUse, .claudeKey, .gptKey: host.gptAct(a); refresh()
        case .permission(let k): note = ""; guide.press(k)
        case .tryScreen(let want):
            if let issue = host.tryScreen(want) { note = issue + "." } else { note = ""; tried = .picking }
            refresh()
        case .connect: host.connect(path, false); refresh()
        case .signIn: host.connect(path, true); refresh()
        case .stopClaude: host.stopClaude(); refresh()
        case .disconnect: host.disconnect(); refresh()
        case .findClaude: chooseClaude()
        case .quit: save(); NSApp.terminate(nil)
        }
    }
    // Only fills in the path. The existing signature check still decides whether it is used.
    private func chooseClaude() {
        guard let window else { return }
        let p = NSOpenPanel()
        p.message = "Choose the Claude Code file named “claude”."; p.prompt = "Use This File"
        p.canChooseDirectories = false; p.allowsMultipleSelection = false; p.resolvesAliases = false; p.showsHiddenFiles = true
        p.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated {
                guard let self, answer == .OK, let url = p.url else { return }
                self.path = url.path; self.host.connect(self.path, false); self.refresh()
            }
        }
    }

    // MARK: view

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 610), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "riftdrive Setup"; w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false; w.isRestorable = false; w.delegate = self
        view.tap = { [weak self] in self?.tapped($0) }
        let content = NSHostingView(rootView: SetupRoot(state: view)); content.sizingOptions = []   // the window keeps one size on every page
        w.contentView = content; window = w
    }
    /// The steps are for System Settings, so the guide sits next to that window and never on top of it.
    /// With no room on either side it goes behind. Once the owner drags it, it stays put. Reads window positions only.
    private func keepClear() {
        guard let w = window, w.isVisible, let top = NSScreen.screens.first?.frame.maxY else { return }
        if let p = placed, p != w.frame.origin { return }
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let s = list.first(where: { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }),
              let d = s[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d) else { return }
        let it = NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        guard let area = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: it.midX, y: it.midY)) })?.visibleFrame else { return }
        let y = max(area.minY, min(it.maxY - w.frame.height, area.maxY - w.frame.height))
        let spots = [it.minX - 12 - w.frame.width, it.maxX + 12].map { NSRect(x: $0, y: y, width: w.frame.width, height: w.frame.height) }.filter { $0.minX >= area.minX && $0.maxX <= area.maxX }
        let panel = Front.panel.flatMap { $0.isVisible ? $0.frame : nil } ?? .null
        if let spot = spots.first(where: { !$0.intersects(panel) }) ?? spots.first {
            w.level = .floating; if w.frame.origin != spot.origin { w.setFrameOrigin(spot.origin) }
        } else {
            w.level = .normal; if w.frame.intersects(it), let n = s[kCGWindowNumber as String] as? Int { w.order(.below, relativeTo: n) }
        }
        placed = w.frame.origin
    }
    private func paint() {
        let whole = wholeMac
        var walk: [SetupStep] = [], s = SetupStep.claude
        while s != .list && walk.count < 6 { walk.append(s); s = SetupModel.after(s, guide.snapshot) }
        let next = SetupScreen(step: saved.step, walking: saved.walking, finished: saved.finished, busy: guide.busy, page: page, rows: Ability.allCases.map {
            let f = SetupModel.fact($0, guide.snapshot, host.claude(), tried, whole: whole, axAtOpen: Self.axAtOpen, gpt: host.gpt())
            return SetupScreen.Row(ability: $0, state: f.text, tone: f.tone)
        }, stopKeys: host.stopKeys(), position: (walk.firstIndex(of: saved.step) ?? 0) + 1, total: walk.count)
        if beside != !page.steps.isEmpty { beside.toggle(); placed = nil; if !beside { window?.level = .normal } }
        if beside { keepClear() }
        if view.screen != next { view.screen = next }   // the page is read once a second; redraw only for news
    }
}
