import Cocoa
import SwiftUI

/// Claude or OpenAI with the owner's own API key, beside the sign-ins. The company bills the key by use; a plan does not cover it.
/// Sources, read 2026-12-30: platform.claude.com/docs/en/api/messages, /api/models/list, /api/versioning, /build-with-claude/handling-stop-reasons;
/// developers.openai.com/api/reference/resources/responses/methods/create and /models/methods/list.
enum KeyMaker: String, CaseIterable {
    case anthropic, openai
    /// How it is named in the menu, on replies and in the usage list.
    var name: String { self == .anthropic ? "Claude API" : "OpenAI API" }
    var company: String { self == .anthropic ? "Anthropic" : "OpenAI" }
    var base: String { self == .anthropic ? "https://api.anthropic.com/v1" : "https://api.openai.com/v1" }
    var file: String { "api-\(rawValue).json" }
    /// Where the owner makes a key and sees what it cost.
    var page: String { self == .anthropic ? "https://platform.claude.com/settings/keys" : "https://platform.openai.com/api-keys" }
    var hint: String { self == .anthropic ? "sk-ant-…" : "sk-…" }
}

/// The formats, without any network, window or file.
enum KeyRules {
    static let version = "2026-10-21", room = 16000     // room: the most one answer may use, its thinking included
    /// nil: fine. A key that plainly belongs to the other company is refused here, so it is never sent to the wrong one.
    static func refuse(_ key: String, _ m: KeyMaker) -> String? {
        if key.isEmpty { return "Paste your \(m.company) API key first." }
        guard key.count >= 20, key.count <= 400, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else { return "That does not look like an API key. Copy it again, without spaces." }
        let claude = key.hasPrefix("sk-ant-")
        if m == .anthropic, !claude, key.hasPrefix("sk-") { return "That looks like an OpenAI key. Nothing was sent." }
        if m == .openai, claude { return "That is an Anthropic key. Nothing was sent." }
        if key.hasPrefix("sk-ant-admin") || key.hasPrefix("sk-admin-") { return "That is an admin key. Use an ordinary API key. Nothing was sent." }
        return nil
    }
    static func request(_ m: KeyMaker, key: String, path: String, seconds: Double, body: Data? = nil) -> URLRequest? {
        guard refuse(key, m) == nil, let u = URL(string: m.base + path) else { return nil }
        var q = URLRequest(url: u, timeoutInterval: seconds)
        if m == .anthropic { q.setValue(key, forHTTPHeaderField: "x-api-key"); q.setValue(version, forHTTPHeaderField: "anthropic-version") } else { q.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        q.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body { q.httpMethod = "POST"; q.httpBody = body; q.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return q
    }
    static func path(_ m: KeyMaker) -> String { m == .anthropic ? "/messages" : "/responses" }
    /// The rules are the same at every step of a task, so Anthropic may reuse them, which costs less.
    static func body(_ m: KeyMaker, model: String, system: String, prompt: String) -> Data? {
        let o: [String: Any] = m == .anthropic
            ? ["model": model, "max_tokens": room, "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]] as [String: Any]], "messages": [["role": "user", "content": prompt]]]
            : ["model": model, "instructions": system, "input": [["role": "user", "content": prompt]], "store": false, "max_output_tokens": room]
        return try? JSONSerialization.data(withJSONObject: o)
    }
    struct Model: Equatable, Hashable { var id: String, name: String }
    static func models(_ m: KeyMaker, _ d: Data) -> [Model]? {
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let l = o["data"] as? [[String: Any]] else { return nil }
        let all = l.compactMap { x in (x["id"] as? String).map { Model(id: $0, name: x["display_name"] as? String ?? $0) } }.filter { !$0.id.isEmpty && $0.id.count <= 120 }
        guard m == .openai else { return Array(all.prefix(60)) }
        // OpenAI lists everything it has. Pictures, sound and search do not answer in words here.
        let other = #"(audio|realtime|image|embedding|tts|transcribe|whisper|moderation|search|instruct|dall|sora|codex)"#
        return Array(all.filter { $0.id.range(of: #"^(gpt-|chatgpt-|o\d)"#, options: .regularExpression) != nil && $0.id.range(of: other, options: .regularExpression) == nil }.prefix(60))
    }
    /// Offered first; the owner sees it and can change it before anything is used.
    static func first(_ m: KeyMaker, _ l: [Model]) -> String { m == .anthropic ? (l.first { $0.id.contains("sonnet") } ?? l.first)?.id ?? "" : l.first?.id ?? "" }
    struct Answer: Equatable { var text: String?, model = "", why = "" }
    static func answer(_ m: KeyMaker, _ d: Data) -> Answer {
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return Answer(why: "\(m.company)'s reply could not be read.") }
        var text = "", cut = false, no = false
        if m == .anthropic {
            // Thinking comes as its own block and is not part of the answer.
            text = (o["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            let end = o["stop_reason"] as? String ?? ""; cut = ["max_tokens", "model_context_window_exceeded", "pause_turn"].contains(end); no = end == "refusal"
        } else {
            for i in o["output"] as? [[String: Any]] ?? [] where i["type"] as? String == "message" { for c in i["content"] as? [[String: Any]] ?? [] { if c["type"] as? String == "output_text" { text += c["text"] as? String ?? "" } else if c["type"] as? String == "refusal" { no = true } } }
            let s = o["status"] as? String ?? ""; cut = s == "incomplete"; if s == "failed" { return Answer(why: OwnRules.said(o).map { "OpenAI said: " + $0 } ?? "OpenAI gave no answer.") }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if no { return Answer(why: "\(m.company) declined to answer this request.") }
        if cut { return Answer(why: "The answer was cut off before it was complete, so it was not used.") }
        return text.isEmpty ? Answer(why: "\(m.company) sent an empty answer.") : Answer(text: text, model: o["model"] as? String ?? "")
    }
    static func used(_ m: KeyMaker, _ d: Data, asked: String) -> Used? {
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        let name = o["model"] as? String ?? asked
        return m == .anthropic ? Used.cli(["usage": o["usage"] as? [String: Any] ?? [:]], model: name) : Used.responses(o["usage"] as? [String: Any], model: name)
    }
    static func refused(_ m: KeyMaker, _ status: Int, _ d: Data) -> String {
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], s = o.flatMap(OwnRules.said).map { "\n\(m.company) said: " + $0 } ?? ""
        switch status {
        case 401: return "\(m.company) did not accept the API key. It may be mistyped, expired or switched off." + s
        case 402: return "\(m.company) reports a billing problem on this account." + s
        case 403: return "This API key may not use that." + s
        case 404: return "\(m.company) does not offer this model to this key. Choose another one." + s
        case 413: return "That was too much text for one request. Start a new task." + s
        case 429: return "\(m.company) reports that a limit or the credit of this key is used up. Try again later or check your account." + s
        case 500...599: return "\(m.company)'s service has a problem right now. Try again shortly." + s
        case 300..<400: return "\(m.company) pointed to another address, which riftdrive does not follow."
        default: return "\(m.company) answered with error \(status)." + s
        }
    }
}

struct KeyRecord: Codable, Equatable { var key = "", model = "", name = "" }

/// One request, one answer, no tools, no redirects, no cookies. The key goes only to its own company, and nothing runs before the owner presses Check.
@MainActor final class KeyClient {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let maker: KeyMaker
    private(set) var record = KeyRecord(), lastModel: String?, lastTrace: String?, lastUsed: Used?
    private var work: Task<Void, Never>?, turn = 0
    private let file: SafeFile, fetch: Fetch
    init(_ m: KeyMaker, file: SafeFile? = nil, fetch: Fetch? = nil) {
        maker = m; self.file = file ?? SafeFile(name: m.file, limit: 20_000)
        let web = NoRedirect(); self.fetch = fetch ?? { try await web.session.data(for: $0) }
        if case .data(let d) = self.file.read(), let r = try? JSONDecoder().decode(KeyRecord.self, from: d) { record = r }
    }
    var busy: Bool { work != nil }
    var connected: Bool { !record.key.isEmpty && !record.model.isEmpty }
    var name: String { maker.name }
    /// The file is encrypted with the key in the login Keychain. Without that nothing is written.
    func save(_ r: KeyRecord) -> String? { guard let d = try? JSONEncoder().encode(r) else { return "It could not be saved." }; if let why = file.write(d) { return why }; record = r; lastModel = nil; return nil }
    func remove() -> String? { cancel(); let why = file.remove(); record = KeyRecord(); lastModel = nil; return why }
    func cancel() { turn += 1; work?.cancel(); work = nil }

    /// The last value is true once the request may have been taken.
    func ask(_ prompt: String, system: String, _ done: @escaping (String?, String?, Bool) -> Void) {
        guard work == nil else { return done(nil, "Busy. Nothing was sent.", false) }
        guard connected else { return done(nil, "No \(maker.company) API key is set up.", false) }
        turn += 1; let id = turn, r = record; lastTrace = nil; lastUsed = nil
        work = Task {
            let a = await self.send(prompt, system, r); guard self.turn == id else { return }
            self.work = nil; if a.0 != nil { self.lastModel = a.3.isEmpty ? r.model : a.3 }; done(a.0, a.1, a.2)
        }
    }
    private func send(_ prompt: String, _ system: String, _ r: KeyRecord) async -> (String?, String?, Bool, String) {
        guard let b = KeyRules.body(maker, model: r.model, system: system, prompt: prompt), let q = KeyRules.request(maker, key: r.key, path: KeyRules.path(maker), seconds: 300, body: b) else { return (nil, "The API key is not usable. Nothing was sent.", false, "") }
        do {
            let (d, reply) = try await fetch(q), status = (reply as? HTTPURLResponse)?.statusCode ?? 0
            guard d.count < 4_000_000 else { return (nil, "The reply was too large.", true, "") }
            guard status == 200 else { lastTrace = "http \(status)"; return (nil, KeyRules.refused(maker, status, d), !(300..<500).contains(status), "") }
            lastUsed = KeyRules.used(maker, d, asked: r.model)
            let a = KeyRules.answer(maker, d); if a.text == nil { lastTrace = "answer not usable" }
            return (a.text, a.text == nil ? a.why : nil, true, a.model)
        } catch {
            let n = (error as NSError).code; lastTrace = "network code \(n)"
            if [NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet].contains(n) { return (nil, "\(maker.company) could not be reached. Nothing was sent.", false, "") }
            return (nil, n == NSURLErrorTimedOut ? "\(maker.company) did not answer within 5 minutes." : "The connection to \(maker.company) was lost. The request may have been read.", true, "")
        }
    }
    /// Asks which models the key may use. Sends the key and no words.
    func models(_ key: String) async -> (list: [KeyRules.Model], why: String) {
        if let why = KeyRules.refuse(key, maker) { return ([], why) }
        guard let q = KeyRules.request(maker, key: key, path: "/models" + (maker == .anthropic ? "?limit=100" : ""), seconds: 20) else { return ([], "The API key is not usable.") }
        guard let (d, reply) = try? await fetch(q) else { return ([], "\(maker.company) could not be reached.") }
        let s = (reply as? HTTPURLResponse)?.statusCode ?? 0; guard s == 200 else { return ([], KeyRules.refused(maker, s, d)) }
        let l = KeyRules.models(maker, d) ?? []; return (l, l.isEmpty ? "\(maker.company) listed no model for this key." : "")
    }
}
private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    lazy var session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.httpShouldSetCookies = false; c.urlCache = nil; c.timeoutIntervalForResource = 300; return URLSession(configuration: c, delegate: self, delegateQueue: nil) }()
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

// MARK: Window
@MainActor final class KeyWindow {
    private var window: NSWindow?
    let state: KeyState
    init(_ c: KeyClient, use: @escaping () -> Void, removed: @escaping () -> Void) { state = KeyState(c, use, removed) }
    func show() {
        state.load()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 540), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
            w.title = state.client.maker.name + " Key"; w.isReleasedWhenClosed = false; w.isRestorable = false; w.contentMinSize = NSSize(width: 460, height: 440)
            w.contentView = NSHostingView(rootView: KeyView(state: state)); w.center(); window = w
        }
        Front.show(window)
    }
}
@MainActor final class KeyState: ObservableObject {
    @Published var key = ""
    @Published var model = ""
    @Published var list: [KeyRules.Model] = []
    @Published var note = ""
    @Published var good = false
    @Published var working = false
    private var checked = ""
    let client: KeyClient, use: () -> Void, removed: () -> Void
    init(_ c: KeyClient, _ u: @escaping () -> Void, _ r: @escaping () -> Void) { client = c; use = u; removed = r }
    /// A saved key is never shown again, only that there is one.
    func load() { key = ""; model = client.record.model; good = false; note = client.connected ? "A key is saved on this Mac. Press Check to list its models, or paste another key." : "" }
    private var typed: String { let k = key.trimmingCharacters(in: .whitespacesAndNewlines); return k.isEmpty ? client.record.key : k }
    var ready: Bool { !checked.isEmpty && checked == typed && !model.isEmpty }
    func check() {
        let k = typed; good = false; checked = ""
        if let why = KeyRules.refuse(k, client.maker) { note = why; return }
        working = true; note = "Asking \(client.maker.company) which models this key may use…"
        Task {
            let m = await client.models(k); working = false; list = m.list
            guard m.why.isEmpty else { note = m.why; return }
            if !m.list.contains(where: { $0.id == model }) { model = KeyRules.first(client.maker, m.list) }
            checked = k; good = true; note = "The key works. Choose a model, then press Use This Key."
        }
    }
    func start() {
        guard ready else { return }
        if let why = client.save(KeyRecord(key: typed, model: model, name: list.first { $0.id == model }?.name ?? model)) { note = why } else { key = ""; note = "Saved, encrypted on this Mac. In use now."; use() }
    }
    func remove() { note = client.remove() ?? "Removed from this Mac. To switch the key off for good, delete it at \(client.maker.company) too."; list = []; checked = ""; key = ""; model = ""; good = false; removed() }
}
struct KeyView: View {
    @ObservedObject var state: KeyState
    var body: some View {
        let m = state.client.maker
        VStack(spacing: 0) {
            Form {
                Section {
                    SecureField("API key", text: $state.key, prompt: Text(verbatim: state.client.connected ? "Saved. Paste a new one to replace it" : m.hint))
                    if !state.list.isEmpty { Picker("Model", selection: $state.model) { ForEach(state.list, id: \.id) { Text($0.name).tag($0.id) } } } else if !state.model.isEmpty { LabeledContent("Model", value: state.model) }
                } footer: { if let u = URL(string: m.page) { SwiftUI.Link("Make or manage keys at \(m.company)", destination: u) } }
                Section("Good to know") {
                    Text("\(m.company) charges this key for every request, by the amount of text. A \(m == .anthropic ? "Claude" : "ChatGPT") plan does not cover it. One task can use many requests. You can set a spending limit in your \(m.company) account.")
                    Text("The key is kept encrypted on this Mac and is sent only to \(m.company). Check sends the key and none of your words.")
                    Text("While this is the chosen assistant, your words, this conversation's notes and the text of apps you allow go to \(m.company). \(Sharing.words)")
                }.font(.callout)
            }.formStyle(.grouped)
            HStack(alignment: .center) {
                if state.working { ProgressView().controlSize(.small) }
                Text(state.note).font(.callout).foregroundStyle(state.good ? Color.green : Color.secondary).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if state.client.connected { Button("Remove", role: .destructive) { state.remove() } }
                Button("Check") { state.check() }.disabled(state.working)
                Button("Use This Key") { state.start() }.buttonStyle(.borderedProminent).disabled(state.working || !state.ready)
            }.padding(12)
        }
    }
}
