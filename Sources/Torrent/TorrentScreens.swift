import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The Torrent list page (Android TorrentActivity).

/// Opens the Torrent page full screen and returns to Home when it closes.
struct TorrentEntry: View {
    @Binding var selection: AppSection?
    @State private var presented = false
    var body: some View {
        Color.black.ignoresSafeArea()
            .onAppear { presented = true }
            .fullScreenCover(isPresented: $presented, onDismiss: { selection = .home }) {
                TorrentRootView(close: { presented = false })
                    .preferredColorScheme(TT.systemScheme)
            }
    }
}

// MARK: - shared dialog helpers

struct PromptSpec: Identifiable {
    let id = UUID()
    var title: String
    var initial = ""
    var hint = ""
    var multiline = false
    var keyboard: UIKeyboardType = .default
    var onOk: (String) -> Void
}

/// The one-field text dialog (Android promptText).
struct PromptSheet: View {
    let spec: PromptSpec
    @State private var text: String
    @Environment(\.dismiss) private var dismiss
    init(_ s: PromptSpec) { spec = s; _text = State(initialValue: s.initial) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(spec.title).font(.system(size: 20, weight: .medium)).foregroundStyle(TT.text)
            Group {
                if spec.multiline {
                    TextEditor(text: $text).frame(minHeight: 120).scrollContentBackground(.hidden)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty { Text(spec.hint).foregroundStyle(TT.faint).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false) }
                        }
                } else {
                    TextField(spec.hint, text: $text).keyboardType(spec.keyboard)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            }
            .foregroundStyle(TT.text)
            .padding(12).background(TT.surface, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.foregroundStyle(TT.accent).padding(.horizontal, 12)
                Button("OK") { spec.onOk(text.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                    .foregroundStyle(TT.accent).fontWeight(.medium).padding(.horizontal, 12)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TT.bg.ignoresSafeArea())
        .presentationDetents([.height(spec.multiline ? 320 : 220)])
    }
}

/// A radio list with OK / Cancel (Android single-choice dialog).
struct ChoiceSheet: View {
    let title: String
    let options: [String]
    @State var selected: Int
    var instant = false
    let onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 20, weight: .medium)).foregroundStyle(TT.text).padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(options.indices, id: \.self) { i in
                        Button {
                            selected = i
                            if instant { onPick(i); dismiss() }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: selected == i ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(selected == i ? TT.accent : TT.faint)
                                Text(options[i]).font(.system(size: 16)).foregroundStyle(TT.text)
                                Spacer()
                            }.padding(.vertical, 12).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.foregroundStyle(TT.accent).padding(.horizontal, 12)
                if !instant {
                    Button("OK") { onPick(selected); dismiss() }.foregroundStyle(TT.accent).fontWeight(.medium).padding(.horizontal, 12)
                }
            }.padding(.top, 8)
        }
        .padding(22)
        .background(TT.bg.ignoresSafeArea())
        .presentationDetents([.height(CGFloat(min(options.count, 9)) * 48 + 140), .large])
    }
}

struct TToast: ViewModifier {
    @Binding var text: String?
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let t = text {
                Text(t).font(.system(size: 14)).foregroundStyle(TT.bg)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .background(TT.text, in: Capsule())
                    .padding(.bottom, 90).transition(.opacity)
                    .task(id: t) { try? await Task.sleep(nanoseconds: 2_200_000_000); withAnimation { text = nil } }
            }
        }
        .animation(.easeOut(duration: 0.2), value: text)
    }
}
extension View { func tToast(_ t: Binding<String?>) -> some View { modifier(TToast(text: t)) } }

/// The Android top bar: a row of 44 pt icon buttons.
struct TBar<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ c: () -> Content) { content = c() }
    var body: some View { HStack(spacing: 0) { content }.padding(.horizontal, 4).padding(.top, 4) }
}

// MARK: - routes

enum TRoute: Hashable { case detail(String), settings(String), feeds }

// MARK: - the list

struct TorrentRootView: View {
    let close: () -> Void
    @ObservedObject private var eng = TorrentEngine.shared
    @State private var path: [TRoute] = []
    @State private var tab = 0
    @State private var query = ""
    @State private var searching = false
    @State private var sortKey = TPrefs.sortKey
    @State private var toast: String?
    @State private var prompt: PromptSpec?
    @State private var showSort = false
    @State private var showQueue = false
    @State private var showInfo = false
    @State private var showAdd = false
    @State private var showFile = false
    @State private var actionItem: TItem?
    @State private var deleteItem: TItem?
    @State private var born = TorrentEngine.shared.exitStamp
    @FocusState private var searchFocus: Bool
    private let tabLabels = ["All", "Queued", "Finished"]

