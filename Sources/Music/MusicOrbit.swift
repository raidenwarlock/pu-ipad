import SwiftUI

extension Notification.Name { static let orbitTop = Notification.Name("pu.orbitTop"); static let orbitSwipe = Notification.Name("pu.orbitSwipe") }

/// One song on the arc, whatever it is (a file on this iPad or an online song).
struct OrbitItem {
    let key: String
    let title: String
    let artist: String
    let art: (CGFloat) -> AnyView
    let menu: AnyView
    let picked: () -> Bool
    let toggleSel: () -> Void
    let beginSel: () -> Void
}

/// Songs on a looping arc; the middle one sits in a pill.
struct OrbitView: View {
    let list: [Song]
    @EnvironmentObject var player: MusicPlayer

    var body: some View {
        OrbitCore(
            items: list.map { s in
                OrbitItem(key: String(s.id), title: s.title, artist: s.artist,
                          art: { d in AnyView(Thumb(song: s, size: d, px: 256, corner: d / 2)) },
                          menu: AnyView(SongMenu(song: s)),
                          picked: { SelectionState.shared.has(s) },
                          toggleSel: { SelectionState.shared.toggle(s) },
                          beginSel: { SelectionState.shared.begin(s) })
            },
            currentKey: player.current.map { String($0.id) },
            playing: player.playing,
            onPlay: { player.playList(list, start: $0) },
            onToggle: { player.toggle() },
            deck: { i, size in AnyView(OrbitDeck(song: list[i], size: size)) })
    }
}

struct OrbitCore: View {
    let items: [OrbitItem]
    let currentKey: String?
    let playing: Bool
    let onPlay: (Int) -> Void
    let onToggle: () -> Void
    let deck: ((Int, CGSize) -> AnyView)?
    @State private var pos: CGFloat = 0
    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let shown: CGFloat = wide ? 5 : 7
            let step = geo.size.height / shown
            OrbitRing(pos: pos, items: items, currentKey: currentKey, playing: playing, onPlay: onPlay, onToggle: onToggle, deck: deck,
                      size: geo.size, step: step, wide: wide, turn: turn)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture()
                    .onChanged { v in
                        if dragStart == nil { if abs(v.translation.width) > abs(v.translation.height) { return }; dragStart = pos }
                        pos = dragStart! - v.translation.height / step
                    }
                    .onEnded { v in
                        guard let from = dragStart else { return }
                        let end = from - v.predictedEndTranslation.height / step
                        dragStart = nil
                        withAnimation(.spring(response: 0.6, dampingFraction: 0.85)) { pos = end.rounded() }
                    })
        }
        .clipped()
        .onAppear { if let i = currentIndex { DispatchQueue.main.async { turn(to: i) } } }
        .onChange(of: currentKey) { _, _ in if let i = currentIndex { turn(to: i) } }
        .onReceive(NotificationCenter.default.publisher(for: .orbitTop)) { _ in turn(to: 0) }
    }

    private var currentIndex: Int? { items.firstIndex { $0.key == currentKey } }

    /// Shortest way round the loop.
    private func turn(to i: Int) {
        let n = CGFloat(items.count)
        let delta = (CGFloat(i) - pos).remainder(dividingBy: n)
        withAnimation(.spring(response: 0.7, dampingFraction: 0.86)) { pos = (pos + delta).rounded() }
    }
}

private struct OrbitRing: View, Animatable {
    var pos: CGFloat
    let items: [OrbitItem]
    let currentKey: String?
    let playing: Bool
    let onPlay: (Int) -> Void
    let onToggle: () -> Void
    let deck: ((Int, CGSize) -> AnyView)?
    let size: CGSize
    let step: CGFloat
    let wide: Bool
    let turn: (Int) -> Void
    var animatableData: CGFloat { get { pos } set { pos = newValue } }
    @EnvironmentObject var ui: MusicUI
    @ObservedObject var sel = SelectionState.shared
    @EnvironmentObject var st: MusicSettings

