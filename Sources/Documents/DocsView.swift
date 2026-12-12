import SwiftUI
import UniformTypeIdentifiers
import VisionKit
import PDFKit

private enum DocSession: Identifiable {
    case quick(URL, String)
    case text(TextSession)

    var id: String {
        switch self {
        case .quick(let u, _): return "q" + u.path
        case .text(let t): return "t" + t.id.uuidString
        }
    }
}

private enum PickPurpose { case open, merge, compress, folder }

private struct MergeItem: Identifiable {
    let id = UUID()
    let url: URL
    var name: String { url.lastPathComponent }
}

private struct SimpleNote: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// The Documents page: open, create and re-open text, Word, Excel, PowerPoint and PDF files.
struct DocsView: View {
    @StateObject private var recents = DocRecents()
    @State private var filter: DocCat = .all
    @State private var query = ""
    @State private var session: DocSession? = nil
    @State private var picking = false
    @State private var purpose: PickPurpose = .open
    @State private var mergeItems: [MergeItem] = []
    @State private var mergeSheet = false
    @State private var compressURLs: [URL] = []
    @State private var compressDialog = false
    @State private var sizeText = ""
    @State private var sizeMB = true
    @State private var compressTarget = 0
    @State private var scanning = false
    @State private var scanImages: [UIImage] = []
    @State private var scanChoice = false
    @State private var busy: String? = nil
    @State private var toast: String? = nil
    @State private var note: SimpleNote? = nil
    @State private var clearAsk = false
    @State private var supportedAsk = false
    @State private var replay = 0

    private let toolCols = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    private var types: [UTType] {
        switch purpose {
        case .open, .compress: return [.item]
        case .merge: return [.pdf]
        case .folder: return [.folder]
        }
    }

