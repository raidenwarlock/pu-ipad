import SwiftUI
import UIKit

// MARK: - Tile model

enum TileIcon {
    case vector(VectorIcon)
    case symbol(String)
}

struct CarouselTile {
    let title: String
    let subtitle: String
    let accent: UInt32      // 0xRRGGBB
    let icon: TileIcon
}

// MARK: - Card art (port of CarouselArt.kt)

enum CarouselArt {
    private static func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> UIColor {
        func ch(_ v: UInt32, _ s: UInt32) -> CGFloat { CGFloat((v >> s) & 0xFF) }
        let r = (ch(a, 16) + (ch(b, 16) - ch(a, 16)) * t).rounded(.down) / 255
        let g = (ch(a, 8) + (ch(b, 8) - ch(a, 8)) * t).rounded(.down) / 255
        let bl = (ch(a, 0) + (ch(b, 0) - ch(a, 0)) * t).rounded(.down) / 255
        return UIColor(red: r, green: g, blue: bl, alpha: 1)
    }

    private static func drawIcon(_ icon: TileIcon, in c: CGContext, rect: CGRect, color: UIColor, alpha: CGFloat) {
        switch icon {
        case .vector(let v):
            v.draw(in: c, rect: rect, color: color, alpha: alpha)
        case .symbol(let name):
            let cfg = UIImage.SymbolConfiguration(pointSize: rect.height * 0.8, weight: .semibold)
            if let img = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(color, renderingMode: .alwaysOriginal) {
                let sz = img.size
                let k = min(rect.width / max(sz.width, 1), rect.height / max(sz.height, 1))
                let w = sz.width * k, h = sz.height * k
                img.draw(in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h), blendMode: .normal, alpha: alpha)
            }
        }
    }

    static func card(_ t: CarouselTile, w: CGFloat, h: CGFloat, radius: CGFloat, scale: CGFloat) -> CGImage? {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = scale
        fmt.opaque = false
        let r = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt)
        let img = r.image { rc in
            let c = rc.cgContext
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            let rr = UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath
            let cs = CGColorSpaceCreateDeviceRGB()
            let accent = UIColor(hex: t.accent)

            // base gradient tinted by the accent
            c.saveGState()
            c.addPath(rr)
            c.clip()
            let cols = [mix(0x1A1D26, t.accent, 0.20).cgColor, UIColor(hex: 0x0A0B10).cgColor, UIColor(hex: 0x050608).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: cols, locations: [0, 0.6, 1]) {
                c.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
            }
            // soft light from the top-left corner
            let rcols = [UIColor(white: 1, alpha: 46.0 / 255).cgColor, UIColor(white: 1, alpha: 0).cgColor] as CFArray
            if let g2 = CGGradient(colorsSpace: cs, colors: rcols, locations: [0, 1]) {
                let p = CGPoint(x: w * 0.18, y: h * 0.02)
                c.drawRadialGradient(g2, startCenter: p, startRadius: 0, endCenter: p, endRadius: w * 0.95, options: [])
            }
            c.restoreGState()

            // big faint watermark icon
            let s = (w * 0.56).rounded(.down)
            let l = w - s - (w * 0.07).rounded(.down)
            let tp = h - s - (h * 0.07).rounded(.down)
            drawIcon(t.icon, in: c, rect: CGRect(x: l, y: tp, width: s, height: s), color: accent, alpha: 34.0 / 255)

            // hairline border
            let sw = max(w * 0.0035, 1)
            let half = sw / 2
            let bp = UIBezierPath(roundedRect: CGRect(x: half, y: half, width: w - sw, height: h - sw), cornerRadius: radius).cgPath
            c.addPath(bp)
            c.setStrokeColor(UIColor(white: 1, alpha: 46.0 / 255).cgColor)
            c.setLineWidth(sw)
            c.strokePath()
        }
        return img.cgImage
    }

    static func foreground(_ t: CarouselTile, w: CGFloat, h: CGFloat, radius: CGFloat, scale: CGFloat) -> CGImage? {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = scale
        fmt.opaque = false
        let r = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt)
        let img = r.image { rc in
            let c = rc.cgContext
            let m = w * 0.09
            let badge = w * 0.28
            let accent = UIColor(hex: t.accent)
            let br = CGRect(x: m, y: m, width: badge, height: badge)
            let bpath = UIBezierPath(roundedRect: br, cornerRadius: radius * 0.8).cgPath
            c.addPath(bpath)
            c.setFillColor(accent.withAlphaComponent(46.0 / 255).cgColor)
            c.fillPath()
            c.addPath(bpath)
            c.setStrokeColor(accent.withAlphaComponent(120.0 / 255).cgColor)
            c.setLineWidth(max(w * 0.006, 1))
            c.strokePath()
            let inset = (badge * 0.24).rounded(.down)
            let ir = CGRect(x: br.minX + inset, y: br.minY + inset, width: br.width - 2 * inset, height: br.height - 2 * inset)
            drawIcon(t.icon, in: c, rect: ir, color: .white, alpha: 1)

            // title + subtitle, bottom-left
            let titleFont = UIFont.boldSystemFont(ofSize: w * 0.118)
            let subFont = UIFont.systemFont(ofSize: w * 0.074)
            let maxW = w - 2 * m
            let titleStr = ellipsize(t.title, font: titleFont, maxW: maxW)
            let subStr = ellipsize(t.subtitle, font: subFont, maxW: maxW)
            let subBase = h - m
            let titleBase = h - m - subFont.pointSize * 1.35
            (titleStr as NSString).draw(at: CGPoint(x: m, y: titleBase - titleFont.ascender),
                                        withAttributes: [.font: titleFont, .foregroundColor: UIColor.white])
            (subStr as NSString).draw(at: CGPoint(x: m, y: subBase - subFont.ascender),
                                      withAttributes: [.font: subFont, .foregroundColor: UIColor(hex: 0x8FA3C4)])
        }
        return img.cgImage
    }

    private static func ellipsize(_ s: String, font: UIFont, maxW: CGFloat) -> String {
        func width(_ x: String) -> CGFloat { (x as NSString).size(withAttributes: [.font: font]).width }
        if width(s) <= maxW { return s }
        var chars = Array(s)
        while !chars.isEmpty {
            chars.removeLast()
            let cand = String(chars).trimmingCharacters(in: .whitespaces) + "…"
            if width(cand) <= maxW { return cand }
        }
        return "…"
    }
}

