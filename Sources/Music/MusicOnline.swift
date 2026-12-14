import SwiftUI
import AVFoundation
import MediaPlayer
import UIKit

// MARK: - model

/// A song that lives on the internet. Stored whole (not just an id) so playlists and "recently played" work offline.
struct OnlineSong: Identifiable, Hashable, Codable {
    let id: String              // "<source>:<id>"
    var title: String
    var artist: String
    var artwork: String?
    var stream: String          // direct audio URL
    var source: String          // display name of where it came from
    var duration: Double

    static func == (a: OnlineSong, b: OnlineSong) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

// MARK: - sources

/// Where online songs are searched. Audius (full songs) and iTunes (30 s previews) are built in;
/// more can be added in Music → Settings → Online sources.
struct OnlineSource: Identifiable, Hashable {
    enum Kind { case audius, itunes, template, host }
    let id: String
    let name: String
    let kind: Kind
    let url: String

    static let audius = OnlineSource(id: "audius", name: "Audius", kind: .audius, url: "")
    static let itunes = OnlineSource(id: "itunes", name: "iTunes previews", kind: .itunes, url: "")

    static func make(_ u: String) -> OnlineSource {
        let isTemplate = u.contains("{q}") || u.contains("{query}")
        let probe = u.replacingOccurrences(of: "{query}", with: "x").replacingOccurrences(of: "{q}", with: "x")
        let host = URL(string: probe)?.host ?? u
        return OnlineSource(id: "c:" + u, name: host, kind: isTemplate ? .template : .host, url: u)
    }

    static func all(_ urls: [String]) -> [OnlineSource] { [audius, itunes] + urls.map { make($0) } }
}

actor AudiusHosts {
    static let shared = AudiusHosts()
    private var cached: String?
    func host() async -> String {
        if let cached { return cached }
        if let u = URL(string: "https://api.audius.co"),
           let root = await OnlineSearch.fetch(u) as? [String: Any],
           let list = root["data"] as? [String], let h = list.randomElement() {
            cached = h
            return h
        }
        return "https://discoveryprovider.audius.co"
    }
    func reset() { cached = nil }
}

enum OnlineSearch {
    /// Searches the given sources at once and mixes the answers so one source doesn't bury the others.
    static func merged(_ chosen: [OnlineSource], _ t: String) async -> [OnlineSong] {
        var lists = Array(repeating: [OnlineSong](), count: chosen.count)
        await withTaskGroup(of: (Int, [OnlineSong]).self) { g in
            for (i, s) in chosen.enumerated() { g.addTask { (i, await OnlineSearch.search(s, t)) } }
            for await (i, r) in g { lists[i] = r }
        }
        var out: [OnlineSong] = []
        var seen = Set<String>()
        var n = 0
        while out.count < 80, lists.contains(where: { n < $0.count }) {
            for l in lists where n < l.count { if seen.insert(l[n].id).inserted { out.append(l[n]) } }
            n += 1
        }
        return out
    }

    static func search(_ s: OnlineSource, _ q: String) async -> [OnlineSong] {
        switch s.kind {
        case .audius:
            var r = await audius(base: await AudiusHosts.shared.host(), q: q, name: s.name)
            if r.isEmpty {                      // that node may be down: ask for another one and try once more
                await AudiusHosts.shared.reset()
                r = await audius(base: await AudiusHosts.shared.host(), q: q, name: s.name)
            }
            return r
        case .itunes:
            return await itunes(q, name: s.name)
        case .host:
            var base = s.url.trimmingCharacters(in: .whitespaces)
            while base.hasSuffix("/") { base.removeLast() }
            return await audius(base: base, q: q, name: s.name)
        case .template:
            return await template(s, q)
        }
    }

    static func fetch(_ url: URL) async -> Any? {
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: r) else { return nil }
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    // Audius (and any Audius-compatible host)
    static func audius(base: String, q: String, name: String) async -> [OnlineSong] {
        guard var c = URLComponents(string: base + "/v1/tracks/search") else { return [] }
        c.queryItems = [URLQueryItem(name: "query", value: q), URLQueryItem(name: "app_name", value: "PU_IPAD"),
                        URLQueryItem(name: "limit", value: "30")]
        guard let u = c.url, let root = await fetch(u) as? [String: Any], let arr = root["data"] as? [[String: Any]] else { return [] }
        return arr.compactMap { t in
            guard let id = t["id"] as? String, let title = t["title"] as? String else { return nil }
            if (t["is_streamable"] as? Bool) == false { return nil }
            let artist = (t["user"] as? [String: Any])?["name"] as? String ?? ""
            let art = (t["artwork"] as? [String: Any]).flatMap { ($0["480x480"] ?? $0["150x150"] ?? $0["1000x1000"]) as? String }
            let dur = (t["duration"] as? NSNumber)?.doubleValue ?? 0
            return OnlineSong(id: "audius:" + id, title: title, artist: artist, artwork: art,
                              stream: "\(base)/v1/tracks/\(id)/stream?app_name=PU_IPAD", source: name, duration: dur)
        }
    }

