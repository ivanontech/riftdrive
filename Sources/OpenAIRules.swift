import Foundation
import CryptoKit
import Security

// OpenAI's published "Sign in with ChatGPT" contract, without any network, browser or file.
// Source: developers.openai.com/siwc/token-sharing-open-source (read 2026-12-29).

struct OpenAIRecord: Codable, Equatable {
    var host: String                       // urn:uuid, made once for this Mac; an identifier, not a secret
    var client = "", subject = "", email = "", idToken = "", access = "", refresh = "", scopes: [String] = [], expires = Date.distantPast, model = ""
    var signedIn: Bool { !access.isEmpty || !refresh.isEmpty }
    var canUsePlan: Bool { scopes.contains(OpenAIRules.planScope) }
    /// Signing out keeps the registration, as OpenAI asks, and drops every token.
    mutating func clearTokens() { idToken = ""; access = ""; refresh = ""; scopes = []; expires = .distantPast }
}

enum OpenAIRules {
    static let issuer = "https://auth.openai.com", resource = "https://api.openai.com/v1", planScope = "chatgpt.tokens.use.direct", firstClient = "dynamic_agent_client"
    static let authorize = "https://auth.openai.com/api/accounts/authorize", token = "https://auth.openai.com/api/accounts/oauth/token"
    static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct", path = "/auth/callback"