// MARK: - The carousel view

private final class CarouselLinkProxy {
    weak var target: CarouselUIView?
    @objc func tick(_ link: CADisplayLink) { target?.step(link) }
}

final class CarouselUIView: UIView {
    // props (same values HomeScreen.kt uses)
    private static let cardW: CGFloat = 220
    private static let gapV: CGFloat = 25
    private static let tiltDeg: CGFloat = -5
    private static let persp: CGFloat = 2500
    private static let driftSpeed: CGFloat = 14
    private static let momentum: CGFloat = 0.6
    private static let parallax: CGFloat = 0.3
    private static let stretch: CGFloat = 0.5
    private static let depthFade: CGFloat = 0.55
    private static let innerShade: CGFloat = 0.6
    private static let cornerRadius: CGFloat = 12
    private static let maxUnit: CGFloat = 1.05
    private static let cols = 12
    private static let introStagger: CGFloat = 0.07
    private static let introDur: CGFloat = 0.8

    // geometry helpers shared with SwiftUI (height needed for a given width)
    static func unitFor(width: CGFloat, count n: Int) -> (unit: CGFloat, ringR: CGFloat) {
        guard n > 0, width > 0 else { return (1, 1) }
        let ringR = CGFloat(n) * (cardW + gapV) / (2 * .pi)
        let byRing = width * 0.5 * 0.96 / ringR
        let byCard = width * 0.42 / cardW
        // On a wide tablet the cards used to grow with the screen; they stay at (about) their design size instead.
        return (min(byRing, byCard, maxUnit), ringR)
    }

    static func neededHeight(width: CGFloat, count n: Int) -> CGFloat {
        let (u, ringR) = unitFor(width: width, count: n)
        let front = persp / max(persp - ringR, 1)
        let tiltPx = 2 * ringR * sin(abs(tiltDeg) * .pi / 180) * u
        let cardH = cardW
        let riseUnits = cardH * 0.3
        return cardH * u * front + tiltPx + 2 * riseUnits * u + 16
    }

    private enum Mode { case drag, fling, snap, hold, drift }

    var onTileTap: ((Int) -> Void)?
    var active: Bool = true { didSet { updateLink(); if active { wake() } } }

