import SwiftUI
import UIKit

private let cardBg = Color(hex: 0x18181B)
private let cardBorder = Color(hex: 0x27272A)
private let muted = Color(hex: 0xA1A1AA)
private let faint = Color(hex: 0x71717A)

// MARK: - Now playing page

struct NowPlayingScreen: View {
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @EnvironmentObject var clock: PlaybackClock
    @EnvironmentObject var online: OnlinePlayer

    @State private var page: Int? = 0
    @State private var settleTask: Task<Void, Never>?
    @State private var realignTask: Task<Void, Never>?
    @State private var seeking = false
    @State private var seekVal: Double = 0
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var lyrics: LyricsState = .loading
    @State private var hearts = 0
    @State private var lyricDelay = 0
    @State private var lyricsReload = 0

    var body: some View {
        Group {
            if online.active && online.current != nil { OnlineNowPlayingView(clock: online.clock) }
            else if let s = player.current { content(s) } else { Color.clear.onAppear { ui.pop() } }
        }
    }

    private func content(_ s: Song) -> some View {
        let dur = max(player.duration > 0 ? player.duration * 1000 : Double(s.durationMs), 1)
        let pos = seeking ? seekVal : clock.position * 1000
        let accent = st.accentColor
        return GeometryReader { root in
        let land = root.size.width > root.size.height
        let split = land && UIDevice.current.userInterfaceIdiom == .pad && (showLyrics || showQueue)
        let header = VStack(spacing: 0) {
            HStack {
                Button { ui.pop() } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
                Spacer()
            }
            .foregroundStyle(Color.ink)

        }
        let card = NowPlayingCard(
                title: s.title, artist: s.artist,
                art: { size, corner in AnyView(Thumb(song: s, size: size, px: 128, corner: corner)) },
                playing: player.playing, positionMs: pos, durationMs: dur, accent: accent,
                shuffle: player.shuffle, repeatMode: player.repeatMode,
                onSeek: { f in seeking = true; seekVal = f * dur },
                onSeekDone: { player.seek(to: seekVal / 1000); seeking = false },
                onPrev: { player.prev() }, onToggle: { player.toggle() }, onNext: { player.next() },
                onShuffle: { player.toggleShuffle() }, onRepeat: { player.cycleRepeat() },
                onScrub: { d in
                    let base = seeking ? seekVal : clock.position * 1000
                    seeking = true
                    seekVal = min(max(base + d, 0), dur)
                },
                onScrubEnd: { if seeking { player.seek(to: seekVal / 1000); seeking = false } },
                rpmExtra: (showLyrics && isTimed) ? AnyView(DelayPill(delay: lyricDelay) { ms in
                    lyricDelay = min(max(ms, -10_000), 10_000); Lyrics.setDelay(s.id, lyricDelay)
                }) : nil
            )
        let actions = HStack {
                actionButton("gobackward") { player.skip(by: -st.ffSecs) }
                Spacer()
                HeartPop(on: st.isFav(s.id), tint: accent, off: .white.opacity(0.8)) { st.toggleFav(s.id) }
                Spacer()
                actionButton("list.bullet", tint: showQueue ? st.accentColor : .white) { toggleQueue(land) }
                Spacer()
                actionButton("timer", tint: player.sleepAt != nil ? accent : .white) { ui.sleepDlg = true }
                Spacer()
                actionButton("slider.vertical.3") { ui.push(.eq) }
                Spacer()
                actionButton("goforward") { player.skip(by: st.ffSecs) }
                Spacer()
                actionButton("trash", tint: Color(hex: 0xFF6B6B)) { ui.deleteAsk = s }
            }
        if split {
            HStack(spacing: 28) {
                VStack(spacing: 0) {
                    header
                    splitCover(s)
                    card.padding(.top, 4)
                    ActionDrawer { actions }.padding(.bottom, 12)
                }
                .frame(width: root.size.width * 0.44)
                rightPane(s)
            }
            .padding(.horizontal, 24)
        } else {
        VStack(spacing: 0) {
            header
            coverPager(s, land: land)
                .padding(.vertical, 8)

            card

            // landscape: a narrower tray, centred under the covers
            .frame(maxWidth: land ? min(560, root.size.width * 0.5) : .infinity)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)

            ActionDrawer { actions }.padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
        }
        }
        .onAppear { page = player.index; lyricDelay = Lyrics.delay(for: s.id) }
        .onChange(of: s.id) { _, _ in lyricDelay = Lyrics.delay(for: s.id); lyricsReload += 1 }
        .task(id: "\(s.id)-\(showLyrics)-\(lyricsReload)-\(st.lyricSources.count)") {
            guard showLyrics else { return }
            lyrics = .loading
            let src = st.lyricSources
            let first = await Lyrics.load(s, sources: src)
            lyrics = first
            if case .found(_, let synced) = first, !synced, let up = await Lyrics.upgrade(s, sources: src) { lyrics = up }
        }
    }

    private var isTimed: Bool { if case .found(_, let synced) = lyrics { return synced }; return false }

