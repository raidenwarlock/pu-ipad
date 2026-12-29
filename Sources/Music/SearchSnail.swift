import SwiftUI

/// A magnifying glass that turns 180 degrees, then its lens grows into the search bar while the handle
/// moves to the start of the line and becomes the cursor.
struct MorphSearchField: View {
    let hint: String
    @Binding var text: String
    @FocusState private var focused: Bool
    @State private var start = Date()
    @State private var done = false

    var body: some View {
        ZStack(alignment: .leading) {
            if done {
                TextField(hint, text: $text)
                    .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 16).frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.ink.opacity(0.08)))
            } else {
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in draw(ctx, size, min(1, tl.date.timeIntervalSince(start) / 0.85)) }
                }
                .frame(height: 52)
            }
        }
        .onAppear {
            start = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.86) { done = true; DispatchQueue.main.async { focused = true } }
        }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        func ease(_ x: Double) -> Double { let v = min(1, max(0, x)); return v * v * (3 - 2 * v) }
        let turn = ease(t / 0.45), grow = ease((t - 0.45) / 0.55)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * CGFloat(grow) }
        let mid = CGPoint(x: size.width / 2, y: size.height / 2)
        let r: CGFloat = 13
        let w = mix(2 * r, size.width), h = mix(2 * r, size.height)
        let box = CGRect(x: mid.x - w / 2, y: mid.y - h / 2, width: w, height: h)
        let lens = Path(roundedRect: box, cornerRadius: mix(r, 14))
        ctx.fill(lens, with: .color(Color.ink.opacity(0.08 * grow)))
        if grow < 1 { ctx.stroke(lens, with: .color(Color.ink.opacity(1 - grow)), lineWidth: 2.5) }
        // handle into cursor
        let angle = (45 + 180 * turn) * Double.pi / 180
        func on(_ d: CGFloat) -> CGPoint { CGPoint(x: mid.x + d * CGFloat(cos(angle)), y: mid.y + d * CGFloat(sin(angle))) }
        let a = on(r), b = on(r + 11)
        var line = Path()
        line.move(to: CGPoint(x: mix(b.x, 16), y: mix(b.y, mid.y - 11)))
        line.addLine(to: CGPoint(x: mix(a.x, 16), y: mix(a.y, mid.y + 11)))
        ctx.stroke(line, with: .color(Color.ink), style: StrokeStyle(lineWidth: mix(3, 2), lineCap: .round))
    }
}

/// A small snail creeping along the width as the song plays. Only a picture: it takes no touches.
struct SongSnail: View {
    let progress: () -> Double
    let crawling: Bool
    let shell: Color
    var body_: Color? = nil

    var body: some View {
        TimelineView(.animation(minimumInterval: crawling ? 1.0 / 20 : 1)) { tl in
            Canvas { ctx, size in
                let phase = crawling ? abs(sin(tl.date.timeIntervalSinceReferenceDate * Double.pi / 0.7)) : 0
                draw(ctx, size, CGFloat(phase))
            }
        }
        .frame(height: 16)
        .allowsHitTesting(false)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ phase: CGFloat) {
        let body = body_ ?? Color.ink.opacity(0.65)
        let length: CGFloat = 24
        let x = (size.width - length - 2) * CGFloat(min(1, max(0, progress())))
        let floor = size.height - 1
        func line(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat, _ c: Color) {
            var p = Path(); p.move(to: a); p.addLine(to: b)
            ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round))
        }
        func dot(_ c: CGPoint, _ r: CGFloat, _ color: Color) {
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(color))
        }
        line(CGPoint(x: 0, y: floor), CGPoint(x: x + 4, y: floor), 1.5, body.opacity(0.3))          // its trail
        let head = x + length - 5 + phase * 2
        line(CGPoint(x: x + 2, y: floor - 1), CGPoint(x: head, y: floor - 1), 3, body)
        line(CGPoint(x: head - 2, y: floor - 2), CGPoint(x: head, y: floor - 7), 3.5, body)
        for lean in [CGFloat(-1), 3] {
            line(CGPoint(x: head, y: floor - 7), CGPoint(x: head + lean, y: floor - 11), 1, body)
            dot(CGPoint(x: head + lean, y: floor - 11), 1.2, body)
        }
        let c = CGPoint(x: x + 9, y: floor - 8)
        dot(c, 6.5, shell)
        var swirl = Path()
        for i in 0...36 {
            let a = Double(i) / 36 * 11, rad = 0.4 + Double(i) / 36 * 4.6
            let p = CGPoint(x: c.x + CGFloat(cos(a) * rad), y: c.y + CGFloat(sin(a) * rad))
            if i == 0 { swirl.move(to: p) } else { swirl.addLine(to: p) }
        }
        ctx.stroke(swirl, with: .color(body), lineWidth: 1)
    }
}

/// The snail for whatever is playing now.
struct PlayingSnail: View {
    let online: Bool
    var light = false
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var web: OnlinePlayer

    var body: some View {
        SongSnail(progress: {
            let pos: Double = online ? web.clock.position : player.clock.position
            let total: Double = online ? web.duration : player.duration
            return total > 0 ? pos / total : 0
        }, crawling: online ? web.playing : player.playing, shell: st.accentColor, body_: light ? .white : nil)
    }
}

/// On a cover: along its bottom edge, on a shade so it shows on any picture.
struct CoverSnail: View {
    var body: some View {
        PlayingSnail(online: false, light: true)
            .padding(.horizontal, 6).padding(.bottom, 3)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
    }
}
