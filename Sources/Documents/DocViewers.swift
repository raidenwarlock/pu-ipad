import SwiftUI
import QuickLook
import VisionKit
import UIKit

// MARK: - viewer for Word, Excel, PowerPoint, PDF and pictures (the iPadOS Quick Look viewer)

struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }

    func updateUIViewController(_ c: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ u: URL) { url = u }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}

struct DocPreviewScreen: View {
    let url: URL
    let name: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onClose) {
                    Text("Close").font(.system(size: 16, weight: .semibold)).foregroundStyle(PU.blueLight)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                }
                Text(name)
                    .font(.system(size: 17, weight: .bold)).foregroundStyle(PU.text)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").foregroundStyle(PU.blueLight).padding(8)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(PU.bg)
            QuickLookView(url: url)
        }
        .background(PU.bg.ignoresSafeArea())
    }
}

// MARK: - text editor (text, new Word document, new sheet)

enum DocEditMode { case text, word, sheet

    var defaultName: String {
        switch self {
        case .text: return "untitled.txt"
        case .word: return "document.docx"
        case .sheet: return "table.csv"
        }
    }
}

struct TextSession: Identifiable {
    let id = UUID()
    var url: URL?
    var name: String
    var text: String
    var mode: DocEditMode
}

struct DocTextEditor: View {
    let session: TextSession
    let onClose: () -> Void
    let onSaved: (URL, String) -> Void

    @State private var text: String
    @State private var url: URL?
    @State private var name: String
    @State private var dirty = false
    @State private var askName = false
    @State private var fileName = ""
    @State private var toast: String? = nil
    @State private var closeAsk = false
    @State private var mono = true
    @FocusState private var focus: Bool

    init(session: TextSession, onClose: @escaping () -> Void, onSaved: @escaping (URL, String) -> Void) {
        self.session = session
        self.onClose = onClose
        self.onSaved = onSaved
        _text = State(initialValue: session.text)
        _url = State(initialValue: session.url)
        _name = State(initialValue: session.name.isEmpty ? session.mode.defaultName : session.name)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            PU.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Button { if dirty { closeAsk = true } else { onClose() } } label: {
                        Text("Close").font(.system(size: 16, weight: .semibold)).foregroundStyle(PU.blueLight)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    Text(name + (dirty ? " \u{2022}" : ""))
                        .font(.system(size: 17, weight: .bold)).foregroundStyle(PU.text)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Menu {
                        Button(mono ? "Proportional font" : "Monospaced font") { mono.toggle() }
                        Button("Save as PDF") { savePdf() }
                        ShareLink(item: text) { Label("Share text", systemImage: "square.and.arrow.up") }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 20)).foregroundStyle(PU.blueLight).padding(8)
                    }
                    Button(action: save) {
                        Text("Save").font(.system(size: 16, weight: .bold)).foregroundStyle(PU.blueLight)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                Rectangle().fill(PU.stroke).frame(height: 1)
                TextEditor(text: $text)
                    .font(.system(size: 17, design: mono ? .monospaced : .default))
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(PU.text)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                    .focused($focus)
                    .onChange(of: text) { _, _ in dirty = true }
            }
            if let t = toast {
                ToastBubble(text: t).padding(.bottom, 40).transition(.opacity).allowsHitTesting(false)
            }
        }
        .onAppear { if session.url == nil { focus = true } }
        .alert("Save as", isPresented: $askName) {
            TextField("File name", text: $fileName)
            Button("Save") { saveNew(fileName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(session.mode == .word ? "Saved as a Word document in the Files app." : session.mode == .sheet ? "Saved as a CSV table in the Files app." : "Saved in the Files app.")
        }
        .confirmationDialog("Close without saving?", isPresented: $closeAsk, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { onClose() }
            Button("Keep editing", role: .cancel) {}
        }
    }

    private func flash(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { withAnimation { if toast == s { toast = nil } } }
    }

    private func save() {
        if let u = url {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            do {
                try Data(text.utf8).write(to: u, options: .atomic)
                dirty = false
                flash("Saved")
            } catch {
                url = nil
                fileName = name
                askName = true
                flash("Can't write there, save a copy")
            }
        } else {
            fileName = name
            askName = true
        }
    }

    private func saveNew(_ raw: String) {
        var n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { n = session.mode.defaultName }
        let want = (session.mode.defaultName as NSString).pathExtension
        if DocCore.ext(n).isEmpty { n += "." + want }
        let dest = DocCore.uniqueURL(n, in: DocCore.folder)
        do {
            if DocCore.ext(dest.lastPathComponent) == "docx" {
                try DocWriters.docx(from: text).write(to: dest, options: .atomic)
            } else {
                try Data(text.utf8).write(to: dest, options: .atomic)
            }
            url = dest
            name = dest.lastPathComponent
            dirty = false
            onSaved(dest, dest.lastPathComponent)
            flash("Saved \(dest.lastPathComponent)")
        } catch {
            flash("Couldn't save: \(error.localizedDescription)")
        }
    }

    private func savePdf() {
        let fmt = UISimpleTextPrintFormatter(text: text)
        fmt.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let r = UIPrintPageRenderer()
        r.addPrintFormatter(fmt, startingAtPageAt: 0)
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        r.setValue(NSValue(cgRect: page), forKey: "paperRect")
        r.setValue(NSValue(cgRect: page.insetBy(dx: 36, dy: 36)), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, nil)
        for i in 0..<max(r.numberOfPages, 1) {
            UIGraphicsBeginPDFPage()
            r.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        let base = (name as NSString).deletingPathExtension
        let dest = DocCore.uniqueURL(base + ".pdf", in: DocCore.folder)
        do {
            try (data as Data).write(to: dest, options: .atomic)
            onSaved(dest, dest.lastPathComponent)
            flash("Saved \(dest.lastPathComponent)")
        } catch {
            flash("Couldn't save the PDF")
        }
    }
}

// MARK: - document scanner

struct DocScanner: UIViewControllerRepresentable {
    let onDone: ([UIImage]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone, onCancel) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let v = VNDocumentCameraViewController()
        v.delegate = context.coordinator
        return v
    }

    func updateUIViewController(_ v: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: ([UIImage]) -> Void
        let cancel: () -> Void
        init(_ d: @escaping ([UIImage]) -> Void, _ c: @escaping () -> Void) { done = d; cancel = c }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            var imgs: [UIImage] = []
            for i in 0..<scan.pageCount { imgs.append(scan.imageOfPage(at: i)) }
            done(imgs)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { cancel() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { cancel() }
    }
}
