import SwiftUI
import UIKit

// MARK: - small pond objects

final class KoiBit {
    var x: CGFloat, y: CGFloat, vx: CGFloat, vy: CGFloat, z: CGFloat, vz: CGFloat
    let kind: Int
    let color: UInt32
    let size: CGFloat
    let life: CGFloat
    var age: CGFloat = 0
    init(x: CGFloat, y: CGFloat, vx: CGFloat, vy: CGFloat, z: CGFloat, vz: CGFloat, kind: Int, color: UInt32, size: CGFloat, life: CGFloat) {
        self.x = x; self.y = y; self.vx = vx; self.vy = vy; self.z = z; self.vz = vz
        self.kind = kind; self.color = color; self.size = size; self.life = life
    }
}

final class KoiBare {
    let x: CGFloat, y: CGFloat, r: CGFloat
    let seed: Int
    var age: CGFloat = 0
    init(x: CGFloat, y: CGFloat, r: CGFloat, seed: Int) { self.x = x; self.y = y; self.r = r; self.seed = seed }
}

final class KoiRipple {
    let x: CGFloat, y: CGFloat, maxR: CGFloat, life: CGFloat
    var age: CGFloat = 0
    init(x: CGFloat, y: CGFloat, maxR: CGFloat, life: CGFloat) { self.x = x; self.y = y; self.maxR = maxR; self.life = life }
}

final class KoiLeaf {
    var x: CGFloat, y: CGFloat, rot: CGFloat
    let vr: CGFloat, size: CGFloat
    let color: UInt32
    let seed: CGFloat
    init(x: CGFloat, y: CGFloat, rot: CGFloat, vr: CGFloat, size: CGFloat, color: UInt32, seed: CGFloat) {
        self.x = x; self.y = y; self.rot = rot; self.vr = vr; self.size = size; self.color = color; self.seed = seed
    }
}

final class KoiPad {
    let nx: CGFloat, ny: CGFloat, nr: CGFloat, notch: CGFloat
    let flower: Bool
    let ph: CGFloat
    var cx: CGFloat = 0, cy: CGFloat = 0, r: CGFloat = 0
    var topColors: [UInt32] = []
    var path = CGMutablePath()
    var veins = CGMutablePath()
    var blobs: [CGFloat] = []
    init(nx: CGFloat, ny: CGFloat, nr: CGFloat, notch: CGFloat, flower: Bool, ph: CGFloat) {
        self.nx = nx; self.ny = ny; self.nr = nr; self.notch = notch; self.flower = flower; self.ph = ph
    }
}

private final class PondLinkProxy {
    weak var target: KoiPondUIView?
    @objc func tick(_ link: CADisplayLink) { target?.pondFrame(link) }
}

/// The view that draws the moving parts of the pond (koi, pads, ripples...). Its bounds are the flat "world";
/// its parent squashes it vertically to get the oblique camera.
final class PondDrawView: UIView {
    weak var owner: KoiPondUIView?
    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        owner?.drawWorld(c)
    }
}

// MARK: - the pond

final class KoiPondUIView: UIView {
    /// Oblique camera: the pond is simulated on a flat world taller than the screen and drawn with a vertical squash.
    static let YS: CGFloat = 0.80
    static let fishY: CGFloat = 0.93 / 0.80
    static let roll: CGFloat = 0.28
    /// Backing-store scale of the moving layer. Lower = faster, higher = crisper.
    static let renderScale: CGFloat = 1.5

    var onYinYang: (() -> Void)?
    var onUserTouch: (() -> Void)?
    var lowIcon = false
    var active = false { didSet { updateLink() } }

    private let specs: [KoiSpec]
    private let ambientKoi: Int

    // pond state
    var S: CGFloat = 1
    var t: CGFloat = 0
    var fishes: [KoiFish] = []
    var ripples: [KoiRipple] = []
    var pads: [KoiPad] = []
    var leaves: [KoiLeaf] = []
    var bits: [KoiBit] = []
    var bares: [KoiBare] = []
    let mossNoise = KoiNoise(seed: 77)
    let bareLife: CGFloat = 24

    /// The part of this view that is really on screen. (The view can be laid out taller than the window, which made the
    /// whole pond look stretched and cropped.) Everything in the pond is laid out inside this rectangle.
    var area: CGRect = .zero
    private func updateArea() {
        var a = bounds
        if let win = window {
            let r = bounds.intersection(convert(win.bounds, from: win))
            if !r.isNull, r.width > 20, r.height > 20 { a = r }
        }
        area = a
    }

