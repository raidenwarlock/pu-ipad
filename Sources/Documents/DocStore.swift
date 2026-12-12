import SwiftUI
import PDFKit
import UIKit
import CoreImage

// MARK: - kinds

enum DocKind { case text, docx, sheet, slides, pdf, legacy, image }

enum DocCat: String, CaseIterable {
    case all = "ALL", pdf = "PDF", word = "WORD", excel = "EXCEL", ppt = "PPT", txt = "TXT", other = "OTHER"

    var color: UInt32 {
        switch self {
        case .all: return 0x2F80FF
        case .pdf: return 0xD93B3B
        case .word: return 0x2B6CD9
        case .excel: return 0x1E9E5A
        case .ppt: return 0xD9692B
        case .txt: return 0x7A6A9E
        case .other: return 0x4A5A78
        }
    }
}

enum DocCore {
    static func ext(_ name: String) -> String {
        guard let dot = name.lastIndex(of: ".") else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    static func kind(_ e: String) -> DocKind {
        switch e {
        case "docx", "docm", "dotx", "dotm": return .docx
        case "xlsx", "xlsm", "xltx", "xltm", "xlam", "csv", "tsv": return .sheet
        case "pptx", "pptm", "ppsx", "ppsm", "potx", "potm": return .slides
        case "pdf": return .pdf
        case "jpg", "jpeg", "png", "bmp", "gif", "webp", "tif", "tiff", "heic": return .image
        case "doc", "dot", "xls", "xlt", "xla", "ppt", "pot", "pps", "one", "onetoc2",
             "wps", "wpt", "et", "ett", "dps", "dpt", "rtf", "htm", "html", "mht", "mhtml", "dbf", "prn", "dif": return .legacy
        default: return .text
        }
    }

    static func cat(of name: String) -> DocCat {
        switch ext(name) {
        case "pdf": return .pdf
        case "docx", "docm", "dotx", "dotm", "doc", "dot", "wps", "wpt", "rtf": return .word
        case "xlsx", "xlsm", "xltx", "xltm", "xlam", "xls", "xlt", "xla", "et", "ett", "csv", "tsv": return .excel
        case "pptx", "pptm", "ppsx", "ppsm", "potx", "potm", "ppt", "pps", "pot", "dps", "dpt": return .ppt
        default: return kind(ext(name)) == .text ? .txt : .other
        }
    }

    /// Folder the app keeps new and converted files in (shown in the Files app as "probably useless").
    static var folder: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func uniqueURL(_ name: String, in dir: URL) -> URL {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(name)
        if !fm.fileExists(atPath: url.path) { return url }
        let base = (name as NSString).deletingPathExtension
        let e = (name as NSString).pathExtension
        var i = 2
        while true {
            let n = e.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(e)"
            url = dir.appendingPathComponent(n)
            if !fm.fileExists(atPath: url.path) { return url }
            i += 1
        }
    }

    static let supportedText = """
    Text and code: any text file, shown and edited as plain text. Save as PDF.

    Word: .docx .docm .dotx .dotm .doc .dot .wps .wpt .rtf .htm .html .mht .mhtml

    Excel: .xlsx .xlsm .xltx .xltm .xlam .xls .xlt .xla .et .ett .csv .tsv .dbf .prn .dif

    PowerPoint: .pptx .pptm .ppsx .ppsm .potx .potm .ppt .pps .pot .dps .dpt

    PDF: .pdf (read, merge, save as PDF)

    Pictures: .jpg .png .bmp .gif .webp .tif .heic

    On iPad, Word, Excel, PowerPoint, PDF and picture files open in the iPadOS viewer; text files can be edited and saved.
    """
}

// MARK: - recents

struct DocRecent: Codable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let time: Double
    let bookmark: Data
}

final class DocRecents: ObservableObject {
    @Published private(set) var items: [DocRecent] = []
    private let store = UserDefaults.standard
    private let k = "documents.recent"
    private let maxCount = 30

    init() { reload() }

    func reload() {
        if let d = store.data(forKey: k), let a = try? JSONDecoder().decode([DocRecent].self, from: d) { items = a } else { items = [] }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(Array(items.prefix(maxCount))) { store.set(d, forKey: k) }
    }

    func add(_ url: URL, name: String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let bm = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        let key = url.standardizedFileURL.path
        var rest = items
        rest.removeAll { $0.key == key }
        items = [DocRecent(key: key, name: name, time: Date().timeIntervalSince1970, bookmark: bm)] + rest
        save()
    }

    func remove(_ r: DocRecent) { items.removeAll { $0.id == r.id }; save() }
    func clear() { items = []; save() }

