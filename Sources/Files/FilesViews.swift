import SwiftUI
import UIKit
import UniformTypeIdentifiers

func fcol(_ hex: UInt32) -> Color {
    Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
}

func fsKindColor(_ k: Int) -> Color {
    switch k {
    case 1: return fcol(0x00A67E)
    case 2: return fcol(0xE5603E)
    case 3: return fcol(0xD02F73)
    case 4: return fcol(0x4CAF50)
    case 5: return fcol(0x1E9BD7)
    case 6: return fcol(0x7E57C2)
    default: return fcol(0x3A4660)
    }
}

func fsKindIcon(_ k: Int) -> String {
    switch k {
    case 1: return "photo"
    case 2: return "play.rectangle.fill"
    case 3: return "music.note"
    case 4: return "shippingbox"
    case 5: return "doc.zipper"
    case 6: return "doc.text"
    default: return "doc"
    }
}

func fsCatColor(_ c: FsCat) -> Color {
    switch c {
    case .images: return fcol(0x00C896)
    case .videos: return fcol(0xFF7A59)
    case .docs: return fcol(0xA06CF0)
    case .music: return fcol(0xFF3D8B)
    case .apps: return fcol(0x5CC13E)
    case .downloads: return fcol(0x0AA0F0)
    case .archives: return fcol(0xFF9A2E)
    }
}

func fsCatIcon(_ c: FsCat) -> String {
    switch c {
    case .images: return "photo"
    case .videos: return "play.rectangle.fill"
    case .docs: return "doc.text"
    case .music: return "music.note"
    case .apps: return "shippingbox"
    case .downloads: return "arrow.down.circle"
    case .archives: return "doc.zipper"
    }
}

// MARK: - what is open on top of the lists

@MainActor
final class FilesNav: ObservableObject {
    @Published var preview: FsItem?
    @Published var previewList: [FsItem] = []
    @Published var photos: [FsItem] = []
    @Published var photoIndex = 0
    @Published var showPhotos = false
    @Published var quick: URL?
    @Published var share: [URL]?
    @Published var video: URL?
    @Published var details: [String]?
    @Published var more: [String]?
    @Published var showSort = false
    @Published var showDrawer = false
    @Published var selecting = false
    @Published var showVault = false
    @Published var pickFolder = false
    @Published var askDelete: [String]?
    @Published var archive: FsItem?
    @Published var showName = false
    @Published var nameRename: String?          // nil = new folder
    @Published var nameText = ""

    func tap(_ f: FsItem, in list: [FsItem], _ m: FilesModel) {
        if selecting || !m.selection.isEmpty { m.toggle(f.path); return }
        if f.isDir { m.open(f.path); return }
        switch FsRules.kind(f.name) {
        case 1, 2:
            previewList = list.filter { !$0.isDir && (FsRules.kind($0.name) == 1 || FsRules.kind($0.name) == 2) }
            preview = f
        case 5 where f.name.lowercased().hasSuffix(".zip"): archive = f
        default: quick = URL(fileURLWithPath: f.path)
        }
    }

    func askNewFolder() { nameRename = nil; nameText = ""; showName = true }
    func askRename(_ p: String) { nameRename = p; nameText = (p as NSString).lastPathComponent; showName = true }

    func sendFiles(_ paths: [String], _ m: FilesModel) {
        let files = paths.filter { !Fs.isDir($0) }
        if files.isEmpty { m.toast("Folders can't be sent. Compress them first."); return }
        share = files.map { URL(fileURLWithPath: $0) }
    }
}

// MARK: - root

struct FilesRootView: View {
    let close: () -> Void
    @StateObject private var m = FilesModel()
    @StateObject private var nav = FilesNav()
    @Environment(\.scenePhase) private var phase
    @State private var edgePull: CGFloat = 0

