import Cocoa
import SwiftUI

/// Rules for a model the owner runs or rents: any server that speaks the common "chat completions" format. No provider is built in.
enum OwnRules {
    enum Address: Equatable { case ok(String, here: Bool), bad(String) }
    /// Unencrypted addresses are allowed only on this Mac, where nothing leaves it. Everything else needs https.
    static func address(_ text: String) -> Address {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 300 else { return .bad("Enter the server's address, for example http://localhost:11434") }
        if !s.contains("://") { let h = s.lowercased(); s = (["localhost", "127.", "[::1]"].contains { h.hasPrefix($0) } ? "http://" : "https://") + s }
        guard var c = URLComponents(string: s), let host = c.host?.lowercased(), !host.isEmpty, c.scheme == "http" || c.scheme == "https" else { return .bad("That is not a web address.") }
        guard c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else { return .bad("Leave out names, passwords and anything after ? or #. A key has its own field.") }
        let four = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        let here = host == "localhost" || host == "[::1]" || host == "::1" || (four.count == 4 && four[0] == 127 && !four.contains(nil))
        guard here || c.scheme == "https" else { return .bad("Over a network the address must start with https, because your words would travel unencrypted. For another computer at home, use an SSH tunnel to localhost.") }
        if here { c.host = "localhost" }     // macOS allows this name without weakening the app's network rules
        var path = c.path; while path.hasSuffix("/") { path.removeLast() }
        for end in ["/chat/completions", "/models"] where path.hasSuffix(end) { path.removeLast(end.count) }
        if path.isEmpty { path = "/v1" }
        c.path = path; return c.string.map { .ok($0, here: here) } ?? .bad("That is not a web address.")
    }
    static func body(model: String, system: String, prompt: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["model": model, "stream": false, "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]]] as [String: Any])
    }
    static func models(_ d: Data) -> [String]? {
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let l = o["data"] as? [[String: Any]] else { return nil }
        return Array(l.compactMap { $0["id"] as? String }.filter { !$0.isEmpty && $0.count <= 200 }.prefix(300))
    }
    struct Answer: Equatable { var text: String?, model = "", why = "" }
    static func used(_ d: Data, asked: String) -> Used? { ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]).map { Used.chat($0["usage"] as? [String: Any], model: $0["model"] as? String ?? asked) } }
    /// `sent`: how many characters went out. A server may silently drop the start of a long request; then the rules or half the screen are missing.
    static func answer(_ d: Data, sent: Int) -> Answer {
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return Answer(why: "The server's reply was not in the expected format.") }
        guard let c = (o["choices"] as? [[String: Any]])?.first, let m = c["message"] as? [String: Any] else { return Answer(why: said(o).map { "The server said: " + $0 } ?? "The server's reply had no answer in it.") }
        if let n = (o["usage"] as? [String: Any])?["prompt_tokens"] as? Int, n > 0, sent > 4000, n * 9 < sent { return Answer(why: "The model read only part of the request, so its answer was not used. Give it a larger context, 32,000 or more, in its own settings.") }
        if c["finish_reason"] as? String == "length" { return Answer(why: "The model ran out of room before finishing. Give it a larger context in its own settings.") }
        var t = m["content"] as? String ?? (m["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        t = t.replacingOccurrences(of: #"(?s)^\s*<think(ing)?>.*?</think(ing)?>"#, with: "", options: .regularExpression)
        if t.range(of: #"^\s*<think(ing)?>"#, options: .regularExpression) != nil { return Answer(why: "The model stopped while still thinking.") }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? Answer(why: "The model sent an empty answer.") : Answer(text: t, model: o["model"] as? String ?? "")
    }
    static func said(_ o: [String: Any]) -> String? {
        let s = (o["error"] as? [String: Any])?["message"] as? String ?? o["error"] as? String ?? o["message"] as? String ?? o["detail"] as? String
        return s.map { String($0.replacingOccurrences(of: #"\S*(sk-|eyJ|Bearer)\S*|\S+@\S+"#, with: "…", options: .regularExpression).components(separatedBy: .newlines).joined(separator: " ").prefix(200)) }
    }
    static func refused(_ status: Int, _ d: Data) -> String {
        let s = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]).flatMap(said).map { "\nThe server said: " + $0 } ?? ""
        switch status {
        case 401, 403: return "The server did not accept the key, or needs one." + s
        case 404: return "The server does not know this model, or does not offer chat completions at this address." + s
        case 413: return "The request is too large for this model." + s
        case 429: return "The server is busy or a limit was reached." + s
        case 300..<400: return "The server points to another address. Enter that one directly." + s
        default: return "The server answered with error \(status)." + s
        }
    }
    static let trial = "Open the app Notes."
    /// Following the step format is what lets a model use the Mac. Nothing from the trial is ever carried out.
    static func follows(_ reply: String) -> Bool {
        let (plan, fault) = Reply.parse(reply); guard fault.isEmpty, let plan else { return false }
        return plan.steps.contains { if case .openApp(let n) = $0 { return n.lowercased() == "notes" }; return false }
    }
}

struct OwnRecord: Codable, Equatable { var address = "", here = true, key = "", model = "", control = false }

/// The connection itself. One request, one answer, no tools, no redirects, no cookies. Nothing runs until the owner presses Check.
@MainActor final class OwnClient {
    private(set) var record = OwnRecord(), lastModel: String?, lastTrace: String?, lastUsed: Used?
    private var work: Task<Void, Never>?, turn = 0
    private let file: SafeFile, net = Net()
    init(file: SafeFile = SafeFile(name: "ownmodel.json", limit: 100_000)) { self.file = file; if case .data(let d) = file.read(), let r = try? JSONDecoder().decode(OwnRecord.self, from: d) { record = r } }
    var busy: Bool { work != nil }
    var connected: Bool { !record.address.isEmpty && !record.model.isEmpty }
    /// Shown wherever a company's name would be, so it is clear where the words go.
    var name: String { record.model.isEmpty ? "your model" : record.model }
    var place: String { record.here ? "this Mac" : URL(string: record.address)?.host ?? "your server" }
    func save(_ r: OwnRecord) -> String? { guard let d = try? JSONEncoder().encode(r) else { return "It could not be saved." }; if let why = file.write(d) { return why }; record = r; lastModel = nil; return nil }
    func remove() -> String? { cancel(); let why = file.remove(); record = OwnRecord(); lastModel = nil; return why }
    func cancel() { turn += 1; work?.cancel(); work = nil }

    func ask(_ prompt: String, system: String, _ done: @escaping (String?, String?, Bool) -> Void) {
        guard work == nil else { return done(nil, "Busy. Nothing was sent.", false) }
        guard connected else { return done(nil, "No model of your own is set up.", false) }
        turn += 1; let id = turn, r = record; lastTrace = nil; lastUsed = nil
        work = Task {
            let a = await self.send(prompt, system, r); guard self.turn == id else { return }
            self.work = nil; if a.0 != nil { self.lastModel = a.3.isEmpty ? r.model : a.3 }; done(a.0, a.1, a.2)
        }
    }
    private func request(_ r: OwnRecord, _ path: String, _ seconds: Double) -> URLRequest? {
        guard let u = URL(string: r.address + path) else { return nil }
        var q = URLRequest(url: u, timeoutInterval: seconds); if !r.key.isEmpty { q.setValue("Bearer " + r.key, forHTTPHeaderField: "Authorization") }
        q.setValue("application/json", forHTTPHeaderField: "Accept"); return q
    }
    private func send(_ prompt: String, _ system: String, _ r: OwnRecord) async -> (String?, String?, Bool, String) {
        guard var q = request(r, "/chat/completions", 300), let b = OwnRules.body(model: r.model, system: system, prompt: prompt) else { return (nil, "The address is not usable. Nothing was sent.", false, "") }
        q.httpMethod = "POST"; q.httpBody = b; q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            let (d, reply) = try await net.session.data(for: q), status = (reply as? HTTPURLResponse)?.statusCode ?? 0
            guard d.count < 4_000_000 else { return (nil, "The reply was too large.", true, "") }
            guard status == 200 else { lastTrace = "http \(status)"; return (nil, OwnRules.refused(status, d), !(400..<500).contains(status), "") }
            lastUsed = OwnRules.used(d, asked: r.model)
            let a = OwnRules.answer(d, sent: prompt.count + system.count); if a.text == nil { lastTrace = "answer not usable" }
            return (a.text, a.text == nil ? a.why : nil, a.text == nil, a.model)
        } catch {
            let n = (error as NSError).code; lastTrace = "network code \(n)"
            // Never reached the server, so it is certain that nothing was read.
            if [NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet].contains(n) { return (nil, "The model's server could not be reached. Is it running? Nothing was sent.", false, "") }
            return (nil, n == NSURLErrorTimedOut ? "The model did not answer within 5 minutes." : "The connection to the model was lost. The request may have been read.", true, "")
        }
    }
    /// Lists the models. Sends no words.
    func models(_ r: OwnRecord) async -> (list: [String], why: String) {
        guard let q = request(r, "/models", 15) else { return ([], "The address is not usable.") }
        guard let (d, reply) = try? await net.session.data(for: q) else { return ([], "The server could not be reached. Is it running?") }
        let s = (reply as? HTTPURLResponse)?.statusCode ?? 0; guard s == 200 else { return ([], OwnRules.refused(s, d)) }
        guard let l = OwnRules.models(d) else { return ([], "The server gave no list of models. You can type the model's name.") }
        return (l, l.isEmpty ? "The server has no model loaded yet." : "")
    }
    /// One fixed sentence, to see whether it answers and can follow the step format.
    func trial(_ r: OwnRecord) async -> (chat: Bool, control: Bool, why: String) {
        let a = await send(Ask.prompt(task: OwnRules.trial, notes: "", steps: 0, sight: nil, apps: ["Finder", "Notes"], fence: "=TRIAL="), Ask.control, r)
        guard let t = a.0 else { return (false, false, a.1 ?? "") }
        return (true, OwnRules.follows(t), "")
    }
}
private final class Net: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    lazy var session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.httpShouldSetCookies = false; c.urlCache = nil; c.timeoutIntervalForResource = 300; return URLSession(configuration: c, delegate: self, delegateQueue: nil) }()
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

