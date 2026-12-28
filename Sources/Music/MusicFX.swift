import SwiftUI
import UIKit

// Effects ported from the Android app: ink transitions, arc menu, ferrofluid, ripples,
// the stretching action pill, the tucked-away action bar and the selection stack.

// MARK: - ink

/// A blob with a wobbling rim and tendrils, growing from `origin` (unit point). Used to reveal a new background.
struct InkBlob: Shape {
    var progress: CGFloat
    var origin: UnitPoint = .topTrailing
    var animatableData: CGFloat { get { progress } set { progress = newValue } }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.minX + rect.width * origin.x, y: rect.minY + rect.height * origin.y)
        let v = Double(progress)
        let swell = sin(Double.pi * min(max(v, 0), 1))
        let reach = Double(hypot(rect.width, rect.height)) * 1.15 * v
        for k in 0...180 {
            let a = Double(k) / 180 * 2 * Double.pi
            var r = 1 + swell * (0.13 * sin(a * 5 + v * 7) + 0.06 * sin(a * 13 - v * 11))
            for f in 0..<6 {
                var d = a - (Double(f) * 1.1 + 0.4)
                d = atan2(sin(d), cos(d))
                r += swell * (0.22 + 0.1 * Double(f % 3)) * exp(-(d * d) / 0.008)
            }
            let pt = CGPoint(x: c.x + CGFloat(cos(a) * reach * r), y: c.y + CGFloat(sin(a) * reach * r))
            if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// The wobbling front that creeps across between ∞ and its neighbour. `seen` = how much of ∞ shows.
struct InkFront: Shape {
    var seen: CGFloat
    var fromLeft: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = Double(rect.width), h = Double(rect.height)
        let s = Double(seen)
        if s >= 0.999 { p.addRect(rect); return p }
        let swell = sin(Double.pi * min(max(s, 0), 1))
        let phase = s * 9
        func edge(_ v: Double) -> Double {
            var x = -0.2 * w + s * 1.4 * w
            x += w * 0.07 * swell * (sin(v * 11 + phase) + 0.5 * sin(v * 27 - phase * 1.7))
            for (at, far) in [(0.13, 1.0), (0.38, 0.6), (0.64, 1.25), (0.87, 0.75)] {
                let d = (v - at - 0.02 * sin(phase + at * 20)) / 0.035
                x += w * 0.2 * far * swell * exp(-d * d)
            }
            return x
        }
        func mirror(_ x: Double) -> CGFloat { CGFloat(fromLeft ? x : w - x) }
        p.move(to: CGPoint(x: mirror(-w), y: 0))
        for k in 0...90 {
            let v = Double(k) / 90
            p.addLine(to: CGPoint(x: mirror(edge(v)), y: CGFloat(v * h)))
        }
        p.addLine(to: CGPoint(x: mirror(-w), y: CGFloat(h)))
        p.closeSubpath()
        return p
    }
}

/// Keeps ∞ and its neighbour still while swiping between them and lets ∞ creep across as ink.
struct InkPage: ViewModifier {
    let index: Int
    let inf: Int?

    func body(content: Content) -> some View {
        if let inf, abs(index - inf) <= 1 {
            GeometryReader { g in
                let x = g.frame(in: .scrollView).minX
                let w = max(g.size.width, 1)
                let isInf = index == inf
                let moving = abs(x) > 0.5 && abs(x) < w - 0.5
                // a neighbour only stays put when ∞ is the other half of the swipe
                let pinned = moving && (isInf || (index > inf ? x > 0 : x < 0))
                let seen = 1 - min(1, abs(x) / w)
                content
                    .background(isInf ? Color.black : Color.clear)
                    .mask {
                        if isInf && moving { InkFront(seen: seen, fromLeft: x < 0) } else { Rectangle() }
                    }
                    .offset(x: pinned ? -x : 0)
            }
        } else {
            content
        }
    }
}

// MARK: - arc menu

struct ArcTile: Identifiable {
    let id: String
    let icon: String
    let run: () -> Void
}

/// A quarter circle from the top-right corner with the choices fanned on two arcs and a ✕ at its centre.
struct ArcMenu: View {
    let tiles: [ArcTile]
    let close: () -> Void
    @State private var open = false
    @State private var turn: [Double] = [0, 0]            // inner and outer row
    @State private var grabbed: (row: Int, angle: Double, turn: Double)? = nil

