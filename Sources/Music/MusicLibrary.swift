import SwiftUI
import AVFoundation
import ImageIO
import UIKit

/// Scans Documents/Music (including sub-folders) and reads tags with AVFoundation.
@MainActor
final class MusicLibrary: ObservableObject {
    @Published var songs: [Song] = []
    @Published var scanned = false
    @Published var hidden: Set<Int64> = []        // deleted with "undo" pending
    @Published var nameRevision = 0               // bumped when shown names change (rename / clean)
    func refreshNames() { nameRevision += 1 }

    nonisolated static let exts: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "caf", "flac", "alac", "mp4"]
    nonisolated static var root: URL { Library.folder("Music") }

    private struct Meta: Codable { var title: String; var artist: String; var album: String; var duration: Double; var mtime: Double }
    private var cache: [Int64: Meta] = [:]
    private var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("music_meta.json")
    }

    init() {
        if let d = try? Data(contentsOf: cacheURL),
           let m = try? JSONDecoder().decode([Int64: Meta].self, from: d) { cache = m }
    }

    var visible: [Song] { songs.filter { !hidden.contains($0.id) } }

    /// Songs are never copied: a picked folder or file is remembered and played where it is.
    func add(_ urls: [URL]) {
        let rootPath = Self.root.resolvingSymlinksInPath().path
        for src in urls {
            if src.resolvingSymlinksInPath().path.hasPrefix(rootPath) { _ = src.startAccessingSecurityScopedResource(); continue }
            LinkedMedia.add(src, kind: "music")
            if let s = LinkedMedia.newest("music"), s.isDir, PickedName.isGeneric(PickedName.of(src)) {
                PickedName.ask(current: s.name) { [weak self] n in LinkedMedia.rename(s.id, kind: "music", to: n); self?.reload() }
            }
        }
        reload()
    }

    func removeLinked(_ id: String) { LinkedMedia.remove(id, kind: "music"); reload() }

    func reload() {
        LinkedMedia.cleanup("music")
        let rootURL = Self.root
        let srcs = LinkedMedia.all("music")
        let known = cache
        Task {
            let found: [(URL, String, Date, Double, String)] = await Task.detached(priority: .userInitiated) {
                var out: [(URL, String, Date, Double, String)] = []
                let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
                func scan(_ base: URL, idPrefix: String, label: String) {
                    guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
                    let n = base.pathComponents.count
                    while let url = en.nextObject() as? URL {
                        guard MusicLibrary.exts.contains(url.pathExtension.lowercased()) else { continue }
                        let v = try? url.resourceValues(forKeys: Set(keys))
                        guard v?.isRegularFile == true else { continue }
                        let m = v?.contentModificationDate ?? Date()
                        let comps = Array(url.pathComponents.dropFirst(n))
                        let rel = comps.joined(separator: "/")
                        let dir = comps.dropLast().joined(separator: "/")
                        let folder = label.isEmpty ? dir : (dir.isEmpty ? label : label + "/" + dir)
                        out.append((url, idPrefix + rel, m, m.timeIntervalSince1970, folder))
                    }
                }
                scan(rootURL.resolvingSymlinksInPath(), idPrefix: "", label: "")
                for s in srcs {
                    guard let u = LinkedMedia.resolve(s, kind: "music") else { continue }
                    if s.isDir { scan(u, idPrefix: "@\(s.id)/", label: s.name) }
                    else if MusicLibrary.exts.contains(u.pathExtension.lowercased()) {
                        let m = ((try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate) ?? Date()
                        out.append((u, "@\(s.id)/" + u.lastPathComponent, m, m.timeIntervalSince1970, "Added songs"))
                    }
                }
                return out
            }.value

            // first pass: show everything straight away, with cached tags where we have them
            var list: [Song] = found.map { (url, rel, date, mt, folder) in
                let id = stableId(rel)
                if let m = known[id], m.mtime == mt {
                    return Song(id: id, title: m.title, artist: m.artist, album: m.album, duration: m.duration, url: url, added: date, folder: folder)
                }
                return Song(id: id, title: url.deletingPathExtension().lastPathComponent, artist: "Unknown artist",
                            album: "", duration: 0, url: url, added: date, folder: folder)
            }
            self.songs = list
            self.scanned = true

            // second pass: read tags for files we haven't seen before
            var changed = false
            for (i, s) in list.enumerated() {
                let mt = found[i].3
                if let m = known[s.id], m.mtime == mt { continue }
                let meta = await Self.readTags(s.url)
                var s2 = s
                if let t = meta.title, !t.isEmpty { s2.title = t }
                if let a = meta.artist, !a.isEmpty { s2.artist = a }
                if let al = meta.album { s2.album = al }
                s2.duration = meta.duration
                list[i] = s2
                self.cache[s.id] = Meta(title: s2.title, artist: s2.artist, album: s2.album, duration: s2.duration, mtime: mt)
                changed = true
                if i % 25 == 24 { self.songs = list }
            }
            if changed {
                self.songs = list
                if let d = try? JSONEncoder().encode(self.cache) { try? d.write(to: self.cacheURL, options: .atomic) }
            }
        }
    }

    nonisolated static func readTags(_ url: URL) async -> (title: String?, artist: String?, album: String?, duration: Double) {
        let asset = AVURLAsset(url: url)
        var title: String?, artist: String?, album: String?
        var dur = 0.0
        if let d = try? await asset.load(.duration), d.isNumeric { dur = d.seconds }
        if let items = try? await asset.load(.commonMetadata) {
            func str(_ id: AVMetadataIdentifier) async -> String? {
                guard let it = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first else { return nil }
                return try? await it.load(.stringValue)
            }
            title = await str(.commonIdentifierTitle)
            artist = await str(.commonIdentifierArtist)
            album = await str(.commonIdentifierAlbumName)
        }
        return (title, artist, album, dur)
    }

    func delete(_ s: Song) {
        try? FileManager.default.removeItem(at: s.url)
        songs.removeAll { $0.id == s.id }
        hidden.remove(s.id)
        cache[s.id] = nil
    }
}

