import UIKit

/// One koi on the pond. Every koi is a navigation button: tapping it (or its tag) runs `onTap`.
/// pattern: 0 white/orange, 1 tricolour butterfly, 2 showa, 3 platinum, 4 black, 5 panda, 6 albino.
final class KoiSpec {
    let label: String
    let pattern: Int
    let icon: VectorIcon?
    let onTap: () -> Void
    init(label: String, pattern: Int = 0, icon: VectorIcon? = nil, onTap: @escaping () -> Void) {
        self.label = label
        self.pattern = pattern
        self.icon = icon
        self.onTap = onTap
    }
}

struct KoiLook {
    let skin: UInt32, finA: UInt32, finB: UInt32, finBase: UInt32, finLine: UInt32, finEdge: UInt32
    let eyeA: UInt32, eyeB: UInt32, eyeRing: UInt32, lip: UInt32, scaleCol: UInt32
    let sheen: UInt32
    let stripes: Bool

    static func forPattern(_ p: Int) -> KoiLook {
        switch p {
        case 3:
            return KoiLook(skin: 0xFFE7EDF3, finA: 0x8CF2F7FF, finB: 0x7EE2EBF7, finBase: 0x2C8FA8C8, finLine: 0x3490A4C0, finEdge: 0x5088A0BE,
                           eyeA: 0xFF16181E, eyeB: 0xFF3A3A48, eyeRing: 0x40708098, lip: 0xFFD8C9C8, scaleCol: 0x36607890, sheen: 0x2A, stripes: false)
        case 4:
            return KoiLook(skin: 0xFF23262D, finA: 0x84A6AEBA, finB: 0x76949CA8, finBase: 0x44303844, finLine: 0x4A1E242E, finEdge: 0x701E242E,
                           eyeA: 0xFF0C0C10, eyeB: 0xFF3A3020, eyeRing: 0xFFB89B58, lip: 0xFF5A4B4D, scaleCol: 0x40B4C2D0, sheen: 0x2C, stripes: false)
        case 5:
            return KoiLook(skin: 0xFFF7F4EE, finA: 0x84E6EAF0, finB: 0x76D2D8E2, finBase: 0x34606878, finLine: 0x3A505868, finEdge: 0x58505868,
                           eyeA: 0xFF1A1210, eyeB: 0xFF4A3220, eyeRing: 0x30000000, lip: 0xFFEBB09A, scaleCol: 0x22000000, sheen: 0x14, stripes: false)
        case 6:
            return KoiLook(skin: 0xFFFBF7F6, finA: 0x84FFF1F4, finB: 0x78FFE5EB, finBase: 0x34F07A90, finLine: 0x34D08098, finEdge: 0x50D08098,
                           eyeA: 0xFFD42222, eyeB: 0xFF8E1010, eyeRing: 0x40801010, lip: 0xFFF0A8B0, scaleCol: 0x26A07080, sheen: 0x1A, stripes: false)
        default:
            return KoiLook(skin: 0xFFF7F2E7, finA: 0x7CFFF7EE, finB: 0x70FFF0E2, finBase: 0x30F08A50, finLine: 0x2CB0703E, finEdge: 0x48B0703E,
                           eyeA: 0xFF1A1210, eyeB: 0xFF4A3220, eyeRing: 0x30000000, lip: 0xFFEBB09A, scaleCol: 0x22000000, sheen: 0x14, stripes: p == 1)
        }
    }
}

struct KoiPatch {
    let a: CGFloat
    let b: CGFloat
    let lat: CGFloat
    let rad: CGFloat
    let color: UInt32
}

let koiORANGE: UInt32 = 0xFFE8501A
let koiORANGE2: UInt32 = 0xFFF47B26
let koiBLACK: UInt32 = 0xFF16161A

let koiWaveK: CGFloat = 5.8
let koiWaveAmp: CGFloat = 0.09
private let profT: [CGFloat] = [0, 0.015, 0.05, 0.10, 0.18, 0.30, 0.45, 0.62, 0.78, 0.90, 1]
private let profV: [CGFloat] = [0, 0.28, 0.55, 0.76, 0.93, 1.00, 0.92, 0.66, 0.36, 0.22, 0.17]