    func resolve(_ r: DocRecent) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: r.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

// MARK: - mini zip writer (stored, no compression): enough to make a valid .docx

struct MiniZip {
    private var out = Data()
    private var central = Data()
    private var count = 0

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private static func crc(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in d { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }

    private func le16(_ v: Int) -> Data { Data([UInt8(v & 255), UInt8((v >> 8) & 255)]) }
    private func le32(_ v: UInt32) -> Data {
        Data([UInt8(v & 255), UInt8((v >> 8) & 255), UInt8((v >> 16) & 255), UInt8((v >> 24) & 255)])
    }

    mutating func add(_ name: String, _ data: Data) {
        let crc = MiniZip.crc(data)
        let off = UInt32(out.count)
        let nm = Data(name.utf8)
        let size = UInt32(data.count)
        out.append(le32(0x04034b50)); out.append(le16(20)); out.append(le16(0)); out.append(le16(0))
        out.append(le16(0)); out.append(le16(0x21)); out.append(le32(crc)); out.append(le32(size)); out.append(le32(size))
        out.append(le16(nm.count)); out.append(le16(0)); out.append(nm); out.append(data)
        central.append(le32(0x02014b50)); central.append(le16(20)); central.append(le16(20)); central.append(le16(0))
        central.append(le16(0)); central.append(le16(0)); central.append(le16(0x21)); central.append(le32(crc))
        central.append(le32(size)); central.append(le32(size)); central.append(le16(nm.count)); central.append(le16(0))
        central.append(le16(0)); central.append(le16(0)); central.append(le16(0)); central.append(le32(0))
        central.append(le32(off)); central.append(nm)
        count += 1
    }

    mutating func finish() -> Data {
        let cdOff = UInt32(out.count)
        var d = out
        d.append(central)
        d.append(le32(0x06054b50)); d.append(le16(0)); d.append(le16(0)); d.append(le16(count)); d.append(le16(count))
        d.append(le32(UInt32(central.count))); d.append(le32(cdOff)); d.append(le16(0))
        return d
    }
}

enum DocWriters {
    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// A plain Word document with one paragraph per line.
    static func docx(from text: String) -> Data {
        var z = MiniZip()
        z.add("[Content_Types].xml", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
        """.utf8))
        z.add("_rels/.rels", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
        """.utf8))
        var body = ""
        for line in text.components(separatedBy: "\n") {
            body += "<w:p><w:r><w:t xml:space=\"preserve\">\(esc(line))</w:t></w:r></w:p>"
        }
        z.add("word/document.xml", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body)</w:body></w:document>
        """.utf8))
        return z.finish()
    }
}

// MARK: - PDF tools

enum PdfTools {
    static func merge(_ urls: [URL], to out: URL) throws {
        let doc = PDFDocument()
        for u in urls {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            guard let d = PDFDocument(url: u) else { throw NSError(domain: "pu", code: 1, userInfo: [NSLocalizedDescriptionKey: "Can't read \(u.lastPathComponent)"]) }
            for i in 0..<d.pageCount {
                if let p = d.page(at: i) { doc.insert(p, at: doc.pageCount) }
            }
        }
        if !doc.write(to: out) { throw NSError(domain: "pu", code: 2, userInfo: [NSLocalizedDescriptionKey: "Couldn't save the merged PDF"]) }
    }

    /// Scanned pages to a PDF; `clean` makes them high-contrast black and white like a photocopy.
    static func imagesToPdf(_ images: [UIImage], clean: Bool, to out: URL) throws {
        let ctx = CIContext()
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        let data = renderer.pdfData { r in
            for img in images {
                var use = img
                if clean, let ci = CIImage(image: img), let f = CIFilter(name: "CIColorControls") {
                    f.setValue(ci, forKey: kCIInputImageKey)
                    f.setValue(0, forKey: kCIInputSaturationKey)
                    f.setValue(2.4, forKey: kCIInputContrastKey)
                    f.setValue(0.12, forKey: kCIInputBrightnessKey)
                    if let o = f.outputImage, let cg = ctx.createCGImage(o, from: o.extent) {
                        use = UIImage(cgImage: cg, scale: img.scale, orientation: img.imageOrientation)
                    }
                }
                let size = use.size
                let page = CGRect(x: 0, y: 0, width: 595, height: 842)
                let k = min(page.width / size.width, page.height / size.height)
                let w = size.width * k, h = size.height * k
                r.beginPage()
                use.draw(in: CGRect(x: (page.width - w) / 2, y: (page.height - h) / 2, width: w, height: h))
            }
        }
        try data.write(to: out)
    }
}

// MARK: - compression

struct CompressOutcome {
    var line: String
    var before: Int
    var after: Int
}

enum Compressor {
    private static func fmt(_ b: Int) -> String { NetFmt.bytes(Double(b)) }

    /// Squeezes pictures and PDFs just enough to get under `target` bytes.
    static func run(_ src: URL, target: Int, into folder: URL) -> CompressOutcome {
        let name = src.lastPathComponent
        let e = DocCore.ext(name)
        guard let data = try? Data(contentsOf: src) else {
            return CompressOutcome(line: "\u{2715} \(name)\n    Can't read the file", before: 0, after: 0)
        }
        let before = data.count
        if before <= target {
            return CompressOutcome(line: "\u{2022} \(name)\n    Already smaller than \(fmt(target))", before: before, after: before)
        }
        let base = (name as NSString).deletingPathExtension
        if DocCore.kind(e) == .image {
            guard let img = UIImage(data: data) else { return CompressOutcome(line: "\u{2715} \(name)\n    Not a readable picture", before: before, after: before) }
            let (out, reached) = squeezeImage(img, target: target)
            let dest = DocCore.uniqueURL(base + " (compressed).jpg", in: folder)
            do { try out.write(to: dest) } catch { return CompressOutcome(line: "\u{2715} \(name)\n    \(error.localizedDescription)", before: before, after: before) }
            return result(dest.lastPathComponent, before, out.count, target, reached)
        }
        if e == "pdf" {
            guard let doc = PDFDocument(data: data) else { return CompressOutcome(line: "\u{2715} \(name)\n    Not a readable PDF", before: before, after: before) }
            let (out, reached) = squeezePdf(doc, target: target)
            let dest = DocCore.uniqueURL(base + " (compressed).pdf", in: folder)
            do { try out.write(to: dest) } catch { return CompressOutcome(line: "\u{2715} \(name)\n    \(error.localizedDescription)", before: before, after: before) }
            return result(dest.lastPathComponent, before, out.count, target, reached)
        }
        return CompressOutcome(line: "\u{2022} \(name)\n    Only pictures and PDFs can be compressed on iPad", before: before, after: before)
    }

    private static func result(_ outName: String, _ before: Int, _ after: Int, _ target: Int, _ reached: Bool) -> CompressOutcome {
        let pct = before > 0 ? 100 - after * 100 / before : 0
        let sizes = "\(fmt(before)) \u{2192} \(fmt(after))  (\u{2212}\(pct)%)"
        let line = reached ? "\u{2713} \(outName)\n    \(sizes)"
            : "\u{26A0} \(outName)\n    \(sizes)\n    Could not get under \(fmt(target)); this is the smallest it gets"
        return CompressOutcome(line: line, before: before, after: after)
    }

    private static func scaled(_ img: UIImage, _ k: CGFloat) -> UIImage {
        if k >= 0.999 { return img }
        let s = CGSize(width: max(img.size.width * k, 16), height: max(img.size.height * k, 16))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: s, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: s)) }
    }

    private static func squeezeImage(_ img: UIImage, target: Int) -> (Data, Bool) {
        var best = img.jpegData(compressionQuality: 0.3) ?? Data()
        var k: CGFloat = 1
        for _ in 0..<10 {
            let cur = scaled(img, k)
            for q in [0.9, 0.75, 0.6, 0.45, 0.3] as [CGFloat] {
                guard let d = cur.jpegData(compressionQuality: q) else { continue }
                best = d
                if d.count <= target { return (d, true) }
            }
            k *= 0.8
        }
        return (best, best.count <= target)
    }

    private static func squeezePdf(_ doc: PDFDocument, target: Int) -> (Data, Bool) {
        var best = Data()
        var scale: CGFloat = 1.6
        for _ in 0..<8 {
            for q in [0.7, 0.5, 0.35] as [CGFloat] {
                let data = render(doc, scale: scale, quality: q)
                best = data
                if data.count <= target { return (data, true) }
            }
            scale *= 0.75
        }
        return (best, best.count <= target)
    }

    private static func render(_ doc: PDFDocument, scale: CGFloat, quality: CGFloat) -> Data {
        let first = doc.page(at: 0)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: first)
        return renderer.pdfData { r in
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                let box = page.bounds(for: .mediaBox)
                let px = CGSize(width: box.width * scale, height: box.height * scale)
                let img = page.thumbnail(of: px, for: .mediaBox)
                let jpg = img.jpegData(compressionQuality: quality).flatMap { UIImage(data: $0) } ?? img
                r.beginPage(withBounds: CGRect(origin: .zero, size: box.size), pageInfo: [:])
                jpg.draw(in: CGRect(origin: .zero, size: box.size))
            }
        }
    }
}
