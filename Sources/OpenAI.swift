import Cocoa
import Network

/// ChatGPT through OpenAI's own "Sign in with ChatGPT". The browser does the sign-in; riftdrive never sees a password.
/// Nothing here runs until the owner presses Continue with ChatGPT. Tokens stay in one private file on this Mac.
@MainActor final class OpenAIClient {
    enum State: Equatable { case off, signingIn, ready, noPlan }
    private(set) var state = State.off, models: [OpenAIRules.Model] = [], lastModel: String?, message = ""
    /// Codes from the newest failure, for the diagnostics log. No sentences.
    private(set) var lastTrace: String?, lastUsed: Used?
    /// Seconds until the first words of the last answer came, for the log. And the answer so far, at most ten times a second.
    private(set) var lastFirst: Double?
    var onText: ((String) -> Void)?
    private var record: OpenAIRecord, work: Task<Void, Never>?, turn = 0, door: Door?, renewing: Task<String?, Never>?
    private let file = SafeFile(name: "openai.json", limit: 200_000), web = Web()
    var busy: Bool { work != nil }
    var connected: Bool { state == .ready }
    var email: String { record.email }
    var model: String { get { record.model } set { record.model = newValue; if record.signedIn { _ = save() } } }

    init() {
        record = OpenAIRecord(host: "urn:uuid:" + UUID().uuidString.lowercased())
        if case .data(let d) = file.read(), let r = try? JSONDecoder().decode(OpenAIRecord.self, from: d) { record = r; _ = file.protect(d); if r.signedIn { state = r.canUsePlan ? .ready : .noPlan } }
    }
    private func save() -> String? { (try? JSONEncoder().encode(record)).map { file.write($0) } ?? "The sign-in could not be saved." }

    // MARK: Sign in and out
    func signIn(_ done: @escaping (Bool, String) -> Void) {
        guard work == nil else { return done(false, "Busy. Press Stop first.") }
        turn += 1; let id = turn, before = state; state = .signingIn
        work = Task {
            let (ok, text) = await self.signInSteps()
            guard self.turn == id else { return }
            self.work = nil; self.door?.close(); self.door = nil
            if !ok { self.state = before == .signingIn ? .off : before }
            self.message = text; done(ok, text)
        }
    }
    private func signInSteps() async -> (Bool, String) {
        // The identifier for this Mac must be kept before the first sign-in.
        if let why = save() { return (false, why) }
        guard let door = await Door.open() else { return (false, "A local port for the browser could not be opened.") }
        self.door = door
        let a = OpenAIRules.Attempt(state: OpenAIRules.random(), nonce: OpenAIRules.random(), verifier: OpenAIRules.random(48), redirect: "http://127.0.0.1:\(door.port)\(OpenAIRules.path)", client: record.client.isEmpty ? OpenAIRules.firstClient : record.client)
        guard let url = OpenAIRules.signInURL(a, record), NSWorkspace.shared.open(url) else { return (false, "The browser could not be opened.") }
        guard let result = await door.wait(a, seconds: 300) else { return (false, "Sign-in was not finished in time. Nothing was connected.") }
        guard !Task.isCancelled else { return (false, "Stopped.") }
        guard case .code(let code, let client) = result else {
            if case .bad(let why) = result { return (false, why) }
            return (false, "You did not allow it, so ChatGPT is not connected.")
        }
        guard let (status, d) = await web.post(OpenAIRules.token, [("grant_type", "authorization_code"), ("client_id", client), ("code", code), ("code_verifier", a.verifier), ("redirect_uri", a.redirect), ("resource", OpenAIRules.resource)]),
              status == 200, let t = Self.object(d) else { return (false, "OpenAI did not complete the sign-in.") }
        guard let id = t["id_token"] as? String, let keys = await keys(), let who = OpenAIRules.check(id, keys: keys, client: client, nonce: a.nonce) else { return (false, "OpenAI's identity reply could not be verified, so nothing was saved.") }
        guard record.subject.isEmpty || record.subject == who.subject else { return (false, "That is a different ChatGPT account. Disconnect the first one before changing accounts.") }
        guard !Task.isCancelled else { return (false, "Stopped.") }
        record.client = client; record.subject = who.subject; record.email = who.email; record.idToken = id
        guard take(t) else { return (false, "OpenAI sent no usable access.") }
        if let why = save() { record.clearTokens(); return (false, why) }
        guard record.canUsePlan else { state = .noPlan; return (true, "Signed in, but plan use was not allowed, so ChatGPT cannot answer here.") }
        state = .ready; await loadModels()
        return (true, models.isEmpty ? "Signed in. OpenAI listed no models for this account." : "")
    }
    private func take(_ t: [String: Any]) -> Bool {
        guard let access = t["access_token"] as? String, !access.isEmpty else { return false }
        record.access = access; if let r = t["refresh_token"] as? String, !r.isEmpty { record.refresh = r }
        if let i = t["id_token"] as? String, !i.isEmpty { record.idToken = i }
        if let s = t["scope"] as? String { record.scopes = s.split(separator: " ").map(String.init) }
        record.expires = Date().addingTimeInterval((t["expires_in"] as? Double) ?? 3600); return true
    }
    /// Ends the session at OpenAI and deletes the tokens here. The registration number is kept, as OpenAI asks.
    func signOut(_ done: @escaping (String) -> Void) {
        cancel(); let refresh = record.refresh, client = record.client
        record.clearTokens(); state = .off; models = []; lastModel = nil
        let kept = save()
        Task {
            var ok = refresh.isEmpty
            if !ok, let d = await self.discovery(), let u = d["revocation_endpoint"] as? String, Self.official(u) { ok = await self.web.post(u, [("token", refresh), ("token_type_hint", "refresh_token"), ("client_id", client)])?.0 == 200 }
            done((kept.map { $0 + " " } ?? "") + (ok ? "ChatGPT is disconnected." : "Disconnected here. OpenAI did not confirm it, so also remove riftdrive in ChatGPT Settings."))
        }
    }
    func cancel() { turn += 1; work?.cancel(); work = nil; door?.close(); door = nil; if state == .signingIn { state = record.signedIn ? (record.canUsePlan ? .ready : .noPlan) : .off } }