    var body: some View {
        GeometryReader { g in
            let radius = min(360, min(g.size.width, g.size.height) - 24)
            ZStack(alignment: .topTrailing) {
                Color.black.opacity(open ? 0.18 : 0).ignoresSafeArea().onTapGesture { dismiss() }
                Circle().fill(.regularMaterial)
                    .frame(width: radius * 2, height: radius * 2)
                    .shadow(color: .black.opacity(0.25), radius: 18, y: 4)
                    .scaleEffect(open ? 1 : 0.05)
                    .offset(x: radius, y: -radius)
                ForEach(Array(tiles.enumerated()), id: \.element.id) { i, t in
                    tile(t, i, radius)
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.ink).frame(width: 56, height: 56)
                }
                .rotationEffect(.degrees(open ? 0 : -90))
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topTrailing)
            .simultaneousGesture(DragGesture(minimumDistance: 10)
                .onChanged { v in
                    let corner = CGPoint(x: g.size.width, y: 0)
                    func angle(_ p: CGPoint) -> Double { Double(atan2(p.y - corner.y, corner.x - p.x)) * 180 / Double.pi }
                    if grabbed == nil {
                        let d = hypot(v.startLocation.x - corner.x, v.startLocation.y - corner.y)
                        let row = d < radius * 0.64 ? 0 : 1
                        grabbed = (row, angle(v.startLocation), turn[row])
                    }
                    if let gr = grabbed { turn[gr.row] = gr.turn + angle(v.location) - gr.angle }
                }
                .onEnded { _ in grabbed = nil })
        }
        .onAppear { withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) { open = true } }
    }

    private func tile(_ t: ArcTile, _ i: Int, _ radius: CGFloat) -> some View {
        let inner = min(4, tiles.count)
        let first = i < inner
        let count = first ? inner : tiles.count - inner
        let k = first ? i : i - inner
        let from: Double = first ? 10 : 8
        var angle = from + (90 - 2 * from) * (count == 1 ? 0.5 : Double(k) / Double(count - 1))
        // turning the row carries its entries round; one that leaves the quarter comes back at the other end
        if count > 1 {
            let span = (90 - 2 * from) / Double(count - 1) * Double(count)
            var rel = (angle - from + turn[first ? 0 : 1]).truncatingRemainder(dividingBy: span)
            if rel < 0 { rel += span }
            angle = from + min(rel, 90 - 2 * from)
        }
        let a = (open ? angle : 0) * Double.pi / 180
        let dist = open ? radius * (first ? 0.47 : 0.82) : 0
        let size: CGFloat = 64
        return Button { dismiss(); t.run() } label: {
            VStack(spacing: 3) {
                Image(systemName: t.icon).font(.system(size: 21))
                Text(t.id).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(Color.ink).frame(width: size, height: 48)
        }
        .buttonStyle(SquishStyle())
        .opacity(open ? 1 : 0)
        .offset(x: size / 2 - CGFloat(cos(a)) * dist, y: CGFloat(sin(a)) * dist + 4)
        .animation(.spring(response: 0.45, dampingFraction: 0.72).delay(Double(i) * 0.03), value: open)
    }

    private func dismiss() {
        withAnimation(.easeIn(duration: 0.2)) { open = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { close() }
    }
}

// MARK: - ferrofluid

/// Magnetic liquid round the playing cover, throwing off a drop now and then.
struct FerroFluid: View {
    let cover: CGFloat

    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                draw(ctx, size, tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000))
            }
        }
        .frame(width: cover * 1.6, height: cover * 1.6)
        .allowsHitTesting(false)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let base = Double(cover) / 2
        let reach = 10.0
        func radius(_ a: Double) -> Double {
            let pull = 0.55 + 0.45 * cos(a - t * 1.3)
            let spikes = pow(abs(sin(a * 11 + t * 2.2)), 4) * pull
            let swell = 0.35 * sin(a * 3 - t * 2.9) + 0.2 * sin(a * 7 + t * 4.1)
            return base + reach * (0.25 + spikes + swell * pull)
        }
        func point(_ a: Double, _ r: Double) -> CGPoint { CGPoint(x: c.x + CGFloat(cos(a) * r), y: c.y + CGFloat(sin(a) * r)) }
        func dot(_ p: CGPoint, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: p.x - CGFloat(r), y: p.y - CGFloat(r), width: CGFloat(r * 2), height: CGFloat(r * 2))) }
        var blob = Path()
        for k in 0...220 {
            let a = 2 * Double.pi * Double(k) / 220
            if k == 0 { blob.move(to: point(a, radius(a))) } else { blob.addLine(to: point(a, radius(a))) }
        }
        blob.closeSubpath()
        let black = GraphicsContext.Shading.color(Color(red: 0.05, green: 0.05, blue: 0.06))
        let rim = GraphicsContext.Shading.color(.white.opacity(0.4))
        ctx.fill(blob, with: black)
        ctx.stroke(blob, with: rim, lineWidth: 1)
        for (k, drop) in [(3.1, -0.7), (4.7, 2.4)].enumerated() {
            let (every, start) = drop
            let cycle = (t + Double(k) * 1.7) / every
            let p = cycle.truncatingRemainder(dividingBy: 1) * every / 1.1
            if p >= 1 { continue }
            let a = start + Double(Int(cycle) % 7) * 0.9
            let out = sin(p * Double.pi)
            let from = radius(a) - 3
            let at = point(a, from + 26 * out)
            let r = 2.5 + 2 * (1 - out)
            if p < 0.18 || p > 0.82 {
                var neck = Path()
                neck.move(to: point(a, from)); neck.addLine(to: at)
                ctx.stroke(neck, with: black, style: StrokeStyle(lineWidth: CGFloat(r * 1.3), lineCap: .round))
            }
            ctx.fill(dot(at, r), with: black)
            ctx.fill(dot(CGPoint(x: at.x - CGFloat(r * 0.3), y: at.y - CGFloat(r * 0.3)), r * 0.3), with: rim)
        }
    }
}