// MARK: - artwork

/// Lets only a few cover reads run at once (hundreds at the same time starve each other and fail).
actor ArtGate {
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let limit = 4
    func acquire() async {
        if running < limit { running += 1 } else { await withCheckedContinuation { waiters.append($0) } }
    }
    func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
}

final class ArtStore: @unchecked Sendable {
    static let shared = ArtStore()
    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var none = Set<Int64>()
    private let gate = ArtGate()

    /// Bounded by memory, not by count, so a long session cannot grow until the system kills the app.
    init() {
        cache.countLimit = 600
        cache.totalCostLimit = 96 * 1024 * 1024
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
    }

    private var photoFolders: [Data] = []

    /// "Use my photos for songs without art": every list and the player show a photo from the chosen folders.
    func setPhotoFallback(on: Bool, folders: [Data]) {
        lock.lock()
        let new = on ? folders : []
        let changed = new != photoFolders
        photoFolders = new
        if changed { none.removeAll() }
        lock.unlock()
        if changed { cache.removeAllObjects(); NotificationCenter.default.post(name: .artFallbackChanged, object: nil) }
    }

    private func k(_ s: Song, _ px: Int) -> NSString { "\(s.id)@\(px)" as NSString }

    func peek(_ s: Song, px: Int) -> UIImage? { cache.object(forKey: k(s, px)) }

    func hasNone(_ s: Song) -> Bool { lock.lock(); defer { lock.unlock() }; return none.contains(s.id) }

