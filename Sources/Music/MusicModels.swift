import SwiftUI
import UIKit

let FAVOURITES = "Favourites"

struct Song: Identifiable, Hashable {
    let id: Int64
    var title: String
    var artist: String
    var album: String
    var duration: Double          // seconds
    let url: URL
    let added: Date
    let folder: String            // folder relative to Music/, "" = top level

    static func == (a: Song, b: Song) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
    var hue: Double { Double(id % 360) }
    var durationMs: Int { Int(duration * 1000) }
}

func fmtTime(_ ms: Int) -> String {
    let s = max(ms / 1000, 0)
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// Stable id from the file's path inside Music/ (FNV-1a), so playlists and favourites survive rescans.
func stableId(_ s: String) -> Int64 {
    var h: UInt64 = 0xcbf29ce484222325
    for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
    return Int64(h & 0x7fffffffffffffff)
}

enum Accents {
    static let all: [(String, Color)] = [
        ("Aqua", Color(hex: 0xB2F5EE)), ("Blue", Color(hex: 0x4DA3FF)), ("Purple", Color(hex: 0xB896FF)),
        ("Green", Color(hex: 0x7EE08F)), ("Orange", Color(hex: 0xFFB454)), ("Pink", Color(hex: 0xFF8FB8)),
    ]
}

enum InfinityNames { static let partial = 0, on = 1, off = 2; static let labels = ["Partial", "On", "Off"] }

/// All Music settings, stored in UserDefaults. Same options as the Android app.
@MainActor
final class MusicSettings: ObservableObject {
    private let d = UserDefaults.standard
    private func key(_ k: String) -> String { "music_" + k }

    @Published var accent: Int { didSet { d.set(accent, forKey: key("accent")) } }
    @Published var startScreen: Int { didSet { d.set(startScreen, forKey: key("start")) } }     // 0 playlists 1 songs 2 artists 3 folders 4 infinity
    @Published var minSecs: Int { didSet { d.set(minSecs, forKey: key("min")) } }
    @Published var ffSecs: Int { didSet { d.set(ffSecs, forKey: key("ff")) } }
    @Published var sort: Int { didSet { d.set(sort, forKey: key("sort")) } }
    @Published var infinity: Bool { didSet { d.set(infinity, forKey: key("infinity")) } }
    @Published var infinityNames: Int { didSet { d.set(infinityNames, forKey: key("inf_names")) } }
    @Published var infinityDensity: Int { didSet { d.set(infinityDensity, forKey: key("inf_density")) } }
    @Published var useInfinityPhotos: Bool { didSet { d.set(useInfinityPhotos, forKey: key("inf_photos")); applyPhotos() } }
    @Published var infinityFolders: [Data] { didSet { d.set(infinityFolders, forKey: key("inf_folders")); applyPhotos() } }   // security-scoped bookmarks
    @Published var excluded: Set<String> { didSet { d.set(Array(excluded), forKey: key("excluded")) } }
    @Published var lyricSources: [String] { didSet { d.set(lyricSources, forKey: key("lyric_sources")) } }
    @Published var playlists: [String: [Int64]] { didSet { savePlaylists() } }
    // online music (More tab)
    @Published var onlineSources: [String] { didSet { d.set(onlineSources, forKey: key("online_sources")) } }
    @Published var onlineRecent: [OnlineSong] { didSet { saveJSON(onlineRecent, "online_recent") } }
    @Published var onlinePlaylists: [String: [OnlineSong]] { didSet { saveJSON(onlinePlaylists, "online_playlists") } }
    @Published var songsGrid: Bool { didSet { d.set(songsGrid, forKey: key("songs_grid")) } }       // Songs tab: grid or list
    @Published var songsOrbit: Bool { didSet { d.set(songsOrbit, forKey: key("songs_orbit")) } }
    @Published var bgMode: Int { didSet { d.set(bgMode, forKey: key("bg_mode")) } }   // 0 album art, 1 black, 2 picture
    @Published var bgImage: Data? { didSet { d.set(bgImage, forKey: key("bg_image")) } }
    @Published var sinsFound: Bool { didSet { d.set(sinsFound, forKey: "sins_found") } }
    @Published var hubSins: Bool { didSet { d.set(hubSins, forKey: "hub_sins") } }

    init() {
        let d = UserDefaults.standard
        func int(_ k: String, _ def: Int) -> Int { d.object(forKey: "music_" + k) == nil ? def : d.integer(forKey: "music_" + k) }
        accent = min(max(int("accent", 0), 0), Accents.all.count - 1)
        startScreen = int("start", 1)
        minSecs = int("min", 15)
        ffSecs = int("ff", 10)
        sort = int("sort", 3)
        infinity = d.bool(forKey: "music_infinity")
        infinityNames = min(max(int("inf_names", InfinityNames.off), 0), 2)
        infinityDensity = min(max(int("inf_density", 24), 8), 36)
        useInfinityPhotos = d.bool(forKey: "music_inf_photos")
        infinityFolders = (d.array(forKey: "music_inf_folders") as? [Data]) ?? []
        excluded = Set((d.array(forKey: "music_excluded") as? [String]) ?? [])
        lyricSources = (d.array(forKey: "music_lyric_sources") as? [String]) ?? []
        onlineSources = (d.array(forKey: "music_online_sources") as? [String]) ?? []
        onlineRecent = d.data(forKey: "music_online_recent").flatMap { try? JSONDecoder().decode([OnlineSong].self, from: $0) } ?? []
        onlinePlaylists = d.data(forKey: "music_online_playlists").flatMap { try? JSONDecoder().decode([String: [OnlineSong]].self, from: $0) } ?? [:]
        songsGrid = d.bool(forKey: "music_songs_grid")
        songsOrbit = d.bool(forKey: "music_songs_orbit")
        bgMode = d.integer(forKey: "music_bg_mode")
        bgImage = d.data(forKey: "music_bg_image")
        sinsFound = d.bool(forKey: "sins_found")
        hubSins = d.bool(forKey: "hub_sins")
        var pl: [String: [Int64]] = [:]
        if let data = d.data(forKey: "music_playlists"),
           let raw = try? JSONDecoder().decode([String: [Int64]].self, from: data) { pl = raw }
        playlists = pl
        applyPhotos()
    }

    private func applyPhotos() { ArtStore.shared.setPhotoFallback(on: useInfinityPhotos, folders: infinityFolders) }

    var accentColor: Color { Accents.all[min(max(accent, 0), Accents.all.count - 1)].1 }

    private func savePlaylists() {
        if let data = try? JSONEncoder().encode(playlists) { d.set(data, forKey: "music_playlists") }
    }

    private func saveJSON<T: Encodable>(_ v: T, _ k: String) {
        if let data = try? JSONEncoder().encode(v) { d.set(data, forKey: key(k)) }
    }
    func addOnlineSource(_ url: String) {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty && !onlineSources.contains(u) { onlineSources.append(u) }
    }
    func pushRecent(_ s: OnlineSong) { onlineRecent = Array(([s] + onlineRecent.filter { $0.id != s.id }).prefix(30)) }
    func clearRecent() { onlineRecent = [] }
    @discardableResult
    func createOnlinePlaylist(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return nil }
        if onlinePlaylists[n] == nil { onlinePlaylists[n] = [] }
        return n
    }
    func deleteOnlinePlaylist(_ name: String) { onlinePlaylists[name] = nil }
    func addToOnlinePlaylist(_ name: String, _ song: OnlineSong) {
        let cur = onlinePlaylists[name] ?? []
        if !cur.contains(song) { onlinePlaylists[name] = cur + [song] }
    }
    func removeFromOnlinePlaylist(_ name: String, _ id: String) { onlinePlaylists[name] = (onlinePlaylists[name] ?? []).filter { $0.id != id } }

    @discardableResult
    func createPlaylist(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return nil }
        if playlists[n] == nil { playlists[n] = [] }
        return n
    }
    func deletePlaylist(_ name: String) { playlists[name] = nil }
    func addToPlaylist(_ name: String, _ id: Int64) {
        let cur = playlists[name] ?? []
        if !cur.contains(id) { playlists[name] = cur + [id] }
    }
    func removeFromPlaylist(_ name: String, _ id: Int64) { playlists[name] = (playlists[name] ?? []).filter { $0 != id } }
    func forgetSong(_ id: Int64) {
        for (k, v) in playlists where v.contains(id) { playlists[k] = v.filter { $0 != id } }
    }
    func isFav(_ id: Int64) -> Bool { (playlists[FAVOURITES] ?? []).contains(id) }
    func toggleFav(_ id: Int64) { isFav(id) ? removeFromPlaylist(FAVOURITES, id) : addToPlaylist(FAVOURITES, id) }
    func toggleFolder(_ f: String) { if excluded.contains(f) { excluded.remove(f) } else { excluded.insert(f) } }

    func addLyricSource(_ url: String) {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty && !lyricSources.contains(u) { lyricSources.append(u) }
    }
}