    private var tiles: [CarouselTile] = []
    private var n = 0
    private var cardH: CGFloat = CarouselUIView.cardW
    private var ringR: CGFloat = 1
    private var slot: CGFloat = 45
    private var baseHalf: CGFloat = 0.35
    private var unit: CGFloat = 1
    private var cx: CGFloat = 0
    private var cy: CGFloat = 0
    private var riseUnits: CGFloat { cardH * 0.3 }

    private let holder = CALayer()
    private var artLayers: [[CALayer]] = []
    private var fgLayers: [[CALayer]] = []
    private var builtSize: CGSize = .zero
    private var needsRebuild = true

    private var alphaOf: [CGFloat] = []
    private var cosOf: [CGFloat] = []
    private var pressScale: [CGFloat] = []
    private var order: [Int] = []
    private var bbox: [CGFloat] = []

    private var px = [CGFloat](repeating: 0, count: 26)
    private var py = [CGFloat](repeating: 0, count: 26)
    private var pz = [CGFloat](repeating: 0, count: 26)

    private var mode: Mode = .hold
    private var theta: CGFloat = 0
    private var vel: CGFloat = 0
    private var snapTarget: CGFloat = 0
    private var holdUntil: CFTimeInterval = 0
    private var introT: CGFloat = 0
    private var introStarted = false
    private var pressed = -1
    private let reduceMotion = UIAccessibility.isReduceMotionEnabled

    private var link: CADisplayLink?
    private let proxy = CarouselLinkProxy()
    private var lastTs: CFTimeInterval = 0

    private var downX: CGFloat = 0
    private var lastX: CGFloat = 0
    private var lastMoveT: CFTimeInterval = 0
    private var dragging = false
    private let slop: CGFloat = 8

    private let dir: CGFloat = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        layer.addSublayer(holder)
        proxy.target = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { link?.invalidate() }

    // MARK: API

    func setItems(_ list: [CarouselTile]) {
        tiles = list
        n = list.count
        cardH = CarouselUIView.cardW
        alphaOf = [CGFloat](repeating: 1, count: n)
        cosOf = [CGFloat](repeating: 1, count: n)
        pressScale = [CGFloat](repeating: 1, count: n)
        order = Array(0..<n)
        bbox = [CGFloat](repeating: 0, count: n * 4)
        if n > 0 {
            slot = 360 / CGFloat(n)
            ringR = CGFloat(n) * (CarouselUIView.cardW + CarouselUIView.gapV) / (2 * .pi)
            baseHalf = CarouselUIView.cardW / (2 * ringR)
        }
        theta = 0
        needsRebuild = true
        beginHold(0)
        setNeedsLayout()
    }

    func replayIntro() {
        if reduceMotion { introT = 99; return }
        introT = 0
        introStarted = true
        wake()
    }

    // MARK: layout

    override func layoutSubviews() {
        super.layoutSubviews()
        holder.frame = bounds
        let u = CarouselUIView.unitFor(width: bounds.width, count: n).unit
        if abs(u - unit) > 0.001 || builtSize != bounds.size { needsRebuild = true }
        unit = u
        cx = bounds.width / 2
        cy = bounds.height / 2
        if needsRebuild { rebuild() }
        layoutFrame()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLink()
        if window != nil {
            if !introStarted {
                introStarted = true
                introT = reduceMotion ? 99 : 0
            }
            lastTs = 0
            wake()
        }
    }

    private func rebuild() {
        for arr in artLayers { for l in arr { l.removeFromSuperlayer() } }
        for arr in fgLayers { for l in arr { l.removeFromSuperlayer() } }
        artLayers = []
        fgLayers = []
        builtSize = bounds.size
        needsRebuild = false
        guard n > 0, bounds.width > 1, bounds.height > 1 else { return }
        let scale = max(traitCollection.displayScale, 1)
        let cols = CarouselUIView.cols
        let wpt = CarouselUIView.cardW * unit
        let pw = max(cols, Int((wpt * scale / CGFloat(cols)).rounded()) * cols)
        let ptW = CGFloat(pw) / scale
        let ptH = ptW * cardH / CarouselUIView.cardW
        let radius = CarouselUIView.cornerRadius * unit
        for i in 0..<n {
            let a = CarouselArt.card(tiles[i], w: ptW, h: ptH, radius: radius, scale: scale)
            let f = CarouselArt.foreground(tiles[i], w: ptW, h: ptH, radius: radius, scale: scale)
            var al: [CALayer] = []
            var fl: [CALayer] = []
            for c in 0..<cols {
                al.append(makeFacet(a, col: c))
                fl.append(makeFacet(f, col: c))
            }
            artLayers.append(al)
            fgLayers.append(fl)
        }
    }