    var body: some View {
        core
            // the picture / video pop-up floats over the page itself, so the page shows through the glass
            .overlay {
                ZStack {
                    if let f = nav.preview {
                        FilesPreviewCard(item: f).environmentObject(m).environmentObject(nav).transition(.opacity).zIndex(1)
                    } else if nav.showPhotos {
                        FilesPhotoPager().environmentObject(m).environmentObject(nav).transition(.opacity).zIndex(2)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: nav.preview?.path)
                .animation(.easeOut(duration: 0.2), value: nav.showPhotos)
            }
            .fullScreenCover(item: quickBinding) { q in FilesQuickLook(url: q.url) }
            .fullScreenCover(item: videoBinding) { v in FilesVideoScreen(url: v.url) }
            .fullScreenCover(isPresented: $nav.showVault) { VaultHost().environmentObject(m).environmentObject(nav) }
            .sheet(item: shareBinding) { s in FilesShareSheet(urls: s.urls) }
            .sheet(isPresented: moreBinding) { FilesMoreSheet().environmentObject(m).environmentObject(nav) }
            .sheet(isPresented: detailsBinding) { FilesDetailsSheet(paths: nav.details ?? []) }
            .sheet(isPresented: $nav.showSort) { FilesSortSheet().environmentObject(m).environmentObject(nav) }
            .modifier(FilesDialogs(m: m, nav: nav))
    }

    private var quickBinding: Binding<FilesURL?> { Binding(get: { nav.quick.map { FilesURL(url: $0) } }, set: { nav.quick = $0?.url }) }
    private var videoBinding: Binding<FilesURL?> { Binding(get: { nav.video.map { FilesURL(url: $0) } }, set: { nav.video = $0?.url }) }
    private var shareBinding: Binding<FilesURLs?> { Binding(get: { nav.share.map { FilesURLs(urls: $0) } }, set: { nav.share = $0?.urls }) }
    private var moreBinding: Binding<Bool> { Binding(get: { nav.more != nil }, set: { if !$0 { nav.more = nil } }) }
    private var detailsBinding: Binding<Bool> { Binding(get: { nav.details != nil }, set: { if !$0 { nav.details = nil } }) }

    private var core: some View {
        GeometryReader { geo in
            ZStack {
                FC.bg.ignoresSafeArea()
                VStack(spacing: 0) {
                    FilesTopBar(close: close)
                    ZStack {
                        pages
                        if m.searching { FilesSearchPage() }
                    }
                    if !m.selection.isEmpty { FilesSelectionBar() }
                    else if m.clip != nil { FilesPasteBar() }
                }
                edgeZone(geo.size.height)
                overlays
                FilesDrawer(close: close)
            }
            .overlay(alignment: .bottom) { bottomPills.padding(.bottom, 80) }
        }
        .environmentObject(m)
        .environmentObject(nav)
        .preferredColorScheme(.dark)
        .onChange(of: m.query) { _, _ in m.queryChanged() }
        .onChange(of: phase) { _, p in if p == .active { m.refreshAll() } }
        .fileImporter(isPresented: $nav.pickFolder, allowedContentTypes: [.folder]) { r in
            if case .success(let u) = r { m.addLocation(u) }
        }
    }

    @ViewBuilder private var pages: some View {
        if let c = m.cat {
            FilesListPage(title: c.label, items: m.catItems, loading: m.catLoading)
        } else if m.showBig {
            FilesListPage(title: "Big files", items: m.big, loading: !m.bigDone)
        } else {
            TabView(selection: $m.tab) {
                StorageTab().tag(0)
                RecentTab().tag(1)
                BrowseTab().tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    // bottom-edge long pull up opens the Safe, like the Android app
    private func edgeZone(_ h: CGFloat) -> some View {
        VStack {
            Spacer()
            Color.clear.frame(height: 36).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 12)
                    .onChanged { v in edgePull = max(0, -v.translation.height) }
                    .onEnded { v in
                        if -v.translation.height >= h * 0.5 { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); nav.showVault = true }
                        edgePull = 0
                    })
        }
        .ignoresSafeArea(edges: .bottom)
    }

    @ViewBuilder private var overlays: some View {
        if edgePull > 30 {
            VStack {
                Spacer()
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill").foregroundStyle(FC.blue)
                    Text(edgePull > 300 ? "Release for safe folder" : "Keep pulling").foregroundStyle(.white)
                }
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(Color(white: 0.19), in: Capsule())
                .padding(.bottom, 40 + min(edgePull, 400) / 2)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var bottomPills: some View {
        VStack(spacing: 8) {
            if let t = m.toastText { ToastBubble(text: t).transition(.opacity) }
            if let u = m.undo { FilesUndoPill(undo: u).transition(.move(edge: .bottom).combined(with: .opacity)) }
            else if m.donePill {
                Text("done").font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Color(white: 0.16), in: Capsule())
            }
        }
        .animation(.easeOut(duration: 0.2), value: m.undo?.id)
        .animation(.easeOut(duration: 0.2), value: m.toastText)
        .allowsHitTesting(m.undo != nil)
    }
}

struct FilesDialogs: ViewModifier {
    let m: FilesModel
    let nav: FilesNav
    @ObservedObject private var navObs: FilesNav
    init(m: FilesModel, nav: FilesNav) { self.m = m; self.nav = nav; self.navObs = nav }
    func body(content: Content) -> some View {
        content
        .alert(nav.nameRename == nil ? "New folder" : "Rename", isPresented: $navObs.showName) {
            TextField("Name", text: $navObs.nameText)
            Button("Cancel", role: .cancel) {}
            Button(nav.nameRename == nil ? "Create" : "Rename") {
                if let p = nav.nameRename { m.rename(p, to: nav.nameText) } else { m.newFolder(nav.nameText) }
            }
        }
        .alert("Delete \(nav.askDelete?.count ?? 0) item(s)?", isPresented: Binding(get: { nav.askDelete != nil }, set: { if !$0 { nav.askDelete = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { if let d = nav.askDelete { m.delete(d) } }
        } message: { Text("This can't be undone.") }
        .confirmationDialog(nav.archive?.name ?? "", isPresented: Binding(get: { nav.archive != nil }, set: { if !$0 { nav.archive = nil } }), titleVisibility: .visible) {
            Button("Extract here") { if let a = nav.archive { m.extract(a.path) } }
            Button("Open in another app") { if let a = nav.archive { nav.share = [URL(fileURLWithPath: a.path)] } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct FilesURL: Identifiable { let url: URL; var id: String { url.path } }
struct FilesURLs: Identifiable { let urls: [URL]; var id: String { urls.map { $0.path }.joined() } }

// MARK: - top bar

struct FilesTopBar: View {
    let close: () -> Void
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav

    var body: some View {
        HStack(spacing: 6) {
            if !m.selection.isEmpty {
                barBtn("xmark") { m.selection.removeAll() }
                Text("Selected \(m.selection.count) item(s)").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                barBtn("checkmark.circle") { m.selectAll(currentList) }
            } else if m.searching {
                barBtn("chevron.left") { m.endSearch() }
                TextField(m.tab == 2 && !m.cwd.isEmpty ? "Search in this folder" : "Search all storage", text: $m.query)
                    .textFieldStyle(.plain).foregroundStyle(.white).tint(FC.blue)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(FC.card, in: RoundedRectangle(cornerRadius: 12))
                if !m.query.isEmpty { barBtn("xmark.circle.fill") { m.query = "" } }
            } else if m.cat != nil || m.showBig {
                barBtn("chevron.left") { _ = m.up() }
                Text(m.cat?.label ?? "Big files").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                Spacer()
                barBtn("magnifyingglass") { m.beginSearch() }
            } else {
                if m.tab == 2 && !m.cwd.isEmpty { barBtn("chevron.left") { _ = m.up() } }
                barBtn("line.3.horizontal") { withAnimation(.easeOut(duration: 0.22)) { nav.showDrawer = true } }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    tabBtn("internaldrive", 0); tabBtn("clock", 1); tabBtn("folder", 2)
                }
                Spacer(minLength: 0)
                barBtn("lock.fill") { nav.showVault = true }
                barBtn("magnifyingglass") { m.beginSearch() }
                barBtn("xmark") { close() }
            }
        }
        .padding(.horizontal, 10).frame(height: 52)
        .background(FC.bg)
    }

    private var currentList: [FsItem] {
        if m.searching { return m.results }
        if m.cat != nil { return m.catItems }
        if m.showBig { return m.big }
        switch m.tab { case 2: return m.items; case 1: return m.recent; default: return m.big }
    }

    private func barBtn(_ sf: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Image(systemName: sf).font(.system(size: 19, weight: .medium)).foregroundStyle(.white).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain)
    }

    private func tabBtn(_ sf: String, _ i: Int) -> some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { m.tab = i } } label: {
            Image(systemName: sf).font(.system(size: 19, weight: .semibold))
                .foregroundStyle(m.tab == i ? FC.blue : FC.sub)
                .frame(width: 64, height: 44)
                .overlay(alignment: .bottom) { Capsule().fill(m.tab == i ? FC.blue : .clear).frame(width: 26, height: 3) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// MARK: - pull to refresh / pull for the Safe

private struct PullKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct FilesPullScroll<Content: View>: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    @ViewBuilder var content: () -> Content
    @State private var pull: CGFloat = 0
    @State private var armed = false
    @State private var armTask: Task<Void, Never>?
    @State private var refreshing = false
    @State private var h: CGFloat = 800

    var body: some View {
        ScrollView {
            content()
                .frame(minHeight: h + 1, alignment: .top)    // always taller than the screen, so it can be pulled
                .background(GeometryReader { g in Color.clear.preference(key: PullKey.self, value: g.frame(in: .named("fpull")).minY) })
        }
        .coordinateSpace(name: "fpull")
        .scrollBounceBehavior(.always)
        .background(GeometryReader { g in Color.clear.onAppear { h = g.size.height }.onChange(of: g.size.height) { _, v in h = v } })
        .onPreferenceChange(PullKey.self) { y in changed(max(0, y)) }
        .simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { _ in released() })
        .overlay(alignment: .top) {
            if pull > 4 || refreshing {
                VStack(spacing: 2) {
                    Text(refreshing ? "Refreshing…" : armed ? "Release for safe folder" : pull >= 70 ? "Release to refresh" : "Pull down to refresh")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    Text("Updated \(updated)").font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
                    if armed || pull > h * 0.25 { Image(systemName: "lock.fill").font(.system(size: 14)).foregroundStyle(armed ? FC.blue : Color(white: 0.6)) }
                }
                .frame(maxWidth: .infinity).frame(height: max(pull, refreshing ? 56 : 0))
                .background(fcol(0x303030)).clipped()
                .allowsHitTesting(false)
            }
        }
    }

    private var updated: String {
        let s = Int(Date().timeIntervalSince(m.lastRefresh))
        if s < 60 { return "Just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        return "\(s / 3600) hr ago"
    }

    private func changed(_ y: CGFloat) {
        pull = y
        if y > h * 0.4 {
            if armTask == nil {
                armTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 650_000_000)
                    if !Task.isCancelled, pull > h * 0.4 { armed = true; UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
                }
            }
        } else {
            armTask?.cancel(); armTask = nil; armed = false
        }
    }

    private func released() {
        let wasArmed = armed, p = pull
        armTask?.cancel(); armTask = nil; armed = false
        if wasArmed { nav.showVault = true }
        else if p >= 70 {
            refreshing = true
            m.refreshAll()
            Task { @MainActor in try? await Task.sleep(nanoseconds: 900_000_000); refreshing = false }
        }
    }
}

// MARK: - rows

struct FsPopIn: ViewModifier {
    @EnvironmentObject var m: FilesModel
    let path: String
    let index: Int
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .onAppear {
                if m.popped.contains(path) { shown = true; return }
                m.popped.insert(path)
                withAnimation(.easeOut(duration: 0.28).delay(index < 14 ? Double(index) * 0.035 : 0)) { shown = true }
            }
    }
}

struct FsThumb: View {
    let item: FsItem
    let size: CGFloat
    @State private var img: UIImage?
    var body: some View {
        let k = FsRules.kind(item.name)
        ZStack {
            if let i = img { Image(uiImage: i).resizable().scaledToFill() }
            else {
                fsKindColor(k).opacity(0.9)
                Image(systemName: fsKindIcon(k)).font(.system(size: size * 0.42, weight: .medium)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size).clipped()
        .task(id: item.path) {
            guard k == 1 || k == 2 else { return }
            let px = Int(size * 2.2)
            if let c = FsThumbs.peek(item.path, px) { img = c; return }
            img = await FsThumbs.load(item.path, kind: k, px: px)
        }
    }
}

struct FsRow: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    let item: FsItem
    var plain = false
    var list: [FsItem] = []
    var index = 0
    @State private var count: Int?

    var body: some View {
        let sel = m.selection.contains(item.path)
        let selecting = !m.selection.isEmpty
        let tile: CGFloat = plain ? 40 : 48
        HStack(spacing: 12) {
            if selecting { selCircle(sel) }
            leading(tile)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: plain ? 14 : 16, weight: plain ? .medium : .semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                Text(sub).font(.system(size: 12)).foregroundStyle(FC.sub).lineLimit(1)
            }
            Spacer(minLength: 6)
            if !plain && item.modified > 0 {
                HStack(spacing: 6) {
                    if Date().timeIntervalSince1970 - item.modified < 86400 { Circle().fill(fcol(0x6C63FF)).frame(width: 7, height: 7) }
                    Text(fsAgo(item.modified)).font(.system(size: 12)).foregroundStyle(FC.sub)
                }
            }
            if item.isDir && plain { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(FC.sub) }
        }
        .padding(.horizontal, 16).padding(.vertical, plain ? 8 : 9)
        .background(sel ? fcol(0x2F80FF).opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { nav.tap(item, in: list.isEmpty ? [item] : list, m) }
        .onLongPressGesture(minimumDuration: 0.4) { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); m.toggle(item.path) }
        .overlay(alignment: .bottom) { if !plain { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 0.5).padding(.leading, 78) } }
        .modifier(FsPopIn(path: item.path, index: index))
        .task(id: item.path) {
            guard item.isDir else { return }
            if let c = Fs.peekCount(item.path) { count = c; return }
            let p = item.path
            count = await Task.detached(priority: .utility) { Fs.count(p) }.value
        }
    }

    private var sub: String {
        if item.isDir { return count.map { "\($0) item\($0 == 1 ? "" : "s")" } ?? "" }
        return plain ? "\(fsSize(item.size)) | \(fsDate(item.modified))" : fsSize(item.size)
    }

    @ViewBuilder private func leading(_ t: CGFloat) -> some View {
        if item.isDir {
            RoundedRectangle(cornerRadius: 12).fill(FC.folder.opacity(0.22)).frame(width: t, height: t)
                .overlay(Image(systemName: "folder.fill").font(.system(size: t * 0.46)).foregroundStyle(FC.folder))
        } else {
            FsThumb(item: item, size: t).clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .bottomTrailing) {
                    if FsRules.kind(item.name) == 2 { Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(.white).padding(3).background(.black.opacity(0.55), in: Circle()).padding(2) }
                }
        }
    }

    private func selCircle(_ on: Bool) -> some View {
        ZStack {
            Circle().stroke(on ? fcol(0x2F80FF) : FC.sub, lineWidth: 1.6).frame(width: 22, height: 22)
            if on { Circle().fill(fcol(0x2F80FF)).frame(width: 22, height: 22); Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
        }
    }
}

struct FsGridCell: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    let item: FsItem
    let list: [FsItem]
    var body: some View {
        let sel = m.selection.contains(item.path)
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay(GeometryReader { g in FsThumb(item: item, size: g.size.width).frame(width: g.size.width, height: g.size.height) })
            .overlay(alignment: .bottomTrailing) {
                if FsRules.kind(item.name) == 2 { Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(.white).padding(5).background(.black.opacity(0.55), in: Circle()).padding(5) }
            }
            .overlay { if sel { Color(red: 0.18, green: 0.5, blue: 1).opacity(0.35) } }
            .overlay(alignment: .topLeading) {
                if !m.selection.isEmpty {
                    Image(systemName: sel ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(sel ? fcol(0x2F80FF) : .white).padding(6)
                }
            }
            .clipped().contentShape(Rectangle())
            .onTapGesture { nav.tap(item, in: list, m) }
            .onLongPressGesture(minimumDuration: 0.4) { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); m.toggle(item.path) }
    }
}

// MARK: - Storage tab

struct StorageTab: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    var body: some View {
        FilesPullScroll {
            VStack(spacing: 0) {
                ring.padding(.top, 18)
                Text("Storage").font(.system(size: 22, weight: .bold)).foregroundStyle(FC.blue).padding(.top, 14)
                Button { m.showBig = true } label: {
                    Text(m.bigDone ? "Clean up" : "Scanning…")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(m.bigDone ? .white : FC.sub)
                        .frame(width: 200, height: 46)
                        .background(m.bigDone ? fcol(0x1E88E5) : FC.card, in: Capsule())
                }.disabled(!m.bigDone).buttonStyle(.plain).padding(.top, 14)

                HStack {
                    Text("Big files").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                    Spacer()
                    Text(fsSize(m.big.reduce(0) { $0 + $1.size })).font(.system(size: 14)).foregroundStyle(FC.sub)
                }.padding(.horizontal, 18).padding(.top, 26)
                Text(m.bigDone ? (m.big.isEmpty ? "No big files found" : "Found \(m.big.count) big file(s), you can delete the unimportant ones") : "Looking for big files…")
                    .font(.system(size: 13)).foregroundStyle(FC.sub).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 2).padding(.bottom, 8)
                LazyVStack(spacing: 0) {
                    ForEach(Array(m.big.prefix(6).enumerated()), id: \.element.id) { i, f in FsRow(item: f, plain: true, list: m.big, index: i) }
                }
                if m.big.count > 6 {
                    Button { m.showBig = true } label: {
                        Text("See all \(m.big.count)").font(.system(size: 14, weight: .semibold)).foregroundStyle(FC.blue).frame(maxWidth: .infinity).padding(.vertical, 14)
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 90)
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
    }

    private var ring: some View {
        let used = m.space.used, total = max(m.space.total, 1)
        let f = min(max(Double(used) / Double(total), 0), 1)
        return ZStack {
            Circle().stroke(fcol(0xEDEDED), lineWidth: 16)
            Circle().trim(from: 0, to: f).stroke(fcol(0x1E88E5), style: StrokeStyle(lineWidth: 16, lineCap: .round)).rotationEffect(.degrees(-90))
            VStack(spacing: 4) {
                Text("\(Int((f * 100).rounded()))%").font(.system(size: 44, weight: .bold)).foregroundStyle(.white)
                Text("\(gb(used))/\(gb(total))").font(.system(size: 14)).foregroundStyle(FC.sub)
            }
        }
        .frame(width: 210, height: 210)
    }
    private func gb(_ b: Int64) -> String { String(format: "%.2fGB", Double(b) / 1e9) }
}

// MARK: - Recent tab

struct RecentTab: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    private let cols = [GridItem(.adaptive(minimum: 130), spacing: 3)]

    var body: some View {
        FilesPullScroll {
            VStack(spacing: 0) {
                categories
                if !m.recentDone && m.recent.isEmpty { ProgressView().tint(.white).padding(.top, 40) }
                else if m.recent.isEmpty {
                    Text("No files yet. Add music, videos and documents with the Files app, or add a folder from the menu.")
                        .font(.system(size: 14)).foregroundStyle(FC.sub).multilineTextAlignment(.center).padding(30)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.dir) { g in
                        folderHeader(g.dir)
                        let media = g.items.filter { [1, 2].contains(FsRules.kind($0.name)) }
                        let rest = g.items.filter { ![1, 2].contains(FsRules.kind($0.name)) }
                        if !media.isEmpty {
                            LazyVGrid(columns: cols, spacing: 3) { ForEach(media) { FsGridCell(item: $0, list: m.recent) } }.padding(.horizontal, 3)
                        }
                        ForEach(Array(rest.enumerated()), id: \.element.id) { i, f in FsRow(item: f, plain: true, list: m.recent, index: i) }
                    }
                }
                Spacer(minLength: 90)
            }
        }
    }

    private var categories: some View {
        let cats = FsCat.allCases
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 16) {
            ForEach(cats, id: \.self) { c in
                Button { m.openCat(c) } label: {
                    VStack(spacing: 6) {
                        Circle().fill(fsCatColor(c)).frame(width: 44, height: 44).overlay(Image(systemName: fsCatIcon(c)).font(.system(size: 19)).foregroundStyle(.white))
                        Text(c.label).font(.system(size: 12)).foregroundStyle(.white).lineLimit(1)
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(.plain)
            }
            Button { withAnimation(.easeOut(duration: 0.22)) { nav.showDrawer = true } } label: {
                VStack(spacing: 6) {
                    Circle().fill(Color(white: 0.25)).frame(width: 44, height: 44).overlay(Image(systemName: "ellipsis").font(.system(size: 19)).foregroundStyle(.white))
                    Text("More").font(.system(size: 12)).foregroundStyle(.white)
                }.frame(maxWidth: .infinity)
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 18)
        .frame(maxWidth: 760).frame(maxWidth: .infinity)
    }

    private struct Group_ { var dir: String; var items: [FsItem] }
    private var groups: [Group_] {
        var out: [Group_] = []
        for f in m.recent {
            let d = Fs.parent(f.path) ?? "/"
            if let i = out.firstIndex(where: { $0.dir == d }) { out[i].items.append(f) } else { out.append(Group_(dir: d, items: [f])) }
        }
        return out
    }

    private func folderHeader(_ d: String) -> some View {
        Button { m.open(d) } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundStyle(FC.green).font(.system(size: 15))
                Text((d as NSString).lastPathComponent).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(FC.sub)
                Spacer()
            }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// MARK: - category / big file page and search results

struct FilesListPage: View {
    @EnvironmentObject var m: FilesModel
    let title: String
    let items: [FsItem]
    let loading: Bool
    private let cols = [GridItem(.adaptive(minimum: 130), spacing: 3)]
    var body: some View {
        FilesPullScroll {
            VStack(spacing: 0) {
                if loading && items.isEmpty { ProgressView().tint(.white).padding(.top, 40) }
                else if items.isEmpty { Text("Nothing here").foregroundStyle(FC.sub).padding(40) }
                let media = items.filter { [1, 2].contains(FsRules.kind($0.name)) }
                let rest = items.filter { ![1, 2].contains(FsRules.kind($0.name)) }
                if !media.isEmpty { LazyVGrid(columns: cols, spacing: 3) { ForEach(media) { FsGridCell(item: $0, list: items) } }.padding(.horizontal, 3).padding(.top, 3) }
                LazyVStack(spacing: 0) { ForEach(Array(rest.enumerated()), id: \.element.id) { i, f in FsRow(item: f, plain: true, list: items, index: i) } }
                Spacer(minLength: 90)
            }
        }
        .background(FC.bg)
    }
}

struct FilesSearchPage: View {
    @EnvironmentObject var m: FilesModel
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if m.query.trimmingCharacters(in: .whitespaces).count < 2 {
                    Text("Type at least 2 letters").font(.system(size: 14)).foregroundStyle(FC.sub).padding(40)
                } else if m.searchBusy && m.results.isEmpty { ProgressView().tint(.white).padding(40) }
                else if m.results.isEmpty { Text("No results").font(.system(size: 14)).foregroundStyle(FC.sub).padding(40) }
                ForEach(Array(m.results.enumerated()), id: \.element.id) { i, f in
                    FsRow(item: f, plain: false, list: m.results, index: i)
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .background(FC.bg)
    }
}

// MARK: - Browse tab

struct BrowseTab: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    var body: some View {
        content
            // swipe to the right, anywhere on the page, goes back one folder
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { v in
                if !m.cwd.isEmpty, v.translation.width > 90, abs(v.translation.height) < 70, abs(v.translation.width) > abs(v.translation.height) * 2 {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    _ = m.up()
                }
            })
    }

    @AppStorage("files_browse_grid") private var grid = true
    @State private var fwd: [String] = []
    @State private var viaForward = false

    private var folderName: String {
        if m.cwd.isEmpty { return "Locations" }
        return m.crumbs.last?.name ?? (m.cwd as NSString).lastPathComponent
    }

    private func goBack() {
        let from = m.cwd
        if from.isEmpty { return }
        if m.up() { fwd.append(from) }
    }

    private func goForward() {
        guard let p = fwd.popLast() else { return }
        viaForward = true
        m.open(p)
    }

    private var content: some View {
        VStack(spacing: 0) {
            iosHeader
            FilesPullScroll {
                VStack(spacing: 0) {
                    if m.cwd.isEmpty {
                        placesGrid
                    } else if m.loading {
                        ProgressView().tint(.white).padding(.top, 40)
                    } else if let e = m.error {
                        VStack(spacing: 12) {
                            Image(systemName: "lock.fill").font(.system(size: 28)).foregroundStyle(FC.amber)
                            Text(e).font(.system(size: 14)).foregroundStyle(FC.sub).multilineTextAlignment(.center)
                        }.padding(30)
                    } else if m.items.isEmpty {
                        Text("This folder is empty").font(.system(size: 14)).foregroundStyle(FC.sub).padding(40)
                    } else if grid {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118, maximum: 170), spacing: 10)], spacing: 14) {
                            ForEach(m.items) { f in FsTile(item: f, list: m.items) }
                        }
                        .padding(.horizontal, 16).padding(.top, 14)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(m.items.enumerated()), id: \.element.id) { i, f in FsRow(item: f, list: m.items, index: i) }
                        }
                    }
                    Spacer(minLength: 90)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: m.cwd) { _, _ in
            if viaForward { viaForward = false } else { fwd.removeAll() }
        }
    }

