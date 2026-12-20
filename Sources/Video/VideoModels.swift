import SwiftUI
import AVFoundation
import UIKit

// MARK: - palette (Video's own paper-and-pen look, same values as the Android app)

enum VP {
    static let bg = Color(hex: 0xE6E0D3)
    static let bg2 = Color(hex: 0xD9D1C0)
    static let surface = Color(hex: 0xDDD6C6)
    static let ember = Color(hex: 0x2A2724)          // ink
    static let pageSub = Color(hex: 0x55504A)
    static let teal = Color(hex: 0x8E2B22)           // red pen: "the folder you were last in"
    static let ink = Color(hex: 0x1F1D1B)
    static let paper = Color(hex: 0xEFEAE0)
    static let receiptInk = Color(hex: 0x1B1B1D)
    static let receiptSoft = Color(hex: 0x6C6A66)
    static let accent = Color(hex: 0xFF3B30)         // player accent
    /// Printed-ink tones, like a receipt printed with a tired ribbon.
    static let tones: [Color] = [Color(hex: 0x2B2B2D), Color(hex: 0x2B2B2D), Color(hex: 0x8C8A85), Color(hex: 0x09090A)]
    static func tone(for key: String) -> Color { tones[Int(Fnv.hash(key) % UInt32(tones.count))] }
    static func strength(of tone: Color) -> Double { tone == tones[2] ? 0.5 : 1 }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

enum Fnv {
    static func hash(_ s: String) -> UInt32 {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return h
    }
}

/// Small seeded random generator: the paper, the pen borders and the barcode look the same every time.
struct SeededRandom: RandomNumberGenerator {
    private var s: UInt64
    init(_ seed: Int) { s = UInt64(bitPattern: Int64(seed)) &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        s = s &+ 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func float() -> CGFloat { CGFloat(Double(next() >> 11) / Double(1 << 53)) }
    mutating func range(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + float() * (b - a) }
    mutating func int(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
    mutating func bool() -> Bool { next() & 1 == 1 }
}

func fmtDuration(_ ms: Int64) -> String {
    let s = max(ms / 1000, 0)
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%lld:%02lld:%02lld", h, m, sec) : String(format: "%lld:%02lld", m, sec)
}

func fmtSize(_ bytes: Int64) -> String {
    if bytes >= 1 << 30 { return String(format: "%.1f GB", Double(bytes) / Double(1 << 30)) }
    if bytes >= 1 << 20 { return String(format: "%.0f MB", Double(bytes) / Double(1 << 20)) }
    return String(format: "%.0f KB", Double(bytes) / 1024)
}

func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) \(n == 1 ? one : (many ?? one + "s"))" }

// MARK: - the library: everything inside Documents/Videos (shown in the Files app)

struct Video: Identifiable, Hashable {
    let url: URL
    let rel: String              // path inside Documents/Videos, e.g. "Trips/a.mp4"
    let title: String            // file name with extension
    let size: Int64
    let added: TimeInterval
    var durationMs: Int64
    var id: String { rel }
    var folder: String { (rel as NSString).deletingLastPathComponent }          // "" = the top folder
    var folderName: String { folder.isEmpty ? "Internal memory" : (folder as NSString).lastPathComponent }
    var displayTitle: String { (title as NSString).deletingPathExtension }
    var ext: String { (title as NSString).pathExtension }
}

@MainActor
final class VideoStore: ObservableObject {
    @Published var videos: [Video] = []
    @Published var loaded = false
    private var durationTask: Task<Void, Never>?

    nonisolated static var root: URL { Library.folder("Videos") }
    nonisolated static let exts: Set<String> = ["mp4", "mov", "m4v", "3gp", "mkv", "webm"]

    func reload() {
        LinkedMedia.cleanup("video")
        Task {
            let list = await Task.detached(priority: .userInitiated) { VideoStore.scan() }.value
            self.videos = list
            self.loaded = true
            self.fillDurations()
        }
    }

