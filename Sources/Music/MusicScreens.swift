import SwiftUI
import UniformTypeIdentifiers

enum MusicScreen: Hashable {
    case main, now, queue, search, eq, settings, onlineSources
    case detail(kind: Int, key: String)     // kind 0 artist, 1 folder, 2 playlist, 3 online playlist
}

struct UndoItem { let id = UUID(); let label: String; let undo: () -> Void; let commit: () -> Void }

/// Navigation and dialog state shared by every Music screen.
@MainActor
final class MusicUI: ObservableObject {
    @Published var stack: [MusicScreen] = []
    @Published var sortDlg = false
    @Published var cleanDlg = false
    @Published var sleepDlg = false
    @Published var addTo: Song?
    @Published var newPlaylistFor: NewPlaylist?
    @Published var addToOnline: OnlineSong?
    @Published var newOnlinePlaylistFor: NewOnlinePlaylist?
    /// ∞ tab: search finds and streams online songs instead of offline ones.
    @Published var infOnline = false
    /// Keeps the Online tab's search while you visit other screens.
    var onlineCache: (q: String, results: [OnlineSong], searched: Bool, filter: String) = ("", [], false, "all")
    struct NewOnlinePlaylist: Identifiable { let id = UUID(); let song: OnlineSong? }
    @Published var deleteAsk: Song?
    @Published var renameAsk: Song?
    @Published var addMusic = false
    @Published var mainPage = -1
    @Published var toastText: String?
    @Published var toastColor: Color = .white
    @Published var undo: UndoItem?
    private var undoTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    struct NewPlaylist: Identifiable { let id = UUID(); let song: Song? }

    var top: MusicScreen { stack.last ?? .main }
    func push(_ s: MusicScreen) { if stack.last != s { stack.append(s) } }
    func pop() { if !stack.isEmpty { stack.removeLast() } }

    func toast(_ t: String, color: Color = .white) {
        toastText = t; toastColor = color
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(nanoseconds: 2_500_000_000); if !Task.isCancelled { toastText = nil } }
    }

    /// The change happens now; the real work (deleting a file) waits a few seconds so it can be undone.
    func postUndo(_ label: String, undo: @escaping () -> Void, commit: @escaping () -> Void) {
        if let old = self.undo { old.commit() }
        let item = UndoItem(label: label, undo: undo, commit: commit)
        self.undo = item
        undoTask?.cancel()
        undoTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, self.undo?.id == item.id else { return }
            item.commit(); self.undo = nil
        }
    }
    func doUndo() { undoTask?.cancel(); undo?.undo(); undo = nil }
}

/// Opens the Music player full screen; closing it returns to the carousel.
struct MusicEntry: View {
    @Binding var selection: AppSection?
    @State private var presented = false
    var body: some View {
        Color.black.ignoresSafeArea()
            .onAppear { presented = true }
            .fullScreenCover(isPresented: $presented, onDismiss: { selection = .home }) {
                MusicRootView(close: { presented = false })
            }
    }
}

// MARK: - root

struct MusicRootView: View {
    let close: () -> Void
    @EnvironmentObject var lib: MusicLibrary
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @StateObject private var ui = MusicUI()

    @State private var songs: [Song] = []
    @State private var sorted: [Song] = []
    @State private var renameText = ""
    @State private var newName = ""
    @State private var linkSong: OnlineSong?

    @AppStorage("music_volume_swipe") private var volumeSwipe = true
    var body: some View {
        ZStack {
            Group {
                switch ui.top {
                case .main: MainScreen(songs: songs, sorted: sorted, close: close)
                case .now: NowPlayingScreen()
                case .queue: QueueScreen()
                case .search: SearchScreen(songs: songs)
                case .eq: EqualizerScreen()
                case .settings: SettingsScreen(songs: songs)
                case .onlineSources: OnlineSourcesPage()
                case .detail(let kind, let key):
                    if kind == 3 { OnlineDetailScreen(name: key) }
                    else if kind == 4 { MixedDetailScreen(name: key, songs: songs) }
                    else { DetailScreen(kind: kind, key: key, songs: songs) }
                }
            }
            .id(ui.top)
            .transition(.opacity)
            .onAppear { MixedStore.shared.absorbOld(st) }
            .animation(.easeInOut(duration: 0.2), value: ui.top)

            MusicDialogs(songs: songs, sorted: sorted)
            overlays
            SelectionBarHost()
            if volumeSwipe && ui.top != .eq && ui.top != .settings && ui.top != .onlineSources && !(ui.mainPage == 4 && ui.top != .now) {
                HStack { Spacer(); VolumeStrip().padding(.top, 120).padding(.bottom, 170) }
            }
        }
        .background { ThemeBackdrop() }
        .environmentObject(ui)
        .environmentObject(player.clock)
        .environmentObject(OnlinePlayer.shared)
        .tint(st.accentColor)
        .toggleStyle(SquishToggleStyle(tint: st.accentColor))
        .preferredColorScheme(st.bgMode == 3 ? .light : .dark)
        .environment(\.colorScheme, st.bgMode == 3 ? .light : .dark)
        .onAppear { OnlinePlayer.shared.bind(local: player, settings: st); rebuild(); lib.reload(); linkSong = SongLink.pending; SongLink.pending = nil }
        // a song shared as a link opened in the app: ask first, then play it
        .onReceive(NotificationCenter.default.publisher(for: .puSongLink)) { _ in linkSong = SongLink.pending; SongLink.pending = nil }
        .alert("Play this song?", isPresented: Binding(get: { linkSong != nil }, set: { if !$0 { linkSong = nil } })) {
            Button("Play") { if let s = linkSong { OnlinePlayer.shared.play([s], start: 0) }; linkSong = nil }
            Button("Cancel", role: .cancel) { linkSong = nil }
        } message: {
            Text(linkSong.map { "\($0.title)" + ($0.artist.isEmpty ? "" : " – \($0.artist)") + "\nfrom a shared link (\($0.source))" } ?? "")
        }
        .onDisappear { SelectionState.shared.clear() }
        .onReceive(OnlinePlayer.shared.$errorNote) { n in
            if let n { ui.toast(n, color: .orange); OnlinePlayer.shared.errorNote = nil }
        }
        .onChange(of: lib.songs) { _, _ in rebuild() }
        .onChange(of: player.errorNote) { _, n in
            if let n = n { ui.toast(n, color: .orange); player.errorNote = nil }
        }
        .onChange(of: lib.hidden) { _, _ in rebuild() }
        .onChange(of: lib.nameRevision) { _, _ in rebuild() }
        .onChange(of: st.minSecs) { _, _ in rebuild() }
        .onChange(of: st.excluded) { _, _ in rebuild() }
        .onChange(of: st.sort) { _, _ in rebuild() }
        .fileImporter(isPresented: $ui.addMusic, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { lib.add(urls); ui.toast("Linking songs…") }
        }
    }

