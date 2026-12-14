import SwiftUI
import UIKit
import AVFoundation
import ImageIO
import Compression
import UniformTypeIdentifiers

// The Files manager's non-UI parts (port of Fs.kt, FsRules.kt, ZipSafe.kt, Thumbs): paths, folders you add, file operations, zip, scans.
//
// iPadOS gives an app its own folder (On My iPad > probably useless) and nothing else, unless you pick a folder
// with the system picker. Folders you add that way ("locations") are remembered with security-scoped bookmarks,
// so you can browse anything the Files app can show: iCloud Drive, USB drives, SD cards, other apps' folders,
// network shares. Paths are plain absolute paths, like the Android version.

enum FC {
    static let bg = Color.black
    static let card = Color(red: 0x0A / 255, green: 0x10 / 255, blue: 0x1F / 255)
    static let stroke = Color(red: 0x16 / 255, green: 0x29 / 255, blue: 0x4D / 255)
    static let blue = Color(red: 0x4D / 255, green: 0xA3 / 255, blue: 0xFF / 255)
    static let sub = Color(red: 0x8F / 255, green: 0xA3 / 255, blue: 0xC4 / 255)
    static let amber = Color(red: 1, green: 0xB7 / 255, blue: 0x4D / 255)
    static let folder = Color(red: 0xB5 / 255, green: 0x45 / 255, blue: 0x3F / 255)
    static let red = Color(red: 1, green: 0x52 / 255, blue: 0x52 / 255)
    static let green = Color(red: 0x34 / 255, green: 0xD3 / 255, blue: 0x99 / 255)
}

struct FsItem: Identifiable, Hashable {
    var path: String
    var name: String
    var isDir: Bool
    /// -1 for folders / unknown
    var size: Int64
    /// seconds since 1970, 0 = unknown
    var modified: Double
    var id: String { path }
}

enum FsCat: String, CaseIterable {
    case images = "Images", videos = "Videos", docs = "Docs", music = "Music", apps = "Apps", downloads = "Downloads", archives = "Archives"
    var label: String { rawValue }
}

func fsSize(_ b: Int64) -> String {
    if b < 0 { return "" }
    let u = ["B", "KB", "MB", "GB", "TB"]
    var v = Double(b), i = 0
    while v >= 1000, i < u.count - 1 { v /= 1000; i += 1 }
    if i == 0 { return "\(b) B" }
    var t = String(format: "%.2f", v)
    while t.hasSuffix("0") { t.removeLast() }
    if t.hasSuffix(".") { t.removeLast() }
    return t + u[i]
}

private let fsDateFmt: DateFormatter = {
    let f = DateFormatter(); f.dateFormat = "MM/dd/yy h:mm a"; return f
}()
func fsDate(_ t: Double) -> String { t <= 0 ? "" : fsDateFmt.string(from: Date(timeIntervalSince1970: t)) }

/// Short "how long ago": now, 5m, 3h, 2d, 4w, 6mo, 1y.
func fsAgo(_ t: Double) -> String {
    let s = Int(Date().timeIntervalSince1970 - t)
    switch s {
    case ..<60: return "now"
    case ..<3600: return "\(s / 60)m"
    case ..<86400: return "\(s / 3600)h"
    case ..<(86400 * 7): return "\(s / 86400)d"
    case ..<(86400 * 30): return "\(s / (86400 * 7))w"
    case ..<(86400 * 365): return "\(s / (86400 * 30))mo"
    default: return "\(s / (86400 * 365))y"
    }
}

// MARK: - rules (FsRules.kt)

