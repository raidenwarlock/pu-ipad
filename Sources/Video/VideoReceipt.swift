import SwiftUI
import UIKit

// The Video page's Local History: the paper receipt, and the rows / tiles of the full history list.

// MARK: - paper shape and shadow

/// Receipt paper: straight sides, and a zig-zag edge at the top (where it tears off the printer) and at the tip.
/// The curl toward you is not in the outline; it is in the shading and in the shadow, which gets bigger toward the
/// tip because the tip is lifted away from the page.
struct TornShape: Shape {
    func path(in rect: CGRect) -> Path {
        let t: CGFloat = 6
        let w = rect.width, h = rect.height
        let n = max(Int(w / (t * 1.6)), 2)
        let tw = w / CGFloat(n)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: t))
        for i in 0..<n {                                                  // top zig-zag
            p.addLine(to: CGPoint(x: CGFloat(i) * tw + tw / 2, y: 0))
            p.addLine(to: CGPoint(x: CGFloat(i + 1) * tw, y: t))
        }
        p.addLine(to: CGPoint(x: w, y: h - t))
        var i = n
        while i >= 1 {                                                    // bottom zig-zag
            p.addLine(to: CGPoint(x: CGFloat(i) * tw - tw / 2, y: h))
            p.addLine(to: CGPoint(x: CGFloat(i - 1) * tw, y: h - t))
            i -= 1
        }
        p.closeSubpath()
        return p
    }
}

/// Soft drop shadow that follows the receipt's real outline. The tip is lifted off the page, so its shadow is larger.
private struct ReceiptShadow: View {
    private let ink = Color(hex: 0x2A2218)
    var body: some View {
        GeometryReader { g in
            ZStack {
                // tight contact shadow right under the paper
                TornShape().fill(ink.opacity(0.22)).offset(x: 1.5, y: 3)
                // wider, fainter falloff
                ForEach(1..<7, id: \.self) { i in
                    TornShape().stroke(ink.opacity(0.055), style: StrokeStyle(lineWidth: CGFloat(i) * 3.2, lineJoin: .round))
                        .offset(x: 2.5, y: 6)
                }
                // lifted tip: a second, further-away shadow that only shows under the lower part of the paper
                ZStack {
                    TornShape().fill(ink.opacity(0.14)).offset(x: 3, y: 12)
                    ForEach(1..<5, id: \.self) { i in
                        TornShape().stroke(ink.opacity(0.04), style: StrokeStyle(lineWidth: CGFloat(i) * 4, lineJoin: .round))
                            .offset(x: 3, y: 14)
                    }
                }
                .mask(alignment: .bottom) {
                    Rectangle().frame(height: max(g.size.height * 0.55 + 40, 0)).offset(y: 40)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - receipt pieces

let receiptHead: CGFloat = 58      // "HISTORY" block
let receiptRow: CGFloat = 28       // one video name
let receiptFoot: CGFloat = 112     // barcode block + torn edge
let receiptFirst = 3               // names printed first
let receiptStep = 6                // names added by each "VIEW MORE"

private struct DashedRule: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 0, y: 0.5))
            p.addLine(to: CGPoint(x: size.width, y: 0.5))
            ctx.stroke(p, with: .color(VP.receiptSoft), style: StrokeStyle(lineWidth: 0.9, dash: [7, 5]))
        }
        .frame(height: 1)
    }
}

/// A made-up barcode with made-up digits; tapping it prints more of the history.
private struct FakeBarcode: View {
    let seed: Int
    let enabled: Bool
    let onTap: () -> Void

