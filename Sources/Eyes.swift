import Cocoa
import ApplicationServices
import Vision

/// Shared stop flag. Every wait and every event checks it.
final class StopToken: @unchecked Sendable {
    private let lock = NSLock(); private var on = true
    var live: Bool { lock.lock(); defer { lock.unlock() }; return on }
    func stop() { lock.lock(); on = false; lock.unlock() }
}

/// One reading of one app: the plain description plus the live controls behind each reference.
final class Look: @unchecked Sendable {
    let pid: pid_t, sight: Sight, parts: [String: AXUIElement], windowFrame: CGRect, windowPart: AXUIElement?
    /// A sheet on top of the window, if one is open.
    let sheet: CGRect?
    init(pid: pid_t, sight: Sight, parts: [String: AXUIElement], windowFrame: CGRect, windowPart: AXUIElement?, sheet: CGRect? = nil) {
        self.sheet = sheet
        self.pid = pid; self.sight = sight; self.parts = parts; self.windowFrame = windowFrame; self.windowPart = windowPart
    }
}

/// Words found in a watched picture. `box` is in global screen points, and nil when the place is not known.
struct SeenText: Sendable { var text: String, box: CGRect? }

enum AX {
    static func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    static func many(_ e: AXUIElement, _ names: [String]) -> [AnyObject]? {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, names as CFArray, AXCopyMultipleAttributeOptions(), &out) == .success, let a = out as? [AnyObject], a.count == names.count else { return nil }
        return a
    }
    static func part(_ v: AnyObject?) -> AXUIElement? {
        guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func parts(_ v: AnyObject?) -> [AXUIElement] { (v as? [AnyObject])?.compactMap { part($0) } ?? [] }
    static func words(_ v: AnyObject?) -> String { ((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    static func point(_ v: AnyObject?) -> CGPoint? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero; return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }
    static func size(_ v: AnyObject?) -> CGSize? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero; return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let a = many(e, [kAXPositionAttribute, kAXSizeAttribute]), let p = point(a[0]), let s = size(a[1]) else { return nil }
        return CGRect(origin: p, size: s)
    }
    static func range(_ v: AnyObject?) -> NSRange? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange(); return AXValueGetValue(v as! AXValue, .cfRange, &r) && r.location >= 0 && r.length >= 0 ? NSRange(location: r.location, length: r.length) : nil
    }
    /// Where a link leads, with everything after the ? as well. Judged on this Mac by Gate; never sent.
    static func path(_ v: AnyObject?) -> String {
        guard let u = v as? URL, u.scheme == "https" || u.scheme == "http", u.user == nil, let h = u.host else { return "" }
        return String((h + u.path + (u.query.map { "?" + $0 } ?? "")).prefix(600))
    }
    static func pid(_ e: AXUIElement) -> pid_t { var p: pid_t = 0; return AXUIElementGetPid(e, &p) == .success ? p : 0 }
    static func actions(_ e: AXUIElement) -> [String] { var a: CFArray?; return AXUIElementCopyActionNames(e, &a) == .success ? (a as? [String]) ?? [] : [] }
    static func title(_ a: [AnyObject]) -> String { [a[2], a[3], a[5], a[6]].map { words($0) }.first { !$0.isEmpty } ?? "" }
    static let wanted = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, "AXPlaceholderValue", kAXHelpAttribute,
                         kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXChildrenAttribute, "AXURL", kAXSelectedAttribute] as [String]
}