    func dp(_ v: CGFloat) -> CGFloat { v * S }
    var worldW: CGFloat { area.width }
    var wh: CGFloat { area.height / KoiPondUIView.YS }

    // layers
    private let world = UIView()
    private let bedLayer = CALayer()
    private let causticA = CALayer()
    private let causticB = CALayer()
    private var causticGridA: CALayer?
    private var causticGridB: CALayer?
    private var causticImages: [CGImage] = []
    private var causticTileA: CGFloat = 0
    private var causticTileB: CGFloat = 0
    private var causticMA = 0
    private var causticMB = 0
    let drawView = PondDrawView()
    private let sheenLayer = CALayer()
    private let vignetteLayer = CALayer()
    private var tagLayers: [Int: CALayer] = [:]
    private var tagSizes: [Int: CGSize] = [:]

    // splash
    private let splash = UIView()
    private let splashGlow = CAGradientLayer()
    private let splashIconHolder = UIView()
    private let splashImage = UIImageView()
    private var splashStart: CFTimeInterval = 0
    private var fadeStart: CFTimeInterval = 0
    private var splashDone = false

    // bed
    private var bedGen = 0
    var bedReady = false
    private var builtSize: CGSize = .zero
    private var pendingBuild: DispatchWorkItem?

    // loop
    private var link: CADisplayLink?
    private let proxy = PondLinkProxy()
    private var lastTs: CFTimeInterval = 0

    // tags + taps
    private let tagShowSec: CFTimeInterval = 4.5
    private var tagsUntil: CFTimeInterval = 0
    private var lastEmptyTapAt: CFTimeInterval = 0
    private var lastEmptyX: CGFloat = 0
    private var lastEmptyY: CGFloat = 0
    private var downX: CGFloat = 0
    private var downY: CGFloat = 0
    private var downAt: CFTimeInterval = 0
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    let petalGradients: [CGGradient]
    let barePaintGradient: CGGradient?

    // MARK: init