    private func toggleQueue(_ land: Bool) {
        if land && UIDevice.current.userInterfaceIdiom == .pad { showQueue.toggle(); if showQueue { showLyrics = false } }
        else { ui.push(.queue) }
    }

    /// Beside the lyrics or the queue: only the song that plays now.
    private func splitCover(_ s: Song) -> some View {
        GeometryReader { g in
            Thumb(song: s, size: max(min(g.size.width, g.size.height), 0), px: 600, corner: 20)
                .frame(width: g.size.width, height: g.size.height)
        }.padding(.vertical, 8)
    }

    private func rightPane(_ s: Song) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if showQueue { QueuePane() }
            else {
                LyricsPanel(song: s, posMs: Int(seeking ? seekVal : clock.position * 1000), state: lyrics, delay: lyricDelay,
                            reload: { lyricsReload += 1 }, onSeek: { ms in player.seek(to: Double(ms) / 1000) }, side: true)
            }
            SidePaneButtons(lyrics: $showLyrics, queue: $showQueue)
        }
        .padding(.top, 8).padding(.bottom, 12)
    }

    private func actionButton(_ name: String, tint: Color = .white, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 20)).foregroundStyle(tint).frame(width: 44, height: 44) }
    }

    // MARK: tilted cover carousel

    private func coverPager(_ s: Song, land: Bool) -> some View {
        GeometryReader { geo in
            // portrait: three covers; landscape: five (centre + two each side)
            let cover = land ? min(geo.size.height, geo.size.width / 4.3) : min(geo.size.width * 0.66, geo.size.height)
            ZStack(alignment: .topLeading) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(Array(player.queue.enumerated()), id: \.offset) { i, song in
                            Thumb(song: song, size: cover, px: 600, corner: 20)
                                .frame(width: cover, height: cover)
                                .padding(2).drawingGroup().padding(-2)     // smooths the tilted edges
                                .modifier(HeartOnDoubleTap(trigger: i == page ? hearts : 0))
                                .id(i)
                                .onTapGesture(count: 2) {
                                    guard i == page else { return }
                                    if !st.isFav(song.id) { st.toggleFav(song.id) }
                                    hearts += 1
                                }
                                .onTapGesture { if i != page { withAnimation { page = i } } }
                                .visualEffect { content, proxy in
                                    // v: 0 = centred, ±1 = the next cover, ±2 = the one after
                                    let mid = proxy.frame(in: .named("pager")).midX
                                    let v = Double((mid - geo.size.width / 2) / max(cover, 1))
                                    let a = min(abs(v), 1)
                                    let c = max(min(v, 1.5), -1.5)
                                    let far = max(0, min(abs(v), 2) - 1)
                                    return content
                                        .scaleEffect(CGFloat(1 - 0.22 * a))
                                        .rotation3DEffect(.degrees(-c * 34), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
                                        .rotationEffect(.degrees(c * 3))
                                        .offset(x: CGFloat(-c * Double(cover) * 0.2))
                                        .opacity(1 - 0.5 * a - 0.2 * far)
                                }
                                .zIndex(i == page ? 1 : 0)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, max((geo.size.width - cover) / 2, 0), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $page, anchor: .center)
                .id(land)                                           // a fresh scroll view per orientation
                .frame(width: geo.size.width, height: geo.size.height)
                .onChange(of: geo.size) { _, _ in realign() }       // after a turn, put the current cover back in the middle
                .onChange(of: page) { _, new in settle(new) }
                .onChange(of: player.index) { _, new in if page != new { withAnimation { page = new } } }

                if showLyrics {
                    LyricsPanel(song: s, posMs: Int(seeking ? seekVal : clock.position * 1000), state: lyrics, delay: lyricDelay,
                                reload: { lyricsReload += 1 }) { ms in player.seek(to: Double(ms) / 1000) }
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                // floating lyrics button, top left of the art area
                Button { showLyrics.toggle(); if showLyrics { showQueue = false } } label: {
                    Image(systemName: showLyrics ? "xmark" : "text.quote")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(showLyrics ? .black : Color.ink)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(showLyrics ? st.accentColor : Color.clear))
                }
                .padding(.top, 4)
            }
            .coordinateSpace(name: "pager")
        }
    }

    /// A turn changes the cover size and margins, but the scroll offset stays where it was, which centres the wrong cover.
    private func realign() {
        realignTask?.cancel()
        realignTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)       // wait until the turn animation has finished resizing
            guard !Task.isCancelled else { return }
            let target = page ?? player.index
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { page = nil }
            try? await Task.sleep(nanoseconds: 30_000_000)
            withTransaction(t) { page = target }
        }
    }

    /// Plays the cover you swiped to, once the swipe has settled.
    private func settle(_ new: Int?) {
        settleTask?.cancel()
        guard let new, new != player.index else { return }
        settleTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, page == new, new != player.index, player.queue.indices.contains(new) else { return }
            player.playAt(new)
        }
    }
}

// MARK: - Now playing for online songs (same page, same card)