// MARK: - ripples

/// One splash across a cover when it arrives in the middle of the orbit.
struct ArrivalRipple: ViewModifier {
    let active: Bool
    let size: CGFloat
    @State private var start: Date?

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: start == nil)) { tl in
            let age = start.map { tl.date.timeIntervalSince($0) } ?? 0
            let power = start == nil ? 0 : max(0, 1 - age / 1.4)
            content.layerEffect(
                ShaderLibrary.puRipple(.float2(CGSize(width: size, height: size)),
                                       .float2(CGPoint(x: size / 2, y: size / 2)),
                                       .float(Float(age)), .float(0), .float(Float(power * 7))),
                maxSampleOffset: CGSize(width: 16, height: 16), isEnabled: power > 0)
        }
        .onChange(of: active) { _, on in
            guard on else { start = nil; return }
            let now = Date()
            start = now
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.45) { if start == now { start = nil } }
        }
    }
}

// MARK: - stretching action pill

struct PillAction: Identifiable {
    let id: String          // the label
    let icon: String
    var tint: Color? = nil
    let run: () -> Void
}

final class RowStretch: ObservableObject {
    @Published var actions: [PillAction]? = nil
}

private struct RowStretchKey: EnvironmentKey { static let defaultValue: RowStretch? = nil }
extension EnvironmentValues {
    var rowStretch: RowStretch? {
        get { self[RowStretchKey.self] }
        set { self[RowStretchKey.self] = newValue }
    }
}

/// A row's ⋮. Inside a stretchable row it opens the pill; elsewhere (grid) it is an ordinary menu.
struct RowMenu: View {
    let actions: [PillAction]
    var side: CGFloat = 48
    @Environment(\.rowStretch) private var stretch

    var body: some View {
        if let stretch {
            Button { stretch.actions = actions } label: { dots }.buttonStyle(.plain)
        } else {
            Menu {
                ForEach(actions) { a in
                    Button(a.id, role: a.tint == nil ? nil : .destructive) { a.run() }
                }
            } label: { dots }
        }
    }

    private var dots: some View {
        Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(Color.ink.opacity(0.6))
            .frame(width: side, height: side).contentShape(Rectangle())
    }
}

/// The row steps left and a pill with the actions wipes across it.
struct Stretchable: ViewModifier {
    let lead: CGFloat
    @StateObject private var state = RowStretch()
    @State private var shown: [PillAction] = []

    func body(content: Content) -> some View {
        let open = state.actions != nil
        content
            .environment(\.rowStretch, state)
            .offset(x: open ? -32 : 0)
            .overlay(alignment: .leading) { pill(open).padding(.leading, lead).padding(.trailing, 8) }
            .animation(.spring(response: 0.42, dampingFraction: 0.8), value: open)
            .onReceive(state.$actions) { a in if let a { shown = a } }
    }

    private func pill(_ open: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, a in
                button(a.id, a.icon, a.tint ?? Color.ink, i, open) { state.actions = nil; a.run() }
            }
            button("Close", "xmark", Color.ink, shown.count, open) { state.actions = nil }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Capsule().fill(.thickMaterial).shadow(color: .black.opacity(0.2), radius: 6))
        .mask(alignment: .leading) { Rectangle().padding(-12).scaleEffect(x: open ? 1 : 0, anchor: .leading) }
        .allowsHitTesting(open)
    }

    private func button(_ title: String, _ icon: String, _ tint: Color, _ i: Int, _ open: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 17))
                Text(title).font(.system(size: 10)).lineLimit(1)
            }
            .foregroundStyle(tint).frame(maxWidth: .infinity)
        }
        .buttonStyle(SquishStyle())
        .opacity(open ? 1 : 0)
        .offset(x: open ? 0 : -30)
        .animation(.spring(response: 0.4, dampingFraction: 0.75).delay(open ? Double(i) * 0.035 : 0), value: open)
    }
}