enum FsRules {
    /// 0 other, 1 image, 2 video, 3 audio, 4 app, 5 archive, 6 document
    static func kind(_ name: String) -> Int {
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "webp", "bmp", "heic", "heif", "avif", "tiff", "tif": return 1
        case "mp4", "mkv", "webm", "avi", "mov", "3gp", "m4v", "ts": return 2
        case "mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "wma", "aiff", "caf": return 3
        case "ipa", "dmg", "pkg", "deb", "apk", "apks", "xapk": return 4
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "obb": return 5
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv", "rtf", "odt", "epub", "md", "json", "xml", "log", "pages", "numbers", "key": return 6
        default: return 0
        }
    }

    /// "dir/name", or "dir/stem (1).ext", "(2)" ... when that is already taken.
    static func uniquePath(_ dir: String, _ name: String, exists: (String) -> Bool) -> String {
        let base = dir == "/" ? "" : dir
        var t = "\(base)/\(name)"
        if !exists(t) { return t }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var n = 1
        while exists(t) { t = "\(base)/\(stem) (\(n))\(ext.isEmpty ? "" : "." + ext)"; n += 1 }
        return t
    }

    /// Folders first, then by sortKey (1 date, 2 size, 3 type, else name); hidden (dot) files only when asked.
    static func sorted(_ src: [FsItem], key: Int, asc: Bool, hidden: Bool) -> [FsItem] {
        let vis = hidden ? src : src.filter { !$0.name.hasPrefix(".") }
        func less(_ a: FsItem, _ b: FsItem) -> Bool {
            let r: Bool
            switch key {
            case 1: r = a.modified < b.modified
            case 2: r = a.size < b.size
            case 3:
                let ea = (a.name as NSString).pathExtension.lowercased(), eb = (b.name as NSString).pathExtension.lowercased()
                r = ea == eb ? a.name.lowercased() < b.name.lowercased() : ea < eb
            default: r = a.name.lowercased() < b.name.lowercased()
            }
            return r
        }
        return vis.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir }
            return asc ? less(a, b) : less(b, a)
        }
    }
}

// MARK: - locations (the places you can browse)

struct FsLocation: Identifiable, Hashable {
    var id: String
    var name: String
    var path: String
    var removable: Bool
}

@MainActor
enum FsAccess {
    private static let key = "fs_locations"
    private static var opened = Set<String>()
    private(set) static var added: [FsLocation] = []

    /// This app's own folder: On My iPad > probably useless.
    nonisolated static var docs: String { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path }

    static var all: [FsLocation] {
        [FsLocation(id: "docs", name: "On My iPad", path: docs, removable: false)] + added
    }

    /// Resolves the saved bookmarks and keeps them open for as long as the app runs.
    static func startAll() {
        guard added.isEmpty else { return }
        let arr = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        var out: [FsLocation] = []
        for d in arr {
            guard let id = d["id"] as? String, let name = d["name"] as? String, let bm = d["bm"] as? Data else { continue }
            var stale = false
            guard let u = try? URL(resolvingBookmarkData: bm, bookmarkDataIsStale: &stale) else { continue }
            if u.startAccessingSecurityScopedResource() { opened.insert(u.path) }
            out.append(FsLocation(id: id, name: name, path: u.path, removable: true))
            if stale, let nb = try? u.bookmarkData() { save(replacing: id, bookmark: nb) }
        }
        added = out
    }

    private static func save(replacing id: String, bookmark: Data) {
        var arr = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        if let i = arr.firstIndex(where: { ($0["id"] as? String) == id }) { arr[i]["bm"] = bookmark }
        UserDefaults.standard.set(arr, forKey: key)
    }

    @discardableResult
    static func add(_ url: URL) -> FsLocation? {
        startAll()
        if url.startAccessingSecurityScopedResource() { opened.insert(url.path) }
        if let ex = all.first(where: { $0.path == url.path || FileIdentity.same(URL(fileURLWithPath: $0.path), url) }) { return ex }
        guard let bm = try? url.bookmarkData() else { return nil }
        let loc = FsLocation(id: UUID().uuidString, name: PickedName.of(url), path: url.path, removable: true)
        var arr = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        arr.append(["id": loc.id, "name": loc.name, "bm": bm])
        UserDefaults.standard.set(arr, forKey: key)
        added.append(loc)
        return loc
    }