final class KoiFish {
    unowned let pond: KoiPondUIView
    let spec: KoiSpec?
    let seed: Int
    let pattern: Int
    let scale: CGFloat

    let n = 32
    var xs: [CGFloat], ys: [CGFloat]
    var sx: [CGFloat], sy: [CGFloat]
    var nx: [CGFloat], ny: [CGFloat]
    var ux: [CGFloat], uy: [CGFloat]
    var hw: [CGFloat]
    let len: CGFloat
    let seg: CGFloat
    let bodyW: CGFloat
    let depth: CGFloat
    var patches: [KoiPatch] = []
    var tag = CGRect.zero
    private var rng: KoiRNG
    var heading: CGFloat = 0
    var speed: CGFloat = 0
    var tx: CGFloat = 0
    var ty: CGFloat = 0
    var retarget: CGFloat = 0
    var phase: CGFloat = 0
    var flee: CGFloat = 0
    var tap: CGFloat = 0
    let look: KoiLook
    var graze = 0
    var grazeT: CGFloat = 0
    var nextGraze: CGFloat = 0
    var gx: CGFloat = 0
    var gy: CGFloat = 0
    var biteClock: CGFloat = 0
    var lastBite = -1
    var mouth: CGFloat = 0
    var mouthTarget: CGFloat = 0
    var kick: CGFloat = 0
    var breath: CGFloat = 0
    var calm: CGFloat = 1
    var tdx: CGFloat = 1
    var tdy: CGFloat = 0
    var tnx: CGFloat = 0
    var tny: CGFloat = 1

    private func rf() -> CGFloat { CGFloat(rng.next()) }

    init(pond: KoiPondUIView, spec: KoiSpec?, seed: Int, pattern: Int, scale: CGFloat) {
        self.pond = pond
        self.spec = spec
        self.seed = seed
        self.pattern = pattern
        self.scale = scale
        let z = [CGFloat](repeating: 0, count: 32)
        xs = z; ys = z; sx = z; sy = z; nx = z; ny = z; ux = z; uy = z; hw = z
        let minDim = min(pond.area.width, pond.area.height)
        let l = min(max(minDim * 0.21, pond.dp(50)), pond.dp(92)) * scale
        len = l
        seg = l / 31
        bodyW = l * 0.10
        depth = 0.30 + 0.35 * CGFloat((seed * 37) % 10) / 10
        var r0 = KoiRNG(seed: seed * 31 + 7)
        let g0 = CGFloat(r0.next())
        let b0 = CGFloat(r0.next())
        rng = r0
        look = KoiLook.forPattern(pattern)
        nextGraze = 3 + g0 * 9
        breath = b0 * 6

        var r = KoiRNG(seed: seed * 977 + 3)
        func rr() -> CGFloat { CGFloat(r.next()) }
        let w = pond.worldW
        let h = pond.wh
        xs[0] = w * (0.2 + 0.6 * rr())
        ys[0] = h * (0.2 + 0.6 * rr())
        heading = rr() * 2 * .pi
        for i in 1..<32 {
            xs[i] = xs[i - 1] - cos(heading) * seg
            ys[i] = ys[i - 1] - sin(heading) * seg
        }
        pickTarget()
        let heavy = pattern == 2
        let plain = pattern == 3 || pattern == 4 || pattern == 6
        if pattern == 5 {
            for k in 0..<4 {
                let a: CGFloat = k == 0 ? 0.02 : 0.10 + CGFloat(k) * 0.19 + rr() * 0.05
                patches.append(KoiPatch(a: a, b: a + 0.14 + rr() * 0.08, lat: (rr() - 0.5) * 0.8, rad: 0.85 + rr() * 0.2, color: koiBLACK))
            }
        }
        if !plain && pattern != 5 {
            patches.append(KoiPatch(a: 0.02, b: heavy ? 0.21 : 0.17, lat: 0, rad: 1.0, color: koiORANGE))
            var t0: CGFloat = 0.24
            while t0 < 0.82 {
                let l2 = 0.10 + rr() * 0.16 + (heavy ? 0.07 : 0)
                let col = Int(rr() * 3) == 0 ? koiORANGE2 : koiORANGE
                patches.append(KoiPatch(a: t0, b: t0 + l2, lat: (rr() - 0.5) * 0.7, rad: 0.55 + rr() * 0.45, color: col))
                t0 += l2 + (heavy ? 0.02 : 0.05) + rr() * 0.08
            }
            let blacks = pattern == 1 ? 3 : (heavy ? 2 : 0)
            for _ in 0..<blacks {
                let a = 0.2 + rr() * 0.55
                patches.append(KoiPatch(a: a, b: a + 0.05 + rr() * 0.06, lat: (rr() - 0.5) * 1.0, rad: 0.34, color: koiBLACK))
            }
        }
        build()
    }

