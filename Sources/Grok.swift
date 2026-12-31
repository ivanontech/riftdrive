import Cocoa
import Security

/// Grok through xAI's own program, Grok Build. The sign-in, also with an X account, happens between that program and xAI's page.
/// riftdrive never sees a password or token and has no client of its own at xAI.
enum GrokRules {
    static let page = "https://docs.grok.com/build"
    /// xAI's documented way for other apps: Grok Build as an agent over a pipe (Agent Client Protocol).
    /// riftdrive offers it no files and no terminal, refuses every tool, and does the steps itself with its own questions.
    static let arguments = ["agent", "--no-leader", "stdio"]
    /// A clean environment. An API key is refused, so a key from elsewhere can never be billed.
    static func environment(home: String, user: String, temp: String) -> [String: String] {
        ["HOME": home, "USER": user, "LOGNAME": user, "TMPDIR": temp, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
         "GROK_DISABLE_API_KEY_AUTH": "1", "GROK_DISABLE_AUTOUPDATER": "1", "GROK_MEMORY": "0", "GROK_SUBAGENTS": "0", "GROK_WORKFLOWS": "0", "GROK_WEB_FETCH": "0",
         "GROK_TELEMETRY_TRACE_UPLOAD": "0", "GROK_CLAUDE_HOOKS_ENABLED": "0", "GROK_CURSOR_HOOKS_ENABLED": "0"]
    }
    struct Refusal: Equatable { var why: String, sent: Bool, login = false }
    /// What an error means. `asked`: the question had already gone out.
    static func refusal(_ message: String, asked: Bool) -> Refusal {
        let m = message.lowercased(); func has(_ p: String) -> Bool { m.range(of: p, options: .regularExpression) != nil }
        if has(#"not (signed|logged) in|log ?in|sign ?in|unauthori[sz]ed|\b401\b|authenticat"#) { return Refusal(why: "Grok Build is not signed in, or xAI did not accept the sign-in. Choose Sign In under Grok.", sent: false, login: true) }
        if has(#"\b403\b|permission|subscription|entitle"#) { return Refusal(why: "xAI does not allow this account or plan to use Grok Build here. A sign-in alone does not include every use of Grok.", sent: false) }
        if has(#"\b429\b|limit|quota|exhausted|credits"#) { return Refusal(why: "Your Grok use limit is reached, or xAI is limiting requests. See Usage at grok.com.", sent: false) }
        return Refusal(why: "Grok Build gave no answer." + (asked ? " The request may have been read." : ""), sent: asked)
    }
    /// Who signed the program, as macOS vouches for it. nil: not signed with an Apple Developer ID, or changed since.
    static func signer(_ path: String) -> (team: String, name: String)? {
        var code: SecStaticCode?, need: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" as CFString, [], &need) == errSecSuccess,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), need) == errSecSuccess else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess, let d = info as? [String: Any], let team = d[kSecCodeInfoTeamIdentifier as String] as? String else { return nil }
        let leaf = (d[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        return (team, leaf.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? team)
    }
}

@MainActor final class GrokClient {
    enum State { case missing, signedOut, ready }
    private(set) var lastModel: String?, lastTrace: String?, lastUsed: Used?
    private var child: Process?, turn = 0, refused = false
    private let home: String, signer: (String) -> (team: String, name: String)?, store: UserDefaults
    init(home: String = NSHomeDirectory(), store: UserDefaults = .standard, signer: @escaping (String) -> (team: String, name: String)? = GrokRules.signer) { self.home = home; self.store = store; self.signer = signer }
    /// Only the places Grok's own installer uses.
    var path: String? { [home + "/.grok/bin/grok", "/usr/local/bin/grok", "/opt/homebrew/bin/grok"].first { FileManager.default.isExecutableFile(atPath: $0) }}
    /// The program itself, behind the links Grok's installer makes. Its signature is checked; it is started by the name "grok", because it goes by that name.
    private var real: String? { path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }
    /// Whether a sign-in is there. The file is never opened; whether xAI still accepts it shows with the first answer.
    var state: State { path == nil ? .missing : refused || !FileManager.default.fileExists(atPath: home + "/.grok/auth.json") ? .signedOut : .ready }
    var trusted: String? { get { store.string(forKey: "grok.team") } set { store.set(newValue, forKey: "grok.team") } }
    var connected: Bool { trusted != nil && state == .ready }
    var busy: Bool { child != nil }
    func who() -> (team: String, name: String)? { real.flatMap(signer) }
    func forget() { cancel(); trusted = nil; lastModel = nil }
    func cancel() {
        turn += 1; guard let c = child else { return }; child = nil
        let pid = c.processIdentifier; c.terminate(); DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if c.isRunning { kill(pid, SIGKILL) } }
    }
    /// xAI's own program opens the browser and waits there. Nothing of it passes through riftdrive.
    func signIn(_ done: @escaping (String?) -> Void) {
        run(["login"], input: nil, seconds: 300) { [weak self] _, code, why in
            if code == 0 { self?.refused = false }
            done(code == 0 ? (self?.state == .ready ? nil : "Grok Build reported success, but no sign-in is saved.") : why ?? "The Grok sign-in did not finish.")
        }
    }
    func ask(_ prompt: String, system: String, _ done: @escaping (String?, String?, Bool) -> Void) {
        lastUsed = nil; lastTrace = nil
        guard connected else { return done(nil, "Grok is not set up.", false) }
        guard prompt.utf8.count <= 240_000 else { return done(nil, "The request was too long. Nothing was sent.", false) }
        converse("\(system)\n\n\(prompt)", seconds: 150) { [weak self] text, r in
            guard let self else { return }
            if let r { self.lastTrace = String(r.why.prefix(60)); if r.login { self.refused = true } }
            done(text, r?.why, r?.sent ?? true)
        }
    }
    /// One question and one answer. The words go through the pipe, so other programs cannot see them in the process list.
    private func converse(_ words: String, seconds: Double, _ done: @escaping (String?, GrokRules.Refusal?) -> Void) {
        func no(_ w: String) { done(nil, .init(why: w, sent: false)) }
        guard child == nil else { return no("Busy. Nothing was sent.") }
        guard let path, let real else { return no("Grok Build was not found.") }
        guard let s = signer(real), s.team == trusted else { return no("Grok Build changed or is not signed by the company you approved. Nothing was sent. Choose Use Grok again.") }
        guard let work = Self.folder() else { return no("Grok Build could not be started.") }
        let p = Process(), out = Pipe(), feed = Pipe(), write = feed.fileHandleForWriting
        p.executableURL = URL(fileURLWithPath: path); p.arguments = GrokRules.arguments; p.currentDirectoryURL = work   // an empty folder, so no project settings apply
        p.environment = GrokRules.environment(home: home, user: NSUserName(), temp: NSTemporaryDirectory())
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = feed
        _ = fcntl(write.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try p.run() } catch { try? FileManager.default.removeItem(at: work); return no("Grok Build could not be started.") }
        child = p; turn += 1; let id = turn
        var text = "", stage = 0, over = false, session = "", model = ""
        let line = DispatchQueue(label: "grok.write")
        func send(_ o: [String: Any]) { var o = o; o["jsonrpc"] = "2.0"; guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }; d.append(10); line.async { try? write.write(contentsOf: d) } }
        func ask(_ method: String, _ params: [String: Any]) { stage += 1; send(["id": stage, "method": method, "params": params]) }
        func end(_ t: String?, _ r: GrokRules.Refusal?) {
            guard !over else { return }; over = true; guard turn == id else { return }
            child = nil; line.async { try? write.close() }; let pid = p.processIdentifier; p.terminate(); DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if p.isRunning { kill(pid, SIGKILL) } }
            done(t, r)
        }
        func fail(_ m: String) { end(nil, GrokRules.refusal(m, asked: stage >= 4)) }
        func take(_ o: [String: Any]) {
            guard !over, turn == id else { return }
            if let m = o["method"] as? String {
                if let asked = o["id"] {      // Grok wants something from this app. It never gets files, a terminal or a yes.
                    m == "session/request_permission" ? send(["id": asked, "result": ["outcome": ["outcome": "cancelled"]]]) : send(["id": asked, "error": ["code": -32601, "message": "Not available"]])
                    return
                }
                guard m == "session/update", let u = (o["params"] as? [String: Any])?["update"] as? [String: Any], let kind = u["sessionUpdate"] as? String else { return }
                if kind == "agent_message_chunk", let t = (u["content"] as? [String: Any])?["text"] as? String, text.utf8.count < 1_000_000 { text += t }
                if kind == "tool_call" { end(nil, .init(why: "Grok tried to use a tool of its own, so it was stopped. riftdrive only lets it answer.", sent: true)) }
                return
            }
            guard (o["id"] as? NSNumber)?.intValue == stage else { return }
            if let e = o["error"] as? [String: Any] { return fail("\(e["message"] ?? "") \(e["data"] ?? "")") }
            let r = o["result"] as? [String: Any] ?? [:]
            switch stage {
            case 1:
                // Only the sign-in Grok Build already has. A key is never chosen, even if one is offered.
                guard (r["authMethods"] as? [[String: Any]] ?? []).contains(where: { $0["id"] as? String == "cached_token" }) else { return fail("not signed in") }
                ask("authenticate", ["methodId": "cached_token", "_meta": ["headless": true]])
            case 2: ask("session/new", ["cwd": work.path, "mcpServers": [String]()])
            case 3:
                session = r["sessionId"] as? String ?? ""; model = (r["models"] as? [String: Any])?["currentModelId"] as? String ?? ""
                guard !session.isEmpty else { return fail("no session") }
                ask("session/prompt", ["sessionId": session, "prompt": [["type": "text", "text": words]]])
            case 4:
                let meta = r["_meta"] as? [String: Any] ?? r
                // The last words may arrive just after the end mark.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated { [weak self] in
                    guard let self, !over, self.turn == id else { return }
                    let used = Used.cli(meta, model: model); self.lastUsed = used.silent ? nil : used
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { self.lastModel = model.isEmpty ? nil : model }
                    t.isEmpty ? end(nil, .init(why: "Grok Build ended without words (\(r["stopReason"] as? String ?? "no reason given")).", sent: true)) : end(t, nil)
                } }
            default: break
            }
        }
        ask("initialize", ["protocolVersion": 1, "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false]])
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { end(nil, .init(why: "Grok took too long and was stopped." + (stage >= 4 ? " The request may have been read." : ""), sent: stage >= 4)) } }
        DispatchQueue.global().async {
            var rest = Data()
            while true {
                let c = out.fileHandleForReading.availableData; if c.isEmpty { break }     // hands over each line as it comes
                rest += c; if rest.count > 8_000_000 { break }
                while let n = rest.firstIndex(of: 10) {
                    let l = Data(rest[rest.startIndex..<n]); rest = Data(rest[(n + 1)...])
                    DispatchQueue.main.async { MainActor.assumeIsolated { if let o = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any] { take(o) } } }
                }
            }
            p.waitUntilExit(); try? FileManager.default.removeItem(at: work)
            DispatchQueue.main.async { MainActor.assumeIsolated { fail("ended early") } }
        }
    }
    private static func folder() -> URL? {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("riftdrive-grok-" + UUID().uuidString)
        return (try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) == nil ? nil : work
    }
    /// data nil and code nil: it never ran. data nil with a code: stopped by the time limit.
    private func run(_ args: [String], input: Data?, seconds: Double, _ done: @escaping (Data?, Int32?, String?) -> Void) {
        guard child == nil else { return done(nil, nil, "Busy. Nothing was sent.") }
        guard let path, let real else { return done(nil, nil, "Grok Build was not found.") }
        guard let s = signer(real), s.team == trusted else { return done(nil, nil, "Grok Build changed or is not signed by the company you approved. Nothing was sent. Choose Use Grok again.") }
        guard let work = Self.folder() else { return done(nil, nil, "Grok Build could not be started.") }
        let p = Process(), out = Pipe(), feed = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.currentDirectoryURL = work   // an empty folder, so no project settings apply
        p.environment = GrokRules.environment(home: home, user: NSUserName(), temp: NSTemporaryDirectory())
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = feed
        _ = fcntl(feed.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try p.run() } catch { try? FileManager.default.removeItem(at: work); return done(nil, nil, "Grok Build could not be started.") }
        child = p; turn += 1; let id = turn
        if let input { DispatchQueue.global().async { try? feed.fileHandleForWriting.write(contentsOf: input); try? feed.fileHandleForWriting.close() } }
        let late = Late(); DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if p.isRunning { late.hit(); p.terminate(); usleep(500_000); if p.isRunning { kill(p.processIdentifier, SIGKILL) } } }
        DispatchQueue.global().async {
            var d = Data(); while let c = try? out.fileHandleForReading.read(upToCount: 65536), !c.isEmpty { if d.count < 4_000_000 { d += c } }
            p.waitUntilExit(); try? FileManager.default.removeItem(at: work); let code = p.terminationStatus, got = d
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.turn == id else { return }; self.child = nil
                late.was ? done(nil, code, "Grok took too long and was stopped. The request may have been read.") : done(got, code, nil)
            } }
        }
    }
}
private final class Late: @unchecked Sendable { private let lock = NSLock(); private var v = false; func hit() { lock.lock(); v = true; lock.unlock() }; var was: Bool { lock.lock(); defer { lock.unlock() }; return v } }
