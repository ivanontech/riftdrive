import Cocoa
import Carbon.HIToolbox

// Global shortcuts for riftdrive's own buttons, and nothing else. No event tap, no
// posted input, no permission. A shortcut never confirms a control action: those
// handlers still need a real click inside their own button.
// The registering calls are in HotKeysLive.swift so a check that omits it cannot reach them.

enum HotKeyJob: UInt32, CaseIterable, Sendable {
    case stop = 1, show = 2, talk = 3
    var title: String { ["Stop everything", "Show riftdrive", "Talk"][Int(rawValue) - 1] }
    var note: String {
        ["Works while another app is in front", "Brings the window forward", "Off until you set it. Never accepts a permission prompt"][Int(rawValue) - 1]
    }
}

/// A virtual key plus Carbon modifiers. `label` is only for display.
struct Chord: Codable, Equatable, Sendable {
    var code: UInt32, mods: UInt32, label: String
    static let command = UInt32(cmdKey), option = UInt32(optionKey), control = UInt32(controlKey), shift = UInt32(shiftKey)
    static let known = command | option | control | shift
    // Not Control-Option-Command-Period: Apple uses that for "increase contrast".
    static let defaultStop = Chord(code: UInt32(kVK_ANSI_Period), mods: control | shift | command, label: ".")

    var text: String {
        (mods & Chord.control != 0 ? "⌃" : "") + (mods & Chord.option != 0 ? "⌥" : "") +
        (mods & Chord.shift != 0 ? "⇧" : "") + (mods & Chord.command != 0 ? "⌘" : "") + String(label.prefix(8))
    }
    func sameKeys(_ b: Chord) -> Bool { code == b.code && mods == b.mods }

    static func mods(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        (flags.contains(.command) ? command : 0) | (flags.contains(.option) ? option : 0) |
        (flags.contains(.control) ? control : 0) | (flags.contains(.shift) ? shift : 0)
    }
    static func label(_ code: UInt32, _ typed: String?) -> String? {
        let named: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
            kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        if let n = named[Int(code)] { return n }
        guard let t = typed, t.count == 1, let s = t.unicodeScalars.first, s.value > 32, s.value != 127, !(0xE000...0xF8FF).contains(s.value) else { return nil }
        return t.uppercased()
    }

    /// nil means usable. `system` is nil when macOS would not list its shortcuts.
    func problem(for job: HotKeyJob, others: [HotKeyJob: Chord], system: [Chord]?) -> String? {
        if code > 127 || mods & ~Chord.known != 0 || label.isEmpty { return "That key can't be used" }
        if mods & Chord.command == 0 || mods & (Chord.control | Chord.option) == 0 { return "Hold ⌘ and either ⌃ or ⌥" }
        if mods & Chord.control != 0 && mods & Chord.option != 0 { return "⌃⌥ together belongs to VoiceOver and display contrast" }
        if code == UInt32(kVK_Escape) && mods & Chord.option != 0 { return "That is Force Quit" }
        if code == UInt32(kVK_ANSI_Q) || label == "Q" { return "Too close to Quit, Lock Screen and Log Out" }
        if let same = others.first(where: { $0.key != job && $0.value.sameKeys(self) }) { return "Already used for \(same.key.title)" }
        guard let system else { return job == .stop ? nil : "Couldn't check the Mac's own shortcuts" }
        return system.contains(where: sameKeys) ? "macOS already uses \(text)" : nil
    }
}

struct HotKeySystem {
    var listen: (@escaping @MainActor (UInt32) -> Void) -> Bool
    var register: (UInt32, Chord) -> Bool   // false: refused, for example another app holds it
    var unregister: (UInt32) -> Void
    var taken: () -> [Chord]?               // enabled system shortcuts; macOS gives no names
    var load: () -> Data?
    var save: (Data) -> Void
}

@MainActor final class HotKeys {
    private let system: HotKeySystem
    private let fire: @MainActor (HotKeyJob) -> Void
    private(set) var chords: [HotKeyJob: Chord] = [:]
    private(set) var active: Set<HotKeyJob> = []
    private(set) var faults: [HotKeyJob: String] = [:]
    private var listening = false
    // Ids are never reused, so an event already queued for a replaced shortcut is ignored.
    private var ids: [HotKeyJob: UInt32] = [:], nextID: UInt32 = 1

    init(system: HotKeySystem, fire: @escaping @MainActor (HotKeyJob) -> Void) { self.system = system; self.fire = fire }

    /// Call once at launch. Only STOP is on by default.
    func start() {
        guard !listening else { return }
        listening = system.listen { [weak self] id in
            guard let self, let job = self.ids.first(where: { $0.value == id })?.key, self.active.contains(job) else { return }
            self.fire(job)
        }
        var saved: [HotKeyJob: Chord] = [:]
        if let d = system.load(), d.count < 4096, let raw = try? JSONDecoder().decode([String: Chord].self, from: d) {
            for (k, c) in raw { if let n = UInt32(k), let job = HotKeyJob(rawValue: n) { saved[job] = c } }
        }
        if saved[.stop] == nil { saved[.stop] = .defaultStop }
        for job in HotKeyJob.allCases { if let c = saved[job] { chords[job] = c; faults[job] = arm(job, c) } }
    }