    static func rename(_ id: String, to name: String) {
        guard let i = added.firstIndex(where: { $0.id == id }) else { return }
        added[i].name = name
        var arr = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        if let j = arr.firstIndex(where: { ($0["id"] as? String) == id }) { arr[j]["name"] = name }
        UserDefaults.standard.set(arr, forKey: key)
    }

    static func remove(_ id: String) {
        guard let l = added.first(where: { $0.id == id }) else { return }
        URL(fileURLWithPath: l.path).stopAccessingSecurityScopedResource()
        opened.remove(l.path)
        added.removeAll { $0.id == id }
        var arr = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        arr.removeAll { ($0["id"] as? String) == id }
        UserDefaults.standard.set(arr, forKey: key)
    }

    static func location(of path: String) -> FsLocation? {
        all.filter { path == $0.path || path.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
    }
}

// MARK: - file system (Fs.kt)

enum Fs {
    struct Listing { var items: [FsItem]; var error: String? }
    static let undoPrefix = ".undo~"

    static func item(_ u: URL) -> FsItem {
        let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let dir = v?.isDirectory ?? false
        return FsItem(path: u.path, name: u.lastPathComponent, isDir: dir, size: dir ? -1 : Int64(v?.fileSize ?? 0),
                      modified: v?.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    static func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: p) }
    static func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
    static func parent(_ p: String) -> String? {
        if p == "/" { return nil }
        return (p as NSString).deletingLastPathComponent
    }