    nonisolated static func scan() -> [Video] {
        let cache = DurationCache.load()
        var out: [Video] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        func add(_ url: URL, rel: String) {
            let v = try? url.resourceValues(forKeys: Set(keys))
            guard v?.isRegularFile == true else { return }
            let size = Int64(v?.fileSize ?? 0)
            let ts = v?.contentModificationDate?.timeIntervalSince1970 ?? 0
            let dur = cache[rel].flatMap { $0.size == size ? $0.ms : nil } ?? 0
            out.append(Video(url: url, rel: rel, title: url.lastPathComponent, size: size, added: ts, durationMs: dur))
        }
        func scanDir(_ base: URL, prefix: String) {
            guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
            let n = base.pathComponents.count
            while let url = en.nextObject() as? URL {
                guard exts.contains(url.pathExtension.lowercased()) else { continue }
                let rel = prefix + Array(url.pathComponents.dropFirst(n)).joined(separator: "/")
                add(url, rel: rel)
            }
        }
        scanDir(root.resolvingSymlinksInPath(), prefix: "")
        // folders and files you pointed to: played where they are, never copied
        for s in LinkedMedia.all("video") {
            guard let u = LinkedMedia.resolve(s, kind: "video") else { continue }
            if s.isDir { scanDir(u, prefix: s.name + "/") }
            else if exts.contains(u.pathExtension.lowercased()) { add(u, rel: s.name) }
        }
        out.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return out
    }

    /// Durations are read once, in the background, and remembered.
    private func fillDurations() {
        durationTask?.cancel()
        let todo = videos.filter { $0.durationMs == 0 }
        guard !todo.isEmpty else { return }
        durationTask = Task {
            var batch: [String: Int64] = [:]
            for v in todo {
                if Task.isCancelled { return }
                var ms: Int64 = 0
                if MKVProbe.handles(v.url) {
                    let u = v.url
                    ms = await Task.detached { MKVProbe.durationMs(url: u) }.value
                } else {
                    let d = (try? await AVURLAsset(url: v.url).load(.duration)) ?? .zero
                    ms = d.isNumeric ? Int64(d.seconds * 1000) : 0
                }
                if ms > 0 { batch[v.rel] = ms }
                if batch.count >= 6 { apply(batch); batch = [:] }
            }
            apply(batch)
        }
    }

    private func apply(_ b: [String: Int64]) {
        guard !b.isEmpty else { return }
        var cache = DurationCache.load()
        for (rel, ms) in b {
            if let i = videos.firstIndex(where: { $0.rel == rel }) {
                videos[i].durationMs = ms
                cache[rel] = DurationCache.Entry(size: videos[i].size, ms: ms)
            }
        }
        DurationCache.save(cache)
    }
}

enum DurationCache {
    struct Entry: Codable { var size: Int64; var ms: Int64 }
    static func load() -> [String: Entry] {
        guard let d = UserDefaults.standard.data(forKey: "video_dur"),
              let m = try? JSONDecoder().decode([String: Entry].self, from: d) else { return [:] }
        return m
    }
    static func save(_ m: [String: Entry]) {
        if let d = try? JSONEncoder().encode(m) { UserDefaults.standard.set(d, forKey: "video_dur") }
    }
}

// MARK: - what the player is asked to play

struct PlayItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let title: String
    let key: String              // history / resume key: "lib:<path>" for the library, "ext:<hash>" for an opened file
    let bookmark: Data?          // how to open an outside file again later
    let scoped: Bool             // needs security-scoped access while it plays
    var headers: [String: String] = [:]   // extra request headers (a website video's referrer and cookies)

    init(video v: Video) {
        url = v.url; title = v.displayTitle; key = "lib:" + v.rel; bookmark = nil; scoped = false
    }
    init(url: URL, title: String, key: String, bookmark: Data?, scoped: Bool) {
        self.url = url; self.title = title; self.key = key; self.bookmark = bookmark; self.scoped = scoped
    }

    /// A file picked with "Open": played where it is (not copied), remembered by a bookmark.
    static func external(_ url: URL) -> PlayItem {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let bm = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let key = "ext:" + String(Fnv.hash(url.lastPathComponent + "|\(size)"), radix: 16)
        return PlayItem(url: url, title: (url.lastPathComponent as NSString).deletingPathExtension, key: key, bookmark: bm, scoped: true)
    }
}

struct PlayRequest: Identifiable {
    let id = UUID()
    var items: [PlayItem]
    var start: Int
    /// The whole library, so the player can suggest what to watch next (empty = no suggestions).
    var library: [Video] = []
}

// MARK: - Local History (kept so it survives closing the app)

struct HistoryItem: Codable, Identifiable, Hashable {
    var uri: String              // = the play key
    var title: String
    var durationMs: Int64
    var positionMs: Int64
    var time: TimeInterval
    var bookmark: Data?
    var id: String { uri }

    /// The library path when this is a video of the library, nil for files opened from elsewhere.
    var libRel: String? { uri.hasPrefix("lib:") ? String(uri.dropFirst(4)) : nil }

