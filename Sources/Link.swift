import AppKit
import Network

/// Network state for the queue gate.
///
/// `online` means only that macOS reports a usable route (NWPath satisfied). It does NOT mean
/// the provider is reachable or signed in; that is only learned by actually sending. No probe
/// or test request is ever made here.
///
/// Going offline is immediate. After an outage, the path must stay satisfied for 2 seconds
/// without interruption before `online` becomes true again. Callbacks that arrive after
/// `stop()` (or from an earlier `start()`) are ignored.
@MainActor
final class Link {
    private(set) var online = false
    private(set) var detail = "Checking network"
    var onChange: (() -> Void)?

    private static let settleSeconds: Double = 2
    private let queue = DispatchQueue(label: "OpenDive.Link.monitor", qos: .utility)
    private var monitor: NWPathMonitor?
    private var generation = 0        // bumps on start/stop so late callbacks are dropped
    private var settleToken = 0       // bumps whenever a pending "back online" timer is invalidated
    private var settling: Task<Void, Never>?
    private var hadOutage = false
    private var limited = false

    init() {}

    func start() {
        guard monitor == nil else { return }
        generation &+= 1
        let gen = generation
        hadOutage = false
        set(online: false, detail: "Checking network")
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let limited = path.isConstrained || path.isExpensive
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.update(satisfied: satisfied, limited: limited, generation: gen)
                }
            }
        }
        monitor = m
        m.start(queue: queue)
    }

    func stop() {
        generation &+= 1
        cancelSettle()
        monitor?.cancel()
        monitor = nil
        set(online: false, detail: "Offline")
    }

    private func update(satisfied: Bool, limited: Bool, generation gen: Int) {
        guard gen == generation, monitor != nil else { return }
        self.limited = limited
        guard satisfied else {
            cancelSettle()
            hadOutage = true
            set(online: false, detail: "Offline")
            return
        }
        if online || !hadOutage {
            set(online: true, detail: onlineDetail)
            return
        }
        guard settling == nil else { return }  // still within the 2 s window; keep waiting
        let token = settleToken
        settling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Link.settleSeconds))
            self?.settled(token: token, generation: gen)
        }
    }

    private func settled(token: Int, generation gen: Int) {
        guard token == settleToken, gen == generation, monitor != nil else { return }
        settling = nil
        set(online: true, detail: onlineDetail)
    }

    private func cancelSettle() {
        settleToken &+= 1
        settling?.cancel()
        settling = nil
    }

    private var onlineDetail: String { limited ? "Online, limited data" : "Online" }

    private func set(online: Bool, detail: String) {
        guard online != self.online || detail != self.detail else { return }
        self.online = online
        self.detail = detail
        onChange?()
    }
}

/// Per-request timings, kept in memory only (never persisted). Times are seconds on any
/// monotonic clock, e.g. ProcessInfo.processInfo.systemUptime.
struct Latency {
    static let limit = 50
    private(set) var history: [TimeInterval] = []   // last `limit` successful durations, oldest first
    private(set) var last: TimeInterval?
    private(set) var failures = 0
    private var started: TimeInterval?

    mutating func begin(at time: TimeInterval) { started = time }

    /// Only successful requests enter the history, so timeouts don't distort "typical".
    mutating func end(at time: TimeInterval, ok: Bool) {
        guard let start = started else { return }
        started = nil
        let d = time - start
        guard ok else { failures += 1; return }
        guard d.isFinite, d >= 0 else { return }
        last = d
        history.append(d)
        if history.count > Latency.limit { history.removeFirst(history.count - Latency.limit) }
    }

    var median: TimeInterval? {
        guard !history.isEmpty else { return nil }
        let s = history.sorted(), n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// e.g. "Last 3.2 s · typical 4.1 s (12)".
    var summary: String {
        guard let last = last, let typical = median else { return "No timings yet" }
        return "Last \(Latency.format(last)) · typical \(Latency.format(typical)) (\(history.count))"
    }

    private static func format(_ t: TimeInterval) -> String { String(format: "%.1f s", t) }
}
