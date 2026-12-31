import Cocoa

// The riftdrive wave for the round button. Drawing only: no timers, no state, no permissions.
// Same numbers as src/wave.js and src/button.js. 72 x 72 points, y down, disc centre 36,36, radius 27.
enum RiftWave {
    enum Mode { case idle, listening, thinking, working, turn }

    private typealias P = (x: Double, y: Double)
    private static let steps = 40
    private static let back = sample([(110, 770), (350, 748), (372, 268), (640, 262), (792, 258), (888, 362), (892, 524)])
    private static let face = sample([(800, 770), (656, 762), (560, 700), (566, 592), (572, 484), (660, 420), (744, 434), (812, 446), (866, 476), (892, 524)])
    private static let bands: [(Double, Double)] = [(0, 0.28), (0.37, 0.64), (0.73, 1)]

    /// Even steps along a chain of cubic curves.
    private static func sample(_ p: [P]) -> [P] {
        var q: [P] = []
        for k in stride(from: 0, to: p.count - 3, by: 3) {
            for i in (k == 0 ? 0 : 1)...60 {
                let t = Double(i) / 60, m = 1 - t
                let a = m * m * m, b = 3 * m * m * t, c = 3 * m * t * t, d = t * t * t
                let x: Double = a * p[k].x + b * p[k + 1].x + c * p[k + 2].x + d * p[k + 3].x
                let y: Double = a * p[k].y + b * p[k + 1].y + c * p[k + 2].y + d * p[k + 3].y
                q.append((x, y))
            }
        }
        var length = [0.0]
        for i in 1..<q.count { length.append(length[i - 1] + hypot(q[i].x - q[i - 1].x, q[i].y - q[i - 1].y)) }
        var out: [P] = [], j = 0
        for i in 0...steps {
            let want = length[length.count - 1] * Double(i) / Double(steps)
            while j < length.count - 2 && length[j + 1] < want { j += 1 }
            let gap = length[j + 1] - length[j], f = gap == 0 ? 0 : (want - length[j]) / gap
            out.append((q[j].x + f * (q[j + 1].x - q[j].x), q[j].y + f * (q[j + 1].y - q[j].y)))
        }
        return out
    }

    /// `level` is the smoothed microphone level, 0 to 1. Only listening uses it.
    private static func motion(_ mode: Mode, _ t: Double, _ level: Double) -> (phase: Double, amp: Double, lift: Double, roll: Double) {
        let v = max(0, min(1, level))
        switch mode {
        case .idle: return (t / 3.6, 24, 0.84 + 0.08 * sin(1.7 * t), 0)
        case .listening: return (t / 2.4, 16 + 16 * v, 0.62 + 0.44 * v, 0)
        case .thinking: return (t / 2.6, 16, 0.9, -110 + 110 * sin(3.2 * t))
        case .working: return (t / 1.1, 22, 0.96, 0)
        case .turn: return (t / 2.8, 18, 0.97 + 0.12 * sin(3 * t), 0)
        }
    }

    private static func edge(_ s: Double, _ m: (phase: Double, amp: Double, lift: Double, roll: Double)) -> [P] {
        (0...steps).map { i in
            let u = Double(i) / Double(steps), a = back[i], b = face[i], turn = 2 * Double.pi
            let w: Double = m.amp * pow(max(0, sin(.pi * u)), 0.8) * sin(turn * (1.6 * u - m.phase + 0.45 * s * (1 - u)))
            let tip: Double = u * u * u * u
            let x: Double = a.x + (b.x - a.x) * s + w * 0.75 + tip * (m.roll + m.amp * 0.6 * sin(turn * m.phase))
            let y: Double = a.y + (b.y - a.y) * s + w + tip * (abs(m.roll) * 0.25 + m.amp * 0.5 * cos(turn * m.phase))
            return (x, 770 - (770 - y) * m.lift)
        }
    }

    private static func rgb(_ hex: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    /// Draws the dark disc and the wave. The view must be flipped, as OrbView is. `size` is the button's width.
    /// With Reduce Motion pass `calm`: the picture is then always the same for a mode, whatever `time` and `level` are.
    static func draw(in c: CGContext, size: CGFloat, mode: Mode, time: Double, level: Double, calm: Bool) {
        let still: Double = mode == .working ? 0.2 : mode == .turn ? 0.3 : 0
        let m = motion(mode, calm ? still : time, calm ? 0.5 : level)
        c.saveGState(); defer { c.restoreGState() }
        c.scaleBy(x: size / 72, y: size / 72)
        c.saveGState()
        c.addEllipse(in: CGRect(x: 9, y: 9, width: 54, height: 54)); c.clip()
        if let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0x16294F), rgb(0x0A132B)] as CFArray, locations: [0, 1]) {
            c.drawLinearGradient(sky, start: CGPoint(x: 0, y: 9), end: CGPoint(x: 0, y: 63), options: [])
        }
        let k: CGFloat = 0.066
        c.translateBy(x: 36 - 522 * k, y: 54 - 770 * k); c.scaleBy(x: k, y: k)
        c.setFillColor(rgb(0x1746B0)); c.fill(CGRect(x: -200, y: 770, width: 1500, height: 400))
        let blues = mode == .turn ? [0xF2FAFF, 0x8CCBFF, 0x3C8BFF] : [0xBFE3FF, 0x5AABFF, 0x2C76F5]
        for (band, blue) in zip(bands, blues) {
            c.addLines(between: (edge(band.0, m) + edge(band.1, m).reversed()).map { CGPoint(x: $0.x, y: $0.y) })
            c.closePath(); c.setFillColor(rgb(blue)); c.fillPath()
        }
        c.restoreGState()
        c.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28)); c.setLineWidth(1)
        c.strokeEllipse(in: CGRect(x: 9, y: 9, width: 54, height: 54))
    }
}