    // MARK: Ask
    /// One request, one answer, no tools. The last value is true once it may have been taken by OpenAI.
    func ask(_ prompt: String, system: String, _ done: @escaping (String?, String?, Bool) -> Void) {
        guard work == nil else { return done(nil, "Busy. Nothing was sent.", false) }
        guard state == .ready else { return done(nil, "ChatGPT is not connected.", false) }
        turn += 1; let id = turn; lastTrace = nil; lastUsed = nil; lastFirst = nil
        work = Task {
            let r = await self.answer(prompt, system)
            guard self.turn == id else { return }
            self.work = nil; done(r.0, r.1, r.2)
        }
    }
    private func answer(_ prompt: String, _ system: String) async -> (String?, String?, Bool) {
        guard let access = await fresh() else { return (nil, message.isEmpty ? "ChatGPT needs you to sign in again. Nothing was sent." : message, false) }
        if models.isEmpty { await loadModels() }
        guard !record.model.isEmpty, let body = OpenAIRules.body(model: record.model, system: system, prompt: prompt), let url = URL(string: OpenAIRules.resource + "/responses") else { return (nil, "Choose a ChatGPT model first. Nothing was sent.", false) }
        var q = URLRequest(url: url, timeoutInterval: 120); q.httpMethod = "POST"; q.httpBody = body
        q.setValue("Bearer " + access, forHTTPHeaderField: "Authorization"); q.setValue("application/json", forHTTPHeaderField: "Content-Type"); q.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        guard !Task.isCancelled else { return (nil, "Stopped", false) }
        var s = OpenAIRules.Stream()
        do {
            let (bytes, reply) = try await web.session.bytes(for: q)
            let status = (reply as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                var d = Data(); for try await b in bytes { d.append(b); if d.count > 65_536 { break } }
                let why = OpenAIRules.Refusal(Self.object(d) ?? [:], status: status, place: "before a reply"); lastTrace = why.trace + Self.number(reply)
                return (nil, why.words, !why.refused)   // a clear refusal was not answered, so it may be tried again by hand
            }
            let began = ProcessInfo.processInfo.systemUptime; var told = began, n = 0
            for try await l in bytes.lines {
                s.line(l); if s.done || s.refusal != nil { break }
                guard s.text.count != n else { continue }; n = s.text.count
                let at = ProcessInfo.processInfo.systemUptime; if lastFirst == nil { lastFirst = at - began }
                if at - told >= 0.1 { told = at; onText?(s.text) }
            }
            lastUsed = s.used
            if let why = s.refusal { lastTrace = why.trace + Self.number(reply); return (nil, why.words, !(why.refused && s.text.isEmpty)) }
        } catch {
            lastTrace = "connection lost, code \((error as NSError).code), after \(s.last.isEmpty ? "nothing" : s.last)"
            return (nil, "The connection to ChatGPT was lost. The request may have been sent.", true) }
        lastModel = s.model.isEmpty ? nil : s.model
        let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.done || text.isEmpty { lastTrace = "ended without an answer, last event \(s.last.isEmpty ? "none" : s.last)" }
        return s.done && !text.isEmpty ? (text, nil, true) : (nil, "ChatGPT ended without a complete answer.", true)
    }
    /// OpenAI's number for this request, which its support can look up. Not a secret.
    private static func number(_ r: URLResponse) -> String {
        let n = (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-request-id") ?? ""
        return n.range(of: "^[A-Za-z0-9_-]{8,80}$", options: .regularExpression) == nil ? "" : ", request \(n)"
    }
    private func loadModels() async {
        guard let access = await fresh(), let u = URL(string: OpenAIRules.resource + "/models") else { return }
        var q = URLRequest(url: u, timeoutInterval: 20); q.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        guard let (status, d) = await web.send(q), status == 200 else { return }
        models = OpenAIRules.models(d)
        // Never replaces a choice. With none made yet, OpenAI's first listed model is used and shown.
        if record.model.isEmpty, let m = models.first { record.model = m.id; _ = save() }
    }
    /// One renewal at a time, because each renewal token works once.
    private func fresh() async -> String? {
        if record.expires.timeIntervalSinceNow > 120, !record.access.isEmpty { return record.access }
        if let r = renewing { return await r.value }
        guard !record.refresh.isEmpty else { return nil }
        let r = Task { () -> String? in
            self.message = ""
            guard let (status, d) = await self.web.post(OpenAIRules.token, [("grant_type", "refresh_token"), ("client_id", self.record.client), ("refresh_token", self.record.refresh), ("resource", OpenAIRules.resource)]) else { self.message = "OpenAI could not be reached. Nothing was sent."; return nil }
            let t = Self.object(d) ?? [:]
            if status == 200, self.take(t) { if let why = self.save() { self.message = why }; return self.record.access }
            let code = t["error"] as? String ?? (t["error"] as? [String: Any])?["code"] as? String ?? ""
            if OpenAIRules.deadRefresh.contains(code) { self.record.clearTokens(); _ = self.save(); self.state = .off; self.message = "ChatGPT needs you to sign in again. Nothing was sent." } else { self.message = "OpenAI did not renew the sign-in. Nothing was sent." }
            return nil
        }
        renewing = r; let v = await r.value; renewing = nil; return v
    }
    private func discovery() async -> [String: Any]? {
        guard let u = URL(string: OpenAIRules.issuer + "/.well-known/openid-configuration"), let (s, d) = await web.send(URLRequest(url: u, timeoutInterval: 15)), s == 200 else { return nil }
        return Self.object(d)
    }
    private func keys() async -> [[String: Any]]? {
        guard let d = await discovery(), d["issuer"] as? String == OpenAIRules.issuer, let s = d["jwks_uri"] as? String, Self.official(s), let u = URL(string: s), let (code, k) = await web.send(URLRequest(url: u, timeoutInterval: 15)), code == 200 else { return nil }
        return Self.object(k)?["keys"] as? [[String: Any]]
    }
    private static func official(_ s: String) -> Bool { guard let u = URL(string: s), u.scheme == "https", let h = u.host else { return false }; return h == "openai.com" || h.hasSuffix(".openai.com") }
    private static func object(_ d: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }
}

/// No cookies, cache or redirects, so a token can only go to the address it was meant for.
private final class Web: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    lazy var session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.httpShouldSetCookies = false; c.urlCache = nil; return URLSession(configuration: c, delegate: self, delegateQueue: nil) }()
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func send(_ q: URLRequest) async -> (Int, Data)? {
        guard let (d, r) = try? await session.data(for: q), d.count < 1_000_000 else { return nil }
        return ((r as? HTTPURLResponse)?.statusCode ?? 0, d)
    }
    func post(_ url: String, _ q: [(String, String)]) async -> (Int, Data)? {
        guard let u = URL(string: url) else { return nil }
        var r = URLRequest(url: u, timeoutInterval: 30); r.httpMethod = "POST"; r.httpBody = Data(OpenAIRules.form(q).utf8); r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return await send(r)
    }
}