    private var filtered: [DocRecent] {
        recents.items.filter { r in
            (filter == .all || DocCore.cat(of: r.name) == filter) && (query.isEmpty || r.name.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            PU.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 12) {
                    searchBar.staggerIn(0, trigger: replay)
                    categoryCard.staggerIn(1, trigger: replay)
                    toolsCard.staggerIn(2, trigger: replay)
                    recentHeader.staggerIn(3, trigger: replay)
                    recentCard.staggerIn(4, trigger: replay)
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            if let t = toast {
                ToastBubble(text: t).padding(.bottom, 30).transition(.opacity).allowsHitTesting(false)
            }
            if let b = busy {
                ZStack {
                    Color.black.opacity(0.5).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text(b).font(.system(size: 14)).foregroundStyle(PU.text)
                    }
                    .padding(22)
                    .background(PU.card, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(PU.stroke, lineWidth: 1))
                }
            }
        }
        .navigationTitle("Documents")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { supportedAsk = true } label: {
                    VectorIconView(icon: Icons.info, color: PU.text).frame(width: 22, height: 22)
                }
                .accessibilityLabel("Supported files")
            }
        }
        .onAppear { recents.reload(); replay += 1 }
        .fileImporter(isPresented: $picking, allowedContentTypes: types, allowsMultipleSelection: purpose == .merge || purpose == .compress) { result in
            handlePick(result)
        }
        .fullScreenCover(item: $session) { s in
            switch s {
            case .quick(let u, let n):
                DocPreviewScreen(url: u, name: n) { session = nil }
            case .text(let t):
                DocTextEditor(session: t, onClose: { session = nil; recents.reload() },
                              onSaved: { url, name in recents.add(url, name: name) })
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            DocScanner(onDone: { imgs in
                scanning = false
                scanImages = imgs
                if !imgs.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { scanChoice = true } }
            }, onCancel: { scanning = false })
            .ignoresSafeArea()
        }
        .sheet(isPresented: $mergeSheet) { mergeSheetView }
        .sheet(isPresented: $compressDialog) { compressSheetView }
        .confirmationDialog("\(scanImages.count) page\(scanImages.count == 1 ? "" : "s") scanned", isPresented: $scanChoice, titleVisibility: .visible) {
            Button("Save as PDF (colour)") { saveScan(clean: false) }
            Button("Save as PDF (clean black & white)") { saveScan(clean: true) }
            Button("Cancel scan", role: .cancel) { scanImages = [] }
        }
        .alert("Clear recent files?", isPresented: $clearAsk) {
            Button("Clear", role: .destructive) { recents.clear() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Only the list is cleared; no file is deleted.") }
        .alert("Supported files", isPresented: $supportedAsk) {
            Button("OK", role: .cancel) {}
        } message: { Text(DocCore.supportedText) }
        .alert(item: $note) { n in
            Alert(title: Text(n.title), message: Text(n.message), dismissButton: .default(Text("OK")))
        }
    }

    // MARK: pieces

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(PU.sub).frame(width: 20)
            TextField("", text: $query, prompt: Text("Search").foregroundColor(PU.sub))
                .font(.system(size: 14)).foregroundStyle(PU.text)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(PU.card, in: Capsule())
        .overlay(Capsule().stroke(PU.stroke, lineWidth: 1))
    }

    private var categoryCard: some View {
        let cats: [DocCat] = [.all, .pdf, .word, .excel, .ppt, .txt]
        return PUCard {
            VStack(spacing: 14) {
                ForEach(0..<2, id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(0..<3, id: \.self) { i in
                            catCell(cats[r * 3 + i])
                        }
                    }
                }
            }
        }
    }

    private func catCell(_ c: DocCat) -> some View {
        let n = c == .all ? recents.items.count : recents.items.filter { DocCore.cat(of: $0.name) == c }.count
        let on = filter == c
        let col = Color(hex: c.color)
        return Button { filter = c } label: {
            VStack(spacing: 4) {
                Text(c == .all ? "\u{2630}" : String(c.rawValue.prefix(1)))
                    .font(.system(size: 20, weight: .bold)).foregroundStyle(col)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(col.opacity(on ? 70.0 / 255 : 35.0 / 255)))
                    .overlay(Circle().stroke(on ? col : Color.clear, lineWidth: 1.5))
                Text(c.rawValue).font(.system(size: 12, weight: .bold)).foregroundStyle(on ? PU.text : PU.sub)
                Text("(\(n))").font(.system(size: 11)).foregroundStyle(PU.sub)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableStyle())
    }

    private func tool(_ label: String, _ color: UInt32, _ glyph: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text(glyph).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Color(hex: color), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(label).font(.system(size: 12)).foregroundStyle(PU.sub)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableStyle())
    }

    private var toolsCard: some View {
        PUCard {
            Text("Tools").font(.system(size: 16, weight: .bold)).foregroundStyle(PU.text)
            LazyVGrid(columns: toolCols, spacing: 12) {
                tool("Open file", 0x2F80FF, "\u{2197}") { pick(.open) }
                tool("New text", 0x7A6A9E, "T") { newDoc(.text) }
                tool("New Word", 0x2B6CD9, "W") { newDoc(.word) }
                tool("New sheet", 0x1E9E5A, "X") { newDoc(.sheet) }
                tool("Merge PDF", 0xD93B3B, "\u{29C9}") { pick(.merge) }
                tool("Scan to PDF", 0x00A3C4, "\u{25A3}") { startScan() }
                tool("Compress", 0x8A5CF6, "\u{21F2}") { pick(.compress) }
            }
            .padding(.top, 10)
        }
    }

    private var recentHeader: some View {
        HStack {
            Text("Recent").font(.system(size: 16, weight: .bold)).foregroundStyle(PU.text)
            Spacer()
            Button { clearAsk = true } label: {
                Text("Clear").font(.system(size: 14, weight: .semibold)).foregroundStyle(PU.blueLight)
                    .padding(.horizontal, 10).padding(.vertical, 6)
            }
        }
        .padding(.top, 6)
    }

    private func chip(_ name: String) -> some View {
        let e = DocCore.ext(name)
        let col: UInt32
        switch DocCore.kind(e) {
        case .docx: col = 0x2B6CD9
        case .sheet: col = 0x1E9E5A
        case .slides: col = 0xD9692B
        case .pdf: col = 0xD93B3B
        case .legacy: col = 0x7A6A9E
        default: col = 0x4A5A78
        }
        return Text(String((e.isEmpty ? "TXT" : e.uppercased()).prefix(4)))
            .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            .frame(width: 44, height: 30)
            .background(Color(hex: col), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    private var recentCard: some View {
        let items = filtered
        return VStack(spacing: 0) {
            if items.isEmpty {
                Text(recents.items.isEmpty ? "Nothing opened yet." : "No matching files.")
                    .font(.system(size: 13)).foregroundStyle(PU.sub)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
            } else {
                ForEach(0..<items.count, id: \.self) { i in
                    let r = items[i]
                    Button { openRecent(r) } label: {
                        HStack(spacing: 12) {
                            chip(r.name)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name).font(.system(size: 15, weight: .bold)).foregroundStyle(PU.text)
                                    .lineLimit(1).truncationMode(.middle)
                                Text(Self.rel.localizedString(for: Date(timeIntervalSince1970: r.time), relativeTo: Date()))
                                    .font(.system(size: 11)).foregroundStyle(PU.sub)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .contextMenu {
                        Button(role: .destructive) { recents.remove(r) } label: { Label("Remove from list", systemImage: "xmark") }
                    }
                    if i < items.count - 1 {
                        Rectangle().fill(PU.stroke).frame(height: 1).padding(.horizontal, 14)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(PU.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(PU.stroke, lineWidth: 1))
    }

    // MARK: helpers

    private func flash(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { withAnimation { if toast == s { toast = nil } } }
    }

    private func pick(_ p: PickPurpose) {
        purpose = p
        picking = true
    }

    private func newDoc(_ m: DocEditMode) {
        session = .text(TextSession(url: nil, name: "", text: "", mode: m))
    }

    private func openRecent(_ r: DocRecent) {
        guard let url = recents.resolve(r) else { flash("Can't find that file any more"); return }
        openURL(url, name: r.name)
    }

    /// Text opens in the editor; everything else in the iPadOS viewer.
    private func openURL(_ url: URL, name: String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let kind = DocCore.kind(DocCore.ext(name))
        if kind == .text {
            guard let data = try? Data(contentsOf: url) else { flash("Can't read \(name)"); return }
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            recents.add(url, name: name)
            session = .text(TextSession(url: url, name: name, text: text, mode: .text))
            return
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("docview", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let dest = tmp.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            flash("Can't open \(name)")
            return
        }
        recents.add(url, name: name)
        session = .quick(dest, name)
    }

    private func handlePick(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, !urls.isEmpty else { return }
        switch purpose {
        case .open:
            if let u = urls.first { openURL(u, name: u.lastPathComponent) }
        case .merge:
            if urls.count < 2 { flash("Pick at least two PDFs"); return }
            mergeItems = urls.map { MergeItem(url: $0) }
            mergeSheet = true
        case .compress:
            compressURLs = urls
            sizeText = ""
            compressDialog = true
        case .folder:
            if let folder = urls.first { runCompress(into: folder) }
        }
    }

    // MARK: merge

    private var mergeSheetView: some View {
        NavigationStack {
            List {
                ForEach(Array(mergeItems.enumerated()), id: \.element.id) { i, it in
                    HStack(spacing: 10) {
                        Text("\(i + 1). \(it.name)").lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { mergeItems.swapAt(i, i - 1) } label: { Image(systemName: "chevron.up") }
                            .disabled(i == 0).buttonStyle(.borderless)
                        Button { mergeItems.swapAt(i, i + 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(i >= mergeItems.count - 1).buttonStyle(.borderless)
                        Button { mergeItems.remove(at: i) } label: { Image(systemName: "xmark") }
                            .disabled(mergeItems.count <= 2).buttonStyle(.borderless)
                    }
                }
            }
            .navigationTitle("Merge in this order")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { mergeSheet = false } }
                ToolbarItem(placement: .confirmationAction) { Button("Merge") { runMerge() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func runMerge() {
        let urls = mergeItems.map { $0.url }
        mergeSheet = false
        busy = "Merging…"
        let out = DocCore.uniqueURL("merged.pdf", in: DocCore.folder)
        DispatchQueue.global(qos: .userInitiated).async {
            var err: String? = nil
            do { try PdfTools.merge(urls, to: out) } catch { err = error.localizedDescription }
            DispatchQueue.main.async {
                busy = nil
                if let e = err { note = SimpleNote(title: "Couldn't merge", message: e); return }
                flash("Merged \(urls.count) PDFs")
                openURL(out, name: out.lastPathComponent)
            }
        }
    }

    // MARK: scan

    private func startScan() {
        if VNDocumentCameraViewController.isSupported { scanning = true } else { flash("No camera available") }
    }

    private func saveScan(clean: Bool) {
        let imgs = scanImages
        busy = "Making PDF…"
        let out = DocCore.uniqueURL("scan.pdf", in: DocCore.folder)
        DispatchQueue.global(qos: .userInitiated).async {
            var err: String? = nil
            do { try PdfTools.imagesToPdf(imgs, clean: clean, to: out) } catch { err = error.localizedDescription }
            DispatchQueue.main.async {
                busy = nil
                scanImages = []
                if let e = err { note = SimpleNote(title: "Couldn't save", message: e); return }
                openURL(out, name: out.lastPathComponent)
            }
        }
    }

    // MARK: compress

    private var compressSheetView: some View {
        NavigationStack {
            Form {
                Section {
                    Text(compressURLs.count == 1 ? "Make the file smaller than:" : "Make each file smaller than:")
                    HStack {
                        TextField("Size", text: $sizeText).keyboardType(.decimalPad)
                        Picker("", selection: $sizeMB) {
                            Text("KB").tag(false)
                            Text("MB").tag(true)
                        }
                        .pickerStyle(.segmented).frame(width: 120)
                    }
                } footer: {
                    Text("Pictures and PDFs are squeezed just enough to fit (PDF pages become pictures). If a file cannot get that small, you get the smallest it can be. Other file types can't be compressed on iPad.")
                }
            }
            .navigationTitle(compressURLs.count == 1 ? "Compress \(compressURLs[0].lastPathComponent)" : "Compress \(compressURLs.count) files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { compressDialog = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Choose folder") {
                        let v = Double(sizeText.replacingOccurrences(of: ",", with: ".")) ?? 0
                        if v <= 0 { return }
                        compressTarget = max(1024, Int(v * (sizeMB ? 1_048_576 : 1024)))
                        compressDialog = false
                        flash("Pick where the compressed copies go")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { pick(.folder) }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func runCompress(into folder: URL) {
        let urls = compressURLs
        let target = compressTarget
        busy = "Compressing…"
        DispatchQueue.global(qos: .userInitiated).async {
            let fScoped = folder.startAccessingSecurityScopedResource()
            var lines: [String] = []
            var before = 0, after = 0
            for u in urls {
                let s = u.startAccessingSecurityScopedResource()
                let o = Compressor.run(u, target: target, into: folder)
                if s { u.stopAccessingSecurityScopedResource() }
                lines.append(o.line)
                before += o.before
                after += o.after
            }
            if fScoped { folder.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async {
                busy = nil
                let saved = max(0, before - after)
                note = SimpleNote(title: saved > 0 ? "Saved \(NetFmt.bytes(Double(saved)))" : "Nothing to save",
                                  message: lines.joined(separator: "\n\n") + "\n\nYour original files were not changed.")
            }
        }
    }
}