    static func list(_ path: String) -> Listing {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: [])
            return Listing(items: urls.filter { !$0.lastPathComponent.hasPrefix(undoPrefix) }.map(item), error: nil)
        } catch {
            return Listing(items: [], error: "iPadOS does not let this app open this folder. Add it again from Locations, or pick a folder with the Files picker.")
        }
    }

    static func unique(_ dir: String, _ name: String) -> String { FsRules.uniquePath(dir, name, exists: exists) }

    // coordinated writes, so iCloud Drive and other file providers stay in step
    private static func coordinate(_ src: URL, _ opts: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) -> Bool {
        var cerr: NSError?
        var ok = true
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: src, options: opts, error: &cerr) { u in
            do { try body(u) } catch { ok = false }
        }
        return cerr == nil && ok
    }

    @discardableResult static func mkdir(_ p: String) -> Bool {
        (try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: false)) != nil
    }

    @discardableResult static func rename(_ p: String, _ name: String) -> Bool {
        let dst = (parent(p) ?? "/") + "/" + name
        if exists(dst) { return false }
        return move(url: URL(fileURLWithPath: p), to: URL(fileURLWithPath: dst))
    }

    static func move(url src: URL, to dst: URL) -> Bool {
        var cerr: NSError?
        var ok = true
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: src, options: .forMoving, writingItemAt: dst, options: .forReplacing, error: &cerr) { a, b in
            do { try FileManager.default.moveItem(at: a, to: b) } catch { ok = false }
        }
        return cerr == nil && ok
    }

    /// Moves into [dir] (a free name is picked); true when it ended up there.
    @discardableResult static func move(_ p: String, _ dir: String) -> Bool {
        if parent(p) == dir { return true }
        if isDir(p), dir == p || dir.hasPrefix(p + "/") { return false }       // a folder into itself
        let dst = unique(dir, (p as NSString).lastPathComponent)
        return move(url: URL(fileURLWithPath: p), to: URL(fileURLWithPath: dst))
    }

    @discardableResult static func copy(_ p: String, _ dir: String) -> Bool {
        if isDir(p), dir == p || dir.hasPrefix(p + "/") { return false }
        let dst = unique(dir, (p as NSString).lastPathComponent)
        return (try? FileManager.default.copyItem(atPath: p, toPath: dst)) != nil
    }

    @discardableResult static func delete(_ p: String) -> Bool {
        coordinate(URL(fileURLWithPath: p), .forDeleting) { try FileManager.default.removeItem(at: $0) }
    }

    static func sizeOf(_ f: FsItem) -> Int64 {
        if !f.isDir { return max(f.size, 0) }
        var t: Int64 = 0
        if let e = FileManager.default.enumerator(at: URL(fileURLWithPath: f.path), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let u as URL in e {
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if v?.isRegularFile == true { t += Int64(v?.fileSize ?? 0) }
            }
        }
        return t
    }

    // item counts of folders, cached
    private static let countLock = NSLock()
    private static var counts: [String: Int] = [:]
    static func peekCount(_ p: String) -> Int? { countLock.lock(); defer { countLock.unlock() }; return counts[p] }
    static func count(_ p: String) -> Int {
        let n = ((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []).filter { !$0.hasPrefix(undoPrefix) }.count
        countLock.lock(); counts[p] = n; countLock.unlock()
        return n
    }
    static func clearCounts() { countLock.lock(); counts.removeAll(); countLock.unlock() }

    static func mime(_ name: String) -> String {
        UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// Free and total space of the device's storage.
    static func space() -> (used: Int64, total: Int64) {
        let u = URL(fileURLWithPath: FsAccess.docs)
        let v = try? u.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let total = Int64(v?.volumeTotalCapacity ?? 0)
        let free = v?.volumeAvailableCapacityForImportantUsage ?? 0
        return (max(total - free, 0), total)
    }
}

// MARK: - undo for deletes (UndoTrash): items are renamed to a hidden sibling, so it is instant and works for any size

enum UndoTrash {
    struct Item { var orig: String; var hidden: String }
    private static let key = "fs_undo_staged"

    private static func remember(_ s: Set<String>) { UserDefaults.standard.set(Array(s), forKey: key) }
    private static func staged() -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }

    static func stash(_ paths: [String]) -> [Item] {
        var out: [Item] = [], all = staged()
        for p in paths {
            let dir = Fs.parent(p) ?? "/"
            let hid = dir + "/" + Fs.undoPrefix + String(UUID().uuidString.prefix(8)) + "~" + (p as NSString).lastPathComponent
            if Fs.move(url: URL(fileURLWithPath: p), to: URL(fileURLWithPath: hid)) { out.append(Item(orig: p, hidden: hid)); all.insert(hid) }
        }
        remember(all)
        return out
    }

    @discardableResult static func restore(_ items: [Item]) -> Int {
        var n = 0, all = staged()
        for it in items {
            let dst = Fs.exists(it.orig) ? Fs.unique(Fs.parent(it.orig) ?? "/", (it.orig as NSString).lastPathComponent) : it.orig
            if Fs.move(url: URL(fileURLWithPath: it.hidden), to: URL(fileURLWithPath: dst)) { n += 1; all.remove(it.hidden) }
        }
        remember(all)
        return n
    }

    static func commit(_ items: [Item]) {
        var all = staged()
        for it in items { _ = Fs.delete(it.hidden); all.remove(it.hidden) }
        remember(all)
    }

    /// Anything left over because the app was closed during the undo window.
    static func purgeLeftovers() {
        let all = staged()
        for p in all where Fs.exists(p) { _ = Fs.delete(p) }
        remember([])
    }
}

// MARK: - zip (ZipSafe.kt): a small reader and writer on top of Apple's raw-deflate Compression API

enum FsZip {
    struct Limit: Error { let msg: String }
    static let maxEntries = 200_000
    static let maxBytes: Int64 = 20 << 30

private struct Entry {
    var name: String
    var crc: UInt32
    var csize: UInt32
    var usize: UInt32
    var method: Int
    var offset: UInt32
    var dir: Bool
    var time: UInt16
    var date: UInt16
}

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    private static func crc(_ crc: UInt32, _ d: Data) -> UInt32 {
        var c = ~crc
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for b in p { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return ~c
    }

    private static func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
    private static func join(_ p: [Data]) -> Data { p.reduce(into: Data()) { $0.append($1) } }
    private static func le32(_ v: UInt32) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }

