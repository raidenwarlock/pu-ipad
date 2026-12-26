import SwiftUI
import UIKit

// Depth model: tiles live on a loop of length FAR. The camera flies along it; a tile that passes the camera is put
// back at the far end with the next song, so the field never ends and every song comes round.
private let FAR: CGFloat = 1000
private let FOCAL: CGFloat = 300
private let NEAR: CGFloat = -150
private let DRIFT: CGFloat = 42
private let ART_PX = 256
private let WRAP_X: CGFloat = 5.0
private let WRAP_Y: CGFloat = 4.5

private func wrapRel(_ v: CGFloat, _ half: CGFloat) -> CGFloat {
    let p = half * 2
    var r = (v + half).truncatingRemainder(dividingBy: p)
    if r < 0 { r += p }
    return r - half
}
private func frand() -> CGFloat { CGFloat.random(in: 0..<1) }

struct GallerySong { let id: Int64; let title: String }

private final class GTile {
    let aspect: CGFloat
    var placed = false
    var wx: CGFloat = 0, wy: CGFloat = 0, z: CGFloat = 0
    var prevD: CGFloat = 0, d: CGFloat = 0, alpha: CGFloat = 0
    var idx = 0
    var hue: CGFloat = 0
    var image: UIImage?
    var lines: [String] = []
    var secret = false
    var coverIdx = -1
    var rect = CGRect.zero
    init(aspect: CGFloat) { self.aspect = aspect }
}

/// The field itself: positions, camera and recycling. Port of the Android `Gallery` class.
private final class GalleryField {
    let count: Int
    var songs: () -> [GallerySong]
    var loadArt: (GTile, GallerySong) -> Void = { _, _ in }
    var loadSecret: (GTile) -> Void = { _ in }
    var onSel: (Int?) -> Void = { _ in }

    private let slots: Int
    private let aspects: [CGFloat] = [0.72, 0.86, 1, 1.18, 1.38, 1.6]
    fileprivate var tiles: [GTile] = []
    private var songDeck: [Int]
    private var deckCursor = 0
    private var lastAssigned = -1
    fileprivate var order: [GTile] = []

    var w: CGFloat = 1, h: CGFloat = 1
    var camZ: CGFloat = 0, vz: CGFloat = 0
    var camX: CGFloat = 0, camY: CGFloat = 0
    var ar: CGFloat = 0.5
    var vx: CGFloat = 0, vy: CGFloat = 0
    var dragging = false
    var time: CGFloat = 0

    var sel: GTile? { didSet { if oldValue !== sel { onSel(sel?.idx) } } }
    var secretUnlocked = false
    var touching = false
    private var secretTile: GTile?

    let base: CGFloat = 135
    let pad: CGFloat = 10
    let refText: CGFloat = 15

    init(count: Int, density: Int, songs: @escaping () -> [GallerySong]) {
        self.count = count
        self.songs = songs
        slots = min(max(count, 8), min(max(density, 8), 36))
        songDeck = Array(0..<max(count, 1))
        tiles = (0..<slots).map { _ in GTile(aspect: [0.72, 0.86, 1, 1.18, 1.38, 1.6].randomElement()!) }
        order = tiles
    }

    /// Call once the callbacks are set.
    func start() {
        shuffleDeck()
        for (i, t) in tiles.enumerated() {
            t.z = (CGFloat(i) + frand() * 0.6) * FAR / CGFloat(slots)
            assign(t, nextSongIndex())
            t.prevD = t.z.truncatingRemainder(dividingBy: FAR)
        }
        step(0)
    }

    func resetSecret() {
        secretUnlocked = false
        if let t = secretTile { assign(t, nextSongIndex()) }
    }

    private func makeSecret(_ t: GTile) {
        if sel === t { sel = nil }
        t.idx = -1; t.secret = true; secretTile = t
        place(t)
        t.image = nil; t.coverIdx = -1
        t.hue = frand() * 360
        t.lines = wrap("7 deadly sins", base * sqrt(t.aspect) - 2 * pad)
        loadSecret(t)
    }

