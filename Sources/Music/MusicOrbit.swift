import SwiftUI

extension Notification.Name { static let orbitTop = Notification.Name("pu.orbitTop"); static let orbitSwipe = Notification.Name("pu.orbitSwipe") }

/// Songs on a looping arc; the middle one sits in a pill.
struct OrbitView: View {
    let list: [Song]
    @EnvironmentObject var player: MusicPlayer
    @State private var pos: CGFloat = 0
    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let shown: CGFloat = wide ? 3 : 7
            let step = geo.size.height / shown
            OrbitRing(pos: pos, list: list, size: geo.size, step: step, wide: wide, turn: turn)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture()
                    .onChanged { v in
                        if dragStart == nil { if abs(v.translation.width) > abs(v.translation.height) { return }; dragStart = pos }
                        pos = dragStart! - v.translation.height / step
                    }
                    .onEnded { v in
                        // a sideways swipe on the deck side (landscape) still changes tab
                        if wide && dragStart == nil && v.startLocation.x < geo.size.width - 540 && abs(v.translation.width) > 60 {
                            NotificationCenter.default.post(name: .orbitSwipe, object: v.translation.width < 0 ? 1 : -1)
                        }
                        guard let from = dragStart else { return }
                        let end = from - v.predictedEndTranslation.height / step
                        dragStart = nil
                        withAnimation(.spring(response: 0.6, dampingFraction: 0.85)) { pos = end.rounded() }
                    })
        }
        .clipped()
        .onAppear { if let i = currentIndex { DispatchQueue.main.async { turn(to: i) } } }
        .onChange(of: player.current?.id) { _, _ in if let i = currentIndex { turn(to: i) } }
        .onReceive(NotificationCenter.default.publisher(for: .orbitTop)) { _ in turn(to: 0) }
    }

    private var currentIndex: Int? { list.firstIndex { $0.id == player.current?.id } }

    /// Shortest way round the loop.
    private func turn(to i: Int) {
        let n = CGFloat(list.count)
        let delta = (CGFloat(i) - pos).remainder(dividingBy: n)
        withAnimation(.spring(response: 0.7, dampingFraction: 0.86)) { pos = (pos + delta).rounded() }
    }
}

private struct OrbitRing: View, Animatable {
    var pos: CGFloat
    let list: [Song]
    let size: CGSize
    let step: CGFloat
    let wide: Bool
    let turn: (Int) -> Void
    var animatableData: CGFloat { get { pos } set { pos = newValue } }

    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var ui: MusicUI
    @ObservedObject var sel = SelectionState.shared
    @EnvironmentObject var st: MusicSettings

    var body: some View {
        let cover = min(step * 0.82, wide ? 130 : 160)
        let pill = wide ? min(size.width - 40, 520) : size.width - 48
        let left: CGFloat = wide ? size.width - pill - 12 : 36
        let base = Int(pos.rounded())
        let radius = size.height * (wide ? 0.95 : 0.47)
        ZStack {
            if wide, let s = list.indices.contains(wrap(base)) ? list[wrap(base)] : nil {
                if left > 300 {
                    OrbitDeck(song: s, size: CGSize(width: left, height: size.height))
                        .position(x: left / 2, y: size.height / 2)
                }
            }
            ForEach(base - 4 ... base + 4, id: \.self) { k in
                let s = list[wrap(k)]
                let d = CGFloat(k) - pos
                let angle = d * step / radius
                let centre = abs(d) < 0.5
                let fade = max(0, min(1, (size.height / step / 2 + (wide ? 0.8 : 0.3) - abs(d)) / 1.5))
                row(s, index: wrap(k), centre: centre, cover: cover, width: pill)
                    .rotationEffect(.radians(-Double(angle)), anchor: UnitPoint(x: cover / 2 / pill, y: 0.5))
                    .opacity(Double(fade))
                    .position(x: left + pill / 2 + radius * (1 - cos(angle)), y: size.height / 2 + radius * sin(angle))
                    .zIndex(centre ? 1 : 0)
            }
        }
    }

    private func wrap(_ k: Int) -> Int { ((k % list.count) + list.count) % list.count }

    private func row(_ s: Song, index: Int, centre: Bool, cover: CGFloat, width: CGFloat) -> some View {
        let current = player.current?.id == s.id
        let tint: Color = current ? Color.green : index == 0 ? .red : Color.ink
        return HStack(spacing: 14) {
            Thumb(song: s, size: cover, px: 256, corner: cover / 2)
                .overlay(Circle().stroke(st.bgMode == 1 ? AnyShapeStyle(Color.white.opacity(0.25)) : AnyShapeStyle(.ultraThinMaterial), lineWidth: 4))
                .overlay { if sel.on { SelectDot(picked: sel.has(s)) } }
                .onTapGesture { if sel.on { sel.toggle(s) } else if centre { ui.push(.now) } else { turn(index) } }
            VStack(alignment: .leading, spacing: 2) {
                Group { if centre { MarqueeText(text: s.title) } else { Text(s.title) } }
                    .font(.system(size: 19, weight: .semibold)).foregroundStyle(tint)
                Text(s.artist).font(.system(size: 15)).foregroundStyle(Color.ink.opacity(0.55))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if centre {
                Button(current && player.playing ? "Pause" : "Play") {
                    if current { player.toggle() } else { player.playList(list, start: index) }
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(Color.ink)
                SongMenu(song: s)
            }
        }
        .frame(width: centre || wide ? width : width * 0.72, height: cover, alignment: .leading)
        .frame(width: width, alignment: .leading)
        .background(alignment: .trailing) {
            // fades out before it reaches the cover, so no rounded left end shows
            if centre {
                Capsule().fill(.ultraThinMaterial)
                    .overlay(Capsule().stroke(.white.opacity(st.bgMode == 1 ? 0 : 0.3), lineWidth: 1.5))
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0.12), .init(color: .black, location: 0.4)], startPoint: .leading, endPoint: .trailing))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if sel.on { sel.toggle(s) } else { turn(index) } }
        .onLongPressGesture(minimumDuration: 0.4) { if !sel.on { sel.begin(s) } }
    }
}
