import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The Video page: folders, playlists, Local History (the bill printer), long-press actions.

/// Opens the Video page full screen (like the Android activity) and returns to Home when it closes.
struct VideoEntry: View {
    @Binding var selection: AppSection?
    @State private var presented = false
    var body: some View {
        Color.black.ignoresSafeArea()
            .onAppear { presented = true }
            .fullScreenCover(isPresented: $presented, onDismiss: { selection = .home }) {
                VideoRootView(close: { presented = false })
            }
    }
}

/// What was long-pressed.
enum VTarget: Identifiable {
    case vid(Video, String?)          // a video; the playlist it was pressed in, if any
    case folder(String)
    case playlist(String)
    var id: String {
        switch self {
        case .vid(let v, let p): return "v:" + v.rel + "|" + (p ?? "")
        case .folder(let f): return "f:" + f
        case .playlist(let n): return "p:" + n
        }
    }
}

private struct PaperScrollKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// A scroll view that reports how far it moved, so the ink on the paper can travel with it.
private struct PaperScroll<Content: View>: View {
    @Binding var offset: CGFloat
    let content: Content
    init(offset: Binding<CGFloat>, @ViewBuilder content: () -> Content) { self._offset = offset; self.content = content() }
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                GeometryReader { g in
                    Color.clear.preference(key: PaperScrollKey.self, value: -g.frame(in: .named("paperScroll")).minY)
                }
                .frame(height: 0)
                content
            }
        }
        .coordinateSpace(name: "paperScroll")
        .onPreferenceChange(PaperScrollKey.self) { offset = $0 }
    }
}

// MARK: - root

struct VideoRootView: View {
    let close: () -> Void
    @StateObject private var store = VideoStore()
    @AppStorage("video_ui_grid") private var grid = false
    @AppStorage("video_receipt_side") private var receiptSide = "right"

    @State private var receiptTorn = false
    @State private var receiptShown = receiptFirst
    @State private var receiptH: CGFloat = 0
    @State private var rawHistory: [HistoryItem] = []
    @State private var folder: String? = nil
    @State private var showAll = false
    @State private var inPlaylists = false
    @State private var inNetwork = false
    @State private var inWeb = false
    @State private var settingsOpen = false
    @State private var webWatch: VideoWebWatch?
    private var inSub: Bool { inNetwork || inWeb }
    @State private var netOpen: NetStream? = nil
    @State private var playlist: String? = nil
    @State private var playlists: [(name: String, ids: [String])] = []
    @State private var target: VTarget? = nil
    @State private var request: PlayRequest? = nil
    @State private var opening = false
    @State private var adding = false
    @State private var paperScroll: CGFloat = 0
    @State private var toastText: String? = nil
    @State private var undo: VideoUndo? = nil

    // MARK: derived

    private var videos: [Video] { store.videos }
    private var byId: [String: Video] { Dictionary(videos.map { ($0.rel, $0) }, uniquingKeysWith: { a, _ in a }) }

    /// Library videos that were deleted since drop out of the history; files opened from elsewhere stay.
    private var history: [HistoryItem] {
        if !store.loaded { return rawHistory }
        let ids = byId
        return rawHistory.filter { h in h.libRel.map { ids[$0] != nil } ?? true }
    }
    private var folders: [(path: String, list: [Video])] {
        let g = Dictionary(grouping: videos, by: { $0.folder })
        return g.map { (path: $0.key, list: $0.value) }
            .sorted { Self.folderName($0.path).lowercased() < Self.folderName($1.path).lowercased() }
    }
    private var lastFolder: String? {
        guard let r = history.first?.libRel, let v = byId[r] else { return nil }
        return v.folder
    }
    private var shown: [Video] { folder == nil ? [] : videos.filter { $0.folder == folder! } }
    private var playlistVideos: [Video] {
        guard let p = playlist else { return [] }
        let ids = playlists.first { $0.name == p }?.ids ?? []
        let map = byId
        return ids.compactMap { map[$0] }
    }

    nonisolated static func folderName(_ path: String) -> String { path.isEmpty ? "Internal memory" : (path as NSString).lastPathComponent }

    private var receiptVisible: Bool {
        store.loaded && !videos.isEmpty && folder == nil && !showAll && !inPlaylists && !inSub && !history.isEmpty && !receiptTorn
    }

    private var title: String {
        if inWeb { return webWatch?.song.title ?? "Websites" }
        if inNetwork { return netOpen?.name ?? "Network" }
        if showAll { return "Local History" }
        if let p = playlist { return p }
        if inPlaylists { return "Playlists" }
        if let f = folder { return Self.folderName(f) }
        return "Videos"
    }
    private var subtitle: String {
        if inWeb { return webWatch?.site.name ?? "Your video websites" }
        if inNetwork { return netOpen.map { plural($0.count, "channel") } ?? plural(NetStore.load().count, "saved stream") }
        if !store.loaded { return "" }
        if showAll { return plural(history.count, "video") }
        if playlist != nil { return plural(playlistVideos.count, "video") }
        if inPlaylists { return plural(playlists.count, "playlist") }
        if folder != nil { return plural(shown.count, "video") }
        return plural(videos.count, "video") + " · " + plural(folders.count, "folder")
    }
    private var showGridToggle: Bool { !inSub && store.loaded && !videos.isEmpty && !(inPlaylists && playlist == nil) }

