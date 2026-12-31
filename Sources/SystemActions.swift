import Cocoa

// Things people ask for that aren't a key in some app. Each one is a documented
// NSWorkspace call the owner chose from the menu. Nothing here posts input, and
// everything macOS offers no documented call for is listed as unsupported.

enum SystemAction: Equatable {
    case search(String), missionControl, apps, settings

    /// Owner-typed text only. nil means unusable.
    static func query(_ raw: String) -> String? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= 200, q.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return q
    }
    var app: (path: String, id: String)? {
        switch self {
        case .search: return nil
        case .missionControl: return ("/System/Applications/Mission Control.app", "com.apple.exposelauncher")
        case .apps: return ("/System/Applications/Apps.app", "com.apple.apps.launcher")
        case .settings: return ("/System/Applications/System Settings.app", "com.apple.systempreferences")
        }
    }
    var name: String {
        switch self {
        case .search: return "Finder search"
        case .missionControl: return "Mission Control"
        case .apps: return "Apps"
        case .settings: return "System Settings"
        }
    }
}

struct SystemPort {
    var search: (String) -> Bool
    var bundleID: (URL) -> String?
    var open: (URL, @escaping @MainActor (Bool) -> Void) -> Void
    static let live = SystemPort(
        search: { NSWorkspace.shared.showSearchResults(forQueryString: $0) },
        bundleID: { Bundle(url: $0)?.bundleIdentifier },
        open: { url, done in
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { app, error in
                let ok = app != nil && error == nil
                Task { @MainActor in done(ok) }
            }
        })
}

@MainActor final class SystemActions {
    private let port: SystemPort
    private var epoch = 0
    init(_ port: SystemPort) { self.port = port }

    /// Wire to STOP. Drops a late result; an app macOS already opened stays open.
    func cancel() { epoch += 1 }

    /// Call only from a menu item or button the owner chose, never from speech, a reply or screen text.
    /// `controlOpen` is true while the TextEdit test is open: these actions change the front app and would invalidate it.
    func run(_ action: SystemAction, controlOpen: Bool, report: @escaping @MainActor (String) -> Void) {
        guard !controlOpen else { report("Close the TextEdit test first"); return }
        epoch += 1; let mine = epoch
        if case .search(let raw) = action {
            guard let q = SystemAction.query(raw) else { report("Type 1 to 200 characters to search for"); return }
            report(port.search(q) ? "Asked Finder to search. Check the Finder window" : "Finder didn't accept the search"); return
        }
        guard let app = action.app else { return }
        let url = URL(fileURLWithPath: app.path)
        guard port.bundleID(url) == app.id else { report("\(action.name) isn't available on this Mac"); return }
        port.open(url) { [weak self] ok in
            guard let self, self.epoch == mine else { return }
            report(ok ? "macOS opened \(action.name)" : "macOS couldn't open \(action.name)")
        }
    }

}

/// Shown to the owner as text. Defaults are from https://support.apple.com/en-us/102650
enum ShortcutTips {
    static let note = "These are Apple's defaults. Yours may differ: System Settings › Keyboard › Keyboard Shortcuts. macOS doesn't tell apps which shortcut belongs to which feature."
    static let unsupported: [(what: String, defaults: String)] = [
        ("Spotlight panel", "⌘Space"), ("Show Desktop", "fn H"), ("Lock Screen", "⌃⌘Q"), ("Notification Center", "fn N"), ("Control Center", "fn C"),
        ("Dictation", "fn D"), ("Emoji in another app", "fn E"), ("Force Quit", "⌥⌘⎋"), ("Screenshot tools", "⇧⌘5"),
        ("Move between Spaces, Siri, brightness, volume, media keys", "your keyboard"),
    ]
    static let useful: [(what: String, defaults: String)] = [
        ("Switch app", "⌘⇥"), ("Next window of this app", "⌘`"), ("Open the Help menu", "⇧⌘?"), ("App settings", "⌘,"), ("Find", "⌘F"), ("Find next", "⌘G"),
        ("Paste without formatting", "⌥⇧⌘V"), ("Move by word", "⌥← ⌥→"), ("Start or end of line", "⌘← ⌘→"), ("Delete previous word", "⌥⌫"),
        ("Keyboard control of the menu bar", "⌃F2"), ("Finder: go to folder", "⇧⌘G"),
    ]
    static var text: String {
        "riftdrive has no documented way to do these for you. Press them yourself:\n" + unsupported.map { "\($0.what)  \($0.defaults)" }.joined(separator: "\n") +
        "\n\nUseful almost everywhere:\n" + useful.map { "\($0.what)  \($0.defaults)" }.joined(separator: "\n") + "\n\n" + note
    }
}