    /// 0..1, only when there is something worth resuming (same rule as the player's resume position).
    var progress: Double {
        (durationMs > 0 && positionMs > 5_000 && positionMs < durationMs - 8_000) ? Double(positionMs) / Double(durationMs) : 0
    }
}

extension Notification.Name { static let videoHistoryChanged = Notification.Name("videoHistoryChanged") }

enum VideoHistory {
    static let key = "video_history"
    static let max = 100

    static func load() -> [HistoryItem] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let a = try? JSONDecoder().decode([HistoryItem].self, from: d) else { return [] }
        return a
    }
    private static func save(_ l: [HistoryItem]) {
        if let d = try? JSONEncoder().encode(Array(l.prefix(max))) { UserDefaults.standard.set(d, forKey: key) }
    }

    /// A video just started: move it to the top (keeping its old position/duration so the progress bar stays right).
    static func record(uri: String, title: String, bookmark: Data?) {
        let old = load()
        let prev = old.first { $0.uri == uri }
        let item = HistoryItem(uri: uri, title: title, durationMs: prev?.durationMs ?? 0, positionMs: prev?.positionMs ?? 0,
                               time: Date().timeIntervalSince1970, bookmark: bookmark ?? prev?.bookmark)
        save([item] + old.filter { $0.uri != uri })
        NotificationCenter.default.post(name: .videoHistoryChanged, object: nil)
    }
    /// Playback left a video: remember how far it got.
    static func updateProgress(uri: String, positionMs: Int64, durationMs: Int64) {
        var l = load()
        guard let i = l.firstIndex(where: { $0.uri == uri }) else { return }
        l[i].positionMs = positionMs; l[i].durationMs = Swift.max(durationMs, 0)
        save(l)
    }
    static func remove(_ uri: String) {
        save(load().filter { $0.uri != uri }); NotificationCenter.default.post(name: .videoHistoryChanged, object: nil)
    }
    static func clear() {
        UserDefaults.standard.removeObject(forKey: key); NotificationCenter.default.post(name: .videoHistoryChanged, object: nil)
    }
    static func rekey(_ old: String, _ new: String, title: String? = nil) {
        var l = load()
        guard let i = l.firstIndex(where: { $0.uri == old }) else { return }
        l[i].uri = new
        if let title { l[i].title = title }
        save(l); NotificationCenter.default.post(name: .videoHistoryChanged, object: nil)
    }
}

// MARK: - playlists (a name and the library paths of its videos)

enum VideoPlaylists {
    private struct Entry: Codable { var n: String; var ids: [String] }
    private static let key = "video_playlists"

    private static func load() -> [Entry] {
        guard let d = UserDefaults.standard.data(forKey: key), let a = try? JSONDecoder().decode([Entry].self, from: d) else { return [] }
        return a
    }
    private static func save(_ a: [Entry]) {
        if let d = try? JSONEncoder().encode(a) { UserDefaults.standard.set(d, forKey: key) }
    }

    static func all() -> [(name: String, ids: [String])] { load().map { ($0.n, $0.ids) } }
    static func ids(_ name: String) -> [String] { load().first { $0.n == name }?.ids ?? [] }

    @discardableResult static func create(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var a = load()
        if n.isEmpty || a.contains(where: { $0.n == n }) { return false }
        a.append(Entry(n: n, ids: [])); save(a); return true
    }
    /// How many were really added (duplicates are skipped).
    static func add(_ name: String, _ ids: [String]) -> Int {
        var a = load()
        guard let i = a.firstIndex(where: { $0.n == name }) else { return 0 }
        var seen = Set(a[i].ids)
        var added = 0
        for id in ids where !seen.contains(id) { a[i].ids.append(id); seen.insert(id); added += 1 }
        save(a); return added
    }
    static func removeVideo(_ name: String, _ id: String) {
        var a = load()
        if let i = a.firstIndex(where: { $0.n == name }) { a[i].ids.removeAll { $0 == id }; save(a) }
    }
    @discardableResult static func rename(_ old: String, _ new: String) -> Bool {
        let n = new.trimmingCharacters(in: .whitespacesAndNewlines)
        var a = load()
        guard let i = a.firstIndex(where: { $0.n == old }), !n.isEmpty, (n == old || !a.contains(where: { $0.n == n })) else { return false }
        a[i].n = n; save(a); return true
    }
    static func delete(_ name: String) { save(load().filter { $0.n != name }) }
    /// A video was renamed or moved: playlists follow it.
    static func repath(_ old: String, _ new: String) {
        var a = load()
        for i in a.indices {
            a[i].ids = a[i].ids.map { id in
                if id == old { return new }
                if id.hasPrefix(old + "/") { return new + id.dropFirst(old.count) }
                return id
            }
        }
        save(a)
    }
    static func drop(_ rel: String) {
        var a = load()
        for i in a.indices { a[i].ids.removeAll { $0 == rel || $0.hasPrefix(rel + "/") } }
        save(a)
    }
}