// MARK: - tidy song names (port of TitleCleaner; only changes how a name is shown, files are never touched)

enum TitleCleaner {
    private static let junk: Set<String> = [
        "official", "music", "video", "videos", "lyric", "lyrics", "lyrical", "audio", "hd", "hq", "4k", "1080p", "720p",
        "visualizer", "visualiser", "mv", "explicit", "oficial", "officiel", "letra", "letras", "lirik", "paroles", "testo",
        "clip", "videoclip", "full", "song", "with", "sub", "subtitulado", "subtitulada", "traducida", "traducido",
        "free", "download", "dl",
    ]
    private static let strong: Set<String> = [
        "official", "lyric", "lyrics", "lyrical", "visualizer", "visualiser", "letra", "letras", "lirik", "paroles",
        "hd", "hq", "4k", "1080p", "720p", "mv", "oficial", "officiel",
    ]
    private static let media: Set<String> = ["video", "videos", "audio", "videoclip", "clip", "music", "download"]

    private static let bracket = try! NSRegularExpression(pattern: "\\s*[(\\[\\uFF08\\u3010\\u300C\\u300E][^)\\]\\uFF09\\u3011\\u300D\\u300F]*[)\\]\\uFF09\\u3011\\u300D\\u300F]")
    private static let phrase = try! NSRegularExpression(
        pattern: "\\s+(?:official(?:\\s+(?:music|lyric|lyrical|audio|video|hd|hq|4k|visualizer|visualiser|clip|mv))+|(?:video|audio)\\s+oficial|(?:lyric|lyrical)\\s+video|lyrics|lyric|lyrical|letras?|music\\s+video|video\\s+song|audio\\s+song|full\\s+video\\s+song|visualizer|visualiser|hd|hq|4k|1080p|720p)(?=\\s*(?:[(\\[\\uFF08\\u3010]|$))",
        options: [.caseInsensitive])
    private static let officialEnd = try! NSRegularExpression(pattern: "\\s+official\\s*$", options: [.caseInsensitive])