    // ---- streaming deflate / inflate with compression_stream. `input` returns the next chunk, empty = end of input.
    private static func transform(_ op: compression_stream_operation, input: () -> Data, output: (Data) throws -> Void) throws {
        let bufSize = 64 * 1024
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
        defer { dst.deallocate() }
        let sp = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { sp.deallocate() }
        sp.initialize(to: compression_stream(dst_ptr: dst, dst_size: 0, src_ptr: UnsafePointer(dst), src_size: 0, state: nil))
        guard compression_stream_init(sp, op, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw Limit(msg: "compression unavailable") }
        defer { compression_stream_destroy(sp) }
        var finished = false
        var eof = false
        while !finished {
            let chunk = eof ? Data() : input()
            if chunk.isEmpty { eof = true }
            let flag: Int32 = eof ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws -> Void in
                sp.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(dst)
                sp.pointee.src_size = chunk.count
                while true {
                    sp.pointee.dst_ptr = dst
                    sp.pointee.dst_size = bufSize
                    let st = compression_stream_process(sp, flag)
                    guard st == COMPRESSION_STATUS_OK || st == COMPRESSION_STATUS_END else { throw Limit(msg: "bad compressed data") }
                    let n = bufSize - sp.pointee.dst_size
                    if n > 0 { try output(Data(bytes: dst, count: n)) }
                    if st == COMPRESSION_STATUS_END { finished = true; return }
                    if sp.pointee.src_size == 0 && sp.pointee.dst_size > 0 {
                        if eof { throw Limit(msg: "bad compressed data") }   // finalizing made no progress: truncated input
                        return
                    }
                }
            }
        }
    }

    // ---- writer
   private static func dos(_ d: Date) -> (UInt16, UInt16) {
    let c = Calendar.current.dateComponents(
        [.year, .month, .day, .hour, .minute, .second],
        from: d
    )

    let year = max((c.year ?? 1980) - 1980, 0)
    let month = c.month ?? 1
    let day = c.day ?? 1

    let hour = c.hour ?? 0
    let minute = c.minute ?? 0
    let second = c.second ?? 0

    let dateBits = (year << 9) | (month << 5) | day
    let timeBits = (hour << 11) | (minute << 5) | (second / 2)

    let date = UInt16(dateBits)
    let time = UInt16(timeBits)

    return (time, date)
}

    /// Zips [paths] into dir/name (a free name is chosen). Returns the new path, or nil on failure. Files over 4 GB are not supported.
    static func zip(_ paths: [String], into dir: String, name: String) -> String? {
        let out = Fs.unique(dir, name)
        guard FileManager.default.createFile(atPath: out, contents: nil), let fh = FileHandle(forWritingAtPath: out) else { return nil }
        defer { try? fh.close() }
        var entries: [Entry] = []
        var pos: UInt64 = 0
        func write(_ d: Data) { fh.write(d); pos += UInt64(d.count) }
        var failed = false

        func add(_ file: String, as rel: String) {
            if failed { return }
            var isD: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file, isDirectory: &isD) else { return }
            let mod = (try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date) ?? Date()
            let (t, dt) = dos(mod)
            if isD.boolValue {
                let nm = rel + "/"
                let off = UInt32(truncatingIfNeeded: pos)
                let nameData = Data(nm.utf8)
                write(join([le32(0x04034b50), le16(20), le16(0x0800), le16(0), le16(Int(t)), le16(Int(dt)), le32(0), le32(0), le32(0), le16(nameData.count), le16(0), nameData]))
                entries.append(Entry(name: nm, crc: 0, csize: 0, usize: 0, method: 0, offset: off, dir: true, time: t, date: dt))
                let kids = (try? FileManager.default.contentsOfDirectory(atPath: file)) ?? []
                for k in kids where !k.hasPrefix(Fs.undoPrefix) { add(file + "/" + k, as: rel + "/" + k) }
                return
            }
            guard let src = FileHandle(forReadingAtPath: file) else { return }
            defer { try? src.close() }
            let off = UInt32(truncatingIfNeeded: pos)
            let nameData = Data(rel.utf8)
            // flag bit 3: sizes and crc follow the data, so the file can be streamed
            write(join([le32(0x04034b50), le16(20), le16(0x0808), le16(8), le16(Int(t)), le16(Int(dt)), le32(0), le32(0), le32(0), le16(nameData.count), le16(0), nameData]))
            var c: UInt32 = 0
            var usize: UInt64 = 0, csize: UInt64 = 0
            do {
                try transform(COMPRESSION_STREAM_ENCODE, input: {
                    let d = src.readChunk(ofLength: 256 * 1024)
                    if !d.isEmpty { c = crc(c, d); usize += UInt64(d.count) }
                    return d
                }, output: { d in write(d); csize += UInt64(d.count) })
            } catch { failed = true; return }
            if usize > 0xFFFF_FFFF || csize > 0xFFFF_FFFF { failed = true; return }
            write(join([le32(0x08074b50), le32(c), le32(UInt32(csize)), le32(UInt32(usize))]))
            entries.append(Entry(name: rel, crc: c, csize: UInt32(csize), usize: UInt32(usize), method: 8, offset: off, dir: false, time: t, date: dt))
        }

        // Several roots with the same name get numbered, so nothing overwrites anything
        var used = Set<String>()
        for p in paths {
            var n = (p as NSString).lastPathComponent, i = 1
            while used.contains(n) { n = "\(n) (\(i))"; i += 1 }
            used.insert(n)
            add(p, as: n)
        }
        if failed || entries.isEmpty || entries.count > 0xFFFF { try? FileManager.default.removeItem(atPath: out); return nil }
        let cdStart = UInt32(truncatingIfNeeded: pos)
        for e in entries {
            let nd = Data(e.name.utf8)
            let flags: Int = e.dir ? 0x0800 : 0x0808
            let ext: UInt32 = e.dir ? 0x10 : 0
            write(join([le32(0x02014b50), le16(20), le16(20), le16(flags), le16(e.method), le16(Int(e.time)), le16(Int(e.date)),
                        le32(e.crc), le32(e.csize), le32(e.usize), le16(nd.count), le16(0), le16(0), le16(0), le16(0),
                        le32(ext), le32(e.offset), nd]))
        }
        let cdSize = UInt32(truncatingIfNeeded: pos) &- cdStart
        write(join([le32(0x06054b50), le16(0), le16(0), le16(entries.count), le16(entries.count), le32(cdSize), le32(cdStart), le16(0)]))
        return out
    }

    // ---- reader (with the ZipSafe limits: zip-slip entries skipped, entry and size caps)
    static func unzip(_ zipPath: String, into outDir: String) throws -> Int {
        guard let fh = FileHandle(forReadingAtPath: zipPath) else { throw Limit(msg: "cannot open") }
        defer { try? fh.close() }
        let size = try fh.seekToEnd()
        guard size >= 22 else { throw Limit(msg: "not a zip file") }
        // find the end-of-central-directory record in the last 64 KB
        let tail = min(size, 66_000)
        try fh.seek(toOffset: size - tail)
        let t = fh.readChunk(ofLength: Int(tail))
        var eocd = -1
        var i = t.count - 22
        while i >= 0 {
            if t[t.startIndex + i] == 0x50, t[t.startIndex + i + 1] == 0x4b, t[t.startIndex + i + 2] == 5, t[t.startIndex + i + 3] == 6 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw Limit(msg: "not a zip file") }
        func u16(_ d: Data, _ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
        func u32(_ d: Data, _ o: Int) -> UInt64 { UInt64(u16(d, o)) | UInt64(u16(d, o + 2)) << 16 }
        let n = u16(t, eocd + 10)
        let cdOff = u32(t, eocd + 16)
        if n > maxEntries { throw Limit(msg: "more than \(maxEntries) entries") }
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let root = (outDir as NSString).standardizingPath + "/"
        try fh.seek(toOffset: cdOff)
        var total: Int64 = 0, files = 0
        for _ in 0..<n {
            let h = fh.readChunk(ofLength: 46)
            guard h.count == 46, u32(h, 0) == 0x02014b50 else { throw Limit(msg: "damaged zip") }
            let method = u16(h, 10)
            let csize = u32(h, 20)
            let nl = u16(h, 28), el = u16(h, 30), cl = u16(h, 32)
            let lho = u32(h, 42)
            let nameBytes = fh.readChunk(ofLength: nl)
            _ = fh.readChunk(ofLength: el + cl)
            let cdPos = try fh.offset()
            let name = String(data: nameBytes, encoding: .utf8) ?? String(decoding: nameBytes, as: UTF8.self)
            let target = ((root + name) as NSString).standardizingPath
            let isDir = name.hasSuffix("/")
            if (target + (isDir ? "/" : "")).hasPrefix(root) || target + "/" == root {
                if isDir { try? FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true) }
                else {
                    try? FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fh.seek(toOffset: lho)
                    let lh = fh.readChunk(ofLength: 30)
                    guard lh.count == 30, u32(lh, 0) == 0x04034b50 else { throw Limit(msg: "damaged zip") }
                    let dataStart = lho + 30 + UInt64(u16(lh, 26)) + UInt64(u16(lh, 28))
                    try fh.seek(toOffset: dataStart)
                    FileManager.default.createFile(atPath: target, contents: nil)
                    guard let out = FileHandle(forWritingAtPath: target) else { throw Limit(msg: "cannot write") }
                    defer { try? out.close() }
                    var left = Int64(csize)
                    func put(_ d: Data) throws {
                        total += Int64(d.count)
                        if total > maxBytes { throw Limit(msg: "expands to more than \(maxBytes) bytes") }
                        out.write(d)
                    }
                    if method == 0 {
                        while left > 0 { let d = fh.readChunk(ofLength: Int(min(left, 256 * 1024))); if d.isEmpty { break }; left -= Int64(d.count); try put(d) }
                    } else if method == 8 {
                        try transform(COMPRESSION_STREAM_DECODE, input: {
                            if left <= 0 { return Data() }
                            let d = fh.readChunk(ofLength: Int(min(left, 256 * 1024)))
                            left -= Int64(d.count)
                            return d
                        }, output: { try put($0) })
                    } else { throw Limit(msg: "unsupported compression") }
                    files += 1
                }
            }
            try fh.seek(toOffset: cdPos)
        }
        if n == 0 { throw Limit(msg: "no entries, not a zip file?") }
        return files
    }
}