// MARK: - what is remembered per video: resume spot, volume / brightness, subtitle file + sync

struct PerVideoData: Codable {
    var positionMs: Int64?
    var brightness: Double?
    var volume: Double?
    var subBookmark: Data?
    var subName: String?
    var subOffsetMs: Int64?
    var subSpeed: Double?
    var introStartMs: Int64?
    var introEndMs: Int64?
    var introTried: Bool?
    var outroStartMs: Int64?
    var outroEndMs: Int64?
    var outroTried: Bool?
    var audioBookmark: Data?
    var audioName: String?
    var audioOffsetMs: Int64?
    /// the audio language and subtitle choice made for this video (by track name), so replaying keeps them
    var audioLabel: String?
    var subLabel: String?
    var subOff: Bool?
}

/// Reads show / episode / search names out of file names.
enum VideoNaming {
    private static func match(_ pattern: String, in s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        var out: [String] = []
        for i in 0..<m.numberOfRanges {
            let r = m.range(at: i)
            out.append(r.location == NSNotFound ? "" : ns.substring(with: r))
        }
        return out
    }

    private static func tidy(_ s: String) -> String {
        var t = s.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        t = t.replacingOccurrences(of: "[", with: " ").replacingOccurrences(of: "]", with: " ")
        t = t.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
        while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }

    private static func stripExt(_ title: String) -> String {
        let u = title as NSString
        let e = u.pathExtension.lowercased()
        let known = ["mp4", "mov", "m4v", "mkv", "avi", "webm", "3gp"]
        return known.contains(e) ? u.deletingPathExtension : title
    }

    /// "Show Name S01E02 1080p.mkv" → ("show name", 1, 2). nil when the name has no episode marker.
    static func episode(_ title: String) -> (show: String, season: Int, episode: Int)? {
        let base = stripExt(title)
        guard let g = match("^(.*?)[\\s._\\-\\[\\(]*(?:s(\\d{1,2})[\\s._\\-]*e(\\d{1,3})|(?<!\\d)(\\d{1,2})x(\\d{2,3})(?!\\d))", in: base), g.count >= 6 else { return nil }
        let show = tidy(g[1]).lowercased()
        if show.isEmpty { return nil }
        let s = Int(g[2]) ?? Int(g[4]) ?? 1
        let e = Int(g[3]) ?? Int(g[5]) ?? 0
        return (show, s, e)
    }

    /// A good web search for this file name.
    static func searchName(_ title: String) -> String {
        if let ep = episode(title) { return ep.show.capitalized }
        var base = tidy(stripExt(title))
        if let g = match("^(.*?)\\s(?:19|20)\\d{2}(?:\\s|$)", in: base), g.count > 1, !g[1].isEmpty { base = g[1] }
        else if let g = match("^(.*?)\\s(?:480p|576p|720p|1080p|2160p|4k|bluray|brrip|webrip|web-dl|hdrip|dvdrip|x264|x265|hevc)", in: base), g.count > 1, !g[1].isEmpty { base = g[1] }
        return base
    }
}

/// Intro window remembered per show, so the next episode gets the button too.
enum IntroStore {
    private static let key = "video_intro_show"
    static func get(_ show: String) -> (Int64, Int64)? {
        guard let d = UserDefaults.standard.dictionary(forKey: key), let a = d[show] as? [Int], a.count == 2, a[1] > a[0] else { return nil }
        return (Int64(a[0]), Int64(a[1]))
    }
    static func set(_ show: String, _ s: Int64, _ e: Int64) {
        var d: [String: Any] = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        d[show] = [Int(s), Int(e)]
        UserDefaults.standard.set(d, forKey: key)
    }
    static func remove(_ show: String) {
        var d: [String: Any] = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        d.removeValue(forKey: show)
        UserDefaults.standard.set(d, forKey: key)
    }
}

/// Outro (end credits) remembered per show as "how long before the end it starts", since episodes differ in length.
enum OutroStore {
    private static let key = "video_outro_show"
    static func get(_ show: String) -> Int64? {
        guard let d = UserDefaults.standard.dictionary(forKey: key), let t = d[show] as? Int, t > 0 else { return nil }
        return Int64(t)
    }
    static func set(_ show: String, tailMs: Int64) {
        var d: [String: Any] = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        d[show] = Int(tailMs)
        UserDefaults.standard.set(d, forKey: key)
    }
    static func remove(_ show: String) {
        var d: [String: Any] = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        d.removeValue(forKey: show)
        UserDefaults.standard.set(d, forKey: key)
    }
}

