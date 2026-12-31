import Cocoa

// Guided permission window. No Speech, AVFoundation or prompt APIs here: the live
// calls are in PermissionsLive.swift, so a test that leaves that file out cannot reach them.

enum MicState: Equatable { case notAsked, allowed, denied, restricted }
enum SpeechState: Equatable { case ready, downloading, needsDownload, unsupported }
enum Pane: Equatable { case screen, accessibility, microphone }

struct PermissionSystem {
    // Status getters. These must never prompt.
    var screen: () -> Bool
    var accessibility: () -> Bool
    var posting: () -> Bool
    var microphone: () -> MicState
    var speech: () async -> SpeechState
    // Actions. Only a click on a row button calls these.
    var requestScreen: () -> Void
    var requestAccessibility: () -> Void
    var requestPosting: () -> Void
    var requestMicrophone: () async -> Void
    var installSpeech: () async throws -> Void
    var openPane: (Pane) -> Void
}

struct PermissionModel {
    enum Kind: Int, CaseIterable { case speech, microphone, screen, control }
    enum Ask: Hashable { case speech, microphone, screen, accessibility, posting }
    enum Action: Equatable { case none, installSpeech, requestMicrophone, requestScreen, requestAccessibility, requestPosting, open(Pane) }
    // nil means not known yet ("Checking").
    struct Snapshot: Equatable {
        var screen: Bool?, accessibility: Bool?, posting: Bool?, microphone: MicState?, speech: SpeechState?
    }
    struct Row: Equatable {
        var kind: Kind, title: String, why: String, status: String, button: String
        var action: Action, enabled: Bool, note: String = "", recommended = false
    }
    static let header = "All four are optional and independent. Text questions need none of them."
    static let footer = "riftdrive cannot turn these on itself. Turn them off any time in System Settings. STOP does not change them."
    static let rebuilt = "Each new build of riftdrive may need this again."

    static func rows(_ s: Snapshot, asked: Set<Ask>) -> [Row] {
        var out = [speech(s.speech, asked), microphone(s.microphone, asked), screen(s.screen, asked), control(s.accessibility, s.posting, asked)]
        // Walk in order. Stop at the first row still checking so the hint does not jump.
        for i in out.indices {
            if out[i].status == "Checking" { break }
            if out[i].enabled && out[i].status != "On" { out[i].recommended = true; break }
        }
        return out
    }
    static func checking(_ k: Kind, _ title: String, _ why: String) -> Row {
        Row(kind: k, title: title, why: why, status: "Checking", button: "Wait", action: .none, enabled: false)
    }
    static func speech(_ s: SpeechState?, _ asked: Set<Ask>) -> Row {
        let t = "Speech model", w = "Turns your voice into text on this Mac."
        guard let s else { return checking(.speech, t, w) }
        switch s {
        case .ready: return Row(kind: .speech, title: t, why: w, status: "On", button: "Ready", action: .none, enabled: false)
        case .downloading: return Row(kind: .speech, title: t, why: w, status: "Downloading", button: "Downloading", action: .none, enabled: false, note: "macOS is downloading it.")
        case .needsDownload: return Row(kind: .speech, title: t, why: w, status: "Needs download", button: "Download…", action: .installSpeech, enabled: true,
                                        note: asked.contains(.speech) ? "Last download did not finish. You can try again." : "")
        case .unsupported: return Row(kind: .speech, title: t, why: w, status: "Not supported", button: "Unavailable", action: .none, enabled: false, note: "US English speech is not available here. Use text.")
        }
    }
    static func microphone(_ m: MicState?, _ asked: Set<Ask>) -> Row {
        let t = "Microphone", w = "Lets riftdrive hear you while Talk is on."
        guard let m else { return checking(.microphone, t, w) }
        let settings = Row(kind: .microphone, title: t, why: w, status: "Off", button: "Open Settings", action: .open(.microphone), enabled: true)
        switch m {
        case .allowed: return Row(kind: .microphone, title: t, why: w, status: "On", button: "Allowed", action: .none, enabled: false)
        case .restricted: return Row(kind: .microphone, title: t, why: w, status: "Blocked by policy", button: "Managed", action: .none, enabled: false, note: "This Mac's management blocks it.")
        case .denied: return settings
        case .notAsked:
            if asked.contains(.microphone) { var r = settings; r.status = "Not asked"; r.note = "No answer yet. Allow it in System Settings."; return r }
            return Row(kind: .microphone, title: t, why: w, status: "Not asked", button: "Allow…", action: .requestMicrophone, enabled: true)
        }
    }
    static func screen(_ on: Bool?, _ asked: Set<Ask>) -> Row {
        let t = "Screen", w = "Screen & System Audio Recording. Lets it read, watch or record what you choose."
        guard let on else { return checking(.screen, t, w) }
        if on { return Row(kind: .screen, title: t, why: w, status: "On", button: "Allowed", action: .none, enabled: false) }
        if asked.contains(.screen) {
            return Row(kind: .screen, title: t, why: w, status: "Off", button: "Open Settings", action: .open(.screen), enabled: true,
                       note: "If you allowed it, macOS may require quitting and reopening riftdrive. A second prompt about the window picker may follow.")
        }
        return Row(kind: .screen, title: t, why: w, status: "Off", button: "Allow…", action: .requestScreen, enabled: true, note: rebuilt)
    }
    static func control(_ ax: Bool?, _ post: Bool?, _ asked: Set<Ask>) -> Row {
        let t = "Keyboard and mouse", w = "Lets riftdrive type and click for tasks you give it."
        guard let ax, let post else { return checking(.control, t, w) }
        if ax && post { return Row(kind: .control, title: t, why: w, status: "On", button: "Allowed", action: .none, enabled: false) }
        let settings = Row(kind: .control, title: t, why: w, status: "Off", button: "Open Settings", action: .open(.accessibility), enabled: true)
        if !ax {
            if asked.contains(.accessibility) { var r = settings; r.note = "Turn on riftdrive under Accessibility."; return r }
            return Row(kind: .control, title: t, why: w, status: "Off", button: "Allow…", action: .requestAccessibility, enabled: true, note: rebuilt)
        }
        // Accessibility is on; only now ask for event posting.
        if asked.contains(.posting) { var r = settings; r.note = "Accessibility is on. Input posting is still off."; return r }
        return Row(kind: .control, title: t, why: w, status: "Off", button: "Allow input…", action: .requestPosting, enabled: true, note: "Accessibility is on. One more step.")
    }
}