    private var all: [TItem] { _ = eng.tick; return eng.items }

    private var visible: [TItem] {
        var l = all
        switch tab { case 1: l = l.filter { !$0.finished }; case 2: l = l.filter { $0.finished }; default: break }
        if !query.isEmpty { l = l.filter { $0.title.localizedCaseInsensitiveContains(query) } }
        switch sortKey {
        case 1: return l.sorted { $0.title.lowercased() < $1.title.lowercased() }
        case 2: return l.sorted { $0.addedAt > $1.addedAt }
        case 3: return l.sorted { $0.finishedAt > $1.finishedAt }
        case 4: return l.sorted { $0.down > $1.down }
        case 5: return l.sorted { $0.up > $1.up }
        case 6: return l.sorted { ($0.eta < 0 ? Int64.max : $0.eta) < ($1.eta < 0 ? Int64.max : $1.eta) }
        case 7: return l.sorted { $0.progress > $1.progress }
        default: return l
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottomTrailing) {
                TT.bg.ignoresSafeArea()
                VStack(spacing: 0) {
                    topBar
                    HStack { TTitle(text: "Torrents"); Spacer() }.padding(.horizontal, 20).padding(.top, 6)
                    HStack { Text(summary).font(.system(size: 13.5)).foregroundStyle(TT.sub); Spacer() }
                        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 14)
                    if searching {
                        TextField("Search torrents", text: $query)
                            .font(.system(size: 15)).foregroundStyle(TT.text).focused($searchFocus)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(TT.surface, in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 16).padding(.bottom, 10)
                    }
                    segmented
                    if !eng.backend.available {
                        Text("Downloads need the download engine, which is not part of this build yet. You can still organise the list.")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(TT.accent)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(TT.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 16).padding(.top, 6)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(visible) { t in
                                TorrentRow(t: t,
                                           toggle: { t.userPaused ? eng.resume(t) : eng.pause(t) },
                                           open: { path.append(.detail(t.hash)) },
                                           longPress: { actionItem = t })
                            }
                            if visible.isEmpty {
                                Text("Nothing here yet.\nTap + to add a magnet link or a .torrent file.")
                                    .font(.system(size: 15)).foregroundStyle(TT.sub).multilineTextAlignment(.center)
                                    .lineSpacing(4).padding(.top, 90).padding(.horizontal, 24)
                            }
                            Color.clear.frame(height: 100)
                        }
                    }
                    .scrollIndicators(.hidden)
                    .id(tab)
                    .transition(.opacity)
                }
                Button { showAdd = true } label: {
                    Image(systemName: "plus").font(.system(size: 22, weight: .regular)).foregroundStyle(TT.onAccent)
                        .frame(width: 56, height: 56).background(TT.accent, in: Circle())
                        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
                }.buttonStyle(.plain).padding(20)
            }
            .navigationBarHidden(true)
            .navigationDestination(for: TRoute.self) { r in
                switch r {
                case .detail(let h): TorrentDetailView(hash: h, back: { if !path.isEmpty { path.removeLast() } })
                case .settings(let p): TorrentSettingsView(page: p, push: { path.append(.settings($0)) }, back: { if !path.isEmpty { path.removeLast() } })
                case .feeds: TorrentFeedsView(back: { if !path.isEmpty { path.removeLast() } })
                }
            }
        }
        .gesture(DragGesture(minimumDistance: 30).onEnded { v in
            guard path.isEmpty else { return }
            let dx = v.translation.width, dy = v.translation.height
            if abs(dx) > 70, abs(dx) > abs(dy) * 1.8 { withAnimation(.easeOut(duration: 0.18)) { tab = max(0, min(2, tab + (dx < 0 ? 1 : -1))) } }
        })
        .tToast($toast)
        .sheet(item: $prompt) { PromptSheet($0) }
        .sheet(isPresented: $showSort) {
            ChoiceSheet(title: "Sort by",
                        options: ["Queue number", "Name", "Date added", "Date finished", "Download speed", "Upload speed", "ETA", "Download progress"],
                        selected: sortKey) { TPrefs.sortKey = $0; sortKey = $0 }
        }
        .sheet(isPresented: $showQueue) { QueueSheet() }
        .alert("Session info", isPresented: $showInfo) { Button("OK", role: .cancel) {} } message: { Text(infoText) }
        .confirmationDialog("Add torrent", isPresented: $showAdd, titleVisibility: .visible) {
            Button("Paste a link or magnet") { addFromLink() }
            Button("Choose a .torrent file") { showFile = true }
        }
        .fileImporter(isPresented: $showFile, allowedContentTypes: [.data]) { r in
            if case .success(let u) = r { importFile(u) }
        }
        .confirmationDialog(actionItem?.title ?? "", isPresented: Binding(get: { actionItem != nil }, set: { if !$0 { actionItem = nil } }), titleVisibility: .visible) {
            if let t = actionItem {
                Button(t.userPaused ? "Resume" : "Pause") { t.userPaused ? eng.resume(t) : eng.pause(t) }
                Button("Move to top") { eng.move(t, to: 0) }
                Button("Recheck files") { eng.recheck(t) }
                Button("Copy magnet link") { UIPasteboard.general.string = eng.magnetFor(t); toast = "Magnet link copied" }
                Button("Remove from list") { eng.remove(t, deleteFiles: false) }
                Button("Remove and delete files", role: .destructive) { deleteItem = t }
            }
        }
        .alert("Delete files?", isPresented: Binding(get: { deleteItem != nil }, set: { if !$0 { deleteItem = nil } })) {
            Button("Delete", role: .destructive) { if let t = deleteItem { eng.remove(t, deleteFiles: true) }; deleteItem = nil }
            Button("Cancel", role: .cancel) { deleteItem = nil }
        } message: { Text("This removes \u{201C}\(deleteItem?.title ?? "")\u{201D} and its downloaded files.") }
        .onAppear { eng.uiOpened(); takePending() }
        .onDisappear { eng.uiClosed() }
        .onChange(of: eng.exitStamp) { _, s in if s != born { close() } }
        .onReceive(NotificationCenter.default.publisher(for: .torrentPending)) { _ in takePending() }
        .onOpenURL { handle($0) }
    }

    // MARK: pieces

    private var topBar: some View {
        TBar {
            TIconButton(system: "arrow.left") { close() }
            TIconButton(system: "power") { eng.shutdown(); close() }
            Spacer()
            TIconButton(system: "magnifyingglass") {
                searching.toggle()
                if searching { searchFocus = true } else { query = "" }
            }
            TIconButton(system: "arrow.up.arrow.down") { showSort = true }
            Menu {
                Button("Feeds") { path.append(.feeds) }
                Button("Resume all") { eng.resumeAll() }
                Button("Pause all") { eng.pauseAll() }
                Button("Reorder queue") { showQueue = true }
                Button("Session info") { showInfo = true }
                Button("Settings") { path.append(.settings("")) }
                Button("Shut down") { eng.shutdown(); close() }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 20)).foregroundStyle(TT.text).frame(width: 44, height: 44).contentShape(Rectangle())
            }
        }
    }

    private var segmented: some View {
        let counts = [all.count, all.filter { !$0.finished }.count, all.filter { $0.finished }.count]
        return HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { i in
                Button { withAnimation(.easeOut(duration: 0.18)) { tab = i } } label: {
                    Text("\(tabLabels[i])  \(counts[i])").font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(tab == i ? TT.text : TT.sub)
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(tab == i ? TT.surfaceHi : .clear, in: RoundedRectangle(cornerRadius: 11))
                }.buttonStyle(.plain)
            }
        }
        .padding(3).background(TT.surface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16).padding(.bottom, 6)
    }

    private var summary: String {
        let l = all
        if l.isEmpty { return "No torrents yet" }
        let d = l.reduce(Int64(0)) { $0 + $1.down }, u = l.reduce(Int64(0)) { $0 + $1.up }
        return "\(l.count) torrent\(l.count == 1 ? "" : "s")  \u{2022}  \(TT.speed(d)) \u{2193}  \(TT.speed(u)) \u{2191}"
    }

    private var infoText: String {
        let i = eng.sessionInfo()
        var s = "Download speed: \(TT.speed(i.down))\nUpload speed: \(TT.speed(i.up))\n\n"
        s += "Torrents: \(i.torrents)  (active \(i.active), queued \(i.queued), finished \(i.finished))\n"
        s += "Connected peers: \(i.peers)  (seeds \(i.seeds))\n"
        s += "Uploaded in total: \(TT.size(i.uploaded))\n"
        s += "Listening port: \(i.port)\n"
        s += "Engine: \(i.running ? "running" : "stopped")"
        if let b = i.block { s += "\nPaused by a rule: \(b)" }
        return s
    }

    // MARK: adding

    private func addFromLink() {
        var initial = ""
        if let clip = UIPasteboard.general.string, clip.lowercased().hasPrefix("magnet:") || clip.lowercased().hasPrefix("http") { initial = clip }
        prompt = PromptSpec(title: "Add from link", initial: initial, hint: "magnet:?xt=\u{2026} or a .torrent link", multiline: true) { txt in
            eng.addFromUrl(txt) { toast = $0 }
        }
    }

    private func importFile(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url) else { toast = "Could not read that file"; return }
        if d.count > 8_000_000 { toast = "That file is too big for a .torrent"; return }
        toast = eng.addTorrentBytes(d)
    }

    private func takePending() {
        if let u = eng.pendingURL { eng.pendingURL = nil; handle(u) }
    }

    private func handle(_ u: URL) {
        if u.scheme?.lowercased() == "magnet" { toast = eng.addMagnet(u.absoluteString) }
        else if u.isFileURL { importFile(u) }
        else { eng.addFromUrl(u.absoluteString) { toast = $0 } }
    }
}

