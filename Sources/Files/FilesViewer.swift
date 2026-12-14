import SwiftUI
import UIKit
import AVKit
import QuickLook

// MARK: - preview card (FilesViewer.kt PreviewCard): a floating picture with a glass panel and five actions

struct FilesPreviewCard: View {
    let item: FsItem
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    private func dismiss() { withAnimation(.easeOut(duration: 0.2)) { nav.preview = nil } }
    @State private var img: UIImage?
    @State private var drag: CGSize = .zero
    @State private var share: [URL]?
    @State private var askRename = false
    @State private var newName = ""
    @State private var askDelete = false

    var body: some View {
        let k = FsRules.kind(item.name)
        ZStack {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(colors: [Color.white.opacity(0.10), Color.black.opacity(0.22)], startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea().onTapGesture { dismiss() }
            VStack(spacing: 16) {
                Spacer(minLength: 20)
                ZStack {
                    if let i = img {
                        Image(uiImage: i).resizable().scaledToFit()
                    } else { ProgressView().tint(.white).frame(height: 240) }
                    if k == 2 && img != nil {
                        Image(systemName: "play.fill").font(.system(size: 28)).foregroundStyle(.white).padding(20).background(.black.opacity(0.5), in: Circle())
                    }
                }
                .frame(maxWidth: 640, maxHeight: 560)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18)
                    .stroke(LinearGradient(colors: [Color.white.opacity(0.65), Color.white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2))
                .shadow(color: .black.opacity(0.35), radius: 22, y: 10)
                .onTapGesture { openFull() }
                panel(k)
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 20)
            .offset(y: drag.height * 0.6)
            .gesture(DragGesture(minimumDistance: 16)
                .onChanged { drag = $0.translation }
                .onEnded { v in
                    if v.translation.height < -90 { openFull() }
                    else if v.translation.height > 90 { dismiss() }
                    withAnimation(.spring(response: 0.3)) { drag = .zero }
                })
        }
        .task { await load(k) }
        .sheet(item: Binding(get: { share.map { FilesURLs(urls: $0) } }, set: { share = $0?.urls })) { FilesShareSheet(urls: $0.urls) }
        .alert("Rename", isPresented: $askRename) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { m.rename(item.path, to: newName); dismiss() }
        }
        .alert("Delete 1 item(s)?", isPresented: $askDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { m.delete([item.path]); dismiss() }
        } message: { Text("This can't be undone.") }
    }