    private static func tokens(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
    private static func junkBracket(_ inner: String) -> Bool {
        let t = tokens(inner)
        return !t.isEmpty && t.allSatisfy { junk.contains($0) } && t.contains { strong.contains($0) || media.contains($0) }
    }
    private static func junkPiece(_ s: String) -> Bool {
        let t = tokens(s)
        if t.isEmpty || !t.allSatisfy({ junk.contains($0) }) { return false }
        return t.count == 1 ? strong.contains(t[0]) : t.contains { strong.contains($0) || media.contains($0) }
    }
    private static func replace(_ re: NSRegularExpression, in s: String, with t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t)
    }
    private static func stripPhrases(_ s: String) -> String {
        var r = s
        while true {
            let n = replace(officialEnd, in: replace(phrase, in: r, with: ""), with: "")
            if n == r { return r }
            r = n
        }
    }
    private static func cleanSegment(_ seg: String) -> String {
        seg.components(separatedBy: " - ").flatMap { $0.components(separatedBy: " – ") }.flatMap { $0.components(separatedBy: " — ") }
            .map { stripPhrases($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty && !junkPiece($0) }
            .joined(separator: " - ")
    }

    /// The cleaned name, or nil when there is nothing to remove or it isn't clear what to remove.
    static func clean(_ title: String) -> String? {
        let orig = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var t = orig
        let ns = orig as NSString
        let matches = bracket.matches(in: orig, range: NSRange(location: 0, length: ns.length))
        for m in matches.reversed() {
            let whole = ns.substring(with: m.range).trimmingCharacters(in: .whitespaces)
            if whole.count >= 2, junkBracket(String(whole.dropFirst().dropLast())) {
                t = (t as NSString).replacingCharacters(in: m.range, with: "")
            }
        }
        t = t.components(separatedBy: "|").flatMap { $0.components(separatedBy: "\u{FF5C}") }
            .map { cleanSegment($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }.joined(separator: " | ")
        t = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "-|\u{2013}\u{2014}:~ "))
        if t.count < 2 || t == orig { return nil }
        return t
    }

    struct Change: Identifiable { let id: Int64; let from: String; let to: String }

    private static let defaults = UserDefaults.standard
    static func saved() -> [Int64: [String]] { (defaults.dictionary(forKey: "music_clean") as? [String: [String]] ?? [:]).reduce(into: [:]) { if let k = Int64($1.key) { $0[k] = $1.value } } }
    static func savedManual() -> [Int64: [String]] { (defaults.dictionary(forKey: "music_clean_manual") as? [String: [String]] ?? [:]).reduce(into: [:]) { if let k = Int64($1.key) { $0[k] = $1.value } } }
    private static func store(_ m: [Int64: [String]], _ key: String) {
        defaults.set(Dictionary(uniqueKeysWithValues: m.map { (String($0.key), $0.value) }), forKey: key)
    }

    /// Only names that still match the file name are touched (a hand-renamed song is left alone).
    private static func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
    private static func untouched(_ s: Song) -> Bool { norm(s.title) == norm(s.url.deletingPathExtension().lastPathComponent) }

    static func plan(_ songs: [Song]) -> [Change] {
        songs.compactMap { s in untouched(s) ? clean(s.title).map { Change(id: s.id, from: s.title, to: $0) } : nil }
    }
    static func apply(_ changes: [Change]) {
        var m = saved()
        for c in changes { m[c.id] = [c.to, c.from] }
        store(m, "music_clean")
    }
    static func restoreAll() { defaults.removeObject(forKey: "music_clean") }
    static var count: Int { saved().count }

    static func originalTitle(_ s: Song) -> String { savedManual()[s.id]?[1] ?? saved()[s.id]?[1] ?? s.title }
    static func rename(_ s: Song, to name: String) {
        let orig = originalTitle(s)
        var m = savedManual()
        m[s.id] = nil
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty && n != orig { m[s.id] = [n, orig] }
        store(m, "music_clean_manual")
    }
    /// Applies saved clean names / manual names on top of the tag titles.
    static func displayTitle(_ s: Song, clean: [Int64: [String]], manual: [Int64: [String]]) -> String {
        if let m = manual[s.id], m[1] == s.title { return m[0] }
        if let c = clean[s.id], c[1] == s.title { return c[0] }
        return s.title
    }
}