    private var overlays: some View {
        VStack {
            if let t = ui.toastText {
                Text(t).font(.system(size: 15, weight: .medium)).foregroundStyle(ui.toastColor)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.85)))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 60)
            }
            Spacer()
            if let u = ui.undo {
                HStack {
                    Text(u.label).foregroundStyle(.white)
                    Spacer()
                    Button("Undo") { ui.doUndo() }.fontWeight(.bold)
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(hex: 0x2B2E33)))
                .padding(.horizontal, 20).padding(.bottom, 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: ui.undo?.id)
        .animation(.easeInOut(duration: 0.25), value: ui.toastText)
        .allowsHitTesting(ui.undo != nil)
    }

    /// Filters, tidies names and sorts. Done only when something changes, never while a song plays.
    private func rebuild() {
        let clean = TitleCleaner.saved(), manual = TitleCleaner.savedManual()
        let list = lib.visible
            .filter { $0.duration == 0 || $0.duration >= Double(st.minSecs) }
            .filter { !st.excluded.contains($0.folder) }
            .map { s -> Song in var c = s; c.title = TitleCleaner.displayTitle(s, clean: clean, manual: manual); return c }
        songs = list
        switch st.sort {
        case 0: sorted = list.sorted { $0.title.lowercased() < $1.title.lowercased() }
        case 1: sorted = list.sorted { $0.title.lowercased() > $1.title.lowercased() }
        case 2: sorted = list.sorted { ($0.artist.lowercased(), $0.title.lowercased()) < ($1.artist.lowercased(), $1.title.lowercased()) }
        case 4: sorted = list.sorted { $0.duration > $1.duration }
        default: sorted = list.sorted { $0.added > $1.added }
        }
        player.syncTitles(list)
        player.restore(from: list)
    }
}

// MARK: - main screen (tabs, pages, ∞ mode)

struct MainScreen: View {
    let songs: [Song]
    let sorted: [Song]
    let close: () -> Void
    @EnvironmentObject var lib: MusicLibrary
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @EnvironmentObject var online: OnlinePlayer

    @State private var pageId: Int? = nil
    @State private var showTopTabs = false
    @State private var topTabsPulse = 0
    @State private var showControls = true
    @State private var controlsPulse = 0
    @State private var infSearch = false
    @State private var infFocus: InfinityFocus?
    @State private var showSwitch = false

    private var pages: [Int] { st.infinity ? [4, 0, 1, 5, 2, 3] : [0, 1, 5, 2, 3] }
    private static let titles = ["PLAYLISTS", "SONGS", "ARTISTS", "FOLDERS", "∞", "ONLINE"]
    private var current: Int { pageId ?? startId }
    private var onInf: Bool { current == 4 && st.infinity }
    private var startId: Int { (st.startScreen == 4 && !st.infinity) ? 1 : st.startScreen }

    var body: some View {
        let onInf = self.onInf
        VStack(spacing: 0) {
            if !onInf { titleBar }
            ZStack {
                pager
                if onInf { infOverlays.environment(\.colorScheme, .dark) }
                if current == 1 && !sorted.isEmpty && !onInf {
                    VStack { Spacer(); HStack { Spacer()
                        ShuffleFab { player.shuffleAll(sorted) }.padding(16)
                    } }
                }
            }
            if !onInf {
                if current != 1 { MiniPlayer() }
                HStack {
                    ForEach([("music.note", MusicScreen.now), ("slider.vertical.3", MusicScreen.eq), ("magnifyingglass", MusicScreen.search), ("list.bullet", MusicScreen.queue), ("gearshape", MusicScreen.settings)], id: \.1) { icon, scr in
                        Spacer()
                        BarIcon(icon: icon) { ui.push(scr) }
                        Spacer()
                    }
                }
            }
        }
        .background(onInf ? Color.black : Color.clear)
        .animation(.easeInOut(duration: 0.3), value: onInf)
        .overlay(alignment: .topLeading) { infSwitchButton }
        .overlay { switcherOverlay }
        .onAppear {
            if pageId == nil {
                let remembered = pages.contains(ui.mainPage) ? ui.mainPage : nil
                pageId = remembered ?? (pages.contains(startId) ? startId : 1)
            }
        }
        .onChange(of: pageId) { _, p in if let p { ui.mainPage = p } }
        .onChange(of: st.infinity) { _, _ in if !pages.contains(pageId ?? -1) { pageId = 1 } }
        .onChange(of: onInf) { _, v in showTopTabs = !v; if v { controlsPulse += 1 } else { infSearch = false } }
        // the tabs hide 5 s after the last touch while on ∞
        .task(id: "\(onInf)-\(showTopTabs)-\(topTabsPulse)") {
            guard onInf && showTopTabs else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { showTopTabs = false }
        }
        // the ∞ controls hide 3 s after the last pulse
        .task(id: "\(onInf)-\(controlsPulse)") {
            if onInf {
                showControls = true
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled { showControls = false }
            } else { showControls = false }
        }
    }

    @ViewBuilder private var infSwitchButton: some View {
        if onInf && !showSwitch {
            TabSwitcherButton { withAnimation(.easeInOut(duration: 0.25)) { showSwitch = true } }
                .environment(\.colorScheme, .dark).padding(.leading, 12).padding(.top, 8)
        }
    }

    @ViewBuilder private var switcherOverlay: some View {
        if showSwitch {
            let dark = onInf || st.bgMode != 3
            TabSwitcherView(pages: pages, titles: Self.titles, current: current, songs: sorted,
                            preview: { p in p == 4 ? nil : AnyView(page(p)) },
                            select: { p in pageId = p; withAnimation(.easeOut(duration: 0.25)) { showSwitch = false } },
                            dismiss: { withAnimation(.easeInOut(duration: 0.25)) { showSwitch = false } })
                .environment(\.colorScheme, dark ? .dark : .light)
                .transition(.opacity)
        }
    }

    // MARK: header

    private var titleBar: some View {
        HStack {
            Button {
                if current == 1 { NotificationCenter.default.post(name: .orbitTop, object: nil) }
                else { withAnimation(.easeInOut(duration: 0.25)) { showSwitch = true } }
            } label: {
                Text(Self.titles[current].capitalized).font(.system(size: 32, weight: .bold)).foregroundStyle(Color.ink)
            }
            if current == 1 && !st.songsOrbit {
                TabSwitcherButton { withAnimation(.easeInOut(duration: 0.25)) { showSwitch = true } }
            }
            Spacer()
            if current == 1 && st.songsOrbit {
                TabSwitcherButton { withAnimation(.easeInOut(duration: 0.25)) { showSwitch = true } }
            }
            moreMenu
        }
        .padding(.leading, 20).padding(.trailing, 8)
        .contentShape(Rectangle())
        .onReceive(NotificationCenter.default.publisher(for: .orbitSwipe)) { n in if current == 1, let d = n.object as? Int { step(d) } }
    }

    private func step(_ d: Int) {
        guard let i = pages.firstIndex(of: current), pages.indices.contains(i + d) else { return }
        withAnimation(.easeInOut(duration: 0.3)) { pageId = pages[i + d] }
    }

