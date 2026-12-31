import Cocoa

// Local history of what riftdrive did on this Mac, so a person can see it and recover.
// It records actions, never content: no questions, answers, typed text, screen text,
// window titles or file names. Memory-only unless the person turns on "Keep after quitting".

enum HistoryKind: String, Codable, CaseIterable {
    case question, screenRead, keyboard, pointer, shortcut, permission, connection, stop
    var label: String {
        switch self {
        case .question: return "Question"
        case .screenRead: return "Screen read"
        case .keyboard: return "Keyboard"
        case .pointer: return "Pointer"
        case .shortcut: return "Shortcut"
        case .permission: return "Permission"
        case .connection: return "Connection"
        case .stop: return "Stop"
        }
    }
}

enum HistoryResult: String, Codable {
    case done, refused, stopped, uncertain, failed
    var label: String {
        switch self {
        case .done: return "Done"
        case .refused: return "Refused"
        case .stopped: return "Stopped"
        case .uncertain: return "Not sure. Check the app."
        case .failed: return "Failed"
        }
    }
}

struct HistoryEntry: Codable, Equatable {
    var id: Int
    var at: Date
    var kind: HistoryKind
    var result: HistoryResult
    var summary: String
    var app: String?
    var seconds: Double?
    var undo: String?
}

@MainActor final class ActionHistory {
    static let limit = 500
    static let summaryLimit = 120
    static let readLimit = 1_000_000
    static let version = 1

    private(set) var entries: [HistoryEntry] = []   // Newest last.
    private(set) var kept = false
    private(set) var fault: String?
    var onChange: (() -> Void)?

    private var nextID = 1
    private var damaged = false      // Unreadable file on disk: left untouched until clear().
    private var loaded = false
    private var dirty = false
    private var timer: Timer?
    private let folder: URL?
    private var file: URL? { folder?.appendingPathComponent("history.json") }

    private struct Stored: Codable { var version: Int; var entries: [HistoryEntry] }