    /// Sideways offset of the swimming wave at body position tt (0 = nose, 1 = tail stalk, > 1 = out along the tail fin).
    func waveOff(_ tt: CGFloat, _ ph: CGFloat) -> CGFloat {
        let e: CGFloat = tt <= 1 ? 0.12 + 0.88 * pow(max(0, tt), 1.5) : 1 + 0.9 * (tt - 1)
        return sin(ph - tt * koiWaveK) * len * koiWaveAmp * e * calm
    }

    func pickTarget() {
        let m = len * 0.5
        tx = m + rf() * max(1, pond.worldW - 2 * m)
        ty = m + rf() * max(1, pond.wh - 2 * m)
        retarget = 4 + rf() * 5
    }

    func stopGraze() {
        if graze != 0 {
            graze = 0
            nextGraze = 7 + rf() * 12
            retarget = 0
        }
    }

    /// Pick a spot to graze: of ten random places, the mossiest one wins.
    private func startGraze() {
        let m = len * 0.75
        let W = pond.worldW, H = pond.wh
        var bx = W / 2, by = H / 2
        var best: CGFloat = -1
        for _ in 0..<10 {
            let px = m + rf() * max(1, W - 2 * m)
            let py = m + rf() * max(1, H - 2 * m)
            let sc = pond.mossAt(px / max(1, W), py / max(1, H)) + rf() * 0.25
            if sc > best { best = sc; bx = px; by = py }
        }
        gx = bx; gy = by; tx = bx; ty = by
        graze = 1
        grazeT = 0
    }

    /// The jaws snap shut on the bed: silt, moss flecks, sometimes a pebble that gets spat out.
    private func bite() {
        kick = 1
        let mx = sx[0] + ux[0] * bodyW * 0.5
        let my = sy[0] + uy[0] * bodyW * 0.5
        let moss = pond.mossAt(mx / max(1, pond.worldW), my / max(1, pond.wh)) > 0.35
        pond.nibble(mx, my, ux[0], uy[0], moss: moss, pebble: Int(rf() * 3) == 0)
    }

    private func angDiff(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        var x = a - b
        while x > .pi { x -= 2 * .pi }
        while x < -.pi { x += 2 * .pi }
        return x
    }