    private var moreMenu: some View {
        Menu {
            if current == 1 { Picker("View", selection: Binding(
                get: { st.songsOrbit ? 2 : st.songsGrid ? 1 : 0 },
                set: { st.songsOrbit = $0 == 2; st.songsGrid = $0 == 1 })) {
                Text("List").tag(0); Text("Grid").tag(1); Text("Orbit").tag(2)
            }.pickerStyle(.menu) }
                Button("Add music or a folder…") { ui.addMusic = true }
                Button("Sort") { ui.sortDlg = true }
                Button("Clean names") { ui.cleanDlg = true }
                Button("Refresh") { lib.reload(); ui.toast("Scanning…") }
                Button("Search") { ui.push(.search) }
                Button("Sleep Timer") { ui.sleepDlg = true }
                Button("Equalizer") { ui.push(.eq) }
                Button("Settings") { ui.push(.settings) }
                Button("Close player") { close() }
                Button("Quit", role: .destructive) { player.stopAll() }
            } label: { Image(systemName: "ellipsis").font(.system(size: 22, weight: .bold)).foregroundStyle(Color.ink).frame(width: 56, height: 56).contentShape(Rectangle()) }
        .menuIndicator(.hidden)
    }

    private func header(onInf: Bool) -> some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(pages, id: \.self) { id in
                        let sel = current == id
                        Button {
                            topTabsPulse += 1
                            withAnimation(.easeInOut(duration: 0.3)) { pageId = id }
                        } label: {
                            VStack(spacing: 6) {
                                Text(Self.titles[id]).font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(sel ? st.accentColor : Color.ink.opacity(0.5)).lineLimit(1)
                                Rectangle().fill(sel ? st.accentColor : .clear).frame(height: 2.5)
                            }
                            .padding(.horizontal, 14).padding(.top, 12)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            if current == 1 && !onInf {
                Button { withAnimation(.easeInOut(duration: 0.2)) { st.songsGrid.toggle() } } label: {
                    Image(systemName: st.songsGrid ? "list.bullet" : "square.grid.2x2")
                        .font(.system(size: 20)).foregroundStyle(Color.ink).frame(width: 48, height: 48)
                }
                .accessibilityLabel(st.songsGrid ? "List view" : "Grid view")
            }
            moreMenu
            .simultaneousGesture(TapGesture().onEnded { topTabsPulse += 1 })
        }
        .background(onInf ? AnyShapeStyle(Color(red: 0.08, green: 0.08, blue: 0.08).opacity(0.9)) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 28))
        .padding(.horizontal, onInf ? 12 : 0).padding(.vertical, onInf ? 8 : 0)
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in topTabsPulse += 1 })
    }

    // MARK: pages

    private var pager: some View {
        GeometryReader { geo in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(pages, id: \.self) { id in
                            page(id).frame(width: geo.size.width, height: geo.size.height).id(id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $pageId)
                .scrollDisabled(onInf)       // ∞ uses left/right swipes itself; leave it via the tab row
        }
    }

    private var noMusic: some View {
                VStack(spacing: 14) {
                    Image(systemName: "music.note.list").font(.system(size: 54)).foregroundStyle(Color.ink.opacity(0.5)).modifier(Floaty())
                    Text("No music yet").font(.title3.bold()).foregroundStyle(Color.ink)
                    Button("Add music or a folder…") { ui.addMusic = true }.buttonStyle(.borderedProminent)
                }
                .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func page(_ id: Int) -> some View {
        if songs.isEmpty && lib.scanned && id != 0 && id != 5 { noMusic }
        else { switch id {
        case 5: MorePage()
        case 0: PlaylistsPage(songs: songs)
        case 1: SongList(list: sorted, stateKey: "songs")
        case 2: ArtistsPage(songs: songs)
        case 4: infinityPage
        default: FoldersPage(songs: songs)
        } }
    }

    private var infinityPage: some View {
        // a shuffled visual order for the field; playback still uses the normal sorted library as its queue
        InfinityHost(sorted: sorted, active: onInf, focus: infFocus, onPlay: { song in
            if let qi = sorted.firstIndex(where: { $0.id == song.id }) { player.playList(sorted, start: qi) }
            controlsPulse += 1
        }, onPinch: { controlsPulse += 1 })
    }

    // MARK: ∞ overlays

    private var infOverlays: some View {
        ZStack {
            if showControls {
                VStack {
                    HStack {
                        Button { ui.push(.now) } label: { Image(systemName: "music.note").font(.system(size: 20)).foregroundStyle(Color.ink).frame(width: 48, height: 48) }
                        Spacer()
                    }
                    .padding(12).padding(.top, showTopTabs ? 56 : 0)
                    Spacer()
                }
                .transition(.opacity)
            }
            if showControls && !infSearch {
                VStack {
                    Spacer()
                    HStack(spacing: 0) {
                        if online.active && online.current != nil {
                            ctl("backward.fill") { online.prev() }
                            ctl(online.playing ? "pause.fill" : "play.fill") { online.toggle() }
                            ctl("forward.fill") { online.next() }
                        } else if player.current != nil {
                            ctl("backward.fill") { player.prev() }
                            ctl(player.playing ? "pause.fill" : "play.fill") { player.toggle() }
                            ctl("forward.fill") { player.next() }
                        }
                        ctl("globe", on: ui.infOnline) {
                            ui.infOnline.toggle()
                            ui.toast(ui.infOnline ? "Online mode on: search finds songs on the internet" : "Online mode off")
                        }
                        ctl("magnifyingglass") { infSearch = true }
                    }
                    .background(Capsule().fill(Color.ink.opacity(0.10)))
                    .padding(.bottom, 16)
                }
                .transition(.opacity)
            }
            if infSearch {
                InfinitySearch(songs: sorted, onlineMode: ui.infOnline, onClose: { infSearch = false }) { song in
                    infSearch = false
                    infFocus = InfinityFocus(songId: song.id, nonce: (infFocus?.nonce ?? 0) + 1)
                }
            }
            VStack {
                ZStack(alignment: .top) {
                    if showTopTabs {
                        header(onInf: true)
                            .transition(.asymmetric(
                                insertion: .scale(scale: 0.82, anchor: .top).combined(with: .move(edge: .top)).combined(with: .opacity),
                                removal: .scale(scale: 0.9, anchor: .top).combined(with: .move(edge: .top)).combined(with: .opacity)))
                    } else {
                        chevron.transition(.opacity)
                    }
                }
                Spacer()
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: showTopTabs)
        }
        .animation(.easeInOut(duration: 0.25), value: showControls)
    }

    private func ctl(_ icon: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button { action(); controlsPulse += 1 } label: {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(on ? st.accentColor : Color.ink.opacity(0.8)).frame(width: 52, height: 52)
        }
    }

    /// Wide, flat chevron. Generous invisible touch target, no plate.
    private var chevron: some View {
        Canvas { ctx, size in
            let sw: CGFloat = 2.8
            var p = Path()
            p.move(to: CGPoint(x: sw / 2, y: sw / 2))
            p.addLine(to: CGPoint(x: size.width / 2, y: size.height - sw / 2))
            p.addLine(to: CGPoint(x: size.width - sw / 2, y: sw / 2))
            let style = { (w: CGFloat) in StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
            ctx.stroke(p, with: .color(.white.opacity(0.05)), style: style(sw * 3.4))
            ctx.stroke(p, with: .color(.white.opacity(0.09)), style: style(sw * 2.2))
            ctx.stroke(p, with: .linearGradient(Gradient(colors: [.white, .white.opacity(0.6)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)), style: style(sw))
            ctx.stroke(p, with: .color(.white.opacity(0.9)), style: style(sw * 0.3))
        }
        .frame(width: 34, height: 9)
        .padding(.top, 8)
        .frame(width: 160, height: 40, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { showTopTabs = true; topTabsPulse += 1 }
        .gesture(DragGesture().onEnded { v in if v.translation.height > 10 { showTopTabs = true; topTabsPulse += 1 } })
    }
}

/// Wraps the UIKit gallery and the "Something has changed…" secret.
struct InfinityHost: View {
    let sorted: [Song]
    let active: Bool
    let focus: InfinityFocus?
    let onPlay: (Song) -> Void
    let onPinch: () -> Void
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @State private var order: [Song] = []

    var body: some View {
        InfiniteGalleryView(
            songs: order, accent: st.accentColor, active: active, displayNames: st.infinityNames,
            usePhotos: st.useInfinityPhotos, photoFolders: st.infinityFolders, density: st.infinityDensity,
            focus: focus, sinsFound: $st.sinsFound,
            onPlay: { i in if order.indices.contains(i) { onPlay(order[i]) } },
            onPinch: onPinch,
            onSecret: {
                let again = st.sinsFound
                st.sinsFound = true
                st.hubSins.toggle()
                ui.toast(again ? "Something has changed again..." : "Something has changed...", color: Color(hex: 0xDC143C))
            })
        .background(Color.black)
        .onAppear { if order.isEmpty { order = sorted.shuffled() } }
        .onChange(of: sorted) { _, s in order = s.shuffled() }
    }
}

struct InfinitySearch: View {
    let songs: [Song]
    var onlineMode = false
    let onClose: () -> Void
    let onPick: (Song) -> Void
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var online: OnlinePlayer
    @State private var q = ""
    @State private var results: [OnlineSong] = []
    @State private var loading = false
    @State private var searched = false
    @State private var task: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { focused = false; task?.cancel(); onClose() } label: { Image(systemName: "chevron.left").font(.title3).frame(width: 44, height: 44) }
                TextField(onlineMode ? "Search your songs and the internet" : "Search songs, artists, albums", text: $q)
                    .focused($focused).textFieldStyle(.plain).padding(10)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.ink.opacity(0.08)))
                    .padding(.trailing, 12)
                if onlineMode { Image(systemName: "globe").foregroundStyle(st.accentColor).padding(.trailing, 14) }
            }
            .foregroundStyle(Color.ink)
            if onlineMode { onlineBody } else { offlineBody }
        }
        .background(Color.black.opacity(0.92))
        .onAppear { focused = true }
        .onChange(of: q) { _, v in if onlineMode { schedule(v) } }
        .onDisappear { task?.cancel() }
    }

    // MARK: offline (the library)

    @ViewBuilder private var offlineBody: some View {
        let t = q.trimmingCharacters(in: .whitespaces)
        let hits = t.isEmpty ? [] : songs.filter { $0.title.localizedCaseInsensitiveContains(t) || $0.artist.localizedCaseInsensitiveContains(t) || $0.album.localizedCaseInsensitiveContains(t) }
        if q.isEmpty { emptyText("Type to find a song in the Infinity space.") }
        else if hits.isEmpty { emptyText("No matches.") }
        else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(hits) { s in
                        Button { focused = false; onPick(s) } label: {
                            HStack(spacing: 12) {
                                Thumb(song: s, size: 56, px: 128)
                                RowText(title: s.title, sub: s.artist, hot: player.current?.id == s.id)
                                Spacer()
                            }.padding(.horizontal, 12).padding(.vertical, 6)
                        }
                    }
                }
            }
        }
    }

    // MARK: online (your own songs first, then the internet; found as you type)

    @ViewBuilder private var onlineBody: some View {
        let t = q.trimmingCharacters(in: .whitespaces)
        let hits = t.isEmpty ? [] : songs.filter { $0.title.localizedCaseInsensitiveContains(t) || $0.artist.localizedCaseInsensitiveContains(t) || $0.album.localizedCaseInsensitiveContains(t) }
        if t.isEmpty { emptyText("Type to find a song on this iPad or on the internet.") }
        else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !hits.isEmpty {
                        sectionTitle("ON THIS IPAD")
                        ForEach(hits) { s in
                            Button { focused = false; onPick(s) } label: {
                                HStack(spacing: 12) {
                                    Thumb(song: s, size: 56, px: 128)
                                    RowText(title: s.title, sub: s.artist, hot: !online.active && player.current?.id == s.id)
                                    Spacer()
                                }.padding(.horizontal, 12).padding(.vertical, 6)
                            }
                        }
                    }
                    sectionTitle("ONLINE")
                    if results.isEmpty && (loading || !searched) {
                        HStack { Spacer(); PumaLoader(size: 90); Spacer() }.padding(20)
                    } else if results.isEmpty {
                        Text("No online results.").font(.footnote).foregroundStyle(Color.ink.opacity(0.6)).padding(.horizontal, 16).padding(.vertical, 12)
                    } else {
                        ForEach(Array(results.enumerated()), id: \.element.id) { i, s in
                            Button { focused = false; online.play(results, start: i); onClose() } label: {
                                HStack(spacing: 12) {
                                    OnlineThumb(url: s.artwork, size: 56, corner: 8)
                                    RowText(title: s.title, sub: s.artist.isEmpty ? s.source : "\(s.artist) · \(s.source)",
                                            hot: online.active && online.current?.id == s.id)
                                    Spacer()
                                }.padding(.horizontal, 12).padding(.vertical, 6)
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
    }

    private func schedule(_ v: String) {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        if t.isEmpty { results = []; searched = false; loading = false; return }
        loading = true
        let sources = OnlineSource.all(st.onlineSources).filter { $0.kind != .web }         // a hidden browser is too slow for search-as-you-type here
        task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let r = await OnlineSearch.merged(sources, t)
            if Task.isCancelled { return }
            results = r.songs
            searched = true
            loading = false
        }
    }

    private func emptyText(_ t: String) -> some View {
        Text(t).foregroundStyle(Color.ink.opacity(0.6)).multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - small pieces

struct RowText: View {
    let title: String
    let sub: String
    var hot = false
    @EnvironmentObject var st: MusicSettings
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 17)).foregroundStyle(hot ? st.accentColor : Color.ink).lineLimit(1)
            Text(sub).font(.system(size: 14)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
        }
    }
}

