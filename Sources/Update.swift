import Cocoa

// Updates, only when the owner asks. GitHub says which releases there are; a click then opens the newest one's page in the browser.
// The app downloads nothing and never replaces itself. macOS checks the signature when the downloaded app is opened.
// What leaves the Mac is an ordinary request for a public list. No version, name or number is sent.

struct Release: Equatable { var version = "", tag = "", preview = false }

enum UpdateRules {
    static let project = "ivanontech/riftdrive"
    /// The whole list, because GitHub's "latest" leaves out previews.
    static let list = "https://api.github.com/repos/\(project)/releases?per_page=20", largest = 2_000_000

    static func parts(_ v: String) -> [Int]? {
        let p = v.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...4).contains(p.count), p.allSatisfy({ (1...6).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } && ($0 == "0" || $0.first != "0") }) else { return nil }
        return p.compactMap { Int($0) }
    }
    static func newer(_ a: String, than b: String) -> Bool {
        guard var x = parts(a), var y = parts(b) else { return false }
        while x.count < 4 { x.append(0) }; while y.count < 4 { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }
    /// The newest published release that has a DMG. nil when there is none. Throws when the answer is not a list.
    static func read(_ d: Data) throws -> Release? {
        guard d.count <= largest, let l = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        var best: Release?
        for o in l {
            guard let t = o["tag_name"] as? String, t.hasPrefix("v"), parts(String(t.dropFirst())) != nil, o["draft"] as? Bool == false,
                  (o["assets"] as? [[String: Any]] ?? []).contains(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true && $0["state"] as? String == "uploaded" }) else { continue }
            let r = Release(version: String(t.dropFirst()), tag: t, preview: o["prerelease"] as? Bool == true)
            if best.map({ newer(r.version, than: $0.version) }) ?? true { best = r }
        }
        return best
    }
    /// 404: the project is not public. That is not the same as no connection.
    static func answer(_ code: Int, _ d: Data) throws -> Release? {
        if code == 404 { return nil }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try read(d)
    }
    /// Made here from checked numbers. An address in the list is ignored.
    static func page(_ r: Release) -> URL? { parts(r.version) == nil || r.tag != "v" + r.version ? nil : URL(string: "https://github.com/\(project)/releases/tag/\(r.tag)") }
}

/// No cookies, no cache, no redirects, so it can only talk to GitHub's own address.
final class UpdateNet: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.httpShouldSetCookies = false; c.urlCache = nil; c.timeoutIntervalForRequest = 20; c.timeoutIntervalForResource = 40; c.httpAdditionalHeaders = ["User-Agent": "riftdrive", "Accept": "application/vnd.github+json"]; return URLSession(configuration: c, delegate: self, delegateQueue: nil) }()
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func list() async throws -> Release? {
        let (d, r) = try await session.data(for: URLRequest(url: URL(string: UpdateRules.list)!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData))
        return try UpdateRules.answer((r as? HTTPURLResponse)?.statusCode ?? 0, d)
    }
}

/// The steps, without any window.
@MainActor final class Updater {
    enum State: Equatable { case idle, checking, newest, none, offer(Release), failed }
    private(set) var state = State.idle { didSet { onChange?() } }
    var onChange: (() -> Void)?
    let current: String
    private let list: @Sendable () async throws -> Release?
    private var work: Task<Void, Never>?
    init(current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0", list: (@Sendable () async throws -> Release?)? = nil) {
        self.current = current; let net = UpdateNet(); self.list = list ?? { try await net.list() }
    }
    func check() {
        guard work == nil else { return }
        state = .checking
        work = Task { [list, current] in
            var out: State
            do { let r = try await list(); out = r.map { UpdateRules.newer($0.version, than: current) ? .offer($0) : .newest } ?? .none } catch { out = .failed }
            self.work = nil; self.state = out
        }
    }
    func cancel() { work?.cancel() }
}

@MainActor final class UpdateWindow: NSObject {
    let updater: Updater
    private(set) var window: NSWindow?
    private let words = NSTextField(wrappingLabelWithString: ""), note = NSTextField(wrappingLabelWithString: ""), go = NSButton(title: "", target: nil, action: nil), later = NSButton(title: "Later", target: nil, action: nil)
    private let opener: (URL) -> Void
    init(_ u: Updater? = nil, opener: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) { updater = u ?? Updater(); self.opener = opener; super.init(); updater.onChange = { [weak self] in self?.refresh() } }

    /// The menu item. Choosing it is the only thing that ever asks GitHub.
    @objc func open() { build(); Front.show(window); updater.check() }
    func build() {
        guard window == nil else { return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 230), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        Plain.dress(w, "Updates"); Plain.quiet(note); go.target = self; go.action = #selector(pressed); go.keyEquivalent = "\r"; later.target = self; later.action = #selector(closed)
        let buttons = NSStackView(views: [go, later]), all = NSStackView(views: [Plain.head("Updates"), words, buttons, note])
        all.orientation = .vertical; all.alignment = .leading; all.spacing = 14; all.edgeInsets = NSEdgeInsets(top: 44, left: 28, bottom: 24, right: 28); all.translatesAutoresizingMaskIntoConstraints = false
        let c = w.contentView!; c.addSubview(all)
        NSLayoutConstraint.activate([all.topAnchor.constraint(equalTo: c.topAnchor), all.bottomAnchor.constraint(lessThanOrEqualTo: c.bottomAnchor), all.leadingAnchor.constraint(equalTo: c.leadingAnchor), all.trailingAnchor.constraint(equalTo: c.trailingAnchor),
            words.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -56), note.widthAnchor.constraint(equalTo: words.widthAnchor)])
        w.center(); window = w; refresh()
    }
    private(set) var said = "", offers = ""
    func refresh() {
        let mine = "You have version \(updater.current)."; var button = "", small = "This asks GitHub for the list of versions. Nothing about you or your version is sent, but GitHub sees your IP address."
        switch updater.state {
        case .idle: said = mine; button = "Check for Updates"
        case .checking: said = "Looking on GitHub…"
        case .newest: said = "\(mine) It is the newest one."
        case .none: said = "\(mine) There is no version to download on GitHub yet."
        case .offer(let r): said = "riftdrive \(r.version)\(r.preview ? ", a preview," : "") is available. \(mine)"; button = "Open Download Page"; small = "Opens GitHub in your browser. Download the DMG there, quit riftdrive, drag the new one to Applications and choose Replace. Your tasks stay."
        case .failed: said = "GitHub did not answer. Try again later."; button = "Try Again"
        }
        offers = button; words.stringValue = said; note.stringValue = small; go.title = button; go.isHidden = button.isEmpty
        later.title = button.isEmpty ? "Close" : "Later"
    }
    @objc func pressed() {
        switch updater.state {
        case .offer(let r): if let u = UpdateRules.page(r) { opener(u) }
        case .checking: break
        default: updater.check()
        }
    }
    @objc private func closed() { updater.cancel(); window?.orderOut(nil) }
}
