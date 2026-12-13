import SwiftUI

final class LiquidBubble {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var r: CGFloat = 0
    var speed: CGFloat = 0
    var phase: CGFloat = 0
    var alive = false
}

/// The physics of Android's GaugeView: a row of spring-coupled columns for the surface, an underdamped spring for the
/// fill line, and bubbles that rise while charging.
final class LiquidSim {
    static let columns = 28
    private let step: CGFloat = 1 / 120
    private let spread: CGFloat = 2600
    private let restore: CGFloat = 18
    private let surfaceDamping: CGFloat = 2.2
    private let levelStiffness: CGFloat = 90
    private let levelDamping: CGFloat = 11
    private let slosh: CGFloat = 4.5
    private let maxWave: CGFloat = 26
    private let bubbleRate: CGFloat = 0.06
    private let chargeBubblesPerSec: CGFloat = 2.2
    private let rest: CGFloat = 0.02

    var heights = [CGFloat](repeating: 0, count: LiquidSim.columns)
    var speeds = [CGFloat](repeating: 0, count: LiquidSim.columns)
    var level: CGFloat = 0
    var levelSpeed: CGFloat = 0
    var target: CGFloat = 0
    var charging = false
    var down = false
    var size: CGSize = .zero
    var time: CGFloat = 0
    let bubbles: [LiquidBubble] = (0..<10).map { _ in LiquidBubble() }

    private var carry: CGFloat = 0
    private var energy: CGFloat = 0
    private var spawn: CGFloat = 0
    private var last: TimeInterval = 0

    var busy: Bool {
        down || charging || bubbles.contains(where: { $0.alive }) || energy > rest || abs(target - level) > 0.05
    }

    func wake() { last = 0 }

    func settle() {
        level = target
        levelSpeed = 0
        for i in 0..<LiquidSim.columns { heights[i] = 0; speeds[i] = 0 }
        energy = 0
    }

    func advance(now: TimeInterval) {
        if last == 0 { last = now; return }
        let dt = CGFloat(min(now - last, 0.05))
        last = now
        if dt <= 0 { return }
        time += dt
        carry += dt
        var e: CGFloat = 0
        while carry >= step {
            e = max(e, stepOnce())
            carry -= step
        }
        energy = e
        spawnBubbles(dt)
        advanceBubbles(dt)
    }

    private func stepOnce() -> CGFloat {
        let n = LiquidSim.columns
        let force = (target - level) * levelStiffness - levelSpeed * levelDamping
        levelSpeed += force * step
        level += levelSpeed * step
        var en = abs(target - level) + abs(levelSpeed) * 0.1
        for i in 0..<n {
            let l = heights[i > 0 ? i - 1 : i]
            let r = heights[i < n - 1 ? i + 1 : i]
            speeds[i] += ((l + r - 2 * heights[i]) * spread - heights[i] * restore - speeds[i] * surfaceDamping) * step
        }
        for i in 0..<n {
            heights[i] = min(max(heights[i] + speeds[i] * step, -maxWave), maxWave)
            en = max(en, max(abs(heights[i]), abs(speeds[i]) * 0.1))
        }
        return en
    }

    func surfaceAt(_ i: Int) -> CGFloat { size.height * (1 - level / 100) + heights[i] }

    private func spawnBubbles(_ dt: CGFloat) {
        spawn += max(0, levelSpeed) * bubbleRate * dt + (charging ? chargeBubblesPerSec * dt : 0)
        while spawn >= 1 {
            spawn -= 1
            guard let free = bubbles.first(where: { !$0.alive }) else { spawn = 0; break }
            free.alive = true
            free.x = size.width * (0.12 + CGFloat.random(in: 0..<1) * 0.76)
            free.y = size.height - 6
            free.r = 1.5 + CGFloat.random(in: 0..<1) * 2.5
            free.speed = 70 + CGFloat.random(in: 0..<1) * 80
            free.phase = CGFloat.random(in: 0..<1) * 2 * .pi
        }
    }