    /// Returns a problem, or nil. A refused change leaves the old shortcut working.
    func set(_ job: HotKeyJob, _ c: Chord) -> String? {
        if active.contains(job), let old = chords[job], old.sameKeys(c) { return nil }
        let old = active.contains(job) ? ids[job] : nil
        if let p = arm(job, c) { return p }
        if let old { system.unregister(old) }
        chords[job] = c; faults[job] = nil; store(); return nil
    }
    /// STOP can be changed but not removed.
    func clear(_ job: HotKeyJob) {
        guard job != .stop else { return }
        if active.remove(job) != nil, let id = ids[job] { system.unregister(id) }
        ids[job] = nil; chords[job] = nil; faults[job] = nil; store()
    }
    func status(_ job: HotKeyJob) -> String {
        guard let c = chords[job] else { return "Not set" }
        return active.contains(job) ? c.text : "\(c.text) · NOT WORKING: \(faults[job] ?? "unavailable")"
    }

    // On failure nothing changes, including an existing registration for this job.
    private func arm(_ job: HotKeyJob, _ c: Chord) -> String? {
        guard listening else { return "Shortcuts unavailable" }
        if let p = c.problem(for: job, others: chords, system: system.taken()) { return p }
        let id = nextID; nextID += 1
        guard system.register(id, c) else { return "macOS refused it, probably another app uses it" }
        ids[job] = id; active.insert(job); return nil
    }
    private func store() {
        let raw = Dictionary(uniqueKeysWithValues: chords.map { (String($0.key.rawValue), $0.value) })
        if let d = try? JSONEncoder().encode(raw) { system.save(d) }
    }
}

/// Small settings window. While recording it sees only keys typed into this window.
@MainActor final class HotKeyPanel: NSObject, NSWindowDelegate {
    private let keys: HotKeys
    private var window: NSPanel?, monitor: Any?, recording: HotKeyJob?
    private var rows: [HotKeyJob: (state: NSTextField, change: NSButton)] = [:]
    private let message = NSTextField(wrappingLabelWithString: "")
    init(_ keys: HotKeys) { self.keys = keys }

    func show() {
        if window == nil { build() }
        paint(); Front.show(window)
    }
    func windowDidResignKey(_ n: Notification) { end("") }
    func windowWillClose(_ n: Notification) { end("") }

    @objc private func change(_ b: NSButton) {
        guard let job = HotKeyJob(rawValue: UInt32(b.tag)), let w = window else { return }
        let again = recording == job
        end(""); if again { return }
        recording = job; message.stringValue = "Press the new shortcut for \(job.title). Esc cancels."; paint()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak w] e in
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self, let w, e.window === w, self.recording != nil else { return false }
                self.take(e); return true
            }
            return used ? nil : e
        }
    }
    @objc private func remove(_ b: NSButton) {
        guard let job = HotKeyJob(rawValue: UInt32(b.tag)) else { return }
        keys.clear(job); end("")
    }
    private func take(_ e: NSEvent) {
        guard let job = recording, !e.isARepeat else { return }
        let mods = Chord.mods(e.modifierFlags), code = UInt32(e.keyCode)
        if code == UInt32(kVK_Escape) && mods == 0 { end("Unchanged"); return }
        guard let label = Chord.label(code, e.characters(byApplyingModifiers: [])) else { message.stringValue = "That key can't be used"; return }
        let c = Chord(code: code, mods: mods, label: label)
        if let p = keys.set(job, c) { message.stringValue = "\(p). Try another, or Esc." } else { end("\(job.title) is now \(c.text)") }
    }
    private func end(_ text: String) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; recording = nil; message.stringValue = text; paint()
    }
    private func paint() {
        // A shortcut that does not work says so in full below, where there is room.
        if message.stringValue.isEmpty, let bad = HotKeyJob.allCases.first(where: { keys.chords[$0] != nil && !keys.active.contains($0) }) { message.stringValue = "\(bad.title): \(keys.status(bad))" }
        for (job, row) in rows { let off = keys.chords[job] != nil && !keys.active.contains(job)
            row.state.stringValue = off ? "Not working" : keys.status(job); row.state.textColor = off ? .systemRed : .labelColor; row.state.toolTip = keys.status(job); row.change.title = recording == job ? "Cancel" : "Change…" }
    }
    private func build() {
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 334), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        Plain.dress(w, "Shortcuts"); w.delegate = self
        func put(_ v: NSView, _ x: Int, _ y: Int, _ wd: Int, _ h: Int) { v.frame = NSRect(x: x, y: 334 - y - h, width: wd, height: h); w.contentView!.addSubview(v) }   // y from the top
        put(Plain.head("Shortcuts"), 32, 44, 300, 30)
        for (i, job) in HotKeyJob.allCases.enumerated() {
            let y = 92 + i * 62
            let title = NSTextField(labelWithString: job.title); title.font = .systemFont(ofSize: 14, weight: .medium)
            let note = NSTextField(labelWithString: job.note); Plain.quiet(note); note.lineBreakMode = .byTruncatingTail; note.toolTip = job.note
            let state = NSTextField(labelWithString: ""); state.font = .systemFont(ofSize: 14, weight: .medium); state.lineBreakMode = .byTruncatingTail; state.alignment = .right
            put(title, 32, y, 120, 18); put(state, 156, y, 132, 18); put(note, 32, y + 21, 416, 16)
            let b = NSButton(title: "Change…", target: self, action: #selector(change(_:))); b.tag = Int(job.rawValue); b.bezelStyle = .smallSquare; put(b, 304, y - 6, 88, 28)
            b.setAccessibilityLabel("Change shortcut for " + job.title)
            if job != .stop {
                let r = NSButton(title: "Off", target: self, action: #selector(remove(_:))); r.tag = Int(job.rawValue); r.bezelStyle = .smallSquare; put(r, 398, y - 6, 50, 28)
                r.setAccessibilityLabel("Turn off shortcut for " + job.title)
            }
            put(Plain.rule(), 32, y + 48, 416, 1); rows[job] = (state, b)
        }
        Plain.quiet(message); put(message, 32, 282, 416, 34)
        w.center(); window = w
    }
}