    // MARK: body

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                VStack(spacing: 0) {
                    header
                    mainArea(width: geo.size.width, landscape: landscape)
                }
                floatingPlay
                overlays
                if target != nil {
                    VideoActionHost(target: $target, videos: videos, onChanged: { refresh() },
                                    toast: { show($0) }, postUndo: { undo = $0 })
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .sheet(isPresented: $settingsOpen) { VideoSettingsView() }
            // a second .fileImporter on the same view would silently replace the first, so this one sits one level down
            .fileImporter(isPresented: $adding, allowedContentTypes: videoPickerTypes + [.folder], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r {
                    let top = Set((try? FileManager.default.contentsOfDirectory(atPath: VideoStore.root.path)) ?? [])
                    LinkedMedia.lastRejected = nil
                    for u in urls {
                        LinkedMedia.add(u, kind: "video", taken: top)
                        if let s = LinkedMedia.newest("video"), s.isDir, PickedName.isGeneric(PickedName.of(u)) {
                            PickedName.ask(current: s.name) { n in LinkedMedia.rename(s.id, kind: "video", to: n, taken: top); store.reload() }
                        }
                    }
                    store.reload()
                    show(LinkedMedia.lastRejected ?? "Linked \(plural(urls.count, "item"))")
                }
            }
        }
        .background { PaperBackground(scroll: paperScroll) }
        .preferredColorScheme(.light)
        .onAppear { store.reload(); refreshHistory(); refreshPlaylists() }
        .onReceive(NotificationCenter.default.publisher(for: .videoHistoryChanged)) { _ in refreshHistory() }
        .onChange(of: folder) { _, _ in paperScroll = 0 }
        .onChange(of: showAll) { _, _ in paperScroll = 0 }
        .onChange(of: inPlaylists) { _, _ in paperScroll = 0 }
        .onChange(of: playlist) { _, _ in paperScroll = 0 }
        .onChange(of: store.videos) { _, _ in closeVanished() }
        .fullScreenCover(item: $request, onDismiss: { store.reload(); refreshHistory() }) { r in
            VideoPlayerScreen(request: r, close: { request = nil })
        }
        .fileImporter(isPresented: $opening, allowedContentTypes: videoPickerTypes, allowsMultipleSelection: false) { r in
            if case .success(let urls) = r, let u = urls.first {
                request = PlayRequest(items: [PlayItem.external(u)], start: 0)
            }
        }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 0) {
            RoundIconBtn(action: goBack) {
                Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(VP.ink)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(VP.mono(24, .heavy)).tracking(2).foregroundStyle(VP.ink).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(VP.mono(12)).foregroundStyle(VP.pageSub).scribbleUnderline()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            if showGridToggle {
                RoundIconBtn(action: { withAnimation(.easeInOut(duration: 0.2)) { grid.toggle() } }) {
                    LayoutGlyph(showGridIcon: !grid, tint: VP.ink)
                }
            }
            if !showAll && !inSub {
                pill("Add", seed: 12) { adding = true }.padding(.leading, 8)
            }
            if !inSub {
                pill(showAll ? "Clear" : "Open", seed: 11) {
                    if showAll { VideoHistory.clear(); rawHistory = []; showAll = false } else { opening = true }
                }
                .padding(.leading, 8)
            }
            if !showAll && !inSub {
                pill("Stream", seed: 13) { inNetwork = true }.padding(.leading, 8)
                pill("Websites", seed: 14) { inWeb = true }.padding(.leading, 8)
            }
            RoundIconBtn(action: { settingsOpen = true }) {
                Image(systemName: "gearshape").font(.system(size: 17, weight: .semibold)).foregroundStyle(VP.ink)
            }
            .padding(.leading, 8)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func pill(_ text: String, seed: Int, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(VP.mono(14, .bold)).foregroundStyle(VP.ink)
                .padding(.horizontal, 16).padding(.vertical, 7)
                .contentShape(RoundedRectangle(cornerRadius: 18))
                .sketchBorder(seed, 18)
        }
        .buttonStyle(.plain)
    }

    // MARK: main area (the receipt sits over the page in portrait, and to the side in landscape)

    private func sideSheetWidth(_ width: CGFloat) -> CGFloat { min(236, max(width * 0.21, 190)) }

    @ViewBuilder private func mainArea(width: CGFloat, landscape: Bool) -> some View {
        if landscape && receiptVisible {
            let sw = sideSheetWidth(width)
            let colW = sw + 28 + 36
            HStack(spacing: 0) {
                if receiptSide == "left" { receiptColumn(sheetW: sw, colW: colW) }
                page(width: width - colW)
                if receiptSide != "left" { receiptColumn(sheetW: sw, colW: colW) }
            }
        } else {
            ZStack(alignment: .top) {
                page(width: width)
                if receiptVisible {
                    receipt(sheetW: min(300, width - 64), onSwap: nil)
                }
            }
        }
    }

    private func receiptColumn(sheetW: CGFloat, colW: CGFloat) -> some View {
        VStack(spacing: 0) {
            receipt(sheetW: sheetW, onSwap: { withAnimation(.easeInOut(duration: 0.25)) { receiptSide = receiptSide == "left" ? "right" : "left" } })
            Spacer(minLength: 0)
        }
        .frame(width: colW)
        .padding(.top, 6)
    }

    private func receipt(sheetW: CGFloat, onSwap: (() -> Void)?) -> some View {
        ReceiptOverlay(history: history, shown: $receiptShown, savedH: $receiptH, sheetW: sheetW, onSwapSide: onSwap,
                       onPlay: { playHistory($0) },
                       onRemove: { h in VideoHistory.remove(h.uri); rawHistory.removeAll { $0.uri == h.uri } },
                       onTorn: { receiptTorn = true })
            .padding(.top, 6)
    }

    // MARK: pages

    @ViewBuilder private func page(width: CGFloat) -> some View {
        let cols = max(2, Int(width / 250))
        if inWeb {
            VideoWebPage(watching: $webWatch,
                         onPlay: { items, i in request = PlayRequest(items: items, start: i) },
                         toast: { show($0) })
        } else if inNetwork {
            NetworkPage(open: $netOpen,
                        onPlay: { items, i in request = PlayRequest(items: items, start: i) },
                        toast: { show($0) })
        } else if !store.loaded {
            MessageView("Loading…")
        } else if videos.isEmpty {
            MessageView("No videos yet. Tap “Add” to bring some in, or copy videos into Files › On My iPad › probably useless › Videos. MP4, MOV, M4V, 3GP, MKV and WebM play.")
        } else if inPlaylists && playlist == nil {
            PaperScroll(offset: $paperScroll) {
                VStack(spacing: 0) {
                    if playlists.isEmpty {
                        Text("No playlists yet. Long-press a video or folder and choose “Add to playlist”.")
                            .font(VP.mono(13)).foregroundStyle(VP.pageSub).padding(24)
                    }
                    ForEach(playlists, id: \.name) { pl in
                        let n = pl.ids.filter { byId[$0] != nil }.count
                        FolderCard(icon: "music.note.list", name: pl.name, sub: plural(n, "video"), isLast: false, grid: false, outer: 16,
                                   onTap: { playlist = pl.name }, onLong: { target = .playlist(pl.name) })
                    }
                }
                .padding(.top, 4).padding(.bottom, 24)
            }
        } else if let p = playlist {
            if playlistVideos.isEmpty {
                MessageView("This playlist is empty. Long-press a video and choose “Add to playlist”.")
            } else {
                videoCollection(playlistVideos, cols: cols, inPlaylist: p)
            }
        } else if showAll {
            historyPage(cols: cols)
        } else if let f = folder {
            videoCollection(videos.filter { $0.folder == f }, cols: cols, inPlaylist: nil)
        } else {
            foldersPage(cols: cols)
        }
    }

    /// A folder that was linked (not copied) can be removed from the list without touching its files.
    private func removal(for path: String) -> (() -> Void)? {
        guard !path.contains("/"), let src = LinkedMedia.all("video").first(where: { $0.name == path }), src.isDir else { return nil }
        return { LinkedMedia.remove(src.id, kind: "video"); store.reload(); show("Removed \(path) from the list. Its files were not touched.") }
    }

    private func foldersPage(cols: Int) -> some View {
        PaperScroll(offset: $paperScroll) {
            if grid {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: cols), spacing: 12) {
                    FolderCard(icon: "music.note.list", name: "Playlists", sub: plural(playlists.count, "playlist"), isLast: false, grid: true, outer: 0,
                               onTap: { inPlaylists = true }, onLong: nil)
                        .gridCellColumns(cols)
                    ForEach(folders, id: \.path) { f in
                        FolderCard(icon: "folder", name: Self.folderName(f.path), sub: plural(f.list.count, "video"),
                                   isLast: f.path == lastFolder, grid: true, outer: 0,
                                   onTap: { folder = f.path }, onLong: { target = .folder(f.path) }, onRemove: removal(for: f.path))
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
            } else {
                LazyVStack(spacing: 0) {
                    FolderCard(icon: "music.note.list", name: "Playlists", sub: plural(playlists.count, "playlist"), isLast: false, grid: false, outer: 16,
                               onTap: { inPlaylists = true }, onLong: nil)
                    ForEach(folders, id: \.path) { f in
                        FolderCard(icon: "folder", name: Self.folderName(f.path), sub: plural(f.list.count, "video"),
                                   isLast: f.path == lastFolder, grid: false, outer: 16,
                                   onTap: { folder = f.path }, onLong: { target = .folder(f.path) }, onRemove: removal(for: f.path))
                    }
                }
                .padding(.top, 4).padding(.bottom, 24)
            }
        }
    }

    private func videoCollection(_ list: [Video], cols: Int, inPlaylist: String?) -> some View {
        PaperScroll(offset: $paperScroll) {
            if grid {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: cols), spacing: 14) {
                    ForEach(list) { v in
                        VideoGridCell(video: v, onTap: { play(list, v) }, onLong: { target = .vid(v, inPlaylist) })
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(list) { v in
                        VideoRow(video: v, onTap: { play(list, v) }, onLong: { target = .vid(v, inPlaylist) })
                    }
                }
                .padding(.top, 4).padding(.bottom, 24)
            }
        }
    }

    private func historyPage(cols: Int) -> some View {
        PaperScroll(offset: $paperScroll) {
            if grid {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: cols), spacing: 12) {
                    ForEach(history) { h in
                        HistoryGridCell(item: h, url: thumbURL(h), onPlay: { playHistory(h) }, onRemove: { removeHistory(h) })
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(history) { h in
                        HistoryRow(item: h, url: thumbURL(h), onPlay: { playHistory(h) }, onRemove: { removeHistory(h) })
                    }
                }
                .padding(.top, 4).padding(.bottom, 24)
            }
        }
    }

    // MARK: floating button, toast, undo

    private var floatingPlay: some View {
        VStack {
            Spacer()
            HStack {
                if store.loaded && !videos.isEmpty && !inSub, let last = history.first {
                    Button { playHistory(last) } label: {
                        Image(systemName: "play.fill").font(.system(size: 24)).foregroundStyle(VP.ink)
                            .frame(width: 56, height: 56)
                            .background(Circle().fill(Color(hex: 0xF4E8C6)))
                            .sketchBorder(7, 28, width: 2)
                            .shadow(color: Color.black.opacity(0.3), radius: 4, x: 0, y: 3)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 18).padding(.bottom, 18)
                }
                Spacer()
            }
        }
    }

    private var overlays: some View {
        VStack {
            if let t = toastText {
                Text(t).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.85)))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 70)
            }
            Spacer()
            if let u = undo {
                HStack {
                    Text(u.label).foregroundStyle(.white)
                    Spacer()
                    Button("Undo") { u.onUndo(); undo = nil; refresh() }.fontWeight(.bold).foregroundStyle(Color(hex: 0xFFB4AB))
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(hex: 0x2B2B2D)))
                .padding(.horizontal, 20).padding(.bottom, 24)
                .frame(maxWidth: 460)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: u.id) {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if !Task.isCancelled, undo?.id == u.id { u.onCommit(); undo = nil }
                }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: undo?.id)
        .animation(.easeInOut(duration: 0.25), value: toastText)
        .allowsHitTesting(undo != nil)
    }

    private func show(_ s: String) {
        guard !s.isEmpty else { return }
        toastText = s
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toastText == s { toastText = nil }
        }
    }

    // MARK: actions

    private func goBack() {
        if inWeb { if webWatch != nil { webWatch = nil } else { inWeb = false } }
        else if inNetwork { if netOpen != nil { netOpen = nil } else { inNetwork = false } }
        else if showAll { showAll = false }
        else if playlist != nil { playlist = nil }
        else if inPlaylists { inPlaylists = false }
        else if folder != nil { folder = nil }
        else { close() }
    }

    private func refresh() { store.reload(); refreshHistory(); refreshPlaylists() }
    private func refreshHistory() { rawHistory = VideoHistory.load() }
    private func refreshPlaylists() { playlists = VideoPlaylists.all() }

    /// A folder / playlist that no longer exists (emptied, deleted) closes itself.
    private func closeVanished() {
        refreshPlaylists()
        guard store.loaded else { return }
        if let f = folder, !videos.contains(where: { $0.folder == f }) { folder = nil }
        if let p = playlist, !playlists.contains(where: { $0.name == p }) { playlist = nil }
    }

    private func play(_ list: [Video], _ v: Video) {
        let items = list.map { PlayItem(video: $0) }
        let i = list.firstIndex(of: v) ?? 0
        request = PlayRequest(items: items, start: i, library: store.videos)
    }

    private func removeHistory(_ h: HistoryItem) {
        VideoHistory.remove(h.uri); rawHistory.removeAll { $0.uri == h.uri }
    }

    private func thumbURL(_ h: HistoryItem) -> URL? {
        if let r = h.libRel, let v = byId[r] { return v.url }
        return h.bookmark != nil ? URL(fileURLWithPath: "/dev/null") : nil
    }

    private func playHistory(_ h: HistoryItem) {
        if let r = h.libRel, let v = byId[r] {
            let same = videos.filter { $0.folder == v.folder }
            request = PlayRequest(items: same.map { PlayItem(video: $0) }, start: same.firstIndex(of: v) ?? 0, library: store.videos)
            return
        }
        if let bm = h.bookmark {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: bm, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                let item = PlayItem(url: u, title: h.title, key: h.uri, bookmark: bm, scoped: true)
                request = PlayRequest(items: [item], start: 0)
                return
            }
        }
        show("Can't find that video any more")
    }
}

