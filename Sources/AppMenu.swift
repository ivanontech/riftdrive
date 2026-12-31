import Cocoa

// The app's menu bar. Build 19 has none, so Copy, Paste and Quit shortcuts have nothing
// to act through. Also the home for shortcuts, system actions and the shortcut lists.
@MainActor final class AppMenu: NSObject, NSMenuItemValidation {
    private let keys: HotKeyPanel, actions: SystemActions, guide = MenuGuide()
    private let stop: () -> Void, typed: () -> String, controlOpen: () -> Bool
    private var lastApp: NSRunningApplication?, watch: NSObjectProtocol?, window: NSPanel?
    private let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 380))

    init(keys: HotKeys, port: SystemPort, stop: @escaping () -> Void, typed: @escaping () -> String, controlOpen: @escaping () -> Bool) {
        self.keys = HotKeyPanel(keys); actions = SystemActions(port); self.stop = stop; self.typed = typed; self.controlOpen = controlOpen
    }

    func install() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let top = NSMenuItem(), m = NSMenu(title: title); top.submenu = m; bar.addItem(top); return m
        }
        func add(_ m: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, mine: Bool = true) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key); i.keyEquivalentModifierMask = mods
            if mine { i.target = self }
            m.addItem(i)
        }
        let app = menu("riftdrive")
        add(app, "About riftdrive", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), mine: false)
        add(app, "Check for Updates…", #selector(openUpdates)); add(app, "Before You Use riftdrive…", #selector(openNotice))
        app.addItem(.separator())
        add(app, "Setup & Permissions…", #selector(openSetup), ","); add(app, "Keyboard Shortcuts…", #selector(shortcuts))
        app.addItem(.separator())
        add(app, "Stop Everything", #selector(halt), ".")
        app.addItem(.separator())
        add(app, "Hide riftdrive", #selector(NSApplication.hide(_:)), "h", mine: false); add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], mine: false)
        add(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)), mine: false)
        app.addItem(.separator())
        add(app, "Quit riftdrive", #selector(NSApplication.terminate(_:)), "q", mine: false)
        let edit = menu("Edit")
        add(edit, "Undo", Selector(("undo:")), "z", mine: false); add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift], mine: false)
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x", mine: false); add(edit, "Copy", #selector(NSText.copy(_:)), "c", mine: false)
        add(edit, "Paste", #selector(NSText.paste(_:)), "v", mine: false); add(edit, "Select All", #selector(NSText.selectAll(_:)), "a", mine: false)
        let mac = menu("Mac")
        add(mac, "Search Finder for Typed Text", #selector(search), "f", [.command, .option])
        add(mac, "Open Mission Control", #selector(missionControl)); add(mac, "Open Apps", #selector(apps)); add(mac, "Open System Settings", #selector(settings))
        mac.addItem(.separator())
        add(mac, "Show Shortcuts in Last App", #selector(readApp)); add(mac, "Useful Mac Shortcuts", #selector(tips), "/")
        let windows = menu("Window")
        add(windows, "Close", #selector(NSWindow.performClose(_:)), "w", mine: false); add(windows, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", mine: false)
        NSApp.mainMenu = bar; NSApp.windowsMenu = windows
        watch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                if let pid, pid != getpid() { self?.lastApp = NSRunningApplication(processIdentifier: pid) }
            }
        }
    }
    /// Wire to STOP.
    func cancel() { guide.cancel(); actions.cancel(); text.string = ""; window?.orderOut(nil) }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(search): return !controlOpen() && SystemAction.query(typed()) != nil
        case #selector(missionControl), #selector(apps), #selector(settings): return !controlOpen()
        case #selector(readApp):
            let name = lastApp.flatMap { $0.isTerminated ? nil : $0.localizedName }
            i.title = name.map { "Show Shortcuts in \($0)" } ?? "Show Shortcuts in Last App"
            return name != nil && !controlOpen()
        default: return true
        }
    }
    @objc private func halt() { stop() }
    @objc private func shortcuts() { keys.show() }
    var setup: (() -> Void)?
    @objc private func openSetup() { setup?() }
    private(set) lazy var notice = NoticeWindow()
    private(set) lazy var updates = UpdateWindow()
    @objc func openUpdates() { updates.open() }
    @objc private func openNotice() { notice.show() }
    func openShortcuts() { keys.show() }
    @objc private func search() { run(.search(typed())) }
    @objc private func missionControl() { run(.missionControl) }
    @objc private func apps() { run(.apps) }
    @objc private func settings() { run(.settings) }
    @objc private func tips() { show("Useful Mac Shortcuts", ShortcutTips.text) }
    @objc private func readApp() {
        guard !controlOpen(), let app = lastApp, !app.isTerminated else { return }
        let name = app.localizedName ?? "App"
        show("Shortcuts in \(name)", "Reading menus on this Mac…")
        guide.read(app) { [weak self] rows, problem in
            MainActor.assumeIsolated {
                let head = [problem, rows.isEmpty ? nil : "\(rows.count) shortcuts, including any you changed. Nothing was pressed, saved or sent."].compactMap { $0 }
                self?.show("Shortcuts in \(name)", (head + [""] + rows).joined(separator: "\n"))
            }
        }
    }
    private func run(_ a: SystemAction) {
        actions.run(a, controlOpen: controlOpen()) { [weak self] result in self?.show(a.name, result) }
    }
    private func show(_ title: String, _ body: String) {
        let w = window ?? {
            let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 380), styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.isRestorable = false; w.hidesOnDeactivate = false
            let s = NSScrollView(frame: w.contentView!.bounds); s.hasVerticalScroller = true; s.autoresizingMask = [.width, .height]
            text.isEditable = false; text.isRichText = false; text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.textContainerInset = NSSize(width: 12, height: 12); text.autoresizingMask = [.width]; text.isVerticallyResizable = true
            s.documentView = text; w.contentView!.addSubview(s); w.center(); window = w; return w
        }()
        w.title = title; text.string = body; text.scrollToBeginningOfDocument(nil); Front.show(w)
    }
}