    init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(OwnStore.name, isDirectory: true)
    }

    // Reads a kept history, if any. Safe to call more than once; only the first success loads.
    func load() {
        guard !loaded, let file else { return }
        switch Self.read(file.path) {
        case .missing:
            loaded = true
        case .refused(let why):
            damaged = true; kept = false; fault = why
        case .data(let raw):
            guard let data = Vault.sealed(raw) ? Vault.shared.open(raw, "history.json") : raw else { damaged = true; kept = false; fault = "The saved history could not be unlocked with the Keychain key. It was left as it is."; break }
            guard let s = try? JSONDecoder().decode(Stored.self, from: data), s.version == Self.version else {
                damaged = true; kept = false
                fault = "The saved history could not be read. It was left as is. Delete all to start over."
                break
            }
            loaded = true; kept = true
            let old = s.entries.map(Self.cleaned)
            var fresh = entries
            var id = (old.map(\.id).max() ?? 0) + 1
            for i in fresh.indices { fresh[i].id = id; id += 1 }
            entries = Array((old + fresh).suffix(Self.limit))
            nextID = max(id, (entries.map(\.id).max() ?? 0) + 1)
            if !fresh.isEmpty || !Vault.sealed(raw) { changed() }
        }
        onChange?()
    }

    /// Records one action. The caller writes `summary`, `app` and `undo` in its own words.
    /// They must NEVER contain question text, answers, typed text, screen text, window
    /// titles or file names. Good: "Pressed Return", "Clicked a button". As a defence,
    /// control characters and newlines become spaces and the summary is cut to 120 characters.
    func add(_ kind: HistoryKind, _ result: HistoryResult, _ summary: String, app: String? = nil, seconds: Double? = nil, undo: String? = nil) {
        let e = Self.cleaned(HistoryEntry(id: nextID, at: Date(), kind: kind, result: result, summary: summary, app: app, seconds: seconds, undo: undo))
        nextID += 1
        entries.append(e)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        changed()
        onChange?()
    }

    /// Turns saving after quit on or off. Returns a message for the person, or nil on success.
    func keep(_ on: Bool) -> String? {
        defer { onChange?() }
        if on {
            if !loaded && !damaged { load() }   // Never overwrite a kept file that was not read yet.
            if damaged { return fault ?? "The saved history could not be read. Delete all first." }
            kept = true; dirty = true
            return flush() ? nil : fault
        }
        kept = false; dirty = false
        timer?.invalidate(); timer = nil
        // An unreadable file stays untouched; only Delete all removes it.
        if damaged { return "The unreadable history file was left in place. Delete all removes it." }
        if let why = remove() { fault = why; return why }
        fault = nil
        return nil
    }

    /// Removes every entry from memory and the file from disk.
    func clear() -> String? {
        defer { onChange?() }
        entries.removeAll(); dirty = false
        timer?.invalidate(); timer = nil
        if let why = remove() { fault = why; return why }
        damaged = false; fault = nil; loaded = true
        if kept { dirty = true; _ = flush() }   // Keep stays on: write an empty history.
        return fault
    }

    /// Writes any pending change now. The app calls this on quit. Never throws.
    @discardableResult func flush() -> Bool {
        timer?.invalidate(); timer = nil
        guard dirty, kept, !damaged else { return fault == nil }
        dirty = false
        if let why = save() { fault = why; dirty = true; onChange?(); return false }   // Retried on next change or quit.
        if fault != nil { fault = nil; onChange?() }
        return true
    }

    // At most one save per second, on the main run loop.
    private func changed() {
        guard kept, !damaged else { return }
        dirty = true
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { _ = self?.flush() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    static func cleaned(_ e: HistoryEntry) -> HistoryEntry {
        var e = e
        e.summary = clean(e.summary, summaryLimit)
        e.app = e.app.map { clean($0, 60) }
        e.undo = e.undo.map { clean($0, 200) }
        if let s = e.seconds, !s.isFinite || s < 0 { e.seconds = nil }
        return e
    }

    static func clean(_ s: String, _ limit: Int) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: out.append(" ")
            default: out.append(u)
            }
        }
        let t = String(out)
        return t.count > limit ? String(t.prefix(limit - 1)) + "…" : t
    }

    // MARK: Disk

    private enum ReadResult { case missing, refused(String), data(Data) }

    private static func read(_ path: String) -> ReadResult {
        var st = stat()
        if lstat(path, &st) != 0 { return errno == ENOENT ? .missing : .refused("The saved history could not be opened (\(errno)).") }
        if (st.st_mode & S_IFMT) != S_IFREG { return .refused("The saved history is not a normal file. It was left as is. Delete all removes it.") }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { return .refused("The saved history could not be opened (\(errno)).") }
        defer { close(fd) }
        var fs = stat()
        guard fstat(fd, &fs) == 0, (fs.st_mode & S_IFMT) == S_IFREG else { return .refused("The saved history is not a normal file. It was left as is. Delete all removes it.") }
        guard fs.st_size <= off_t(readLimit) else { return .refused("The saved history is too large. It was left as is. Delete all removes it.") }
        var data = Data(), buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR { continue }; return .refused("The saved history could not be read (\(errno)).") }
            if n == 0 { break }
            data.append(contentsOf: buf[0..<n])
            if data.count > readLimit { return .refused("The saved history is too large. It was left as is. Delete all removes it.") }
        }
        return .data(data)
    }

    // Folder 0700, owned by us, never a symlink.
    private func prepareFolder() -> String? {
        guard let folder else { return "No Application Support folder." }
        let p = folder.path
        if mkdir(p, 0o700) != 0 && errno != EEXIST { return "Could not create the history folder (\(errno))." }
        var st = stat()
        guard lstat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { return "The history folder is not a normal folder. Nothing was saved." }
        if (st.st_mode & 0o777) != 0o700 && chmod(p, 0o700) != 0 { return "Could not protect the history folder (\(errno))." }
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        var u = folder; try? u.setResourceValues(v)
        return nil
    }

    // Atomic replace: unique temp file (O_CREAT|O_EXCL|O_NOFOLLOW, 0600), write, fsync, rename.
    private func save() -> String? {
        guard let folder, let file else { return "No Application Support folder." }
        if let why = prepareFolder() { return why }
        var st = stat()
        if lstat(file.path, &st) == 0, (st.st_mode & S_IFMT) != S_IFREG { return "The history file is not a normal file. Nothing was saved." }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        guard let clear = try? enc.encode(Stored(version: Self.version, entries: entries)) else { return "Could not encode the history." }
        guard let data = Vault.shared.seal(clear, "history.json") else { return Vault.locked }
        let tmp = folder.appendingPathComponent(".history-\(UUID().uuidString).tmp").path
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        if fd < 0 { return "Could not save the history (\(errno))." }
        var failure: String?
        if fchmod(fd, 0o600) != 0 { failure = "Could not protect the history file (\(errno))." }
        if failure == nil {
            failure = data.withUnsafeBytes { raw -> String? in
                var off = 0
                while off < raw.count {
                    let n = write(fd, raw.baseAddress! + off, raw.count - off)
                    if n < 0 { if errno == EINTR { continue }; return "Could not save the history (\(errno))." }
                    off += n
                }
                return nil
            }
        }
        if failure == nil && fsync(fd) != 0 { failure = "Could not save the history (\(errno))." }
        if close(fd) != 0 && failure == nil { failure = "Could not save the history (\(errno))." }
        if failure == nil && rename(tmp, file.path) != 0 { failure = "Could not save the history (\(errno))." }
        if let failure { unlink(tmp); return failure }
        let dfd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if dfd >= 0 { _ = fsync(dfd); close(dfd) }
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        var u = file; try? u.setResourceValues(v)
        return nil
    }

    // Unlinks the path itself (a symlink is removed, never followed).
    private func remove() -> String? {
        guard let file else { return nil }
        if unlink(file.path) != 0 && errno != ENOENT { return "Could not delete the saved history (\(errno))." }
        return nil
    }
}