    init(specs: [KoiSpec], ambientKoi: Int = 0) {
        self.specs = specs
        self.ambientKoi = ambientKoi
        let cs = CGColorSpaceCreateDeviceRGB()
        func grad(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> CGGradient {
            let cols = [UIColor(argb: a).cgColor, UIColor(argb: b).cgColor, UIColor(argb: c).cgColor] as CFArray
            return CGGradient(colorsSpace: cs, colors: cols, locations: [0, 0.55, 1])!
        }
        petalGradients = [
            grad(0xFFFFF4F7, 0xFFF8B8D0, 0xFFE96A9B),
            grad(0xFFFFF8FA, 0xFFFBC9DB, 0xFFF08CB1),
            grad(0xFFFFFFFF, 0xFFFDE3EC, 0xFFF6A9C6)
        ]
        let bc = [UIColor(argb: 0xC0141A16).cgColor, UIColor(argb: 0x80181F1A).cgColor, UIColor(argb: 0x00181F1A).cgColor] as CFArray
        barePaintGradient = CGGradient(colorsSpace: cs, colors: bc, locations: [0, 0.6, 1])
        super.init(frame: .zero)
        backgroundColor = UIColor(hex: 0x10201A)
        clipsToBounds = true
        isMultipleTouchEnabled = false
        isAccessibilityElement = false
        proxy.target = self

        world.backgroundColor = UIColor(hex: 0x1A2A1E)
        world.layer.anchorPoint = .zero
        world.layer.masksToBounds = true
        addSubview(world)
        bedLayer.contentsGravity = .resize
        world.layer.addSublayer(bedLayer)
        for c in [causticA, causticB] {
            c.anchorPoint = .zero
            c.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
            c.position = .zero
            world.layer.addSublayer(c)
        }
        drawView.owner = self
        drawView.isOpaque = false
        drawView.backgroundColor = .clear
        drawView.layer.drawsAsynchronously = true
        world.addSubview(drawView)

        sheenLayer.contentsGravity = .resize
        vignetteLayer.contentsGravity = .resize
        layer.addSublayer(sheenLayer)
        layer.addSublayer(vignetteLayer)

        splash.backgroundColor = .black
        splashGlow.type = .radial
        splashGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        splashGlow.endPoint = CGPoint(x: 1, y: 1)
        splash.layer.addSublayer(splashGlow)
        splashIconHolder.clipsToBounds = true
        splashImage.contentMode = .scaleAspectFill
        splashIconHolder.addSubview(splashImage)
        splash.addSubview(splashIconHolder)
        addSubview(splash)

        // caustic light tile never depends on the screen size, so it is made once in the background
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let imgs = KoiBed.makeCaustic(alphaScales: [80.0 / 255, 52.0 / 255])
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.causticImages = imgs
                self.buildCausticGrids()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { link?.invalidate() }

    // MARK: layout

    override func layoutSubviews() {
        super.layoutSubviews()
        updateArea()
        let w = area.width, h = area.height
        if w <= 0 || h <= 0 { return }
        // a tablet shows more pond, not a bigger one: the pond objects grow only part of the way with the screen
        S = min(max(1 + (min(w, h) / 390 - 1) * 0.6, 1), 1.8)
        let ws = wh
        world.layer.bounds = CGRect(x: 0, y: 0, width: w, height: ws)
        world.layer.position = area.origin
        world.layer.setAffineTransform(CGAffineTransform(scaleX: 1, y: KoiPondUIView.YS))
        drawView.frame = CGRect(x: 0, y: 0, width: w, height: ws)
        drawView.contentScaleFactor = KoiPondUIView.renderScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bedLayer.frame = CGRect(x: 0, y: 0, width: w, height: ws)
        sheenLayer.frame = area
        vignetteLayer.frame = area
        CATransaction.commit()
        splash.frame = area
        layoutSplash()

        if builtSize != area.size {
            let first = builtSize == .zero
            builtSize = area.size
            pendingBuild?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.rebuildWorld() }
            pendingBuild = item
            if first { rebuildWorld() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item) }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        drawView.contentScaleFactor = KoiPondUIView.renderScale
        updateLink()
    }

    private func rebuildWorld() {
        let w = area.width, h = area.height
        if w <= 0 || h <= 0 { return }
        bedGen += 1
        let gen = bedGen
        let scale = min(max(traitCollection.displayScale, 1), 1.5)
        let bw = max(2, min(1500, Int(w * scale * 0.55)))
        let bh = max(2, min(1500, Int(wh * scale * 0.55)))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let img = KoiBed.makeBed(w: bw, h: bh)
            DispatchQueue.main.async {
                guard let self = self, gen == self.bedGen else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.bedLayer.contents = img
                CATransaction.commit()
                self.bedReady = img != nil
            }
        }
        renderOverlays()
        buildPads()
        buildLeaves()
        var list: [KoiFish] = []
        for (i, s) in specs.enumerated() {
            list.append(KoiFish(pond: self, spec: s, seed: i + 1, pattern: s.pattern, scale: 1))
        }
        let ambientPatterns = [1, 3, 6, 5, 4, 0, 2]
        for k in 0..<ambientKoi {
            list.append(KoiFish(pond: self, spec: nil, seed: 100 + k, pattern: ambientPatterns[k % ambientPatterns.count], scale: 0.70 + 0.07 * CGFloat(k % 4)))
        }
        fishes = list
        ripples.removeAll()
        bits.removeAll()
        bares.removeAll()
        buildTags()
        buildCausticGrids()
        updateLink()
    }

    // MARK: static overlay images