    private func advanceBubbles(_ dt: CGFloat) {
        let w = size.width
        if w <= 0 { return }
        let n = LiquidSim.columns
        for b in bubbles where b.alive {
            b.y -= b.speed * dt
            let i = min(max(Int((b.x / w * CGFloat(n - 1)).rounded()), 0), n - 1)
            if b.y - b.r <= surfaceAt(i) {
                b.alive = false
                speeds[i] += b.r * 6
            }
        }
    }

    func disturb(x: CGFloat, amount: CGFloat, reach: CGFloat) {
        if size.width == 0 { return }
        let n = LiquidSim.columns
        let center = x / size.width * CGFloat(n - 1)
        for i in 0..<n {
            let f = 1 - abs(CGFloat(i) - center) / reach
            if f > 0 { speeds[i] += amount * f }
        }
    }

    func drag(dx: CGFloat) {
        let n = LiquidSim.columns
        for i in 0..<n { speeds[i] += ((CGFloat(i) / CGFloat(n - 1)) * 2 - 1) * dx * slosh }
    }
}

struct LiquidGauge: View {
    let value: Double
    let charging: Bool
    let subtitle: String

    @State private var sim = LiquidSim()
    @State private var running = true
    @State private var dragging = false
    @State private var lastX: CGFloat = 0

    private static let stopPos: [CGFloat] = [0, 15, 30, 50, 70, 85, 100]
    private static let stopColor: [UInt32] = [0xEF4444, 0xEF4444, 0xFB923C, 0xFACC15, 0xA3E635, 0x4ADE80, 0x34D399]
    private static let stopInk: [UInt32] = [0xFFFFFF, 0xFFFFFF, 0x18181B, 0x18181B, 0x18181B, 0x18181B, 0x18181B]

    private func lerpHex(_ a: UInt32, _ b: UInt32, _ k: CGFloat) -> Color {
        func ch(_ s: UInt32) -> Double {
            let x = Double((a >> s) & 255), y = Double((b >> s) & 255)
            return (x + (y - x) * Double(k)) / 255
        }
        return Color(.sRGB, red: ch(16), green: ch(8), blue: ch(0), opacity: 1)
    }

    private func colorAt(_ pct: CGFloat) -> (Color, Color) {
        let p = min(max(pct, 0), 100)
        var i = 0
        while i < Self.stopPos.count - 2 && p > Self.stopPos[i + 1] { i += 1 }
        let span = Self.stopPos[i + 1] - Self.stopPos[i]
        let k = span <= 0 ? 0 : min(max((p - Self.stopPos[i]) / span, 0), 1)
        return (lerpHex(Self.stopColor[i], Self.stopColor[i + 1], k), lerpHex(Self.stopInk[i], Self.stopInk[i + 1], k))
    }

