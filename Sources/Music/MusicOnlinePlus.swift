import SwiftUI
import UIKit

// MARK: - settings for the four playback extras

extension OnlinePrefs {
    /// When the queue runs out, similar songs are added and playing goes on.
    static var autoRadio: Bool {
        get { UserDefaults.standard.object(forKey: "music_auto_radio") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "music_auto_radio") }
    }
    /// Seconds of overlap between two songs (0 = off).
    static var crossfadeSecs: Int {
        get { UserDefaults.standard.integer(forKey: "music_crossfade") }
        set { UserDefaults.standard.set(max(0, min(newValue, 12)), forKey: "music_crossfade") }
    }
    /// A song played this many times is saved on the iPad by itself.
    static var autoSave: Bool {
        get { UserDefaults.standard.object(forKey: "music_autosave") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "music_autosave") }
    }
    static var autoSaveCount: Int {
        get { let v = UserDefaults.standard.integer(forKey: "music_autosave_count"); return v == 0 ? 3 : v }
        set { UserDefaults.standard.set(max(2, min(newValue, 10)), forKey: "music_autosave_count") }
    }
    static var autoSaveWifi: Bool {
        get { UserDefaults.standard.object(forKey: "music_autosave_wifi") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "music_autosave_wifi") }
    }
}

// MARK: - how often songs were played, and which saved songs were saved by themselves

enum PlayCounts {
    private static let key = "music_play_counts"
    private static func all() -> [String: Int] { (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:] }
    /// One more play of this song; returns how many there are now.
    @discardableResult static func bump(_ id: String) -> Int {
        var m = all()
        m[id, default: 0] += 1
        if m.count > 600 {                                   // keep the list small: forget the songs played least
            for (k, _) in m.sorted(by: { $0.value < $1.value }).prefix(100) where k != id { m[k] = nil }
        }
        UserDefaults.standard.set(m, forKey: key)
        return m[id] ?? 1
    }
}

@MainActor
enum AutoSaved {
    private static let key = "music_auto_saved"
    static var ids: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ id: String) {
        var l = ids.filter { $0 != id }
        l.append(id)
        UserDefaults.standard.set(l, forKey: key)
    }
    /// How many of them are still on the iPad, and how much room they take.
    static var summary: (count: Int, bytes: Int64) {
        let dl = OnlineDownloads.shared
        let have = ids.filter { dl.has($0) }
        return (have.count, have.reduce(Int64(0)) { $0 + dl.bytes($1) })
    }
    static func removeAll() {
        for id in ids { OnlineDownloads.shared.remove(id) }
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - auto radio: songs like the last one

@MainActor
enum OnlineRadio {
    /// What to look for: the artist when there is one, else the song's own words (a website song often has no artist).
    private static func query(for s: OnlineSong) -> String {
        let a = s.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty, a.lowercased() != s.source.lowercased() { return a }
        return s.title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func norm(_ t: String) -> String { Relevance.words(t).joined(separator: " ") }

    /// Songs like `song` from your sources (your websites too), without what is already in the queue or was added before.
    static func similar(to song: OnlineSong, queue: [OnlineSong], custom: [String], history: Set<String>, limit: Int = 15) async -> [OnlineSong] {
        let q = query(for: song)
        guard q.count >= 2 else { return [] }
        let sources = OnlineSource.all(custom).filter { $0.kind != .itunes }                 // iTunes only has 30 second clips
        if sources.isEmpty { return [] }
        let found = await OnlineSearch.merged(sources, q, natural: true).songs
        let ranked = Relevance.rank(found, q)
        let haveIds = Set(queue.map(\.id)).union(history)
        var haveTitles = Set(queue.map { norm($0.title) })
        var out: [OnlineSong] = []
        for s in ranked {
            if out.count >= limit { break }
            if s.isPreview || AdFilter.isAd(s) || haveIds.contains(s.id) || s.id.hasPrefix("local:") { continue }
            if s.duration > 0 && s.duration < 60 { continue }
            let n = norm(s.title)
            if n.isEmpty || haveTitles.contains(n) { continue }
            haveTitles.insert(n)
            out.append(s)
        }
        return out
    }
}

// MARK: - a pasted link from one of your websites

enum LinkImport {
    static let songTitle = "Song from link"
    static let playlistTitle = "Playlist from link"

    struct Link {
        enum Kind { case song, playlist, unknown }
        var url: String
        var site: WebSite
        var kind: Kind
    }

    static func looksLikeLink(_ t: String) -> Bool {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return s.hasPrefix("http://") || s.hasPrefix("https://")
    }

    /// A link to one of your websites (https only), and what it most likely is.
    static func parse(_ text: String, sites: [WebSite]) -> Link? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.lowercased().hasPrefix("https://"), !t.contains(" "), let u = URL(string: t), let h = u.host?.lowercased(), !h.isEmpty,
              SecureStream.allowed(t) else { return nil }
        guard let site = sites.first(where: { s in
            let sh = s.host
            return !sh.isEmpty && (h == sh || h.hasSuffix("." + sh) || sh.hasSuffix("." + h))
        }) else { return nil }
        let comps = u.pathComponents.map { $0.lowercased() }
        let names = (URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { $0.name.lowercased() }
        let listWords: Set<String> = ["playlist", "playlists", "pl", "p", "album", "albums", "mix", "mixes", "collection", "list"]
        let songWords: Set<String> = ["watch", "track", "song", "v"]
        let isList = comps.contains(where: { listWords.contains($0) }) || names.contains("list")
        let isSong = comps.contains(where: { songWords.contains($0) }) || names.contains("v")
        let kind: Link.Kind = (isList && isSong) ? .unknown : (isList ? .playlist : (isSong ? .song : .unknown))
        return Link(url: t, site: site, kind: kind)
    }

    /// A page title as a song or playlist name: "Name | Site" and "Name - Site" lose the site part.
    static func clean(_ raw: String, site: String?) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: " | ") { t = String(t[..<r.lowerBound]) }
        if let site, !site.isEmpty, let r = t.range(of: " - " + site, options: [.caseInsensitive, .backwards]) { t = String(t[..<r.lowerBound]) }
        return String(t.prefix(120)).trimmingCharacters(in: .whitespaces)
    }

    static func collection(_ l: Link) -> OnlineCollection {
        OnlineCollection(id: "webpl:\(l.site.id):" + WebText.fnv(l.url), kind: .playlist, title: playlistTitle,
                         subtitle: l.site.name + " · link", artwork: nil, base: l.url, rawId: l.site.id)
    }

    static func song(_ l: Link) -> OnlineSong {
        OnlineSong(id: "web:\(l.site.id):" + WebText.fnv(l.url), title: songTitle, artist: l.site.name, artwork: nil,
                   stream: WebRef(url: l.url).encode(), source: l.site.name, duration: 0)
    }
}