extension OnlineSong {
    /// A stand-in Song so lyrics search can work for streamed songs too.
    var asSong: Song {
        Song(id: stableId(id), title: title, artist: artist, album: source, duration: duration,
             url: URL(string: stream) ?? URL(fileURLWithPath: "/"), added: Date(), folder: "")
    }
}

struct OnlineNowPlayingView: View {
    @ObservedObject var clock: PlaybackClock
    @EnvironmentObject var online: OnlinePlayer
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI

    @State private var page: Int? = 0
    @State private var settleTask: Task<Void, Never>?
    @State private var realignTask: Task<Void, Never>?
    @State private var seeking = false
    @State private var seekVal: Double = 0
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showVideo = false
    @State private var fullVideo = false
    @State private var lyrics: LyricsState = .loading
    @State private var lyricDelay = 0
    @State private var lyricsReload = 0

    var body: some View {
        Group {
            if let s = online.current { content(s) } else { Color.clear.onAppear { ui.pop() } }
        }
        .fullScreenCover(isPresented: $fullVideo) {
            OnlineVideoFull().environmentObject(online)
        }
        // the picture goes when you leave Now playing, and when there is none for the next song
        .onDisappear { if !fullVideo { showVideo = false } }
        .onChange(of: online.hasVideo) { _, v in if !v { showVideo = false; fullVideo = false } }
        .onChange(of: showVideo) { _, v in online.setPicture(v) }
        // minimise / lock: the picture goes, the sound carries on
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            showVideo = false; fullVideo = false
        }
    }

    private func content(_ s: OnlineSong) -> some View {
        let dur = max(online.duration > 0 ? online.duration * 1000 : s.duration * 1000, 1)
        let pos = seeking ? seekVal : clock.position * 1000
        // the real length reported by the player (a website's song has none in its list entry) makes the lyrics match better
        var proxy = s.asSong
        if online.duration > 0 { proxy.duration = online.duration }
        return GeometryReader { root in
        let land = root.size.width > root.size.height
        let split = land && UIDevice.current.userInterfaceIdiom == .pad && (showLyrics || showQueue)
        let header = VStack(spacing: 0) {
            HStack {
                Button { ui.pop() } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
                Spacer()
                if online.loading { PumaLoader(size: 22).padding(.trailing, 8) }
            }
            .foregroundStyle(Color.ink)
        }
        let notes = VStack(spacing: 0) {
            if online.adsSkipped > 0 {
                Text("\(online.adsSkipped) ad\(online.adsSkipped == 1 ? "" : "s") skipped").font(.system(size: 12)).foregroundStyle(Color(hex: 0xB4B9C4))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6)
            }
            if !online.trace.isEmpty {
                Text(online.trace).font(.system(size: 11)).foregroundStyle(Color(hex: 0x8C92A0)).lineLimit(5)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6)
            }

        }
        let card = NowPlayingCard(
                title: s.title, artist: s.artist.isEmpty ? s.source : s.artist,
                art: { size, corner in AnyView(OnlineThumb(url: s.artwork, size: size, corner: corner / 2)) },
                playing: online.playing, positionMs: pos, durationMs: dur, accent: st.accentColor,
                shuffle: online.shuffle, repeatMode: online.repeatMode,
                onSeek: { f in seeking = true; seekVal = f * dur },
                onSeekDone: { online.seek(to: seekVal / 1000); clock.position = seekVal / 1000; seeking = false },
                onPrev: { online.prev() }, onToggle: { online.toggle() }, onNext: { online.next() },
                onShuffle: { online.toggleShuffle() }, onRepeat: { online.cycleRepeat() },
                onScrub: { d in
                    let base = seeking ? seekVal : clock.position * 1000
                    seeking = true
                    seekVal = min(max(base + d, 0), dur)
                },
                onScrubEnd: { if seeking { online.seek(to: seekVal / 1000); clock.position = seekVal / 1000; seeking = false } },
                rpmExtra: (showLyrics && isTimed) ? AnyView(DelayPill(delay: lyricDelay) { ms in
                    lyricDelay = min(max(ms, -10_000), 10_000); Lyrics.setDelay(proxy.id, lyricDelay)
                }) : nil
            )
        let actions = HStack {
                actionButton("gobackward") { online.skip(by: -st.ffSecs) }
                Spacer()
                actionButton("text.badge.plus") { ui.addToOnline = s }
                Spacer()
                actionButton("list.bullet", tint: showQueue ? st.accentColor : .white) { toggleQueue(land) }
                Spacer()
                if !s.id.hasPrefix("local:") {
                    ShareLink(item: SongLink.shareText(for: s)) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 20)).foregroundStyle(Color.ink).frame(width: 44, height: 44)
                    }
                    Spacer()
                }
                actionButton("goforward") { online.skip(by: st.ffSecs) }
            }
        if split {
            HStack(spacing: 28) {
                VStack(spacing: 0) {
                    header
                    notes
                    splitCover(s)
                    card.padding(.top, 4)
                    ActionDrawer { actions }.padding(.bottom, 12)
                }
                .frame(width: root.size.width * 0.44)
                rightPane(s)
            }
            .padding(.horizontal, 24)
        } else {
        VStack(spacing: 0) {
            header
            notes
            coverPager(s, land: land)
                .padding(.vertical, 8)

            card

            .frame(maxWidth: land ? min(560, root.size.width * 0.5) : .infinity)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)

            ActionDrawer { actions }.padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
        }
        }
        .onAppear { page = online.index; lyricDelay = Lyrics.delay(for: proxy.id) }
        .onChange(of: s.id) { _, _ in lyricDelay = Lyrics.delay(for: proxy.id); lyricsReload += 1 }
        .task(id: "\(s.id)-\(showLyrics)-\(lyricsReload)-\(st.lyricSources.count)-\(online.duration > 0)") {
            guard showLyrics else { return }
            lyrics = .loading
            let src = st.lyricSources
            let first = await Lyrics.load(proxy, sources: src)
            lyrics = first
            if case .found(_, let synced) = first, !synced, let up = await Lyrics.upgrade(proxy, sources: src) { lyrics = up }
        }
    }

    private var isTimed: Bool { if case .found(_, let synced) = lyrics { return synced }; return false }

    private func toggleQueue(_ land: Bool) {
        if land && UIDevice.current.userInterfaceIdiom == .pad { showQueue.toggle(); if showQueue { showLyrics = false } }
        else { ui.push(.queue) }
    }

    private func splitCover(_ s: OnlineSong) -> some View {
        GeometryReader { g in
            OnlineThumb(url: s.artwork, size: max(min(g.size.width, g.size.height), 0), corner: 20)
                .frame(width: g.size.width, height: g.size.height)
                .overlay(alignment: .topLeading) {
                    if !s.id.hasPrefix("local:") { DownloadButton(song: s).padding(8) }
                }
                .overlay(alignment: .topTrailing) {
                    if online.hasVideo {
                        Button { withAnimation(.easeInOut(duration: 0.2)) { showVideo = true; showLyrics = false; showQueue = false } } label: {
                            Image(systemName: "play.rectangle").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.ink)
                                .frame(width: 44, height: 44).background(Circle().fill(Color.clear))
                        }.padding(8)
                    }
                }
        }.padding(.vertical, 8)
    }

    private func rightPane(_ s: OnlineSong) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if showQueue { QueuePane() }
            else {
                LyricsPanel(song: s.asSong, posMs: Int(seeking ? seekVal : clock.position * 1000), state: lyrics, delay: lyricDelay,
                            reload: { lyricsReload += 1 }, onSeek: { ms in online.seek(to: Double(ms) / 1000) }, side: true)
            }
            SidePaneButtons(lyrics: $showLyrics, queue: $showQueue)
        }
        .padding(.top, 8).padding(.bottom, 12)
    }

    private func actionButton(_ name: String, tint: Color = .white, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 20)).foregroundStyle(tint).frame(width: 44, height: 44) }
    }

    private func coverPager(_ s: OnlineSong, land: Bool) -> some View {
        GeometryReader { geo in
            let cover = land ? min(geo.size.height, geo.size.width / 4.3) : min(geo.size.width * 0.66, geo.size.height)
            ZStack(alignment: .topLeading) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(Array(online.queue.enumerated()), id: \.offset) { i, song in
                            OnlineThumb(url: song.artwork, size: cover, corner: 20)
                                .frame(width: cover, height: cover)
                                .id(i)
                                .onTapGesture { if i != page { withAnimation { page = i } } }
                                .visualEffect { content, proxy in
                                    let mid = proxy.frame(in: .named("opager")).midX
                                    let v = Double((mid - geo.size.width / 2) / max(cover, 1))
                                    let a = min(abs(v), 1)
                                    let c = max(min(v, 1.5), -1.5)
                                    let far = max(0, min(abs(v), 2) - 1)
                                    return content
                                        .scaleEffect(CGFloat(1 - 0.22 * a))
                                        .rotation3DEffect(.degrees(-c * 34), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
                                        .rotationEffect(.degrees(c * 3))
                                        .offset(x: CGFloat(-c * Double(cover) * 0.2))
                                        .opacity(1 - 0.5 * a - 0.2 * far)
                                }
                                .zIndex(i == page ? 1 : 0)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, max((geo.size.width - cover) / 2, 0), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $page, anchor: .center)
                .id(land)
                .frame(width: geo.size.width, height: geo.size.height)
                .onChange(of: geo.size) { _, _ in realign() }
                .onChange(of: page) { _, new in settle(new) }
                .onChange(of: online.index) { _, new in if page != new { withAnimation { page = new } } }

                if showLyrics {
                    LyricsPanel(song: s.asSong, posMs: Int(seeking ? seekVal : clock.position * 1000), state: lyrics, delay: lyricDelay,
                                reload: { lyricsReload += 1 }) { ms in online.seek(to: Double(ms) / 1000) }
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                if showVideo && online.hasVideo && !fullVideo {
                    OnlineVideoPanel(onClose: { showVideo = false }, onToggleFull: { fullVideo = true })
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity)
                }
                if !showVideo {
                    VStack(alignment: .leading, spacing: 8) {
                        Button { showLyrics.toggle(); if showLyrics { showQueue = false } } label: {
                            Image(systemName: showLyrics ? "xmark" : "text.quote")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(showLyrics ? .black : Color.ink)
                                .frame(width: 44, height: 44)
                                .background(Circle().fill(showLyrics ? st.accentColor : Color.clear))
                        }
                        // save the song on this iPad (a song already from this iPad has nothing to save)
                        if !s.id.hasPrefix("local:") { DownloadButton(song: s) }
                        // only for a song that really has a picture
                        if online.hasVideo && !showLyrics {
                            Button { withAnimation(.easeInOut(duration: 0.2)) { showVideo = true; showLyrics = false; showQueue = false } } label: {
                                Image(systemName: "play.rectangle")
                                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.ink)
                                    .frame(width: 44, height: 44)
                                    .background(Circle().fill(Color.clear))
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .coordinateSpace(name: "opager")
        }
    }

    private func realign() {
        realignTask?.cancel()
        realignTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let target = page ?? online.index
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { page = nil }
            try? await Task.sleep(nanoseconds: 30_000_000)
            withTransaction(t) { page = target }
        }
    }

    private func settle(_ new: Int?) {
        settleTask?.cancel()
        guard let new, new != online.index else { return }
        settleTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, page == new, new != online.index, online.queue.indices.contains(new) else { return }
            online.playAt(new)
        }
    }
}

// MARK: - lyrics

private func lineColor(synced: Bool, isCur: Bool) -> Color {
    if !synced { return Color.white.opacity(0.85) }
    return isCur ? Color.white : Color.white.opacity(0.38)
}

struct LyricsPanel: View {
    let song: Song
    let posMs: Int
    let state: LyricsState
    let delay: Int
    let reload: () -> Void
    let onSeek: (Int) -> Void
    var side = false                      // beside the player: left-aligned and bigger, no box
    @EnvironmentObject var st: MusicSettings
    @State private var picker = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if !side { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.black.opacity(0.94)) }
            switch state {
            case .loading:
                Text("Looking for lyrics…").foregroundStyle(Color.ink.opacity(0.6)).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .none:
                Text("No lyrics found")
                    .font(.system(size: 14)).multilineTextAlignment(.center).foregroundStyle(Color.ink.opacity(0.6))
                    .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .found(let lines, let synced):
                let cur = synced ? Lyrics.currentIndex(lines, posMs - delay) : -1
                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                                    let isCur = i == cur
                                    Text(l.text.isEmpty ? "♪" : l.text)
                                        .font(.system(size: side ? (isCur ? 34 : 30) : (isCur ? 22 : 18), weight: isCur ? .bold : .semibold))
                                        .multilineTextAlignment(side ? .leading : .center)
                                        .foregroundStyle(lineColor(synced: synced, isCur: isCur))
                                        .frame(maxWidth: .infinity, alignment: side ? .leading : .center)
                                        .padding(.vertical, 7)
                                        .contentShape(Rectangle())
                                        .onTapGesture { if synced { onSeek(l.timeMs + delay) } }
                                        .id(i)
                                }
                            }
                            .padding(.horizontal, side ? 8 : 24)
                            .padding(.vertical, geo.size.height * 0.38)
                            .animation(.easeOut(duration: 0.25), value: cur)
                        }
                        .onChange(of: cur) { _, c in if synced && c >= 0 { withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(c, anchor: .center) } } }
                    }
                }
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                                             .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
            }
            if case .loading = state {} else {
                Button { picker = true } label: {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 14))
                        .foregroundStyle(Color.ink.opacity(0.85)).frame(width: 34, height: 34)
                        
                }
                .padding(10)
            }
        }
        .sheet(isPresented: $picker) { LyricsPicker(song: song, hasLyrics: { if case .found = state { return true }; return false }(), onChanged: reload) }
    }
}