    // the same header as the system Files app: back / forward, the folder's name, Select, new folder, grid or list, search
    private var iosHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                hdrBtn("chevron.left", on: !m.cwd.isEmpty) { goBack() }
                hdrBtn("chevron.right", on: !fwd.isEmpty) { goForward() }
            }
            .background(Color.white.opacity(0.12), in: Capsule())
            Text(folderName).font(.system(size: 20, weight: .bold)).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 8)
            Button {
                if nav.selecting || !m.selection.isEmpty { nav.selecting = false; m.selection.removeAll() } else { nav.selecting = true }
            } label: {
                Text(nav.selecting || !m.selection.isEmpty ? "Done" : "Select")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 16).frame(height: 40)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain).disabled(m.cwd.isEmpty).opacity(m.cwd.isEmpty ? 0.4 : 1)
            HStack(spacing: 0) {
                hdrBtn("folder.badge.plus", on: !m.cwd.isEmpty) { nav.askNewFolder() }
                hdrBtn(grid ? "list.bullet" : "square.grid.2x2", on: true) { grid.toggle() }
            }
            .background(Color.white.opacity(0.12), in: Capsule())
            Button { m.beginSearch() } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            Menu {
                Button { nav.showSort = true } label: { Label("Sort by", systemImage: "arrow.up.arrow.down") }
                Button { m.showHidden.toggle() } label: { Label(m.showHidden ? "Don't show hidden files" : "Show hidden files", systemImage: m.showHidden ? "eye.slash" : "eye") }
                Button { m.refreshAll() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(Color.white.opacity(0.12), in: Circle())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(FC.bg)
    }

    private func hdrBtn(_ sf: String, on: Bool, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Image(systemName: sf).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 42, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!on).opacity(on ? 1 : 0.35)
    }

    private var placesGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118, maximum: 170), spacing: 10)], spacing: 14) {
            ForEach(m.locations) { l in
                Button { m.open(l.path) } label: {
                    VStack(spacing: 6) {
                        FsFolderIcon(size: 104).frame(height: 104)
                        Text(l.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.center)
                        Text(l.removable ? "Added folder" : "On this iPad").font(.system(size: 11)).foregroundStyle(FC.sub)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button { nav.pickFolder = true } label: {
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(FC.blue, style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                        .frame(width: 96, height: 80)
                        .overlay(Image(systemName: "plus").font(.system(size: 26)).foregroundStyle(FC.blue))
                        .frame(height: 104)
                    Text("Add a folder").font(.system(size: 13, weight: .medium)).foregroundStyle(FC.blue)
                    Text("iCloud, USB, other apps").font(.system(size: 11)).foregroundStyle(FC.sub)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.top, 14)
    }

    @ViewBuilder private var placesList: some View {
        ForEach(m.locations) { l in
            Button { m.open(l.path) } label: {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 12).fill(FC.blue.opacity(0.18)).frame(width: 48, height: 48)
                        .overlay(Image(systemName: l.removable ? "externaldrive" : "ipad").font(.system(size: 20)).foregroundStyle(FC.blue))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        Text(l.removable ? "Added folder" : "Stored on this iPad, also in the Files app").font(.system(size: 12)).foregroundStyle(FC.sub)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(FC.sub)
                }.padding(.horizontal, 16).padding(.vertical, 9).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        Button { nav.pickFolder = true } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12).strokeBorder(FC.blue, style: StrokeStyle(lineWidth: 1.5, dash: [5])).frame(width: 48, height: 48)
                    .overlay(Image(systemName: "plus").font(.system(size: 20)).foregroundStyle(FC.blue))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add a folder").font(.system(size: 16, weight: .semibold)).foregroundStyle(FC.blue)
                    Text("iCloud Drive, a USB drive, an SD card, a network share or another app's folder").font(.system(size: 12)).foregroundStyle(FC.sub)
                }
                Spacer()
            }.padding(.horizontal, 16).padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.top, 6)
    }

    private var crumbBar: some View {
        HStack(spacing: 0) {
            ScrollViewReader { sp in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        crumb("Locations", path: "", last: m.cwd.isEmpty)
                        ForEach(Array(m.crumbs.enumerated()), id: \.offset) { i, c in
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(FC.sub)
                            crumb(c.name, path: c.path, last: i == m.crumbs.count - 1)
                        }
                        Color.clear.frame(width: 1, height: 1).id("end")
                    }.padding(.horizontal, 14)
                }
                .onChange(of: m.cwd) { _, _ in withAnimation { sp.scrollTo("end") } }
            }
            Menu {
                Button { nav.showSort = true } label: { Label("Sort by", systemImage: "arrow.up.arrow.down") }
                Button { nav.askNewFolder() } label: { Label("Create folder", systemImage: "folder.badge.plus") }.disabled(m.cwd.isEmpty)
                Button { m.showHidden.toggle() } label: { Label(m.showHidden ? "Don't show hidden files" : "Show hidden files", systemImage: m.showHidden ? "eye.slash" : "eye") }
                Button { m.refreshAll() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold)).foregroundStyle(.white).frame(width: 48, height: 44).contentShape(Rectangle())
            }
        }
        .frame(height: 44).background(FC.bg)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5) }
    }

    private func crumb(_ t: String, path: String, last: Bool) -> some View {
        Button { if path.isEmpty { m.cwd = ""; m.reload() } else { m.open(path) } } label: {
            Text(t).font(.system(size: 15, weight: .semibold)).foregroundStyle(last ? .white : FC.sub).padding(.horizontal, 6).padding(.vertical, 8).lineLimit(1)
        }.buttonStyle(.plain)
    }
}