private extension FileHandle {
    func readChunk(ofLength n: Int) -> Data { (try? read(upToCount: n)) ?? Data() }
}

// MARK: - scans (Recent, categories, big files) over every place you can browse

enum FsScan {
    /// Newest files first. [limit] items, optionally only a category.
    static func recent(roots: [String], cat: FsCat?, limit: Int) -> [FsItem] {
        var out: [FsItem] = []
        walk(roots, cap: 60_000) { u, v in
            let n = u.lastPathComponent
            if n.hasPrefix(".") { return }
            let it = FsItem(path: u.path, name: n, isDir: false, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate?.timeIntervalSince1970 ?? 0)
            if let c = cat, !matches(it, c, roots: roots) { return }
            out.append(it)
        }
        out.sort { $0.modified > $1.modified }
        return Array(out.prefix(limit))
    }

    static func big(roots: [String], min: Int64 = 50_000_000, limit: Int = 100) -> [FsItem] {
        var out: [FsItem] = []
        walk(roots, cap: 200_000) { u, v in
            let s = Int64(v.fileSize ?? 0)
            if s >= min { out.append(FsItem(path: u.path, name: u.lastPathComponent, isDir: false, size: s, modified: v.contentModificationDate?.timeIntervalSince1970 ?? 0)) }
        }
        out.sort { $0.size > $1.size }
        return Array(out.prefix(limit))
    }