struct DelayPill: View {
    let delay: Int
    let onChange: (Int) -> Void
    var body: some View {
        HStack(spacing: 0) {
            Button { onChange(delay - 500) } label: { Text("−").font(.system(size: 16)).padding(.horizontal, 10).padding(.vertical, 3) }
            Button { onChange(0) } label: {
                Text((delay > 0 ? "+" : "") + String(format: "%.1f", Double(delay) / 1000) + "s").font(.system(size: 12))
                    .foregroundStyle(Color.ink.opacity(delay == 0 ? 0.5 : 0.85))
            }.disabled(delay == 0)
            Button { onChange(delay + 500) } label: { Text("+").font(.system(size: 16)).padding(.horizontal, 10).padding(.vertical, 3) }
        }
        .foregroundStyle(Color.ink.opacity(0.85))
        .background(Capsule().fill(Color.white.opacity(0.12)))
    }
}

private func candidateSubtitle(_ c: LyricCandidate, diff: Int) -> String {
    var parts: [String] = []
    if !c.artist.isEmpty { parts.append(c.artist) }
    parts.append(c.synced ? "synced" : "plain")
    var out = parts.joined(separator: " · ")
    if c.durationSec > 0 {
        if abs(diff) <= 3 { out += " · length matches" }
        else { out += " · \(fmtTime(c.durationSec * 1000)) (\(abs(diff))s \(diff > 0 ? "longer" : "shorter"))" }
    }
    return out
}