// MARK: - Files-app style tiles

struct FsFolderIcon: View {
    let size: CGFloat
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: size * 0.07, style: .continuous)
                .fill(fcol(0x2E8FD9)).frame(width: size * 0.42, height: size * 0.22)
                .offset(y: -size * 0.66)
            RoundedRectangle(cornerRadius: size * 0.1, style: .continuous)
                .fill(LinearGradient(colors: [fcol(0x3AA3EA), fcol(0x2A86D2)], startPoint: .top, endPoint: .bottom))
                .frame(width: size, height: size * 0.72)
            RoundedRectangle(cornerRadius: size * 0.1, style: .continuous)
                .fill(LinearGradient(colors: [fcol(0x8EDBFF), fcol(0x57BDF6)], startPoint: .top, endPoint: .bottom))
                .frame(width: size, height: size * 0.58)
        }
        .frame(width: size, height: size * 0.88, alignment: .bottomLeading)
    }
}

struct FsTile: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    let item: FsItem
    let list: [FsItem]
    @State private var count: Int?

    var body: some View {
        let sel = m.selection.contains(item.path)
        let selecting = nav.selecting || !m.selection.isEmpty
        VStack(spacing: 6) {
            ZStack {
                if item.isDir {
                    FsFolderIcon(size: 104)
                } else {
                    FsThumb(item: item, size: 96).frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .bottomTrailing) {
                            if FsRules.kind(item.name) == 2 {
                                Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(.white).padding(4)
                                    .background(.black.opacity(0.55), in: Circle()).padding(4)
                            }
                        }
                }
            }
            .frame(height: 104)
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: sel ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22)).foregroundStyle(sel ? fcol(0x2F80FF) : .white)
                        .background(Circle().fill(Color.black.opacity(0.25)))
                        .padding(2)
                }
            }
            Text(item.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                .lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
            Text(sub).font(.system(size: 11)).foregroundStyle(FC.sub).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(sel ? fcol(0x2F80FF).opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .onTapGesture { nav.tap(item, in: list, m) }
        .onLongPressGesture(minimumDuration: 0.4) { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); m.toggle(item.path) }
        .task(id: item.path) {
            guard item.isDir else { return }
            if let c = Fs.peekCount(item.path) { count = c; return }
            let p = item.path
            count = await Task.detached(priority: .utility) { Fs.count(p) }.value
        }
    }

    private var sub: String {
        if item.isDir { return count.map { "\($0) item\($0 == 1 ? "" : "s")" } ?? "" }
        return fsSize(item.size)
    }
}

