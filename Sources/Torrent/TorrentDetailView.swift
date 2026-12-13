import SwiftUI
import UIKit
import UniformTypeIdentifiers

// One torrent: Details, Status, Files, Trackers, Peers, Pieces (Android TorrentDetailActivity).

struct TorrentDetailView: View {
    let hash: String
    let back: () -> Void
    @ObservedObject private var eng = TorrentEngine.shared
    @State private var tab = 0
    @State private var born = TorrentEngine.shared.exitStamp
    @State private var toast: String?
    @State private var prompt: PromptSpec?
    @State private var showSeed = false
    @State private var showFolder = false
    @State private var showMenu = false
    @State private var confirmDelete = false
    @State private var fileQuery = ""
    @State private var fileFilter = 0            // 0 all, 1 finished, 2 not finished
    @State private var pend: [Int]?              // staged priorities, applied only with the Apply button
    @State private var filePick: FileRow?
    @State private var files: [FileRow] = []
    @State private var trackers: [TrackerRow] = []
    @State private var peers: [PeerRow] = []
    @State private var map: PieceMap?
    private let names = ["Details", "Status", "Files", "Trackers", "Peers", "Pieces"]

    private var t: TItem? { _ = eng.tick; return eng.items.first { $0.hash == hash } }

    var body: some View {
        ZStack(alignment: .bottom) {
            TT.bg.ignoresSafeArea()
            if let t {
                VStack(spacing: 0) {
                    topBar(t)
                    tabStrip
                    TDivider()
                    if tab == 2 { filesHeader }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            switch tab {
                            case 0: details(t)
                            case 1: status(t)
                            case 2: filesBody
                            case 3: trackersBody
                            case 4: peersBody
                            default: piecesBody(t)
                            }
                        }
                        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 110)
                        .frame(maxWidth: 820, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                    .id(tab)
                    .transition(.opacity)
                }
                floating(t)
            } else {
                Color.clear.onAppear { back() }
            }
        }
        .navigationBarHidden(true)
        .tToast($toast)
        .sheet(item: $prompt) { PromptSheet($0) }
        .sheet(isPresented: $showSeed) {
            ChoiceSheet(title: "Seeding limits", options: ["Use the global setting", "Off", "Share ratio", "Seeding time (minutes)"],
                        selected: 0, instant: true) { w in
                guard let t else { return }
                switch w {
                case 0: eng.setSeedLimit(t, mode: -1, value: 0)
                case 1: eng.setSeedLimit(t, mode: 0, value: 0)
                case 2:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        prompt = PromptSpec(title: "Stop at share ratio", initial: "2.0", keyboard: .decimalPad) {
                            eng.setSeedLimit(t, mode: 1, value: Float($0) ?? 2)
                        }
                    }
                default:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        prompt = PromptSpec(title: "Stop after minutes", initial: "60", keyboard: .numberPad) {
                            eng.setSeedLimit(t, mode: 2, value: Float(Int($0) ?? 60))
                        }
                    }
                }
            }
        }
        .fileImporter(isPresented: $showFolder, allowedContentTypes: [.folder]) { r in
            if case .success(let u) = r, let t { eng.setSavePath(t, FolderAccess.remember(u)) }
        }
        .sheet(item: $filePick) { f in
            ChoiceSheet(title: (f.path as NSString).lastPathComponent, options: ["Do not download", "Normal priority", "High priority"],
                        selected: f.prio == 0 ? 0 : (f.prio >= 7 ? 2 : 1), instant: true) { w in
                let v = w == 0 ? 0 : (w == 1 ? 4 : 7)
                stage { $0 == f.index ? v : -1 }
            }
        }
        .alert("Delete files?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { if let t { eng.remove(t, deleteFiles: true) }; back() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the torrent and its downloaded files.") }
        .gesture(DragGesture(minimumDistance: 30).onEnded { v in
            let dx = v.translation.width, dy = v.translation.height
            if abs(dx) > 70, abs(dx) > abs(dy) * 1.8 { select(max(0, min(5, tab + (dx < 0 ? 1 : -1)))) }
        })
        .onAppear { eng.uiOpened(); poll() }
        .onDisappear { eng.uiClosed() }
        .onChange(of: eng.tick) { _, _ in poll() }
        .onChange(of: eng.exitStamp) { _, s in if s != born { back() } }
    }

    // MARK: chrome

    private func topBar(_ t: TItem) -> some View {
        TBar {
            TIconButton(system: "arrow.left") { back() }
            Text(t.title).font(.system(size: 17, weight: .medium)).foregroundStyle(TT.text).lineLimit(1)
                .padding(.horizontal, 6).frame(maxWidth: .infinity, alignment: .leading)
            TIconButton(system: t.userPaused ? "play.fill" : "pause.fill") { t.userPaused ? eng.resume(t) : eng.pause(t) }
            TIconButton(system: "arrow.triangle.2.circlepath") { eng.recheck(t); toast = "Rechecking files" }
            Menu {
                Button("Force reannounce") { eng.reannounce(t); toast = "Asking the trackers again" }
                Button("Move to top of queue") { eng.move(t, to: 0) }
                Button("Copy magnet link") { UIPasteboard.general.string = eng.magnetFor(t); toast = "Magnet link copied" }
                ShareLink("Share magnet link", item: eng.magnetFor(t))
                Button("Remove from list") { eng.remove(t, deleteFiles: false); back() }
                Button("Remove and delete files", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 20)).foregroundStyle(TT.text).frame(width: 44, height: 44).contentShape(Rectangle())
            }
        }
    }

    private var tabStrip: some View {
        ScrollViewReader { sp in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(names.indices, id: \.self) { i in
                        TChip(text: names[i], selected: tab == i) { select(i) }.id(i)
                    }
                }.padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
            .onChange(of: tab) { _, v in withAnimation { sp.scrollTo(v, anchor: .center) } }
        }
    }

    private func select(_ i: Int) {
        if i == tab { return }
        withAnimation(.easeOut(duration: 0.18)) { tab = i }
        poll()
    }

    /// The floating "Add trackers / Add peers" and Apply / Cancel buttons.
    @ViewBuilder private func floating(_ t: TItem) -> some View {
        if tab == 2, pend != nil {
            HStack(spacing: 8) {
                Button { pend = nil } label: {
                    Text("Cancel").font(.system(size: 15, weight: .medium)).foregroundStyle(TT.accent).padding(.horizontal, 24).padding(.vertical, 12)
                }.buttonStyle(.plain)
                Button {
                    if let p = pend { eng.applyFilePriorities(t, p) }
                    pend = nil; toast = "Applied"; poll()
                } label: {
                    Text("Apply").font(.system(size: 15, weight: .medium)).foregroundStyle(TT.onAccent)
                        .padding(.horizontal, 28).padding(.vertical, 12).background(TT.accent, in: Capsule())
                }.buttonStyle(.plain)
            }
            .padding(8).background(TT.surfaceHi, in: Capsule()).shadow(color: .black.opacity(0.2), radius: 8, y: 3).padding(.bottom, 20)
        } else if tab == 3 {
            fab("Add trackers") {
                prompt = PromptSpec(title: "Add trackers", hint: "One tracker URL per line", multiline: true) { txt in
                    eng.addTrackers(t, txt.split(whereSeparator: \.isNewline).map { String($0) }); poll()
                }
            }
        } else if tab == 4 {
            fab("Add peers") {
                prompt = PromptSpec(title: "Add peer", hint: "ip:port") { txt in
                    guard let i = txt.lastIndex(of: ":"), let port = Int(txt[txt.index(after: i)...]), i != txt.startIndex else {
                        toast = "Use the form 1.2.3.4:6881"; return
                    }
                    eng.addPeer(t, ip: String(txt[..<i]), port: port)
                }
            }
        }
    }

    private func fab(_ text: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.system(size: 15, weight: .medium)).foregroundStyle(TT.onAccent)
                .padding(.horizontal, 24).padding(.vertical, 14).background(TT.accent, in: Capsule())
                .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        }.buttonStyle(.plain).padding(.bottom, 20)
    }

    // MARK: small builders

    private func label(_ s: String) -> some View {
        Text(s).font(.system(size: 12.5)).foregroundStyle(TT.sub).padding(.top, 14).padding(.bottom, 3)
    }
    private func heading(_ s: String) -> some View {
        Text(s).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(TT.accent).padding(.top, 24).padding(.bottom, 2)
    }

    private func field(_ lbl: String, _ value: String, sub: String? = nil, edit: (() -> Void)? = nil, copy: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    label(lbl)
                    Text(value).font(.system(size: 16)).foregroundStyle(TT.text).textSelection(.disabled)
                    if let sub, !sub.isEmpty { Text(sub).font(.system(size: 12.5)).foregroundStyle(TT.sub) }
                }.padding(.bottom, 12)
                Spacer(minLength: 8)
                if let edit {
                    Button(action: edit) {
                        Image(systemName: "pencil").font(.system(size: 18)).foregroundStyle(TT.sub).frame(width: 40, height: 40).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .contentShape(Rectangle())
            .onLongPressGesture { if copy { UIPasteboard.general.string = value; toast = "Copied" } }
            TDivider()
        }
    }

    private func pair(_ l1: String, _ v1: String, _ l2: String, _ v2: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) { label(l1); Text(v1).font(.system(size: 16)).foregroundStyle(TT.text) }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) { label(l2); Text(v2).font(.system(size: 16)).foregroundStyle(TT.text) }
            }.padding(.bottom, 12)
            TDivider()
        }
    }

    private func switchRow(_ text: String, _ on: Bool, _ change: @escaping (Bool) -> Void) -> some View {
        HStack {
            Text(text).font(.system(size: 15.5)).foregroundStyle(TT.text)
            Spacer()
            TToggle(isOn: Binding(get: { on }, set: change))
        }.padding(.vertical, 8)
    }

    // MARK: DETAILS

    private func seedText(_ t: TItem) -> String {
        let mode = t.seedMode >= 0 ? t.seedMode : TPrefs.seedMode
        let v: Float = t.seedMode >= 0 ? t.seedValue : (mode == 1 ? TPrefs.seedRatio : Float(TPrefs.seedMinutes))
        switch mode {
        case 1: return "Share ratio \(v)"
        case 2: return "Seeding time \(Int(v)) min"
        default: return "Off"
        }
    }

    private func freeSpace(_ path: String) -> String {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 { url.deleteLastPathComponent() }
        if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let c = v.volumeAvailableCapacityForImportantUsage { return TT.size(c) + " free" }
        return ""
    }

    @ViewBuilder private func details(_ t: TItem) -> some View {
        field("Name", t.title, edit: {
            prompt = PromptSpec(title: "Rename", initial: t.title) { eng.rename(t, $0) }
        })
        let sp = t.savePath.isEmpty ? TPrefs.savePathOrDefault() : t.savePath
        field("Storage path", sp, sub: freeSpace(sp), edit: { showFolder = true })
        pair("Total size", TT.size(t.totalSize), "Files", String(t.numFiles))
        heading("Torrent settings")
        switchRow("Enable sequential download", t.sequential) { eng.setSequential(t, $0) }
        switchRow("Download first and last pieces first", t.firstLast) { eng.setFirstLast(t, $0) }
        Group {
        TDivider().padding(.top, 8)
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                label("Seeding limits")
                if t.seedMode < 0 { Text("Using the global seeding limits").font(.system(size: 13)).foregroundStyle(TT.accent) }
                Text(seedText(t)).font(.system(size: 16)).foregroundStyle(TT.text)
            }.padding(.bottom, 12)
            Spacer()
            Button { showSeed = true } label: {
                Image(systemName: "pencil").font(.system(size: 18)).foregroundStyle(TT.sub).frame(width: 40, height: 40).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        TDivider()
        field("Date added", TT.date(t.addedAt))
        field("Hash", t.hash, copy: true)
        }
    }

    // MARK: STATUS

    @ViewBuilder private func status(_ t: TItem) -> some View {
        Text(t.title).font(.system(size: 17, weight: .medium)).foregroundStyle(TT.text).padding(.top, 10).padding(.bottom, 12)
        HStack(alignment: .bottom) {
            Text(TT.pct(t.progress)).font(.system(size: 44, weight: .light)).foregroundStyle(TT.text)
            Spacer()
            Text(t.status).font(.system(size: 14)).foregroundStyle(TT.sub).padding(.bottom, 10)
        }
        TMeter(value: Double(t.progress), height: 6)
        HStack(spacing: 12) {
            tile("Download", TT.speed(t.down))
            tile("Upload", TT.speed(t.up))
        }.padding(.vertical, 8)
        let total = t.wanted > 0 ? t.wanted : t.totalSize
        pair("Downloaded", "\(TT.size(t.done))/\(TT.size(total))", "ETA", TT.eta(t.eta))
        pair("Leechers", String(max(t.peers - t.seeds, 0)), "Seeders", String(t.seeds))
        let ratio = t.done > 0 ? Double(t.uploaded) / Double(t.done) : 0
        pair("Uploaded", TT.size(t.uploaded), "Share ratio", String(format: "%.3f", ratio))
        pair("Active time", TT.duration(t.activeMs / 1000), "Seeding time", TT.duration(t.seedMs / 1000))
        let ps = t.pieceLen > 0 ? " (\(TT.size(Int64(t.pieceLen)).replacingOccurrences(of: ".0", with: "")))" : ""
        pair("Availability", String(format: "%.2f", Double(t.availability)), "Pieces", "\(grouped(t.havePieces))/\(grouped(t.numPieces))" + ps)
    }

    private func grouped(_ n: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    private func tile(_ l: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(l).font(.system(size: 12.5)).foregroundStyle(TT.sub)
            Text(v).font(.system(size: 18)).foregroundStyle(TT.text)
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        .background(TT.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: FILES

    private var shownFiles: [FileRow] {
        var l = files
        if let pd = pend, pd.count == files.count { l = files.map { FileRow(index: $0.index, path: $0.path, size: $0.size, done: $0.done, prio: pd[$0.index]) } }
        if !fileQuery.isEmpty { l = l.filter { $0.path.localizedCaseInsensitiveContains(fileQuery) } }
        switch fileFilter {
        case 1: return l.filter { $0.size > 0 && $0.done >= $0.size }
        case 2: return l.filter { $0.prio != 0 && $0.done < $0.size }
        default: return l
        }
    }

    private var filesHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Search files", text: $fileQuery)
                    .font(.system(size: 15)).foregroundStyle(TT.text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(TT.surface, in: RoundedRectangle(cornerRadius: 12))
                TChip(text: "Finished", selected: fileFilter == 1, bg: TT.surface) { fileFilter = fileFilter == 1 ? 0 : 1 }
                TChip(text: "Not finished", selected: fileFilter == 2, bg: TT.surface) { fileFilter = fileFilter == 2 ? 0 : 2 }
            }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
            HStack {
                Button { stage { _ in 4 } } label: {
                    Text("Select all").font(.system(size: 14, weight: .medium)).foregroundStyle(TT.accent).frame(maxWidth: .infinity).padding(.vertical, 10)
                }.buttonStyle(.plain)
                Button { stage { _ in 0 } } label: {
                    Text("Select none").font(.system(size: 14, weight: .medium)).foregroundStyle(TT.accent).frame(maxWidth: .infinity).padding(.vertical, 10)
                }.buttonStyle(.plain)
            }.padding(.horizontal, 16).padding(.bottom, 6)
            TDivider()
        }
    }

    /// Stages a change (the closure gives the new priority for a file index, or -1 to keep it); nothing is applied until Apply.
    private func stage(_ change: (Int) -> Int) {
        var cur = pend ?? files.sorted { $0.index < $1.index }.map { $0.prio }
        if cur.isEmpty { return }
        for i in cur.indices { let v = change(i); if v >= 0 { cur[i] = v } }
        pend = cur
    }

    @ViewBuilder private var filesBody: some View {
        let l = shownFiles
        if l.isEmpty { Text("No files to show.").font(.system(size: 14)).foregroundStyle(TT.sub).padding(.top, 24) }
        ForEach(l) { f in
            HStack(spacing: 12) {
                Image(systemName: "doc").font(.system(size: 18)).foregroundStyle(TT.sub)
                    .frame(width: 40, height: 40).background(TT.surface, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 0) {
                    Text((f.path as NSString).lastPathComponent).font(.system(size: 14.5)).foregroundStyle(TT.text).lineLimit(2)
                    if f.prio != 0 {
                        TMeter(value: f.size > 0 ? Double(f.done) / Double(f.size) : 0)
                        Text("\(TT.size(f.done)) of \(TT.size(f.size))  \u{2022}  \(f.prio >= 7 ? "High" : "Normal") priority")
                            .font(.system(size: 12.5)).foregroundStyle(TT.sub)
                    } else {
                        Text(TT.size(f.size)).font(.system(size: 12.5)).foregroundStyle(TT.sub)
                    }
                }
                Spacer(minLength: 4)
                Button { let v = f.prio != 0 ? 0 : 4; stage { $0 == f.index ? v : -1 } } label: {
                    Image(systemName: f.prio != 0 ? "checkmark.square.fill" : "square").font(.system(size: 22))
                        .foregroundStyle(f.prio != 0 ? TT.accent : TT.faint).frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .padding(.vertical, 10).contentShape(Rectangle())
            .onTapGesture { filePick = f }
        }
    }

    // MARK: TRACKERS / PEERS / PIECES

    @ViewBuilder private var trackersBody: some View {
        if trackers.isEmpty { Text("No trackers yet.").font(.system(size: 14)).foregroundStyle(TT.sub).padding(.top, 24) }
        ForEach(trackers) { tr in
            Text(tr.url).font(.system(size: 16)).foregroundStyle(TT.text).padding(.top, 12)
            Text("Tier \(tr.tier)" + (tr.status.isEmpty ? "" : "  ·  \(tr.status)") + (tr.seeds + tr.peers > 0 ? "  ·  \(tr.seeds) seeds, \(tr.peers) peers" : ""))
                .font(.system(size: 13)).foregroundStyle(TT.sub).padding(.bottom, 12)
            TDivider()
        }
    }

    @ViewBuilder private var peersBody: some View {
        if peers.isEmpty {
            Text("This torrent has not connected to any peers yet.").font(.system(size: 15)).foregroundStyle(TT.text)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 120)
        }
        ForEach(peers) { p in
            Text(p.addr).font(.system(size: 16)).foregroundStyle(TT.text).padding(.top, 12)
            Text("\(p.client) \u{2022} \(TT.pct(p.progress))").font(.system(size: 13)).foregroundStyle(TT.sub)
            Text("\(TT.speed(p.down)) \u{2193}   \(TT.speed(p.up)) \u{2191}").font(.system(size: 13)).foregroundStyle(TT.sub).padding(.bottom, 12)
            TDivider()
        }
    }

    @ViewBuilder private func piecesBody(_ t: TItem) -> some View {
        if let m = map {
            let have = t.finished ? m.total : m.have.filter { $0 }.count
            pair("PIECES", "\(grouped(have))/\(grouped(m.total))", "PIECE SIZE", t.pieceLen > 0 ? TT.size(Int64(t.pieceLen)) : "-")
            heading("PIECE MAP")
            PieceMapView(map: m, style: TPrefs.pieceStyle).padding(.top, 8)
        } else {
            Text("Pieces appear once the torrent is running.").font(.system(size: 14)).foregroundStyle(TT.sub).padding(.vertical, 10)
        }
    }

    // MARK: data

    private func poll() {
        guard let t else { return }
        switch tab {
        case 2: files = eng.files(t)
        case 3: trackers = eng.trackers(t)
        case 4: peers = eng.peers(t)
        case 5: map = eng.pieceMap(t)
        default: break
        }
    }
}

/// The piece map: squares, dots or bars (Android PieceMapView). Very large maps are shown in groups of pieces.
struct PieceMapView: View {
    let map: PieceMap
    let style: Int
    private let cols = 48

    private var groups: Int { max(1, Int((Double(map.total) / Double(cols * 120)).rounded(.up))) }
    private var count: Int { (map.total + groups - 1) / groups }
    private var rows: Int { max(1, (count + cols - 1) / cols) }

    var body: some View {
        Canvas { ctx, size in
            if map.total <= 0 { return }
            let pitch = size.width / CGFloat(cols)
            let cell = max(1, pitch - 2)
            for c in 0..<count {
                let lo = c * groups, hi = min(map.total, lo + groups)
                var have = 0
                for i in lo..<hi where i < map.have.count && map.have[i] { have += 1 }
                let f = Double(have) / Double(max(1, hi - lo))
                let x = CGFloat(c % cols) * pitch, y = CGFloat(c / cols) * pitch
                let r = CGRect(x: x, y: y, width: cell, height: cell)
                let col: Color = f >= 1 ? TT.accent : (f > 0 ? TT.accent.opacity(0.5) : TT.track)
                switch style {
                case 1:
                    ctx.fill(Path(ellipseIn: r), with: .color(col))
                case 2:
                    ctx.fill(Path(r), with: .color(TT.track))
                    ctx.fill(Path(CGRect(x: x, y: y + cell * CGFloat(1 - f), width: cell, height: cell * CGFloat(f))), with: .color(TT.accent))
                default:
                    ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(col))
                }
            }
        }
        .aspectRatio(CGFloat(cols) / CGFloat(rows), contentMode: .fit)
        .frame(maxWidth: .infinity)
    }
}