struct LyricsPicker: View {
    let song: Song
    let hasLyrics: Bool
    let onChanged: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var found: [LyricCandidate]?
    @State private var msg: String?

    var body: some View {
        NavigationStack {
            List {
                if let side = Lyrics.sidecar(song) {
                    Text("Using \(side.lastPathComponent). Remove that file to choose here.")
                        .font(.footnote).foregroundStyle(.red)
                }
                if let msg { Text(msg).font(.footnote).foregroundStyle(.red) }
                if let list = found {
                    if list.isEmpty { Text("Nothing found for this song.").foregroundStyle(.secondary) }
                    ForEach(list) { c in
                        Button {
                            if Lyrics.apply(song, text: c.text) { onChanged(); dismiss() } else { msg = "Couldn't save those lyrics." }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title.isEmpty ? "Untitled" : c.title).font(.system(size: 15, weight: .semibold))
                                let diff: Int = (song.duration > 0 && c.durationSec > 0) ? c.durationSec - Int(song.duration) : 0
                                Text(candidateSubtitle(c, diff: diff)).font(.caption).foregroundStyle(.secondary)
                                if !c.preview.isEmpty { Text("“\(c.preview)”").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            }
                        }
                        .disabled(Lyrics.sidecar(song) != nil)
                    }
                } else {
                    HStack { PumaLoader(size: 22); Text("Searching…").foregroundStyle(.secondary) }
                }
                if hasLyrics && Lyrics.sidecar(song) == nil {
                    Button("Remove lyrics from this song", role: .destructive) { _ = Lyrics.remove(song); onChanged(); dismiss() }
                }
            }
            .navigationTitle("Choose lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
            .task { found = await Lyrics.candidates(song) }
        }
    }
}

