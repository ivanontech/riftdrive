import Cocoa

/// Two small aids. Neither sends anything, and neither is needed to use the app.
@MainActor final class ReadView {
    private var window: NSWindow?, text: NSTextView?
    /// The words of the newest screen exactly as riftdrive read them, to compare with what is really there.
    func show(_ s: Sight?) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
            w.title = "What riftdrive Read"; w.isReleasedWhenClosed = false; w.isRestorable = false; w.contentMinSize = NSSize(width: 360, height: 240)
            let scroll = NSTextView.scrollableTextView(), t = scroll.documentView as! NSTextView
            t.isEditable = false; t.font = .monospacedSystemFont(ofSize: 12, weight: .regular); t.textContainerInset = NSSize(width: 12, height: 12)
            w.contentView = scroll; w.center(); window = w; text = t
        }
        text?.string = Self.words(s); Front.show(window)
    }
    static func words(_ s: Sight?) -> String {
        guard let s else { return "Nothing has been read since riftdrive opened. Give it a task that uses an app, then look here again." }
        return "This is the newest screen as riftdrive read it. It is shown only here, is not saved, and showing it sends nothing.\(s.partial ? "\nNot everything could be read." : "")\n\n" + s.text(24000)
    }
}

/// Did macOS see a real hand? Watches for ten seconds and does nothing else, so taking over can be checked without a task.
struct HandCheck: Equatable {
    var real: UInt32 = 0, moved = false, other = ""
    var words: String {
        if real > 0 { return "Your click or key was seen. During a task that stops riftdrive until you press Continue." }
        if !other.isEmpty { return "Only input made by another program was seen (\(other)). That does not count as you, so riftdrive would not stop for it." }
        if moved { return "The pointer moved, but no click or key was seen. Moving alone makes riftdrive wait about two seconds." }
        return "No click, key or movement was seen. If you did click, taking over may not work on this Mac: use Stop, and please report this."
    }
}
