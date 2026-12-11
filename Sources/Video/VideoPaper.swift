import SwiftUI

// The Video page's own look: crumpled paper with ink stains, hand-printed pen outlines.

// MARK: - paper

/// Crumpled paper behind the whole page. The ink (splashes, stars, scribbles) is stuck to the paper: it moves with
/// [scroll] (how far the list has moved) and repeats every 6 screens.
struct PaperBackground: View {
    let scroll: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack {
                PaperBase().frame(width: geo.size.width, height: geo.size.height)
                PaperInk(scroll: scroll).frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }
}

private struct PaperBase: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            var rnd = SeededRandom(4242)
            // base colour
            let full = Path(CGRect(origin: .zero, size: size))
            ctx.fill(full, with: .linearGradient(Gradient(colors: [VP.bg, VP.bg2]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            // cloudy patches
            let darkTint = Color(hex: 0x8C7A55)
            for _ in 0..<34 {
                let c = CGPoint(x: rnd.range(0, w), y: rnd.range(0, h))
                let r = rnd.range(60, 240) / 2.6
                let dark = rnd.float() < 0.6
                let col: Color = dark ? darkTint.opacity(0.10) : Color.white.opacity(0.22)
                let clear: Color = dark ? darkTint.opacity(0) : Color.white.opacity(0)
                let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                ctx.fill(Path(ellipseIn: rect), with: .radialGradient(Gradient(colors: [col, clear]), center: c, startRadius: 0, endRadius: r))
            }
            // specks
            let count = min(max(Int(w * h / 260), 200), 2600)
            let speck = Color(hex: 0x4A3A22)
            for _ in 0..<count {
                let c = CGPoint(x: rnd.range(0, w), y: rnd.range(0, h))
                let r = rnd.range(0.4, 1.6)
                let a = Double(rnd.range(0.03, 0.12))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(speck.opacity(a)))
            }
            // crumple creases: wandering polylines, a dark line with a light line beside it
            let darkLine = Color(hex: 0x3A3020).opacity(0.11)
            let lightLine = Color.white.opacity(0.35)
            for _ in 0..<22 {
                var p = Path()
                var x = rnd.range(0, w), y = rnd.range(0, h)
                p.move(to: CGPoint(x: x, y: y))
                let a = rnd.range(0, 6.28)
                let segs = 4 + rnd.int(4)
                for _ in 0..<segs {
                    x += cos(a + rnd.range(-0.9, 0.9)) * rnd.range(30, 110)
                    y += sin(a + rnd.range(-0.9, 0.9)) * rnd.range(30, 110)
                    p.addLine(to: CGPoint(x: x, y: y))
                }
                ctx.stroke(p, with: .color(darkLine), style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                ctx.stroke(p, with: .color(lightLine), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
            // worn, darker edges
            let worn = Color(hex: 0x5A4727)
            ctx.fill(full, with: .radialGradient(Gradient(colors: [worn.opacity(0), worn.opacity(0.20)]),
                                                 center: CGPoint(x: w / 2, y: h / 2), startRadius: 0, endRadius: max(w, h) * 0.78))
        }
        .allowsHitTesting(false)
    }
}

private struct PaperInk: View {
    let scroll: CGFloat

    private struct Splat { var c: CGPoint; var r: CGFloat; var a: Double }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let period = h * 6
            var rnd = SeededRandom(7331)

            func splat(_ c: CGPoint, _ r: CGFloat, _ rnd: inout SeededRandom) -> [Splat] {
                var out: [Splat] = [Splat(c: c, r: r, a: 1)]
                for _ in 0..<7 {
                    let a = rnd.range(0, 6.28)
                    let off = CGPoint(x: cos(a) * r * rnd.range(0.5, 1.1), y: sin(a) * r * rnd.range(0.5, 1.1))
                    out.append(Splat(c: CGPoint(x: c.x + off.x, y: c.y + off.y), r: r * rnd.range(0.3, 0.6), a: 1))
                }
                for _ in 0..<22 {
                    let a = rnd.range(0, 6.28)
                    let dist = r * rnd.range(1.3, 4.2)
                    out.append(Splat(c: CGPoint(x: c.x + cos(a) * dist, y: c.y + sin(a) * dist * 0.9), r: rnd.range(0.8, 4.5), a: 0.9))
                }
                return out
            }
            func star(_ c: CGPoint, _ r: CGFloat, _ rnd: inout SeededRandom) -> Path {
                var p = Path()
                for tri in 0..<2 {
                    for i in 0..<4 {
                        let a = (Double(i) * 120.0 + Double(tri) * 60.0 - 90.0) * Double.pi / 180.0
                        let k = rnd.range(0.92, 1.05)
                        let q = CGPoint(x: c.x + CGFloat(cos(a)) * r * k, y: c.y + CGFloat(sin(a)) * r * k)
                        if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                    }
                }
                return p
            }
            func scribble(_ x0: CGFloat, _ y0: CGFloat, _ rnd: inout SeededRandom) -> Path {
                var p = Path()
                var y = y0
                p.move(to: CGPoint(x: x0, y: y0))
                for _ in 0..<16 {
                    let x = x0 + rnd.range(0, 70)
                    y += rnd.range(2, 6)
                    p.addLine(to: CGPoint(x: x, y: y + rnd.range(-10, 10)))
                }
                return p
            }

            var splats: [Splat] = []
            splats += splat(CGPoint(x: -6, y: h * 0.36), 24, &rnd)
            splats += splat(CGPoint(x: w * 0.93, y: h * 0.9), 9, &rnd)
            splats += splat(CGPoint(x: w * 0.04, y: h * 0.84), 6, &rnd)
            var stars: [Path] = [star(CGPoint(x: w * 0.03, y: h * 0.48), 17, &rnd), star(CGPoint(x: w * 0.9, y: h * 0.965), 24, &rnd)]
            var scribbles: [Path] = [scribble(w * 0.72, h * 0.60, &rnd)]
            // more further down the page
            for _ in 0..<9 {
                let left = rnd.bool()
                let x = left ? rnd.range(-8, 14) : rnd.range(w - 14, w + 8)
                splats += splat(CGPoint(x: x, y: rnd.range(h, period)), rnd.range(5, 22), &rnd)
            }
            for _ in 0..<4 {
                let x = rnd.bool() ? rnd.range(0, 24) : rnd.range(w - 34, w - 6)
                stars.append(star(CGPoint(x: x, y: rnd.range(h, period)), rnd.range(14, 26), &rnd))
            }
            for _ in 0..<3 { scribbles.append(scribble(rnd.range(w * 0.5, w * 0.75), rnd.range(h, period), &rnd)) }

            let m = (scroll.truncatingRemainder(dividingBy: period) + period).truncatingRemainder(dividingBy: period)
            for shift in [m, m - period] {
                var c2 = ctx
                c2.translateBy(x: 0, y: shift)
                for s in splats {
                    c2.fill(Path(ellipseIn: CGRect(x: s.c.x - s.r, y: s.c.y - s.r, width: s.r * 2, height: s.r * 2)),
                            with: .color(VP.ink.opacity(0.88 * s.a)))
                }
                for p in stars {
                    c2.stroke(p, with: .color(VP.ink.opacity(0.8)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                for p in scribbles {
                    c2.stroke(p, with: .color(VP.ink.opacity(0.55)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - pen outline

/// A pen outline that was printed twice: the first pass starts strong and slowly runs out of ink (it fades and
/// breaks up toward the end), so the second pass goes over it, slightly off and also thin in places. [strength] < 1
/// is a faded print.
struct SketchBorder: View {
    let seed: Int
    let radius: CGFloat
    var width: CGFloat = 1.5
    var color: Color = VP.ink
    var strength: Double = 1

    private struct Seg { var path: Path; var alpha: CGFloat; var sw: CGFloat }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            guard w > 4, h > 4 else { return }
            let r = min(radius, w / 2, h / 2)

            func perimeter(_ rnd: inout SeededRandom, jit: CGFloat, off: CGFloat, dx: CGFloat, dy: CGFloat) -> [CGPoint] {
                var pts: [CGPoint] = []
                let step: CGFloat = 6
                func edge(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ rnd: inout SeededRandom) {
                    let len = hypot(x1 - x0, y1 - y0)
                    let n = max(1, Int(len / step))
                    for i in 0..<n {
                        let t = CGFloat(i) / CGFloat(n)
                        let jx = (rnd.float() - 0.5) * 2 * jit
                        let jy = (rnd.float() - 0.5) * 2 * jit
                        pts.append(CGPoint(x: x0 + (x1 - x0) * t + jx + dx, y: y0 + (y1 - y0) * t + jy + dy))
                    }
                }
                func arc(_ cx: CGFloat, _ cy: CGFloat, _ a0: Double, _ rnd: inout SeededRandom) {
                    for i in 0...5 {
                        let a = (a0 + 90.0 * Double(i) / 6.0) * Double.pi / 180.0
                        let jx = (rnd.float() - 0.5) * 2 * jit
                        let jy = (rnd.float() - 0.5) * 2 * jit
                        pts.append(CGPoint(x: cx + CGFloat(cos(a)) * r + jx + dx, y: cy + CGFloat(sin(a)) * r + jy + dy))
                    }
                }
                edge(r, off, w - r, off, &rnd); arc(w - r, r, -90, &rnd)
                edge(w - off, r, w - off, h - r, &rnd); arc(w - r, h - r, 0, &rnd)
                edge(w - r, h - off, r, h - off, &rnd); arc(r, h - r, 90, &rnd)
                edge(off, h - r, off, r, &rnd); arc(r, r, 180, &rnd)
                return pts
            }

            // one print run: start somewhere, go round the card; ink fades, gaps get more likely, and it may stop early
            func run(_ rnd: inout SeededRandom, _ pts: [CGPoint], ink0: CGFloat, cover: CGFloat, gapBias: CGFloat) -> [Seg] {
                var out: [Seg] = []
                let n = pts.count
                if n < 2 { return out }
                let start = rnd.int(n)
                let total = Int(CGFloat(n) * cover)
                var i = 0
                while i < total {
                    let prog = CGFloat(i) / CGFloat(total)
                    let len = 3 + rnd.int(5)
                    let ink = ink0 * (1 - 0.8 * prog) * (0.75 + 0.25 * rnd.float())
                    let gap = gapBias + 0.55 * prog * prog
                    if rnd.float() > gap && ink > 0.1 {
                        var p = Path()
                        for k in 0...len {
                            let q = pts[(start + i + k) % n]
                            if k == 0 { p.move(to: q) } else { p.addLine(to: q) }
                        }
                        out.append(Seg(path: p, alpha: ink, sw: 0.8 + 0.5 * rnd.float() * (1 - 0.5 * prog)))
                    }
                    i += len
                }
                return out
            }

            var r1 = SeededRandom(seed &* 31 &+ 7)
            var r2 = SeededRandom(seed &* 17 &+ 3)
            let p1 = perimeter(&r1, jit: 0.6, off: 1.3, dx: 0, dy: 0)
            let first = run(&r1, p1, ink0: 1, cover: 1.0, gapBias: 0.02)
            let offx = (r2.float() - 0.5) * 2.4
            let offy = (r2.float() - 0.5) * 2.4
            let p2 = perimeter(&r2, jit: 0.9, off: 1.3, dx: offx, dy: offy)
            let cover2 = 0.55 + 0.4 * r2.float()
            let second = run(&r2, p2, ink0: 0.8, cover: cover2, gapBias: 0.12)

            for g in second {
                let a = min(max(Double(g.alpha) * 0.85 * strength, 0), 1)
                ctx.stroke(g.path, with: .color(color.opacity(a)),
                           style: StrokeStyle(lineWidth: width * g.sw * 0.85, lineCap: .round, lineJoin: .round))
            }
            for g in first {
                let a = min(max(Double(g.alpha) * strength, 0), 1)
                ctx.stroke(g.path, with: .color(color.opacity(a)),
                           style: StrokeStyle(lineWidth: width * g.sw, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Hand-printed pen outline behind the view.
    func sketchBorder(_ seed: Int, _ radius: CGFloat, width: CGFloat = 1.5, color: Color = VP.ink, strength: Double = 1) -> some View {
        self.background { SketchBorder(seed: seed, radius: radius, width: width, color: color, strength: strength) }
    }

    /// A quick pen swoosh under a line of text.
    func scribbleUnderline() -> some View {
        self.background(alignment: .topLeading) {
            GeometryReader { g in
                Canvas { ctx, size in
                    let y = size.height - 1
                    let w = size.width
                    var p = Path()
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addQuadCurve(to: CGPoint(x: w * 0.5, y: y - 1), control: CGPoint(x: w * 0.25, y: y + 3))
                    p.addQuadCurve(to: CGPoint(x: w, y: y + 1.5), control: CGPoint(x: w * 0.75, y: y - 3))
                    ctx.stroke(p, with: .color(VP.ink.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }
                .frame(width: g.size.width + 14, height: g.size.height + 6)
                .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - small pieces shared by the page

/// Round pen-outlined button.
struct RoundIconBtn<Content: View>: View {
    let action: () -> Void
    let content: Content
    init(action: @escaping () -> Void, @ViewBuilder content: () -> Content) { self.action = action; self.content = content() }
    var body: some View {
        Button(action: action) {
            content.frame(width: 42, height: 42)
                .contentShape(Circle())
                .sketchBorder(3, 21)
        }
        .buttonStyle(.plain)
    }
}

/// The icon of the view you can switch to: four squares (grid) or three bars (list).
struct LayoutGlyph: View {
    let showGridIcon: Bool
    let tint: Color
    var body: some View {
        Canvas { ctx, size in
            let s = size.width
            if showGridIcon {
                let g = s * 0.16
                let c = (s - g) / 2
                for i in 0..<2 {
                    for j in 0..<2 {
                        let r = CGRect(x: CGFloat(i) * (c + g), y: CGFloat(j) * (c + g), width: c, height: c)
                        ctx.fill(Path(roundedRect: r, cornerRadius: s * 0.12), with: .color(tint))
                    }
                }
            } else {
                let hh = s * 0.2
                let gap = (s - 3 * hh) / 2
                for k in 0..<3 {
                    let r = CGRect(x: 0, y: CGFloat(k) * (hh + gap), width: s, height: hh)
                    ctx.fill(Path(roundedRect: r, cornerRadius: hh / 2), with: .color(tint))
                }
            }
        }
        .frame(width: 18, height: 18)
    }
}