    private var status: String {
        let v = min(max(value, 0), 100)
        if charging { return "Charging" }
        if v <= 15 { return "Low battery" }
        return "\(100 - Int(v.rounded()))% to full"
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !running)) { tl in
            Canvas { ctx, size in
                sim.size = size
                sim.target = CGFloat(min(max(value, 0), 100))
                sim.charging = charging
                sim.advance(now: tl.date.timeIntervalSinceReferenceDate)
                draw(ctx, size)
                if !sim.busy {
                    DispatchQueue.main.async {
                        sim.settle()
                        running = false
                    }
                }
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !dragging {
                        dragging = true
                        sim.down = true
                        lastX = v.location.x
                        sim.disturb(x: v.location.x, amount: 260, reach: 2.5)
                    } else {
                        sim.drag(dx: v.location.x - lastX)
                        lastX = v.location.x
                    }
                    wake()
                }
                .onEnded { _ in
                    dragging = false
                    sim.down = false
                    wake()
                }
        )
        .onChange(of: value) { _, _ in wake() }
        .onChange(of: charging) { _, _ in wake() }
        .onAppear { wake() }
        .accessibilityElement()
        .accessibilityLabel("Battery \(Int(value)) percent, \(subtitle)")
    }

    private func wake() {
        sim.wake()
        running = true
    }

    // MARK: drawing

    private func surface(_ lift: CGFloat, _ size: CGSize) -> Path {
        var p = Path()
        let n = LiquidSim.columns
        for i in 0..<n {
            let x = CGFloat(i) / CGFloat(n - 1) * size.width
            let y = min(max(sim.surfaceAt(i) - lift, -40), size.height + 40)
            if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
        }
        p.addLine(to: CGPoint(x: size.width, y: size.height + 40))
        p.addLine(to: CGPoint(x: 0, y: size.height + 40))
        p.closeSubpath()
        return p
    }

    private func content(_ ctx: GraphicsContext, _ size: CGSize, ink: Color) {
        let w = size.width, h = size.height
        let pad: CGFloat = 24
        ctx.draw(ctx.resolve(Text("Battery").font(.system(size: 14, weight: .medium)).foregroundColor(ink)),
                 at: CGPoint(x: pad, y: pad), anchor: .topLeading)
        let shown = min(max(sim.level, 0), 100)
        let num = "\(Int(shown.rounded()))"
        var bigSize: CGFloat = 56
        var pctSize: CGFloat = 28
        let big = Text(num).font(.system(size: bigSize, weight: .semibold)).monospacedDigit().foregroundColor(ink)
        let probe = ctx.resolve(big)
        let bw = probe.measure(in: CGSize(width: 1000, height: 300)).width
        let pw = ctx.resolve(Text("%").font(.system(size: pctSize, weight: .medium))).measure(in: CGSize(width: 300, height: 300)).width
        let avail = w - 2 * pad
        let need = bw + 2 + pw
        var bwUse = bw
        if need > avail {
            let s = avail / need
            bigSize *= s; pctSize *= s; bwUse = bw * s
        }
        let baseline = pad + 17 + 12 + bigSize * 0.80
        ctx.draw(ctx.resolve(Text(num).font(.system(size: bigSize, weight: .semibold)).monospacedDigit().foregroundColor(ink)),
                 at: CGPoint(x: pad, y: baseline + bigSize * 0.21), anchor: .bottomLeading)
        ctx.draw(ctx.resolve(Text("%").font(.system(size: pctSize, weight: .medium)).foregroundColor(ink.opacity(0.6))),
                 at: CGPoint(x: pad + bwUse + 2, y: baseline + pctSize * 0.21), anchor: .bottomLeading)
        ctx.draw(ctx.resolve(Text(subtitle).font(.system(size: 14)).monospacedDigit().foregroundColor(ink.opacity(0.6))),
                 at: CGPoint(x: pad, y: baseline + 12), anchor: .topLeading)
        ctx.draw(ctx.resolve(Text(status).font(.system(size: 14, weight: .medium)).foregroundColor(ink)),
                 at: CGPoint(x: pad, y: h - pad), anchor: .bottomLeading)
        for t in stride(from: 10, through: 90, by: 10) {
            let y = h * (1 - CGFloat(t) / 100)
            var p = Path()
            p.move(to: CGPoint(x: w - (t == 50 ? 12 : 6), y: y))
            p.addLine(to: CGPoint(x: w, y: y))
            ctx.stroke(p, with: .color(ink.opacity(0.3)), lineWidth: 1)
        }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        if w <= 0 || h <= 0 { return }
        let card = Path(roundedRect: CGRect(x: 0.5, y: 0.5, width: w - 1, height: h - 1), cornerRadius: 24)
        var base = ctx
        base.clip(to: card)
        base.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x09090B)))
        content(base, size, ink: Color(hex: 0xF4F4F5))

        let (liquid, inkC) = colorAt(sim.level)
        // meniscus: a darker band riding just above the surface
        base.fill(surface(3, size), with: .color(Color.black))
        base.fill(surface(3, size), with: .color(liquid.opacity(0.45)))

        var l = base
        l.clip(to: surface(0, size))
        l.fill(Path(CGRect(origin: .zero, size: size)), with: .color(liquid))
        content(l, size, ink: inkC)
        for b in sim.bubbles where b.alive {
            let sway = sin(sim.time * 7 + b.phase) * 2.5
            let r = CGRect(x: b.x + sway - b.r, y: b.y - b.r, width: b.r * 2, height: b.r * 2)
            l.fill(Path(ellipseIn: r), with: .color(inkC.opacity(0.2)))
            l.stroke(Path(ellipseIn: r), with: .color(inkC), lineWidth: 1)
        }
        ctx.stroke(card, with: .color(Color(hex: 0x27272A)), lineWidth: 1)
    }
}
