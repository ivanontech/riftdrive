import Foundation
import os

/// What went wrong, and when, for finding faults. It must never hold content: no speech, questions, answers, typed or
/// screen text, window titles, file names, addresses or sign-in details. Callers write fixed words; `clean` is the safety net.
enum Diary {
    static let limit = 400_000
    static var url: URL? { SafeFile.folder?.appendingPathComponent("diagnostics.log") }
    private static let lane = DispatchQueue(label: "local.opendive.diary", qos: .utility), system = Logger(subsystem: "local.opendive", category: "diary")
    static func note(_ area: String, _ text: String, bad: Bool = false) {
        let at = Date(), line = clean(text)
        if bad { system.error("\(area, privacy: .public): \(line, privacy: .public)") } else { system.notice("\(area, privacy: .public): \(line, privacy: .public)") }
        lane.async { if let url { append("\(stamp(at)) \(bad ? "PROBLEM" : "ok     ") \(area): \(line)\n", to: url) } }
    }
    static func stamp(_ d: Date) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f.string(from: d) }
    /// Drops anything in quotes, addresses, e-mail, paths and long codes, then cuts to 180 characters.
    static func clean(_ s: String) -> String {
        var t = s.components(separatedBy: .newlines).joined(separator: " ")
        for (p, r) in [(#"“[^”]*”?"#, "[text]"), (#""[^"]*"?"#, "[text]"), (#"\b[a-zA-Z]+://\S+"#, "[address]"), (#"\S+@\S+"#, "[email]"), (#"(?<![\w.])[~/][\w.\-]*/\S+"#, "[path]"), (#"\b(?!subscription_sharing_|chatpass_v2_|req_)[A-Za-z0-9_\-]{28,}\b"#, "[code]")] {
            t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return String(t.prefix(180))
    }
    /// Private to this user, one older file kept, so it can never grow without end.
    static func append(_ line: String, to url: URL) {
        guard SafeFile.prepare(url.deletingLastPathComponent()) == nil else { return }
        var st = stat()
        if lstat(url.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else { return }
            if st.st_size > off_t(limit) { rename(url.path, url.path + ".old") }
        }
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { return }
        _ = Data(line.utf8).withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
        Darwin.close(fd)
    }
    static func delete() { lane.sync { if let url { unlink(url.path); unlink(url.path + ".old") } } }
}