@MainActor final class PermissionGuide: NSObject, NSWindowDelegate {
    let system: PermissionSystem
    var onChange: (() -> Void)?
    // Replaced only by tests. The default shows the download alert.
    var confirmDownload: () -> Bool = PermissionGuide.askDownload
    private(set) var snapshot = PermissionModel.Snapshot()
    private(set) var asked = Set<PermissionModel.Ask>()
    private(set) var busy = false, note = ""
    private var open = false, generation = 0, speechQuery = false
    private var timer: Timer?, window: NSWindow?
    private var views: [(status: NSTextField, note: NSTextField, next: NSTextField, button: NSButton)] = []
    private var message = NSTextField(labelWithString: "")

    init(system: PermissionSystem = .live) { self.system = system; super.init() }
    var visible: Bool { open }
    var rows: [PermissionModel.Row] { PermissionModel.rows(snapshot, asked: asked) }

    func show() {
        if window == nil { build() }
        begin()
        window?.center(); Front.show(window)
    }
    func close() { window?.close(); end() }   // close() fires windowWillClose; end() is idempotent.
    func windowWillClose(_ n: Notification) { end() }

    // Internal so tests can drive routing without a window. Requests nothing.
    func begin() {
        guard !open else { return }
        open = true; generation += 1
        refresh()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }
    func end() {
        guard open else { return }
        open = false; generation += 1; busy = false; speechQuery = false
        timer?.invalidate(); timer = nil
    }

    func refresh() {
        guard open else { return }
        snapshot.screen = system.screen(); snapshot.accessibility = system.accessibility()
        snapshot.posting = system.posting(); snapshot.microphone = system.microphone()
        if !speechQuery {
            speechQuery = true; let g = generation
            Task { @MainActor in
                let s = await self.system.speech()
                guard self.open, self.generation == g else { return }
                self.speechQuery = false
                if self.snapshot.speech != s { self.snapshot.speech = s; self.paint(); self.onChange?() }
            }
        }
        paint(); onChange?()
    }

