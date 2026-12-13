import SwiftUI
import UIKit

// MARK: - SVG / Android vector path data -> CGPath

enum SVGPathParser {
    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        let b = Array(d.utf8)
        var i = 0
        var cmd: UInt8 = 0
        var cur = CGPoint.zero
        var start = CGPoint.zero
        var lastC2: CGPoint? = nil
        var lastQ: CGPoint? = nil

        func skipSep() {
            while i < b.count, b[i] == 32 || b[i] == 44 || b[i] == 10 || b[i] == 9 || b[i] == 13 { i += 1 }
        }
        func isLetter(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        func number() -> CGFloat? {
            skipSep()
            guard i < b.count else { return nil }
            var j = i
            if b[j] == 45 || b[j] == 43 { j += 1 }
            var digits = false
            while j < b.count, b[j] >= 48, b[j] <= 57 { j += 1; digits = true }
            if j < b.count, b[j] == 46 {
                j += 1
                while j < b.count, b[j] >= 48, b[j] <= 57 { j += 1; digits = true }
            }
            if !digits { return nil }
            if j < b.count, b[j] == 101 || b[j] == 69 {
                var k = j + 1
                if k < b.count, b[k] == 45 || b[k] == 43 { k += 1 }
                var ed = false
                while k < b.count, b[k] >= 48, b[k] <= 57 { k += 1; ed = true }
                if ed { j = k }
            }
            let s = String(decoding: b[i..<j], as: UTF8.self)
            i = j
            return CGFloat(Double(s) ?? 0)
        }
        func flag() -> Bool? {
            skipSep()
            guard i < b.count else { return nil }
            let c = b[i]
            if c == 48 || c == 49 { i += 1; return c == 49 }
            return nil
        }

        loop: while true {
            skipSep()
            if i >= b.count { break }
            let c = b[i]
            if isLetter(c) {
                cmd = c
                i += 1
                if cmd == 90 || cmd == 122 {
                    path.closeSubpath()
                    cur = start
                    lastC2 = nil; lastQ = nil
                    continue loop
                }
            } else if cmd == 0 || cmd == 90 || cmd == 122 {
                break
            }
            let rel = cmd >= 97
            let up: UInt8 = rel ? cmd - 32 : cmd
            switch up {
            case 77: // M
                guard let x = number(), let y = number() else { break loop }
                let p = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.move(to: p)
                cur = p; start = p
                cmd = rel ? 108 : 76
                lastC2 = nil; lastQ = nil
            case 76: // L
                guard let x = number(), let y = number() else { break loop }
                let p = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: p)
                cur = p
                lastC2 = nil; lastQ = nil
            case 72: // H
                guard let x = number() else { break loop }
                let p = CGPoint(x: rel ? cur.x + x : x, y: cur.y)
                path.addLine(to: p)
                cur = p
                lastC2 = nil; lastQ = nil
            case 86: // V
                guard let y = number() else { break loop }
                let p = CGPoint(x: cur.x, y: rel ? cur.y + y : y)
                path.addLine(to: p)
                cur = p
                lastC2 = nil; lastQ = nil
            case 67: // C
                guard let x1 = number(), let y1 = number(), let x2 = number(), let y2 = number(),
                      let x = number(), let y = number() else { break loop }
                let ox = rel ? cur.x : 0
                let oy = rel ? cur.y : 0
                let c1 = CGPoint(x: ox + x1, y: oy + y1)
                let c2 = CGPoint(x: ox + x2, y: oy + y2)
                let p = CGPoint(x: ox + x, y: oy + y)
                path.addCurve(to: p, control1: c1, control2: c2)
                cur = p
                lastC2 = c2; lastQ = nil
            case 83: // S
                guard let x2 = number(), let y2 = number(), let x = number(), let y = number() else { break loop }
                let ox = rel ? cur.x : 0
                let oy = rel ? cur.y : 0
                var c1 = cur
                if let l = lastC2 { c1 = CGPoint(x: 2 * cur.x - l.x, y: 2 * cur.y - l.y) }
                let c2 = CGPoint(x: ox + x2, y: oy + y2)
                let p = CGPoint(x: ox + x, y: oy + y)
                path.addCurve(to: p, control1: c1, control2: c2)
                cur = p
                lastC2 = c2; lastQ = nil
            case 81: // Q
                guard let x1 = number(), let y1 = number(), let x = number(), let y = number() else { break loop }
                let ox = rel ? cur.x : 0
                let oy = rel ? cur.y : 0
                let q = CGPoint(x: ox + x1, y: oy + y1)
                let p = CGPoint(x: ox + x, y: oy + y)
                path.addQuadCurve(to: p, control: q)
                cur = p
                lastQ = q; lastC2 = nil
            case 84: // T
                guard let x = number(), let y = number() else { break loop }
                var q = cur
                if let l = lastQ { q = CGPoint(x: 2 * cur.x - l.x, y: 2 * cur.y - l.y) }
                let p = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: p, control: q)
                cur = p
                lastQ = q; lastC2 = nil
            case 65: // A
                guard let rx = number(), let ry = number(), let rot = number(),
                      let large = flag(), let sweep = flag(),
                      let x = number(), let y = number() else { break loop }
                let p = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                addArc(path, from: cur, rx: rx, ry: ry, rot: rot, large: large, sweep: sweep, to: p)
                cur = p
                lastC2 = nil; lastQ = nil
            default:
                break loop
            }
        }
        return path
    }

    private static func addArc(_ path: CGMutablePath, from p0: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat,
                               rot: CGFloat, large: Bool, sweep: Bool, to p1: CGPoint) {
        var rx = abs(rxIn)
        var ry = abs(ryIn)
        if rx == 0 || ry == 0 || (p0.x == p1.x && p0.y == p1.y) {
            path.addLine(to: p1)
            return
        }
        let phi = rot * .pi / 180
        let cosP = cos(phi)
        let sinP = sin(phi)
        let dx2 = (p0.x - p1.x) / 2
        let dy2 = (p0.y - p1.y) / 2
        let x1p = cosP * dx2 + sinP * dy2
        let y1p = -sinP * dx2 + cosP * dy2
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
        }
        let num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
        let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        var coef = den == 0 ? 0 : sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * -(ry * x1p / rx)
        let cx = cosP * cxp - sinP * cyp + (p0.x + p1.x) / 2
        let cy = sinP * cxp + cosP * cyp + (p0.y + p1.y) / 2

        func ang(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
            var a = acos(max(-1, min(1, dot / max(len, 1e-9))))
            if ux * vy - uy * vx < 0 { a = -a }
            return a
        }
        let theta1 = ang(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dtheta = ang((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dtheta > 0 { dtheta -= 2 * .pi }
        if sweep && dtheta < 0 { dtheta += 2 * .pi }

        let segs = max(1, Int(ceil(abs(dtheta) / (.pi / 2) - 1e-6)))
        let delta = dtheta / CGFloat(segs)
        let t = 4.0 / 3.0 * tan(delta / 4)

        func map(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * x * cosP - ry * y * sinP, y: cy + rx * x * sinP + ry * y * cosP)
        }
        for s in 0..<segs {
            let a1 = theta1 + CGFloat(s) * delta
            let a2 = a1 + delta
            let c1 = map(cos(a1) - t * sin(a1), sin(a1) + t * cos(a1))
            let c2 = map(cos(a2) + t * sin(a2), sin(a2) - t * cos(a2))
            let e = map(cos(a2), sin(a2))
            path.addCurve(to: e, control1: c1, control2: c2)
        }
    }
}