    var body: some View {
        let cover = min(step * 0.82, wide ? 130 : 160)
        // the block hugs the right edge and is only as wide as it needs to be
        let pill = wide ? min(size.width - 40, 520) : min(size.width - 48, 620)
        let left: CGFloat = wide ? size.width - pill - 12 : max(24, size.width - pill - 28)
        let side = min(pill * 0.72, 300)
        let base = Int(pos.rounded())
        let radius = size.height * 0.47
        ZStack {
            if wide, left > 300 {
                let bi = wrap(base)
                Group {
                    if let deck { deck(bi, CGSize(width: left, height: size.height)) }
                    else { plainDeck(bi, width: left) }
                }
                .position(x: left / 2, y: size.height / 2)
            }
            ForEach(base - 4 ... base + 4, id: \.self) { k in
                let d = CGFloat(k) - pos
                let angle = d * step / radius
                let centre = abs(d) < 0.5
                let fade = max(0, min(1, (size.height / step / 2 + 0.3 - abs(d)) / 1.5))
                row(items[wrap(k)], index: wrap(k), centre: centre, cover: cover, width: pill, side: side)
                    .rotationEffect(.radians(-Double(angle)), anchor: UnitPoint(x: cover / 2 / pill, y: 0.5))
                    .opacity(Double(fade))
                    .position(x: left + pill / 2 + radius * (1 - cos(angle)), y: size.height / 2 + radius * sin(angle))
                    .zIndex(centre ? 1 : 0)
            }
        }
    }

    private func wrap(_ k: Int) -> Int { ((k % items.count) + items.count) % items.count }

    /// Landscape side for lists that have no full deck: the cover of the middle song.
    private func plainDeck(_ i: Int, width: CGFloat) -> some View {
        let it = items[i]
        let d = max(120, min(width - 40, size.height - 220))
        return VStack(spacing: 12) {
            it.art(d).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)).onTapGesture { ui.push(.now) }
            Text(it.title).font(.system(size: 20, weight: .bold)).foregroundStyle(Color.ink).lineLimit(1)
            Text(it.artist).font(.system(size: 15)).foregroundStyle(Color.ink.opacity(0.6)).lineLimit(1)
        }.frame(width: width)
    }

    private func row(_ s: OrbitItem, index: Int, centre: Bool, cover: CGFloat, width: CGFloat, side: CGFloat) -> some View {
        let current = currentKey == s.key
        let tint: Color = current ? Color.green : index == 0 ? .red : Color.ink
        return HStack(spacing: 14) {
            s.art(cover)
                .modifier(ArrivalRipple(active: centre, size: cover))
                .background { if current && playing { FerroFluid(cover: cover) } }
                .overlay(Circle().stroke(st.bgMode == 1 ? AnyShapeStyle(Color.white.opacity(0.25)) : AnyShapeStyle(st.bgMode == 3 ? Color.white : Color.white.opacity(0.25)), lineWidth: 4))
                .overlay { if sel.on { SelectDot(picked: s.picked()) } }
                .onTapGesture { if sel.on { s.toggleSel() } else if centre { ui.push(.now) } else { turn(index) } }
            VStack(alignment: .leading, spacing: 2) {
                Group { if centre { MarqueeText(text: s.title) } else { Text(s.title) } }
                    .font(.system(size: 19, weight: .semibold)).foregroundStyle(tint)
                Text(s.artist).font(.system(size: 15)).foregroundStyle(Color.ink.opacity(0.55))
                if centre && current { PlayingSnail(online: OnlinePlayer.shared.active) }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if centre {
                Button(current && playing ? "Pause" : "Play") {
                    if current { onToggle() } else { onPlay(index) }
                }
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink).padding(.horizontal, 16).padding(.vertical, 9).buttonStyle(.plain)
                s.menu
            }
        }
        .frame(width: centre ? width : side, height: cover, alignment: .leading)
        .frame(width: width, alignment: .leading)
        .background(alignment: .trailing) {
            // fades out before it reaches the cover, so no rounded left end shows
            if centre {
                Capsule().fill(.ultraThinMaterial)
                    .shadow(color: .black.opacity(st.bgMode == 3 ? 0.1 : 0), radius: 10, y: 3)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0.12), .init(color: .black, location: 0.4)], startPoint: .leading, endPoint: .trailing))
            }
        }
        .contentShape(Rectangle())
        .stretchable(lead: max(0, cover - 24))
        .onTapGesture { if sel.on { s.toggleSel() } else { turn(index) } }
        .onLongPressGesture(minimumDuration: 0.4) { if !sel.on { s.beginSel() } }
    }
}