enum Eyes {
    static let names: [String: String] = ["AXButton": "button", "AXCheckBox": "checkbox", "AXRadioButton": "option", "AXPopUpButton": "pop-up", "AXMenuButton": "menu button",
        "AXTextField": "text field", "AXTextArea": "text area", "AXSearchField": "search field", "AXComboBox": "combo box", "AXLink": "link", "AXSlider": "slider", "AXIncrementor": "stepper",
        "AXDisclosureTriangle": "disclosure", "AXMenuItem": "menu item", "AXStaticText": "text", "AXHeading": "heading", "AXImage": "image", "AXCell": "cell", "AXRow": "row", "AXColorWell": "color",
        "AXSwitch": "switch", "AXToggle": "switch", "AXDateTimeArea": "date", "AXMenuBarItem": "menu bar item"]
    /// Mac apps mark their search boxes only in the subrole. Maps calls its own “Apple Maps”, so the name does not tell either.
    static func kind(_ role: String, _ sub: String) -> String? { role == "AXTextField" && sub == "AXSearchField" ? "search field" : names[role] }
    static let typing: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXDateTimeArea"]
    static let chromium: Set<String> = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]

    /// Reads the front window of one app. Off the main thread. Never prompts, clicks or types.
    static func look(pid: pid_t, app: String, bundle: String, words: [SeenText], token: StopToken) -> Look {
        let start = ProcessInfo.processInfo.systemUptime, end = start + 3
        var sight = Sight(); sight.app = app; sight.bundle = bundle; sight.at = start
        let root = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(root, 0.6)
        // Apps built on web engines publish their controls only when an assistive app asks.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if chromium.contains(bundle) { AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        func away(_ w: AXUIElement) -> Bool { (AX.get(w, kAXMinimizedAttribute) as? Bool) == true }
        let all = [AX.part(AX.get(root, kAXFocusedWindowAttribute)), AX.part(AX.get(root, kAXMainWindowAttribute))].compactMap { $0 } + AX.parts(AX.get(root, kAXWindowsAttribute))
        let window = all.first { !away($0) }, tucked = window == nil && !all.isEmpty   // a minimized window can still be read, but nobody can see it
        let clip = window.flatMap { AX.frame($0) } ?? .null
        if let window { sight.window = AX.words(AX.get(window, kAXTitleAttribute)) }
        var parts: [String: AXUIElement] = [:], seen = 0, count = 0, sheet: CGRect?
        // Open menus hang off the app, not the window.
        // `area`: what can be seen of the part it belongs to. A popover hangs over the edge of its window, or lies wholly outside it.
        var todo: [(e: AXUIElement, depth: Int, owner: Int?, area: CGRect)] = []
        if let window { todo.append((window, 0, nil, clip)) }
        for e in AX.parts(AX.get(root, kAXChildrenAttribute)) where AX.words(AX.get(e, kAXRoleAttribute)) == kAXMenuRole { todo.append((e, 0, nil, clip)) }
        while let next = todo.popLast() {
            guard token.live else { break }
            seen += 1
            if seen > 4000 || count >= 260 || ProcessInfo.processInfo.systemUptime > end { sight.partial = true; break }
            AXUIElementSetMessagingTimeout(next.e, 0.4)
            guard let a = AX.many(next.e, AX.wanted) else { continue }
            let role = AX.words(a[0]), sub = AX.words(a[1])
            var frame = CGRect.null
            if let p = AX.point(a[7]), let s = AX.size(a[8]) { frame = CGRect(origin: p, size: s) }
            let sized = !frame.isNull && frame.width > 2 && frame.height > 2
            let area = role == kAXPopoverRole && sized ? frame : next.area
            if next.depth > 0, sized, !area.isNull, role != kAXMenuItemRole, role != kAXMenuRole, !frame.intersects(area) { continue }
            if role == "AXWebArea", sight.url.isEmpty, let u = AX.get(next.e, "AXURL") as? URL, u.scheme == "https" || u.scheme == "http", u.user == nil {
                // A very long address is given without its extra part, rather than not at all.
                var c = URLComponents(url: u, resolvingAgainstBaseURL: false); if u.absoluteString.count > 300 { let kind = c?.queryItems?.filter { ["udm", "tbm", "iax", "ia"].contains($0.name) && ($0.value ?? "").count < 20 }; c?.queryItems = kind?.isEmpty == false ? kind : nil; c?.fragment = nil }   // the kind of results stays
                if let s = c?.string, s.count <= 300 { sight.url = Sight.line(s, 300) }
            }
            var owner = next.owner
            if let kind = kind(role, sub), sized {
                let secure = sub == "AXSecureTextField" || role == "AXSecureTextField"
                var label = AX.title(a), value = "", above = 0, below = 0
                if !secure {
                    if role == "AXTextArea", let s = a[4] as? String {
                        let p = Sight.passage(s, visible: AX.range(AX.get(next.e, kAXVisibleCharacterRangeAttribute))); value = p.text; above = p.above; below = p.below
                        if above + below > 0 { sight.partial = true }
                    } else if role == kAXStaticTextRole, let s = a[4] as? String {
                        // A whole page can be one single text. It is read like a document, not cut after a few lines.
                        let p = Sight.passage(s, visible: s.utf16.count > Sight.mostText ? AX.range(AX.get(next.e, kAXVisibleCharacterRangeAttribute)) : nil); value = p.text; above = p.above; below = p.below
                        if above + below > 0 { sight.partial = true }
                    } else if let s = a[4] as? String { value = String(s.prefix(601)) } else if let n = a[4] as? NSNumber { value = n.stringValue }
                    if role == kAXStaticTextRole && label.isEmpty { label = value; value = "" }
                    if role == kAXButtonRole, value.isEmpty, (a[13] as? Bool) == true { value = "selected" }   // one of several choices, and the one in effect
                }
                if role == kAXStaticTextRole, let o = owner, sight.items[o].label.isEmpty || ["row", "cell"].contains(sight.items[o].role) {
                    // Words inside a control name that control instead of becoming a second entry.
                    if !label.isEmpty { if sight.items[o].label.count + label.count < Sight.room(sight.items[o].role) { sight.items[o].label += (sight.items[o].label.isEmpty ? "" : " · ") + label } else { sight.items[o].cut = true } }
                } else if !(["text", "image", "heading"].contains(kind) && label.isEmpty) && !(kind == "cell" && owner.map { sight.items[$0].role == "row" } == true) {
                    count += 1
                    let ref = "e\(count)"
                    sight.items.append(Item(ref: ref, role: kind, label: label, value: value, frame: area.isNull || role == kAXMenuItemRole ? frame : frame.intersection(area),
                        enabled: (a[9] as? Bool) ?? true, focused: (a[10] as? Bool) ?? false, secure: secure, above: above, below: below, goes: role == "AXLink" ? AX.path(a[12]) : ""))
                    parts[ref] = next.e
                    if kind != "text" && kind != "heading" { owner = sight.items.count - 1 }
                }
                if secure { continue }
            }
            guard next.depth < 60 else { continue }
            var kids = AX.parts(a[11])
            if [kAXTableRole, kAXOutlineRole, kAXListRole].contains(role) {
                let visible = AX.parts(AX.get(next.e, kAXVisibleRowsAttribute)); if !visible.isEmpty { kids = visible }
                if kids.count > 80 { kids = Array(kids.prefix(80)); sight.partial = true }
            }
            // A sheet lies on top of its window and is what the owner looks at. It is read first, so a long window behind it cannot use up the limit.
            if next.depth == 0, let n = kids.firstIndex(where: { AX.words(AX.get($0, kAXRoleAttribute)) == kAXSheetRole }) {
                let s = kids.remove(at: n); kids.insert(s, at: 0)
                sight.note = "A sheet is open on top of this window. It is listed first."; sheet = AX.frame(s)
            }
            // So is a popover, such as the map modes in Maps.
            if let n = kids.firstIndex(where: { AX.words(AX.get($0, kAXRoleAttribute)) == kAXPopoverRole }) {
                let p = kids.remove(at: n); kids.insert(p, at: 0)
                sight.note += (sight.note.isEmpty ? "" : " ") + "A panel is open over this window. It is listed first."
            }
            for k in kids.reversed() { todo.append((k, next.depth + 1, owner, area)) }
        }
        // Unnamed rows and images say nothing useful.
        sight.items.removeAll { $0.label.isEmpty && ["row", "cell", "image"].contains($0.role) }
        // A picture of the whole display shows other apps too. Only words in the visible part of this window count.
        let covers = above(pid)
        merge(words.filter { w in w.box.map { b in !clip.isNull && clip.contains(b) && covers.map { c in !c.contains { $0.intersects(b) } } ?? false } ?? true }, into: &sight)
        sight.number()
        if !Hands.may(pid, bundle) { sight.note = "macOS has not allowed riftdrive to read this app's controls." }
        else if tucked { sight.note = "All windows of this app are minimized. Nothing of it is on the screen." }
        else if window == nil { sight.note = "This app has no open window." }
        else if sight.items.count < 4 { sight.note += (sight.note.isEmpty ? "" : " ") + "This app describes very little of itself. Watching the whole display lets riftdrive read its text from the picture." }
        if !Hands.whole { sight.note += (sight.note.isEmpty ? "" : " ") + "Access is limited to chosen apps: click only presses named controls, and double_click, move, drag and scroll do not work here. Use menus and keys such as pagedown and return." }
        toolbar(into: &sight, &parts)
        return Look(pid: pid, sight: sight, parts: parts, windowFrame: clip, windowPart: window, sheet: sheet)
    }
    static let shooter = "com.apple.screencaptureui"
    /// The macOS Screenshot toolbar floats over every app and never comes to the front, so reading the app in front misses it.
    /// Its buttons are read from the program that draws it, and only while it is open. They hold no private text.
    private static func toolbar(into sight: inout Sight, _ parts: inout [String: AXUIElement]) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: shooter).first, Hands.trusted(shooter) else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(root, 0.4)
        var todo = AX.parts(AX.get(root, kAXWindowsAttribute)).filter { AX.words(AX.get($0, kAXSubroleAttribute)) == kAXSystemDialogSubrole }, found: [Item] = [], seen = 0
        guard !todo.isEmpty else { return }
        while let e = todo.popLast(), seen < 60 {
            seen += 1; guard let a = AX.many(e, AX.wanted) else { continue }
            if let kind = names[AX.words(a[0])], ["button", "menu button", "menu item"].contains(kind), let p = AX.point(a[7]), let s = AX.size(a[8]), s.width > 2, s.height > 2, !AX.title(a).isEmpty {
                let ref = "e\(900 + found.count)"
                found.append(Item(ref: ref, role: kind, label: AX.title(a), frame: CGRect(origin: p, size: s), enabled: (a[9] as? Bool) ?? true, from: shooter)); parts[ref] = e
            }
            todo += AX.parts(a[11]).reversed()
        }
        guard !found.isEmpty else { return }
        sight.items.insert(contentsOf: found, at: 0)   // first, so a long page cannot push it out of the list
        sight.note += (sight.note.isEmpty ? "" : " ") + "The macOS Screenshot toolbar is open on top of everything. Its buttons are listed first."
    }
    /// Frames of other apps' windows in front of this app's first window, or nil if macOS would not say. Reads no titles.
    private static func above(_ pid: pid_t) -> [CGRect]? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var out: [CGRect] = []
        for w in list {
            if (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid, (w[kCGWindowLayer as String] as? Int) == 0 { return out }
            if let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d), ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.05 { out.append(r) }
        }
        return nil
    }
    private static func merge(_ words: [SeenText], into sight: inout Sight) {
        let known = Set(sight.items.map { Sight.plain($0.label) })
        for (n, w) in words.prefix(120).enumerated() where !known.contains(Sight.plain(w.text)) {
            sight.items.append(Item(ref: "t\(n + 1)", role: "text in picture", label: w.text, frame: w.box ?? .zero, clickable: w.box != nil))
        }
    }

    /// Text in one picture, on this Mac. `area` is the picture's place on screen, or nil if it is not known.
    static func read(_ image: CGImage, area: CGRect?, avoid: [CGRect]) -> [SeenText]? {
        let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([r]) } catch { return nil }
        return (r.results ?? []).compactMap { o in
            guard let t = o.topCandidates(1).first, t.confidence > 0.3, !t.string.isEmpty else { return nil }
            guard let a = area else { return SeenText(text: t.string, box: nil) }
            let b = o.boundingBox
            let box = CGRect(x: a.minX + b.minX * a.width, y: a.minY + (1 - b.maxY) * a.height, width: b.width * a.width, height: b.height * a.height)
            return avoid.contains { $0.intersects(box) } ? nil : SeenText(text: t.string, box: box)   // riftdrive's own windows
        }
    }
}