    struct Attempt: Equatable { var state, nonce, verifier, redirect, client: String }
    static func random(_ n: Int = 32) -> String { var g = SystemRandomNumberGenerator(); return base64(Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })) }
    static func base64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    static func data(_ s: String) -> Data? {
        let t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: t + String(repeating: "=", count: (4 - t.count % 4) % 4))
    }
    static func challenge(_ verifier: String) -> String { base64(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    static func form(_ q: [(String, String)]) -> String {
        var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
        return q.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }.joined(separator: "&")
    }
    static func signInURL(_ a: Attempt, _ r: OpenAIRecord) -> URL? {
        var q = [("client_id", a.client), ("ext_agent_host_id", r.host), ("response_type", "code"), ("redirect_uri", a.redirect), ("scope", scopes), ("resource", resource),
                 ("state", a.state), ("nonce", a.nonce), ("code_challenge_method", "S256"), ("code_challenge", challenge(a.verifier))]
        if a.client == firstClient { q.append(("agent_name_hint", "riftdrive")) } else {
            if !r.idToken.isEmpty { q.append(("id_token_hint", r.idToken)) }
            if !r.email.isEmpty { q.append(("login_hint", r.email)) }
        }
        return URL(string: authorize + "?" + form(q))
    }
    enum Return: Equatable { case code(String, client: String), declined, bad(String), notOurs }
    /// `target` is the path and query of the one local request the browser makes.
    static func back(_ target: String, _ a: Attempt) -> Return {
        guard let c = URLComponents(string: "http://127.0.0.1" + target), c.path == path else { return .notOurs }
        var q: [String: String] = [:]; for i in c.queryItems ?? [] { if q[i.name] != nil { return .bad("The browser came back with a repeated value.") }; q[i.name] = i.value ?? "" }
        guard q["state"] == a.state else { return .notOurs }   // someone else's page must not end or join this attempt
        if let e = q["error"] { return e == "access_denied" ? .declined : .bad("OpenAI reported: \(e.prefix(60)).") }
        guard let code = q["code"], !code.isEmpty else { return .bad("The browser came back without a code.") }
        let issued = q["client_id"] ?? ""
        if a.client == firstClient { return issued.isEmpty || issued == firstClient ? .bad("OpenAI did not finish registering riftdrive.") : .code(code, client: issued) }
        return issued.isEmpty || issued == a.client ? .code(code, client: a.client) : .bad("OpenAI answered for a different registration.")
    }

    // MARK: Identity token
    struct Person: Equatable { var subject: String, email: String }
    static func check(_ token: String, keys: [[String: Any]], client: String, nonce: String?, now: Date = Date()) -> Person? {
        let p = token.components(separatedBy: ".")
        guard p.count == 3, let h = data(p[0]), let b = data(p[1]), let sig = data(p[2]), let head = (try? JSONSerialization.jsonObject(with: h)) as? [String: Any], let body = (try? JSONSerialization.jsonObject(with: b)) as? [String: Any],
              let alg = head["alg"] as? String, let kid = head["kid"] as? String, let key = keys.first(where: { $0["kid"] as? String == kid }) else { return nil }
        let signed = Data((p[0] + "." + p[1]).utf8)
        switch alg {
        case "RS256": guard key["kty"] as? String == "RSA", let k = rsa(key), SecKeyVerifySignature(k, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, sig as CFData, nil) else { return nil }
        case "ES256":
            guard key["crv"] as? String == "P-256", let x = (key["x"] as? String).flatMap(data), let y = (key["y"] as? String).flatMap(data), let k = try? P256.Signing.PublicKey(rawRepresentation: x + y),
                  let s = try? P256.Signing.ECDSASignature(rawRepresentation: sig), k.isValidSignature(s, for: signed) else { return nil }
        default: return nil   // includes "none"
        }
        let audience = (body["aud"] as? [String]) ?? (body["aud"] as? String).map { [$0] } ?? []
        guard body["iss"] as? String == issuer, audience.contains(client), let exp = body["exp"] as? Double, exp > now.timeIntervalSince1970 - 60, let sub = body["sub"] as? String, !sub.isEmpty else { return nil }
        if let nonce, body["nonce"] as? String != nonce { return nil }
        return Person(subject: sub, email: body["email"] as? String ?? "")
    }
    private static func rsa(_ k: [String: Any]) -> SecKey? {
        guard let n = (k["n"] as? String).flatMap(data), let e = (k["e"] as? String).flatMap(data), n.count >= 256, !e.isEmpty else { return nil }
        func piece(_ tag: UInt8, _ d: Data) -> Data {
            var len = [UInt8]()
            if d.count < 128 { len = [UInt8(d.count)] } else { var c = d.count; while c > 0 { len.insert(UInt8(c & 255), at: 0); c >>= 8 }; len.insert(0x80 | UInt8(len.count), at: 0) }
            return Data([tag] + len) + d
        }
        func whole(_ d: Data) -> Data { piece(2, (d.first ?? 0) & 0x80 != 0 ? Data([0]) + d : d) }
        return SecKeyCreateWithData(piece(0x30, whole(n) + whole(e)) as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)
    }

    // MARK: Requests
    static func body(model: String, system: String, prompt: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["model": model, "instructions": system, "input": [["role": "user", "content": prompt]], "store": false, "stream": true] as [String: Any])
    }
    struct Model: Equatable { var id: String, name: String }
    static func models(_ d: Data) -> [Model] {
        (((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["models"] as? [[String: Any]] ?? []).compactMap { m in
            guard m["visibility"] as? String == "list", let id = m["slug"] as? String else { return nil }
            return Model(id: id, name: m["display_name"] as? String ?? id)
        }
    }
    /// Why OpenAI gave no answer. It comes in several shapes: {"error":{...}}, {"detail":"..."}, a flat "error" event, or inside "response".
    struct Refusal: Equatable {
        var status = 0, code = "", param = "", said = "", place = ""
        init(_ d: [String: Any], status: Int = 0, place: String) {
            self.status = status; self.place = place
            let r = d["response"] as? [String: Any], inner = (r?["error"] as? [String: Any]) ?? (d["error"] as? [String: Any]), e = inner ?? d
            func text(_ k: String) -> String { (e[k] as? String) ?? "" }
            code = text("code"); if code.isEmpty, inner != nil { code = text("type") }
            if code.isEmpty { code = ((r?["incomplete_details"] as? [String: Any])?["reason"] as? String) ?? "" }
            param = text("param"); said = text("message")
            if said.isEmpty { said = (d["detail"] as? String) ?? ((d["detail"] as? [String: Any])?["message"] as? String) ?? (d["error"] as? String) ?? "" }
        }
        /// Refused with a clear reason, so no answer was made. Anything else may have been taken.
        var refused: Bool { (400..<500).contains(status) || OpenAIRules.clear.contains(code) }
        /// For the screen. OpenAI's own sentence is shown when there is no better one, without anything that looks like a key.
        var words: String {
            var out = OpenAIRules.words(code, status: status)
            if !param.isEmpty { out += " It named: \(param.prefix(60))." }
            if !OpenAIRules.clear.contains(code) {
                let s = said.replacingOccurrences(of: #"\S*(sk-|eyJ|Bearer)\S*|\S+@\S+"#, with: "…", options: .regularExpression).components(separatedBy: .newlines).joined(separator: " ")
                if !s.isEmpty { out += "\nOpenAI said: \(s.prefix(240))" } else if code.isEmpty && status == 0 { out += " OpenAI reported a failure without a reason." }
            }
            return out
        }
        /// For the diagnostics log: codes and field names only, never sentences.
        var trace: String {
            func word(_ s: String) -> String { s.range(of: #"^[A-Za-z0-9_.\[\]-]{1,70}$"#, options: .regularExpression) != nil ? s : s.isEmpty ? "none" : "other" }
            return "\(place), http \(status == 0 ? "200" : String(status)), code \(word(code)), field \(word(param)), message \(said.isEmpty ? "none" : "shown on screen")"
        }
    }
    static let clear: Set<String> = ["subscription_sharing_usage_limit_exceeded", "subscription_sharing_user_not_eligible", "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable", "subscription_sharing_unsupported_capability", "subscription_sharing_route_not_supported", "subscription_sharing_invalid_user", "subscription_sharing_v2_client_not_enabled", "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context"]
    /// Reads the answer as it streams. Only `response.completed` counts as an answer.
    struct Stream: Equatable {
        var text = "", model = "", done = false, refusal: Refusal?, last = "", used: Used?
        var problem: String? { refusal?.words }
        mutating func line(_ l: String) {
            guard l.hasPrefix("data:"), let d = (try? JSONSerialization.jsonObject(with: Data(l.dropFirst(5).utf8))) as? [String: Any], let kind = d["type"] as? String else { return }
            last = kind; let r = d["response"] as? [String: Any]
            if let m = r?["model"] as? String, !m.isEmpty { model = m }
            if let u = r?["usage"] as? [String: Any] { used = Used.responses(u, model: model) }
            switch kind {
            case "response.output_text.delta": if text.utf8.count < 262_144 { text += d["delta"] as? String ?? "" }
            case "response.completed": done = true
            case "response.failed", "error": refusal = Refusal(d, place: kind)
            case "response.incomplete": refusal = Refusal(d, place: kind); if refusal?.code.isEmpty == true { refusal?.code = "incomplete" }
            default: break
            }
        }
    }
    static func words(_ code: String, status: Int) -> String {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return "ChatGPT usage limit reached, for your plan or for riftdrive. Check chatgpt.com/settings/usage."
        case "subscription_sharing_user_not_eligible": return "OpenAI does not allow plan use in riftdrive for this account."
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return "OpenAI could not check your usage. Try again later."
        case "subscription_sharing_unsupported_capability": return "OpenAI does not support that model or request here."
        case "incomplete", "max_output_tokens", "content_filter": return "ChatGPT stopped before finishing."
        case "server_error", "server_is_overloaded", "slow_down", "rate_limit_exceeded": return "ChatGPT is busy or has a problem right now. Try again shortly."
        case "subscription_sharing_route_not_supported", "subscription_sharing_v2_client_not_enabled", "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": return "OpenAI has not approved this kind of request for riftdrive."
        case "subscription_sharing_invalid_user": return "OpenAI did not accept the sign-in. Continue with ChatGPT again."
        default:
            let c = code.isEmpty ? "" : " \(code.prefix(60))"
            switch status {
            case 401: return "OpenAI did not accept the sign-in. Continue with ChatGPT again."
            case 403: return "OpenAI refused this app or account.\(c)"
            case 503: return "ChatGPT plan use is not available right now."
            default: return "ChatGPT gave no answer.\(c.isEmpty && status > 0 ? " Code \(status)." : c)"
            }
        }
    }
    static let deadRefresh: Set<String> = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
}