// MARK: - Vector icon model

struct VSpec {
    var d: String
    var stroke: CGFloat = 0
    var fill: Bool = false
    var cap: CGLineCap = .butt
    var join: CGLineJoin = .miter
    var rot: CGFloat = 0
    var px: CGFloat = 0
    var py: CGFloat = 0
}

/// Round stroked path (most of the Android icons).
func VS(_ d: String, _ w: CGFloat = 2, rot: CGFloat = 0, px: CGFloat = 0, py: CGFloat = 0) -> VSpec {
    VSpec(d: d, stroke: w, fill: false, cap: .round, join: .round, rot: rot, px: px, py: py)
}

/// Solid filled path.
func VF(_ d: String) -> VSpec { VSpec(d: d, stroke: 0, fill: true) }

struct VLayer {
    let path: CGPath
    let stroke: CGFloat
    let fill: Bool
    let cap: CGLineCap
    let join: CGLineJoin
    let rotation: CGFloat
    let pivot: CGPoint
}

final class VectorIcon {
    let vw: CGFloat
    let vh: CGFloat
    let layers: [VLayer]

    init(_ vw: CGFloat, _ vh: CGFloat, _ specs: [VSpec]) {
        self.vw = vw
        self.vh = vh
        var out: [VLayer] = []
        for s in specs {
            out.append(VLayer(path: SVGPathParser.parse(s.d), stroke: s.stroke, fill: s.fill,
                              cap: s.cap, join: s.join, rotation: s.rot, pivot: CGPoint(x: s.px, y: s.py)))
        }
        self.layers = out
    }