// MARK: - folder card, rows, grid cells

struct FolderCard: View {
    let icon: String
    let name: String
    let sub: String
    let isLast: Bool                 // the folder you were last in: drawn in red pen
    let grid: Bool
    let outer: CGFloat
    let onTap: () -> Void
    let onLong: (() -> Void)?
    var onRemove: (() -> Void)? = nil     // linked folders: stop linking (the files are not touched)

    var body: some View {
        let ink: Color = isLast ? VP.teal : VP.tone(for: name)
        let st: Double = isLast ? 1 : VP.strength(of: ink)
        let seed = Int(Fnv.hash(name))
        let card = Group {
            if grid {
                VStack(spacing: 0) {
                    ZStack {
                        Image(systemName: icon).font(.system(size: 28)).foregroundStyle(ink)
                            .frame(width: 64, height: 64)
                            .sketchBorder(seed &+ 1, 18, color: ink, strength: st)
                    }
                    .frame(maxWidth: .infinity).aspectRatio(1.7, contentMode: .fit)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(name).font(VP.mono(16)).foregroundStyle(ink).lineLimit(1)
                        Text(sub).font(VP.mono(12)).foregroundStyle(ink.opacity(0.72))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                }
                .padding(.bottom, 4)
            } else {
                HStack(spacing: 0) {
                    Image(systemName: icon).font(.system(size: 22)).foregroundStyle(ink)
                        .frame(width: 50, height: 50)
                        .sketchBorder(seed &+ 1, 16, color: ink, strength: st)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(name).font(VP.mono(16)).foregroundStyle(ink).lineLimit(1)
                        Text(sub).font(VP.mono(12)).foregroundStyle(ink.opacity(0.72))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                    Text("\u{203A}").font(.system(size: 20, weight: .bold)).foregroundStyle(ink)
                        .frame(width: 28, height: 28)
                        .sketchBorder(seed &+ 2, 14, color: ink, strength: st)
                        .padding(.horizontal, 4)
                }
                .padding(12)
            }
        }
        card
            .frame(maxWidth: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 26))
            .sketchBorder(seed, 26, color: ink, strength: st)
            .overlay(alignment: .topTrailing) {
                if let onRemove {
                    Button(action: onRemove) {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(ink)
                            .frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.top, grid ? 6 : 0).padding(.trailing, grid ? 8 : 40)
                }
            }
            .padding(.horizontal, outer)
            .padding(.vertical, grid ? 0 : 5)
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.45) {
                if let onLong { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); onLong() }
            }
    }
}