    var body: some View {
        var r1 = SeededRandom(seed &* 7919 &+ 13)
        var units: [Int] = []
        for _ in 0..<58 { units.append(1 + r1.int(3)) }
        var r2 = SeededRandom(seed &* 104729 &+ 5)
        var digits: [String] = []
        for _ in 0..<9 { digits.append(String(r2.int(10))) }
        let digitText = digits.joined(separator: " ")
        let bars: [Int] = units
        return VStack(spacing: 4) {
            Canvas { ctx, size in
                let total = CGFloat(bars.reduce(0, +))
                let u = size.width / total
                var x: CGFloat = 0
                for (i, w) in bars.enumerated() {
                    if i % 2 == 0 {
                        ctx.fill(Path(CGRect(x: x, y: 0, width: CGFloat(w) * u, height: size.height)), with: .color(VP.tones[3]))
                    }
                    x += CGFloat(w) * u
                }
            }
            .frame(width: 190, height: 46)
            Text(digitText).font(VP.mono(11)).tracking(2).foregroundStyle(VP.tones[0])
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { if enabled { onTap() } }
    }
}

private struct ReceiptRowView: View {
    let item: HistoryItem
    let tone: Color
    let onPlay: () -> Void
    let onRemove: () -> Void
    @State private var menu = false

    var body: some View {
        HStack {
            Text(item.title.isEmpty ? "Video" : item.title)
                .font(VP.mono(13)).foregroundStyle(tone).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(height: receiptRow)
        .contentShape(Rectangle())
        .onTapGesture { onPlay() }
        .onLongPressGesture(minimumDuration: 0.45) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            menu = true
        }
        .confirmationDialog(item.title, isPresented: $menu, titleVisibility: .hidden) {
            Button("Remove from history", role: .destructive) { onRemove() }
        }
    }
}

// MARK: - the printer

/// Local History as a printed receipt that floats OVER the page (nothing underneath moves). A little printer at the
/// top feeds the paper out slowly when the page opens. Tap a name to play it, tap the barcode ("VIEW MORE") to feed
/// out more, long-press a name to remove it. Pull the paper down to tear it off: it falls away and the page is free.
/// It comes back the next time the page is opened.
///
/// [sheetW] is the paper width (the printer is 28 wider). In landscape the page passes a narrower sheet and puts the
/// printer at the side; [onSwapSide] then adds a tiny arrow on the printer to move it to the other side.
struct ReceiptOverlay: View {
    let history: [HistoryItem]
    @Binding var shown: Int
    @Binding var savedH: CGFloat
    let sheetW: CGFloat
    var onSwapSide: (() -> Void)? = nil
    let onPlay: (HistoryItem) -> Void
    let onRemove: (HistoryItem) -> Void
    let onTorn: () -> Void

    @State private var revealed: CGFloat
    @State private var dragY: CGFloat = 0
    @State private var lastDrag: CGFloat = 0
    @State private var rot: Double = 0
    @State private var fade: Double = 1
    @State private var printerUp: CGFloat = 0
    @State private var tearing = false

    init(history: [HistoryItem], shown: Binding<Int>, savedH: Binding<CGFloat>, sheetW: CGFloat,
         onSwapSide: (() -> Void)? = nil,
         onPlay: @escaping (HistoryItem) -> Void, onRemove: @escaping (HistoryItem) -> Void, onTorn: @escaping () -> Void) {
        self.history = history
        self._shown = shown
        self._savedH = savedH
        self.sheetW = sheetW
        self.onSwapSide = onSwapSide
        self.onPlay = onPlay
        self.onRemove = onRemove
        self.onTorn = onTorn
        self._revealed = State(initialValue: savedH.wrappedValue)
    }

    private var n: Int { min(shown, history.count) }
    private var more: Bool { history.count > n }
    private var fullH: CGFloat { receiptHead + CGFloat(n) * receiptRow + receiptFoot }
    private let tearAt: CGFloat = 72

    var body: some View {
        ZStack(alignment: .top) {
            paper.padding(.top, 16)
            // shadow the printer throws on the paper
            LinearGradient(colors: [Color.black.opacity(0.22), Color.clear], startPoint: .top, endPoint: .bottom)
                .frame(width: sheetW, height: 14)
                .padding(.top, 28)
                .opacity(Double(min(max(1 - dragY / 80, 0), 1)))
                .allowsHitTesting(false)
            printer
        }
        .frame(width: sheetW + 28, alignment: .top)
        .offset(y: -printerUp * 70)
        .opacity(Double(1 - printerUp))
        .task(id: fullH) { await printTo(fullH) }
    }

    // MARK: paper