    private func panel(_ k: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.name).font(.system(size: 18, weight: .bold)).foregroundStyle(.white).lineLimit(2)
            Text("\(k == 2 ? "Video" : "Photo") | \((item.name as NSString).pathExtension.uppercased()) | \(fsSize(item.size))")
                .font(.system(size: 13)).foregroundStyle(FC.sub)
            Text("\(fsDate(item.modified)) | \(((Fs.parent(item.path) ?? "") as NSString).lastPathComponent)")
                .font(.system(size: 13)).foregroundStyle(FC.sub)
            HStack {
                act("square.and.arrow.up", "Share") { share = [URL(fileURLWithPath: item.path)] }
                act("doc.on.doc", "Copy") { m.copyOrCut([item.path], cut: false); dismiss() }
                act("arrow.right.square", "Move") { m.copyOrCut([item.path], cut: true); dismiss() }
                act("pencil", "Rename") { newName = item.name; askRename = true }
                act("trash", "Delete", tint: FC.red) { askDelete = true }
            }.padding(.top, 4)
        }
        .padding(18).frame(maxWidth: 640, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .background(LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20)
            .stroke(LinearGradient(colors: [Color.white.opacity(0.5), Color.white.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
    }

    private func act(_ sf: String, _ t: String, tint: Color = .white, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            VStack(spacing: 5) { Image(systemName: sf).font(.system(size: 19)); Text(t).font(.system(size: 11)) }
                .foregroundStyle(tint).frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func load(_ k: Int) async {
        let u = URL(fileURLWithPath: item.path)
        img = await FsThumbs.load(item.path, kind: k, px: 1400)
        _ = u
    }

    private func openFull() {
        let k = FsRules.kind(item.name)
        let list = nav.previewList.filter { FsRules.kind($0.name) == 1 }
        let p = item.path
        dismiss()
        let pagesToShow = list.isEmpty ? [item] : list
        let idx = pagesToShow.firstIndex(where: { $0.path == p }) ?? 0
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            if k == 2 { nav.video = URL(fileURLWithPath: p) }
            else { nav.photos = pagesToShow; nav.photoIndex = idx; nav.showPhotos = true }
        }
    }
}

// MARK: - full photo pager with pinch / double-tap zoom

struct FilesPhotoPager: View {
    @EnvironmentObject var m: FilesModel
    @EnvironmentObject var nav: FilesNav
    private func dismiss() { withAnimation(.easeOut(duration: 0.2)) { nav.showPhotos = false } }
    @State private var index = 0
    @State private var chrome = true
    @State private var share: [URL]?
    @State private var details: [String]?
    @State private var askDelete = false
    @State private var pages: [FsItem] = []

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial).overlay(Color.black.opacity(0.4)).ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { i, f in
                    FilesPhotoPage(item: f) { withAnimation(.easeOut(duration: 0.18)) { chrome.toggle() } }.tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never)).ignoresSafeArea()
            if chrome {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button { dismiss() } label: { Image(systemName: "chevron.left").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(cur?.name ?? "").font(.system(size: 16, weight: .semibold)).lineLimit(1)
                            Text("\(index + 1) / \(pages.count) | \(fsSize(cur?.size ?? 0))").font(.system(size: 12)).foregroundStyle(FC.sub)
                        }
                        Spacer()
                    }
                    .foregroundStyle(.white).padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
                    .background(LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
                    Spacer()
                    HStack {
                        bar("square.and.arrow.up", "Share / Open with") { if let c = cur { share = [URL(fileURLWithPath: c.path)] } }
                        bar("info.circle", "Details") { if let c = cur { details = [c.path] } }
                        bar("trash", "Delete", tint: FC.red) { askDelete = true }
                    }
                    .padding(.vertical, 12)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.4)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
                }
                .transition(.opacity)
            }
        }
        .onAppear { pages = nav.photos; index = min(nav.photoIndex, max(pages.count - 1, 0)) }
        .sheet(item: Binding(get: { share.map { FilesURLs(urls: $0) } }, set: { share = $0?.urls })) { FilesShareSheet(urls: $0.urls) }
        .sheet(isPresented: Binding(get: { details != nil }, set: { if !$0 { details = nil } })) { FilesDetailsSheet(paths: details ?? []) }
        .alert("Delete 1 item(s)?", isPresented: $askDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                if let c = cur {
                    m.delete([c.path])
                    pages.removeAll { $0.path == c.path }
                    if pages.isEmpty { dismiss() } else { index = min(index, pages.count - 1) }
                }
            }
        } message: { Text("This can't be undone.") }
        .statusBarHidden(!chrome)
    }

    private var cur: FsItem? { pages.indices.contains(index) ? pages[index] : nil }

    private func bar(_ sf: String, _ t: String, tint: Color = .white, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            VStack(spacing: 4) { Image(systemName: sf).font(.system(size: 20)); Text(t).font(.system(size: 11)) }
                .foregroundStyle(tint).frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct FilesPhotoPage: View {
    let item: FsItem
    let onTap: () -> Void
    @State private var img: UIImage?
    var body: some View {
        ZStack {
            if let i = img { FilesZoomImage(image: i, onTap: onTap) }
            else { ProgressView().tint(.white) }
        }
        .task(id: item.path) {
            let p = item.path
            img = await Task.detached(priority: .userInitiated) { FsThumbs.decode(URL(fileURLWithPath: p), 3200) }.value
        }
    }
}

final class FilesZoomScroll: UIScrollView {
    let imageView = UIImageView()
    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == 1 { imageView.frame = bounds }
    }
}