    /// Core Graphics drawing (UIKit orientation, y down).
    func draw(in ctx: CGContext, rect: CGRect, color: UIColor, alpha: CGFloat = 1) {
        let sx = rect.width / vw
        let sy = rect.height / vh
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: sx, y: sy)
        ctx.setAlpha(alpha)
        let cg = color.cgColor
        for l in layers {
            ctx.saveGState()
            if l.rotation != 0 {
                ctx.translateBy(x: l.pivot.x, y: l.pivot.y)
                ctx.rotate(by: l.rotation * .pi / 180)
                ctx.translateBy(x: -l.pivot.x, y: -l.pivot.y)
            }
            if l.fill {
                ctx.addPath(l.path)
                ctx.setFillColor(cg)
                ctx.fillPath()
            }
            if l.stroke > 0 {
                ctx.addPath(l.path)
                ctx.setStrokeColor(cg)
                ctx.setLineWidth(l.stroke)
                ctx.setLineCap(l.cap)
                ctx.setLineJoin(l.join)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    /// SwiftUI drawing.
    func draw(in ctx: GraphicsContext, rect: CGRect, color: Color) {
        let sx = rect.width / vw
        let sy = rect.height / vh
        for l in layers {
            var t = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: sx, y: sy)
            if l.rotation != 0 {
                t = t.translatedBy(x: l.pivot.x, y: l.pivot.y)
                t = t.rotated(by: l.rotation * .pi / 180)
                t = t.translatedBy(x: -l.pivot.x, y: -l.pivot.y)
            }
            let p = Path(l.path).applying(t)
            if l.fill { ctx.fill(p, with: .color(color)) }
            if l.stroke > 0 {
                let style = StrokeStyle(lineWidth: l.stroke * (sx + sy) / 2, lineCap: l.cap, lineJoin: l.join)
                ctx.stroke(p, with: .color(color), style: style)
            }
        }
    }
}

struct VectorIconView: View {
    let icon: VectorIcon
    var color: Color = .white
    var body: some View {
        Canvas { ctx, size in
            icon.draw(in: ctx, rect: CGRect(origin: .zero, size: size), color: color)
        }
    }
}

// MARK: - The icons (paths copied from the Android drawables)

enum Icons {
    static let bolt = VectorIcon(24, 24, [
        VS("M4 14a1 1 0 0 1-.78-1.63l9.9-10.2a.5.5 0 0 1 .86.46l-1.92 6.02A1 1 0 0 0 13 10h7a1 1 0 0 1 .78 1.63l-9.9 10.2a.5.5 0 0 1-.86-.46l1.92-6.02A1 1 0 0 0 11 14z")
    ])

    static let globe = VectorIcon(24, 24, [
        VS("M2,12a10,10 0 1,0 20,0a10,10 0 1,0 -20,0"),
        VS("M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"),
        VS("M2 12h20")
    ])

    static let note = VectorIcon(24, 24, [
        VF("M12,3v10.55c-0.59,-0.34 -1.27,-0.55 -2,-0.55 -2.21,0 -4,1.79 -4,4s1.79,4 4,4 4,-1.79 4,-4V7h4V3h-6z")
    ])

    static let paw = VectorIcon(24, 24, [
        VSpec(d: "M12,14.5c-2.6,0 -5,2.2 -5,4.3c0,1.5 1.3,2.2 2.8,2.2c0.8,0 1.4,-0.3 2.2,-0.3s1.4,0.3 2.2,0.3c1.5,0 2.8,-0.7 2.8,-2.2c0,-2.1 -2.4,-4.3 -5,-4.3z",
              stroke: 2, fill: false, cap: .butt, join: .round),
        VSpec(d: "M4.5,11m-1.8,0a1.8,2.2 0 1,0 3.6,0a1.8,2.2 0 1,0 -3.6,0", stroke: 2),
        VSpec(d: "M9,6m-1.8,0a1.8,2.2 0 1,0 3.6,0a1.8,2.2 0 1,0 -3.6,0", stroke: 2),
        VSpec(d: "M15,6m-1.8,0a1.8,2.2 0 1,0 3.6,0a1.8,2.2 0 1,0 -3.6,0", stroke: 2),
        VSpec(d: "M19.5,11m-1.8,0a1.8,2.2 0 1,0 3.6,0a1.8,2.2 0 1,0 -3.6,0", stroke: 2)
    ])

