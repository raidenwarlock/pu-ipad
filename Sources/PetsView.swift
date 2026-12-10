import SwiftUI
import UIKit

/// What a pet is doing at a given moment. Pure function of time, so the animation never needs state.
enum PetAct { case walk, sit, groom, sleep }

struct PetPose {
    var x: Double       // 0...1 across the pen
    var dir: Double     // +1 faces right, -1 faces left
    var act: PetAct
    var phase: Double   // seconds into the current act
}

enum PetRoutine {
    /// walk right, sit, groom, walk left, sleep. 30 s loop, position is continuous across the loop.
    static func pose(at t: Double, speed: Double) -> PetPose {
        let k = max(speed, 0.3)
        let segs: [(PetAct, Double)] = [(.walk, 8 / k), (.sit, 4), (.groom, 3), (.walk, 8 / k), (.sleep, 7)]
        let total = segs.reduce(0) { $0 + $1.1 }
        var r = t.truncatingRemainder(dividingBy: total)
        var x = 0.15
        var dir = 1.0
        for (idx, s) in segs.enumerated() {
            if r < s.1 {
                if s.0 == .walk {
                    let goingRight = idx == 0
                    let f = r / s.1
                    x = goingRight ? 0.15 + 0.7 * f : 0.85 - 0.7 * f
                    dir = goingRight ? 1 : -1
                } else {
                    x = idx <= 2 ? 0.85 : 0.15
                    dir = idx <= 2 ? 1 : -1
                }
                return PetPose(x: x, dir: dir, act: s.0, phase: r)
            }
            r -= s.1
        }
        return PetPose(x: x, dir: dir, act: .sleep, phase: 0)
    }
}

struct CatOptions {
    var fur = Color(hex: 0xE08A3C)
    var eyes = Color(hex: 0x65D46E)
    var stripes = true
    var size = 1.0
    var speed = 1.0
}