    // iTunes Search (30 second previews)
    static func itunes(_ q: String, name: String) async -> [OnlineSong] {
        guard var c = URLComponents(string: "https://itunes.apple.com/search") else { return [] }
        c.queryItems = [URLQueryItem(name: "term", value: q), URLQueryItem(name: "media", value: "music"),
                        URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "limit", value: "25")]
        guard let u = c.url, let root = await fetch(u) as? [String: Any], let arr = root["results"] as? [[String: Any]] else { return [] }
        return arr.compactMap { t in
            guard let id = (t["trackId"] as? NSNumber)?.stringValue, let title = t["trackName"] as? String,
                  let prev = t["previewUrl"] as? String else { return nil }
            let art = (t["artworkUrl100"] as? String)?.replacingOccurrences(of: "100x100", with: "300x300")
            let ms = (t["trackTimeMillis"] as? NSNumber)?.doubleValue ?? 0
            return OnlineSong(id: "itunes:" + id, title: title, artist: t["artistName"] as? String ?? "", artwork: art,
                              stream: prev, source: name, duration: min(ms / 1000, 30))
        }
    }

    // A link with {q} in it that answers with JSON. We look for a list of tracks and pick out the usual field names.
    static func template(_ s: OnlineSource, _ q: String) async -> [OnlineSong] {
        let enc = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? q
        let link = s.url.replacingOccurrences(of: "{query}", with: enc).replacingOccurrences(of: "{q}", with: enc)
        guard let u = URL(string: link), let root = await fetch(u) else { return [] }
        var base = ""
        if let sc = u.scheme, let h = u.host { base = "\(sc)://\(h)" + (u.port.map { ":\($0)" } ?? "") }
        return parse(root, base: base, name: s.name)
    }

    private static let titleKeys = ["title", "name", "trackName", "song", "track"]
    private static let artistKeys = ["artist", "artistName", "artist.name", "user.name", "author", "uploader", "channel", "creator"]
    private static let streamKeys = ["stream_url", "streamUrl", "stream", "audio_url", "audioUrl", "audio", "previewUrl", "preview_url", "preview", "url", "src", "file", "link"]
    private static let artKeys = ["artwork", "artwork_url", "artworkUrl", "artworkUrl100", "image", "cover", "thumbnail", "thumb", "picture"]
    private static let durKeys = ["duration", "length", "trackTimeMillis", "duration_ms"]

    private static func lookup(_ d: [String: Any], _ keys: [String]) -> Any? {
        for k in keys {
            var cur: Any? = d
            for part in k.split(separator: ".") { cur = (cur as? [String: Any])?[String(part)] }
            if let c = cur, !(c is NSNull) { return c }
        }
        return nil
    }

    private static func string(_ v: Any?) -> String? {
        if let s = v as? String { return s.isEmpty ? nil : s }
        if let d = v as? [String: Any] { return d.values.compactMap { $0 as? String }.first { $0.hasPrefix("http") } }
        if let a = v as? [Any] { for x in a { if let s = string(x) { return s } } }
        return nil
    }

    private static func candidates(_ any: Any, depth: Int = 0) -> [[String: Any]] {
        if depth > 4 { return [] }
        if let a = any as? [[String: Any]], !a.isEmpty { return a }
        if let d = any as? [String: Any] {
            for k in ["data", "results", "tracks", "items", "songs", "entries", "result"] {
                if let v = d[k] { let r = candidates(v, depth: depth + 1); if !r.isEmpty { return r } }
            }
            for v in d.values { let r = candidates(v, depth: depth + 1); if !r.isEmpty { return r } }
        }
        return []
    }