    static let film = VectorIcon(24, 24, [
        VS("M5.0,3.0h14.0a2.0,2.0 0 0,1 2.0,2.0v14.0a2.0,2.0 0 0,1 -2.0,2.0h-14.0a2.0,2.0 0 0,1 -2.0,-2.0v-14.0a2.0,2.0 0 0,1 2.0,-2.0Z"),
        VS("M7 3v18"),
        VS("M3 7.5h4"),
        VS("M3 12h18"),
        VS("M3 16.5h4"),
        VS("M17 3v18"),
        VS("M17 7.5h4"),
        VS("M17 16.5h4")
    ])

    static let doc = VectorIcon(24, 24, [
        VS("M14,2H6a2,2 0,0 0,-2 2v16a2,2 0,0 0,2 2h12a2,2 0,0 0,2 -2V8z"),
        VS("M14,2v6h6"),
        VS("M16,13H8M16,17H8M10,9H8")
    ])

    static let bottle = VectorIcon(24, 24, [
        VSpec(d: "M9.6,2h4.8v2.6h-4.8z", stroke: 1.7, fill: false, cap: .butt, join: .round),
        VS("M10.2,4.6v2.4c0,1.6 -3,2.2 -3,5.2v7.6a2,2 0 0,0 2,2h5.6a2,2 0 0,0 2,-2v-7.6c0,-3 -3,-3.6 -3,-5.2v-2.4", 1.7),
        VSpec(d: "M9.4,12.6h5.2v5.6h-5.2z", stroke: 1.5, fill: false, cap: .butt, join: .round),
        VSpec(d: "M10.6,14.6h2.8M10.6,16.2h2.8", stroke: 1.3, fill: false, cap: .round, join: .miter)
    ])

    static let menu = VectorIcon(24, 24, [
        VSpec(d: "M4,6h16M4,12h16M4,18h16", stroke: 2, fill: false, cap: .round, join: .miter)
    ])

    static let play = VectorIcon(24, 24, [
        VS("M6,3L20,12L6,21L6,3Z")
    ])

    static let close = VectorIcon(24, 24, [
        VS("M18 6 6 18"),
        VS("m6 6 12 12")
    ])

    static let rotateCCW = VectorIcon(24, 24, [
        VS("M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"),
        VS("M3 3v5h5")
    ])

    static let download = VectorIcon(24, 24, [
        VS("M21,15v4a2,2 0,0 1,-2 2H5a2,2 0,0 1,-2 -2v-4"),
        VS("M7,10l5,5 5,-5"),
        VS("M12,15V3")
    ])

    static let info = VectorIcon(24, 24, [
        VSpec(d: "M2,12a10,10 0 1,0 20,0a10,10 0 1,0 -20,0", stroke: 2),
        VSpec(d: "M12,16v-4", stroke: 2, fill: false, cap: .round, join: .miter),
        VSpec(d: "M12,8h0.01", stroke: 2.4, fill: false, cap: .round, join: .miter)
    ])

    // Hub page icons (viewport 24)
    static let pentacle = VectorIcon(24, 24, [
        VS("M2.40,12.00a9.6,9.6 0,1 0,19.2,0a9.6,9.6 0,1 0,-19.2,0z", 1.5),
        VS("M12.00,4.70 L16.29,17.91 L5.06,9.74 L18.94,9.74 L7.71,17.91z", 1.5)
    ])

    static let scroll = VectorIcon(24, 24, [
        VS("M19,17V5a2,2 0,0 0,-2,-2H4", 1.6),
        VS("M8,21h12a2,2 0,0 0,2,-2v-1a1,1 0,0 0,-1,-1H11a1,1 0,0 0,-1,1v1a2,2 0,1 1,-4,0V5a2,2 0,1 0,-4,0v2a1,1 0,0 0,1,1h3", 1.6),
        VS("M15,8h-5", 1.6),
        VS("M15,12h-5", 1.6)
    ])