    static func find(in root: String, query: String, hidden: Bool, limit: Int = 300) -> [FsItem] {
        var out: [FsItem] = []
        let q = query.lowercased()
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                                                     options: hidden ? [] : [.skipsHiddenFiles]) else { return [] }
        for case let u as URL in e {
            if Task.isCancelled { break }
            if u.lastPathComponent.lowercased().contains(q), !u.lastPathComponent.hasPrefix(Fs.undoPrefix) {
                out.append(Fs.item(u)); if out.count >= limit { break }
            }
        }
        return out
    }

    private static func matches(_ f: FsItem, _ c: FsCat, roots: [String]) -> Bool {
        let k = FsRules.kind(f.name)
        switch c {
        case .images: return k == 1
        case .videos: return k == 2
        case .docs: return k == 6
        case .music: return k == 3
        case .apps: return k == 4
        case .archives: return k == 5
        case .downloads:
            let p = f.path.lowercased()
            return p.contains("/download") || p.hasPrefix(TPrefs.savePathOrDefault().lowercased() + "/")
        }
    }

    private static func walk(_ roots: [String], cap: Int, _ body: (URL, URLResourceValues) -> Void) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var seen = 0
        for r in roots {
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: r), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in e {
                if Task.isCancelled { return }
                seen += 1
                if seen > cap { return }
                if let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true { body(u, v) }
            }
        }
    }
}