    @objc func clicked(_ sender: NSButton) {
        guard let k = PermissionModel.Kind(rawValue: sender.tag) else { return }
        press(k)
    }
    // Acts only on the current row's own action, one at a time.
    func press(_ k: PermissionModel.Kind) {
        guard open, !busy, let row = rows.first(where: { $0.kind == k }), row.enabled else { return }
        note = ""
        let g = generation
        switch row.action {
        case .none: return
        case .open(let pane): system.openPane(pane)
        case .requestScreen: asked.insert(.screen); system.requestScreen()
        case .requestAccessibility: asked.insert(.accessibility); system.requestAccessibility()
        case .requestPosting:
            guard snapshot.accessibility == true else { return }
            asked.insert(.posting); system.requestPosting()
        case .requestMicrophone:
            asked.insert(.microphone); busy = true; paint()
            Task { @MainActor in
                await self.system.requestMicrophone()
                guard self.open, self.generation == g else { return }
                self.busy = false; self.refresh()
            }
            return
        case .installSpeech:
            guard confirmDownload(), open, generation == g else { return }
            asked.insert(.speech); busy = true; note = "Downloading from Apple…"; paint()
            Task { @MainActor in
                var failure = ""
                do { try await self.system.installSpeech() } catch { failure = "macOS said: \(SpeechFiles.reason(error))." }
                guard self.open, self.generation == g else { return }
                self.busy = false; self.note = failure; self.refresh()
            }
            return
        }
        refresh()
    }

    static func askDownload() -> Bool {
        let a = NSAlert()
        a.messageText = "Download the speech model from Apple?"
        a.informativeText = "macOS downloads and manages this shared model. It uses the network. riftdrive sends no audio."
        a.addButton(withTitle: "Download"); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "riftdrive   /   Permissions"; w.isReleasedWhenClosed = false; w.isRestorable = false; w.delegate = self
        let root = w.contentView!
        func put(_ v: NSView, _ x: Int, _ y: Int, _ wd: Int, _ h: Int) { v.frame = NSRect(x: x, y: y, width: wd, height: h); root.addSubview(v) }
        let head = NSTextField(wrappingLabelWithString: PermissionModel.header); head.font = .systemFont(ofSize: 13, weight: .semibold)
        put(head, 18, 382, 484, 24)
        for (i, k) in PermissionModel.Kind.allCases.enumerated() {
            let row = PermissionModel.rows(snapshot, asked: asked)[i], top = 372 - i * 82
            let box = NSBox(); box.boxType = .custom; box.borderWidth = 1; box.cornerRadius = 0; box.borderColor = .separatorColor; box.fillColor = .clear
            put(box, 12, top - 78, 496, 76)
            let title = NSTextField(labelWithString: row.title); title.font = .systemFont(ofSize: 13, weight: .semibold)
            let why = NSTextField(wrappingLabelWithString: row.why); why.textColor = .secondaryLabelColor
            let status = NSTextField(labelWithString: ""); status.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            let next = NSTextField(labelWithString: "NEXT"); next.font = .monospacedSystemFont(ofSize: 10, weight: .bold); next.textColor = .systemBlue
            let line = NSTextField(wrappingLabelWithString: ""); line.font = .systemFont(ofSize: 11); line.textColor = .secondaryLabelColor
            let b = NSButton(title: row.button, target: self, action: #selector(clicked(_:))); b.bezelStyle = .smallSquare; b.tag = k.rawValue
            put(title, 22, top - 24, 200, 18); put(next, 226, top - 23, 40, 16); put(status, 270, top - 23, 110, 16)
            put(why, 22, top - 44, 350, 18); put(line, 22, top - 74, 350, 28); put(b, 388, top - 52, 110, 32)
            views.append((status, line, next, b))
        }
        message.font = .systemFont(ofSize: 11); message.textColor = .secondaryLabelColor
        put(message, 18, 44, 484, 18)
        let foot = NSTextField(wrappingLabelWithString: PermissionModel.footer); foot.font = .systemFont(ofSize: 11)
        put(foot, 18, 8, 484, 32)
        window = w
    }

    private func paint() {
        guard window != nil else { return }
        for (i, row) in rows.enumerated() where i < views.count {
            let v = views[i]
            v.status.stringValue = row.status.uppercased()
            v.status.textColor = row.status == "On" ? .systemGreen : .labelColor
            v.note.stringValue = row.note
            v.next.isHidden = !row.recommended
            v.button.title = row.button
            v.button.isEnabled = row.enabled && !busy
            v.button.bezelColor = row.recommended ? .systemBlue : nil
        }
        message.stringValue = busy && note.isEmpty ? "Waiting for macOS…" : note
    }
}
