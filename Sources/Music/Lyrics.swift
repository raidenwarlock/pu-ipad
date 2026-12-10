import Foundation
import AVFoundation

struct LyricLine: Identifiable { let id = UUID(); let timeMs: Int; let text: String }

enum LyricsState {
    case loading
    case none
    case found(lines: [LyricLine], synced: Bool)
}

struct LyricCandidate: Identifiable {
    let id = UUID()
    let title: String, artist: String, durationSec: Int, synced: Bool, text: String, preview: String
}

/// Lyrics: a .lrc next to the song, then lyrics saved from the web (LRCLIB or your own sources), cached on the device.
enum Lyrics {
    private static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("lyrics")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static func cacheFile(_ s: Song) -> URL { dir.appendingPathComponent("\(s.id).lrc") }
    private static func missFile(_ s: Song) -> URL { dir.appendingPathComponent("\(s.id).miss") }

    static func sidecar(_ s: Song) -> URL? {
        let u = s.url.deletingPathExtension().appendingPathExtension("lrc")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    // MARK: parsing

    private static let ts = try! NSRegularExpression(pattern: "\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]")
    private static let tag = try! NSRegularExpression(pattern: "^\\[[A-Za-z]+:.*\\]$")

    static func parse(_ raw: String) -> LyricsState {
        var offset = 0
        var timed: [LyricLine] = []
        var plain: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { continue }
            if l.lowercased().hasPrefix("[offset:") {
                let v = l.dropFirst(8).trimmingCharacters(in: CharacterSet(charactersIn: "] "))
                offset = Int(v) ?? 0
                continue
            }
            let ns = l as NSString
            let ms = ts.matches(in: l, range: NSRange(location: 0, length: ns.length))
            if ms.isEmpty {
                if tag.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) == nil { plain.append(l) }
                continue
            }
            let last = ms[ms.count - 1]
            let text = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            for m in ms {
                let mm = Int(ns.substring(with: m.range(at: 1))) ?? 0
                let ss = Int(ns.substring(with: m.range(at: 2))) ?? 0
                var frac = 0
                if m.range(at: 3).location != NSNotFound {
                    let f = ns.substring(with: m.range(at: 3)).padding(toLength: 3, withPad: "0", startingAt: 0)
                    frac = Int(f.prefix(3)) ?? 0
                }
                timed.append(LyricLine(timeMs: max(0, mm * 60_000 + ss * 1000 + frac - offset), text: text))
            }
        }
        if !timed.isEmpty { return .found(lines: timed.sorted { $0.timeMs < $1.timeMs }, synced: true) }
        if !plain.isEmpty { return .found(lines: plain.map { LyricLine(timeMs: -1, text: $0) }, synced: false) }
        return .none
    }

    /// Index of the line being sung at posMs (-1 before the first line).
    static func currentIndex(_ lines: [LyricLine], _ posMs: Int) -> Int {
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].timeMs <= posMs { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    // MARK: loading

    static func load(_ s: Song, sources: [String]) async -> LyricsState {
        if let u = sidecar(s), let t = try? String(contentsOf: u, encoding: .utf8) {
            let p = parse(t); if case .none = p {} else { return p }
        }
        if let t = try? String(contentsOf: cacheFile(s), encoding: .utf8) {
            let p = parse(t); if case .none = p {} else { return p }
        }
        if let t = await embedded(s) {
            let p = parse(t); if case .none = p {} else { return p }
        }
        if FileManager.default.fileExists(atPath: missFile(s).path) { return .none }
        if let t = await fetchAny(s, sources: sources) {
            try? t.write(to: cacheFile(s), atomically: true, encoding: .utf8)
            return parse(t)
        }
        try? "x".write(to: missFile(s), atomically: true, encoding: .utf8)
        return .none
    }

    private static func embedded(_ s: Song) async -> String? {
        let a = AVURLAsset(url: s.url)
        guard let items = try? await a.load(.metadata) else { return nil }
        for it in items where it.identifier == .id3MetadataUnsynchronizedLyric || it.identifier == .iTunesMetadataLyrics {
            if let v = try? await it.load(.stringValue), !v.isEmpty { return v }
        }
        return nil
    }

    /// A plain-text version only counts as a placeholder: look for a timed one in the background.
    static func upgrade(_ s: Song, sources: [String]) async -> LyricsState? {
        guard let t = await fetchAny(s, sources: sources) else { return nil }
        if case .found(_, let synced) = parse(t), synced {
            try? t.write(to: cacheFile(s), atomically: true, encoding: .utf8)
            return parse(t)
        }
        return nil
    }

    static func apply(_ s: Song, text: String) -> Bool {
        do { try text.write(to: cacheFile(s), atomically: true, encoding: .utf8); try? FileManager.default.removeItem(at: missFile(s)); return true }
        catch { return false }
    }

    static func remove(_ s: Song) -> Bool {
        try? FileManager.default.removeItem(at: cacheFile(s))
        try? "x".write(to: missFile(s), atomically: true, encoding: .utf8)
        return true
    }

    // delay (per song, ms)
    static func delay(for id: Int64) -> Int { UserDefaults.standard.integer(forKey: "lyric_delay_\(id)") }
    static func setDelay(_ id: Int64, _ ms: Int) { UserDefaults.standard.set(ms, forKey: "lyric_delay_\(id)") }

    // MARK: network

    private static func http(_ url: String) async -> Data? {
        guard let u = URL(string: url) else { return nil }
        var r = URLRequest(url: u); r.timeoutInterval = 10
        r.setValue("probably-useless-ipad/1.0", forHTTPHeaderField: "User-Agent")
        guard let (d, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    private static func q(_ v: String) -> String { v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))) ?? v }

    private static func guesses(_ s: Song) -> [(artist: String, track: String)] {
        let title = TitleCleaner.clean(s.title) ?? s.title
        var out: [(artist: String, track: String)] = []
        let artist = s.artist == "Unknown artist" ? "" : s.artist
        if !artist.isEmpty { out.append((artist, title)) }
        let parts = title.components(separatedBy: " - ")
        if parts.count >= 2 {
            out.append((parts[0].trimmingCharacters(in: .whitespaces), parts[1...].joined(separator: " - ").trimmingCharacters(in: .whitespaces)))
        }
        if out.isEmpty { out.append(("", title)) }
        return out
    }

    private static func pick(_ o: [String: Any]) -> String? {
        if let s = o["syncedLyrics"] as? String, !s.isEmpty { return s }
        if let p = o["plainLyrics"] as? String, !p.isEmpty { return p }
        return nil
    }

    private static func fetchAny(_ s: Song, sources: [String]) async -> String? {
        let dur = Int(s.duration)
        for g in guesses(s).filter({ !$0.artist.isEmpty }).prefix(3) {
            let url = "https://lrclib.net/api/get?track_name=\(q(g.track))&artist_name=\(q(g.artist))" + (dur > 0 ? "&duration=\(dur)" : "")
            if let d = await http(url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let t = pick(o) { return t }
        }
        // search, accepting only results whose length is close
        for g in guesses(s).prefix(3) {
            let url = "https://lrclib.net/api/search?q=\(q((g.artist + " " + g.track).trimmingCharacters(in: .whitespaces)))"
            guard let d = await http(url), let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { continue }
            var best: (Int, String)?
            for o in arr {
                guard let t = pick(o) else { continue }
                let od = Int((o["duration"] as? Double) ?? 0)
                let diff = dur > 0 ? abs(od - dur) : 0
                if dur > 0 && diff > 8 { continue }
                let synced = !(o["syncedLyrics"] as? String ?? "").isEmpty
                let score = diff * 2 + (synced ? 0 : 15)
                if best == nil || score < best!.0 { best = (score, t) }
            }
            if let b = best { return b.1 }
        }
        // the person's own sources: links with {title} {artist} {query}
        let title = (TitleCleaner.clean(s.title) ?? s.title)
        for src in sources {
            let url = src.replacingOccurrences(of: "{title}", with: q(title))
                .replacingOccurrences(of: "{artist}", with: q(s.artist))
                .replacingOccurrences(of: "{query}", with: q(title + " " + s.artist))
            if let d = await http(url), let t = String(data: d, encoding: .utf8), case .found = parse(t) { return t }
        }
        return nil
    }

    static func candidates(_ s: Song) async -> [LyricCandidate] {
        var out: [LyricCandidate] = []
        for g in guesses(s).prefix(3) {
            let url = "https://lrclib.net/api/search?q=\(q((g.artist + " " + g.track).trimmingCharacters(in: .whitespaces)))"
            guard let d = await http(url), let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { continue }
            for o in arr.prefix(12) {
                guard let t = pick(o) else { continue }
                let synced = !(o["syncedLyrics"] as? String ?? "").isEmpty
                let first = t.components(separatedBy: .newlines).first(where: { !$0.hasPrefix("[") || $0.count > 12 }) ?? ""
                out.append(LyricCandidate(title: o["trackName"] as? String ?? "", artist: o["artistName"] as? String ?? "",
                                          durationSec: Int((o["duration"] as? Double) ?? 0), synced: synced, text: t,
                                          preview: String(first.prefix(60))))
            }
            if !out.isEmpty { break }
        }
        return out
    }
}
