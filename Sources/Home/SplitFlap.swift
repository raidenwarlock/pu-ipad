import SwiftUI

/// Drives the flap animation clock. Only ticks while a flip is running.
final class FlapClock: ObservableObject {
    @Published var running = false
    var start = Date(timeIntervalSince1970: 0)
    private var work: DispatchWorkItem?

    func begin(totalMs: Double) {
        start = Date()
        running = true
        work?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.running = false }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + totalMs / 1000 + 0.15, execute: w)
    }
}

/// Port of Android's SplitFlapView: tiles flip through the charset until they land on the letter.
struct SplitFlapText: View {
    private static let charset: [Character] = Array(" ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz/")
    private static let stepMs: Double = 42
    private static let baseSteps = 10
    private static let extraSteps = 2
    private static let gap: CGFloat = 2.5

    let text: String
    var maxTile: CGFloat
    var sizeChars: Int
    var tapToReplay: Bool
    var color: Color
    var replay: Int

    @State private var phrase: String
    @State private var oldText: String? = nil
    @StateObject private var clock = FlapClock()

    init(_ text: String, maxTile: CGFloat = 20, sizeChars: Int = 0, tapToReplay: Bool = true,
         color: Color = PU.text, replay: Int = 0) {
        self.text = text
        self.maxTile = maxTile
        self.sizeChars = sizeChars
        self.tapToReplay = tapToReplay
        self.color = color
        self.replay = replay
        _phrase = State(initialValue: text)
    }

    private var tileCount: Int { max(phrase.count, oldText?.count ?? 0) }

    private func totalMs() -> Double {
        let n = max(tileCount, 1)
        return Double(Self.baseSteps + (n - 1) * Self.extraSteps) * Self.stepMs
    }

    var body: some View {
        let count = max(max(tileCount, sizeChars), 1)
        let natural = CGFloat(count) * maxTile + Self.gap * CGFloat(count - 1)
        TimelineView(.animation(minimumInterval: nil, paused: !clock.running)) { tl in
            Canvas { ctx, size in
                let elapsed = max(0, tl.date.timeIntervalSince(clock.start)) * 1000
                drawBoard(ctx, size: size, elapsed: elapsed)
            }
        }
        .frame(maxWidth: sizeChars > 0 ? natural : CGFloat.infinity, alignment: .leading)
        .frame(height: maxTile * 1.65 + 1)
        .contentShape(Rectangle())
        .onTapGesture {
            if tapToReplay { oldText = nil; clock.begin(totalMs: totalMs()) }
        }
        .onAppear { oldText = nil; clock.begin(totalMs: totalMs()) }
        .onChange(of: text) { _, new in
            if new != phrase {
                oldText = phrase
                phrase = new
                clock.begin(totalMs: totalMs())
            }
        }
        .onChange(of: replay) { _, _ in
            oldText = nil
            clock.begin(totalMs: totalMs())
        }
        .accessibilityElement()
        .accessibilityLabel(phrase)
    }

    // MARK: drawing

    private func target(_ ch: Character) -> Int {
        Self.charset.firstIndex(of: ch) ?? 0
    }

    private func drawBoard(_ ctx: GraphicsContext, size: CGSize, elapsed: Double) {
        let chars = Array(phrase)
        let olds: [Character]? = oldText.map { Array($0) }
        let n = max(chars.count, olds?.count ?? 0)
        if n == 0 { return }
        let count = max(max(n, sizeChars), 1)
        let cellW = min(maxTile, (size.width - Self.gap * CGFloat(count - 1)) / CGFloat(count))
        if cellW <= 0 { return }
        let cellH = cellW * 1.65
        let len = Self.charset.count
        let j = elapsed / Self.stepMs

        for i in 0..<n {
            let tgt: Int = i < chars.count ? target(chars[i]) : 0
            let steps = Self.baseSteps + i * Self.extraSteps
            let x = CGFloat(i) * (cellW + Self.gap)

            func charAt(_ k: Int) -> Character {
                if k == 0, let o = olds {
                    return i < o.count ? o[i] : " "
                }
                let idx = (((tgt - steps + k) % len) + len) % len
                return Self.charset[idx]
            }

            if j >= Double(steps) {
                let ch = charAt(steps)
                drawTile(ctx, x: x, w: cellW, h: cellH, new: ch, old: ch, f: -1)
            } else {
                let k = Int(floor(j))
                drawTile(ctx, x: x, w: cellW, h: cellH, new: charAt(k + 1), old: charAt(k), f: CGFloat(j - Double(k)))
            }
        }
    }

    private func drawTile(_ ctx: GraphicsContext, x: CGFloat, w: CGFloat, h: CGFloat, new: Character, old: Character, f: CGFloat) {
        var base = ctx
        base.translateBy(x: x, y: 0)
        let cy = h / 2
        if f < 0 {
            half(base, ch: new, upper: true, w: w, h: h, yScale: 1)
            half(base, ch: new, upper: false, w: w, h: h, yScale: 1)
        } else if f < 0.5 {
            half(base, ch: old, upper: false, w: w, h: h, yScale: 1)
            half(base, ch: old, upper: true, w: w, h: h, yScale: max(0.0001, 1 - 2 * f))
        } else {
            half(base, ch: new, upper: true, w: w, h: h, yScale: 1)
            half(base, ch: new, upper: false, w: w, h: h, yScale: max(0.0001, (f - 0.5) * 2))
        }
        if new != " " || old != " " {
            base.fill(Path(CGRect(x: 0, y: cy - 0.4, width: w, height: 0.8)), with: .color(Color.white.opacity(0.13)))
        }
    }

    private func half(_ ctx: GraphicsContext, ch: Character, upper: Bool, w: CGFloat, h: CGFloat, yScale: CGFloat) {
        if ch == " " { return }
        var l = ctx
        let cy = h / 2
        l.translateBy(x: 0, y: cy)
        l.scaleBy(x: 1, y: yScale)
        l.translateBy(x: 0, y: -cy)
        let clip = upper
            ? CGRect(x: 0, y: 0, width: w, height: cy)
            : CGRect(x: 0, y: cy, width: w, height: h - cy)
        l.clip(to: Path(clip))
        let t = Text(String(ch)).font(.system(size: h * 0.6, weight: .bold, design: .monospaced)).foregroundColor(color)
        l.draw(l.resolve(t), at: CGPoint(x: w / 2, y: cy), anchor: .center)
    }
}