struct FilesZoomImage: UIViewRepresentable {
    let image: UIImage
    let onTap: () -> Void

    func makeCoordinator() -> Coord { Coord(onTap: onTap) }

    func makeUIView(context: Context) -> FilesZoomScroll {
        let sv = FilesZoomScroll()
        sv.delegate = context.coordinator
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 6
        sv.showsHorizontalScrollIndicator = false
        sv.showsVerticalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.backgroundColor = .clear
        sv.imageView.contentMode = .scaleAspectFit
        sv.imageView.image = image
        sv.addSubview(sv.imageView)
        let dbl = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coord.double(_:)))
        dbl.numberOfTapsRequired = 2
        sv.addGestureRecognizer(dbl)
        let one = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coord.single))
        one.require(toFail: dbl)
        sv.addGestureRecognizer(one)
        context.coordinator.scroll = sv
        return sv
    }

    func updateUIView(_ sv: FilesZoomScroll, context: Context) {
        context.coordinator.onTap = onTap
        if sv.imageView.image !== image { sv.imageView.image = image }
    }

    final class Coord: NSObject, UIScrollViewDelegate {
        var onTap: () -> Void
        weak var scroll: FilesZoomScroll?
        init(onTap: @escaping () -> Void) { self.onTap = onTap }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? FilesZoomScroll)?.imageView }
        @objc func single() { onTap() }
        @objc func double(_ g: UITapGestureRecognizer) {
            guard let sv = scroll else { return }
            if sv.zoomScale > 1.01 { sv.setZoomScale(1, animated: true); return }
            let p = g.location(in: sv.imageView)
            let s: CGFloat = 2.6
            let w = sv.bounds.width / s, h = sv.bounds.height / s
            sv.zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
        }
    }
}

// MARK: - documents, audio and everything else: Apple's own previewer (PDF, Office, iWork, text, audio, video, images ...)

struct FilesQuickLook: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var share: [URL]?
    var body: some View {
        ZStack(alignment: .top) {
            FilesQLController(url: url).ignoresSafeArea()
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).foregroundStyle(.white).frame(width: 40, height: 40).background(.black.opacity(0.6), in: Circle())
                }
                Spacer()
                Text(url.lastPathComponent).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 8).background(.black.opacity(0.6), in: Capsule())
                Spacer()
                Button { share = [url] } label: {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(.white).frame(width: 40, height: 40).background(.black.opacity(0.6), in: Circle())
                }
            }.padding(.horizontal, 14).padding(.top, 8)
        }
        .background(Color.black)
        .sheet(item: Binding(get: { share.map { FilesURLs(urls: $0) } }, set: { share = $0?.urls })) { FilesShareSheet(urls: $0.urls) }
    }
}

struct FilesQLController: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coord { Coord(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }
    func updateUIViewController(_ c: QLPreviewController, context: Context) {}
    final class Coord: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}

// MARK: - video

struct FilesVideoScreen: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()
    var body: some View {
        if MKVProbe.isMatroska(url) {
            // MKV / WebM: the app's own player (the system player can't open them)
            VideoPlayerScreen(
                request: PlayRequest(items: [PlayItem(url: url, title: (url.lastPathComponent as NSString).deletingPathExtension,
                                                      key: "file:" + String(Fnv.hash(url.path), radix: 16),
                                                      bookmark: try? url.bookmarkData(), scoped: false)], start: 0),
                close: { dismiss() })
        } else {
            systemPlayer
        }
    }

    private var systemPlayer: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: player).ignoresSafeArea()
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).foregroundStyle(.white).frame(width: 40, height: 40).background(.black.opacity(0.6), in: Circle())
            }.padding(14)
        }
        .onAppear { player.replaceCurrentItem(with: AVPlayerItem(url: url)); player.play() }
        .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
    }
}
