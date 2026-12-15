import SwiftUI

// MARK: - "Find the full song": other apps and your own library

enum FullVersion {
    /// Opens the same search in the other music apps (the iPad opens the app when it is installed).
    static func links(_ s: OnlineSong) -> [(name: String, url: URL)] {
        let q = "\(s.title) \(s.artist)".trimmingCharacters(in: .whitespaces)
        let enc = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? q
        let pairs: [(String, String)] = [
            ("YouTube Music", "https://music.youtube.com/search?q=" + enc),
            ("Spotify", "https://open.spotify.com/search/" + enc),
            ("Apple Music", "https://music.apple.com/search?term=" + enc),
        ]
        return pairs.compactMap { p in URL(string: p.1).map { (p.0, $0) } }
    }
}

/// A small "Full song" button for 30 second clips.
struct FullVersionButton: View {
    let song: OnlineSong
    @Environment(\.openURL) private var openURL
    var body: some View {
        Menu {
            Section("Open the full song in") {
                ForEach(FullVersion.links(song), id: \.name) { l in
                    Button(l.name) { openURL(l.url) }
                }
            }
        } label: {
            Text("Full song")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.16)))
        }
    }
}

enum LocalMatch {
    /// Songs you already have that match what was typed (all the typed words appear in the title or artist).
    static func find(_ query: String, in songs: [Song], limit: Int = 4) -> [Song] {
        let qt = OnlineSearch.tokens(query)
        if qt.isEmpty { return [] }
        var scored: [(Double, Song)] = []
        for s in songs {
            let st = OnlineSearch.tokens(s.title + " " + s.artist)
            if st.isEmpty { continue }
            let cover = Double(qt.intersection(st).count) / Double(qt.count)
            if cover < 0.99 { continue }
            let tight = Double(qt.intersection(st).count) / Double(st.count)
            scored.append((cover + tight, s))
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(limit).map { $0.1 }
    }
}

// MARK: - language / region search ("tamil songs", "hindi hits", "korean")

enum LangSearch {
    struct Intent { let language: String; let country: String; let extra: String }

    private static let langs: [String: (String, String)] = [
        "tamil": ("Tamil", "IN"), "kollywood": ("Tamil", "IN"),
        "hindi": ("Hindi", "IN"), "bollywood": ("Hindi", "IN"),
        "telugu": ("Telugu", "IN"), "tollywood": ("Telugu", "IN"),
        "malayalam": ("Malayalam", "IN"), "mollywood": ("Malayalam", "IN"),
        "kannada": ("Kannada", "IN"), "bengali": ("Bengali", "IN"), "marathi": ("Marathi", "IN"),
        "gujarati": ("Gujarati", "IN"), "punjabi": ("Punjabi", "IN"), "urdu": ("Urdu", "IN"),
        "english": ("English", "US"), "korean": ("Korean", "KR"), "kpop": ("Korean", "KR"),
        "japanese": ("Japanese", "JP"), "jpop": ("Japanese", "JP"), "chinese": ("Chinese", "CN"), "mandarin": ("Chinese", "CN"),
        "spanish": ("Spanish", "ES"), "french": ("French", "FR"), "german": ("German", "DE"),
        "italian": ("Italian", "IT"), "portuguese": ("Portuguese", "BR"), "arabic": ("Arabic", "SA"),
        "turkish": ("Turkish", "TR"), "russian": ("Russian", "RU"), "thai": ("Thai", "TH"), "indonesian": ("Indonesian", "ID"),
    ]
    private static let filler: Set<String> = ["song", "songs", "music", "hits", "hit", "top", "popular", "latest", "new", "best", "old",
                                              "album", "albums", "playlist", "playlists", "movie", "movies", "film", "films",
                                              "track", "tracks", "list", "of", "the", "and", "for", "in", "mix", "trending", "all"]

    /// A search that names a language (optionally with other words like "love" or "90s") asks for what is popular in it.
    static func intent(_ q: String) -> Intent? {
        let words = q.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard let key = words.first(where: { langs[$0] != nil }), let l = langs[key] else { return nil }
        let extra = words.filter { $0 != key && !filler.contains($0) }.joined(separator: " ")
        return Intent(language: l.0, country: l.1, extra: extra)
    }