    /// Picks a bundled cover so the same picture shows on more than one tile: a cover on screen once gets a partner first.
    func pickPresetCover(_ t: GTile) -> Int {
        let n = InfinityCovers.count
        var use = [Int](repeating: 0, count: n)
        for o in tiles where o !== t && (0..<n).contains(o.coverIdx) { use[o.coverIdx] += 1 }
        var pool = (0..<n).filter { use[$0] == 1 }
        if pool.isEmpty { pool = (0..<n).filter { use[$0] == 0 } }
        if pool.isEmpty { let m = use.min() ?? 0; pool = (0..<n).filter { use[$0] == m } }
        let pick = pool.randomElement() ?? 0
        t.coverIdx = pick
        return pick
    }

    private func shuffleDeck() {
        songDeck.shuffle()
        if songDeck.count > 1 && songDeck[0] == lastAssigned {
            let j = 1 + Int.random(in: 0..<(songDeck.count - 1))
            songDeck.swapAt(0, j)
        }
        deckCursor = 0
    }

    private func nextSongIndex() -> Int {
        if deckCursor >= songDeck.count { shuffleDeck() }
        let v = songDeck[deckCursor]; deckCursor += 1
        lastAssigned = v
        return v
    }

    private func projectionFor(_ t: GTile) -> CGFloat {
        var depth = (t.z - camZ).truncatingRemainder(dividingBy: FAR)
        if depth < 0 { depth += FAR }
        depth += NEAR
        return max(FOCAL / (FOCAL + depth), 0.18)
    }

    /// Scatters tiles across the projected viewport, keeping a small cluster in the centre.
    private func place(_ t: GTile) {
        var centreCount = 0
        for o in tiles where o !== t && o.placed {
            let sc = projectionFor(o)
            let sx = wrapRel(o.wx - camX, WRAP_X) * sc
            let sy = wrapRel(o.wy - camY, WRAP_Y) * sc
            if abs(sx) <= 0.62 && abs(sy) <= 0.62 { centreCount += 1 }
        }
        let centreTarget = max(3, Int(CGFloat(slots) * 0.2))
        let needsCentre = centreCount < centreTarget
        let projection = projectionFor(t)
        var bx: CGFloat = 0, by: CGFloat = 0, best: CGFloat = -1
        func sign() -> CGFloat { Bool.random() ? 1 : -1 }
        for _ in 0..<96 {
            var sx: CGFloat, sy: CGFloat
            if needsCentre {
                sx = (frand() * 2 - 1) * 0.58
                sy = (frand() * 2 - 1) * 0.58
            } else {
                switch Int.random(in: 0..<100) {
                case 0...24:
                    sx = sign() * (0.72 + frand() * 0.48)
                    sy = sign() * (0.68 + frand() * 0.48)
                case 25...44:
                    if Bool.random() {
                        sx = sign() * (0.82 + frand() * 0.38)
                        sy = (frand() * 2 - 1) * 1.15
                    } else {
                        sx = (frand() * 2 - 1) * 1.25
                        sy = sign() * (0.82 + frand() * 0.38)
                    }
                default:
                    sx = (frand() * 2 - 1) * 1.25
                    sy = (frand() * 2 - 1) * 1.18
                }
            }
            let rx = min(max(sx / projection, -WRAP_X * 0.94), WRAP_X * 0.94)
            let ry = min(max(sy / projection, -WRAP_Y * 0.94), WRAP_Y * 0.94)
            let x = wrapRel(camX + rx, WRAP_X)
            let y = wrapRel(camY + ry, WRAP_Y)
            var nearest = CGFloat.greatestFiniteMagnitude
            for o in tiles where o !== t && o.placed {
                let dx = wrapRel(x - o.wx, WRAP_X) * ar
                let dy = wrapRel(y - o.wy, WRAP_Y)
                nearest = min(nearest, dx * dx + dy * dy)
            }
            if nearest > best { best = nearest; bx = x; by = y }
        }
        t.wx = bx; t.wy = by; t.placed = true
    }

    private func assign(_ t: GTile, _ idx: Int, doPlace: Bool = true) {
        if sel === t { sel = nil }
        t.secret = false; t.coverIdx = -1
        if secretTile === t { secretTile = nil }
        t.idx = idx
        if doPlace { place(t) }
        t.image = nil
        guard let s = songs()[safe: idx] else { return }
        t.hue = CGFloat(s.id % 360)
        t.lines = wrap(s.title, base * sqrt(t.aspect) - 2 * pad)
        loadArt(t, s)
    }