@MainActor final class HistoryWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let footer = "Records what happened, never what you said, typed or read."
    static let noUndo = "No automatic undo"

    let history: ActionHistory
    private var window: NSWindow?
    private let table = NSTableView()
    private let detail = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "Nothing yet.")
    private let keepBox = NSButton(checkboxWithTitle: "Keep after quitting", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete all", target: nil, action: nil)
    private var armed = 0            // Nonzero while the second click is awaited; a token for the timer.
    private var armToken = 0
    private var message = ""
    private let time: DateFormatter = { let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; f.doesRelativeDateFormatting = true; return f }()

    init(_ history: ActionHistory) {
        self.history = history
        super.init()
        let prior = history.onChange   // Chain, so an existing observer keeps working.
        history.onChange = { [weak self] in prior?(); self?.reload() }
    }

    // Safe to call twice: builds once, then only brings the window forward.
    func show() {
        if window == nil { build() }
        guard let window else { return }
        reload()
        if !window.isVisible { window.center() }
        Front.show(window)
    }
    func close() { window?.close(); disarm() }
    func windowWillClose(_ n: Notification) { disarm() }

    private func build() {
        let W = 600, H = 480
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        Plain.dress(w, "History"); w.delegate = self; w.minSize = NSSize(width: 520, height: 360)
        let root = w.contentView!
        func put(_ v: NSView, _ x: Int, _ y: Int, _ wd: Int, _ h: Int, _ m: NSView.AutoresizingMask) {
            v.frame = NSRect(x: x, y: y, width: wd, height: h); v.autoresizingMask = m; root.addSubview(v)
        }
        let foot = NSTextField(labelWithString: Self.footer); Plain.quiet(foot, 13)
        put(Plain.head("History"), 32, H - 74, 300, 30, [.maxXMargin, .minYMargin]); put(foot, 32, H - 98, W - 64, 18, [.width, .minYMargin])
        for (id, width) in [("what", 300), ("result", 110), ("time", 110)] as [(String, CGFloat)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); c.width = width; c.minWidth = 80
            c.resizingMask = id == "what" ? .autoresizingMask : []; table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self; table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle; table.setAccessibilityLabel("What riftdrive did, newest first")
        put(Plain.list(table, row: 30), 32, 116, W - 64, H - 226, [.width, .height])
        Plain.quiet(empty, 13); put(empty, 36, H - 146, W - 72, 18, [.width, .minYMargin])
        detail.lineBreakMode = .byTruncatingTail; detail.font = .systemFont(ofSize: 12); put(detail, 32, 86, W - 64, 18, [.width, .maxYMargin])
        status.lineBreakMode = .byTruncatingTail; Plain.quiet(status); put(status, 32, 66, W - 64, 16, [.width, .maxYMargin])
        keepBox.title = "Keep after quitting (encrypted on this Mac)"; keepBox.font = .systemFont(ofSize: 12); keepBox.target = self; keepBox.action = #selector(toggled(_:))
        put(keepBox, 30, 29, 360, 22, [.maxXMargin, .maxYMargin])
        deleteButton.target = self; deleteButton.action = #selector(deleteAll(_:)); deleteButton.bezelStyle = .smallSquare
        put(deleteButton, W - 188, 26, 156, 28, [.minXMargin, .maxYMargin])
        window = w
    }

    // Repaints only. Never orders the window front or makes it key, so other apps keep focus.
    private func reload() {
        guard window != nil else { return }
        let picked = selected?.id
        table.reloadData()
        if let picked, let i = rowIndex(of: picked) { table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) }
        keepBox.state = history.kept ? .on : .off
        paintDetail()
    }

    private func paintDetail() {
        empty.isHidden = !history.entries.isEmpty; deleteButton.isEnabled = !history.entries.isEmpty
        detail.stringValue = selected.map { e in
            ([e.kind.label, e.app, e.seconds.map { String(format: "%.1f s", $0) }].compactMap { $0 } + [e.undo.map { "Undo: " + $0 } ?? Self.noUndo]).joined(separator: " · ")
        } ?? (history.entries.isEmpty ? "" : "Select a row for details and undo.")
        status.stringValue = history.fault ?? message
        status.textColor = history.fault == nil ? .secondaryLabelColor : .systemRed
    }

    // Newest first on screen; storage is newest last.
    private func entry(_ row: Int) -> HistoryEntry? {
        let e = history.entries
        return row >= 0 && row < e.count ? e[e.count - 1 - row] : nil
    }
    private func rowIndex(of id: Int) -> Int? {
        let e = history.entries
        return e.lastIndex(where: { $0.id == id }).map { e.count - 1 - $0 }
    }
    private var selected: HistoryEntry? { entry(table.selectedRow) }

    func numberOfRows(in tableView: NSTableView) -> Int { history.entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, let e = entry(row) else { return nil }
        let id = col.identifier
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField) ?? {
            let f = NSTextField(labelWithString: ""); f.identifier = id; f.lineBreakMode = .byTruncatingTail; return f
        }()
        cell.textColor = id.rawValue == "what" ? .labelColor : .secondaryLabelColor; cell.font = .systemFont(ofSize: id.rawValue == "what" ? 13 : 12)
        switch id.rawValue {
        case "time": cell.stringValue = time.string(from: e.at)
        case "what": cell.stringValue = e.summary
        case "result":
            cell.stringValue = e.result == .uncertain ? "Not sure" : e.result.label   // the tooltip has the full words
            if e.result == .failed { cell.textColor = .systemRed } else if e.result == .uncertain { cell.textColor = .systemOrange }
        default: cell.stringValue = ""
        }
        cell.toolTip = id.rawValue == "result" ? e.result.label : cell.stringValue
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { paintDetail() }

    @objc private func toggled(_ sender: NSButton) {
        message = history.keep(sender.state == .on) ?? (history.kept ? "History will be kept after quitting." : "History will be forgotten when riftdrive quits.")
        reload()
    }

    // First click arms for 3 seconds; a second click in that window deletes.
    @objc private func deleteAll(_ sender: NSButton) {
        if armed != 0 {
            disarm()
            message = history.clear() ?? "History deleted."
            reload()
            return
        }
        armToken += 1; armed = armToken
        let token = armToken
        deleteButton.title = "Click again to delete"; deleteButton.contentTintColor = .systemRed
        let t = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.armed == token { self.disarm() } }
        }
        RunLoop.main.add(t, forMode: .common)
    }

    private func disarm() {
        armed = 0
        deleteButton.title = "Delete all"; deleteButton.contentTintColor = nil
    }
}