    func update(_ dt: CGFloat) {
        retarget -= dt
        if flee > 0 { flee -= dt }
        if tap > 0 { tap = max(0, tap - dt * 1.6) }
        breath += dt * (1.7 + speed / len * 1.5 + (graze == 2 ? 1.2 : 0))
        let hx = xs[0], hy = ys[0]
        if flee > 0 && graze != 0 {
            stopGraze()
        } else if graze == 0 {
            mouthTarget = 0.10 + 0.20 * (0.5 + 0.5 * sin(breath * 1.3))
            if flee <= 0 {
                nextGraze -= dt
                if nextGraze <= 0 { startGraze() }
            }
        } else if graze == 1 {
            mouthTarget = 0.12
            grazeT += dt
            if hypot(gx - hx, gy - hy) < len * 0.30 {
                graze = 2
                grazeT = 2.4 + rf() * 3.2
                biteClock = 0
                lastBite = -1
            } else if grazeT > 14 {
                stopGraze()
            }
        } else {
            grazeT -= dt
            biteClock += dt
            let cyc = biteClock / 0.62
            let idx = Int(floor(cyc))
            let ph = cyc - CGFloat(idx)
            mouthTarget = ph < 0.45 ? 1 : 0
            if ph >= 0.45 && idx != lastBite {
                lastBite = idx
                bite()
            }
            if grazeT <= 0 { stopGraze() }
        }
        mouth += (mouthTarget - mouth) * min(1, dt * (mouthTarget > mouth ? 16 : 24))
        if graze == 0 && (retarget <= 0 || hypot(tx - hx, ty - hy) < len * 0.5) { pickTarget() }
        var desired = atan2(ty - hy, tx - hx)
        var vx = cos(desired), vy = sin(desired)
        if graze != 2 {
            for o in pond.fishes where o !== self {
                let dx = hx - o.xs[0], dy = hy - o.ys[0]
                let dd = hypot(dx, dy)
                if dd < len * 0.9 && dd > 0.01 {
                    let k = (1 - dd / (len * 0.9)) * 2.2
                    vx += dx / dd * k
                    vy += dy / dd * k
                }
            }
        }
        desired = atan2(vy, vx)
        if graze == 2 { desired = heading }
        let edge = len * 0.55
        let W = pond.worldW, H = pond.wh
        if hx < edge || hy < edge || hx > W - edge || hy > H - edge {
            desired = atan2(H / 2 - hy, W / 2 - hx)
        }
        let maxTurn = (1.1 + (flee > 0 ? 2.2 : 0)) * dt
        heading += min(max(angDiff(desired, heading), -maxTurn), maxTurn)
        let cruise = len * 0.42
        var want: CGFloat = flee > 0 ? cruise * 3.2 : (graze == 1 ? cruise * 0.75 : cruise)
        if graze == 2 { want = len * 0.03 + len * 0.38 * kick }
        kick = max(0, kick - dt * 5)
        speed += (want - speed) * min(1, dt * (graze == 2 ? 9 : 1.8))
        xs[0] = hx + cos(heading) * speed * dt
        ys[0] = hy + sin(heading) * speed * dt
        for i in 1..<n {
            let dx = xs[i - 1] - xs[i], dy = ys[i - 1] - ys[i]
            let dist = max(0.001, hypot(dx, dy))
            xs[i] = xs[i - 1] - dx / dist * seg
            ys[i] = ys[i - 1] - dy / dist * seg
        }
        phase += dt * (2.6 + speed / len * 5.5)
        build()
    }

    /// Half-width profile along the body: wedge-shaped head, widest at the shoulders, long taper to a slim tail stalk.
    private func prof(_ tt: CGFloat) -> CGFloat {
        for k in 1..<profT.count {
            if tt <= profT[k] {
                let u = min(max((tt - profT[k - 1]) / (profT[k] - profT[k - 1]), 0), 1)
                return profV[k - 1] + (profV[k] - profV[k - 1]) * u
            }
        }
        return profV[profV.count - 1]
    }

    func build() {
        calm = 0.6 + 0.4 * min(1, speed / (len * 0.5))
        for i in 0..<n {
            let tt = CGFloat(i) / CGFloat(n - 1)
            let a = max(i - 1, 0), b = min(i + 1, n - 1)
            var dx = xs[a] - xs[b], dy = ys[a] - ys[b]
            let l = max(0.001, hypot(dx, dy))
            dx /= l; dy /= l
            ux[i] = dx; uy[i] = dy
            nx[i] = -dy; ny[i] = dx
            let off = waveOff(tt, phase)
            sx[i] = xs[i] + nx[i] * off
            sy[i] = ys[i] + ny[i] * off
            hw[i] = bodyW * prof(tt)
        }
        tdx = -ux[n - 1]; tdy = -uy[n - 1]; tnx = nx[n - 1]; tny = ny[n - 1]
        for i in 0..<n {
            let a = max(i - 1, 0), b = min(i + 1, n - 1)
            var dx = sx[a] - sx[b], dy = sy[a] - sy[b]
            let l = max(0.001, hypot(dx, dy))
            dx /= l; dy /= l
            ux[i] = dx; uy[i] = dy
            nx[i] = -dy; ny[i] = dx
        }
    }

    func hit(_ px: CGFloat, _ py: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Bool {
        if spec == nil { return false }
        if pond.tagAlpha() > 0.5 && tag.contains(CGPoint(x: rx, y: ry)) { return true }
        for i in 0..<n where hypot(px - sx[i], py - sy[i]) < hw[i] + pond.dp(26) { return true }
        return false
    }
}