    private func makeFacet(_ img: CGImage?, col: Int) -> CALayer {
        let cols = CarouselUIView.cols
        let l = CALayer()
        l.contents = img
        l.contentsGravity = .resize
        l.contentsRect = CGRect(x: CGFloat(col) / CGFloat(cols), y: 0, width: 1 / CGFloat(cols), height: 1)
        l.allowsEdgeAntialiasing = true
        var mask: CAEdgeAntialiasingMask = [.layerTopEdge, .layerBottomEdge]
        if col == 0 { mask.insert(.layerLeftEdge) }
        if col == cols - 1 { mask.insert(.layerRightEdge) }
        l.edgeAntialiasingMask = mask
        l.isHidden = true
        holder.addSublayer(l)
        return l
    }

    // MARK: display link

    private func updateLink() {
        if window != nil && active {
            if link == nil {
                let l = CADisplayLink(target: proxy, selector: #selector(CarouselLinkProxy.tick(_:)))
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
                l.add(to: .main, forMode: .common)
                link = l
            }
            link?.isPaused = false
        } else {
            link?.invalidate()
            link = nil
            lastTs = 0
        }
    }

    private func wake() {
        link?.isPaused = false
    }

    private func needsFrames() -> Bool {
        if introT < CGFloat(n) * CarouselUIView.introStagger + CarouselUIView.introDur { return true }
        if mode != .hold { return true }
        if !reduceMotion { return true }
        for i in 0..<n where abs(pressScale[i] - (i == pressed ? 0.96 : 1)) > 0.002 { return true }
        return false
    }

    fileprivate func step(_ l: CADisplayLink) {
        let ts = l.timestamp
        let dt: CGFloat = lastTs == 0 ? 0 : CGFloat(min(ts - lastTs, 0.05))
        lastTs = ts
        physics(dt)
        layoutFrame()
        if !needsFrames() {
            l.isPaused = true
            lastTs = 0
        }
    }

    // MARK: physics

    private func wrap180(_ d: CGFloat) -> CGFloat {
        var x = d.truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 }
        if x <= -180 { x += 360 }
        return x
    }

    private func beginHold(_ delay: CFTimeInterval) {
        mode = .hold
        vel = 0
        holdUntil = CACurrentMediaTime() + delay
    }

    private func beginSnap(_ target: CGFloat) {
        snapTarget = target
        mode = .snap
    }

    private func nearestSlot() -> CGFloat { (theta / slot).rounded() * slot }

    private func physics(_ dt: CGFloat) {
        if n == 0 { return }
        if introT < CGFloat(n) * CarouselUIView.introStagger + CarouselUIView.introDur { introT += dt }

        let k = 1 - exp(-dt * 18)
        for i in 0..<n {
            let target: CGFloat = i == pressed ? 0.96 : 1
            pressScale[i] += (target - pressScale[i]) * k
        }

        switch mode {
        case .drag:
            break
        case .fling:
            theta += vel * dt
            let friction = 8 - 6.5 * min(max(CarouselUIView.momentum, 0), 1)
            vel *= exp(-friction * dt)
            if abs(vel) < 20 {
                vel = 0
                beginSnap(nearestSlot())
            }
        case .snap:
            let d = snapTarget - theta
            theta += d * (1 - exp(-dt * 10))
            if abs(d) < 0.05 {
                theta = snapTarget
                beginHold(2.0)
            }
        case .hold:
            if reduceMotion { return }
            if CACurrentMediaTime() >= holdUntil { mode = .drift }
        case .drift:
            vel += (dir * CarouselUIView.driftSpeed - vel) * (1 - exp(-dt * 2.5))
            theta += vel * dt
        }
        if theta > 36000 || theta < -36000 { theta = theta.truncatingRemainder(dividingBy: 360) }
    }

    private func focusOn(_ i: Int) {
        beginSnap(theta + wrap180(-CGFloat(i) * slot - theta))
        wake()
    }

    // MARK: frame build -> layers