// MARK: - turntable card

private func scrubGain(_ omega: Double) -> Double {
    let excess = max(abs(omega) - 200, 0) / 200
    return 1 + 1.5 * pow(excess, 1.5)
}

private final class DiscState {
    var rot: Double = 0
    var omega: Double = 0
    var held = false
    var last: TimeInterval = 0
    var touch = CGPoint.zero
    var splash: Double = 0
    // gesture bookkeeping
    var lastAng: Double = 0
    var lastT: Date = .distantPast
    var lastMove: Date = .distantPast
    var scrubOmega: Double = 0
}

private final class Smoother { var mix: Double = 0; var last: TimeInterval = 0 }

struct NowPlayingCard: View {
    let title: String
    let artist: String
    let art: (CGFloat, CGFloat) -> AnyView          // (size, corner radius) of the label in the middle of the record
    let playing: Bool
    let positionMs: Double
    let durationMs: Double
    let accent: Color
    let shuffle: Bool
    let repeatMode: Int
    let onSeek: (Double) -> Void
    let onSeekDone: () -> Void
    let onPrev: () -> Void
    let onToggle: () -> Void
    let onNext: () -> Void
    let onShuffle: () -> Void
    let onRepeat: () -> Void
    let onScrub: (Double) -> Void
    let onScrubEnd: () -> Void
    var rpmExtra: AnyView? = nil