struct CatCanvas: View {
    let o: CatOptions

    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                let p = PetRoutine.pose(at: t, speed: o.speed)
                let s = CGFloat(o.size) * min(size.width / 520, size.height / 260)
                let ground = size.height * 0.82
                var c = ctx
                c.translateBy(x: size.width * CGFloat(p.x), y: ground)
                c.scaleBy(x: CGFloat(p.dir) * s, y: s)
                draw(&c, pose: p, t: t)
            }
        }
    }

    private func draw(_ c: inout GraphicsContext, pose p: PetPose, t: Double) {
        let fur = o.fur
        let dark = Color.black.opacity(0.28)
        let walking = p.act == .walk
        let sleeping = p.act == .sleep
        let sitting = p.act == .sit || p.act == .groom
        let swing: CGFloat = walking ? CGFloat(sin(t * 9)) * 14 : 0
        let bob: CGFloat = walking ? CGFloat(abs(sin(t * 9))) * 3 : 0

        // tail
        let wag: CGFloat = CGFloat(sin(t * (sitting ? 2 : 4))) * (sleeping ? 2 : 10)
        var tail = Path()
        let tailBase = CGPoint(x: -52, y: sitting ? -22 : -38)
        tail.move(to: tailBase)
        tail.addQuadCurve(to: CGPoint(x: -92, y: sitting ? -8 : -78 + wag),
                          control: CGPoint(x: -88, y: sitting ? -4 : -30))
        c.stroke(tail, with: .color(fur), style: StrokeStyle(lineWidth: 12, lineCap: .round))

        // legs
        if !sleeping {
            let legY: CGFloat = sitting ? -2 : 0
            let legXs: [CGFloat] = [-38, -20, 22, 40]
            for (i, lx) in legXs.enumerated() {
                let off = (i % 2 == 0 ? swing : -swing)
                var leg = Path()
                leg.move(to: CGPoint(x: lx, y: -26))
                leg.addLine(to: CGPoint(x: lx + off * 0.6, y: legY))
                c.stroke(leg, with: .color(i < 2 ? fur : fur.opacity(0.85)),
                         style: StrokeStyle(lineWidth: 11, lineCap: .round))
            }
        }

        // body
        let yOff: CGFloat = (sitting ? 6 : 0) + (sleeping ? 30 : 0)
        let bodyRect = CGRect(x: -58, y: -62 - bob + yOff,
                              width: 116, height: sleeping ? 34 : 46)
        c.fill(Path(ellipseIn: bodyRect), with: .color(fur))
        if o.stripes {
            for i in 0..<4 {
                var st = Path()
                let sx = bodyRect.minX + 24 + CGFloat(i) * 20
                st.move(to: CGPoint(x: sx, y: bodyRect.minY + 4))
                st.addLine(to: CGPoint(x: sx + 3, y: bodyRect.minY + 16))
                c.stroke(st, with: .color(dark), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        }

        // head
        let headC = CGPoint(x: 56, y: sleeping ? -24 : (sitting ? -78 : -68 - bob))
        c.fill(Path(ellipseIn: CGRect(x: headC.x - 24, y: headC.y - 22, width: 48, height: 44)), with: .color(fur))
        let sides: [CGFloat] = [-1, 1]
        for sx in sides {
            var ear = Path()
            ear.move(to: CGPoint(x: headC.x + sx * 8, y: headC.y - 18))
            ear.addLine(to: CGPoint(x: headC.x + sx * 22, y: headC.y - 40))
            ear.addLine(to: CGPoint(x: headC.x + sx * 24, y: headC.y - 10))
            ear.closeSubpath()
            c.fill(ear, with: .color(fur))
        }
        // face
        for sx in sides {
            let ex = headC.x + sx * 10 + 4, ey = headC.y - 4
            if sleeping || (p.act == .groom && Int(t * 2) % 2 == 0) {
                var l = Path()
                l.move(to: CGPoint(x: ex - 5, y: ey)); l.addLine(to: CGPoint(x: ex + 5, y: ey))
                c.stroke(l, with: .color(.black.opacity(0.7)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            } else {
                c.fill(Path(ellipseIn: CGRect(x: ex - 5, y: ey - 5, width: 10, height: 10)), with: .color(o.eyes))
                c.fill(Path(ellipseIn: CGRect(x: ex - 1.5, y: ey - 4, width: 3, height: 8)), with: .color(.black))
            }
        }
        c.fill(Path(ellipseIn: CGRect(x: headC.x + 14, y: headC.y + 4, width: 7, height: 5)), with: .color(Color(hex: 0xF29CA3)))
        let whiskerDy: [CGFloat] = [-3, 3]
        for sy in whiskerDy {
            var w = Path()
            w.move(to: CGPoint(x: headC.x + 18, y: headC.y + 8))
            w.addLine(to: CGPoint(x: headC.x + 40, y: headC.y + 8 + sy * 3))
            c.stroke(w, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
        if sleeping {
            let z = c.resolve(Text("z").font(.system(size: 26, weight: .bold)).foregroundColor(.white.opacity(0.7)))
            c.draw(z, at: CGPoint(x: headC.x + 4, y: headC.y - 46 - CGFloat(p.phase.truncatingRemainder(dividingBy: 2)) * 8))
        }
    }
}

// MARK: - dragon (the original sprite frames from the Android app)

enum DragonFrames {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(_ clip: String, _ i: Int) -> UIImage? {
        let name = String(format: "%@_%02d", clip, i)
        if let hit = cache.object(forKey: name as NSString) { return hit }
        guard let path = Bundle.main.path(forResource: name, ofType: "webp"),
              let img = UIImage(contentsOfFile: path) else { return nil }
        cache.setObject(img, forKey: name as NSString)
        return img
    }
}

struct DragonPen: View {
    let size: Double
    let speed: Double

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate
                let pose = PetRoutine.pose(at: t, speed: speed)
                let flying = pose.act == .walk
                let clip = flying ? "fly" : "walk"
                let frame = Int(t * 24) % 60
                let h = min(geo.size.height * 0.8, 300) * size
                let w = h * 477 / 423
                let hover: CGFloat = flying ? CGFloat(sin(t * 2)) * 12 : 0
                if let img = DragonFrames.image(clip, frame) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: w, height: h)
                        .scaleEffect(x: pose.dir, y: 1)
                        .position(x: geo.size.width * pose.x,
                                  y: geo.size.height * (flying ? 0.45 : 0.58) + hover)
                }
            }
        }
    }
}

// MARK: - page

struct PetsView: View {
    enum Kind: String, CaseIterable, Identifiable { case cat = "Cat", dragon = "Dragon"; var id: String { rawValue } }

    @State private var kind = Kind.cat
    @State private var cat = CatOptions()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Pet", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)

                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.card)
                    switch kind {
                    case .cat: CatCanvas(o: cat)
                    case .dragon: DragonPen(size: cat.size, speed: cat.speed)
                    }
                }
                .frame(height: 340)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.stroke, lineWidth: 1))

                CardBox("Customize") {
                    if kind == .cat {
                        ColorPicker("Fur colour", selection: $cat.fur, supportsOpacity: false)
                        ColorPicker("Eye colour", selection: $cat.eyes, supportsOpacity: false)
                        Toggle("Stripes", isOn: $cat.stripes)
                    }
                    HStack {
                        Text("Size").foregroundStyle(Theme.sub)
                        Slider(value: $cat.size, in: 0.6...1.4)
                    }
                    HStack {
                        Text("Speed").foregroundStyle(Theme.sub)
                        Slider(value: $cat.speed, in: 0.5...2.0)
                    }
                }
                Text("The pets roam inside this pen. The Android version also wandered over every screen and the home-screen widget; iPadOS doesn't allow that.")
                    .font(.footnote).foregroundStyle(Theme.sub)
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Pets")
        .navigationBarTitleDisplayMode(.inline)
    }
}