// MARK: - the settings card

struct PlaybackCard: View {
    @EnvironmentObject var st: MusicSettings
    @State private var rev = 0
    @State private var confirmClear = false

    private func note(_ t: String) -> some View { Text(t).font(.system(size: 12)).foregroundStyle(Color(hex: 0xB4B9C4)) }

    var body: some View {
        let _ = rev
        let saved = AutoSaved.summary
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Auto radio", isOn: Binding(get: { OnlinePrefs.autoRadio }, set: { OnlinePrefs.autoRadio = $0; rev += 1 })).tint(st.accentColor)
            note("When the queue ends, songs like the last one (same artist, or the same words) are found in your sources and your websites and added, so the music goes on.")
            Divider().overlay(Color.white.opacity(0.1))
            Stepper(value: Binding(get: { OnlinePrefs.crossfadeSecs }, set: { OnlinePrefs.crossfadeSecs = $0; rev += 1 }), in: 0...12) {
                Text(OnlinePrefs.crossfadeSecs == 0 ? "Crossfade: off" : "Crossfade: \(OnlinePrefs.crossfadeSecs) s")
            }
            note("The next song fades in while the last seconds of this one fade out. It works between songs of your websites that the app has already made ready (not for pages the website plays itself).")
            Divider().overlay(Color.white.opacity(0.1))
            Toggle("Save favourites on this iPad", isOn: Binding(get: { OnlinePrefs.autoSave }, set: { OnlinePrefs.autoSave = $0; rev += 1 })).tint(st.accentColor)
            if OnlinePrefs.autoSave {
                Stepper(value: Binding(get: { OnlinePrefs.autoSaveCount }, set: { OnlinePrefs.autoSaveCount = $0; rev += 1 }), in: 2...10) {
                    Text("After \(OnlinePrefs.autoSaveCount) plays")
                }
                Toggle("Only on Wi-Fi", isOn: Binding(get: { OnlinePrefs.autoSaveWifi }, set: { OnlinePrefs.autoSaveWifi = $0; rev += 1 })).tint(st.accentColor)
            }
            note("A song you listened to for a while that many times is saved by itself, so it plays without the internet and never depends on a link that can expire.")
            if saved.count > 0 {
                Button(role: .destructive) { confirmClear = true } label: {
                    Label("Remove the \(saved.count) song\(saved.count == 1 ? "" : "s") saved by themselves (\(OnlineDownloads.sizeText(saved.bytes)))", systemImage: "trash")
                }.font(.footnote)
            }
        }
        .confirmationDialog("Remove the songs that were saved by themselves?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove them", role: .destructive) { AutoSaved.removeAll(); rev += 1 }
            Button("Keep them", role: .cancel) {}
        }
    }
}