    private static func get(_ term: String, entity: String, country: String, limit: Int) async -> [[String: Any]] {
        guard var c = URLComponents(string: "https://itunes.apple.com/search") else { return [] }
        c.queryItems = [URLQueryItem(name: "term", value: term), URLQueryItem(name: "media", value: "music"),
                        URLQueryItem(name: "entity", value: entity), URLQueryItem(name: "country", value: country),
                        URLQueryItem(name: "limit", value: String(limit))]
        guard let u = c.url, let root = await OnlineSearch.fetch(u) as? [String: Any] else { return [] }
        return root["results"] as? [[String: Any]] ?? []
    }

    private static func song(_ t: [String: Any]) -> OnlineSong? {
        guard let id = (t["trackId"] as? NSNumber)?.stringValue, let title = t["trackName"] as? String,
              let prev = t["previewUrl"] as? String else { return nil }
        let art = (t["artworkUrl100"] as? String)?.replacingOccurrences(of: "100x100", with: "300x300")
        let ms = (t["trackTimeMillis"] as? NSNumber)?.doubleValue ?? 0
        return OnlineSong(id: "itunes:" + id, title: title, artist: t["artistName"] as? String ?? "", artwork: art,
                          stream: prev, source: "iTunes previews", duration: min(ms / 1000, 30), preview: true)
    }

    /// Popular songs in that language (Apple lists them by popularity; these are 30 s clips).
    static func songs(_ i: Intent) async -> [OnlineSong] {
        let base = "\(i.language) \(i.extra)".trimmingCharacters(in: .whitespaces)
        let terms = ["\(base) songs", "\(base) hits", "\(base) top songs", "\(base) latest songs"]
        var lists = Array(repeating: [OnlineSong](), count: terms.count)
        await withTaskGroup(of: (Int, [OnlineSong]).self) { g in
            for (n, t) in terms.enumerated() {
                g.addTask { (n, await get(t, entity: "song", country: i.country, limit: 20).compactMap(song).filter { !AdFilter.isAd($0) && SecureStream.allowed($0.stream) }) }
            }
            for await (n, r) in g { lists[n] = r }
        }
        var out: [OnlineSong] = []
        var seen = Set<String>()
        var k = 0
        while out.count < 40, lists.contains(where: { k < $0.count }) {
            for l in lists where k < l.count { if seen.insert(l[k].id).inserted { out.append(l[k]) } }
            k += 1
        }
        return out
    }

    /// Albums and film soundtracks in that language.
    static func albums(_ i: Intent) async -> [OnlineCollection] {
        let base = "\(i.language) \(i.extra)".trimmingCharacters(in: .whitespaces)
        async let a = get("\(base) songs", entity: "album", country: i.country, limit: 12)
        async let b = get("\(base) movie soundtrack", entity: "album", country: i.country, limit: 12)
        var out: [OnlineCollection] = []
        var seen = Set<String>()
        for al in (await a) + (await b) {
            guard let cid = (al["collectionId"] as? NSNumber)?.stringValue, let name = al["collectionName"] as? String,
                  seen.insert(cid).inserted else { continue }
            let n = (al["trackCount"] as? NSNumber)?.intValue ?? 0
            let artist = al["artistName"] as? String ?? ""
            let art = (al["artworkUrl100"] as? String)?.replacingOccurrences(of: "100x100", with: "300x300")
            out.append(OnlineCollection(id: "album:" + cid, kind: .album, title: name,
                                        subtitle: artist.isEmpty ? "\(n) songs" : "\(artist) · \(n) songs",
                                        artwork: art, base: "itunes", rawId: cid))
        }
        return out
    }

    /// The songs of one album (30 s clips).
    static func albumTracks(_ id: String) async -> [OnlineSong] {
        guard let u = URL(string: "https://itunes.apple.com/lookup?id=\(id)&entity=song"),
              let root = await OnlineSearch.fetch(u) as? [String: Any], let arr = root["results"] as? [[String: Any]] else { return [] }
        return arr.compactMap(song).filter { !AdFilter.isAd($0) && SecureStream.allowed($0.stream) }
    }
}