    static let owl = VectorIcon(24, 24, [
        VS("M7,4.5 L9.6,6.6 Q12,5.8 14.4,6.6 L17,4.5 V11.5 Q17,19.5 12,19.5 Q7,19.5 7,11.5z", 1.5),
        VS("M7.80,10.00a1.9,1.9 0,1 0,3.8,0a1.9,1.9 0,1 0,-3.8,0z", 1.3),
        VS("M12.40,10.00a1.9,1.9 0,1 0,3.8,0a1.9,1.9 0,1 0,-3.8,0z", 1.3),
        VS("M9.55,10.00a0.15,0.15 0,1 0,0.3,0a0.15,0.15 0,1 0,-0.3,0z", 1.6),
        VS("M14.15,10.00a0.15,0.15 0,1 0,0.3,0a0.15,0.15 0,1 0,-0.3,0z", 1.6),
        VSpec(d: "M11.2,12.6 L12,13.9 L12.8,12.6z", stroke: 1.1, fill: true, cap: .round, join: .round),
        VS("M9.6,15.6 Q12,17.6 14.4,15.6", 1.3),
        VS("M10,19.5 V21.2 M14,19.5 V21.2 M6.5,21.4 H17.5", 1.5)
    ])

    static let masks = VectorIcon(24, 24, [
        VS("M3.8,2.6 H11.4 V7.2 Q11.4,11.8 7.6,12.0 Q3.8,11.8 3.8,7.2z", 1.3, rot: -12, px: 7.6, py: 7.2),
        VS("M5.0,5.3 L6.8,4.6 M10.2,5.3 L8.4,4.6", 1.2, rot: -12, px: 7.6, py: 7.2),
        VS("M5.9,9.8 Q7.6,8.4 9.3,9.8", 1.2, rot: -12, px: 7.6, py: 7.2),
        VS("M12.6,2.6 H20.2 V7.2 Q20.2,11.8 16.4,12.0 Q12.6,11.8 12.6,7.2z", 1.3, rot: 12, px: 16.4, py: 7.2),
        VS("M13.7,5.2 Q14.7,4.2 15.7,5.2 M17.1,5.2 Q18.1,4.2 19.1,5.2", 1.2, rot: 12, px: 16.4, py: 7.2),
        VS("M14.5,8.3 Q16.4,10.4 18.3,8.3", 1.2, rot: 12, px: 16.4, py: 7.2),
        VS("M3.4,13 Q4.2,19 12,21.2 Q19.8,19 20.6,13", 1.3),
        VS("M4.2,15.4 l-1.7,-0.2", 1.1),
        VS("M5.8,18.0 l-1.8,0.2", 1.1),
        VS("M8.4,19.8 l-1.5,0.9", 1.1),
        VS("M19.8,15.4 l1.7,-0.2", 1.1),
        VS("M18.2,18.0 l1.8,0.2", 1.1),
        VS("M15.6,19.8 l1.5,0.9", 1.1)
    ])

    static let stone = VectorIcon(24, 24, [
        VS("M1.80,12.00a10.2,10.2 0,1 0,20.4,0a10.2,10.2 0,1 0,-20.4,0z", 1.3),
        VS("M12,2 L3.34,17 L20.66,17z", 1.3),
        VS("M7.98,8.96 H16.02 V17 H7.98z", 1.3),
        VS("M8.08,12.98a3.92,3.92 0,1 0,7.84,0a3.92,3.92 0,1 0,-7.84,0z", 1.3)
    ])

    // Eye of Horus (viewport 800)
    static let eye = VectorIcon(800, 800, [
        VS("M75,272 C260,278 470,150 735,262", 46),
        VS("M75,370 C190,372 290,356 340,318", 46),
        VS("M300,345 C400,250 610,235 722,385 L692,408 C640,418 600,425 560,448", 46),
        VS("M300,345 C360,410 420,440 480,448 C380,540 250,625 140,615 C70,608 80,520 135,520 C180,520 185,555 172,545", 46),
        VSpec(d: "M560,450 L560,625", stroke: 46, fill: false, cap: .round, join: .miter),
        VF("M515,260 a88,88 0 1,0 0.1,0 z")
    ])
}