    private func layoutFrame() {
        guard n > 0, artLayers.count == n, fgLayers.count == n, bounds.width > 1 else { return }
        let cols = CarouselUIView.cols
        let d = CarouselUIView.persp
        let dpx = d * unit
        let tr = CarouselUIView.tiltDeg * .pi / 180
        let ct = cos(tr)
        let st = sin(tr)
        let halfH = cardH / 2
        let rFg = ringR + CarouselUIView.parallax * CarouselUIView.cardW * 0.12
        let halfSlot = (slot * .pi / 180) * 0.5 * 0.98
        let introDone = introT >= CGFloat(n) * CarouselUIView.introStagger + CarouselUIView.introDur

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for i in 0..<n {
            let phi = (CGFloat(i) * slot + theta) * .pi / 180
            let cosP = cos(phi)
            cosOf[i] = cosP

            var a = 1 - CarouselUIView.depthFade * (1 - cosP) * 0.5
            let inner = min(max((-cosP + 0.1) / 0.4, 0), 1)
            a *= 1 - CarouselUIView.innerShade * inner

            var rise: CGFloat = 0
            if !introDone {
                let p = min(max((introT - CGFloat(i) * CarouselUIView.introStagger) / CarouselUIView.introDur, 0), 1)
                let e = 1 - (1 - p) * (1 - p) * (1 - p)
                a *= e
                rise = (1 - e) * riseUnits
            }
            alphaOf[i] = a

            let h = min(baseHalf * (1 + CarouselUIView.stretch * 0.25 * (1 - cosP)), halfSlot)
            let ps = pressScale[i]

            var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude

            for layerIdx in 0..<2 {
                let radius = layerIdx == 0 ? ringR : rFg
                for c in 0...cols {
                    let u = (CGFloat(c) / CGFloat(cols) * 2 - 1) * ps
                    let psi = phi + u * h
                    let x = radius * sin(psi)
                    let z = radius * cos(psi)
                    for r in 0..<2 {
                        let v: CGFloat = r == 0 ? -1 : 1
                        let y0 = v * ps * halfH + rise
                        let yy = y0 * ct - z * st
                        let zz = y0 * st + z * ct
                        let idx = c * 2 + r
                        px[idx] = x
                        py[idx] = yy
                        pz[idx] = zz
                        if layerIdx == 0 {
                            let s = d / max(d - zz, 1)
                            let sx = cx + x * s * unit
                            let sy = cy + yy * s * unit
                            if sx < minX { minX = sx }
                            if sx > maxX { maxX = sx }
                            if sy < minY { minY = sy }
                            if sy > maxY { maxY = sy }
                        }
                    }
                }
                let facets = layerIdx == 0 ? artLayers[i] : fgLayers[i]
                for c in 0..<cols {
                    placeFacet(facets[c], c: c, alpha: a, dpx: dpx)
                }
            }
            let b = i * 4
            bbox[b] = minX; bbox[b + 1] = minY; bbox[b + 2] = maxX; bbox[b + 3] = maxY
        }

        // back-to-front order
        for i in 0..<n { order[i] = i }
        for i in 1..<max(n, 1) {
            if i >= n { break }
            let v = order[i]
            var j = i - 1
            while j >= 0 && cosOf[order[j]] > cosOf[v] {
                order[j + 1] = order[j]
                j -= 1
            }
            order[j + 1] = v
        }
        for k in 0..<n {
            let i = order[k]
            let zArt = CGFloat(k) * 2
            for l in artLayers[i] { l.zPosition = zArt }
            for l in fgLayers[i] { l.zPosition = zArt + 1 }
        }

        CATransaction.commit()
    }