enum PerVideo {
    private static let key = "video_pv"
    private static var cache: [String: PerVideoData]? = nil

    private static func all() -> [String: PerVideoData] {
        if let c = cache { return c }
        var m: [String: PerVideoData] = [:]
        if let d = UserDefaults.standard.data(forKey: key), let x = try? JSONDecoder().decode([String: PerVideoData].self, from: d) { m = x }
        cache = m
        return m
    }
    private static let io = DispatchQueue(label: "pu.pv.save", qos: .utility)
    private static var pending: DispatchWorkItem? = nil
    private static var observing = false

    /// The new data is used at once; writing it to disk is done a moment later on a background queue,
    /// so a pause / seek / track change never freezes the picture while the whole list is re-encoded.
    private static func write(_ m: [String: PerVideoData]) {
        cache = m
        if !observing {
            observing = true
            let flushNow: (Notification) -> Void = { _ in PerVideo.flush() }
            NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: flushNow)
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: flushNow)
            NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main, using: flushNow)
        }
        pending?.cancel()
        let snap: [String: PerVideoData] = m
        let k: String = key
        let w = DispatchWorkItem {
            if let d = try? JSONEncoder().encode(snap) { UserDefaults.standard.set(d, forKey: k) }
        }
        pending = w
        io.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    /// Writes anything still waiting (called when the app leaves the screen).
    static func flush() {
        pending?.cancel()
        pending = nil
        guard let m = cache else { return }
        let k: String = key
        io.sync {
            if let d = try? JSONEncoder().encode(m) { UserDefaults.standard.set(d, forKey: k) }
        }
    }
    static func get(_ k: String) -> PerVideoData { all()[k] ?? PerVideoData() }
    static func update(_ k: String, _ change: (inout PerVideoData) -> Void) {
        var m = all()
        var d = m[k] ?? PerVideoData()
        change(&d)
        m[k] = d
        write(m)
    }
    static func rekey(_ old: String, _ new: String) {
        var m = all()
        if let d = m.removeValue(forKey: old) { m[new] = d; write(m) }
    }
    static func rekeyPrefix(_ old: String, _ new: String) {
        var m = all()
        for k in m.keys where k.hasPrefix("lib:" + old + "/") {
            if let d = m.removeValue(forKey: k) { m["lib:" + new + k.dropFirst(4 + old.count)] = d }
        }
        write(m)
    }
    static func remove(_ k: String) { var m = all(); m.removeValue(forKey: k); write(m) }
}

// MARK: - thumbnails: cached in memory, made at most 3 at a time

actor ThumbGate {
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func enter() async {
        if running < 3 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func leave() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
}

enum VideoThumbs {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.totalCostLimit = 24 * 1024 * 1024; return c
    }()
    private static let gate = ThumbGate()
    private static let missing = NSMutableSet()
    private static let lock = NSLock()

    static func peek(_ key: String) -> UIImage? { cache.object(forKey: key as NSString) }

    static func load(key: String, url: URL, scoped: Bool = false, bookmark: Data? = nil) async -> UIImage? {
        if let i = peek(key) { return i }
        let gone = lock.withLock {
    missing.contains(key)
}
        if gone { return nil }
        await gate.enter()
        let img: UIImage? = await Task.detached(priority: .utility) { () -> UIImage? in
            var target = url
            var stale = false
            if let b = bookmark, let u = try? URL(resolvingBookmarkData: b, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) { target = u }
            let ok = (scoped || bookmark != nil) ? target.startAccessingSecurityScopedResource() : false
            defer { if ok { target.stopAccessingSecurityScopedResource() } }
            if MKVProbe.handles(target) { return MKVProbe.thumbnail(url: target, maxWidth: 512) }
            let asset = AVURLAsset(url: target)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 512, height: 288)
            let dur = (try? await asset.load(.duration).seconds) ?? 0
            let t = CMTime(seconds: dur.isFinite && dur > 4 ? min(dur * 0.1, 30) : 0.5, preferredTimescale: 600)
            if let r = try? await gen.image(at: t) { return UIImage(cgImage: r.image) }
            return nil
        }.value
        await gate.leave()
        if let img { cache.setObject(img, forKey: key as NSString, cost: Int(img.size.width * img.size.height * 4)) }
        else {
            lock.withLock {
                missing.add(key)
            }
        }
        return img
    }

    static func forget(_ key: String) {
    cache.removeObject(forKey: key as NSString)
    lock.withLock {
        missing.remove(key)
    }
}
}