/// The one local address the browser returns to. Reachable only from this Mac, and only during a sign-in.
private final class Door: @unchecked Sendable {
    let port: UInt16
    private let listener: NWListener, queue: DispatchQueue, lock = NSLock()
    private var attempt: OpenAIRules.Attempt?, done: Once<OpenAIRules.Return?>?
    private init(_ l: NWListener, _ p: UInt16, _ q: DispatchQueue) { listener = l; port = p; queue = q }
    static func open() async -> Door? {
        let how = NWParameters.tcp; how.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any); how.acceptLocalOnly = true
        guard let l = try? NWListener(using: how) else { return nil }
        let q = DispatchQueue(label: "local.opendive.signin"), box = Box()
        l.newConnectionHandler = { c in if let d = box.door { d.serve(c) } else { c.cancel() } }
        let port: UInt16? = await withCheckedContinuation { c in
            let once = Once<UInt16?>(c)
            l.stateUpdateHandler = { s in switch s { case .ready: once.end(l.port?.rawValue); case .failed, .cancelled: once.end(nil); default: break } }
            l.start(queue: q); q.asyncAfter(deadline: .now() + 5) { once.end(nil) }
        }
        guard let port, port != 0 else { l.cancel(); return nil }
        let d = Door(l, port, q); box.door = d; return d
    }
    private final class Box: @unchecked Sendable { weak var door: Door? }
    func wait(_ a: OpenAIRules.Attempt, seconds: Double) async -> OpenAIRules.Return? {
        await withCheckedContinuation { c in
            let once = Once<OpenAIRules.Return?>(c)
            lock.lock(); attempt = a; done = once; lock.unlock()
            queue.asyncAfter(deadline: .now() + seconds) { once.end(nil) }
        }
    }
    func close() { listener.cancel(); lock.lock(); let d = done; done = nil; lock.unlock(); d?.end(nil) }
    private func serve(_ c: NWConnection) { c.start(queue: queue); queue.asyncAfter(deadline: .now() + 10) { c.cancel() }; read(c, Data()) }
    private func read(_ c: NWConnection, _ had: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] d, _, ended, _ in
            guard let self else { return c.cancel() }
            let all = had + (d ?? Data())
            guard let end = all.range(of: Data("\r\n".utf8)) else { if ended || all.count > 16384 { c.cancel() } else { self.read(c, all) }; return }
            let first = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: " ")
            self.lock.lock(); let a = self.attempt; self.lock.unlock()
            let r: OpenAIRules.Return = first.count == 3 && first[0] == "GET" ? a.map { OpenAIRules.back(first[1], $0) } ?? .notOurs : .notOurs
            let ours = r != .notOurs, text = ours ? "You can close this page and go back to riftdrive." : "Not found"
            let page = "HTTP/1.1 \(ours ? "200 OK" : "404 Not Found")\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(text.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(text)"
            c.send(content: Data(page.utf8), completion: .contentProcessed { _ in c.cancel() })
            if ours { self.lock.lock(); let d = self.done; self.done = nil; self.lock.unlock(); d?.end(r) }
        }
    }
}