private struct VideoThumbView: View {
    let video: Video
    @State private var img: UIImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VP.surface
            if let img { Image(uiImage: img).resizable().scaledToFill() }
            Text(fmtDuration(video.durationMs)).font(.system(size: 11)).foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.69)))
                .padding(5)
                .opacity(video.durationMs > 0 ? 1 : 0)
        }
        .clipped()
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(VP.ink.opacity(0.8), lineWidth: 1.5))
        .task(id: video.id) {
            let key = "lib:" + video.rel
            img = VideoThumbs.peek(key)
            if img == nil { img = await VideoThumbs.load(key: key, url: video.url) }
        }
    }
}

private struct VideoRow: View {
    let video: Video
    let onTap: () -> Void
    let onLong: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            VideoThumbView(video: video).frame(width: 124, height: 70).clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(video.displayTitle).font(VP.mono(14)).foregroundStyle(VP.tone(for: video.title)).lineLimit(2)
                Text("\(fmtSize(video.size)) · \(video.ext.uppercased())").font(VP.mono(11)).foregroundStyle(VP.pageSub)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14)
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.45) { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); onLong() }
    }
}

private struct VideoGridCell: View {
    let video: Video
    let onTap: () -> Void
    let onLong: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { VideoThumbView(video: video) }
                .clipShape(RoundedRectangle(cornerRadius: 14))
            Text(video.displayTitle).font(VP.mono(12)).foregroundStyle(VP.tone(for: video.title)).lineLimit(2)
                .padding(.top, 6).padding(.horizontal, 2)
            Text("\(fmtSize(video.size)) · \(video.ext.uppercased())").font(VP.mono(11)).foregroundStyle(VP.pageSub).padding(.leading, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.45) { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); onLong() }
    }
}

