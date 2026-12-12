import UIKit

// MARK: - small deterministic RNG (Kotlin's Random(seed) has no Swift twin, so any good seeded generator will do)

struct KoiRNG {
    var s: UInt64
    init(seed: Int) {
        s = UInt64(truncatingIfNeeded: seed) &* 0x9E3779B97F4A7C15 &+ 0x1234567
    }
    mutating func nextU64() -> UInt64 {
        s = s &+ 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    /// 0 ..< 1
    mutating func next() -> Double { Double(nextU64() >> 11) / Double(1 << 53) }
    mutating func nextInt(_ n: Int) -> Int { Int(nextU64() % UInt64(max(n, 1))) }
}

/// Value noise (port of the private Noise class). Shared by the bed painter and the koi, so they agree where moss grows.
final class KoiNoise {
    private var g = [Double](repeating: 0, count: 64 * 64)
    init(seed: Int) {
        var r = KoiRNG(seed: seed)
        for i in 0..<g.count { g[i] = r.next() }
    }
    private func at(_ ix: Int, _ iy: Int) -> Double { g[((iy & 63) << 6) | (ix & 63)] }
    func value(_ x: Double, _ y: Double) -> Double {
        let x0 = Int(floor(x)), y0 = Int(floor(y))
        let fx = x - Double(x0), fy = y - Double(y0)
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        let a = at(x0, y0), b = at(x0 + 1, y0), c = at(x0, y0 + 1), d = at(x0 + 1, y0 + 1)
        return a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy
    }
    func fbm(_ x: Double, _ y: Double, _ oct: Int) -> Double {
        var s = 0.0, amp = 0.5, f = 1.0, norm = 0.0
        for k in 0..<oct {
            s += amp * value(x * f + Double(k) * 17.3, y * f + Double(k) * 9.1)
            norm += amp
            amp *= 0.5
            f *= 2
        }
        return s / norm
    }
    func fbm(_ x: CGFloat, _ y: CGFloat, _ oct: Int) -> CGFloat {
        CGFloat(fbm(Double(x), Double(y), oct))
    }
}

enum KoiBed {
    /// Tileable caustic light net: white with an alpha that is bright along the light lines.
    /// `alphaScale` bakes in the paint alpha (80/255 and 52/255 on Android).
    static func makeCaustic(alphaScales: [Double]) -> [CGImage] {
        let n = 160
        let tau = 2 * Double.pi
        let inten = 0.005
        let time = 7.0
        var v = [Double](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                let px = (Double(x) / Double(n) * tau).truncatingRemainder(dividingBy: tau) - 250
                let py = (Double(y) / Double(n) * tau).truncatingRemainder(dividingBy: tau) - 250
                var ix = px, iy = py
                var c = 1.0
                for k in 0..<5 {
                    let tt = time * (1 - 3.5 / Double(k + 1))
                    let nx = px + (cos(tt - ix) + sin(tt + iy))
                    let ny = py + (sin(tt - iy) + cos(tt + ix))
                    ix = nx; iy = ny
                    let a = px / (sin(ix + tt) / inten)
                    let b = py / (cos(iy + tt) / inten)
                    c += 1 / sqrt(a * a + b * b)
                }
                c /= 5
                c = 1.17 - pow(c, 1.4)
                let r = pow(abs(c), 8)
                v[y * n + x] = r.isFinite ? r : 0
            }
        }
        let sorted = v.sorted()
        let top = max(sorted[min(Int(Double(sorted.count) * 0.98), sorted.count - 1)], 1e-6)
        var out: [CGImage] = []
        for scale in alphaScales {
            var px = [UInt8](repeating: 0, count: n * n * 4)
            for i in 0..<(n * n) {
                let a = pow(min(max(v[i] / top, 0), 1), 1.6) * scale
                let b = UInt8(min(max(a * 255, 0), 255))
                px[i * 4] = b; px[i * 4 + 1] = b; px[i * 4 + 2] = b; px[i * 4 + 3] = b   // premultiplied white
            }
            if let img = cgImage(rgba: px, w: n, h: n) { out.append(img) }
        }
        return out
    }

