import UIKit

@inline(__always) private func kc(_ argb: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((argb >> 16) & 0xFF) / 255, green: CGFloat((argb >> 8) & 0xFF) / 255,
            blue: CGFloat(argb & 0xFF) / 255, alpha: CGFloat((argb >> 24) & 0xFF) / 255)
}

/// Colour from the RGB part of `rgb` with an explicit alpha (0...1).
@inline(__always) private func kca(_ rgb: UInt32, _ a: CGFloat) -> CGColor {
    CGColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255, alpha: min(max(a, 0), 1))
}

private extension CGContext {
    func kCircle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: CGColor) {
        setFillColor(color)
        fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    func kRing(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: CGColor, _ w: CGFloat) {
        setStrokeColor(color)
        setLineWidth(w)
        strokeEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    func kFill(_ p: CGPath, _ color: CGColor) {
        addPath(p)
        setFillColor(color)
        fillPath()
    }
    func kStroke(_ p: CGPath, _ color: CGColor, _ w: CGFloat) {
        addPath(p)
        setStrokeColor(color)
        setLineWidth(w)
        strokePath()
    }
    func kLine(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ color: CGColor, _ w: CGFloat) {
        move(to: CGPoint(x: x0, y: y0))
        addLine(to: CGPoint(x: x1, y: y1))
        setStrokeColor(color)
        setLineWidth(w)
        strokePath()
    }
}

private enum KoiShapes {
    /// Five-lobed maple leaf with teeth, unit size.
    static let maple: CGPath = {
        let lobeLen: [CGFloat] = [1, 0.86, 0.72, 0.72, 0.86]
        var degs: [CGFloat] = []
        var rads: [CGFloat] = []
        for k in 0..<5 {
            let a = -90 + CGFloat(k) * 72
            let l = lobeLen[k]
            degs.append(a - 36); rads.append(0.28)
            degs.append(a - 15); rads.append(0.66 * l)
            degs.append(a - 9); rads.append(0.50 * l)
            degs.append(a); rads.append(l)
            degs.append(a + 9); rads.append(0.50 * l)
            degs.append(a + 15); rads.append(0.66 * l)
        }
        let p = CGMutablePath()
        for j in 0..<degs.count {
            let a = degs[j] * .pi / 180
            let pt = CGPoint(x: cos(a) * rads[j], y: sin(a) * rads[j])
            if j == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }()

    /// One lotus petal, unit length, pointing up.
    static let petal: CGPath = {
        let p = CGMutablePath()
        p.move(to: .zero)
        p.addCurve(to: CGPoint(x: 0, y: -1), control1: CGPoint(x: -0.36, y: -0.22), control2: CGPoint(x: -0.30, y: -0.82))
        p.addCurve(to: .zero, control1: CGPoint(x: 0.30, y: -0.82), control2: CGPoint(x: 0.36, y: -0.22))
        p.closeSubpath()
        return p
    }()
}

extension KoiPondUIView {

    // MARK: main world draw

    func drawWorld(_ c: CGContext) {
        let w = worldW
        let H = wh
        c.setLineCap(.round)
        c.setLineJoin(.round)
        drawBares(c)

        // shadows of the pads fall on the pebbles
        for p in pads {
            c.saveGState()
            c.translateBy(x: p.cx + bobX(p) + dp(10), y: p.cy + bobY(p) + dp(14))
            c.rotate(by: sin(t * 0.3 + p.ph) * 3 * .pi / 180)
            let k = depthAt(p.cy)
            c.scaleBy(x: k, y: k)
            c.kFill(p.path, kc(0x55000000))
            c.restoreGState()
        }
        drawBits(c, high: false)
        for f in fishes {
            let k = depthAt(f.sy[0])
            c.saveGState()
            c.translateBy(x: f.sx[0], y: f.sy[0])
            c.scaleBy(x: k, y: k * KoiPondUIView.fishY)
            c.translateBy(x: -f.sx[0], y: -f.sy[0])
            drawFish(c, f, shadowOnly: true)
            c.restoreGState()
        }
        for f in fishes {
            let k = depthAt(f.sy[0])
            c.saveGState()
            c.translateBy(x: f.sx[0], y: f.sy[0])
            c.scaleBy(x: k, y: k * KoiPondUIView.fishY)
            c.translateBy(x: -f.sx[0], y: -f.sy[0])
            drawFish(c, f, shadowOnly: false)
            c.restoreGState()
        }
        c.setFillColor(kc(0x161F6B5A))
        c.fill(CGRect(x: 0, y: 0, width: w, height: H))
        drawBits(c, high: true)

        // ripples
        for r in ripples {
            let p = r.age / r.life
            let e = 1 - (1 - p) * (1 - p)
            let lw = dp(2.2) * (1 - p) + dp(0.6)
            c.kRing(r.x, r.y, r.maxR * e, CGColor(srgbRed: 235 / 255, green: 250 / 255, blue: 1, alpha: (1 - p) * 150 / 255), lw)
            c.kRing(r.x, r.y, r.maxR * e * 0.62, CGColor(srgbRed: 235 / 255, green: 250 / 255, blue: 1, alpha: (1 - p) * 80 / 255), lw)
        }

        drawYinYang(c)
        for p in pads { drawPad(c, p) }

        // maple leaves
        for l in leaves {
            c.saveGState()
            c.translateBy(x: l.x, y: l.y)
            c.rotate(by: l.rot * .pi / 180)
            let k = l.size * depthAt(l.y)
            c.scaleBy(x: k, y: k)
            c.saveGState()
            c.translateBy(x: 0.18, y: 0.28)
            c.kFill(KoiShapes.maple, kc(0x55000000))
            c.restoreGState()
            c.kFill(KoiShapes.maple, kc(l.color))
            c.kLine(0, 0.15, 0, -0.85, kc(0x88601000), 0.06)
            c.kLine(0, -0.2, 0.45, -0.55, kc(0x55601000), 0.04)
            c.kLine(0, -0.2, -0.45, -0.55, kc(0x55601000), 0.04)
            c.restoreGState()
        }
    }

    // MARK: yin-yang under the first pad

    private func drawYinYang(_ c: CGContext) {
        guard onYinYang != nil, let yc = yinCenter() else { return }
        let cx = yc.x, cy = yc.y
        let r = dp(21)
        c.saveGState()
        c.translateBy(x: cx, y: cy)
        c.rotate(by: t * 20 * .pi / 180)
        c.translateBy(x: -cx, y: -cy)
        c.kCircle(cx + dp(2), cy + dp(3), r, kc(0x55000000))
        c.kCircle(cx, cy, r, kc(0xFF000000))
        c.saveGState()
        c.clip(to: CGRect(x: cx, y: cy - r - 2, width: r + 2, height: 2 * r + 4))
        c.kCircle(cx, cy, r, kc(0xFF4DA3FF))
        c.restoreGState()
        c.kCircle(cx, cy - r / 2, r / 2, kc(0xFF4DA3FF))
        c.kCircle(cx, cy + r / 2, r / 2, kc(0xFF000000))
        c.kCircle(cx, cy - r / 2, r / 6, kc(0xFF000000))
        c.kCircle(cx, cy + r / 2, r / 6, kc(0xFF4DA3FF))
        c.kRing(cx, cy, r, kc(0xFF4DA3FF), dp(1.5))
        c.restoreGState()
    }

    // MARK: bites

    private func drawBares(_ c: CGContext) {
        guard let grad = barePaintGradient else { return }
        for b in bares {
            let k = b.age / bareLife
            let a = min(1, b.age / 0.3) * pow(1 - k, 1.5)
            if a * 255 <= 2 { continue }
            c.saveGState()
            c.setAlpha(a)
            c.drawRadialGradient(grad, startCenter: CGPoint(x: b.x, y: b.y), startRadius: 0,
                                 endCenter: CGPoint(x: b.x, y: b.y), endRadius: b.r, options: [])
            c.restoreGState()
            for j in 0..<4 {
                let fj = CGFloat(j)
                let sd = CGFloat(b.seed)
                let px = b.x + sin(sd * 1.7 + fj * 2.3) * b.r * 0.5
                let py = b.y + cos(sd * 2.9 + fj * 1.9) * b.r * 0.5
                c.kCircle(px, py, b.r * (0.12 + 0.03 * fj), kca(0x9A9C8C, a * 0.8))
                c.kCircle(px - b.r * 0.03, py - b.r * 0.03, b.r * 0.05, kca(0xFFFFFF, a * 0.25))
            }
        }
    }

    /// high = false: things on the bed (pebbles, silt), under the koi. high = true: flecks and bubbles above them.
    private func drawBits(_ c: CGContext, high: Bool) {
        for b in bits {
            let k = b.age / b.life
            switch b.kind {
            case 0:
                if high { break }
                let a = min(1, b.age / 0.08) * min(1, (1 - k) * 4)
                let lift = b.z * 0.55
                c.kCircle(b.x + dp(1.5), b.y + dp(2), b.size, kca(0x000000, a * 0.35))
                c.kCircle(b.x, b.y - lift, b.size, kca(b.color, a))
                c.kCircle(b.x - b.size * 0.3, b.y - lift - b.size * 0.3, b.size * 0.35, kca(0xFFFFFF, a * 0.4))
            case 2:
                if high { break }
                let a = (1 - k) * (1 - k) * 0.30
                c.kCircle(b.x, b.y, b.size * (0.6 + 1.4 * k), kca(b.color, a))
            case 1:
                if !high { break }
                let a = min(1, b.age / 0.1) * (1 - k) * 235 / 255
                c.kCircle(b.x, b.y - b.z * 0.35, b.size, kca(b.color, a))
            default:
                if !high { break }
                let a = (1 - k) * 200 / 255
                c.kRing(b.x, b.y - b.z * 0.6, b.size, CGColor(srgbRed: 235 / 255, green: 250 / 255, blue: 1, alpha: a), dp(0.9))
                c.kCircle(b.x - b.size * 0.35, b.y - b.z * 0.6 - b.size * 0.35, b.size * 0.28, kca(0xFFFFFF, a * 0.6))
            }
        }
    }

    // MARK: pads and lotus

    private func drawPad(_ c: CGContext, _ p: KoiPad) {
        c.saveGState()
        c.translateBy(x: p.cx + bobX(p), y: p.cy + bobY(p))
        c.rotate(by: sin(t * 0.3 + p.ph) * 3 * .pi / 180)
        let k = depthAt(p.cy)
        c.scaleBy(x: k, y: k)
        // thin dark edge under the pad
        c.saveGState()
        c.translateBy(x: dp(1.2), y: dp(1.8))
        c.kFill(p.path, kc(0x55000000))
        c.restoreGState()
        // olive top, yellowish centre and darker edge
        c.saveGState()
        c.addPath(p.path)
        c.clip()
        let cs = CGColorSpaceCreateDeviceRGB()
        let cols = p.topColors.map { UIColor(argb: $0).cgColor } as CFArray
        if let g = CGGradient(colorsSpace: cs, colors: cols, locations: [0, 0.55, 1]) {
            let ctr = CGPoint(x: -p.r * 0.25, y: -p.r * 0.25)
            c.drawRadialGradient(g, startCenter: ctr, startRadius: 0, endCenter: ctr, endRadius: p.r * 1.25,
                                 options: [.drawsAfterEndLocation])
        }
        // mottled colour
        var i = 0
        while i + 3 < p.blobs.count {
            let col = p.blobs[i + 3] > 0.5 ? kc(0x22E6F08A) : kc(0x2A1E4A12)
            c.kCircle(p.blobs[i], p.blobs[i + 1], p.blobs[i + 2], col)
            i += 4
        }
        c.kStroke(p.veins, kc(0x4A163C10), dp(0.9))
        c.kStroke(p.path, kc(0x30143A10), dp(7))
        c.restoreGState()
        // orange-brown rim
        c.kStroke(p.path, kc(0xC8A8602A), dp(1.9))
        // wet highlight
        c.saveGState()
        c.translateBy(x: -dp(0.8), y: -dp(0.9))
        c.kStroke(p.path, kc(0x30FFFFFF), dp(1.1))
        c.restoreGState()
        // two water drops
        c.setFillColor(kc(0x70FFFFFF))
        c.fillEllipse(in: CGRect(x: p.r * 0.28, y: p.r * 0.18, width: p.r * 0.12, height: p.r * 0.09))
        c.fillEllipse(in: CGRect(x: -p.r * 0.46, y: p.r * 0.34, width: p.r * 0.08, height: p.r * 0.05))
        if p.flower { drawLotus(c, -p.r * 0.05, p.r * 0.02, p.r * 0.62, p.ph * 20) }
        c.restoreGState()
    }

    private func drawLotus(_ c: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ size: CGFloat, _ rot: CGFloat) {
        let rings: [[CGFloat]] = [[1.00, 10, 0, 1.00], [0.80, 9, 0.5, 0.95], [0.58, 7, 0.25, 0.90], [0.36, 6, 0.6, 0.85]]
        c.saveGState()
        c.translateBy(x: cx, y: cy)
        c.rotate(by: rot * .pi / 180)
        c.kCircle(dp(3), dp(4), size * 0.95, kc(0x40000000))
        for (ri, ring) in rings.enumerated() {
            let l = size * ring[0]
            let count = Int(ring[1])
            let grad = petalGradients[min(ri, 2)]
            for k in 0..<count {
                c.saveGState()
                c.rotate(by: (360 / CGFloat(count)) * (CGFloat(k) + ring[2]) * .pi / 180)
                c.scaleBy(x: l * ring[3], y: l)
                c.saveGState()
                c.addPath(KoiShapes.petal)
                c.clip()
                c.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: -1),
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                c.restoreGState()
                c.kStroke(KoiShapes.petal, kc(0x44C0507A), 0.03)
                c.kLine(0, -0.1, 0, -0.82, kc(0x30C0507A), 0.02)
                c.restoreGState()
            }
            c.kCircle(0, 0, l * 0.55, kc(0x16A02850))
        }
        c.kCircle(0, 0, size * 0.17, kc(0xFFE9C63B))
        for k in 0..<14 {
            let a = CGFloat(k) * 0.4488
            c.kCircle(cos(a) * size * 0.20, sin(a) * size * 0.20, size * 0.022, kc(0xFFF2A91B))
        }
        c.kCircle(0, 0, size * 0.09, kc(0xFFB6B72B))
        for k in 0..<7 {
            let a = CGFloat(k) * 0.8976
            c.kCircle(cos(a) * size * 0.05, sin(a) * size * 0.05, size * 0.012, kc(0xFF7C8A1E))
        }
        c.restoreGState()
    }

    // MARK: koi

    /// Closed body outline through the left and right sides, smoothed with quadratic curves.
    private func outline(_ f: KoiFish) -> CGPath {
        let n = f.n
        var ox: [CGPoint] = []
        ox.reserveCapacity(n * 2)
        let roll = KoiPondUIView.roll
        for i in 0..<n {
            let wp = f.hw[i] * (1 + roll * f.ny[i])
            ox.append(CGPoint(x: f.sx[i] + f.nx[i] * wp, y: f.sy[i] + f.ny[i] * wp))
        }
        var i = n - 1
        while i >= 0 {
            let wm = f.hw[i] * (1 - roll * f.ny[i])
            ox.append(CGPoint(x: f.sx[i] - f.nx[i] * wm, y: f.sy[i] - f.ny[i] * wm))
            i -= 1
        }
        let m = ox.count
        let path = CGMutablePath()
        path.move(to: CGPoint(x: (ox[m - 1].x + ox[0].x) / 2, y: (ox[m - 1].y + ox[0].y) / 2))
        for k in 0..<m {
            let k2 = (k + 1) % m
            path.addQuadCurve(to: CGPoint(x: (ox[k].x + ox[k2].x) / 2, y: (ox[k].y + ox[k2].y) / 2), control: ox[k])
        }
        path.closeSubpath()
        return path
    }

    /// One fin blade: a curved, pointed, translucent blade with fine rays.
    private func blade(_ c: CGContext, _ bx: CGFloat, _ by: CGFloat, _ dx: CGFloat, _ dy: CGFloat,
                       length: CGFloat, width: CGFloat, curve: CGFloat, bulge: CGFloat,
                       shadow: Bool, lk: KoiLook, wave: CGFloat, ph: CGFloat) {
        let steps = 10
        let seg = length / CGFloat(steps)
        var bpx = [CGFloat](repeating: 0, count: 11)
        var bpy = [CGFloat](repeating: 0, count: 11)
        var btx = [CGFloat](repeating: 0, count: 11)
        var bty = [CGFloat](repeating: 0, count: 11)
        bpx[0] = bx; bpy[0] = by
        for k in 1...steps {
            let m = (CGFloat(k) - 0.5) / CGFloat(steps)
            let ang = 2 * curve * m + wave * pow(m, 1.25) * sin(ph - 2.6 * m)
            let ca = cos(ang), sa = sin(ang)
            let hx = dx * ca - dy * sa
            let hy = dx * sa + dy * ca
            btx[k] = hx; bty[k] = hy
            bpx[k] = bpx[k - 1] + hx * seg
            bpy[k] = bpy[k - 1] + hy * seg
        }
        btx[0] = btx[1]; bty[0] = bty[1]
        func wAt(_ m: CGFloat) -> CGFloat { width * (0.12 * (1 - m) + sin(.pi * pow(m, 0.75))) }
        let fin = CGMutablePath()
        for k in 0...steps {
            let w = wAt(CGFloat(k) / CGFloat(steps)) * bulge
            let x = bpx[k] - bty[k] * w
            let y = bpy[k] + btx[k] * w
            if k == 0 { fin.move(to: CGPoint(x: x, y: y)) } else { fin.addLine(to: CGPoint(x: x, y: y)) }
        }
        var k = steps
        while k >= 0 {
            let w = wAt(CGFloat(k) / CGFloat(steps)) * bulge * 0.4
            fin.addLine(to: CGPoint(x: bpx[k] + bty[k] * w, y: bpy[k] - btx[k] * w))
            k -= 1
        }
        fin.closeSubpath()
        c.kFill(fin, shadow ? kc(0x3E000000) : kc(lk.finA))
        if shadow { return }
        c.kStroke(fin, kc(lk.finEdge), dp(0.9))
        let rays: [CGFloat] = [-0.45, 0.05, 0.55]
        for u in rays {
            let rp = CGMutablePath()
            for j in 2...9 {
                let w = wAt(CGFloat(j) / CGFloat(steps))
                let off = u > 0 ? u * w * bulge : u * w * bulge * 0.4
                let x = bpx[j] - bty[j] * off
                let y = bpy[j] + btx[j] * off
                if j == 2 { rp.move(to: CGPoint(x: x, y: y)) } else { rp.addLine(to: CGPoint(x: x, y: y)) }
            }
            c.kStroke(rp, kc(lk.finLine), dp(0.6))
        }
    }

    /// The tail: a vertical fin seen almost edge-on from above, forked into two lobes that follow the body wave.
    private func tailFin(_ c: CGContext, _ f: KoiFish, shadow: Bool) {
        let n = f.n
        let nx = f.tnx, ny = f.tny
        let lenU = f.len * 0.66
        let lenL = f.len * 0.50
        let vel = cos(f.phase - koiWaveK)
        let moving = 0.35 + 0.65 * min(1, f.speed / (f.len * 0.4))
        let vis = 0.14 + 0.61 * abs(vel) * moving
        let half = f.len * 0.40 * 0.5 * vis
        let latU = half * 0.9
        let latL = half * 0.9
        let stalk = max(f.hw[n - 1], dp(1.2))
        let wMax = f.len * 0.050
        let t0: CGFloat = 0.97
        let ttU = 1 + lenU / f.len
        let ttL = 1 + lenL / f.len
        let seedF = CGFloat(f.seed)
        let flU = f.len * 0.03 * sin(f.phase * 0.6 + seedF)
        let flL = f.len * 0.025 * sin(f.phase * 0.7 + seedF * 2)
        func bodyX(_ tt: CGFloat, _ ph: CGFloat) -> CGFloat { f.xs[n - 1] + f.tdx * (tt - 1) * f.len + f.tnx * f.waveOff(tt, ph) }
        func bodyY(_ tt: CGFloat, _ ph: CGFloat) -> CGFloat { f.ys[n - 1] + f.tdy * (tt - 1) * f.len + f.tny * f.waveOff(tt, ph) }
        func upX(_ m: CGFloat) -> CGFloat {
            let tt = t0 + (ttU - t0) * m
            return bodyX(tt, f.phase - 0.6 * m) + nx * (latU * pow(m, 1.4) + flU * pow(m, 1.8))
        }
        func upY(_ m: CGFloat) -> CGFloat {
            let tt = t0 + (ttU - t0) * m
            return bodyY(tt, f.phase - 0.6 * m) + ny * (latU * pow(m, 1.4) + flU * pow(m, 1.8))
        }
        func loX(_ m: CGFloat) -> CGFloat {
            let tt = t0 + (ttL - t0) * m
            return bodyX(tt, f.phase + 0.5 * m) + nx * (-latL * pow(m, 1.4) + flL * pow(m, 1.8))
        }
        func loY(_ m: CGFloat) -> CGFloat {
            let tt = t0 + (ttL - t0) * m
            return bodyY(tt, f.phase + 0.5 * m) + ny * (-latL * pow(m, 1.4) + flL * pow(m, 1.8))
        }
        func wd(_ m: CGFloat) -> CGFloat { stalk * (1 - m) * (1 - m) + wMax * sin(.pi * pow(m, 0.75)) }
        let steps = 12
        let web: CGFloat = 0.42
        let fin = CGMutablePath()
        fin.move(to: CGPoint(x: upX(0) + nx * wd(0), y: upY(0) + ny * wd(0)))
        for k in 1...steps {
            let m = CGFloat(k) / CGFloat(steps)
            fin.addLine(to: CGPoint(x: upX(m) + nx * wd(m), y: upY(m) + ny * wd(m)))
        }
        var k = steps - 1
        while k >= 0 {
            let m = CGFloat(k) / CGFloat(steps)
            if m >= web { fin.addLine(to: CGPoint(x: upX(m) - nx * wd(m), y: upY(m) - ny * wd(m))) }
            k -= 1
        }
        fin.addLine(to: CGPoint(x: loX(web) + nx * wd(web), y: loY(web) + ny * wd(web)))
        for k2 in 1...steps {
            let m = CGFloat(k2) / CGFloat(steps)
            if m > web { fin.addLine(to: CGPoint(x: loX(m) + nx * wd(m), y: loY(m) + ny * wd(m))) }
        }
        k = steps
        while k >= 0 {
            let m = CGFloat(k) / CGFloat(steps)
            fin.addLine(to: CGPoint(x: loX(m) - nx * wd(m), y: loY(m) - ny * wd(m)))
            k -= 1
        }
        fin.closeSubpath()
        c.kFill(fin, shadow ? kc(0x3E000000) : kc(f.look.finA))
        if shadow { return }
        c.kStroke(fin, kc(f.look.finEdge), dp(1.0))
        for lobe in 0..<2 {
            let up = lobe == 0
            for k3 in 0..<5 {
                let u = CGFloat(k3) / 4 * 1.6 - 0.8
                let rp = CGMutablePath()
                for j in 0...7 {
                    let m = 0.08 + 0.89 * CGFloat(j) / 7
                    let qx = (up ? upX(m) : loX(m)) + nx * wd(m) * u
                    let qy = (up ? upY(m) : loY(m)) + ny * wd(m) * u
                    if j == 0 { rp.move(to: CGPoint(x: qx, y: qy)) } else { rp.addLine(to: CGPoint(x: qx, y: qy)) }
                }
                let dark = f.look.stripes && k3 % 2 == 1
                c.kStroke(rp, dark ? kc(0xB0151519) : kc(f.look.finLine), dark ? dp(2.0) : dp(0.6))
            }
        }
    }

    /// Pectoral (i about 6) and pelvic (i about 17) fins: two long pointed blades held swept back.
    private func sideFin(_ c: CGContext, _ f: KoiFish, _ i: Int, _ side: CGFloat, _ size: CGFloat, shadow: Bool) {
        let hx = f.sx[i - 1] - f.sx[i + 1]
        let hy = f.sy[i - 1] - f.sy[i + 1]
        let l = max(0.001, hypot(hx, hy))
        let ux = hx / l, uy = hy / l
        let fold = 1 - 0.40 * min(1, f.speed / (f.len * 0.6))
        let flap = (0.50 + 0.10 * sin(f.phase * 0.9 + side * 1.4 + CGFloat(i))) * fold + 0.05
        for j in 0..<2 {
            let fj = CGFloat(j)
            let a = flap + fj * 0.22 + 0.06 * sin(f.phase * 1.3 + fj * 1.1 + side)
            let dx = -ux * cos(a) + f.nx[i] * side * sin(a)
            let dy = -uy * cos(a) + f.ny[i] * side * sin(a)
            let bx = f.sx[i] + f.nx[i] * f.hw[i] * 0.60 * side
            let by = f.sy[i] + f.ny[i] * f.hw[i] * 0.60 * side
            let lf: CGFloat = j == 0 ? 1 : 0.82
            let tt = CGFloat(i) / CGFloat(f.n - 1)
            let moving = 0.45 + 0.55 * min(1, f.speed / (f.len * 0.5))
            let sg: CGFloat = (uy * f.nx[i] - ux * f.ny[i]) >= 0 ? 1 : -1
            let wave = sg * (0.34 + 0.46 * moving) * (1.15 - 0.25 * fj)
            let ph = f.phase - koiWaveK * tt + side * 0.3 + fj * 0.55
            blade(c, bx, by, dx, dy, length: f.len * 0.46 * size * lf, width: f.len * 0.068 * size * (1 - 0.12 * fj),
                  curve: side * 0.16, bulge: -side, shadow: shadow, lk: f.look, wave: wave, ph: ph)
        }
    }

    /// The dorsal fin: a narrow ribbon along the back that opens a little as the body sways.
    private func dorsalFin(_ c: CGContext, _ f: KoiFish, shadow: Bool) {
        let i0 = 8, i1 = 18
        let ys = KoiPondUIView.YS
        let vis = 0.60 + 0.40 * abs(cos(f.phase - koiWaveK * 0.35))
        let fin = CGMutablePath()
        fin.move(to: CGPoint(x: f.sx[i0], y: f.sy[i0]))
        for i in i0...i1 { fin.addLine(to: CGPoint(x: f.sx[i], y: f.sy[i])) }
        var i = i1
        while i >= i0 {
            let k = CGFloat(i - i0) / CGFloat(i1 - i0)
            let h = f.bodyW * 1.5 * sin(.pi * pow(k, 0.7)) * vis
            fin.addLine(to: CGPoint(x: f.sx[i], y: f.sy[i] - (h + f.bodyW * 0.22) / ys))
            i -= 1
        }
        fin.closeSubpath()
        c.kFill(fin, shadow ? kc(0x3E000000) : kc(f.look.finA))
        if shadow { return }
        c.kStroke(fin, kc(f.look.finEdge), dp(0.9))
        var j = i0 + 1
        while j < i1 {
            let k = CGFloat(j - i0) / CGFloat(i1 - i0)
            let h = f.bodyW * 1.5 * sin(.pi * pow(k, 0.7)) * vis
            c.kLine(f.sx[j], f.sy[j], f.sx[j], f.sy[j] - (h + f.bodyW * 0.22) / ys, kc(f.look.finLine), dp(0.6))
            j += 2
        }
    }

    /// Two barbels tucked against the body, swaying with a delay along their length.
    private func drawWhiskers(_ c: CGContext, _ f: KoiFish) {
        let segs = 10
        let drag = min(1, f.speed / (f.len * 0.6))
        let last: CGFloat = 7.5
        for side in [CGFloat(1), CGFloat(-1)] {
            var px: CGFloat = 0, py: CGFloat = 0
            for j in 0...segs {
                let m = CGFloat(j) / CGFloat(segs)
                let si = 0.3 + (last - 0.3) * m
                let i0 = min(max(Int(si), 0), f.n - 2)
                let fr = si - CGFloat(i0)
                let sx = f.sx[i0] + (f.sx[i0 + 1] - f.sx[i0]) * fr
                let sy = f.sy[i0] + (f.sy[i0 + 1] - f.sy[i0]) * fr
                let nx = f.nx[i0] + (f.nx[i0 + 1] - f.nx[i0]) * fr
                let ny = f.ny[i0] + (f.ny[i0 + 1] - f.ny[i0]) * fr
                let hw = f.hw[i0] + (f.hw[i0 + 1] - f.hw[i0]) * fr
                let sway = sin(f.phase * 1.3 - m * 2.4 + side * 0.8) * (0.05 + 0.10 * drag) * m
                let lat = hw * (0.80 + 0.22 * m) + f.bodyW * (0.10 * m * m + sway)
                let qx = sx + nx * lat * side
                let qy = sy + ny * lat * side
                if j > 0 { c.kLine(px, py, qx, qy, kc(0xE6B07A4A), dp(1.7) - dp(1.1) * m) }
                px = qx; py = qy
            }
        }
    }

    /// A small crescent lip at the front of the snout that opens into a dark mouth when the koi bites.
    private func drawMouth(_ c: CGContext, _ f: KoiFish) {
        let m = f.mouth
        let bw = f.bodyW
        let ux = f.ux[0], uy = f.uy[0], nx = f.nx[0], ny = f.ny[0]
        let tx0 = f.sx[0], ty0 = f.sy[0]
        let cw = bw * (0.30 + 0.12 * m)
        let lx = tx0 - ux * bw * 0.16 + nx * cw, ly = ty0 - uy * bw * 0.16 + ny * cw
        let rx = tx0 - ux * bw * 0.16 - nx * cw, ry = ty0 - uy * bw * 0.16 - ny * cw
        let fx = tx0 + ux * bw * 0.20, fy = ty0 + uy * bw * 0.20
        let k = 0.20 - 1.2 * m
        let bx = tx0 + ux * bw * k, by = ty0 + uy * bw * k
        let mp = CGMutablePath()
        mp.move(to: CGPoint(x: lx, y: ly))
        mp.addQuadCurve(to: CGPoint(x: rx, y: ry), control: CGPoint(x: fx, y: fy))
        mp.addQuadCurve(to: CGPoint(x: lx, y: ly), control: CGPoint(x: bx, y: by))
        mp.closeSubpath()
        if m > 0.06 { c.kFill(mp, kc(0xFF2A0E0E)) }
        c.kStroke(mp, kc(f.look.lip), dp(2.4) + dp(0.8) * m)
        c.kStroke(mp, kc(0xCC2A0E0E), dp(1.0))
        let nostril = f.pattern == 4 ? kc(0x88D8D8E0) : kc(0x55000000)
        let nr = max(dp(1.1), bw * 0.07)
        for sd in [CGFloat(1), CGFloat(-1)] {
            c.kRing(f.sx[1] + f.nx[1] * f.hw[1] * 0.45 * sd, f.sy[1] + f.ny[1] * f.hw[1] * 0.45 * sd, nr, nostril, dp(0.7))
        }
    }

    private func drawFish(_ c: CGContext, _ f: KoiFish, shadowOnly: Bool) {
        let n = f.n
        let lk = f.look
        let body = outline(f)
        if shadowOnly {
            let sox = dp(7) + f.depth * dp(14)
            let soy = dp(10) + f.depth * dp(18)
            c.saveGState()
            c.translateBy(x: sox, y: soy)
            c.kStroke(body, kc(0x16000000), dp(7))
            c.kFill(body, kc(0x3E000000))
            tailFin(c, f, shadow: true)
            sideFin(c, f, 6, 1, 1, shadow: true)
            sideFin(c, f, 6, -1, 1, shadow: true)
            dorsalFin(c, f, shadow: true)
            c.restoreGState()
            return
        }
        tailFin(c, f, shadow: false)
        let nearP: CGFloat = f.ny[6] >= 0 ? 1 : -1
        let nearV: CGFloat = f.ny[17] >= 0 ? 1 : -1
        sideFin(c, f, 17, nearV, 0.75 * 1.18, shadow: false)
        sideFin(c, f, 17, -nearV, 0.75 * 0.82, shadow: false)
        sideFin(c, f, 6, nearP, 1.18, shadow: false)
        sideFin(c, f, 6, -nearP, 0.82, shadow: false)

        // body skin, then colour patches, all clipped to the body outline
        c.kFill(body, kc(lk.skin))
        c.saveGState()
        c.addPath(body)
        c.clip()
        for p in f.patches {
            for i in 0..<n {
                let tt = CGFloat(i) / CGFloat(n - 1)
                if tt < p.a || tt > p.b { continue }
                let u = (tt - p.a) / (p.b - p.a)
                let env: CGFloat
                if p.a < 0.05 {
                    env = min(max(1 - u * u * u, 0.3), 1)
                } else {
                    env = max(0.3, pow(max(sin(u * .pi), 0), 0.6))
                }
                let wob = 1 + 0.12 * sin(CGFloat(i) * 1.7 + p.a * 40)
                let rr = f.hw[i] * p.rad * env * wob
                let px = f.sx[i] + f.nx[i] * p.lat * f.hw[i]
                let py = f.sy[i] + f.ny[i] * p.lat * f.hw[i]
                c.kCircle(px, py, rr * 1.16, kca(p.color, 0x4C / 255.0))
                c.kCircle(px, py, rr, kc(p.color))
                if p.color != koiBLACK { c.kCircle(px, py, rr * 0.55, kc(0x30B8280F)) }
            }
        }
        // scales: tiny overlapping arcs that open towards the tail (one stroke for all of them)
        let scales = CGMutablePath()
        for i in 4..<(n - 4) {
            let sr = f.bodyW * 0.20
            let a0 = (atan2(f.uy[i], f.ux[i]) * 180 / .pi + 180 - 65) * .pi / 180
            for j in -2...2 {
                let lat = (CGFloat(j) + (i % 2 == 0 ? 0 : 0.5)) * 0.36 * f.hw[i]
                if abs(lat) > f.hw[i] * 0.92 { continue }
                let cx = f.sx[i] + f.nx[i] * lat
                let cy = f.sy[i] + f.ny[i] * lat
                scales.move(to: CGPoint(x: cx + cos(a0) * sr, y: cy + sin(a0) * sr))
                scales.addArc(center: CGPoint(x: cx, y: cy), radius: sr, startAngle: a0, endAngle: a0 + 130 * .pi / 180, clockwise: false)
            }
        }
        c.kStroke(scales, kc(lk.scaleCol), dp(0.7))
        // roundness: shaded edges
        c.kStroke(body, kc(0x16000000), dp(18))
        c.kStroke(body, kc(0x1C000000), dp(10))
        c.kStroke(body, kc(0x24000000), dp(5))
        c.saveGState()
        c.translateBy(x: -dp(2.2), y: -dp(2.6))
        c.kStroke(body, kc(0x30000000), dp(7))
        c.restoreGState()
        // side profile: the flank facing the camera rolls away into shade, the back stays bright
        let ys = KoiPondUIView.YS
        for k in 0..<4 {
            let fk = CGFloat(k)
            c.saveGState()
            c.translateBy(x: 0, y: -f.bodyW * (0.10 + 0.12 * fk) / ys)
            let col = CGColor(srgbRed: 20 / 255, green: 24 / 255, blue: 30 / 255, alpha: (62 - 9 * fk) / 255)
            c.kStroke(body, col, f.bodyW * (0.55 - 0.08 * fk))
            c.restoreGState()
        }
        // bright, wet-looking back
        let spine = CGMutablePath()
        spine.move(to: CGPoint(x: f.sx[2], y: f.sy[2]))
        for i in 3..<(n - 5) { spine.addLine(to: CGPoint(x: f.sx[i], y: f.sy[i])) }
        c.saveGState()
        c.translateBy(x: -dp(1.8), y: -dp(2.2))
        c.kStroke(spine, kca(0xFFFFFF, CGFloat(lk.sheen) / 255), f.bodyW * 1.5)
        c.kStroke(spine, kca(0xFFFFFF, CGFloat(lk.sheen + 4) / 255), f.bodyW * 0.9)
        c.restoreGState()
        // gill covers pump with the breathing and flare when the mouth opens
        let gl = min(1, (0.5 + 0.5 * sin(f.breath * 2)) * 0.6 + f.mouth * 0.5)
        for side in [CGFloat(1), CGFloat(-1)] {
            let gp = CGMutablePath()
            gp.move(to: CGPoint(x: f.sx[4] + f.nx[4] * f.hw[4] * 0.95 * side, y: f.sy[4] + f.ny[4] * f.hw[4] * 0.95 * side))
            gp.addQuadCurve(to: CGPoint(x: f.sx[7] + f.nx[7] * f.hw[7] * 0.45 * side, y: f.sy[7] + f.ny[7] * f.hw[7] * 0.45 * side),
                            control: CGPoint(x: f.sx[6] + f.nx[6] * f.hw[6] * 0.98 * side, y: f.sy[6] + f.ny[6] * f.hw[6] * 0.98 * side))
            c.kStroke(gp, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: (0x38 + 0x30 * gl) / 255), dp(1.1 + 0.9 * gl))
            if gl > 0.15 {
                c.saveGState()
                c.translateBy(x: -f.ux[6] * dp(1.6) * gl, y: -f.uy[6] * dp(1.6) * gl)
                c.kStroke(gp, CGColor(srgbRed: 200 / 255, green: 60 / 255, blue: 70 / 255, alpha: gl * 120 / 255), dp(0.3) + dp(0.9) * gl)
                c.restoreGState()
            }
        }
        c.restoreGState()
        c.kStroke(body, kc(0x55000000), dp(1))

        dorsalFin(c, f, shadow: false)
        drawMouth(c, f)
        drawWhiskers(c, f)
        // big, friendly eyes on the sides of the head
        let roll = KoiPondUIView.roll
        for side in [CGFloat(1), CGFloat(-1)] {
            let i = 2
            let near: CGFloat = side * f.ny[i] >= 0 ? 1 : 0
            let k = f.hw[i] * (0.80 + 0.12 * (1 - near)) * side * (1 + roll * f.ny[i] * side)
            let ex = f.sx[i] + f.nx[i] * k
            let ey = f.sy[i] + f.ny[i] * k
            let er = max(dp(2.2), f.bodyW * 0.16) * (near > 0 ? 1.2 : 0.78)
            c.kCircle(ex, ey, er * 1.28, kc(lk.eyeRing))
            c.kCircle(ex, ey, er, kc(lk.eyeA))
            c.kCircle(ex + er * 0.1, ey + er * 0.12, er * 0.55, kc(lk.eyeB))
            c.kCircle(ex - er * 0.32, ey - er * 0.34, er * 0.32, kc(0xF2FFFFFF))
        }
        if f.tap > 0 {
            c.kStroke(body, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: f.tap * 150 / 255), dp(4))
        }
    }
}