// MARK: - bars, pills

struct FilesSelectionBar: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    var body: some View {
        let sel = Array(m.selection)
        HStack {
            item("square.and.arrow.up", "Send") { nav.sendFiles(sel, m) }
            item("arrow.right.square", "Move") { m.copyOrCut(sel, cut: true) }
            item("trash", "Delete") { nav.askDelete = sel }
            item("ellipsis", "More") { nav.more = sel }
        }
        .padding(.top, 8).padding(.bottom, 14).background(FC.card)
        .overlay(alignment: .top) { Rectangle().fill(FC.stroke).frame(height: 0.5) }
    }
    private func item(_ sf: String, _ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            VStack(spacing: 4) { Image(systemName: sf).font(.system(size: 20)); Text(t).font(.system(size: 11)) }
                .foregroundStyle(t == "Delete" ? FC.red : .white).frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct FilesPasteBar: View {
    @EnvironmentObject var m: FilesModel
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: m.clip?.cut == true ? "scissors" : "doc.on.doc").foregroundStyle(FC.sub)
            Text("\(m.clip?.paths.count ?? 0) item(s)").font(.system(size: 14)).foregroundStyle(FC.sub)
            Spacer()
            Button("Cancel") { m.clip = nil }.foregroundStyle(FC.sub)
            Button { m.paste() } label: {
                Text("Paste here").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 9).background(fcol(0x1E88E5), in: Capsule())
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14).background(FC.card)
        .overlay(alignment: .top) { Rectangle().fill(FC.stroke).frame(height: 0.5) }
    }
}