    static func cgImage(rgba: [UInt8], w: Int, h: Int) -> CGImage? {
        let data = Data(rgba)
        guard let prov = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: prov,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: stones

    /// Interleaved per texel: grey (0..1), alpha (0..1), specular (0..1, already times alpha).
    struct Sprite {
        let size: Int
        var data: [Float]
    }

    static func stoneSprite(size: Int, aspect: Double, angDeg: Double, seed: Int) -> Sprite {
        var rnd = KoiRNG(seed: seed)
        var data = [Float](repeating: 0, count: size * size * 3)
        let half = Double(size) / 2
        let a = half - 2
        let b = a * aspect
        let ang = angDeg * Double.pi / 180
        let ca = cos(ang), sa = sin(ang)
        var lx = -0.52, ly = -0.62, lz = 0.60
        let ll = sqrt(lx * lx + ly * ly + lz * lz)
        lx /= ll; ly /= ll; lz /= ll
        var hx = lx, hy = ly, hz = lz + 1
        let hl = sqrt(hx * hx + hy * hy + hz * hz)
        hx /= hl; hy /= hl; hz /= hl
        for y in 0..<size {
            for x in 0..<size {
                let px = Double(x) + 0.5 - half
                let py = Double(y) + 0.5 - half
                let rx = px * ca + py * sa
                let ry = -px * sa + py * ca
                let u = rx / a, v = ry / b
                let d2 = u * u + v * v
                if d2 >= 1.2 { continue }
                let dist = sqrt(d2)
                let edge = min(max((1 - dist) * a / 1.3 + 0.5, 0), 1)
                if edge <= 0 { continue }
                let dd = min(d2, 1)
                let z = sqrt(max(0.0001, 1 - pow(dd, 1.25)))
                let nxr = u * 0.9, nyr = v * 0.9
                let nxw = nxr * ca - nyr * sa
                let nyw = nxr * sa + nyr * ca
                let nl = sqrt(nxw * nxw + nyw * nyw + z * z)
                let nX = nxw / nl, nY = nyw / nl, nZ = z / nl
                let diff = max(0, nX * lx + nY * ly + nZ * lz)
                let grain = 0.93 + 0.14 * rnd.next()
                let lum = (0.42 + 0.80 * diff) * grain * (1 - 0.38 * pow(dd, 3))
                let sp = pow(max(0, nX * hx + nY * hy + nZ * hz), 40) * 0.85
                let g = min(max(lum, 0), 1)
                let i = (y * size + x) * 3
                data[i] = Float(g)
                data[i + 1] = Float(edge)
                data[i + 2] = Float(min(max(sp * edge, 0), 1))
            }
        }
        return Sprite(size: size, data: data)
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let k = min(max((x - e0) / (e1 - e0), 0), 1)
        return k * k * (3 - 2 * k)
    }

    /// Pebble bed with moss, built in software at reduced size. Returns RGBA8 premultiplied (fully opaque).
    static func makeBed(w: Int, h: Int) -> CGImage? {
        // RGB buffer in 0...255 floats
        var buf = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            buf[i * 3] = 12; buf[i * 3 + 1] = 23; buf[i * 3 + 2] = 18
        }
        var rnd = KoiRNG(seed: 1234)
        let wf = Double(w), hf = Double(h)

        // 3 shapes x 8 rotations
        let size = 56
        let aspects: [Double] = [0.62, 0.78, 0.92]
        let nAng = 8
        var sprites: [Sprite] = []
        for ai in 0..<aspects.count {
            for k in 0..<nAng {
                let ang = Double(k) * 180 / Double(nAng) + rnd.next() * 10
                sprites.append(stoneSprite(size: size, aspect: aspects[ai], angDeg: ang, seed: 100 + ai * 10 + k))
            }
        }
        let palette: [UInt32] = [
            0xB9BCB0, 0x9CA59B, 0x808D89, 0x67746F, 0xD0D0C2, 0x56635F,
            0xC9B58B, 0xAD9468, 0x9A7B55, 0xBA9C76,
            0x8B6B4D, 0x7A5F48, 0x8C9A78, 0x6F8068,
            0x9CA59B, 0x808D89
        ]
        let levels: [Double] = [0.78, 0.90, 1.0, 1.12]
        // per filter: (mulR, mulG, mulB) in 0...1 of 255
        var filters: [(Float, Float, Float)] = []
        for col in palette {
            for lv in levels {
                let r = min(floor(Double((col >> 16) & 0xFF) * lv), 255) / 255
                let g = min(floor(Double((col >> 8) & 0xFF) * lv), 255) / 255
                let b = min(floor(Double(col & 0xFF) * lv), 255) / 255
                filters.append((Float(r), Float(g), Float(b)))
            }
        }
        let half = Double(size) / 2
        let semi = half - 2
        let sizeI = size

        func drawStone(_ x: Double, _ y: Double, _ rr: Double, _ shadowAlpha: Float, _ filterIdx: Int, _ variant: Int, _ glint: Bool) {
            let spr = sprites[variant]
            spr.data.withUnsafeBufferPointer { sp in
                buf.withUnsafeMutableBufferPointer { out in
                    // ---- shadow pass (black, alpha from sprite edge)
                    let s2 = rr / semi * 1.10
                    let ox2 = x + rr * 0.16 - half * s2
                    let oy2 = y + rr * 0.26 - half * s2
                    let ext2 = Double(sizeI) * s2
                    var x0 = max(0, Int(floor(ox2))), x1 = min(w - 1, Int(ceil(ox2 + ext2)))
                    var y0 = max(0, Int(floor(oy2))), y1 = min(h - 1, Int(ceil(oy2 + ext2)))
                    if x0 <= x1 && y0 <= y1 {
                        for py in y0...y1 {
                            let fv = (Double(py) + 0.5 - oy2) / s2 - 0.5
                            let ty0 = Int(floor(fv))
                            let wy = Float(fv - Double(ty0))
                            for px in x0...x1 {
                                let fu = (Double(px) + 0.5 - ox2) / s2 - 0.5
                                let tx0 = Int(floor(fu))
                                let wx = Float(fu - Double(tx0))
                                var al: Float = 0
                                for dy in 0..<2 {
                                    let yy = ty0 + dy
                                    if yy < 0 || yy >= sizeI { continue }
                                    let wyy = dy == 0 ? 1 - wy : wy
                                    for dx in 0..<2 {
                                        let xx = tx0 + dx
                                        if xx < 0 || xx >= sizeI { continue }
                                        let wxx = dx == 0 ? 1 - wx : wx
                                        al += sp[(yy * sizeI + xx) * 3 + 1] * wxx * wyy
                                    }
                                }
                                let a = al * shadowAlpha
                                if a <= 0.002 { continue }
                                let o = (py * w + px) * 3
                                let k = 1 - a
                                out[o] *= k; out[o + 1] *= k; out[o + 2] *= k
                            }
                        }
                    }
                    // ---- body + glint
                    let s = rr / semi
                    let ox = x - half * s
                    let oy = y - half * s
                    let ext = Double(sizeI) * s
                    x0 = max(0, Int(floor(ox))); x1 = min(w - 1, Int(ceil(ox + ext)))
                    y0 = max(0, Int(floor(oy))); y1 = min(h - 1, Int(ceil(oy + ext)))
                    if x0 > x1 || y0 > y1 { return }
                    let f = filters[filterIdx]
                    for py in y0...y1 {
                        let fv = (Double(py) + 0.5 - oy) / s - 0.5
                        let ty0 = Int(floor(fv))
                        let wy = Float(fv - Double(ty0))
                        for px in x0...x1 {
                            let fu = (Double(px) + 0.5 - ox) / s - 0.5
                            let tx0 = Int(floor(fu))
                            let wx = Float(fu - Double(tx0))
                            var al: Float = 0, gr: Float = 0, spc: Float = 0
                            for dy in 0..<2 {
                                let yy = ty0 + dy
                                if yy < 0 || yy >= sizeI { continue }
                                let wyy = dy == 0 ? 1 - wy : wy
                                for dx in 0..<2 {
                                    let xx = tx0 + dx
                                    if xx < 0 || xx >= sizeI { continue }
                                    let wgt = (dx == 0 ? 1 - wx : wx) * wyy
                                    let i = (yy * sizeI + xx) * 3
                                    gr += sp[i] * wgt
                                    al += sp[i + 1] * wgt
                                    spc += sp[i + 2] * wgt
                                }
                            }
                            if al <= 0.002 { continue }
                            let o = (py * w + px) * 3
                            // tinted body: grey * mul + add (14,16,14)
                            let cr = min(gr * f.0 * 255 + 14, 255)
                            let cg = min(gr * f.1 * 255 + 16, 255)
                            let cb = min(gr * f.2 * 255 + 14, 255)
                            let k = 1 - al
                            out[o] = out[o] * k + cr * al
                            out[o + 1] = out[o + 1] * k + cg * al
                            out[o + 2] = out[o + 2] * k + cb * al
                            if glint && spc > 0.002 {
                                let k2 = 1 - spc
                                out[o] = out[o] * k2 + 255 * spc
                                out[o + 1] = out[o + 1] * k2 + 255 * spc
                                out[o + 2] = out[o + 2] * k2 + 255 * spc
                            }
                        }
                    }
                }
            }
        }

        // small dark gap fillers first, then the real stones on top
        let sq = wf * 0.004
        let smallCount = Int(wf * hf / (sq * sq * 1.6))
        for _ in 0..<smallCount {
            let rr0 = wf * (0.0032 + 0.0026 * rnd.next())
            let yy = rnd.next() * hf
            let rr = rr0 * (0.72 + 0.60 * yy / hf)
            let xx = rnd.next() * wf
            let fi = rnd.nextInt(palette.count) * levels.count
            let vr = rnd.nextInt(sprites.count)
            drawStone(xx, yy, rr, 90.0 / 255, fi, vr, false)
        }
        let bigMean = wf * 0.0105
        let count = Int(wf * hf * 2.3 / (Double.pi * bigMean * bigMean * 0.7))
        for _ in 0..<count {
            let rn = rnd.next()
            let rr0 = wf * (0.0058 + 0.0105 * rn * rn)
            let yy = rnd.next() * hf
            let rr = rr0 * (0.72 + 0.60 * yy / hf)
            let f = rnd.nextInt(palette.count) * levels.count + rnd.nextInt(levels.count)
            let xx = rnd.next() * wf
            let vr = rnd.nextInt(sprites.count)
            let gl = rnd.nextInt(3) != 0
            drawStone(xx, yy, rr, 130.0 / 255, f, vr, gl)
        }

        // moss: soft fuzzy growth that follows a noise map, thicker on the left and middle
        let nz = KoiNoise(seed: 77)
        let nz2 = KoiNoise(seed: 191)
        for y in 0..<h {
            let fy = Double(y) / hf
            for x in 0..<w {
                let fx = Double(x) / wf
                let big = nz.fbm(fx * 4.2, fy * 2.6, 4)
                let bias = 0.16 * (1 - min(1, abs(fx - 0.35) * 1.6))
                let mk = smoothstep(0.50, 0.66, big + bias)
                if mk <= 0.01 { continue }
                let fz = nz2.fbm(Double(x) / 9, Double(y) / 9, 3)
                let k = pow(min(max(fz, 0), 1), 1.2)
                let r = Double(0x2C) + Double(0x86 - 0x2C) * k
                let g = Double(0x62) + Double(0xB8 - 0x62) * k
                let b = Double(0x1C) + Double(0x3C - 0x1C) * k
                let al = min(max(mk * (0.55 + 0.5 * fz) * 200, 0), 215) / 255
                let o = (y * w + x) * 3
                let kk = Float(1 - al)
                buf[o] = buf[o] * kk + Float(r * al)
                buf[o + 1] = buf[o + 1] * kk + Float(g * al)
                buf[o + 2] = buf[o + 2] * kk + Float(b * al)
            }
        }

        // depth: the far side (top) is deeper, darker and greener
        for y in 0..<h {
            let t = Double(y) / hf
            var a: Double
            if t < 0.55 { a = (0x70 + (0x2A - 0x70) * (t / 0.55)) / 255 }
            else { a = (0x2A + (0x0A - 0x2A) * ((t - 0.55) / 0.45)) / 255 }
            let a2 = Double(0x1C) / 255
            for x in 0..<w {
                let o = (y * w + x) * 3
                // dark green gradient (0x06,0x14,0x10), then flat teal tint (0x0A,0x3A,0x2A)
                var r = Double(buf[o]) * (1 - a) + 6 * a
                var g = Double(buf[o + 1]) * (1 - a) + 20 * a
                var b = Double(buf[o + 2]) * (1 - a) + 16 * a
                r = r * (1 - a2) + 10 * a2
                g = g * (1 - a2) + 58 * a2
                b = b * (1 - a2) + 42 * a2
                buf[o] = Float(r); buf[o + 1] = Float(g); buf[o + 2] = Float(b)
            }
        }

        var px = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            px[i * 4] = UInt8(min(max(buf[i * 3], 0), 255))
            px[i * 4 + 1] = UInt8(min(max(buf[i * 3 + 1], 0), 255))
            px[i * 4 + 2] = UInt8(min(max(buf[i * 3 + 2], 0), 255))
        }
        return cgImage(rgba: px, w: w, h: h)
    }
}