// MARK: Window
@MainActor final class OwnWindow {
    private var window: NSWindow?
    let state: OwnState
    init(_ c: OwnClient, use: @escaping () -> Void, removed: @escaping () -> Void) { state = OwnState(c, use, removed) }
    func show() {
        state.load()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
            w.title = "Your Own Model"; w.isReleasedWhenClosed = false; w.isRestorable = false; w.contentMinSize = NSSize(width: 460, height: 460)
            w.contentView = NSHostingView(rootView: OwnView(state: state)); w.center(); window = w
        }
        Front.show(window)
    }
}
@MainActor final class OwnState: ObservableObject {
    @Published var address = ""
    @Published var key = ""
    @Published var model = ""
    @Published var list: [String] = []
    @Published var note = ""
    @Published var good = false
    @Published var working = false
    private var checked: OwnRecord?
    let client: OwnClient, use: () -> Void, removed: () -> Void
    init(_ c: OwnClient, _ u: @escaping () -> Void, _ r: @escaping () -> Void) { client = c; use = u; removed = r }
    func load() { let r = client.record; address = r.address; key = r.key; model = r.model; if r.address.isEmpty { note = "" } }
    var ready: Bool { checked.map { $0.address == typed?.address && $0.key == key && $0.model == model } ?? false }
    private var typed: OwnRecord? { if case .ok(let a, let here) = OwnRules.address(address) { return OwnRecord(address: a, here: here, key: key.trimmingCharacters(in: .whitespacesAndNewlines), model: model.trimmingCharacters(in: .whitespaces)) }; return nil }
    func check() {
        good = false; checked = nil
        if case .bad(let why) = OwnRules.address(address) { note = why; return }
        guard var r = typed else { return }
        working = true; note = "Looking for models…"
        Task {
            let m = await client.models(r); list = m.list
            if r.model.isEmpty { if m.list.count == 1 { r.model = m.list[0]; model = r.model } else { working = false; note = m.why.isEmpty ? "Choose one of \(m.list.count) models, then press Check again." : m.why; return } }
            note = "Trying \(r.model). The first answer can take a minute."
            let t = await client.trial(r); working = false
            guard t.chat else { note = t.why; return }
            r.control = t.control; checked = r; address = r.address; good = t.control
            note = t.control ? "It answers and can use your Mac." : "It answers, but did not follow the step format. It can chat; using your Mac will be unreliable or fail."
        }
    }
    func start() { guard var r = typed, let c = checked else { return }; r.control = c.control; if let why = client.save(r) { note = why } else { note = "Saved. In use now."; use() } }
    func remove() { note = client.remove() ?? "Removed from this Mac."; list = []; checked = nil; address = ""; key = ""; model = ""; removed() }
}
struct OwnView: View {
    @ObservedObject var state: OwnState
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Address", text: $state.address, prompt: Text(verbatim: "http://localhost:11434"))
                    SecureField("Key", text: $state.key, prompt: Text("Only if the server needs one"))
                    TextField("Model", text: $state.model, prompt: Text("Press Check to list them"))
                    if !state.list.isEmpty { Picker("Found there", selection: $state.model) { Text("Choose…").tag(""); ForEach(state.list, id: \.self) { Text($0).tag($0) } } }
                } footer: { Text("Works with any server that offers the common chat completions format, such as Ollama, LM Studio, llama.cpp or vLLM. riftdrive does not download or start models.") }
                Section("What it needs") {
                    Text("To use your Mac it must follow written rules exactly and answer in JSON. Small models often cannot. Check tries this with one fixed sentence.")
                    Text("Give it a context of 32,000 or more. Some servers start with 4,000, which is too little for a full window.")
                    Text("On this Mac, your words stay here unless that server passes them on. With any other address, they go to whoever runs it, and it may cost money.")
                    Text(Sharing.words)
                }.font(.callout)
            }.formStyle(.grouped)
            HStack(alignment: .center) {
                if state.working { ProgressView().controlSize(.small) }
                Text(state.note).font(.callout).foregroundStyle(state.good ? Color.green : Color.secondary).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if state.client.connected { Button("Remove", role: .destructive) { state.remove() } }
                Button("Check") { state.check() }.disabled(state.working || state.address.isEmpty)
                Button("Use This Model") { state.start() }.buttonStyle(.borderedProminent).disabled(state.working || !state.ready)
            }.padding(12)
        }
    }
}