    static func parse(_ root: Any, base: String, name: String) -> [OnlineSong] {
        candidates(root).compactMap { t in
            guard let title = string(lookup(t, titleKeys)) else { return nil }
            var stream = string(lookup(t, streamKeys))
            if stream == nil, let id = (t["id"] as? String) ?? (t["id"] as? NSNumber)?.stringValue, !base.isEmpty {
                stream = "\(base)/v1/tracks/\(id)/stream?app_name=PU_IPAD"      // Audius-style answer
            }
            guard var s = stream else { return nil }
            if !s.hasPrefix("http") { s = URL(string: s, relativeTo: URL(string: base))?.absoluteString ?? s }
            guard s.hasPrefix("http") else { return nil }
            var dur = (lookup(t, durKeys) as? NSNumber)?.doubleValue ?? 0
            if dur > 10_000 { dur /= 1000 }
            var art = string(lookup(t, artKeys))
            if let a = art, !a.hasPrefix("http") { art = URL(string: a, relativeTo: URL(string: base))?.absoluteString }
            return OnlineSong(id: "\(name):\(stableId(s))", title: title, artist: string(lookup(t, artistKeys)) ?? "",
                              artwork: art, stream: s, source: name, duration: dur)
        }
    }
}

// MARK: - online player

/// Streams online songs with AVPlayer. Kept apart from the offline engine; starting one pauses the other.
@MainActor
final class OnlinePlayer: ObservableObject {
    static let shared = OnlinePlayer()

    @Published private(set) var queue: [OnlineSong] = []
    @Published private(set) var index = 0
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    /// True from the moment an online song is started until the offline player (or Quit) takes over.
    @Published private(set) var active = false
    @Published var errorNote: String?
    @Published private(set) var duration: Double = 0
    @Published var shuffle = false
    @Published var repeatMode = 0                  // 0 off, 1 all, 2 one
    /// Seconds into the song; the Now playing page watches this (it changes 4x a second).
    let clock = PlaybackClock()
    private var unshuffled: [OnlineSong] = []
    private var timeObs: Any?

    weak var local: MusicPlayer?
    weak var settings: MusicSettings?

    private let player = AVPlayer()
    private var itemObs: NSKeyValueObservation?
    private var rateObs: NSKeyValueObservation?
    private var artwork: MPMediaItemArtwork?
    private var failures = 0

    var current: OnlineSong? { queue.indices.contains(index) ? queue[index] : nil }