// MARK: - one row

struct TorrentRow: View {
    let t: TItem
    let toggle: () -> Void
    let open: () -> Void
    let longPress: () -> Void

    var body: some View {
        let total = t.wanted > 0 ? t.wanted : t.totalSize
        let fill: Color = t.error != nil ? TT.danger : (t.userPaused ? TT.faint : TT.accent)
        var speeds = "\u{2193} \(TT.speed(t.down))"
        if t.up > 0 { speeds += "   \u{2191} \(TT.speed(t.up))" }
        if t.down > 0 && t.eta >= 0 { speeds += "   \u{2022}  \(TT.eta(t.eta)) left" }
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(t.title).font(.system(size: 15.5)).foregroundStyle(TT.text).lineLimit(2)
                    TMeter(value: Double(t.progress), fill: fill)
                    HStack {
                        Text("\(TT.pct(t.progress))  \u{2022}  \(TT.size(t.done)) of \(TT.size(total))")
                        Spacer()
                        Text(t.status).lineLimit(1)
                    }.font(.system(size: 12.5)).foregroundStyle(TT.sub)
                    Text(speeds).font(.system(size: 12.5)).foregroundStyle(TT.sub)
                }
                Button(action: toggle) {
                    Image(systemName: t.userPaused ? "play.fill" : "pause.fill").font(.system(size: 15)).foregroundStyle(TT.text)
                        .frame(width: 40, height: 40).background(TT.surface, in: Circle())
                }.buttonStyle(.plain)
            }
            .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 14)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .onLongPressGesture(perform: longPress)
            TDivider().padding(.horizontal, 20)
        }
    }
}

