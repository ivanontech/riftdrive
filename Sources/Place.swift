import CoreGraphics
import Foundation

/// Where a reply goes: where the eyes already are, off the text and controls in use, and never on Stop.
enum Place {
    struct Avoid: Equatable { var rect: CGRect, weight: Double }
    static let gap: CGFloat = 16
    /// `hard` is never covered if there is any other room. `now` is the present spot, kept unless another is clearly better.
    static func best(_ size: CGSize, in area: CGRect, near: CGPoint, hard: [CGRect], avoid: [Avoid], busy: [CGRect] = [], now: CGPoint? = nil) -> CGPoint {
        let xs = [area.minX + gap, area.midX - size.width / 2, area.maxX - gap - size.width], ys = [area.minY + gap, area.midY - size.height / 2, area.maxY - gap - size.height]
        var spots = xs.flatMap { x in ys.map { CGPoint(x: x, y: $0) } }
        // A grid over the comfortable middle, so there is a choice besides corners and edges.
        for a in stride(from: 0.12, through: 0.88, by: 0.095) { for b in stride(from: 0.15, through: 0.85, by: 0.1) { spots.append(CGPoint(x: area.minX + area.width * a - size.width / 2, y: area.minY + area.height * b - size.height / 2)) } }
        for h in hard {   // right beside the things it must not cover
            spots += [CGPoint(x: h.minX - gap - size.width, y: h.maxY - size.height), CGPoint(x: h.maxX + gap, y: h.maxY - size.height), CGPoint(x: h.midX - size.width / 2, y: h.minY - gap - size.height)]
        }
        let fits = area.insetBy(dx: 4, dy: 4), diagonal = max(1, hypot(area.width, area.height))
        func cover(_ p: CGPoint, _ r: CGRect) -> Double {
            let o = CGRect(origin: p, size: size).intersection(r)
            return o.isNull ? 0 : Double(o.width * o.height / max(1, min(size.width * size.height, r.width * r.height)))
        }
        /// How far the middle of the reply is from where people read with ease: the middle of the screen, a little above. 0 inside that zone, 1 in a corner.
        func strain(_ p: CGPoint) -> Double {
            let x = abs(p.x + size.width / 2 - area.midX) / (area.width / 2), y = abs(p.y + size.height / 2 - (area.minY + area.height * 0.56)) / (area.height / 2)
            return max(0, min(1, (hypot(Double(x), Double(y) * 0.85) - 0.3) / 0.8))
        }
        /// The share of the reply that would lie on words or controls.
        func hides(_ p: CGPoint) -> Double {
            let me = CGRect(origin: p, size: size); return min(1, busy.reduce(0) { let o = me.intersection($1); return $0 + (o.isNull ? 0 : Double(o.width * o.height)) } / Double(max(1, size.width * size.height)))
        }
        func score(_ p: CGPoint) -> Double {
            hard.reduce(0) { $0 + (cover(p, $1.insetBy(dx: -8, dy: -8)) > 0 ? 100 : 0) } + avoid.reduce(0) { $0 + $1.weight * cover(p, $1.rect) }
                + 3 * hides(p) + 1.2 * strain(p) + 0.3 * Double(hypot(p.x + size.width / 2 - near.x, p.y + size.height / 2 - near.y) / diagonal)
        }
        spots = spots.filter { fits.contains(CGRect(origin: $0, size: size)) }
        guard let top = spots.min(by: { score($0) < score($1) }) else { return CGPoint(x: area.maxX - gap - size.width, y: area.minY + gap) }
        if let now, fits.contains(CGRect(origin: now, size: size)), score(now) <= score(top) + 0.25 { return now }
        return top
    }
}
