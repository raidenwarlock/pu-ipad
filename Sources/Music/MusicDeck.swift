import SwiftUI

/// Landscape Orbit, left side: the square cover with the turntable and its controls under it.
struct OrbitDeck: View {
    let song: Song
    let size: CGSize
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var clock: PlaybackClock
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @State private var seek: Double?

    var body: some View {
        let s = player.current ?? song
        let dur = player.duration * 1000
        let pos = seek ?? clock.position * 1000
        let cover = max(120, min(size.width - 40, size.height - 330))
        VStack(spacing: 10) {
            Thumb(song: s, size: cover, px: 800, corner: 24).onTapGesture { ui.push(.now) }
            NowPlayingCard(
                title: s.title, artist: s.artist,
                art: { d, corner in AnyView(Thumb(song: s, size: d, px: 128, corner: corner)) },
                playing: player.playing, positionMs: pos, durationMs: dur, accent: st.accentColor,
                shuffle: player.shuffle, repeatMode: player.repeatMode,
                onSeek: { f in seek = f * dur },
                onSeekDone: { if let v = seek { player.seek(to: v / 1000) }; seek = nil },
                onPrev: { player.prev() }, onToggle: { player.toggle() }, onNext: { player.next() },
                onShuffle: { player.toggleShuffle() }, onRepeat: { player.cycleRepeat() },
                onScrub: { d in seek = min(max(pos + d, 0), dur) },
                onScrubEnd: { if let v = seek { player.seek(to: v / 1000) }; seek = nil })
                .frame(maxWidth: min(size.width - 24, 520))
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Recently played as clusters: three big, then two small, one huge and four small round it.
struct RecentCluster<Cell: View>: View {
    let songs: [OnlineSong]
    @ViewBuilder let cell: (Int, OnlineSong, CGFloat) -> Cell

    // x, y of the cover's centre and its diameter, all as parts of the width
    private let spots: [(CGFloat, CGFloat, CGFloat)] = [
        (0.17, 0.15, 0.29), (0.50, 0.15, 0.29), (0.83, 0.15, 0.29),
        (0.32, 0.43, 0.17), (0.68, 0.43, 0.17), (0.50, 0.72, 0.39),
        (0.11, 0.58, 0.18), (0.89, 0.58, 0.18), (0.14, 0.86, 0.18), (0.86, 0.86, 0.18)]

    var body: some View {
        LazyVStack(spacing: 8) {
            ForEach(Array(stride(from: 0, to: songs.count, by: 10)), id: \.self) { start in
                let count = min(10, songs.count - start)
                let tall: CGFloat = count <= 3 ? 0.38 : count <= 5 ? 0.62 : 1.04
                Color.clear.aspectRatio(1 / tall, contentMode: .fit)
                    .overlay {
                        GeometryReader { g in
                            let w = g.size.width
                            ForEach(0 ..< count, id: \.self) { k in
                                let p = spots[k]
                                cell(start + k, songs[start + k], w * p.2)
                                    .position(x: w * p.0, y: w * p.1 + 20)
                            }
                        }
                    }
            }
        }
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
    }
}