// MARK: - thumbnails (Thumbs): images by ImageIO, videos by AVAssetImageGenerator, a small cache and 4 at a time

actor FsThumbGate {
    static let shared = FsThumbGate()
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func enter() async {
        if running < 4 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func leave() {
        if !waiters.isEmpty { waiters.removeFirst().resume() } else { running -= 1 }
    }
}

enum FsThumbs {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.totalCostLimit = 64 * 1024 * 1024; return c
    }()
    static func peek(_ path: String, _ px: Int) -> UIImage? { cache.object(forKey: "\(path)@\(px)" as NSString) }
    static func clear() { cache.removeAllObjects() }

    static func load(_ path: String, kind: Int, px: Int) async -> UIImage? {
        let key = "\(path)@\(px)" as NSString
        if let c = cache.object(forKey: key) { return c }
        await FsThumbGate.shared.enter()
        let img: UIImage? = await Task.detached(priority: .utility) { () -> UIImage? in
            let u = URL(fileURLWithPath: path)
            if kind == 1 { return decode(u, px) }
            if kind == 2 {
                if MKVProbe.handles(u) {
                    if let img = MKVProbe.thumbnail(url: u, maxWidth: CGFloat(px)) { return img }
                    return nil
                }
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: u))
                g.appliesPreferredTrackTransform = true
                g.maximumSize = CGSize(width: px, height: px)
                let first = try? g.copyCGImage(at: CMTime(seconds: 1, preferredTimescale: 600), actualTime: nil)
                let second = first == nil ? (try? g.copyCGImage(at: .zero, actualTime: nil)) : nil
                if let cg = first ?? second { return UIImage(cgImage: cg) }
            }
            return nil
        }.value
        await FsThumbGate.shared.leave()
        if let img { cache.setObject(img, forKey: key, cost: Int(img.size.width * img.size.height * 4)) }
        return img
    }

    static func decode(_ u: URL, _ px: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: px, kCGImageSourceShouldCacheImmediately: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}