extension View {
    func stretchable(lead: CGFloat = 46) -> some View { modifier(Stretchable(lead: lead)) }
}

// MARK: - tucked-away Now Playing buttons

/// A grip that brings the extra buttons out; they leave again after a few seconds.
struct ActionDrawer<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var open = false
    @State private var stamp = 0

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.ink.opacity(0.28)).frame(width: open ? 20 : 44, height: 5)
                .frame(maxWidth: .infinity).frame(height: 28).contentShape(Rectangle())
                .onTapGesture { open.toggle() }
            if open {
                content()
                    .simultaneousGesture(TapGesture().onEnded { stamp += 1 })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .gesture(DragGesture(minimumDistance: 12).onEnded { v in
            if v.translation.height < -16 { open = true } else if v.translation.height > 16 { open = false }
        })
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: open)
        .task(id: "\(open)-\(stamp)") {
            guard open else { return }
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if !Task.isCancelled { open = false }
        }
    }
}

/// Double tap the playing cover to favourite it: a heart floats up.
struct HeartOnDoubleTap: ViewModifier {
    let trigger: Int
    @State private var t: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .overlay {
                if t < 1 {
                    Image(systemName: "heart.fill").font(.system(size: 96)).foregroundStyle(Color(red: 1, green: 0.36, blue: 0.48))
                        .scaleEffect(0.5 + min(t * 3, 0.7)).offset(y: -90 * t * t).opacity(Double(min(1, (1 - t) * 2)))
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: trigger) { _, v in
                guard v > 0 else { return }
                t = 0
                withAnimation(.easeOut(duration: 0.8)) { t = 1 }
            }
    }
}

// MARK: - selection stack

/// Picked covers gathered into one fanned stack with a count badge.
struct SelectionStack: View {
    @ObservedObject private var sel = SelectionState.shared
    let accent: Color

    var body: some View {
        ZStack {
            if sel.count > 2 { plate(-9) }
            if sel.count > 1 { plate(7) }
            top
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(accent, lineWidth: 2))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .overlay(alignment: .topTrailing) {
            Text("\(sel.count)").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                .contentTransition(.numericText())
                .frame(minWidth: 28, minHeight: 28).background(Circle().fill(accent)).offset(x: 10, y: -10)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.55), value: sel.count)
    }

    @ViewBuilder private var top: some View {
        if let s = sel.online.last {
            OnlineThumb(url: s.artwork, size: 72, corner: 10).id(s.id).transition(drop)
        } else if let s = sel.local.last {
            Thumb(song: s, size: 72, px: 160, corner: 10).id(s.id).transition(drop)
        }
    }

    private var drop: AnyTransition { .asymmetric(insertion: .offset(y: -90).combined(with: .scale(scale: 1.4)).combined(with: .opacity), removal: .opacity) }

    private func plate(_ turn: Double) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.thinMaterial)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(accent.opacity(0.75), lineWidth: 1.5))
            .frame(width: 88, height: 88).rotationEffect(.degrees(turn)).transition(.scale)
    }
}

// MARK: - swipe a setting to change it in place

struct SwipeChoices: ViewModifier {
    let choices: [(String, Bool, () -> Void)]
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .opacity(open ? 0 : 1)
            .overlay { if open { bar.transition(.move(edge: .leading).combined(with: .opacity)) } }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in
                if abs(v.translation.width) > 60 && abs(v.translation.width) > abs(v.translation.height) * 1.5 { open = true }
            })
            .animation(.spring(response: 0.4, dampingFraction: 0.75), value: open)
    }

    private var bar: some View {
        HStack(spacing: 4) {
            Button { open = false } label: { Image(systemName: "xmark").frame(width: 36, height: 36) }
            ForEach(Array(choices.enumerated()), id: \.offset) { _, c in
                Button { c.2(); open = false } label: {
                    Text(c.0).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Capsule().fill(c.1 ? Color.ink.opacity(0.2) : Color.clear))
                }
            }
        }
        .buttonStyle(SquishStyle())
        .foregroundStyle(Color.ink)
        .padding(4)
        .background(Capsule().fill(Color.ink.opacity(0.07)))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 16)
    }
}