    private var content: some View {
        let rows = Array(history.prefix(n))
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("HISTORY").font(VP.mono(22, .heavy)).tracking(5).foregroundStyle(VP.receiptInk)
                DashedRule().padding(.top, 8).padding(.horizontal, 18)
                Spacer(minLength: 0)
            }
            .frame(width: sheetW, height: receiptHead)
            ForEach(Array(rows.enumerated()), id: \.element.uri) { i, h in
                ReceiptRowView(item: h, tone: VP.tones[i % VP.tones.count],
                               onPlay: { if !tearing { onPlay(h) } }, onRemove: { onRemove(h) })
                    .frame(width: sheetW)
            }
            VStack(spacing: 0) {
                DashedRule().padding(.horizontal, 18)
                FakeBarcode(seed: n, enabled: more) { if !tearing { shown = n + receiptStep } }
                    .padding(.top, 10)
                Spacer(minLength: 0)
            }
            .frame(width: sheetW, height: receiptFoot)
        }
        .frame(width: sheetW, height: fullH, alignment: .top)
    }

    private var paper: some View {
        let h = max(revealed, 0)
        let window = content
            .offset(y: h - fullH)                                  // the paper's tip stays at the bottom edge
            .frame(width: sheetW, height: h, alignment: .top)
            .background(VP.paper)
            .overlay {
                // curl toward you: shadow under the slot, body, a highlight where the paper rolls toward the viewer,
                // then the darker underside right at the tip
                LinearGradient(stops: [
                    .init(color: Color.black.opacity(0.22), location: 0),
                    .init(color: Color.black.opacity(0.04), location: 0.11),
                    .init(color: Color.white.opacity(0.08), location: 0.40),
                    .init(color: Color.black.opacity(0.02), location: 0.68),
                    .init(color: Color.white.opacity(0.16), location: 0.84),
                    .init(color: Color.black.opacity(0.10), location: 0.94),
                    .init(color: Color.black.opacity(0.22), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            }
            .clipShape(TornShape())
            .background { ReceiptShadow() }
            .contentShape(TornShape())
            .gesture(pull)
        return window
            .frame(width: sheetW, height: h + 28, alignment: .top)
            .rotationEffect(.degrees(rot), anchor: UnitPoint(x: 0.5, y: 0.15))
            .offset(y: dragY)
            .opacity(fade)
    }

    // MARK: printer

    private var printer: some View {
        let printing = revealed < fullH - 0.5
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0x2E2E33), Color(hex: 0x131316)], startPoint: .top, endPoint: .bottom))
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: 2).fill(Color.black).frame(height: 4)
                    .padding(.horizontal, 14).padding(.bottom, 5)
            }
            HStack {
                if let swap = onSwapSide {
                    Button(action: swap) {
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.45)).frame(width: 34, height: 28)
                    }
                    .buttonStyle(.plain).padding(.leading, 6)
                }
                Spacer(minLength: 0)
                Circle().fill(printing ? Color(hex: 0xFF3B30) : Color(hex: 0x3DDC84)).frame(width: 6, height: 6)
                    .padding(.trailing, 16).offset(y: -3)
            }
        }
        .frame(width: sheetW + 28, height: 28)
        .shadow(color: Color.black.opacity(0.35), radius: 4, x: 0, y: 3)
        .contentShape(Rectangle())
    }

    // MARK: printing

    /// Thermal-printer feel: short jerks of paper with little pauses in between, now and then a longer hiccup.
    @MainActor private func printTo(_ target: CGFloat) async {
        if target < revealed - 0.5 {
            withAnimation(.easeInOut(duration: 0.3)) { revealed = target }       // shrinking (a name was removed)
            try? await Task.sleep(nanoseconds: 300_000_000)
        } else {
            while revealed < target - 0.5 {
                if Task.isCancelled { return }
                let step = min(CGFloat.random(in: 10...38), target - revealed)
                let dur = max(Double(step) * 1.2, 16) / 1000
                withAnimation(.linear(duration: dur)) { revealed += step }
                try? await Task.sleep(nanoseconds: UInt64(dur * 1_000_000_000))
                if revealed < target - 0.5 {
                    let hiccup = Double.random(in: 0..<1) < 0.12
                    let pause: UInt64 = hiccup ? UInt64(90 + Int.random(in: 0..<110)) : UInt64(8 + Int.random(in: 0..<40))
                    try? await Task.sleep(nanoseconds: pause * 1_000_000)
                }
            }
        }
        if !Task.isCancelled { savedH = target }
    }

    // MARK: tearing

    private var pull: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { v in
                if tearing { return }
                let dy = v.translation.height - lastDrag
                lastDrag = v.translation.height
                dragY = max(dragY + dy, 0)
            }
            .onEnded { _ in
                lastDrag = 0
                if tearing { return }
                if dragY > tearAt { tear() }
                else { withAnimation(.spring(response: 0.38, dampingFraction: 0.6)) { dragY = 0 } }
            }
    }

    private func tear() {
        if tearing { return }
        tearing = true
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        let dir: Double = Bool.random() ? 1 : -1
        let screenH = UIScreen.main.bounds.height
        withAnimation(.timingCurve(0.4, 0, 1, 1, duration: 0.95)) {
            rot = 14 * dir
            dragY += screenH
        }
        withAnimation(.easeInOut(duration: 0.55).delay(0.45)) { fade = 0 }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 950_000_000)
            withAnimation(.easeInOut(duration: 0.32)) { printerUp = 1 }
            try? await Task.sleep(nanoseconds: 330_000_000)
            onTorn()
        }
    }
}