    @State private var disc = DiscState()
    @State private var bars = Smoother()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // turntable + text (redrawn every frame: the record spins and the rpm label follows it)
            TimelineView(.animation) { tl in
                let _ = advance(tl.date.timeIntervalSinceReferenceDate)
                HStack(alignment: .center, spacing: 22) {
                    turntable(98)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            levelBars(tl.date.timeIntervalSinceReferenceDate)
                        }
                        Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.ink)
                            .lineLimit(2).padding(.top, 8)
                        Text(artist).font(.system(size: 14)).foregroundStyle(muted).lineLimit(1)
                        HStack(spacing: 10) {
                            let rpm = Int((disc.omega / 6).rounded())
                            Text(rpm == 33 ? "33⅓ rpm" : "\(rpm) rpm").font(.system(size: 11, design: .monospaced)).foregroundStyle(faint)
                                .lineLimit(1).fixedSize()
                            Spacer(minLength: 0)
                            if let rpmExtra { rpmExtra }      // the lyrics sync pill sits in the tray's right corner
                        }
                        .padding(.top, 8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            progressRail.frame(height: 24).padding(.top, 14)
            HStack {
                Text(fmtTime(Int(positionMs))).font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
                Spacer()
                Text(fmtTime(Int(durationMs))).font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
            }

            HStack {
                Button(action: onShuffle) { Image(systemName: "shuffle").font(.system(size: 20)).foregroundStyle(shuffle ? accent : faint).frame(width: 48, height: 48) }
                Spacer()
                Button(action: onPrev) { Image(systemName: "backward.fill").font(.system(size: 22)).foregroundStyle(muted).frame(width: 48, height: 48) }
                Spacer()
                Button(action: onToggle) {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 30)).foregroundStyle(Color.ink)
                        .contentTransition(.symbolEffect(.replace)).animation(.snappy, value: playing)
                        .frame(width: 56, height: 56)
                }
                Spacer()
                Button(action: onNext) { Image(systemName: "forward.fill").font(.system(size: 22)).foregroundStyle(muted).frame(width: 48, height: 48) }
                Spacer()
                Button(action: onRepeat) { Image(systemName: repeatMode == 2 ? "repeat.1" : "repeat").font(.system(size: 20)).foregroundStyle(repeatMode != 0 ? accent : faint).frame(width: 48, height: 48) }
            }
            .padding(.top, 8)
        }
        .padding(20)
    }

    /// Vinyl spins at 33⅓ rpm (200°/s) while playing and coasts to a stop on pause; a finger on it stops it.
    private func advance(_ now: TimeInterval) {
        let d = disc
        let dt = d.last == 0 ? 0 : min(now - d.last, 0.05)
        d.last = now
        d.splash = d.held ? min(1, d.splash + dt / 0.09) : max(0, d.splash - dt / 1.3)
        if !d.held {
            let target: Double = playing ? 200 : 0
            let tau: Double = abs(d.omega) > abs(target) ? (playing ? 0.45 : 0.2) : 0.22
            d.omega = target + (d.omega - target) * exp(-dt / tau)
            if abs(d.omega - target) < 2 { d.omega = target }
            d.rot = (d.rot + d.omega * dt).truncatingRemainder(dividingBy: 360)
        }
        let b = bars
        let bdt = b.last == 0 ? 0 : min(now - b.last, 0.05); b.last = now
        b.mix += ((playing ? 1 : 0) - b.mix) * min(1, bdt / 0.15)
    }

    private func levelBars(_ t: TimeInterval) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                let f = Double(i)
                let a1: Double = sin(t * (3.1 + 0.7 * f) + f * 1.7)
                let a2: Double = cos(t * (1.9 + 0.5 * f) + f)
                let dance: Double = 0.2 + 0.8 * abs(a1 * a2)
                let h = 0.14 + (dance - 0.14) * bars.mix
                RoundedRectangle(cornerRadius: 1).fill(accent).frame(width: 3, height: 14 * h)
            }
        }
        .frame(width: 23, height: 14, alignment: .bottom)
    }

    private func turntable(_ diameter: CGFloat) -> some View {
        ZStack {
            ZStack {
                Canvas { ctx, size in
                    let u = min(size.width, size.height) / 100
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    func circle(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: c.x - r * u, y: c.y - r * u, width: 2 * r * u, height: 2 * r * u)) }
                    ctx.fill(circle(50), with: .color(.black))
                    for r in stride(from: 28, through: 46, by: 3) { ctx.stroke(circle(CGFloat(r)), with: .color(.white.opacity(0.08)), lineWidth: 0.6 * u) }
                    ctx.stroke(circle(49), with: .color(.white.opacity(0.16)), lineWidth: 0.8 * u)
                }
                art(diameter * 0.48, diameter)
                Circle().fill(cardBg).frame(width: 4, height: 4)
            }
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(disc.rot))
            .drawingGroup()
            .layerEffect(
                ShaderLibrary.puRipple(.float2(CGSize(width: diameter, height: diameter)), .float2(disc.touch),
                                       .float(Float(disc.last.truncatingRemainder(dividingBy: 1000))),
                                       .float(playing ? 1.4 : 0), .float(Float(disc.splash * 6))),
                maxSampleOffset: CGSize(width: 14, height: 14), isEnabled: playing || disc.splash > 0.01)

            tonearm(diameter)
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .gesture(discGesture(diameter))
    }

    private func tonearm(_ diameter: CGFloat) -> some View {
        let h = diameter * 0.8
        let w = h * 40 / 110
        return Canvas { ctx, size in
            let s = size.width / 40
            func dot(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: (31 - r) * s, y: (11 - r) * s, width: 2 * r * s, height: 2 * r * s)) }
            ctx.fill(dot(8), with: .color(Color(hex: 0x3F3F46)))
            ctx.stroke(dot(8), with: .color(Color(hex: 0x52525B)), lineWidth: 1 * s)
            ctx.fill(dot(3), with: .color(Color(hex: 0xA1A1AA)))
            var arm = Path()
            arm.move(to: CGPoint(x: 31 * s, y: 11 * s)); arm.addLine(to: CGPoint(x: 31 * s, y: 70 * s)); arm.addLine(to: CGPoint(x: 18 * s, y: 92 * s))
            ctx.stroke(arm, with: .color(Color(hex: 0x71717A)), style: StrokeStyle(lineWidth: 2.5 * s, lineCap: .round, lineJoin: .round))
            var c2 = ctx
            c2.translateBy(x: 16 * s, y: 96 * s); c2.rotate(by: .degrees(32)); c2.translateBy(x: -16 * s, y: -96 * s)
            c2.fill(Path(roundedRect: CGRect(x: 12.5 * s, y: 90 * s, width: 7 * s, height: 12 * s), cornerRadius: 1.5 * s), with: .color(Color(hex: 0xD4D4D8)))
        }
        .frame(width: w, height: h)
        .rotationEffect(.degrees(playing ? 11 : -8), anchor: UnitPoint(x: 0.775, y: 0.1))
        .animation(.easeInOut(duration: 0.5), value: playing)
        .offset(x: 16 + (diameter - w) / 2 - 0, y: -4 + (h - diameter) / 2)
        .allowsHitTesting(false)
    }

    /// Put a finger on the record to stop it, then turn it to scrub (faster turns jump further); let go with a flick to keep the spin.
    private func discGesture(_ diameter: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let d = disc
                d.touch = v.location
                let cx = diameter / 2, cy = diameter / 2
                func angle(_ p: CGPoint) -> Double { atan2(Double(p.y - cy), Double(p.x - cx)) * 180 / .pi }
                if !d.held {
                    d.held = true; d.omega = 0; d.scrubOmega = 0
                    d.lastAng = angle(v.location); d.lastT = v.time; d.lastMove = v.time
                    return
                }
                let dist = hypot(v.location.x - cx, v.location.y - cy)
                let ang = angle(v.location)
                if dist >= 10 {
                    var delta = ang - d.lastAng
                    delta -= (delta / 360).rounded() * 360
                    let dt = max(v.time.timeIntervalSince(d.lastT), 0.001)
                    d.lastT = v.time; d.lastMove = v.time
                    let inst = min(max(delta / dt, -2160), 2160)
                    d.scrubOmega += (inst - d.scrubOmega) * 0.35
                    d.rot = (d.rot + delta).truncatingRemainder(dividingBy: 360)
                    onScrub(delta / 200 * scrubGain(d.scrubOmega) * 1000)
                }
                d.lastAng = ang
            }
            .onEnded { v in
                let d = disc
                d.omega = v.time.timeIntervalSince(d.lastMove) < 0.06 ? min(max(d.scrubOmega, -2160), 2160) : 0
                d.held = false
                onScrubEnd()
            }
    }

    private var progressRail: some View {
        GeometryReader { geo in
            let frac = min(max(positionMs / max(durationMs, 1), 0), 1)
            Canvas { ctx, size in
                let h: CGFloat = 6
                let y = (size.height - h) / 2
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: size.width, height: h), cornerRadius: h / 2), with: .color(cardBorder))
                let w = size.width * frac
                if w > 0 { ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: max(w, h), height: h), cornerRadius: h / 2), with: .color(accent)) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in onSeek(min(max(v.location.x / geo.size.width, 0), 1)) }
                .onEnded { v in onSeek(min(max(v.location.x / geo.size.width, 0), 1)); onSeekDone() })
        }
    }
}