    /// Embedded artwork first, then cover.jpg / folder.jpg next to the file.
    /// A song is only remembered as "has no cover" when the file was read fine and really had none; a read that
    /// failed or was cancelled is simply tried again next time (it used to be remembered, so covers vanished for good).
    func load(_ s: Song, px: Int) async -> UIImage? {
        if let hit = peek(s, px: px) { return hit }
        if hasNone(s) { return nil }
        await gate.acquire()
        defer { Task { await gate.release() } }
        if Task.isCancelled { return nil }
        if let hit = peek(s, px: px) { return hit }

        var data: Data?
        var readOK = false
        let asset = AVURLAsset(url: s.url)
        do {
            let common = try await asset.load(.commonMetadata)
            readOK = true
            if let art = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).first {
                data = try? await art.load(.dataValue)
            }
            if data == nil, let all = try? await asset.load(.metadata) {
                for it in all where it.commonKey == .commonKeyArtwork
                    || it.identifier == .id3MetadataAttachedPicture || it.identifier == .iTunesMetadataCoverArt {
                    if let d = try? await it.load(.dataValue) { data = d; break }
                }
            }
        } catch {
            readOK = false
        }
        if Task.isCancelled { return nil }
        if data == nil {
            let dir = s.url.deletingLastPathComponent()
            for n in ["cover.jpg", "cover.png", "folder.jpg", "folder.png", "Cover.jpg", "Folder.jpg", "cover.jpeg", "folder.jpeg"] {
                if let d = try? Data(contentsOf: dir.appendingPathComponent(n)) { data = d; break }
            }
        }
        lock.lock(); let folders = photoFolders; lock.unlock()
        guard let data, let img = Self.thumbnail(data, px: px) else {
            if !folders.isEmpty, let ph = FolderCovers.pick(folders, seed: s.id, px: px) {
                if readOK { cache.setObject(ph, forKey: k(s, px), cost: Int(ph.size.width * ph.size.height * ph.scale * ph.scale * 4)) }
                return ph                                        // a file that could not be read gets a photo too, but is looked at again next time
            }
            if readOK { lock.lock(); none.insert(s.id); lock.unlock() }
            return nil
        }
        cache.setObject(img, forKey: k(s, px), cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
        return img
    }

