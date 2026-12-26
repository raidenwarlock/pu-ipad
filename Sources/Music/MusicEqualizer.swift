import SwiftUI

/// Preset chips, a curve you drag, and two dials.
struct EqualizerScreen: View {
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @AppStorage("music_eq_mine") private var mine = ""          // "a,b,c,d,e"
    @AppStorage("music_eq_mine_name") private var mineName = "My mix"
    @State private var active: Int? = nil
    @State private var held: [Float]? = nil                     // the real curve while comparing with flat
    @State private var renaming = false
    @State private var typed = ""

    private var saved: [Float] { mine.split(separator: ",").compactMap { Float($0) } }

    var body: some View {
        VStack(spacing: 0) {
            MusicTopBar("Equalizer")
            chips
            GeometryReader { g in curve(g.size) }.padding(.horizontal, 24)
            labels
            tools
            HStack(spacing: 56) {
                EqDial(label: "Bass", value: player.bass, accent: st.accentColor) { player.setBass($0) }
                EqDial(label: "3D", value: player.virt, accent: st.accentColor) { player.setVirt($0) }
            }
            .padding(.vertical, 16)
        }
        .onDisappear { release() }
        .alert("Rename mix", isPresented: $renaming) {
            TextField("Name", text: $typed)
            Button("Cancel", role: .cancel) {}
            Button("Save") { let n = typed.trimmingCharacters(in: .whitespaces); mineName = n.isEmpty ? "My mix" : n }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if saved.count == 5 {
                    chip(mineName, on: player.eqPreset < 0 && saved == player.eqLevels) { apply(saved) }
                        .contextMenu {
                            Button("Update to this curve") { keep(player.eqLevels) }
                            Button("Rename") { typed = mineName; renaming = true }
                            Button("Delete", role: .destructive) { mine = "" }
                        }
                }
                ForEach(Array(MusicPlayer.presets.enumerated()), id: \.offset) { i, p in
                    chip(p.0, on: player.eqPreset == i) {
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.65)) { player.setPreset(i) }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
    }

    private func chip(_ title: String, on: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.ink)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(Capsule().fill(on ? st.accentColor : Color.ink.opacity(0.08)))
        }
        .buttonStyle(SquishStyle())
    }

    private var tools: some View {
        HStack(spacing: 8) {
            chip("Flat", on: false) { apply([0, 0, 0, 0, 0]) }
            chip("Save mix", on: false) { keep(player.eqLevels) }
            Text("Hold to compare").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(Capsule().fill(held == nil ? Color.ink.opacity(0.08) : st.accentColor))
                .onLongPressGesture(minimumDuration: 60, maximumDistance: 60, perform: {}) { down in
                    if down { compare() } else { release() }
                }
        }
        .padding(.top, 8)
    }

    private func keep(_ v: [Float]) { mine = v.map { String($0) }.joined(separator: ",") }
    private func apply(_ v: [Float]) {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.65)) {
            for (i, l) in v.enumerated() { player.setBand(i, l) }
        }
    }
    private func compare() {
        guard held == nil else { return }
        held = player.eqLevels
        for i in 0..<5 { player.setBand(i, 0) }
    }
    private func release() {
        guard let h = held else { return }
        for (i, l) in h.enumerated() { player.setBand(i, l) }
        held = nil
    }

    private var labels: some View {
        HStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { b in
                VStack(spacing: 2) {
                    Text(String(format: "%+.1f", player.eqLevels[b])).font(.system(size: 14, weight: active == b ? .bold : .regular))
                    Text(MusicPlayer.eqLabels[b]).font(.system(size: 12)).opacity(0.65)
                }
                .foregroundStyle(active == b ? st.accentColor : Color.ink)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 24)
    }

    private func point(_ b: Int, _ size: CGSize) -> CGPoint {
        let h = size.height - 32
        return CGPoint(x: size.width * (CGFloat(b) + 0.5) / 5, y: 16 + CGFloat((12 - player.eqLevels[b]) / 24) * h)
    }

    private func curve(_ size: CGSize) -> some View {
        let pts = (0..<5).map { point($0, size) }
        return ZStack {
            Rectangle().fill(Color.ink.opacity(0.2)).frame(height: 1)
            EqLine(values: EqValues(player.eqLevels), closed: true)
                .fill(LinearGradient(colors: [st.accentColor.opacity(0.35), st.accentColor.opacity(0)], startPoint: .top, endPoint: .bottom))
            EqLine(values: EqValues(player.eqLevels), closed: false)
                .stroke(st.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            ForEach(0..<5, id: \.self) { b in
                Circle().fill(st.accentColor).frame(width: active == b ? 30 : 22, height: active == b ? 30 : 22)
                    .position(pts[b])
                    .onTapGesture(count: 2) { player.setBand(b, 0) }
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { v in
                let b = active ?? min(4, max(0, Int(v.startLocation.x / max(size.width, 1) * 5)))
                active = b
                var level = 12 - Float((v.location.y - 16) / max(size.height - 32, 1)) * 24
                if abs(level) < 0.6 { level = 0 }
                player.setBand(b, level)
            }
            .onEnded { _ in active = nil })
    }
}

/// Five animatable numbers, so the line springs to a new preset.
struct EqValues: VectorArithmetic {
    var v: [Double]
    init(_ f: [Float]) { v = f.map { Double($0) } }
    init(raw: [Double]) { v = raw }
    static var zero: EqValues { EqValues(raw: [0, 0, 0, 0, 0]) }
    static func + (a: EqValues, b: EqValues) -> EqValues { EqValues(raw: zip(a.v, b.v).map { $0.0 + $0.1 }) }
    static func - (a: EqValues, b: EqValues) -> EqValues { EqValues(raw: zip(a.v, b.v).map { $0.0 - $0.1 }) }
    mutating func scale(by r: Double) { v = v.map { $0 * r } }
    var magnitudeSquared: Double { v.reduce(0) { $0 + $1 * $1 } }
}

struct EqLine: Shape {
    var values: EqValues
    let closed: Bool
    var animatableData: EqValues { get { values } set { values = newValue } }

    func path(in rect: CGRect) -> Path {
        let h = rect.height - 32
        let pts = values.v.enumerated().map { i, l in
            CGPoint(x: rect.width * (CGFloat(i) + 0.5) / 5, y: 16 + CGFloat((12 - l) / 24) * h)
        }
        var p = Path()
        guard let first = pts.first, let last = pts.last else { return p }
        p.move(to: CGPoint(x: 0, y: first.y)); p.addLine(to: first)
        for i in 1..<pts.count {
            let a = pts[i - 1], z = pts[i]
            let mid = (a.x + z.x) / 2
            p.addCurve(to: z, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: z.y))
        }
        p.addLine(to: CGPoint(x: rect.width, y: last.y))
        if closed { p.addLine(to: CGPoint(x: rect.width, y: rect.height)); p.addLine(to: CGPoint(x: 0, y: rect.height)); p.closeSubpath() }
        return p
    }
}

/// Drag up or right for more.
struct EqDial: View {
    let label: String
    let value: Int
    let accent: Color
    let set: (Int) -> Void
    @State private var from: Int? = nil

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                arc(1).stroke(Color.ink.opacity(0.12), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                arc(CGFloat(value) / 100).stroke(accent, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                Text("\(value)").font(.system(size: 24, weight: .bold)).foregroundStyle(Color.ink)
            }
            .frame(width: 112, height: 112)
            .scaleEffect(from == nil ? 1 : 1.08)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { v in
                    let start = from ?? value
                    from = start
                    let moved = Int((v.translation.width - v.translation.height) / 2.2)
                    set(min(100, max(0, start + moved)))
                }
                .onEnded { _ in from = nil })
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: from == nil)
            Text(label).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink.opacity(0.7))
        }
    }

    private func arc(_ f: CGFloat) -> some Shape {
        Circle().trim(from: 0, to: 0.75 * f).rotation(.degrees(135))
    }
}