// MARK: - reorder queue

struct QueueSheet: View {
    @ObservedObject private var eng = TorrentEngine.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let list = { _ = eng.tick; return eng.items }()
        VStack(alignment: .leading, spacing: 8) {
            Text("Reorder queue").font(.system(size: 20, weight: .medium)).foregroundStyle(TT.text)
            if list.isEmpty { Text("The queue is empty.").font(.system(size: 14)).foregroundStyle(TT.sub).padding(.top, 8) }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                        HStack {
                            Text("\(i + 1)").font(.system(size: 14, weight: .medium)).foregroundStyle(TT.accent).padding(.leading, 6).padding(.trailing, 10)
                            Text(t.title).font(.system(size: 14)).foregroundStyle(TT.text).lineLimit(2)
                            Spacer()
                            Button { eng.move(t, to: i - 1) } label: { Text("\u{25B2}").font(.system(size: 18)).foregroundStyle(TT.accent).padding(.horizontal, 14).padding(.vertical, 10) }
                            Button { eng.move(t, to: i + 1) } label: { Text("\u{25BC}").font(.system(size: 18)).foregroundStyle(TT.accent).padding(.horizontal, 14).padding(.vertical, 10) }
                        }
                    }
                }
            }
            HStack { Spacer(); Button("Done") { dismiss() }.foregroundStyle(TT.accent).fontWeight(.medium) }
        }
        .padding(22).background(TT.bg.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}