    private init() {
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            Task { @MainActor in self?.tick(t) }
        }
        rateObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let s = p.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                self.playing = s != .paused
                self.loading = s == .waitingToPlayAtSpecifiedRate
                self.updateNowPlaying()
            }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            Task { @MainActor in
                guard let self, let item = n.object as? AVPlayerItem, item === self.player.currentItem else { return }
                self.ended()
            }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0) }
            Task { @MainActor in
                guard let self, self.active else { return }
                if type == .began { self.pause() }
                else if type == .ended, opts?.contains(.shouldResume) == true { self.resume() }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let why = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor in
                guard let self, self.active else { return }
                if why == .oldDeviceUnavailable { self.pause() }
            }
        }
    }

    func bind(local: MusicPlayer, settings: MusicSettings) { self.local = local; self.settings = settings }

    private func tick(_ t: CMTime) {
        guard active else { return }
        let s = t.seconds
        clock.position = s.isFinite ? max(s, 0) : 0
        let d = player.currentItem?.duration.seconds ?? 0
        let nd = (d.isFinite && d > 0) ? d : (current?.duration ?? 0)
        if abs(nd - duration) > 0.5 { duration = nd }
    }

    // MARK: transport

    func play(_ list: [OnlineSong], start: Int) {
        guard list.indices.contains(start) else { return }
        queue = list
        unshuffled = []
        failures = 0
        load(start)
        if shuffle { shuffleQueue() }
    }

    func playAt(_ i: Int) { if queue.indices.contains(i) && i != index { load(i) } }

    func removeAt(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        if queue.count == 1 { stop(); return }
        queue.remove(at: i)
        if i < index { index -= 1 }
        else if i == index { load(min(index, queue.count - 1)) }
    }

    private func shuffleQueue() {
        guard let cur = current else { return }
        unshuffled = queue
        var rest = queue
        rest.remove(at: index)
        rest.shuffle()
        queue = [cur] + rest
        index = 0
    }

    func toggleShuffle() {
        shuffle.toggle()
        if shuffle { shuffleQueue() }
        else if !unshuffled.isEmpty, let cur = current {
            queue = unshuffled
            index = queue.firstIndex(where: { $0.id == cur.id }) ?? 0
            unshuffled = []
        }
    }

    func cycleRepeat() { repeatMode = (repeatMode + 1) % 3 }
    func skip(by seconds: Int) { seek(to: clock.position + Double(seconds)) }

    private func load(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        let song = queue[i]
        clock.position = 0
        duration = song.duration
        guard let url = URL(string: song.stream) else { fail(song); return }
        local?.pause()
        active = true
        loading = true
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default)
        try? s.setActive(true)

        let item = AVPlayerItem(url: url)
        itemObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            let st = it.status
            Task { @MainActor in
                guard let self, self.player.currentItem === it else { return }
                if st == .failed { self.fail(song) }
                else if st == .readyToPlay { self.failures = 0; self.updateNowPlaying() }
            }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        settings?.pushRecent(song)
        artwork = nil
        updateNowPlaying()
        loadArtwork(song)
    }

    private func fail(_ song: OnlineSong) {
        failures += 1
        if failures < min(queue.count, 4), index + 1 < queue.count { load(index + 1); return }
        failures = 0
        player.pause()
        loading = false
        errorNote = "Couldn't play “\(song.title)”. The link may be down or not an audio stream."
    }

    private func ended() {
        if repeatMode == 2 { player.seek(to: .zero); player.play(); return }
        if index + 1 < queue.count { load(index + 1) }
        else if repeatMode == 1, !queue.isEmpty { load(0) }
        else { player.seek(to: .zero); player.pause(); updateNowPlaying() }
    }

    func pause() { player.pause() }
    func resume() { if active { player.play() } }
    func toggle() { playing ? pause() : resume() }
    func next() { if index + 1 < queue.count { load(index + 1) } else if !queue.isEmpty { load(0) } }
    func prev() {
        if player.currentTime().seconds > 3 { seek(to: 0); return }
        if index > 0 { load(index - 1) } else { seek(to: 0) }
    }
    func seek(to s: Double) {
        player.seek(to: CMTime(seconds: max(0, s), preferredTimescale: 600)) { [weak self] _ in Task { @MainActor in self?.updateNowPlaying() } }
    }

    func playNext(_ s: OnlineSong) {
        if !active || queue.isEmpty { play([s], start: 0); return }
        queue.insert(s, at: index + 1)
    }
    func addToQueue(_ s: OnlineSong) {
        if !active || queue.isEmpty { play([s], start: 0); return }
        queue.append(s)
    }

    func stop() {
        guard active else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemObs = nil
        queue = []; unshuffled = []; index = 0; playing = false; loading = false; active = false
        clock.position = 0; duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: lock screen

    private func loadArtwork(_ s: OnlineSong) {
        guard let a = s.artwork, let u = URL(string: a) else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: u), let img = UIImage(data: data) else { return }
            if current?.id == s.id {
                artwork = Self.makeArtwork(img)
                updateNowPlaying()
            }
        }
    }

    private nonisolated static func makeArtwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }

    private func updateNowPlaying() {
        guard active, let s = current else { return }
        let t = player.currentTime().seconds
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: s.title, MPMediaItemPropertyArtist: s.artist, MPMediaItemPropertyAlbumTitle: s.source,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: t.isFinite ? t : 0,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        let d = player.currentItem?.duration.seconds ?? 0
        if d.isFinite && d > 0 { info[MPMediaItemPropertyPlaybackDuration] = d } else if s.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = s.duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

// MARK: - views

struct OnlineThumb: View {
    let url: String?
    var size: CGFloat = 56
    var corner: CGFloat = 8

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hue: 0.62, saturation: 0.45, brightness: 0.40), Color(hue: 0.75, saturation: 0.55, brightness: 0.22)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note").font(.system(size: size / 2.4)).foregroundStyle(.white.opacity(0.55))
            if let s = url, let u = URL(string: s) {
                AsyncImage(url: u) { phase in
                    if let img = phase.image { img.resizable().aspectRatio(contentMode: .fill).frame(width: size, height: size).clipped() }
                    else { Color.clear }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

struct OnlineRow: View {
    let song: OnlineSong
    let list: [OnlineSong]
    let index: Int
    var playlist: String? = nil
    @EnvironmentObject var online: OnlinePlayer
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI

    var body: some View {
        let hot = online.active && online.current?.id == song.id
        HStack(spacing: 12) {
            OnlineThumb(url: song.artwork)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(.system(size: 17)).foregroundStyle(hot ? st.accentColor : .white).lineLimit(1)
                Text(song.artist.isEmpty ? song.source : "\(song.artist) · \(song.source)")
                    .font(.system(size: 14)).foregroundStyle(Color(hex: 0xB4B9C4)).lineLimit(1)
            }
            Spacer()
            if hot && online.loading { ProgressView().tint(.white) }
            Menu {
                Button("Play next") { online.playNext(song); ui.toast("Playing next") }
                Button("Add to queue") { online.addToQueue(song); ui.toast("Added to queue") }
                Button("Add to playlist") { ui.addToOnline = song }
                if let playlist { Button("Remove from playlist", role: .destructive) { st.removeFromOnlinePlaylist(playlist, song.id) } }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(.white.opacity(0.6)).frame(width: 48, height: 48)
            }
        }
        .padding(.leading, 12).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { online.play(list, start: index) }
    }
}

/// The "Online" tab: search the internet for songs and play them, with a recently played strip.
struct MorePage: View {
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var online: OnlinePlayer
    @EnvironmentObject var ui: MusicUI
    @State private var q = ""
    @State private var results: [OnlineSong] = []
    @State private var loading = false
    @State private var searched = false
    @State private var filter = "all"
    @State private var task: Task<Void, Never>?
    @State private var lastQuery = ""
    @FocusState private var focused: Bool

    private var searching: Bool { !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let sources = OnlineSource.all(st.onlineSources)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.5))
                TextField("Search songs online", text: $q)
                    .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search).onSubmit { run() }
                if !q.isEmpty {
                    Button { q = ""; results = []; searched = false; task?.cancel(); loading = false; lastQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
            .foregroundStyle(.white).padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
            .padding(.horizontal, 16).padding(.top, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("all", "All")
                    ForEach(sources) { chip($0.id, $0.name) }
                }.padding(.horizontal, 16).padding(.vertical, 10)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !searching && !st.onlineRecent.isEmpty { recent }
                    if loading && results.isEmpty {
                        HStack { Spacer(); ProgressView().tint(.white); Spacer() }.padding(24)
                    } else if !results.isEmpty {
                        HStack(spacing: 8) {
                            Text("RESULTS").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
                            if loading { ProgressView().controlSize(.mini).tint(.white) }
                        }.padding(.horizontal, 16).padding(.bottom, 4)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 8)], spacing: 0) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { i, s in OnlineRow(song: s, list: results, index: i) }
                        }
                    } else {
                        Text(searched ? "No results. Try another search or source."
                                      : "Search for a song to stream it. Add more places to search in Settings → Online sources.")
                            .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Color(hex: 0xB4B9C4))
                            .frame(maxWidth: .infinity).padding(28)
                    }
                    if searching && !st.onlineRecent.isEmpty { recent.padding(.top, 14) }
                }
                .padding(.bottom, 90)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: q) { _, v in schedule(v) }
        .onAppear { (q, results, searched, filter) = ui.onlineCache; lastQuery = searched ? q.trimmingCharacters(in: .whitespacesAndNewlines) : "" }
        .onDisappear { task?.cancel(); loading = false; ui.onlineCache = (q, results, searched && !results.isEmpty, filter) }
    }

    private func chip(_ id: String, _ title: String) -> some View {
        let sel = filter == id
        return Button { filter = id; if searched { run() } } label: {
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                .foregroundStyle(sel ? Color.black : .white)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Capsule().fill(sel ? st.accentColor : Color.white.opacity(0.10)))
        }
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("RECENTLY PLAYED").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
                Spacer()
                Button("Clear") { st.clearRecent() }.font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
            }.padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(st.onlineRecent.enumerated()), id: \.element.id) { i, s in
                        VStack(alignment: .leading, spacing: 4) {
                            OnlineThumb(url: s.artwork, size: 112, corner: 12)
                            Text(s.title).font(.system(size: 14, weight: .medium)).foregroundStyle(online.active && online.current?.id == s.id ? st.accentColor : .white).lineLimit(1)
                            Text(s.artist.isEmpty ? s.source : s.artist).font(.system(size: 12)).foregroundStyle(Color(hex: 0xB4B9C4)).lineLimit(1)
                        }
                        .frame(width: 112)
                        .contentShape(Rectangle())
                        .onTapGesture { online.play(st.onlineRecent, start: i) }
                        .contextMenu { Button("Add to playlist") { ui.addToOnline = s } }
                    }
                }.padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.05)))
        .padding(.horizontal, 12).padding(.bottom, 14)
    }

    /// Live search: waits a moment after the last key so the results follow the typing.
    private func schedule(_ v: String) {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == lastQuery { return }
        if t.isEmpty { task?.cancel(); results = []; searched = false; loading = false; lastQuery = ""; return }
        task?.cancel()
        loading = true
        task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            run(keepKeyboard: true)
        }
    }

    private func run(keepKeyboard: Bool = false) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        guard !t.isEmpty else { results = []; searched = false; loading = false; lastQuery = ""; return }
        if !keepKeyboard { focused = false }
        lastQuery = t
        loading = true; searched = true
        let chosen = OnlineSource.all(st.onlineSources).filter { filter == "all" || $0.id == filter }
        task = Task { @MainActor in
            let merged = await OnlineSearch.merged(chosen, t)
            if Task.isCancelled { return }
            results = merged
            loading = false
        }
    }
}

