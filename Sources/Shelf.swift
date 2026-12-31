import Foundation

/// There is no queue window, so nothing may stay behind unseen. Questions that will not go out move to Conversations.
/// Moving never sends, and one that may have been sent can never go out again.
@MainActor enum Shelf {
    /// Returns the keys that were moved. One that could not be saved in Conversations stays where it is.
    @discardableResult static func move(_ q: LocalQueue, _ b: TaskBook) -> [UInt64] {
        var out: [UInt64] = []
        for i in q.items where i.state == .review || i.state == .uncertain {
            guard b.shelve(i.text, sent: i.state == .uncertain), q.discard(i.key) == nil else { continue }
            out.append(i.key)
        }
        return out
    }
}
