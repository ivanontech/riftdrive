import Cocoa
import ApplicationServices

// What is on the screen but not in the app in front: riftdrive's own menu, and the icons other apps keep in the menu bar.
// Its own menu is read from the menu itself. Other apps' icons are read through the same access as their windows. No picture is taken.

enum Outside {
    /// Marks in `Item.from`. The macOS Screenshot toolbar uses its bundle ID there.
    static let mine = "own", bar = "bar:"
    static func note(_ from: String) -> String {
        from == mine ? " (riftdrive's own menu)" : from.hasPrefix(bar) ? " (menu bar, \(from.dropFirst(bar.count)))" : " (macOS Screenshot toolbar)"
    }
    static func place(_ i: Item?, _ app: String) -> String { i.map { $0.from == mine ? "riftdrive’s menu" : $0.from.hasPrefix(bar) ? "the menu bar" : app } ?? app }
    private static func has(_ p: String, _ s: String) -> Bool { s.replacingOccurrences(of: "’", with: "'").range(of: "(?i)" + p, options: .regularExpression) != nil }
    /// The owner asks about riftdrive's own menu or a setting in it. Only then does its text go along, and only then can it be used.
    static func asksMine(_ request: String) -> Bool {
        has(#"\b(rift ?drive('?s)?|your( own)?|the wave)\b[^.!?\n]{0,40}\b(menu|settings?|options?|preferences|icon)\b"#, request)
            || has(#"\b(menu|settings?|options?|preferences|icon)\b[^.!?\n]{0,30}\b(of|in|for|from) (rift ?drive|yours|the wave)\b"#, request)
            || has(#"\b(reply|replies|your) (text )?(background|colou?r|size)\b"#, request)
            || has(#"\bdonat\w*[^.!?\n]{0,40}\b(item|button|menu|option|gr[ae]y\w*)\b|\b(item|button|option|gr[ae]y\w*)\b[^.!?\n]{0,40}\bdonat"#, request)
    }
    static func asksBar(_ request: String) -> Bool { has(#"\bmenu ?bar\b|\bstatus (bar|icons?|items?)\b|\bcontrol cent(er|re)\b"#, request) }

    /// First in the list, so a long page cannot push them out.
    static func join(_ mine: [Item], _ bar: [Item], partial: Bool, into s: inout Sight) {
        s.items.insert(contentsOf: mine + bar, at: 0); var n = s.note.isEmpty ? [] : [s.note]
        if !mine.isEmpty { n.append("riftdrive's own menu is listed, although it is not open. Its lines can be clicked by ref.") }
        if !bar.isEmpty { n.append("Icons in the menu bar are listed too, with the menu or panel that one of them has open.") }
        if partial { n.append("Not all of the menu bar could be read.") }
        s.note = n.joined(separator: " ")
    }
    /// The icons at the right of the menu bar, an open menu of one of them, and the panel of the app whose icon was clicked last.
    /// Off the main thread. Never clicks. Apps that riftdrive never uses are left out, and nothing typed into a field is read.
    static func look(opened: pid_t?, front: pid_t, _ token: StopToken) -> (items: [Item], parts: [String: AXUIElement], partial: Bool) {
        guard Hands.everywhere else { return ([], [:], true) }
        let end = ProcessInfo.processInfo.systemUptime + 2.5, me = getpid(); var items: [Item] = [], parts: [String: AXUIElement] = [:], partial = false
        func late() -> Bool { if !token.live || items.count >= 160 || ProcessInfo.processInfo.systemUptime > end { partial = true }; return partial }
        func keep(_ e: AXUIElement, _ a: [AnyObject], _ role: String, _ name: String, _ app: String) {
            guard let p = AX.point(a[7]), let s = AX.size(a[8]), s.width > 2, s.height > 2 else { return }
            let ref = "e\(8000 + items.count)", mark = role == "menu item" ? AX.words(AX.get(e, "AXMenuItemMarkChar")) : ""
            let state = ["checkbox", "switch", "option"].contains(role) ? (a[4] as? Int).map { $0 == 0 ? "off" : "on" } ?? "" : mark.isEmpty ? "" : "ticked"
            items.append(Item(ref: ref, role: role, label: name, value: state, frame: CGRect(origin: p, size: s), enabled: (a[9] as? Bool) ?? true, from: bar + app)); parts[ref] = e
        }
        func menu(_ m: AXUIElement, _ app: String, _ depth: Int) {
            guard depth < 4, (AX.frame(m)?.height ?? 0) > 2 else { return }      // a closed menu has no height
            for e in AX.parts(AX.get(m, kAXChildrenAttribute)).prefix(80) where !late() {
                guard let a = AX.many(e, AX.wanted) else { continue }
                if !AX.title(a).isEmpty { keep(e, a, "menu item", AX.title(a), app) }
                for k in AX.parts(a[11]) where AX.words(AX.get(k, kAXRoleAttribute)) == kAXMenuRole { menu(k, app, depth + 1) }
            }
        }
        func panel(_ w: AXUIElement, _ app: String) {
            var todo = [w], seen = 0
            while let e = todo.popLast(), seen < 400, !late() {
                seen += 1; guard let a = AX.many(e, AX.wanted) else { continue }
                if let kind = Eyes.kind(AX.words(a[0]), AX.words(a[1])), AX.words(a[1]) != kAXSecureTextFieldSubrole {
                    let name = kind == "text" ? [AX.title(a), AX.words(a[4])].first { !$0.isEmpty } ?? "" : AX.title(a)
                    if !name.isEmpty { keep(e, a, kind, String(name.prefix(200)), app) }
                }
                todo += AX.parts(a[11]).reversed()
            }
        }
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != me && !app.isTerminated {
            guard !late() else { break }
            guard let id = app.bundleIdentifier, !Rules.closed.contains(id) else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier), name = app.localizedName ?? id; AXUIElementSetMessagingTimeout(root, 0.2)
            if let strip = AX.part(AX.get(root, kAXExtrasMenuBarAttribute)) {
                for e in AX.parts(AX.get(strip, kAXChildrenAttribute)).prefix(40) where !late() {
                    guard let a = AX.many(e, AX.wanted) else { continue }
                    keep(e, a, "menu bar item", AX.title(a).isEmpty ? name : AX.title(a), name)
                    for k in AX.parts(a[11]) where AX.words(AX.get(k, kAXRoleAttribute)) == kAXMenuRole { menu(k, name, 0) }
                }
            }
            if app.processIdentifier == opened, opened != front { for w in AX.parts(AX.get(root, kAXWindowsAttribute)).prefix(3) { panel(w, name) } }
        }
        return (items, parts, partial)
    }
}
