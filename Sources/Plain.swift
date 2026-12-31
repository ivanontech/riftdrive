import Cocoa

// The plain window style shared by Queue, History and Shortcuts: large title, wide margins, nothing extra.
@MainActor enum Plain {
    static func dress(_ w: NSWindow, _ title: String) {
        let size = w.contentRect(forFrameRect: w.frame).size
        w.title = "riftdrive " + title; w.styleMask.insert(.fullSizeContentView); w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false; w.isRestorable = false
        w.setContentSize(size)   // the content now reaches under the title bar; keep the size that was asked for
    }
    static func head(_ s: String) -> NSTextField { let f = NSTextField(labelWithString: s); f.font = .systemFont(ofSize: 22, weight: .semibold); return f }
    static func quiet(_ f: NSTextField, _ size: CGFloat = 12) { f.font = .systemFont(ofSize: size); f.textColor = .secondaryLabelColor }
    static func rule() -> NSBox { let b = NSBox(); b.boxType = .separator; return b }
    /// A borderless list with roomy rows.
    static func list(_ t: NSTableView, row: CGFloat) -> NSScrollView {
        t.headerView = nil; t.rowHeight = row; t.style = .plain; t.backgroundColor = .clear; t.gridStyleMask = .solidHorizontalGridLineMask; t.gridColor = .separatorColor
        t.allowsMultipleSelection = false; t.intercellSpacing = NSSize(width: 8, height: 0)
        let s = NSScrollView(); s.documentView = t; s.hasVerticalScroller = true; s.autohidesScrollers = true; s.drawsBackground = false; s.borderType = .noBorder
        return s
    }
}