    static func thumbnail(_ data: Data, px: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: px,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Album cover with the same coloured placeholder as the Android app when a song has no artwork.
struct Thumb: View {
    let song: Song?
    var size: CGFloat
    var px: Int = 160
    var corner: CGFloat = 8
    @State private var img: UIImage?
    @State private var reload = 0

    var body: some View {
        let hue = song?.hue ?? 0
        ZStack {
            // a big cover is shown whole, straight on the chosen background: no plate or bands behind it
            if img == nil || size < 140 {
                LinearGradient(colors: [Color(hue: hue / 360, saturation: 0.45, brightness: 0.42),
                                        Color(hue: (hue + 40).truncatingRemainder(dividingBy: 360) / 360, saturation: 0.55, brightness: 0.22)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            if let img {
                if size >= 140 {
                    Image(uiImage: img).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                        .frame(width: size, height: size)
                } else {
                    Image(uiImage: img).resizable().aspectRatio(contentMode: .fill).frame(width: size, height: size).clipped()
                }
            } else {
                Image(systemName: "music.note").font(.system(size: size / 2.4)).foregroundStyle(.white.opacity(0.55))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .onReceive(NotificationCenter.default.publisher(for: .artFallbackChanged)) { _ in img = nil; reload += 1 }
        .task(id: "\(song?.id ?? -1)-\(reload)") {
            guard let s = song else { img = nil; return }
            img = ArtStore.shared.peek(s, px: px)
            if img == nil { img = await ArtStore.shared.load(s, px: px) }
            // a failed read is not final: look again a little later (unless the song really has no cover)
            if img == nil, !ArtStore.shared.hasNone(s), !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !Task.isCancelled { img = await ArtStore.shared.load(s, px: px) }
            }
        }
    }
}

/// The whole tab sits on the current song's artwork, blurred and darkened (a 24 px copy stretched over the screen).
struct ArtBackground: View {
    let song: Song?
    @State private var img: UIImage?

    var body: some View {
        // Sized by the space it is given (GeometryReader + clipped) so a "fill" picture can never make the
        // screen on top of it wider or taller than the display.
        GeometryReader { geo in
            ZStack {
                Color(hex: 0x0B0D11)
                if let img, song != nil {
                    Image(uiImage: img).resizable().interpolation(.high).scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                    Color.black.opacity(0.62)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .task(id: song?.id) {
            guard let s = song, let big = await ArtStore.shared.load(s, px: 128) else { img = nil; return }
            let r = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
            img = r.image { _ in big.draw(in: CGRect(x: 0, y: 0, width: 24, height: 24)) }
        }
    }
}

// MARK: - ∞ gallery cover sources

enum InfinityCovers {
    static let count = 12
    private static var cache: [Int: UIImage] = [:]
    private static let lock = NSLock()

    static func at(_ index: Int) -> UIImage? {
        let i = (0..<count).contains(index) ? index : Int.random(in: 0..<count)
        lock.lock(); defer { lock.unlock() }
        if let c = cache[i] { return c }
        guard let p = Bundle.main.path(forResource: String(format: "infinity_cover_%02d", i + 1), ofType: "jpg"),
              let img = UIImage(contentsOfFile: p) else { return nil }
        cache[i] = img
        return img
    }
}

/// Photos from folders the person picked (stored as security-scoped bookmarks).
/// Every song gets the photo that has been used the least, and keeps it, so neighbours do not share one until all photos are used.
enum FolderCovers {
    private static var key = ""
    private static var images: [URL] = []
    private static let lock = NSLock()
    private static let imgExt: Set<String> = ["jpg", "jpeg", "png", "webp", "heic"]
    private static var assign: [String: String] = {
        (UserDefaults.standard.dictionary(forKey: "music_photo_assign") as? [String: String]) ?? [:]
    }()
    private static var usage: [String: Int] = [:]
    private static var saveQueued = false

    static func random(_ bookmarks: [Data]) -> UIImage? { pick(bookmarks, seed: nil, px: 256) }

    /// The same photo every time for the same song, so covers do not change each time a list redraws.
    static func pick(_ bookmarks: [Data], seed: Int64?, px: Int) -> UIImage? {
        guard !bookmarks.isEmpty else { return nil }
        lock.lock()
        let k = bookmarks.map { String($0.hashValue) }.sorted().joined(separator: "|")
        if k != key {
            var found: [URL] = []
            for b in bookmarks {
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: b, bookmarkDataIsStale: &stale) else { continue }
                _ = url.startAccessingSecurityScopedResource()          // kept open on purpose: files are read later
                if let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    var n = 0
                    for case let f as URL in en where imgExt.contains(f.pathExtension.lowercased()) {
                        found.append(f); n += 1
                        if n > 1500 { break }
                    }
                }
            }
            // the same picture saved twice counts once
            var seen = Set<String>()
            images = found.sorted { $0.path < $1.path }.filter { u in
                let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                var head = Data()
                if let h = try? FileHandle(forReadingFrom: u) { head = h.readData(ofLength: 4096); try? h.close() }
                return seen.insert("\(size)-\(head.hashValue)").inserted
            }
            key = k
            let have = Set(images.map { $0.path })
            usage = [:]
            for (_, p) in assign where have.contains(p) { usage[p, default: 0] += 1 }
        }
        var order = images
        var chosen: URL?
        var tries = 0
        while tries < 6 {
            tries += 1
            if let seed, !order.isEmpty {
                let id = String(seed)
                if let p = assign[id], let u = order.first(where: { $0.path == p }) { chosen = u }
                else {
                    let least = order.map { usage[$0.path] ?? 0 }.min() ?? 0
                    let pool = order.filter { (usage[$0.path] ?? 0) == least }
                    chosen = pool[Int(UInt64(bitPattern: seed &* 2654435761) % UInt64(pool.count))]
                    assign[id] = chosen!.path
                    usage[chosen!.path, default: 0] += 1
                    if !saveQueued {
                        saveQueued = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            lock.lock(); let a = assign; saveQueued = false; lock.unlock()
                            UserDefaults.standard.set(a, forKey: "music_photo_assign")
                        }
                    }
                }
            } else { chosen = order.randomElement() }
            guard let c = chosen else { break }
            if let data = try? Data(contentsOf: c), let img = ArtStore.thumbnail(data, px: px) { lock.unlock(); return img }
            // this photo cannot be read (moved, still in iCloud …): take another one
            if let seed { assign[String(seed)] = nil }
            order.removeAll { $0 == c }
            images.removeAll { $0 == c }
            chosen = nil
        }
        lock.unlock()
        return nil
    }
}

extension Notification.Name { static let artFallbackChanged = Notification.Name("pu.artFallbackChanged") }