struct MusicTopBar<Trailing: View>: View {
    let title: String
    let trailing: Trailing
    @EnvironmentObject var ui: MusicUI
    init(_ title: String, @ViewBuilder trailing: () -> Trailing) { self.title = title; self.trailing = trailing() }
    var body: some View {
        HStack {
            Button { ui.pop() } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
            Text(title).font(.system(size: 20)).lineLimit(1)
            Spacer()
            trailing
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 4)
    }
}

extension MusicTopBar where Trailing == EmptyView {
    init(_ title: String) { self.title = title; self.trailing = EmptyView() }
}

struct EmptyNote: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note").font(.system(size: 40)).foregroundStyle(Color.ink.opacity(0.3)).modifier(Floaty())
            Text(text).foregroundStyle(Color.ink.opacity(0.65)).multilineTextAlignment(.center)
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// List / Grid / Orbit switch for pages that can show them.
struct ViewMenu: View {
    var allowGrid = true
    @EnvironmentObject var st: MusicSettings
    var body: some View {
        Menu {
            Picker("View", selection: Binding(
                get: { st.songsOrbit ? 2 : (allowGrid && st.songsGrid) ? 1 : 0 },
                set: { st.songsOrbit = $0 == 2; st.songsGrid = $0 == 1 })) {
                Text("List").tag(0)
                if allowGrid { Text("Grid").tag(1) }
                Text("Orbit").tag(2)
            }.pickerStyle(.menu)
        } label: { Image(systemName: "square.grid.2x2").font(.system(size: 18)).foregroundStyle(Color.ink).frame(width: 48, height: 44) }
    }
}