struct OnlineDetailScreen: View {
    let name: String
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var online: OnlinePlayer

    var body: some View {
        let list = st.onlinePlaylists[name] ?? []
        VStack(spacing: 0) {
            MusicTopBar(name)
            HStack(spacing: 12) {
                Button("Play") { online.play(list, start: 0) }.buttonStyle(.borderedProminent).disabled(list.isEmpty)
                Button("Shuffle") { online.play(list.shuffled(), start: 0) }.buttonStyle(.bordered).disabled(list.isEmpty)
                Spacer()
            }.padding(.horizontal, 16).padding(.vertical, 4)
            if list.isEmpty { EmptyNote("No online songs here yet.\nUse ⋯ → Add to playlist on any song in the Online tab.") }
            else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 8)], spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, s in OnlineRow(song: s, list: list, index: i, playlist: name) }
                    }.padding(.bottom, 80)
                }
            }
            MiniPlayer()
        }
    }
}

struct AddToOnlinePlaylistSheet: View {
    let song: OnlineSong
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button("New online playlist…") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ui.newOnlinePlaylistFor = .init(song: song) } }
                ForEach(st.onlinePlaylists.keys.sorted(), id: \.self) { n in
                    Button { st.addToOnlinePlaylist(n, song); ui.toast("Added to \(n)"); dismiss() } label: {
                        HStack { Image(systemName: "list.bullet"); Text(n) }
                    }
                }
            }
            .navigationTitle("Add to online playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .presentationDetents([.medium])
    }
}