// MARK: - full history list (grid cell / row) and thumbnails

struct HistoryThumb: View {
    let item: HistoryItem
    let url: URL?
    @State private var img: UIImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VP.surface
            if let img {
                Image(uiImage: img).resizable().scaledToFill()
            }
            if item.durationMs > 0 {
                Text(fmtDuration(item.durationMs)).font(.system(size: 11)).foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.69)))
                    .padding(.trailing, 4).padding(.bottom, 6)
            }
            let p = item.progress
            if p > 0 {
                GeometryReader { g in
                    VStack { Spacer(minLength: 0)
                        HStack { Rectangle().fill(VP.teal).frame(width: g.size.width * CGFloat(p), height: 3); Spacer(minLength: 0) }
                    }
                }
            }
        }
        .clipped()
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(VP.ink.opacity(0.8), lineWidth: 1.5))
        .task(id: item.uri) {
            guard let url else { return }
            img = VideoThumbs.peek(item.uri)
            if img == nil { img = await VideoThumbs.load(key: item.uri, url: url, scoped: item.libRel == nil, bookmark: item.bookmark) }
        }
    }
}

struct HistoryGridCell: View {
    let item: HistoryItem
    let url: URL?
    let onPlay: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { HistoryThumb(item: item, url: url) }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .topTrailing) {
                    Menu {
                        Text(item.title.isEmpty ? "Video" : item.title)
                        Button("Remove from history", role: .destructive, action: onRemove)
                    } label: {
                        Text("\u{22EE}").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .background(Capsule().fill(Color.black.opacity(0.5)))
                            .frame(width: 40, height: 36)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onPlay)
            Text(item.title.isEmpty ? "Video" : item.title).font(VP.mono(12)).foregroundStyle(VP.tone(for: item.title))
                .lineLimit(2).padding(.top, 6).padding(.horizontal, 2)
            Text(item.progress > 0 ? "Resume at \(fmtDuration(item.positionMs))" : "Played")
                .font(VP.mono(11)).foregroundStyle(VP.pageSub).padding(.leading, 2)
        }
    }
}

struct HistoryRow: View {
    let item: HistoryItem
    let url: URL?
    let onPlay: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            HistoryThumb(item: item, url: url)
                .frame(width: 124, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title.isEmpty ? "Video" : item.title).font(VP.mono(13)).foregroundStyle(VP.tone(for: item.title)).lineLimit(2)
                Text(item.progress > 0 ? "Resume at \(fmtDuration(item.positionMs))" : "Played")
                    .font(VP.mono(11)).foregroundStyle(VP.pageSub)
            }
            .padding(.leading, 14)
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(VP.ink)
                    .frame(width: 40, height: 40).contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
    }
}