/// The page background; a change of background is wiped in by a circle growing from the top right.
struct ThemeBackdrop: View {
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var player: MusicPlayer
    @State private var oldBg: Int? = nil
    @State private var reveal: CGFloat = 1

    var body: some View {
        GeometryReader { g in
            ZStack {
                layer(st.bgMode)
                if let o = oldBg { wipe(o, g.size) }
            }
        }
        .ignoresSafeArea()
        .onChange(of: st.bgMode) { old, _ in
            oldBg = old; reveal = 0.001
            withAnimation(.easeInOut(duration: 0.8)) { reveal = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { oldBg = nil }
        }
    }

    private func wipe(_ mode: Int, _ size: CGSize) -> some View {
        let d: CGFloat = max(size.width, size.height) * 2.6 * reveal
        let hole = Circle().frame(width: d, height: d).position(x: size.width - 60, y: 60).blendMode(.destinationOut)
        let mask = Rectangle().fill(Color.black).overlay(hole).compositingGroup()
        return layer(mode).mask(mask)
    }

    @ViewBuilder private func layer(_ m: Int) -> some View {
        if m == 1 { Color.black.ignoresSafeArea() }
        else if m == 3 { Color.white.ignoresSafeArea() }
        else if m == 2, let data = st.bgImage, let img = UIImage(data: data) {
            Color.clear.overlay { Image(uiImage: img).resizable().scaledToFill() }.clipped().overlay(Color.black.opacity(0.4)).ignoresSafeArea()
        } else { ArtBackground(song: player.current) }
    }
}

struct MiniPlayer: View {
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var ui: MusicUI
    @EnvironmentObject var online: OnlinePlayer
    var body: some View {
        if online.active, let s = online.current {
            dock(
                left: { OnlineThumb(url: s.artwork, size: 46, corner: 12); RowText(title: s.title, sub: s.artist.isEmpty ? s.source : s.artist) },
                centre: {
                    ctl("backward.fill") { online.prev() }
                    playButton(online.playing) { online.toggle() }
                    ctl("forward.fill") { online.next() }
                },
                right: {
                    if online.loading { PumaLoader(size: 22) }
                    ctl("list.bullet", size: 17) { ui.push(.queue) }
                    ctl("xmark", size: 15) { online.stop() }
                })
        } else if let s = player.current {
            dock(
                left: { Thumb(song: s, size: 46, px: 96, corner: 12); RowText(title: s.title, sub: s.artist) },
                centre: {
                    ctl("backward.fill") { player.prev() }
                    playButton(player.playing) { player.toggle() }
                    ctl("forward.fill") { player.next() }
                },
                right: { ctl("list.bullet", size: 17) { ui.push(.queue) } })
        }
    }

    /// Title on the left, transport controls in the middle, extras on the right.
    private func dock<L: View, C: View, R: View>(@ViewBuilder left: () -> L, @ViewBuilder centre: () -> C, @ViewBuilder right: () -> R) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) { left() }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 18) { centre() }
            HStack(spacing: 4) { right() }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color.ink.opacity(0.08)))
        .padding(.horizontal, 14).padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture { ui.push(.now) }
    }

    private func ctl(_ icon: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button { action(); controlsPulse += 1 } label: {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(on ? st.accentColor : Color.ink.opacity(0.8)).frame(width: 52, height: 52)
        }
    }

    /// Wide, flat chevron. Generous invisible touch target, no plate.
    private var chevron: some View {
        Canvas { ctx, size in
            let sw: CGFloat = 2.8
            var p = Path()
            p.move(to: CGPoint(x: sw / 2, y: sw / 2))
            p.addLine(to: CGPoint(x: size.width / 2, y: size.height - sw / 2))
            p.addLine(to: CGPoint(x: size.width - sw / 2, y: sw / 2))
            let style = { (w: CGFloat) in StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
            ctx.stroke(p, with: .color(.white.opacity(0.05)), style: style(sw * 3.4))
            ctx.stroke(p, with: .color(.white.opacity(0.09)), style: style(sw * 2.2))
            ctx.stroke(p, with: .linearGradient(Gradient(colors: [.white, .white.opacity(0.6)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)), style: style(sw))
            ctx.stroke(p, with: .color(.white.opacity(0.9)), style: style(sw * 0.3))
        }
        .frame(width: 34, height: 9)
        .padding(.top, 8)
        .frame(width: 160, height: 40, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { showTopTabs = true; topTabsPulse += 1 }
        .gesture(DragGesture().onEnded { v in if v.translation.height > 10 { showTopTabs = true; topTabsPulse += 1 } })
    }
}

/// Wraps the UIKit gallery and the "Something has changed…" secret.
struct InfinityHost: View {
    let sorted: [Song]
    let active: Bool
    let focus: InfinityFocus?
    let onPlay: (Song) -> Void
    let onPinch: () -> Void
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @State private var order: [Song] = []

    var body: some View {
        InfiniteGalleryView(
            songs: order, accent: st.accentColor, active: active, displayNames: st.infinityNames,
            usePhotos: st.useInfinityPhotos, photoFolders: st.infinityFolders, density: st.infinityDensity,
            focus: focus, sinsFound: $st.sinsFound,
            onPlay: { i in if order.indices.contains(i) { onPlay(order[i]) } },
            onPinch: onPinch,
            onSecret: {
                let again = st.sinsFound
                st.sinsFound = true
                st.hubSins.toggle()
                ui.toast(again ? "Something has changed again..." : "Something has changed...", color: Color(hex: 0xDC143C))
            })
        .background(Color.black)
        .onAppear { if order.isEmpty { order = sorted.shuffled() } }
        .onChange(of: sorted) { _, s in order = s.shuffled() }
    }
}

struct InfinitySearch: View {
    let songs: [Song]
    var onlineMode = false
    let onClose: () -> Void
    let onPick: (Song) -> Void
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var online: OnlinePlayer
    @State private var q = ""
    @State private var results: [OnlineSong] = []
    @State private var loading = false
    @State private var searched = false
    @State private var task: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { focused = false; task?.cancel(); onClose() } label: { Image(systemName: "chevron.left").font(.title3).frame(width: 44, height: 44) }
                TextField(onlineMode ? "Search your songs and the internet" : "Search songs, artists, albums", text: $q)
                    .focused($focused).textFieldStyle(.plain).padding(10)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.ink.opacity(0.08)))
                    .padding(.trailing, 12)
                if onlineMode { Image(systemName: "globe").foregroundStyle(st.accentColor).padding(.trailing, 14) }
            }
            .foregroundStyle(Color.ink)
            if onlineMode { onlineBody } else { offlineBody }
        }
        .background(Color.black.opacity(0.92))
        .onAppear { focused = true }
        .onChange(of: q) { _, v in if onlineMode { schedule(v) } }
        .onDisappear { task?.cancel() }
    }

    // MARK: offline (the library)

    @ViewBuilder private var offlineBody: some View {
        let t = q.trimmingCharacters(in: .whitespaces)
        let hits = t.isEmpty ? [] : songs.filter { $0.title.localizedCaseInsensitiveContains(t) || $0.artist.localizedCaseInsensitiveContains(t) || $0.album.localizedCaseInsensitiveContains(t) }
        if q.isEmpty { emptyText("Type to find a song in the Infinity space.") }
        else if hits.isEmpty { emptyText("No matches.") }
        else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(hits) { s in
                        Button { focused = false; onPick(s) } label: {
                            HStack(spacing: 12) {
                                Thumb(song: s, size: 56, px: 128)
                                RowText(title: s.title, sub: s.artist, hot: player.current?.id == s.id)
                                Spacer()
                            }.padding(.horizontal, 12).padding(.vertical, 6)
                        }
                    }
                }
            }
        }
    }

    // MARK: online (your own songs first, then the internet; found as you type)

    @ViewBuilder private var onlineBody: some View {
        let t = q.trimmingCharacters(in: .whitespaces)
        let hits = t.isEmpty ? [] : songs.filter { $0.title.localizedCaseInsensitiveContains(t) || $0.artist.localizedCaseInsensitiveContains(t) || $0.album.localizedCaseInsensitiveContains(t) }
        if t.isEmpty { emptyText("Type to find a song on this iPad or on the internet.") }
        else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !hits.isEmpty {
                        sectionTitle("ON THIS IPAD")
                        ForEach(hits) { s in
                            Button { focused = false; onPick(s) } label: {
                                HStack(spacing: 12) {
                                    Thumb(song: s, size: 56, px: 128)
                                    RowText(title: s.title, sub: s.artist, hot: !online.active && player.current?.id == s.id)
                                    Spacer()
                                }.padding(.horizontal, 12).padding(.vertical, 6)
                            }
                        }
                    }
                    sectionTitle("ONLINE")
                    if results.isEmpty && (loading || !searched) {
                        HStack { Spacer(); PumaLoader(size: 90); Spacer() }.padding(20)
                    } else if results.isEmpty {
                        Text("No online results.").font(.footnote).foregroundStyle(Color.ink.opacity(0.6)).padding(.horizontal, 16).padding(.vertical, 12)
                    } else {
                        ForEach(Array(results.enumerated()), id: \.element.id) { i, s in
                            Button { focused = false; online.play(results, start: i); onClose() } label: {
                                HStack(spacing: 12) {
                                    OnlineThumb(url: s.artwork, size: 56, corner: 8)
                                    RowText(title: s.title, sub: s.artist.isEmpty ? s.source : "\(s.artist) · \(s.source)",
                                            hot: online.active && online.current?.id == s.id)
                                    Spacer()
                                }.padding(.horizontal, 12).padding(.vertical, 6)
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
    }

    private func schedule(_ v: String) {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        if t.isEmpty { results = []; searched = false; loading = false; return }
        loading = true
        let sources = OnlineSource.all(st.onlineSources).filter { $0.kind != .web }         // a hidden browser is too slow for search-as-you-type here
        task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let r = await OnlineSearch.merged(sources, t)
            if Task.isCancelled { return }
            results = r.songs
            searched = true
            loading = false
        }
    }

    private func emptyText(_ t: String) -> some View {
        Text(t).foregroundStyle(Color.ink.opacity(0.6)).multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - small pieces

struct RowText: View {
    let title: String
    let sub: String
    var hot = false
    @EnvironmentObject var st: MusicSettings
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 17)).foregroundStyle(hot ? st.accentColor : Color.ink).lineLimit(1)
            Text(sub).font(.system(size: 14)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
        }
    }
}