    private func textWidth(_ s: String) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: refText, weight: .bold)]).width
    }

    /// How many characters of s fit in maxW.
    private func fit(_ s: String, _ maxW: CGFloat) -> Int {
        var lo = 0, hi = s.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if textWidth(String(s.prefix(mid))) <= maxW { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Title split into at most 2 lines.
    private func wrap(_ str: String, _ maxW: CGFloat) -> [String] {
        var out: [String] = []
        var rest = str.trimmingCharacters(in: .whitespaces)
        for li in 0..<2 {
            if rest.isEmpty { break }
            let n = fit(rest, maxW)
            if n >= rest.count { out.append(rest); rest = ""; break }
            if li == 1 {
                let m = max(fit(rest, maxW - textWidth("…")), 1)
                out.append(String(rest.prefix(m)).trimmingCharacters(in: .whitespaces) + "…"); rest = ""; break
            }
            let head = String(rest.prefix(n))
            var cut = n
            if let sp = head.lastIndex(of: " ") {
                let spIdx = head.distance(from: head.startIndex, to: sp)
                if spIdx > n / 3 { cut = spIdx }
            }
            cut = max(cut, 1)
            out.append(String(rest.prefix(cut)).trimmingCharacters(in: .whitespaces))
            rest = String(rest.dropFirst(cut)).trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    // MARK: gestures -> camera

    func pan(_ dx: CGFloat, _ dy: CGFloat) {
        let ux = -dx / (w * 0.5), uy = -dy / (h * 0.5)
        camX += ux; camY += uy
        vx = min(max(vx * 0.6 + ux * 60 * 0.4, -6), 6)
        vy = min(max(vy * 0.6 + uy * 60 * 0.4, -6), 6)
    }

    func zoom(_ z: CGFloat) {
        if z <= 0 { return }
        let dz = log(z) * FAR * 0.8
        camZ += dz
        vz = min(max(vz * 0.6 + dz * 60 * 0.4, -900), 900)
    }

    func swipeZoom(_ dy: CGFloat) {
        navTile = nil
        let dz = -dy / h * FAR * 0.9
        camZ += dz
        vz = min(max(vz * 0.6 + dz * 60 * 0.4, -900), 900)
    }

    // search navigation: glide the camera to a song's tile, centre it, leave it highlighted
    private var navTile: GTile?
    private var navIdx = -1
    private var navT: CGFloat = 0, navDur: CGFloat = 1
    private var navDx: CGFloat = 0, navDy: CGFloat = 0, navDz: CGFloat = 0
    private var navEase: CGFloat = 0
    private func ease(_ t: CGFloat) -> CGFloat { let u = 1 - t; return 1 - u * u * u }

    func focusSong(_ songId: Int64) {
        let list = songs()
        guard let idx = list.firstIndex(where: { $0.id == songId }) else { return }
        sel = nil
        vx = 0; vy = 0; vz = 0
        var t = tiles.first { $0.placed && $0.idx == idx }
        var dRel: CGFloat = 0
        if let t {
            dRel = (t.z - camZ).truncatingRemainder(dividingBy: FAR)
            if dRel < 0 { dRel += FAR }
        }
        if t == nil || dRel < 100 || dRel > 700 {
            let victim = t ?? tiles.filter { $0 !== sel }.min { $0.alpha < $1.alpha } ?? tiles[0]
            if victim.idx != idx || t == nil { assign(victim, idx, doPlace: false) }
            t = victim
            victim.z = (camZ + 520).truncatingRemainder(dividingBy: FAR)
            let sx: CGFloat = Bool.random() ? 1 : -1, sy: CGFloat = Bool.random() ? 1 : -1
            victim.wx = wrapRel(camX + sx * (0.5 + frand() * 0.5), WRAP_X)
            victim.wy = wrapRel(camY + sy * (0.3 + frand() * 0.4), WRAP_Y)
            victim.placed = true
            victim.prevD = 520
            victim.d = 520 + NEAR
            dRel = 520
        }
        guard let tile = t else { return }
        navTile = tile; navIdx = idx
        navDx = wrapRel(tile.wx - camX, WRAP_X)
        navDy = wrapRel(tile.wy - camY, WRAP_Y)
        navDz = dRel - (-NEAR)
        navT = 0; navEase = 0
        navDur = min(max(0.8 + abs(navDz) / 700, 0.8), 1.5)
    }

    func step(_ dt: CGFloat) {
        time += dt
        if dragging { navTile = nil }
        if let nt = navTile {
            navT = min(navT + dt / navDur, 1)
            let e = ease(navT)
            let de = e - navEase
            navEase = e
            camX += navDx * de; camY += navDy * de; camZ += navDz * de
            vx = 0; vy = 0; vz = 0
            if navT >= 1 {
                navTile = nil
                if nt.idx == navIdx { sel = nt }
            }
        } else if !dragging {
            camZ += ((sel == nil ? DRIFT : 0) + vz) * dt
            vz *= exp(-2.5 * dt)
            if vz > -1 && vz < 1 { vz = 0 }
            camX += vx * dt; camY += vy * dt
            let k = exp(-3 * dt)
            vx *= k; vy *= k
            if abs(vx) < 0.01 { vx = 0 }
            if abs(vy) < 0.01 { vy = 0 }
        }
        camX = wrapRel(camX, WRAP_X); camY = wrapRel(camY, WRAP_Y)
        while camZ >= FAR { camZ -= FAR }
        while camZ < 0 { camZ += FAR }
        for t in tiles {
            var d = (t.z - camZ).truncatingRemainder(dividingBy: FAR)
            if d < 0 { d += FAR }
            if d - t.prevD > FAR * 0.5 || t.prevD - d > FAR * 0.5 {
                if secretUnlocked && secretTile == nil && Int.random(in: 0..<14) == 0 { makeSecret(t) }
                else { assign(t, nextSongIndex()) }
            }
            t.prevD = d
            t.d = d + NEAR
        }
    }

    func project() {
        ar = w / h
        let cx = w / 2, cy = h / 2
        let swayX = sin(time * 0.35) * w * 0.06
        let swayY = cos(time * 0.27) * h * 0.04
        let span = FAR + NEAR
        for t in tiles {
            let s = FOCAL / (FOCAL + t.d)
            let tw = base * sqrt(t.aspect) * s
            let th = base / sqrt(t.aspect) * s
            let rx = wrapRel(t.wx - camX, WRAP_X)
            let ry = wrapRel(t.wy - camY, WRAP_Y)
            let x = cx + (rx * w * 0.5 - swayX) * s
            let y = cy + (ry * h * 0.5 - swayY) * s
            t.rect = CGRect(x: x - tw / 2, y: y - th / 2, width: tw, height: th)
            let fadeIn = min(max((t.d - NEAR) / 100, 0), 1)
            let fadeOut = min(max((span - t.d) / 300, 0), 1)
            let shade = 1 - 0.8 * min(max(t.d / span, 0), 1)
            let edge = min(min(max((WRAP_X - abs(rx)) / 0.25, 0), 1), min(max((WRAP_Y - abs(ry)) / 0.25, 0), 1))
            t.alpha = min(fadeIn, fadeOut) * shade * edge
        }
        order.sort { $0.d > $1.d }
    }

    func hit(_ p: CGPoint) -> GTile? {
        if let s = sel, s.rect.contains(p) { return s }
        for t in order.reversed() where t.alpha > 0.3 && t.rect.contains(p) { return t }
        return nil
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - the UIKit view that draws and handles touches

final class GalleryUIView: UIView, UIGestureRecognizerDelegate {
    fileprivate var field: GalleryField?
    var accent: UIColor = .systemTeal
    var displayNamesMode = InfinityNames.off
    var useSecretWhenLeft = true
    var onPlay: (Int) -> Void = { _ in }
    var onPinch: () -> Void = {}
    var onSecret: () -> Void = {}
    var sinsFound = false
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var touchSecs: CGFloat = 0
    private var lastKey = ""
    private var sinceTouch = false

    var isActive = false { didSet { link?.isPaused = !isActive; if !isActive { touchSecs = 0; if !sinsFound { field?.resetSecret() } } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let p1 = UIPanGestureRecognizer(target: self, action: #selector(pan1(_:)))
        p1.maximumNumberOfTouches = 1
        let p2 = UIPanGestureRecognizer(target: self, action: #selector(pan2(_:)))
        p2.minimumNumberOfTouches = 2; p2.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0
        hold.cancelsTouchesInView = false
        let turnOver = UILongPressGestureRecognizer(target: self, action: #selector(flipHeld(_:)))
        turnOver.minimumPressDuration = 0.5
        turnOver.cancelsTouchesInView = false
        for g in [tap, p1, p2, pinch, hold, turnOver] as [UIGestureRecognizer] { g.delegate = self; addGestureRecognizer(g) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate(); link = nil
        if window != nil {
            let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            l.isPaused = !isActive
            link = l
            last = 0
        }
    }

    deinit { link?.invalidate() }

    /// Rebuilds the field when the song list or the density changes.
    fileprivate func install(_ f: GalleryField) {
        field = f
        f.w = max(bounds.width, 1); f.h = max(bounds.height, 1)
        f.start()
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let f = field else { return }
        let dt = last == 0 ? 0 : CGFloat(min(l.timestamp - last, 0.05))
        last = l.timestamp
        f.w = max(bounds.width, 1); f.h = max(bounds.height, 1)
        f.step(dt)
        // the hidden tile only appears after 66 s of actually touching the gallery
        if sinsFound { f.secretUnlocked = false }
        else {
            if f.touching { touchSecs += dt }
            f.secretUnlocked = touchSecs >= 66
        }
        setNeedsDisplay()
    }

    // MARK: gestures

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began: field?.touching = true
        case .ended, .cancelled, .failed: field?.touching = false
        default: break
        }
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let f = field else { return }
        if lifted != nil { drop(); return }
        let t = f.hit(g.location(in: self))
        if t == nil { f.sel = nil }
        else if t === f.sel {
            f.sel = nil
            if t!.secret { onSecret() } else { onPlay(t!.idx) }
        } else { f.sel = t }
    }

    @objc private func pan1(_ g: UIPanGestureRecognizer) {
        guard let f = field else { return }
        switch g.state {
        case .began:
            // a drag that starts on the chosen cover tilts that one cover; anything else moves the field
            let move = g.translation(in: self), now = g.location(in: self)
            let start = CGPoint(x: now.x - move.x, y: now.y - move.y)
            if let t = f.sel, t.rect.contains(start) { lift(t, f); tilting = true }
            else { drop(); f.dragging = true }
        case .changed:
            let t = g.translation(in: self)
            if tilting, let v = lifted {
                let yaw = max(-0.95, min(0.95, t.x / max(v.bounds.width, 1)))
                let pitch = max(-0.95, min(0.95, -t.y / max(v.bounds.height, 1)))
                var m = CATransform3DIdentity
                m.m34 = -1 / 700
                m = CATransform3DRotate(m, pitch, 1, 0, 0)
                m = CATransform3DRotate(m, yaw, 0, 1, 0)
                v.layer.transform = m
            } else {
                g.setTranslation(.zero, in: self)
                f.pan(t.x, t.y)
            }
        default:
            f.dragging = false
            if tilting {
                tilting = false
                let v = lifted
                UIView.animate(withDuration: 0.55, delay: 0, usingSpringWithDamping: 0.45, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
                    v?.layer.transform = CATransform3DIdentity
                } completion: { _ in if self.lifted === v { self.drop() } }
            }
        }
    }

    // MARK: lifting one cover off the field

    private var lifted: UIImageView?
    private var tilting = false

    /// Replaces a drawn tile with a real layer, which can be turned in three dimensions.
    private func lift(_ t: GTile, _ f: GalleryField) {
        drop()
        let box = t.rect.insetBy(dx: -t.rect.width * 0.04 - 3, dy: -t.rect.height * 0.04 - 3)
        if box.width < 2 || box.height < 2 { return }
        let image = UIGraphicsImageRenderer(bounds: box).image { c in drawTile(c.cgContext, t, f, picked: true) }
        let v = UIImageView(image: image)
        v.frame = box
        addSubview(v)
        lifted = v
        liftedTile = t
        f.vx = 0; f.vy = 0; f.vz = 0
        setNeedsDisplay()
    }

    private func drop() {
        lifted?.removeFromSuperview()
        lifted = nil
        liftedTile = nil
        setNeedsDisplay()
    }

    private var liftedTile: GTile?

    /// Holding a cover turns it over to show what it is; a tap anywhere turns it away again.
    @objc private func flipHeld(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let f = field, let t = f.hit(g.location(in: self)), !t.secret else { return }
        f.sel = t
        lift(t, f)
        guard let v = lifted else { return }
        let size = v.bounds.size
        let back = UIGraphicsImageRenderer(size: size).image { _ in
            accent.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3), cornerRadius: 10).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: max(11, min(18, size.width / 11)), weight: .semibold),
                .foregroundColor: UIColor.black,
            ]
            (t.lines.joined(separator: " ") as NSString).draw(in: CGRect(x: 14, y: 14, width: size.width - 28, height: size.height - 28), withAttributes: attrs)
        }
        UIView.transition(with: v, duration: 0.55, options: .transitionFlipFromRight) { v.image = back }
    }

    @objc private func pan2(_ g: UIPanGestureRecognizer) {
        guard let f = field else { return }
        switch g.state {
        case .began: f.dragging = true
        case .changed:
            let t = g.translation(in: self); g.setTranslation(.zero, in: self)
            // two fingers: side-to-side still looks around, up / down flies in / out
            if t.x != 0 { f.pan(t.x, 0) }
            if t.y != 0 {
                f.swipeZoom(t.y)
                if t.y > 0 && !sinceTouch { sinceTouch = true; onPinch() }
            }
        default: f.dragging = false; sinceTouch = false
        }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard let f = field else { return }
        switch g.state {
        case .began: f.dragging = true
        case .changed:
            f.zoom(g.scale);
            if g.scale < 0.995 && !sinceTouch { sinceTouch = true; onPinch() }
            g.scale = 1
        default: f.dragging = false; sinceTouch = false
        }
    }

    // MARK: drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let f = field else { return }
        ctx.setFillColor(UIColor.black.cgColor); ctx.fill(rect)
        f.project()
        for t in f.order where t !== f.sel && t !== liftedTile { drawTile(ctx, t, f, picked: false) }
        if let s = f.sel, s !== liftedTile { drawTile(ctx, s, f, picked: true) }
    }

    private func drawTile(_ ctx: CGContext, _ t: GTile, _ f: GalleryField, picked: Bool) {
        let a = picked ? 1 : t.alpha
        if a <= 0.02 { return }
        let s = FOCAL / (FOCAL + t.d)
        var rr = t.rect
        if picked { rr = rr.insetBy(dx: -rr.width * 0.04, dy: -rr.height * 0.04) }
        let corner = 8 * s
        ctx.saveGState()
        UIBezierPath(roundedRect: rr, cornerRadius: corner).addClip()
        if let img = t.image {
            let tr = rr.width / rr.height
            let br = img.size.width / max(img.size.height, 1)
            var dr = rr
            if br > tr { let nw = rr.height * br; dr = CGRect(x: rr.midX - nw / 2, y: rr.minY, width: nw, height: rr.height) }
            else { let nh = rr.width / br; dr = CGRect(x: rr.minX, y: rr.midY - nh / 2, width: rr.width, height: nh) }
            img.draw(in: dr, blendMode: .normal, alpha: a)
        } else {
            UIColor(hue: t.hue / 360, saturation: 0.45, brightness: 0.42, alpha: a).setFill()
            ctx.fill(rr)
        }
        // labels stay hidden for distant tiles; only reveal when genuinely close and large, or when selected
        let intersects = t.rect.maxX > 0 && t.rect.minX < f.w && t.rect.maxY > 0 && t.rect.minY < f.h
        let closeEnough = s >= 0.82
        let largeEnough = t.rect.width >= 0.82 * f.base * sqrt(t.aspect) && t.rect.height >= 0.82 * f.base / sqrt(t.aspect)
        let show: Bool = picked || {
            switch displayNamesMode {
            case InfinityNames.on: return true
            case InfinityNames.off: return false
            default: return intersects && closeEnough && largeEnough && a >= 0.32
            }
        }()
        let size = max((f.refText * s * (picked ? 1.08 : 1)).rounded(), 10)
        if show && size >= 7 && !t.lines.isEmpty {
            let lh = max((size * 1.22).rounded(), size + 1)
            let band = f.pad * s + CGFloat(t.lines.count) * lh + f.pad * s * 0.6
            UIColor.black.withAlphaComponent(a * 0.72).setFill()
            ctx.fill(CGRect(x: rr.minX, y: rr.maxY - band, width: rr.width, height: band))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(a),
            ]
            let yStart = rr.maxY - f.pad * s * 0.9 - CGFloat(t.lines.count - 1) * lh
            let x = (rr.minX + f.pad * s).rounded()
            for (i, ln) in t.lines.enumerated() {
                let baseline = (yStart + CGFloat(i) * lh).rounded()
                (ln as NSString).draw(at: CGPoint(x: x, y: baseline - size * 0.95), withAttributes: attrs)
            }
        }
        ctx.restoreGState()
        if picked {
            accent.setStroke()
            let p = UIBezierPath(roundedRect: rr, cornerRadius: corner)
            p.lineWidth = 3
            p.stroke()
        }
    }
}

// MARK: - SwiftUI wrapper

struct InfinityFocus: Equatable { let songId: Int64; let nonce: Int }

struct InfiniteGalleryView: UIViewRepresentable {
    let songs: [Song]
    let accent: Color
    let active: Bool
    let displayNames: Int
    let usePhotos: Bool
    let photoFolders: [Data]
    let density: Int
    let focus: InfinityFocus?
    @Binding var sinsFound: Bool
    let onPlay: (Int) -> Void
    let onPinch: () -> Void
    let onSecret: () -> Void

    final class Coord {
        var key = ""
        var lastFocus: InfinityFocus?
        var songs: [Song] = []
        var usePhotos = false
        var folders: [Data] = []
    }
    func makeCoordinator() -> Coord { Coord() }

    func makeUIView(context: Context) -> GalleryUIView { GalleryUIView() }

    func updateUIView(_ v: GalleryUIView, context: Context) {
        let c = context.coordinator
        c.songs = songs; c.usePhotos = usePhotos; c.folders = photoFolders
        v.accent = UIColor(accent)
        v.displayNamesMode = displayNames
        v.onPlay = onPlay; v.onPinch = onPinch; v.onSecret = onSecret
        v.sinsFound = sinsFound
        let key = "\(songs.count)-\(density)-\(usePhotos)-\(photoFolders.count)"
        if key != c.key {
            c.key = key
            let f = GalleryField(count: songs.count, density: density) { [weak c] in
                (c?.songs ?? []).map { GallerySong(id: $0.id, title: $0.title) }
            }
            f.loadArt = { [weak c, weak f] t, gs in
                guard let c else { return }
                let idx = t.idx
                guard let song = c.songs.first(where: { $0.id == gs.id }) else { return }
                if let img = ArtStore.shared.peek(song, px: ART_PX) { t.image = img; return }
                let usePhotos = c.usePhotos, folders = c.folders
                Task { @MainActor in
                    // real album artwork is never replaced; only songs without artwork get a fallback cover
                    var img = await ArtStore.shared.load(song, px: ART_PX)
                    if img == nil {
                        if usePhotos && !folders.isEmpty {
                            img = await Task.detached { FolderCovers.random(folders) }.value ?? InfinityCovers.at(-1)
                        } else {
                            let ci = f?.pickPresetCover(t) ?? -1
                            img = InfinityCovers.at(ci)
                        }
                    }
                    if t.idx == idx && !t.secret { t.image = img }
                }
            }
            f.loadSecret = { t in
                Task { @MainActor in if t.secret { t.image = InfinityCovers.at(-1) } }
            }
            v.install(f)
        }
        if let fo = focus, fo != c.lastFocus {
            c.lastFocus = fo
            v.field?.focusSong(fo.songId)
        }
        v.isActive = active
    }
}
