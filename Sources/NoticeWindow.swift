import Cocoa

// riftdrive > Before You Use riftdrive…   It asks for no permission and uses no network.

/// The same responsibility wording as the site. Shown once per version of the wording, and any time from the menu.
@MainActor final class NoticeWindow: NSObject {
    static let place = "RiftDrive.notice.v1"
    private let defaults: UserDefaults
    private(set) var window: NSWindow?
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var read: Bool { defaults.string(forKey: Self.place) == Notice.version }
    func showIfNew() { if !read { show() } }
    func show() { build(); Front.show(window) }

    static func text() -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ s: String, _ font: NSFont, after: CGFloat = 8, bullet: Bool = false) {
            let p = NSMutableParagraphStyle(); p.paragraphSpacing = after; if bullet { p.headIndent = 14; p.tabStops = [NSTextTab(textAlignment: .left, location: 14)] }
            out.append(NSAttributedString(string: (bullet ? "•\t" : "") + s + "\n", attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: p]))
        }
        let plain = NSFont.systemFont(ofSize: 13), bold = NSFont.systemFont(ofSize: 13, weight: .semibold)
        add(Notice.lead, plain, after: 12)
        add("You are responsible for", bold, after: 4); for s in Notice.yours { add(s, plain, after: 3, bullet: true) }
        add("", plain, after: 0); add("Do not use it for", bold, after: 4); for s in Notice.avoid { add(s, plain, after: 3, bullet: true) }
        add("", plain, after: 0); add("What we are not responsible for", bold, after: 4); add(Notice.limit, plain); add(Notice.rights, plain, after: 0)
        return out
    }
    func build() {
        guard window == nil else { return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        Plain.dress(w, "Before You Use It")
        let head = Plain.head(Notice.title), words = NSTextView(frame: NSRect(x: 0, y: 0, width: 464, height: 400)), box = NSScrollView(), ok = NSButton(title: "I Understand", target: self, action: #selector(understood))
        words.isEditable = false; words.drawsBackground = false; words.isVerticallyResizable = true; words.autoresizingMask = [.width]; words.textContainerInset = .zero; words.textContainer?.lineFragmentPadding = 0; words.textStorage?.setAttributedString(Self.text())
        box.documentView = words; box.hasVerticalScroller = true; box.drawsBackground = false; box.borderType = .noBorder; ok.keyEquivalent = "\r"
        let all = NSStackView(views: [head, box, ok]); all.orientation = .vertical; all.alignment = .leading; all.spacing = 16; all.edgeInsets = NSEdgeInsets(top: 44, left: 28, bottom: 24, right: 28); all.translatesAutoresizingMaskIntoConstraints = false
        let c = w.contentView!; c.addSubview(all)
        NSLayoutConstraint.activate([all.topAnchor.constraint(equalTo: c.topAnchor), all.bottomAnchor.constraint(equalTo: c.bottomAnchor), all.leadingAnchor.constraint(equalTo: c.leadingAnchor), all.trailingAnchor.constraint(equalTo: c.trailingAnchor), box.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -56)])
        w.center(); window = w
    }
    @objc func understood() { defaults.set(Notice.version, forKey: Self.place); window?.orderOut(nil) }
}