struct MusicTopBar<Trailing: View>: View {
    let title: String
    let trailing: Trailing
    @EnvironmentObject var ui: MusicUI
    init(_ title: String, @ViewBuilder trailing: () -> Trailing) { self.title = title; self.trailing = trailing() }
    var body: some View {
        HStack {
            Button { ui.pop() } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
            Text(title).font(.system(size: 20)).lineLimit(1)
            Spacer()
            trailing
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 4)
    }
}

extension MusicTopBar where Trailing == EmptyView {
    init(_ title: String) { self.title = title; self.trailing = EmptyView() }
}

struct EmptyNote: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note").font(.system(size: 40)).foregroundStyle(Color.ink.opacity(0.3)).modifier(Floaty())
            Text(text).foregroundStyle(Color.ink.opacity(0.65)).multilineTextAlignment(.center)
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// List / Grid / Orbit switch for pages that can show them.
struct ViewMenu: View {
    var allowGrid = true
    @EnvironmentObject var st: MusicSettings
    var body: some View {
        Menu {
            Picker("View", selection: Binding(
                get: { st.songsOrbit ? 2 : (allowGrid && st.songsGrid) ? 1 : 0 },
                set: { st.songsOrbit = $0 == 2; st.songsGrid = $0 == 1 })) {
                Text("List").tag(0)
                if allowGrid { Text("Grid").tag(1) }
                Text("Orbit").tag(2)
            }.pickerStyle(.menu)
        } label: { Image(systemName: "square.grid.2x2").font(.system(size: 18)).foregroundStyle(Color.ink).frame(width: 48, height: 44) }
    }
}

/// The page background; a change of background is wiped in by a circle growing from the top right.
struct ThemeBackdrop: View {
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var player: MusicPlayer
    @State private var oldBg: Int? = nil
    @State private var reveal: CGFloat = 1

    var body: some View {
        GeometryReader { g in
            ZStack {
                layer(st.bgMode)
                if let o = oldBg { wipe(o, g.size) }
            }
        }
        .ignoresSafeArea()
        .onChange(of: st.bgMode) { old, _ in
            oldBg = old; reveal = 0.001
            withAnimation(.easeInOut(duration: 0.8)) { reveal = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { oldBg = nil }
        }
    }

    private func wipe(_ mode: Int, _ size: CGSize) -> some View {
        let d: CGFloat = max(size.width, size.height) * 2.6 * reveal
        let hole = Circle().frame(width: d, height: d).position(x: size.width - 60, y: 60).blendMode(.destinationOut)
        let mask = Rectangle().fill(Color.black).overlay(hole).compositingGroup()
        return layer(mode).mask(mask)
    }

    @ViewBuilder private func layer(_ m: Int) -> some View {
        if m == 1 { Color.black.ignoresSafeArea() }
        else if m == 3 { Color.white.ignoresSafeArea() }
        else if m == 2, let data = st.bgImage, let img = UIImage(data: data) {
            Color.clear.overlay { Image(uiImage: img).resizable().scaledToFill() }.clipped().overlay(Color.black.opacity(0.4)).ignoresSafeArea()
        } else { ArtBackground(song: player.current) }
    }
}

struct MiniPlayer: View {
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var ui: MusicUI
    @EnvironmentObject var online: OnlinePlayer
    var body: some View {
        if online.active, let s = online.current {
            dock {
                OnlineThumb(url: s.artwork, size: 46, corner: 12)
                RowText(title: s.title, sub: s.artist.isEmpty ? s.source : s.artist)
                Spacer(minLength: 8)
                if online.loading { PumaLoader(size: 22) }
                ctl("backward.fill") { online.prev() }
                playButton(online.playing) { online.toggle() }
                ctl("forward.fill") { online.next() }
                ctl("xmark", size: 15) { online.stop() }
            }
        } else if let s = player.current {
            dock {
                Thumb(song: s, size: 46, px: 96, corner: 12)
                RowText(title: s.title, sub: s.artist)
                Spacer(minLength: 8)
                ctl("backward.fill") { player.prev() }
                playButton(player.playing) { player.toggle() }
                ctl("forward.fill") { player.next() }
            }
        }
    }