struct MessageView: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        VStack {
            Text(text).font(VP.mono(14)).foregroundStyle(VP.pageSub).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - long-press actions

struct VideoUndo: Identifiable {
    let id = UUID()
    let label: String
    let onUndo: () -> Void
    let onCommit: () -> Void
}

/// File work for the long-press menu. Everything stays inside Documents/Videos.
enum VideoFiles {
    static var root: URL { VideoStore.root }
    static func url(_ rel: String) -> URL {
        if rel.isEmpty { return root }
        if let linked = LinkedMedia.videoURL(rel) { return linked }
        return root.appendingPathComponent(rel)
    }
    static let trashRoot: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(".VideoTrash", isDirectory: true)
    }()

    static func unique(_ dir: URL, _ name: String) -> URL {
        var dest = dir.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: dest.path) { return dest }
        let ns = name as NSString
        let base = ns.deletingPathExtension, ext = ns.pathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return dest
    }

    /// Every folder inside Documents/Videos (empty ones too), as paths relative to it; "" is the top one.
    static func allFolders() -> [String] {
        var out: [String] = [""]
        let base = root.resolvingSymlinksInPath()
        guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles]) else { return out }
        while let u = en.nextObject() as? URL {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                var rel = u.path
                if rel.hasPrefix(base.path) { rel = String(rel.dropFirst(base.path.count)) }
                while rel.hasPrefix("/") { rel.removeFirst() }
                if !rel.isEmpty { out.append(rel) }
            }
        }
        return out.sorted { VideoRootView.folderName($0).lowercased() < VideoRootView.folderName($1).lowercased() }
    }

    static func rename(_ t: VTarget, to input: String) -> String {
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean.contains("/") { return "That name can't be used" }
        let fm = FileManager.default
        switch t {
        case .vid(let v, _):
            let ext = v.ext
            let newName = (!ext.isEmpty && !clean.lowercased().hasSuffix("." + ext.lowercased())) ? clean + "." + ext : clean
            let dest = v.url.deletingLastPathComponent().appendingPathComponent(newName)
            if fm.fileExists(atPath: dest.path) { return "Couldn't rename (name already exists?)" }
            do { try fm.moveItem(at: v.url, to: dest) } catch { return "Couldn't rename" }
            let parent = (v.rel as NSString).deletingLastPathComponent
            let newRel = parent.isEmpty ? newName : parent + "/" + newName
            moved(v.rel, newRel, title: (newName as NSString).deletingPathExtension)
        case .folder(let path):
            let src = url(path)
            let dest = src.deletingLastPathComponent().appendingPathComponent(clean)
            if fm.fileExists(atPath: dest.path) { return "Couldn't rename (name already exists?)" }
            do { try fm.moveItem(at: src, to: dest) } catch { return "Couldn't rename" }
            let parent = (path as NSString).deletingLastPathComponent
            moved(path, parent.isEmpty ? clean : parent + "/" + clean, title: nil)
        case .playlist: return ""
        }
        return "Renamed"
    }

    /// Everything that remembers a video by its path follows it to the new path.
    static func moved(_ old: String, _ new: String, title: String?) {
        VideoPlaylists.repath(old, new)
        PerVideo.rekey("lib:" + old, "lib:" + new)
        PerVideo.rekeyPrefix(old, new)
        for h in VideoHistory.load() {
            if h.uri == "lib:" + old { VideoHistory.rekey(h.uri, "lib:" + new, title: title) }
            else if h.uri.hasPrefix("lib:" + old + "/") { VideoHistory.rekey(h.uri, "lib:" + new + h.uri.dropFirst(4 + old.count)) }
        }
    }

    static func copyMove(_ t: VTarget, destFolder: String, move: Bool) -> String {
        let rel: String
        switch t {
        case .vid(let v, _): rel = v.rel
        case .folder(let f): rel = f
        case .playlist: return ""
        }
        let src = url(rel)
        let destDir = url(destFolder)
        let target = unique(destDir, src.lastPathComponent)
        do {
            if move { try FileManager.default.moveItem(at: src, to: target) }
            else { try FileManager.default.copyItem(at: src, to: target) }
        } catch { return move ? "Couldn't move" : "Couldn't copy" }
        if move {
            let newRel = destFolder.isEmpty ? target.lastPathComponent : destFolder + "/" + target.lastPathComponent
            moved(rel, newRel, title: nil)
        }
        return (move ? "Moved to " : "Copied to ") + VideoRootView.folderName(destFolder)
    }

    static func newFolder(named name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty || n.contains("/") { return nil }
        let u = root.appendingPathComponent(n, isDirectory: true)
        do { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) } catch { return nil }
        return n
    }

    /// Hidden, not erased: Undo can bring it back during the next few seconds.
    static func stash(_ rel: String) -> (from: URL, trash: URL)? {
        let from = url(rel)
        // a hidden folder next to the file, so it is an instant rename on any drive (no copy)
        let dir = from.deletingLastPathComponent().appendingPathComponent(".vtrash~" + UUID().uuidString.prefix(8), isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let to = dir.appendingPathComponent(from.lastPathComponent)
            try FileManager.default.moveItem(at: from, to: to)
            return (from, to)
        } catch { return nil }
    }
    static func restore(_ f: (from: URL, trash: URL)) {
        let dest = unique(f.from.deletingLastPathComponent(), f.from.lastPathComponent)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: f.trash, to: dest)
        try? FileManager.default.removeItem(at: f.trash.deletingLastPathComponent())
    }
    static func commit(_ f: (from: URL, trash: URL), rel: String) {
        try? FileManager.default.removeItem(at: f.trash.deletingLastPathComponent())
        VideoPlaylists.drop(rel)
        PerVideo.remove("lib:" + rel)
    }
}