struct FilesUndoPill: View {
    @EnvironmentObject var m: FilesModel
    let undo: FilesUndo
    @State private var ring: CGFloat = 1
    var body: some View {
        HStack(spacing: 12) {
            Text(undo.kind).font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
            Button { m.doUndo() } label: { Text("Undo").font(.system(size: 14, weight: .bold)).foregroundStyle(FC.blue) }
            ZStack {
                Circle().stroke(Color.white.opacity(0.18), lineWidth: 2.5)
                Circle().trim(from: 0, to: ring).stroke(FC.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            }.frame(width: 20, height: 20)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Color(white: 0.16), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
        .onAppear { ring = 1; withAnimation(.linear(duration: 5)) { ring = 0 } }
    }
}

// MARK: - drawer

struct FilesDrawer: View {
    let close: () -> Void
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    var body: some View {
        ZStack(alignment: .leading) {
            if nav.showDrawer {
                Color.black.opacity(0.5).ignoresSafeArea().onTapGesture { withAnimation(.easeOut(duration: 0.2)) { nav.showDrawer = false } }.transition(.opacity)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Files").font(.system(size: 26, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 14)
                        section("Locations")
                        ForEach(m.locations) { l in
                            FolderTreeRow(path: l.path, name: l.name, depth: 0, icon: l.removable ? "externaldrive" : "ipad",
                                          onOpen: go, onRemove: l.removable ? { m.removeLocation(l.id) } : nil)
                        }
                        row("plus.circle", "Add a folder…", tint: FC.blue) { nav.showDrawer = false; nav.pickFolder = true }
                        Group {
                        section("Favorites")
                        if m.favs.isEmpty { Text("No favorites yet. Select a folder and choose More › Add to favorites.").font(.system(size: 12)).foregroundStyle(FC.sub).padding(.horizontal, 20).padding(.bottom, 6) }
                        ForEach(m.favs.sorted(), id: \.self) { p in row(Fs.isDir(p) ? "star.fill" : "star", (p as NSString).lastPathComponent, tint: FC.amber) { go(p) } }
                        }
                        section("Safe")
                        row("lock.fill", "Safe folder") { nav.showDrawer = false; nav.showVault = true }
                        section("Access")
                        Text("iPadOS only lets an app open folders you pick. Add a folder and it stays available here. Your music, videos, documents and torrents live in On My iPad › probably useless.")
                            .font(.system(size: 12)).foregroundStyle(FC.sub).padding(.horizontal, 20).padding(.bottom, 24)
                    }
                }
                .frame(width: 310).background(FC.card).transition(.move(edge: .leading))
            }
        }
        .animation(.easeOut(duration: 0.22), value: nav.showDrawer)
    }
    private func go(_ p: String) {
        nav.showDrawer = false
        if Fs.isDir(p) { m.open(p) } else { m.open(Fs.parent(p) ?? "") }
    }
    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 12, weight: .bold)).foregroundStyle(FC.sub).padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 6)
    }
    private func row(_ sf: String, _ t: String, tint: Color = .white, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            HStack(spacing: 14) {
                Image(systemName: sf).font(.system(size: 17)).foregroundStyle(tint).frame(width: 24)
                Text(t).font(.system(size: 16)).foregroundStyle(.white).lineLimit(1)
                Spacer()
            }.padding(.horizontal, 20).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// A folder in the drawer that opens to show the folders inside it, and theirs.
struct FolderTreeRow: View {
    let path: String
    let name: String
    let depth: Int
    var icon = "folder"
    let onOpen: (String) -> Void
    var onRemove: (() -> Void)? = nil
    @EnvironmentObject var m: FilesModel
    @State private var open = false
    @State private var kids: [FsItem] = []

    private func load() {
        kids = Fs.list(path).items.filter { $0.isDir && (m.showHidden || !$0.name.hasPrefix(".")) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button { open.toggle(); if open { load() } } label: {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(FC.sub)
                        .frame(width: 34, height: 40).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { onOpen(path) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: icon).font(.system(size: 16)).foregroundStyle(.white).frame(width: 22)
                        Text(name).font(.system(size: 16)).foregroundStyle(.white).lineLimit(1)
                        Spacer()
                    }.padding(.vertical, 10).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if let onRemove {
                    Button(action: onRemove) { Image(systemName: "xmark.circle").foregroundStyle(FC.sub).padding(.horizontal, 12) }.buttonStyle(.plain)
                }
            }
            .padding(.leading, 12 + CGFloat(depth) * 16)
            if open {
                if kids.isEmpty {
                    Text("No folders inside").font(.system(size: 12)).foregroundStyle(FC.sub)
                        .padding(.leading, 56 + CGFloat(depth) * 16).padding(.bottom, 6)
                }
                ForEach(kids) { k in FolderTreeRow(path: k.path, name: k.name, depth: depth + 1, onOpen: onOpen) }
            }
        }
    }
}