    private func dock<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) { content() }
            .foregroundStyle(Color.ink)
            .padding(.leading, 10).padding(.trailing, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.ink.opacity(0.08)))
            .padding(.horizontal, 14).padding(.bottom, 4)
            .contentShape(Rectangle())
            .onTapGesture { ui.push(.now) }
    }

    private func ctl(_ icon: String, size: CGFloat = 19, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .semibold)).foregroundStyle(Color.ink).frame(width: 44, height: 44)
        }.buttonStyle(SquishStyle())
    }

    private func playButton(_ playing: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 20, weight: .bold))
                .foregroundStyle(Color.ink)
                .contentTransition(.symbolEffect(.replace)).animation(.snappy, value: playing)
                .frame(width: 48, height: 48).background(Circle().fill(Color.ink.opacity(0.16)))
        }.buttonStyle(SquishStyle())
    }
}

// MARK: - lists

struct SongList: View {
    let list: [Song]
    var playlist: String? = nil
    var queue: [Song]? = nil
    var stateKey: String? = nil
    /// Only the main Songs tab (stateKey "songs") follows the list/grid switch in the top bar.
    @EnvironmentObject var st: MusicSettings

    var body: some View {
        if list.isEmpty { EmptyNote("Nothing here yet.") }
        else if st.songsOrbit && (stateKey == "songs" || playlist != nil) { OrbitView(list: list) }
        else if st.songsGrid && (stateKey == "songs" || playlist != nil) {
            GeometryReader { geo in
                let cols = max(2, Int(geo.size.width / 190))
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: cols), spacing: 16) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, s in SongTile(song: s, list: list, index: i, playlist: playlist) }
                    }
                    .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 90)
                }
                .modifier(ScrolledFade())
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, s in SongRow(song: s, list: queue ?? list, index: queue?.firstIndex { $0.id == s.id } ?? i, playlist: playlist, swipe: playlist != nil || queue != nil) }
                }
                .padding(.bottom, 80)
            }
            .modifier(ScrolledFade())
        }
    }
}

/// Grid cell of the Songs tab: big cover, title, artist and the 3-dot menu.
struct SongTile: View {
    let song: Song
    let list: [Song]
    let index: Int
    let playlist: String?
    @EnvironmentObject var player: MusicPlayer
    @ObservedObject private var sel = SelectionState.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { GeometryReader { g in Thumb(song: song, size: g.size.width, px: 400, corner: 14) } }
                .overlay(alignment: .topLeading) { if sel.on { SelectDot(picked: sel.has(song)).padding(6) } }
                .clipShape(RoundCornerShape14())
            HStack(alignment: .top, spacing: 0) {
                RowText(title: song.title, sub: song.artist, hot: player.current?.id == song.id)
                Spacer(minLength: 0)
                SongMenu(song: song, playlist: playlist).frame(width: 34, height: 34).offset(x: 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if sel.on { sel.toggle(song) } else { player.playList(list, start: index) } }
        .onLongPressGesture(minimumDuration: 0.4) { if !sel.on { sel.begin(song) } }
    }
}

private struct RoundCornerShape14: Shape {
    func path(in rect: CGRect) -> Path { RoundedRectangle(cornerRadius: 14, style: .continuous).path(in: rect) }
}

struct SongRow: View {
    let song: Song
    let list: [Song]
    let index: Int
    let playlist: String?
    var swipe = false
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @ObservedObject private var sel = SelectionState.shared

    var body: some View {
        HStack(spacing: 12) {
            if sel.on { SelectDot(picked: sel.has(song)) }
            Thumb(song: song, size: 56, px: 128)
            RowText(title: song.title, sub: song.artist, hot: player.current?.id == song.id)
            Spacer()
            SongMenu(song: song, playlist: playlist)
        }
        .padding(.leading, 12).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { if sel.on { sel.toggle(song) } else { player.playList(list, start: index) } }
        .onLongPressGesture(minimumDuration: 0.4) { if !sel.on { sel.begin(song) } }
        .modifier(RowSwipe(on: swipe, playlist: playlist, song: song))
    }
}

/// Swipe left: remove from the playlist, or play next (search).
private struct RowSwipe: ViewModifier {
    let on: Bool
    let playlist: String?
    let song: Song
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    func body(content: Content) -> some View {
        if on {
            if let playlist { content.swipeAct("trash") { st.removeFromPlaylist(playlist, song.id) } }
            else { content.swipeAct("text.insert", tint: .blue) { player.playNext(song) } }
        } else { content }
    }
}

/// The 3-dot menu every song has: play next, add to queue, add to playlist, rename and delete.
struct SongMenu: View {
    let song: Song
    var playlist: String?
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI

    var body: some View {
        Menu {
            Button("Play next") { player.playNext(song); ui.toast("Playing next") }
            Button("Add to queue") { player.addToQueue(song); ui.toast("Added to queue") }
            Button("Add to playlist") { ui.addTo = song }
            if let playlist { Button("Remove from playlist") { st.removeFromPlaylist(playlist, song.id) } }
            Button("Rename") { ui.renameAsk = song }
            Button("Delete", role: .destructive) { ui.deleteAsk = song }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(Color.ink.opacity(0.6)).frame(width: 48, height: 48)
        }
    }
}

