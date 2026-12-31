import Foundation

/// What a service says one request used. A number it did not give stays nil. Nothing is worked out from a price list here.
struct Used: Equatable {
    var model = "", input: Int?, cached: Int?, output: Int?, cost: Double?, partial = false
    var silent: Bool { input == nil && output == nil && cost == nil }
    private static func n(_ v: Any?) -> Int? { guard let x = v as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID(), x.doubleValue >= 0, x.doubleValue < 1e12 else { return nil }; return x.intValue }
    private static func money(_ v: Any?) -> Double? { guard let x = v as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID(), x.doubleValue.isFinite, x.doubleValue >= 0, x.doubleValue < 1e6 else { return nil }; return x.doubleValue }
    /// Claude Code and Grok Build: new and reused input are counted apart. A cost that covers only part is not used.
    static func cli(_ d: [String: Any], model: String) -> Used {
        var o = Used(model: model); let u = d["usage"] as? [String: Any]
        let fresh = n(u?["input_tokens"]), read = n(u?["cache_read_input_tokens"]), made = n(u?["cache_creation_input_tokens"])
        if fresh != nil || read != nil || made != nil { o.input = (fresh ?? 0) + (read ?? 0) + (made ?? 0) }
        o.cached = read; o.output = n(u?["output_tokens"]); o.cost = money(d["total_cost_usd"])
        if d["cost_is_partial"] as? Bool == true || d["usage_is_incomplete"] as? Bool == true { o.cost = nil; o.partial = true }
        return o
    }
    /// ChatGPT: reused input is part of the input. It names no price.
    static func responses(_ u: [String: Any]?, model: String) -> Used { Used(model: model, input: n(u?["input_tokens"]), cached: n((u?["input_tokens_details"] as? [String: Any])?["cached_tokens"]), output: n(u?["output_tokens"])) }
    static func chat(_ u: [String: Any]?, model: String) -> Used { Used(model: model, input: n(u?["prompt_tokens"]), cached: n((u?["prompt_tokens_details"] as? [String: Any])?["cached_tokens"]), output: n(u?["completion_tokens"])) }
}
/// The sum for one task, one service and one model.
struct Spend: Codable, Equatable {
    var by: String, model: String, asks = 0, counted = 0, priced = 0, input = 0, cached = 0, output = 0, cost = 0.0
    mutating func add(_ u: Used?) {
        asks += 1; guard let u, !u.silent else { return }
        if u.input != nil || u.output != nil, !u.partial { counted += 1 }
        input += u.input ?? 0; cached += u.cached ?? 0; output += u.output ?? 0
        if let c = u.cost { priced += 1; cost += c }
    }
}
enum Bill {
    static func money(_ c: Double) -> String { c > 0 && c < 0.01 ? "under $0.01" : String(format: "$%.2f", c) }
    private static func many(_ n: Int, _ w: String) -> String { "\(n.formatted(.number.locale(Locale(identifier: "en_US")))) \(w)\(n == 1 ? "" : "s")" }
    /// For the menu: short, and never a price that covers only part without saying so.
    static func short(_ l: [Spend]) -> String {
        let asks = l.reduce(0) { $0 + $1.asks }, priced = l.reduce(0) { $0 + $1.priced }, cost = l.reduce(0) { $0 + $1.cost }
        guard asks > 0 else { return "Nothing sent yet" }
        return many(asks, "request") + (priced == 0 ? ", cost not reported" : priced < asks ? ", \(money(cost)) estimated for \(priced) of them" : ", about \(money(cost)) at API prices")
    }
    /// One paragraph for each service and model.
    static func lines(_ l: [Spend]) -> [String] {
        l.filter { $0.asks > 0 }.map { s in
            var t = "\(s.by)\(s.model.isEmpty ? "" : " · " + s.model): \(many(s.asks, "request"))"
            if s.counted > 0 { t += ", \(many(s.input, "token")) in\(s.cached > 0 ? " (\(s.cached.formatted(.number.locale(Locale(identifier: "en_US")))) reused)" : ""), \(s.output.formatted(.number.locale(Locale(identifier: "en_US")))) out" }
            if s.counted < s.asks { t += s.counted == 0 ? ". Tokens not reported" : ". \(many(s.asks - s.counted, "request")) reported no complete numbers, so the real use is higher" }
            t += ". "
            switch s.by {
            case "Claude": t += s.priced == 0 ? "Cost not reported." : "About \(money(s.cost)) at API prices, estimated by Claude Code\(s.priced < s.asks ? " for \(s.priced) of \(s.asks)" : ""). Not a bill: it counts toward your plan's limits."
            case "Grok": t += s.priced == 0 ? "Cost not reported." : "\(money(s.cost)) reported by Grok Build\(s.priced < s.asks ? " for \(s.priced) of \(s.asks)" : ""). With a plan it counts toward your weekly use and is not necessarily charged."
            case KeyMaker.anthropic.name, KeyMaker.openai.name: t += "Billed to your API key. The price is in your account there."
            case "ChatGPT": t += "OpenAI reports no cost for plan use. See chatgpt.com/settings/usage."
            default: t += "Your server reports no cost. If somebody else runs it, it may cost money there."
            }
            return t
        }
    }
}