// MARK: - the queue beside the player (landscape iPad)

struct QueuePane: View {
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var online: OnlinePlayer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Queue · \(online.active ? online.queue.count : player.queue.count)")
                .font(.system(size: 22, weight: .bold)).foregroundStyle(Color.ink).padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if online.active {
                            ForEach(Array(online.queue.enumerated()), id: \.offset) { i, s in
                                HStack(spacing: 12) {
                                    OnlineThumb(url: s.artwork, size: 48)
                                    RowText(title: s.title, sub: s.artist.isEmpty ? s.source : s.artist, hot: i == online.index)
                                    Spacer()
                                    Button { online.removeAt(i) } label: { Image(systemName: "xmark").foregroundStyle(Color.ink.opacity(0.6)).frame(width: 44, height: 44) }
                                }
                                .padding(.leading, 12).padding(.vertical, 6)
                                .contentShape(Rectangle())
                                .onTapGesture { online.playAt(i) }
                                .id(i)
                            }
                        } else {
                            ForEach(Array(player.queue.enumerated()), id: \.offset) { i, s in
                                HStack(spacing: 12) {
                                    Thumb(song: s, size: 48, px: 128)
                                    RowText(title: s.title, sub: s.artist, hot: i == player.index)
                                    Spacer()
                                    SongMenu(song: s)
                                    Button { player.removeAt(i) } label: { Image(systemName: "xmark").foregroundStyle(Color.ink.opacity(0.6)).frame(width: 44, height: 44) }
                                }
                                .padding(.leading, 12).padding(.vertical, 6)
                                .contentShape(Rectangle())
                                .onTapGesture { player.playAt(i) }
                                .id(i)
                            }
                        }
                    }
                    .padding(.bottom, 80)
                }
                .onAppear { proxy.scrollTo(max((online.active ? online.index : player.index) - 2, 0), anchor: .top) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.06)))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// The round buttons at the bottom right of the right side: lyrics and queue.
struct SidePaneButtons: View {
    @Binding var lyrics: Bool
    @Binding var queue: Bool
    @EnvironmentObject var st: MusicSettings

    private func dot(_ name: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 18, weight: .semibold)).foregroundStyle(on ? .black : Color.ink)
                .frame(width: 44, height: 44).background(Circle().fill(on ? st.accentColor : Color.clear))
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            dot("text.quote", lyrics) { lyrics.toggle(); if lyrics { queue = false } }
            dot("list.bullet", queue) { queue.toggle(); if queue { lyrics = false } }
        }
        .padding(16)
    }
}