    private func placeFacet(_ layer: CALayer, c: Int, alpha: CGFloat, dpx: CGFloat) {
        let a = c * 2
        let b = (c + 1) * 2
        let dd = c * 2 + 1
        let ux = px[b] - px[a], uy = py[b] - py[a], uz = pz[b] - pz[a]
        let vx = px[dd] - px[a], vy = py[dd] - py[a], vz = pz[dd] - pz[a]
        let lu = sqrt(ux * ux + uy * uy + uz * uz)
        let lv = sqrt(vx * vx + vy * vy + vz * vz)
        if alpha <= 0.01 || lu < 0.0001 || lv < 0.0001 {
            layer.isHidden = true
            return
        }
        layer.isHidden = false
        let nux = ux / lu, nuy = uy / lu, nuz = uz / lu
        let nvx = vx / lv, nvy = vy / lv, nvz = vz / lv
        var nx = nuy * nvz - nuz * nvy
        var ny = nuz * nvx - nux * nvz
        var nz = nux * nvy - nuy * nvx
        let nl = max(sqrt(nx * nx + ny * ny + nz * nz), 0.0001)
        nx /= nl; ny /= nl; nz /= nl
        let ccx = (px[a] + (ux + vx) / 2) * unit
        let ccy = (py[a] + (uy + vy) / 2) * unit
        let ccz = (pz[a] + (uz + vz) / 2) * unit

        var t = CATransform3DIdentity
        t.m11 = nux; t.m12 = nuy; t.m13 = nuz; t.m14 = -nuz / dpx
        t.m21 = nvx; t.m22 = nvy; t.m23 = nvz; t.m24 = -nvz / dpx
        t.m31 = nx; t.m32 = ny; t.m33 = nz; t.m34 = -nz / dpx
        t.m41 = ccx; t.m42 = ccy; t.m43 = ccz; t.m44 = 1 - ccz / dpx

        layer.bounds = CGRect(x: 0, y: 0, width: lu * unit, height: lv * unit)
        layer.position = CGPoint(x: cx, y: cy)
        layer.transform = t
        layer.opacity = Float(alpha)
    }

    // MARK: touch

    private func hit(_ x: CGFloat, _ y: CGFloat) -> Int {
        if n == 0 { return -1 }
        var k = n - 1
        while k >= 0 {
            let i = order[k]
            if alphaOf[i] >= 0.08 {
                let b = i * 4
                if x >= bbox[b] && x <= bbox[b + 2] && y >= bbox[b + 1] && y <= bbox[b + 3] { return i }
            }
            k -= 1
        }
        return -1
    }

    private func release() {
        pressed = -1
        if abs(vel) > 40 && CarouselUIView.momentum > 0 {
            mode = .fling
        } else {
            beginSnap(nearestSlot())
        }
        wake()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard n > 0, let t = touches.first else { return }
        let p = t.location(in: self)
        downX = p.x; lastX = p.x; lastMoveT = t.timestamp
        dragging = false
        vel = 0
        pressed = hit(p.x, p.y)
        mode = .drag
        wake()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard n > 0, let t = touches.first else { return }
        let p = t.location(in: self)
        if !dragging && abs(p.x - downX) > slop {
            dragging = true
            pressed = -1
        }
        if dragging {
            let degPerPx = (180 / CGFloat.pi) / (ringR * unit)
            let dx = p.x - lastX
            let dtS = max(CGFloat(t.timestamp - lastMoveT), 0.001)
            theta += dx * degPerPx
            vel = vel * 0.6 + (dx * degPerPx / dtS) * 0.4
            lastMoveT = t.timestamp
            layoutFrame()
        }
        lastX = p.x
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard n > 0, let t = touches.first else { return }
        let p = t.location(in: self)
        if !dragging {
            let i = (pressed >= 0 && hit(p.x, p.y) == pressed) ? pressed : -1
            pressed = -1
            if i >= 0 {
                focusOn(i)
                onTileTap?(i)
            } else {
                release()
            }
        } else {
            if t.timestamp - lastMoveT > 0.08 { vel = 0 }
            release()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        dragging = false
        release()
    }
}

// MARK: - SwiftUI wrapper

struct HomeCarousel: UIViewRepresentable {
    let tiles: [CarouselTile]
    let active: Bool
    let introToken: Int
    let onTap: (Int) -> Void

    final class Coordinator {
        var lastKey = ""
        var lastToken = -1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> CarouselUIView {
        let v = CarouselUIView(frame: .zero)
        v.setItems(tiles)
        context.coordinator.lastKey = tiles.map { $0.title + "|" + $0.subtitle }.joined(separator: ";")
        context.coordinator.lastToken = introToken
        v.onTileTap = onTap
        v.active = active
        return v
    }

    func updateUIView(_ v: CarouselUIView, context: Context) {
        v.onTileTap = onTap
        let key = tiles.map { $0.title + "|" + $0.subtitle }.joined(separator: ";")
        if key != context.coordinator.lastKey {
            context.coordinator.lastKey = key
            v.setItems(tiles)
        }
        if introToken != context.coordinator.lastToken {
            context.coordinator.lastToken = introToken
            v.replayIntro()
        }
        v.active = active
    }
}
