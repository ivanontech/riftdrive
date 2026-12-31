import Cocoa

/// White words on a dark, see-through plate, or black words on a light one. The plate keeps either readable on any background,
/// so a wrong guess about what is behind can look out of place but never makes the words hard to read.
enum Tone: Int { case dark, light
    var ink: NSColor { self == .dark ? NSColor(white: 1, alpha: 1) : NSColor(white: 0, alpha: 1) }
    var soft: NSColor { self == .dark ? NSColor(white: 0.90, alpha: 1) : NSColor(white: 0.12, alpha: 1) }
    var faint: NSColor { self == .dark ? NSColor(white: 0.80, alpha: 1) : NSColor(white: 0.24, alpha: 1) }
    var link: NSColor { self == .dark ? NSColor(srgbRed: 0.66, green: 0.83, blue: 1, alpha: 1) : NSColor(srgbRed: 0.02, green: 0.26, blue: 0.70, alpha: 1) }
    var plate: NSColor { self == .dark ? NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 1) : NSColor(srgbRed: 0.97, green: 0.975, blue: 0.985, alpha: 1) }
    var edge: NSColor { self == .dark ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.16) }
    static let cover: CGFloat = 0.88
    /// The tint on glass. White words need more of it: with half, the real panel on a white page gave them only 6.7 to 1 and the model's name 4.2 to 1.
    /// tests/Glass.swift measures the real panel on five backgrounds: words at least 7 to 1, the model's name and links at least 4.5 to 1.
    var onGlass: CGFloat { self == .dark ? 0.7 : 0.5 }
    /// What macOS itself is set to. Read from the setting, because riftdrive's own windows may look different. Only good enough for a reply on glass,
    /// which stays readable when the page behind it is the other way round.
    static var mac: Tone { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light }
    /// When nothing says what is behind. White with a dark edge is what subtitles use, because it can be read on nearly everything.
    static let unknown = Tone.dark
    /// Where the owner's choice is saved. A new name in 0.23.8: up to 0.23.5 Automatic followed macOS and could show black words on a dark page, so a
    /// color chosen then to get around that is not carried over. 0 automatic, 1 white on dark, 2 black on light.
    static let key = "tone.v2"
    /// `seen`: the bright share of what is behind, nil when nothing shows it. Then it is always the dark look.
    static func decide(_ want: Int, seen: Double?, now: Tone) -> Tone { want == 1 ? .dark : want == 2 ? .light : seen.map { pick($0, now: now) } ?? unknown }
    var look: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }

    /// `light`: the bright share of what is behind, 0 to 1. Mixed backgrounds keep the tone, so it does not flicker.
    static func pick(_ light: Double, now: Tone) -> Tone { light > 0.6 ? .light : light < 0.4 ? .dark : now }
    /// The bright share of a band around `box` (outside it, so riftdrive never measures itself). Both in points from the top left.
    /// Uses a picture the owner already chose to share; it is read in memory and not kept. nil: the picture does not cover the place.
    static func share(_ image: CGImage, area: CGRect, around box: CGRect) -> Double? {
        let band: CGFloat = 26, spots = [CGRect(x: box.minX, y: box.minY - band, width: box.width, height: band), CGRect(x: box.minX, y: box.maxY, width: box.width, height: band)]
        guard area.width > 1, area.height > 1 else { return nil }
        let sx = CGFloat(image.width) / area.width, sy = CGFloat(image.height) / area.height
        var bright = 0, all = 0
        for s in spots {
            let r = s.intersection(area); guard !r.isNull, r.width * r.height > s.width * s.height * 0.5 else { continue }
            guard let part = image.cropping(to: CGRect(x: (r.minX - area.minX) * sx, y: (r.minY - area.minY) * sy, width: r.width * sx, height: r.height * sy)) else { continue }
            let w = 32, h = 4; var px = [UInt8](repeating: 0, count: w * h)
            let ok = px.withUnsafeMutableBytes { p -> Bool in
                guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                c.interpolationQuality = .medium; c.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
            }
            if ok { bright += px.filter { $0 > 127 }.count; all += px.count }
        }
        return all == 0 ? nil : Double(bright) / Double(all)
    }
    /// Is it plain enough behind `box` for words without a panel? .dark: white words, .light: black words, nil: uneven, middling or not known.
    static func plain(_ image: CGImage, area: CGRect, behind box: CGRect) -> Tone? {
        guard area.width > 1, area.height > 1, area.contains(box) else { return nil }
        let sx = CGFloat(image.width) / area.width, sy = CGFloat(image.height) / area.height
        guard let part = image.cropping(to: CGRect(x: (box.minX - area.minX) * sx, y: (box.minY - area.minY) * sy, width: box.width * sx, height: box.height * sy)) else { return nil }
        let w = 140, h = 50; var px = [UInt8](repeating: 0, count: w * h)
        let ok = px.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .medium; c.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        guard ok else { return nil }; let n = px.count
        if px.filter({ $0 < 85 }).count * 1000 >= n * 995 { return .dark }          // at least 7 to 1 for white words
        if px.filter({ $0 > 165 }).count * 1000 >= n * 995 { return .light }         // at least 7 to 1 for black words
        return nil
    }
}