struct PlaylistsPage: View {
    let songs: [Song]
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @ObservedObject private var mixed = MixedStore.shared
    @State private var newMixed = false
    @State private var mixedName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 16, alignment: .top)], spacing: 22) {
                    newCard
                    let byId = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    let fav = (st.playlists[FAVOURITES] ?? []).compactMap { byId[$0] }
                    card(FAVOURITES, kind: 2, count: fav.count, covers: fav.prefix(4).map { .local($0) }, icon: "heart.fill", delete: nil)
                    ForEach(mixed.names, id: \.self) { n in
                        let items = mixed.lists[n] ?? []
                        card(n, kind: 4, count: items.count, covers: covers(items, byId), icon: "square.stack", delete: { mixed.delete(n) })
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .alert("New playlist", isPresented: $newMixed) {
            TextField("Name", text: $mixedName)
            Button("Cancel", role: .cancel) { mixedName = "" }
            Button("Create") { mixed.create(mixedName); mixedName = "" }
        }
    }

    private enum Cov { case local(Song), online(String?) }

    private func covers(_ items: [MixedItem], _ byId: [Int64: Song]) -> [Cov] {
        var out: [Cov] = []
        for it in items {
            if let id = it.localId, let s = byId[id] { out.append(.local(s)) }
            else if let o = it.online { out.append(.online(o.artwork)) }
            if out.count == 4 { break }
        }
        return out
    }

    @ViewBuilder private func cover(_ c: Cov, _ side: CGFloat) -> some View {
        switch c {
        case .local(let s): Thumb(song: s, size: side, px: 220, corner: 0)
        case .online(let u): OnlineThumb(url: u, size: side, corner: 0)
        }
    }

    private var newCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(0.07))
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(st.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                Image(systemName: "plus").font(.system(size: 34, weight: .light)).foregroundStyle(st.accentColor)
            }.aspectRatio(1, contentMode: .fit)
            Text("New playlist").font(.system(size: 15, weight: .semibold)).foregroundStyle(st.accentColor).lineLimit(1)
            Text(" ").font(.system(size: 13))
        }
        .contentShape(Rectangle())
        .onTapGesture { newMixed = true }
    }

    private func card(_ n: String, kind: Int, count: Int, covers cv: [Cov], icon: String, delete: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                let w = g.size.width
                ZStack {
                    LinearGradient(colors: [Color(hue: 0.62, saturation: 0.45, brightness: 0.40), Color(hue: 0.75, saturation: 0.55, brightness: 0.22)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    if cv.isEmpty {
                        Image(systemName: icon).font(.system(size: w / 3)).foregroundStyle(Color.ink.opacity(0.55))
                    } else if cv.count < 4 {
                        cover(cv[0], w)
                    } else {
                        VStack(spacing: 0) {
                            HStack(spacing: 0) { cover(cv[0], w / 2); cover(cv[1], w / 2) }
                            HStack(spacing: 0) { cover(cv[2], w / 2); cover(cv[3], w / 2) }
                        }
                    }
                }
                .frame(width: w, height: w)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            }
            .aspectRatio(1, contentMode: .fit)
            Text(n).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
            Text("\(count) song\(count == 1 ? "" : "s")").font(.system(size: 13)).foregroundStyle(Color.ink.opacity(0.55))
        }
        .contentShape(Rectangle())
        .onTapGesture { ui.push(.detail(kind: kind, key: n)) }
        .contextMenu { if let delete { Button("Delete playlist", role: .destructive, action: delete) } }
    }

    /// Every playlist: songs from this iPad and from online in one list.
    private var mixedBlock: some View {
        let have = Set(songs.map(\.id))
        return block("PLAYLISTS", new: { newMixed = true }) {
            row(FAVOURITES, icon: "heart.fill", count: (st.playlists[FAVOURITES] ?? []).filter { have.contains($0) }.count, kind: 2, delete: nil)
            ForEach(mixed.names, id: \.self) { n in
                row(n, icon: "square.stack", count: mixed.lists[n]?.count ?? 0, kind: 4, delete: { mixed.delete(n) })
            }
        }
    }

    private var offline: some View {
        let names = [FAVOURITES] + st.playlists.keys.filter { $0 != FAVOURITES }.sorted()
        let have = Set(songs.map(\.id))
        return block("OFFLINE PLAYLISTS", new: { ui.newPlaylistFor = .init(song: nil) }) {
            ForEach(names, id: \.self) { n in
                row(n, icon: n == FAVOURITES ? "heart.fill" : "list.bullet", count: (st.playlists[n] ?? []).filter { have.contains($0) }.count,
                    kind: 2, delete: n == FAVOURITES ? nil : { st.deletePlaylist(n) })
            }
        }
    }

    private var online: some View {
        block("ONLINE PLAYLISTS", new: { ui.newOnlinePlaylistFor = .init(song: nil) }) {
            ForEach(st.onlinePlaylists.keys.sorted(), id: \.self) { n in
                row(n, icon: "globe", count: st.onlinePlaylists[n]?.count ?? 0, kind: 3, delete: { st.deleteOnlinePlaylist(n) })
            }
        }
    }

    private func block<C: View>(_ title: String, new: @escaping () -> Void, @ViewBuilder rows: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor).padding(.horizontal, 16).padding(.top, 14)
            Button(action: new) {
                HStack(spacing: 16) { Image(systemName: "plus"); Text("New playlist").font(.system(size: 17)); Spacer() }
                    .foregroundStyle(st.accentColor).padding(16)
            }
            rows()
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
    }

    private func row(_ n: String, icon: String, count: Int, kind: Int, delete: (() -> Void)?) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).foregroundStyle(Color.ink.opacity(0.8)).frame(width: 24)
            RowText(title: n, sub: "\(count) song\(count == 1 ? "" : "s")")
            Spacer()
            if let delete {
                Menu { Button("Delete playlist", role: .destructive, action: delete) } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Color.ink.opacity(0.6)).frame(width: 48, height: 48)
                }
            } else { Spacer().frame(width: 48) }
        }
        .padding(.leading, 16).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { ui.push(.detail(kind: kind, key: n)) }
    }
}

struct ArtistsPage: View {
    let songs: [Song]
    @EnvironmentObject var ui: MusicUI
    var body: some View {
        let groups = Dictionary(grouping: songs, by: \.artist).sorted { $0.key.lowercased() < $1.key.lowercased() }
        if groups.isEmpty { EmptyNote("No artists.") }
        else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups, id: \.key) { g in
                        HStack(spacing: 12) {
                            Thumb(song: g.value.first, size: 56, px: 128, corner: 28)
                            RowText(title: g.key, sub: "\(g.value.count) song\(g.value.count == 1 ? "" : "s")")
                            Spacer()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture { ui.push(.detail(kind: 0, key: g.key)) }
                    }
                }.padding(.bottom, 24)
            }
        }
    }
}

struct FoldersPage: View {
    let songs: [Song]
    @EnvironmentObject var ui: MusicUI
    var body: some View {
        let groups = Dictionary(grouping: songs, by: \.folder).sorted { $0.key.lowercased() < $1.key.lowercased() }
        if groups.isEmpty { EmptyNote("No folders.") }
        else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups, id: \.key) { g in
                        HStack(spacing: 16) {
                            Image(systemName: "folder.fill").foregroundStyle(Color.ink.opacity(0.8)).frame(width: 24)
                            RowText(title: g.key.isEmpty ? "Music" : (g.key as NSString).lastPathComponent,
                                    sub: "\(g.value.count) songs · /Music" + (g.key.isEmpty ? "" : "/" + g.key))
                            Spacer()
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .contentShape(Rectangle())
                        .onTapGesture { ui.push(.detail(kind: 1, key: g.key)) }
                    }
                }.padding(.bottom, 24)
            }
        }
    }
}

struct DetailScreen: View {
    let kind: Int
    let key: String
    let songs: [Song]
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var player: MusicPlayer

    var body: some View {
        let byId = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        let list: [Song]
        switch kind {
        case 0: list = songs.filter { $0.artist == key }.sorted { $0.title.lowercased() < $1.title.lowercased() }
        case 1: list = songs.filter { $0.folder == key }.sorted { $0.title.lowercased() < $1.title.lowercased() }
        default: list = (st.playlists[key] ?? []).compactMap { byId[$0] }
        }
        let title = kind == 1 ? (key.isEmpty ? "Music" : (key as NSString).lastPathComponent) : key
        return VStack(spacing: 0) {
            MusicTopBar(title) { if kind == 2 { ViewMenu(allowGrid: true) } }
            SongList(list: list, playlist: kind == 2 ? key : nil)
            MiniPlayer()
        }.overlay(alignment: .bottomTrailing) {
            if !list.isEmpty {
                ShuffleFab { player.shuffleAll(list) }.padding(.trailing, 16).padding(.bottom, 90)
            }
        }
    }
}