private enum VStage { case menu, rename, delete, dest, newDest, addToPlaylist, newPlaylist }

/// The long-press flow: a small menu (Rename, Copy, Move, Add to playlist, Delete) and the dialog each entry opens.
struct VideoActionHost: View {
    @Binding var target: VTarget?
    let videos: [Video]
    let onChanged: () -> Void
    let toast: (String) -> Void
    let postUndo: (VideoUndo) -> Void

    @State private var stage: VStage = .menu
    @State private var move = true
    @State private var text = ""
    @State private var busy = false

    private let card = Color(hex: 0x1A1523)
    private let sub = Color(hex: 0xA79BB8)
    private let accent = Color(hex: 0xFF3B30)
    private let red = Color(hex: 0xFF6B6B)

    private var t: VTarget? { target }

    private var files: [Video] {
        switch t {
        case .vid(let v, _)?: return [v]
        case .folder(let f)?: return videos.filter { $0.folder == f }
        default: return []
        }
    }
    private var title: String {
        switch t {
        case .vid(let v, _)?: return v.title
        case .folder(let f)?: return VideoRootView.folderName(f)
        case .playlist(let n)?: return n
        case nil: return ""
        }
    }
    private var initialName: String {
        switch t {
        case .vid(let v, _)?: return v.displayTitle
        case .folder(let f)?: return (f as NSString).lastPathComponent
        case .playlist(let n)?: return n
        case nil: return ""
        }
    }
    private var isPlaylist: Bool { if case .playlist? = t { return true }; return false }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture { dismiss() }
            VStack(alignment: .leading, spacing: 0) { dialog }
                .padding(24)
                .frame(maxWidth: 400, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(card))
                .padding(24)
        }
        .onChange(of: stage) { _, s in text = (s == .rename) ? initialName : "" }
        .onAppear { stage = .menu; text = "" }
    }

    private func dismiss() { target = nil }

    @ViewBuilder private var dialog: some View {
        switch stage {
        case .menu: menuDialog
        case .rename: renameDialog
        case .delete: deleteDialog
        case .dest: destDialog
        case .newDest: nameDialog(title: "New folder", placeholder: "Folder name", action: move ? "Move" : "Copy") { name in
            guard let t, let made = VideoFiles.newFolder(named: name) else { toast("That name can't be used"); return }
            run { VideoFiles.copyMove(t, destFolder: made, move: move) }
        }
        case .addToPlaylist: playlistDialog
        case .newPlaylist: nameDialog(title: "New playlist", placeholder: "Playlist name", action: "Create") { name in
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if n.isEmpty || (!VideoPlaylists.create(n) && !VideoPlaylists.all().contains(where: { $0.name == n })) {
                toast("That name can't be used")
            } else {
                let added = VideoPlaylists.add(n, files.map { $0.rel })
                toast("Added \(added) to \(n)"); onChanged(); dismiss()
            }
        }
        }
    }

    private func heading(_ s: String, lines: Int = 1) -> some View {
        Text(s).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).lineLimit(lines).padding(.bottom, 12)
    }

    private func opt(_ label: String, _ color: Color = .white, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 16, weight: .medium)).foregroundStyle(color)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 13).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func buttons(_ confirm: String?, _ confirmColor: Color, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 18) {
            Spacer()
            Button("Cancel") { dismiss() }.foregroundStyle(sub)
            if let confirm { Button(confirm, action: action).foregroundStyle(confirmColor).fontWeight(.semibold) }
        }
        .font(.system(size: 16)).padding(.top, 14)
    }

    private var menuDialog: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(title, lines: 2)
            if case .vid(let v, let pl?)? = t {
                opt("Remove from playlist") { VideoPlaylists.removeVideo(pl, v.rel); onChanged(); dismiss() }
            }
            if case .folder(let f)? = t, !f.contains("/"), let src = LinkedMedia.all("video").first(where: { $0.name == f }) {
                opt("Remove from list (keeps the files)", red) {
                    LinkedMedia.remove(src.id, kind: "video"); toast("Removed \(f). Its files were not touched."); onChanged(); dismiss()
                }
            }
            opt("Rename") { stage = .rename }
            if !isPlaylist {
                opt("Copy") { move = false; stage = .dest }
                opt("Move") { move = true; stage = .dest }
                opt("Add to playlist") { stage = .addToPlaylist }
            }
            opt(isPlaylist ? "Delete playlist" : "Delete", red) { stage = .delete }
        }
    }

    private var renameDialog: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Rename")
            field("")
            buttons("Rename", accent) {
                guard let t else { return }
                if case .playlist(let n) = t {
                    toast(VideoPlaylists.rename(n, text) ? "Renamed" : "Couldn't rename"); onChanged(); dismiss()
                } else { run { VideoFiles.rename(t, to: text) } }
            }
        }
    }

    private func field(_ placeholder: String) -> some View {
        TextField(placeholder, text: $text)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .foregroundStyle(.white).tint(accent)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.1)))
    }

    private func nameDialog(title: String, placeholder: String, action: String, _ go: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(title)
            field(placeholder)
            buttons(action, accent) { go(text) }
        }
    }

    private var deleteDialog: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(isPlaylist ? "Delete playlist?" : "Delete?")
            Text(deleteMessage).font(.system(size: 15)).foregroundStyle(sub)
            buttons("Delete", red) {
                guard let t else { return }
                if case .playlist(let n) = t { VideoPlaylists.delete(n); onChanged(); dismiss() }
                else { deleteNow(t) }
            }
        }
    }

    private var deleteMessage: String {
        switch t {
        case .vid(let v, _)?: return "“\(v.title)” will be deleted from this iPad."
        case .folder?: return "The folder “\(title)” and everything in it (\(plural(files.count, "video"))) will be deleted from this iPad."
        case .playlist?: return "The playlist “\(title)” will be removed. Your videos are not deleted."
        case nil: return ""
        }
    }

    private var destDialog: some View {
        let dests = destinations()
        return VStack(alignment: .leading, spacing: 0) {
            heading(move ? "Move to…" : "Copy to…")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    opt("New folder in Videos…", accent) { stage = .newDest }
                    ForEach(dests, id: \.self) { p in
                        Button {
                            guard let t else { return }
                            run { VideoFiles.copyMove(t, destFolder: p, move: move) }
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(VideoRootView.folderName(p)).font(.system(size: 16)).foregroundStyle(.white).lineLimit(1)
                                Text(p.isEmpty ? "/" : "/" + p).font(.system(size: 12)).foregroundStyle(sub).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 380)
            buttons(nil, .white) {}
        }
    }

    private func destinations() -> [String] {
        var all = VideoFiles.allFolders()
        switch t {
        case .folder(let f)?: all.removeAll { $0 == f || $0.hasPrefix(f + "/") || $0 == (f as NSString).deletingLastPathComponent && move }
        case .vid(let v, _)?: if move { all.removeAll { $0 == v.folder } }
        default: break
        }
        return all
    }

    private var playlistDialog: some View {
        let lists = VideoPlaylists.all()
        return VStack(alignment: .leading, spacing: 0) {
            heading("Add to playlist")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    opt("New playlist…", accent) { stage = .newPlaylist }
                    ForEach(lists, id: \.name) { pl in
                        Button {
                            let n = VideoPlaylists.add(pl.name, files.map { $0.rel })
                            toast(n == 0 ? "Already in \(pl.name)" : "Added \(n) to \(pl.name)"); onChanged(); dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(pl.name).font(.system(size: 16)).foregroundStyle(.white).lineLimit(1)
                                Text(plural(pl.ids.count, "video")).font(.system(size: 12)).foregroundStyle(sub)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 380)
            buttons(nil, .white) {}
        }
    }

    // MARK: work

    private func run(_ work: @escaping () -> String) {
        if busy { return }
        busy = true
        Task {
            let msg = await Task.detached { work() }.value
            toast(msg); onChanged(); busy = false; dismiss()
        }
    }

    private func deleteNow(_ t: VTarget) {
        let rel: String
        switch t {
        case .vid(let v, _): rel = v.rel
        case .folder(let f): rel = f
        case .playlist: return
        }
        guard let stashed = VideoFiles.stash(rel) else { toast("Couldn't delete"); dismiss(); return }
        postUndo(VideoUndo(label: "Deleted",
                           onUndo: { VideoFiles.restore(stashed) },
                           onCommit: { VideoFiles.commit(stashed, rel: rel) }))
        onChanged(); dismiss()
    }
}