// MARK: - sheets

struct FilesMoreSheet: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    var body: some View {
        let sel = nav.more ?? []
        let single = sel.count == 1 ? sel[0] : nil
        let allFav = !sel.isEmpty && sel.allSatisfy { m.favs.contains($0) }
        VStack(alignment: .leading, spacing: 0) {
            Text("\(sel.count) item(s)").font(.system(size: 14)).foregroundStyle(FC.sub).padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 8)
            act("doc.on.doc", "Copy") { m.copyOrCut(sel, cut: false) }
            act(allFav ? "star.slash" : "star", allFav ? "Remove from favorites" : "Add to favorites") { sel.forEach { if m.favs.contains($0) == allFav { m.toggleFav($0) } }; m.selection.removeAll() }
            if let s = single { act("pencil", "Rename") { nav.askRename(s) } }
            act("doc.zipper", "Compress") { m.compress(sel) }
            if VaultStore.isSetUp { act("lock.fill", "Move to Safe folder") { nav.showVault = true; VaultStore.pendingAdd = sel; m.selection.removeAll() } }
            if let s = single, s.lowercased().hasSuffix(".zip") { act("arrow.down.doc", "Extract here") { m.extract(s) } }
            if let s = single, !Fs.isDir(s) { act("square.and.arrow.up", "Open in another app") { nav.share = [URL(fileURLWithPath: s)]; m.selection.removeAll() } }
            act("info.circle", "Details") { nav.details = sel }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading).background(FC.card).presentationDetents([.medium]).presentationBackground(FC.card)
    }
    private func act(_ sf: String, _ t: String, _ a: @escaping () -> Void) -> some View {
        Button { nav.more = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { a() } } label: {
            HStack(spacing: 16) { Image(systemName: sf).frame(width: 24); Text(t).font(.system(size: 16)); Spacer() }
                .foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 13).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct FilesSortSheet: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sort by").font(.system(size: 18, weight: .bold)).foregroundStyle(.white).padding(20)
            ForEach(Array(["Name", "Date modified", "Size", "Type"].enumerated()), id: \.offset) { i, t in
                radio(t, m.sortKey == i) { m.sortKey = i }
            }
            Divider().overlay(FC.stroke).padding(.vertical, 8)
            radio("Ascending", m.asc) { m.asc = true }
            radio("Descending", !m.asc) { m.asc = false }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading).background(FC.card).presentationDetents([.medium]).presentationBackground(FC.card)
    }
    private func radio(_ t: String, _ on: Bool, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            HStack(spacing: 14) { Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? FC.blue : FC.sub); Text(t).font(.system(size: 16)).foregroundStyle(.white); Spacer() }
                .padding(.horizontal, 20).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct FilesDetailsSheet: View {
    let paths: [String]
    @State private var total: Int64?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Details").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
            if paths.count == 1, let p = paths.first {
                let it = Fs.item(URL(fileURLWithPath: p))
                line("Name", it.name)
                line("Location", Fs.parent(p) ?? "/")
                line("Type", it.isDir ? "Folder" : ((p as NSString).pathExtension.isEmpty ? "File" : (p as NSString).pathExtension.uppercased() + " file"))
                line("Size", total.map(fsSize) ?? "Calculating…")
                line("Modified", fsDate(it.modified))
            } else {
                line("Items", "\(paths.count)")
                line("Total size", total.map(fsSize) ?? "Calculating…")
            }
            Spacer()
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).background(FC.card).presentationDetents([.medium]).presentationBackground(FC.card)
        .task {
            let ps = paths
            total = await Task.detached { ps.reduce(Int64(0)) { $0 + Fs.sizeOf(Fs.item(URL(fileURLWithPath: $1))) } }.value
        }
    }
    private func line(_ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(a).font(.system(size: 12)).foregroundStyle(FC.sub)
            Text(b).font(.system(size: 15)).foregroundStyle(.white).textSelection(.enabled)
        }
    }
}

// MARK: - system share sheet

struct FilesShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