    private func renderOverlays() {
        let w = area.width, h = area.height
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = false
        let r = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt)
        let cs = CGColorSpaceCreateDeviceRGB()
        let sheen = r.image { rc in
            let c = rc.cgContext
            let cols = [UIColor(argb: 0x22FFFFFF).cgColor, UIColor(argb: 0x00FFFFFF).cgColor, UIColor(argb: 0x30000000).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: cols, locations: [0, 0.5, 1]) {
                c.drawLinearGradient(g, start: .zero, end: CGPoint(x: w * 0.7, y: h),
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
        let vig = r.image { rc in
            let c = rc.cgContext
            let cols = [UIColor(argb: 0x00000000).cgColor, UIColor(argb: 0x00000000).cgColor, UIColor(argb: 0xAA000000).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: cols, locations: [0, 0.55, 1]) {
                let p = CGPoint(x: w / 2, y: h / 2)
                c.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: max(w, h) * 0.72,
                                     options: [.drawsAfterEndLocation])
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheenLayer.contents = sheen.cgImage
        vignetteLayer.contents = vig.cgImage
        CATransaction.commit()
    }

    // MARK: caustics (two drifting light nets, GPU tiled)

    private func buildCausticGrids() {
        guard causticImages.count == 2, area.width > 0 else { return }
        causticGridA?.removeFromSuperlayer()
        causticGridB?.removeFromSuperlayer()
        let diag = hypot(area.width, wh)
        let tileA = dp(230)
        let tileB = dp(170)
        causticTileA = tileA
        causticTileB = tileB
        causticMA = Int(ceil(2 * diag / tileA)) + 2
        causticMB = Int(ceil(2 * diag / tileB)) + 2
        causticGridA = makeGrid(image: causticImages[0], tile: tileA, count: causticMA, parent: causticA, angle: 8)
        causticGridB = makeGrid(image: causticImages[1], tile: tileB, count: causticMB, parent: causticB, angle: -24)
        updateCaustics()
    }

    private func makeGrid(image: CGImage, tile: CGFloat, count: Int, parent: CALayer, angle: CGFloat) -> CALayer {
        let tileLayer = CALayer()
        tileLayer.contents = image
        tileLayer.contentsGravity = .resize
        tileLayer.anchorPoint = .zero
        tileLayer.bounds = CGRect(x: 0, y: 0, width: tile, height: tile)
        tileLayer.position = .zero
        let row = CAReplicatorLayer()
        row.anchorPoint = .zero
        row.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        row.position = .zero
        row.instanceCount = count
        row.instanceTransform = CATransform3DMakeTranslation(tile, 0, 0)
        row.addSublayer(tileLayer)
        let col = CAReplicatorLayer()
        col.anchorPoint = .zero
        col.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        col.position = .zero
        col.instanceCount = count
        col.instanceTransform = CATransform3DMakeTranslation(0, tile, 0)
        col.addSublayer(row)
        parent.sublayers?.forEach { $0.removeFromSuperlayer() }
        parent.setAffineTransform(CGAffineTransform(rotationAngle: angle * .pi / 180))
        parent.addSublayer(col)
        return col
    }

    private func posMod(_ a: CGFloat, _ m: CGFloat) -> CGFloat {
        let r = a.truncatingRemainder(dividingBy: m)
        return r < 0 ? r + m : r
    }

    private func updateCaustics() {
        guard let ga = causticGridA, let gb = causticGridB else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A: scale, rotate 8 deg, then translate (t*16dp, sin(t*0.3)*24dp) in screen space
        do {
            let th = 8 * CGFloat.pi / 180
            let tx = t * dp(16), ty = sin(t * 0.3) * dp(24)
            let u = tx * cos(th) + ty * sin(th)
            let v = -tx * sin(th) + ty * cos(th)
            let m = CGFloat(causticMA / 2)
            ga.position = CGPoint(x: posMod(u, causticTileA) - m * causticTileA, y: posMod(v, causticTileA) - m * causticTileA)
        }
        do {
            let th = -24 * CGFloat.pi / 180
            let tx = -t * dp(11), ty = t * dp(7)
            let u = tx * cos(th) + ty * sin(th)
            let v = -tx * sin(th) + ty * cos(th)
            let m = CGFloat(causticMB / 2)
            gb.position = CGPoint(x: posMod(u, causticTileB) - m * causticTileB, y: posMod(v, causticTileB) - m * causticTileB)
        }
        CATransaction.commit()
    }

    // MARK: pads, leaves

    private func buildPads() {
        let w = area.width
        let h = wh
        let m = min(w, h * KoiPondUIView.YS)
        let xs: [CGFloat] = [0.07, 0.12, 0.33, 0.57, 0.84, 0.93, 0.74]
        let ys: [CGFloat] = [0.80, 0.26, 0.10, 0.88, 0.20, 0.66, 0.58]
        let rs: [CGFloat] = [0.105, 0.08, 0.088, 0.095, 0.085, 0.07, 0.075]
        var r = KoiRNG(seed: 99)
        func rr() -> CGFloat { CGFloat(r.next()) }
        let tops: [[UInt32]] = [
            [0xFFA6B856, 0xFF7B9B3A, 0xFF557B2A],
            [0xFF93B24A, 0xFF6A9136, 0xFF48702A],
            [0xFFB4B95C, 0xFF8A9E3F, 0xFF64813A]
        ]
        var list: [KoiPad] = []
        for i in 0..<xs.count {
            let notch = rr() * 360
            let ph = rr() * 6.28
            let p = KoiPad(nx: xs[i], ny: ys[i], nr: rs[i], notch: notch, flower: i == 0 || i == 4, ph: ph)
            p.cx = p.nx * w
            p.cy = p.ny * h
            p.r = p.nr * m
            p.topColors = tops[i % tops.count]
            buildPadShape(p, &r)
            list.append(p)
        }
        pads = list
    }

    private func buildPadShape(_ p: KoiPad, _ r: inout KoiRNG) {
        let rad = p.r
        let start = p.notch + 12
        let sweep: CGFloat = 336
        let path = CGMutablePath()
        let veins = CGMutablePath()
        path.move(to: .zero)
        let steps = 72
        for k in 0...steps {
            let deg = start + sweep * CGFloat(k) / CGFloat(steps)
            let a = deg * .pi / 180
            let wob = 1 + 0.022 * sin(deg * 0.21 + p.ph) + 0.012 * sin(deg * 0.63 + p.ph * 2)
            path.addLine(to: CGPoint(x: cos(a) * rad * wob, y: sin(a) * rad * wob))
        }
        path.closeSubpath()
        for k in 0..<14 {
            let deg = start + sweep * (CGFloat(k) + 0.5) / 14
            let a = deg * .pi / 180
            veins.move(to: CGPoint(x: cos(a) * rad * 0.06, y: sin(a) * rad * 0.06))
            veins.addLine(to: CGPoint(x: cos(a) * rad * 0.93, y: sin(a) * rad * 0.93))
            for s in [CGFloat(-1), CGFloat(1)] {
                let a2 = a + s * 0.13
                veins.move(to: CGPoint(x: cos(a) * rad * 0.50, y: sin(a) * rad * 0.50))
                veins.addLine(to: CGPoint(x: cos(a2) * rad * 0.92, y: sin(a2) * rad * 0.92))
            }
        }
        let nb = 9
        var blobs = [CGFloat](repeating: 0, count: nb * 4)
        for k in 0..<nb {
            let a = CGFloat(r.next()) * 2 * .pi
            let dist = rad * 0.75 * sqrt(CGFloat(r.next()))
            blobs[k * 4] = cos(a) * dist
            blobs[k * 4 + 1] = sin(a) * dist
            blobs[k * 4 + 2] = rad * (0.10 + 0.20 * CGFloat(r.next()))
            blobs[k * 4 + 3] = r.next() < 0.5 ? 1 : 0
        }
        p.path = path
        p.veins = veins
        p.blobs = blobs
    }

    private func buildLeaves() {
        var r = KoiRNG(seed: 5)
        func rr() -> CGFloat { CGFloat(r.next()) }
        let cols: [UInt32] = [0xFFD9401A, 0xFFEB6A1D, 0xFFB5301A, 0xFFE8892A]
        var list: [KoiLeaf] = []
        let w = area.width, h = wh
        for _ in 0..<11 {
            let x = rr() * w, y = rr() * h, rot = rr() * 360, vr = (rr() - 0.5) * 14
            let size = dp(4.5 + rr() * 4)
            let col = cols[Int(rr() * CGFloat(cols.count)) % cols.count]
            let seed = rr() * 6.28
            list.append(KoiLeaf(x: x, y: y, rot: rot, vr: vr, size: size, color: col, seed: seed))
        }
        leaves = list
    }

    // MARK: tags (page icons that appear on a double tap)

    private func buildTags() {
        for (_, l) in tagLayers { l.removeFromSuperlayer() }
        tagLayers = [:]
        tagSizes = [:]
        for (i, f) in fishes.enumerated() {
            guard let spec = f.spec else { continue }
            let ph = dp(36)
            let pw = ph
            let fmt = UIGraphicsImageRendererFormat()
            fmt.opaque = false
            let r = UIGraphicsImageRenderer(size: CGSize(width: pw, height: ph), format: fmt)
            let img = r.image { rc in
                let c = rc.cgContext
                let rect = CGRect(x: 0.5, y: 0.5, width: pw - 1, height: ph - 1)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: ph / 2).cgPath
                c.addPath(path)
                c.setFillColor(UIColor(argb: 0xB8081410).cgColor)
                c.fillPath()
                c.addPath(path)
                c.setStrokeColor(UIColor(argb: 0x55FFFFFF).cgColor)
                c.setLineWidth(dp(1))
                c.strokePath()
                if let ic = spec.icon {
                    let ih = dp(20)
                    ic.draw(in: c, rect: CGRect(x: (pw - ih) / 2, y: (ph - ih) / 2, width: ih, height: ih), color: PU.uiBlueLight)
                }
            }
            let l = CALayer()
            l.contents = img.cgImage
            l.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
            l.isHidden = true
            layer.addSublayer(l)
            tagLayers[i] = l
            tagSizes[i] = CGSize(width: pw, height: ph)
        }
    }

    /// 0 = hidden .. 1 = fully shown: fades in quickly, fades out over the last 600 ms.
    func tagAlpha() -> CGFloat {
        let left = tagsUntil - CACurrentMediaTime()
        return left <= 0 ? 0 : min(1, CGFloat(left / 0.6))
    }

    private func updateTags() {
        let ta = tagAlpha()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, f) in fishes.enumerated() {
            guard let l = tagLayers[i], let sz = tagSizes[i] else { continue }
            if ta <= 0 { l.isHidden = true; continue }
            let pw = sz.width, ph = sz.height
            var cx = f.sx[0]
            var cy = f.sy[0] * KoiPondUIView.YS - dp(32) - f.bodyW * KoiPondUIView.YS + sin(t * 2 + CGFloat(f.seed)) * dp(2)
            cx = min(max(cx, pw / 2 + dp(6)), max(pw / 2 + dp(7), area.width - pw / 2 - dp(6)))
            cy = min(max(cy, ph / 2 + dp(6)), max(ph / 2 + dp(7), area.height - ph / 2 - dp(6)))
            f.tag = CGRect(x: cx - pw / 2, y: cy - ph / 2, width: pw, height: ph)
            let s = (1 + f.tap * 0.12) * (0.85 + 0.15 * ta)
            l.isHidden = false
            l.position = CGPoint(x: cx, y: cy)
            l.transform = CATransform3DMakeScale(s, s, 1)
            l.opacity = Float(ta)
        }
        CATransaction.commit()
    }

    // MARK: splash

    private func layoutSplash() {
        let size = dp(96)
        splashIconHolder.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        splashIconHolder.center = CGPoint(x: area.midX, y: area.midY)
        splashIconHolder.layer.cornerRadius = dp(22)
        splashImage.frame = splashIconHolder.bounds
        splashImage.transform = CGAffineTransform(scaleX: 1.5, y: 1.5)
        if splashImage.image == nil {
            let name = lowIcon ? "icon_s2" : "icon_s1"
            if let path = Bundle.main.path(forResource: name, ofType: "png") {
                splashImage.image = UIImage(contentsOfFile: path)
            }
        }
    }

    private func updateSplash(_ now: CFTimeInterval) {
        if splashDone { return }
        if splashStart == 0 {
            if bedReady { finishSplash(); return }
            splashStart = now
        }
        if fadeStart == 0 && bedReady && now - splashStart >= 0.6 { fadeStart = now }
        let a: CGFloat = fadeStart == 0 ? 1 : 1 - CGFloat((now - fadeStart) / 0.45)
        if a <= 0 { finishSplash(); return }
        splash.alpha = a
        let size = dp(96)
        let pulse = 0.5 + 0.5 * sin(CGFloat(now - splashStart) * 3.2)
        let gr = size * (0.85 + 0.25 * pulse)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        splashGlow.frame = CGRect(x: area.midX - gr, y: area.midY - gr, width: gr * 2, height: gr * 2)
        splashGlow.colors = [UIColor(red: 0x3A / 255.0, green: 0x8B / 255.0, blue: 1, alpha: 70.0 / 255 * (0.5 + 0.5 * pulse)).cgColor,
                             UIColor(red: 0, green: 0, blue: 0, alpha: 0).cgColor]
        CATransaction.commit()
        let s = 1 + 0.04 * pulse
        splashIconHolder.transform = CGAffineTransform(scaleX: s, y: s)
    }

    private func finishSplash() {
        splashDone = true
        splash.isHidden = true
    }

    // MARK: loop

    private func updateLink() {
        let want = active && window != nil && area.width > 0
        if want {
            if link == nil {
                let l = CADisplayLink(target: proxy, selector: #selector(PondLinkProxy.tick(_:)))
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
                l.add(to: .main, forMode: .common)
                link = l
                lastTs = 0
            }
        } else {
            link?.invalidate()
            link = nil
            lastTs = 0
        }
    }

    fileprivate func pondFrame(_ l: CADisplayLink) {
        let ts = l.timestamp
        let dt: CGFloat = lastTs == 0 ? 0 : CGFloat(min(max(ts - lastTs, 0), 0.05))
        lastTs = ts
        step(dt)
        updateCaustics()
        updateTags()
        updateSplash(CACurrentMediaTime())
        drawView.setNeedsDisplay()
    }

    private func step(_ dt: CGFloat) {
        t += dt
        for f in fishes { f.update(dt) }
        updateBits(dt)
        for r in ripples { r.age += dt }
        ripples.removeAll { $0.age >= $0.life }
        let w = area.width, h = wh
        for l in leaves {
            l.x += (dp(7) + sin(t * 0.23 + l.seed) * dp(5)) * dt
            l.y += (dp(2) + cos(t * 0.31 + l.seed * 1.7) * dp(5)) * dt
            l.rot += l.vr * dt
            if l.x > w + dp(20) { l.x = -dp(20) }
            if l.y > h + dp(20) { l.y = -dp(20) }
            if l.y < -dp(30) { l.y = h + dp(20) }
        }
    }

    // MARK: moss / bites

    private func smoothstep(_ e0: CGFloat, _ e1: CGFloat, _ x: CGFloat) -> CGFloat {
        let k = min(max((x - e0) / (e1 - e0), 0), 1)
        return k * k * (3 - 2 * k)
    }

    /// How mossy the bed is at a point (0..1); the same formula that painted the moss.
    func mossAt(_ fx: CGFloat, _ fy: CGFloat) -> CGFloat {
        let big = mossNoise.fbm(fx * 4.2, fy * 2.6, 4)
        let bias = 0.16 * (1 - min(1, abs(fx - 0.35) * 1.6))
        return smoothstep(0.50, 0.66, big + bias)
    }

    private func rf(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * CGFloat.random(in: 0..<1) }

    /// One bite at (x, y); (dx, dy) is the direction the koi is facing.
    func nibble(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat, moss: Bool, pebble: Bool) {
        let siltCol: UInt32 = moss ? 0xFF6F8A4A : 0xFFA8A290
        if bits.count < 240 {
            for _ in 0..<3 {
                bits.append(KoiBit(x: x + dp(rf(-3, 3)), y: y + dp(rf(-3, 3)),
                                   vx: dx * dp(10) + dp(rf(-8, 8)), vy: dy * dp(10) + dp(rf(-8, 8)),
                                   z: 0, vz: 0, kind: 2, color: siltCol, size: dp(rf(4, 7)), life: rf(0.9, 1.5)))
            }
            if moss {
                let greens: [UInt32] = [0xFF86B83C, 0xFF5E9A2C, 0xFF3E7A22]
                for _ in 0..<7 {
                    bits.append(KoiBit(x: x + dp(rf(-4, 4)), y: y + dp(rf(-4, 4)),
                                       vx: dp(rf(-16, 16)), vy: dp(rf(-16, 16)),
                                       z: dp(1), vz: dp(rf(10, 26)), kind: 1,
                                       color: greens[Int.random(in: 0..<greens.count)],
                                       size: dp(rf(1.3, 2.8)), life: rf(1.2, 2.2)))
                }
            }
            if pebble {
                let stones: [UInt32] = [0xFFB9BCB0, 0xFF9CA59B, 0xFFC9B58B, 0xFF808D89, 0xFFAD9468]
                bits.append(KoiBit(x: x, y: y, vx: dx * dp(34) + dp(rf(-18, 18)), vy: dy * dp(34) + dp(rf(-18, 18)),
                                   z: dp(2), vz: dp(rf(70, 120)), kind: 0,
                                   color: stones[Int.random(in: 0..<stones.count)],
                                   size: dp(rf(2.5, 4.2)), life: rf(3.5, 5.5)))
            }
            if rf(0, 1) < 0.6 {
                bits.append(KoiBit(x: x, y: y, vx: 0, vy: 0, z: 0, vz: dp(rf(14, 24)), kind: 3,
                                   color: 0xFFFFFFFF, size: dp(rf(1.2, 2.2)), life: rf(0.8, 1.4)))
            }
        }
        if moss && !bares.contains(where: { hypot($0.x - x, $0.y - y) < dp(9) }) {
            if bares.count > 40 { bares.removeFirst() }
            bares.append(KoiBare(x: x + dx * dp(2), y: y + dy * dp(2), r: dp(rf(8, 13)), seed: Int.random(in: 0..<1000)))
        }
    }

    private func updateBits(_ dt: CGFloat) {
        for b in bits {
            b.age += dt
            if b.age >= b.life { continue }
            switch b.kind {
            case 0:
                b.x += b.vx * dt; b.y += b.vy * dt
                b.z += b.vz * dt; b.vz -= dp(260) * dt
                if b.z <= 0 {
                    b.z = 0; b.vz = -b.vz * 0.35
                    if abs(b.vz) < dp(14) { b.vz = 0 }
                    b.vx *= 0.5; b.vy *= 0.5
                }
            case 1:
                b.x += (b.vx + sin(t * 1.7 + b.age * 3 + b.size) * dp(5)) * dt
                b.y += b.vy * dt
                b.z += b.vz * dt
                b.vz *= 1 - min(1, dt * 0.6)
                b.vx *= 1 - min(1, dt * 0.8); b.vy *= 1 - min(1, dt * 0.8)
            case 2:
                b.x += b.vx * dt; b.y += b.vy * dt
                b.vx *= 1 - min(1, dt * 1.2); b.vy *= 1 - min(1, dt * 1.2)
            default:
                b.x += sin(b.age * 5 + b.size) * dp(4) * dt
                b.z += b.vz * dt
            }
        }
        bits.removeAll { $0.age >= $0.life }
        for b in bares { b.age += dt }
        bares.removeAll { $0.age >= bareLife }
    }

    // MARK: yin-yang hidden under the first pad

    func yinCenter() -> CGPoint? {
        guard let p = pads.first else { return nil }
        let k = depthAt(p.cy)
        let a: CGFloat = 0.55
        return CGPoint(x: p.cx + bobX(p) + cos(a) * p.r * 0.92 * k, y: p.cy + bobY(p) + sin(a) * p.r * 0.92 * k)
    }

    /// Gentle depth cue: things lower on the screen are nearer, so a little bigger (0.86 at the top .. 1.14 at the bottom).
    func depthAt(_ y: CGFloat) -> CGFloat { 0.86 + 0.28 * min(max(y / max(1, wh), 0), 1) }
    func bobX(_ p: KoiPad) -> CGFloat { sin(t * 0.5 + p.ph) * dp(2.2) }
    func bobY(_ p: KoiPad) -> CGFloat { cos(t * 0.43 + p.ph) * dp(2.2) }

    // MARK: touch

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onUserTouch?()
        guard let tch = touches.first else { return }
        let p = tch.location(in: self)
        downX = p.x; downY = p.y; downAt = CACurrentMediaTime()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let tch = touches.first else { return }
        let p = tch.location(in: self)
        if hypot(p.x - downX, p.y - downY) < dp(14) && CACurrentMediaTime() - downAt < 0.6 {
            tapAt(p.x, p.y)
        }
    }

    private func tapAt(_ rx: CGFloat, _ ry: CGFloat) {
        let x = rx
        let y = ry / KoiPondUIView.YS
        let now = CACurrentMediaTime()
        if onYinYang != nil, let yc = yinCenter(), hypot(x - yc.x, y - yc.y) < dp(30) {
            haptic.impactOccurred()
            ripples.append(KoiRipple(x: yc.x, y: yc.y, maxR: dp(70), life: 1.0))
            onYinYang?()
            return
        }
        let f = fishes.first(where: { $0.hit(x, y, rx, ry) })
        if f == nil {
            if now - lastEmptyTapAt < 0.35 && hypot(rx - lastEmptyX, ry - lastEmptyY) < dp(48) {
                tagsUntil = now + tagShowSec
                lastEmptyTapAt = 0
                haptic.impactOccurred()
            } else {
                lastEmptyTapAt = now; lastEmptyX = rx; lastEmptyY = ry
            }
        }
        if let f = f, let spec = f.spec {
            f.tap = 1
            ripples.append(KoiRipple(x: f.sx[0], y: f.sy[0], maxR: f.len * 0.7, life: 1.1))
            haptic.impactOccurred()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { spec.onTap() }
            return
        }
        ripples.append(KoiRipple(x: x, y: y, maxR: dp(90), life: 1.4))
        for fi in fishes {
            let dx = fi.xs[0] - x, dy = fi.ys[0] - y
            if hypot(dx, dy) < fi.len * 2.2 {
                fi.flee = 1.3
                fi.stopGraze()
                let m = fi.len
                fi.tx = min(max(fi.xs[0] + dx * 4, m * 0.5), max(m * 0.5 + 1, worldW - m * 0.5))
                fi.ty = min(max(fi.ys[0] + dy * 4, m * 0.5), max(m * 0.5 + 1, wh - m * 0.5))
                fi.retarget = 3
            }
        }
    }
}

// MARK: - SwiftUI wrapper

struct KoiPondRepresentable: UIViewRepresentable {
    let specs: [KoiSpec]
    let active: Bool
    let lowIcon: Bool
    let onYinYang: () -> Void
    let onUserTouch: () -> Void

    func makeUIView(context: Context) -> KoiPondUIView {
        let v = KoiPondUIView(specs: specs, ambientKoi: 0)
        v.lowIcon = lowIcon
        v.onYinYang = onYinYang
        v.onUserTouch = onUserTouch
        v.active = active
        return v
    }

    func updateUIView(_ v: KoiPondUIView, context: Context) {
        v.onYinYang = onYinYang
        v.onUserTouch = onUserTouch
        v.active = active
    }
}