/// Settings → Online sources: extra places to search for songs.
struct OnlineSourcesSheet: View {
    @EnvironmentObject var st: MusicSettings
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var testNote: String?
    @State private var testing = false

    private var trimmed: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") }

    var body: some View {
        NavigationStack {
            List {
                Text("Audius (full songs) and iTunes (30 s previews) are always available. Add more places to search below.\n\nA link with {q} in it, like https://example.com/search?q={q}, is asked for JSON and the tracks in the answer are played. A link without {q} is treated as an Audius-compatible server.")
                    .font(.footnote).foregroundStyle(.secondary)
                Section("Built in") {
                    Label("Audius", systemImage: "waveform")
                    Label("iTunes previews", systemImage: "music.note")
                }
                Section("Your sources") {
                    if st.onlineSources.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
                    ForEach(st.onlineSources, id: \.self) { s in Text(s).font(.footnote) }
                        .onDelete { st.onlineSources.remove(atOffsets: $0) }
                }
                Section("Add a source") {
                    TextField("https://…?q={q}", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    HStack {
                        Button("Test") { test() }.disabled(!valid || testing)
                        Spacer()
                        Button("Add") { st.addOnlineSource(trimmed); url = ""; testNote = nil }.disabled(!valid)
                    }.buttonStyle(.borderless)
                    if testing { ProgressView() }
                    if let testNote { Text(testNote).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Online sources").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func test() {
        testing = true; testNote = nil
        let src = OnlineSource.make(trimmed)
        Task { @MainActor in
            let r = await OnlineSearch.search(src, "love")
            testing = false
            testNote = r.isEmpty ? "No playable songs came back for “love”. Check the link." : "Found \(r.count) songs, e.g. “\(r[0].title)”."
        }
    }
}
