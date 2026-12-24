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
    var preview: Bool? = nil    // true for a 30 second clip, not the whole song
    var isPreview: Bool { preview == true }

    static func == (a: OnlineSong, b: OnlineSong) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

// MARK: - sources

/// Where online songs are searched. Audius (full songs) and iTunes (30 s previews) are built in;
/// more can be added in Music → Settings → Online sources.
struct OnlineSource: Identifiable, Hashable {
    enum Kind { case audius, itunes, archive, ccmixter, jamendo, template, host, web }
    let id: String
    let name: String
    let kind: Kind
    let url: String

    static let audius = OnlineSource(id: "audius", name: "Audius", kind: .audius, url: "")
    static let itunes = OnlineSource(id: "itunes", name: "iTunes previews", kind: .itunes, url: "")
    static let archive = OnlineSource(id: "archive", name: "Internet Archive", kind: .archive, url: "")
    static let ccmixter = OnlineSource(id: "ccmixter", name: "ccMixter", kind: .ccmixter, url: "")
    static let jamendo = OnlineSource(id: "jamendo", name: "Jamendo", kind: .jamendo, url: "")

    /// A website of your own, searched and played through the hidden browser (see MusicWebSource.swift).
    static func web(_ site: WebSite) -> OnlineSource { OnlineSource(id: "web:" + site.id, name: site.name, kind: .web, url: site.home) }

    static func make(_ u: String) -> OnlineSource {
        let isTemplate = u.contains("{q}") || u.contains("{query}")
        let probe = u.replacingOccurrences(of: "{query}", with: "x").replacingOccurrences(of: "{q}", with: "x")
        let host = URL(string: probe)?.host ?? u
        return OnlineSource(id: "c:" + u, name: host, kind: isTemplate ? .template : .host, url: u)
    }

    static func all(_ urls: [String]) -> [OnlineSource] {
        var out: [OnlineSource] = OnlinePrefs.webSites.map { web($0) }          // your own websites come first
        if OnlinePrefs.enabled("audius") { out.append(audius) }
        if OnlinePrefs.enabled("archive") { out.append(archive) }
        if OnlinePrefs.enabled("ccmixter") { out.append(ccmixter) }
        if OnlinePrefs.enabled("jamendo"), !OnlinePrefs.jamendoId.isEmpty { out.append(jamendo) }
        if OnlinePrefs.enabled("itunes") { out.append(itunes) }
        return out + urls.map { make($0) }
    }
}

/// Which built-in places are searched, kept in UserDefaults so the search page and the settings sheet agree.
enum OnlinePrefs {
    static let presets: [(id: String, name: String, note: String)] = [
        ("audius", "Audius", "Full songs from independent artists."),
        ("archive", "Internet Archive", "Full tracks: free and public-domain music, old recordings, live shows."),
        ("ccmixter", "ccMixter", "Full tracks: free Creative Commons remixes and songs."),
        ("jamendo", "Jamendo", "Full tracks from independent artists. Needs a free client ID from developer.jamendo.com."),
        ("itunes", "iTunes previews", "30 second clips only. Handy for finding a song's name; the full song is looked up in the sources above when you play it."),
    ]
    static func key(_ id: String) -> String { "music_preset_" + id }
    static func enabled(_ id: String) -> Bool {
        if let v = UserDefaults.standard.object(forKey: key(id)) as? Bool { return v }
        return id != "jamendo"
    }
    static func set(_ id: String, _ on: Bool) { UserDefaults.standard.set(on, forKey: key(id)) }
    static var jamendoId: String {
        get { UserDefaults.standard.string(forKey: "music_jamendo_id") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "music_jamendo_id") }
    }
    static var secure: Bool {
        get { UserDefaults.standard.object(forKey: "music_secure") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "music_secure") }
    }
    static var adBlock: Bool {
        get { UserDefaults.standard.object(forKey: "music_adblock") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "music_adblock") }
    }

    /// Websites added as sources (searched and played through the hidden browser).
    static var webSites: [WebSite] {
        get {
            guard let d = UserDefaults.standard.data(forKey: "music_web_sites"), let l = try? JSONDecoder().decode([WebSite].self, from: d) else { return [] }
            return l
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "music_web_sites") }
    }
    static func addWebSite(_ w: WebSite) { webSites = webSites.filter { $0.id != w.id } + [w] }
    static func removeWebSite(_ id: String) { webSites = webSites.filter { $0.id != id } }

    /// Website songs: true = the app only reads the audio address from the page and plays it itself (keeps going with the screen off, and the
    /// lock screen controls work as for any song); false = the website's own page plays them. If the app cannot play an address it falls back to the page.
    /// The picture quality of website videos: "max" (the highest the site offers) or one of the site's labels such as "720p".
    static var webQuality: String {
        get { UserDefaults.standard.string(forKey: "music_web_quality") ?? "max" }
        set { UserDefaults.standard.set(newValue, forKey: "music_web_quality") }
    }

    static var webNative: Bool {
        get { UserDefaults.standard.object(forKey: "music_web_native") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "music_web_native") }
    }
}

/// Protection for everything the online tab loads: HTTPS only, no links into your own network, no cookies, no cache,
/// size limits on answers, and a look at each link before it is played.
enum SecureStream {
    static var on: Bool { OnlinePrefs.secure }

    /// Addresses that point at this iPad or at the local network (a bad source could use them to probe it).
    static func privateHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".localhost") || h.hasSuffix(".internal") || h.hasSuffix(".lan") || h.hasSuffix(".home") { return true }
        if h.contains(":") { return true }                          // IPv6 address written out
        let bits = h.split(separator: ".")
        if bits.count == 4, bits.allSatisfy({ Int($0) != nil }) {   // IPv4 address written out
            let n = bits.compactMap { Int($0) }
            let a = n[0], b = n[1]
            if a == 0 || a == 10 || a == 127 || a >= 224 { return true }
            if a == 169 && b == 254 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 192 && b == 168 { return true }
            if a == 100 && (64...127).contains(b) { return true }
        }
        return false
    }

    static func allowed(_ u: URL) -> Bool {
        guard on else { return true }
        guard u.scheme?.lowercased() == "https", let host = u.host, !host.isEmpty, u.user == nil, u.password == nil else { return false }
        return !privateHost(host)
    }

    static func allowed(_ s: String?) -> Bool {
        guard let s, let u = URL(string: s) else { return false }
        return allowed(u)
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let u = request.url, SecureStream.allowed(u) { completionHandler(request) } else { completionHandler(nil) }
        }
    }

    /// No cookies, no cache, TLS 1.2 or newer, and a redirect to an unsafe address is refused.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) PU-Music"]
        return URLSession(configuration: c, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    enum Verdict { case ok, blocked(String) }

    private static let notAudio = ["text/html", "application/json", "text/javascript", "application/javascript", "application/xml", "image/",
                                   "application/zip", "application/x-msdownload", "application/vnd.android.package-archive", "application/x-sh"]

    /// Reads only the headers of the link: where it really ends up, and whether it is audio.
    static func check(_ url: URL) async -> Verdict {
        var r = URLRequest(url: url, timeoutInterval: 8)
        r.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        r.setValue("audio/*, */*;q=0.5", forHTTPHeaderField: "Accept")
        guard let (bytes, resp) = try? await session.bytes(for: r), let h = resp as? HTTPURLResponse else { return .ok }   // can't tell: let the player try
        bytes.task.cancel()
        if let fin = h.url, !allowed(fin) { return .blocked("Blocked a song whose link was sent somewhere unsafe.") }
        let type = (h.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if notAudio.contains(where: { type.hasPrefix($0) }) { return .blocked("Blocked a link that isn't audio.") }
        return .ok
    }
}

/// A safety net: drops results that are adverts, sponsored clips or served from ad networks.
enum AdFilter {
    private static let badHosts = ["doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.", "adsrvr.org", "adnxs.com",
                                   "moatads.com", "scorecardresearch.com", "spotxchange.com", "adswizz.com", "advertising.com", "pubmatic.com",
                                   "rubiconproject.com", "criteo.", "taboola.", "outbrain.", "smaato.", "inmobi.", "applovin.", "unityads.",
                                   "admob.", "adcolony.", "adform.net", "tritondigital.com/ads", "ads.", "adserver.",
                                   "imasdk.", "pubads.", "2mdn.net", "serving-sys.com", "fwmrm.net", "freewheel.", "springserve.", "adsafeprotected.com",
                                   "amazon-adsystem.com", "openx.net", "casalemedia.com", "innovid.com", "tubemogul.com", "teads.tv", "bidswitch.net",
                                   "smartadserver.", "yieldmo.com", "triplelift.com", "sharethrough.com", "lijit.com"]
    private static let flagKeys = ["ad", "is_ad", "isAd", "advertisement", "is_advertisement", "sponsored", "is_sponsored", "promoted", "is_promoted"]

    /// The same lists, for the hidden browser's own request blocking (see WebEngine).
    static var networkHosts: [String] { badHosts.filter { $0 != "ads." } }
    static let pathWords = ["ads", "ad", "adserver", "adservice", "adserving", "advert", "adverts", "advertisement", "advertising", "pagead",
                            "preroll", "pre-roll", "midroll", "mid-roll", "postroll", "post-roll", "adbreak", "ad-break", "ad_break"]
    static let queryKeys = ["adid", "ad_id", "adunit", "ad_unit", "adtype", "ad_type", "adbreak", "ad_break", "adformat", "ad_slot"]

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// Paths and parameters that only adverts use (matched per path segment, so "uploads/" is fine).
    private static let adPath = rx(#"(^|/)(ads?|adserver|adservice|adserving|advert|adverts|advertisement|advertising|pagead|preroll|pre-roll|midroll|mid-roll|postroll|post-roll|adbreak|ad-break|ad_break)(/|\.|-|_|$)"#)
    private static let adQuery = rx(#"(^|&)(adid|ad_id|adunit|ad_unit|adtype|ad_type|adbreak|ad_break|adformat|ad_slot)="#)
    /// "Ad", "Sponsored", "Advertisement" … standing as its own word anywhere in a title: "[Ad] Song", "Song (Sponsored)", "Intro - Ad". "Ad Astra" is not caught.
    private static let adMarker = rx(#"(^|[\s\[({|:\-–—])(ad|ads|advert|advertisement|sponsored|promoted)\s*([\])}|:\-–—]|$)"#)

    /// A request of a page: an advert when its path or parameters are an ad call, even if it comes from the site itself.
    static func adRequest(path: String?, query: String?) -> Bool {
        (path.map { has(adPath, $0) } ?? false) || (query.map { has(adQuery, $0) } ?? false)
    }

    static func rawFlag(_ d: [String: Any]) -> Bool {
        for k in flagKeys {
            if let b = d[k] as? Bool, b { return true }
            if let n = d[k] as? NSNumber, n.intValue == 1, !(d[k] is Bool) { return true }
        }
        for k in ["type", "kind", "category"] {
            if let t = (d[k] as? String)?.lowercased(), ["ad", "ads", "advert", "advertisement", "sponsored", "promo"].contains(t) { return true }
        }
        return false
    }

    /// A host that belongs to an ad network. ("ads." only counts at the start of a name part, so "uploads.example.com" is fine.)
    static func blockedHost(_ h: String) -> Bool {
        let host = h.lowercased()
        return badHosts.contains { b in b == "ads." ? (host.hasPrefix("ads.") || host.contains(".ads.")) : host.contains(b) }
    }

    static func isAd(_ s: OnlineSong) -> Bool {
        guard OnlinePrefs.adBlock else { return false }
        let title = s.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = s.artist.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // an advert marker ANYWHERE in the title or artist (not only at the start), also for your own website
        if has(adMarker, title) || has(adMarker, artist) { return true }
        if s.id.hasPrefix("web:") { return false }                      // the rest of the checks do not apply to your own website
        for p in ["ad:", "ad -", "[ad]", "(ad)", "advertisement", "advert ", "sponsored", "promoted", "commercial break", "ad break"] where title.hasPrefix(p) { return true }
        if ["ad", "ads", "advert", "advertisement"].contains(title) { return true }
        if ["advertisement", "advertising", "sponsored", "ads", "advert"].contains(artist) { return true }
        if let u = URL(string: s.stream) {
            let host = (u.host ?? "").lowercased()
            if blockedHost(host) { return true }
            let path = u.path.lowercased()
            if path.contains("/ads/") || path.contains("/adserver/") || path.contains("/advert") { return true }
            let q = (u.query ?? "").lowercased()
            if q.contains("adid=") || q.contains("ad_id=") || q.contains("adunit=") { return true }
            if adRequest(path: u.path, query: u.query) { return true }
        }
        if s.duration > 0, s.duration < 45, !s.isPreview {
            for w in ["promo", "trailer", "commercial", "sponsor"] where title.contains(w) { return true }
        }
        return false
    }
}

/// An artist or an online playlist found by a search.
struct OnlineCollection: Identifiable, Hashable {
    enum Kind { case playlist, artist, album }
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let artwork: String?
    let base: String
    let rawId: String
}

actor AudiusHosts {
    static let shared = AudiusHosts()
    private var cached: String?
    func host() async -> String {
        if let cached { return cached }
        if let u = URL(string: "https://api.audius.co"),
           let root = await OnlineSearch.fetch(u) as? [String: Any],
           let list = (root["data"] as? [String])?.filter({ SecureStream.allowed($0) }), let h = list.randomElement() {
            cached = h
            return h
        }
        return "https://discoveryprovider.audius.co"
    }
    func reset() { cached = nil }
}

enum OnlineSearch {
    /// Searches the given sources at once and mixes the answers so one source doesn't bury the others.
    /// With `natural` the order is the best of each source first (the Online tab then puts the final order on it with `Relevance.rank`).
    /// Every source asked at once. Each of your websites opens its own hidden page; at most `WebEngine.maxTabs` are open together and
    /// any more websites wait for a free page (the next batch).
    static func searchAll(_ sources: [OnlineSource], _ q: String) async -> [[OnlineSong]] {
        var lists = Array(repeating: [OnlineSong](), count: sources.count)
        await withTaskGroup(of: (Int, [OnlineSong]).self) { g in
            for (i, s) in sources.enumerated() { g.addTask { (i, await OnlineSearch.searchAny(s, q)) } }
            for await (i, r) in g { lists[i] = r }
        }
        return lists
    }

    static func merged(_ chosen: [OnlineSource], _ t: String, natural: Bool = false) async -> (songs: [OnlineSong], hidden: Int) {
        let lists = await searchAll(chosen, t)
        var out: [OnlineSong] = []
        var seen = Set<String>()
        var n = 0
        var hidden = 0
        while out.count < (natural ? 120 : 80), lists.contains(where: { n < $0.count }) {
            for l in lists where n < l.count {
                if AdFilter.isAd(l[n]) { hidden += 1; continue }
                if !SecureStream.allowed(l[n].stream) { continue }
                if !seen.insert(l[n].id).inserted { continue }
                // the same song from another source: keep the better copy, at the place of the first one
                if let j = out.firstIndex(where: { sameSong($0, l[n]) }) {
                    if quality(l[n]) > quality(out[j]) { out[j] = l[n] }
                } else {
                    out.append(l[n])
                }
            }
            n += 1
        }
        if natural { return (out, hidden) }
        // clips that survived (no full copy anywhere) go to the end
        return (out.filter { !$0.isPreview } + out.filter { $0.isPreview }, hidden)
    }

    private static let variantWords = ["live", "remix", "acoustic", "instrumental", "cover", "karaoke", "slowed", "reverb", "sped", "demo", "mashup", "edit", "version"]
    private static func variant(_ t: String) -> Set<String> {
        let l = t.lowercased()
        return Set(variantWords.filter { l.contains($0) })
    }

    /// The same recording: same title and a matching artist, and not a different version (live, remix, …).
    static func sameSong(_ a: OnlineSong, _ b: OnlineSong) -> Bool {
        let na = norm(a.title)
        if na.isEmpty || na != norm(b.title) { return false }
        if variant(a.title) != variant(b.title) { return false }
        let ta = tokens(a.artist), tb = tokens(b.artist)
        if ta.isEmpty || tb.isEmpty { return true }
        return similarity(ta, tb) >= 0.5 || ta.isSubset(of: tb) || tb.isSubset(of: ta)
    }

    /// Which copy to keep: a full song beats a 30 second clip, then the longer one, then the one with a cover.
    static func quality(_ s: OnlineSong) -> Double {
        var q = s.isPreview ? 0.0 : 1000.0
        q += min(s.duration, 900)
        if s.artwork != nil { q += 5 }
        if s.id.hasPrefix("web:") { q += 50 }                         // your own website wins when the same song is found elsewhere
        switch s.source {
        case "Audius", "Jamendo": q += 3
        case "Internet Archive": q += 1
        default: break
        }
        return q
    }

    static func norm(_ s: String) -> String {
        var t = s.lowercased()
        for pair in [("(", ")"), ("[", "]")] {
            while let a = t.range(of: pair.0), let b = t.range(of: pair.1, range: a.upperBound..<t.endIndex) { t.removeSubrange(a.lowerBound..<b.upperBound) }
        }
        return String(t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func tokens(_ s: String) -> Set<String> {
        var t = s.lowercased()
        for pair in [("(", ")"), ("[", "]")] {
            while let a = t.range(of: pair.0), let b = t.range(of: pair.1, range: a.upperBound..<t.endIndex) { t.removeSubrange(a.lowerBound..<b.upperBound) }
        }
        let parts = t.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && !["feat", "ft", "the", "and"].contains($0) }
        return Set(parts)
    }

    static func similarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    /// Looks for a full-length copy of a 30 second preview in the other sources.
    static func fullVersion(of song: OnlineSong, custom: [String]) async -> OnlineSong? {
        let sources = OnlineSource.all(custom).filter { $0.kind != .itunes && $0.kind != .web }
        if sources.isEmpty { return nil }
        let q = "\(song.title) \(song.artist)".trimmingCharacters(in: .whitespaces)
        let wantTitle = tokens(song.title), wantArtist = tokens(song.artist)
        var found: [OnlineSong] = []
        await withTaskGroup(of: [OnlineSong].self) { g in
            for s in sources { g.addTask { await OnlineSearch.search(s, q) } }
            for await r in g { found += r }
        }
        var best: (Double, OnlineSong)? = nil
        for r in found where !r.isPreview && !AdFilter.isAd(r) {
            if r.duration > 0 && r.duration < 60 { continue }
            let ts = similarity(tokens(r.title), wantTitle)
            if ts < 0.6 { continue }
            let score = ts + 0.3 * similarity(tokens(r.artist), wantArtist)
            if best == nil || score > best!.0 { best = (score, r) }
        }
        return best?.1
    }

    /// A saved song's link stopped working: look for the same song (same title, same artist, not a clip) in all the places.
    static func refind(_ song: OnlineSong, custom: [String], avoid: Set<String>) async -> OnlineSong? {
        let sources = OnlineSource.all(custom).filter { $0.kind != .itunes }            // iTunes only has 30 second clips
        if sources.isEmpty { return nil }
        let q = "\(song.title) \(song.artist)".trimmingCharacters(in: .whitespaces)
        let wantTitle = tokens(song.title), wantArtist = tokens(song.artist)
        let found: [OnlineSong] = await searchAll(sources, q).flatMap { $0 }
        var best: (Double, OnlineSong)? = nil
        // the same song found again at a NEW address (an old saved page that no longer works) is the answer, the same address is not
        for r in found where !r.isPreview && !AdFilter.isAd(r) && !(r.id == song.id && r.stream == song.stream) && (r.id == song.id || !avoid.contains(r.id)) && SecureStream.allowed(r.stream) {
            if r.duration > 0 && r.duration < 60 { continue }
            if song.duration > 0, r.duration > 0, abs(r.duration - song.duration) / song.duration > 0.3 { continue }      // another cut of the song
            if variant(r.title) != variant(song.title) { continue }                                                     // live, remix, …
            let ts = similarity(tokens(r.title), wantTitle)
            if ts < 0.6 { continue }
            let ta = tokens(r.artist)
            let asim = similarity(ta, wantArtist)
            if !wantArtist.isEmpty, !ta.isEmpty, asim < 0.3, !ta.isSubset(of: wantArtist), !wantArtist.isSubset(of: ta) { continue }
            let score = ts + 0.3 * asim + quality(r) / 100_000
            if best == nil || score > best!.0 { best = (score, r) }
        }
        return best?.1
    }

    /// Like `search`, but also knows websites (those need the hidden browser).
    static func searchAny(_ s: OnlineSource, _ q: String) async -> [OnlineSong] {
        guard s.kind == .web else { return await search(s, q) }
        guard let site = OnlinePrefs.webSites.first(where: { "web:" + $0.id == s.id }) else { return [] }
        return await WebEngine.search(site, q)
    }

    static func search(_ s: OnlineSource, _ q: String) async -> [OnlineSong] {
        switch s.kind {
        case .web:
            return []                       // see searchAny
        case .audius:
            var r = await audius(base: await AudiusHosts.shared.host(), q: q, name: s.name)
            if r.isEmpty {                      // that node may be down: ask for another one and try once more
                await AudiusHosts.shared.reset()
                r = await audius(base: await AudiusHosts.shared.host(), q: q, name: s.name)
            }
            return r
        case .itunes:
            return await itunes(q, name: s.name)
        case .archive:
            return await archive(q, name: s.name)
        case .ccmixter:
            return await ccmixter(q, name: s.name)
        case .jamendo:
            return await jamendo(q, name: s.name)
        case .host:
            var base = s.url.trimmingCharacters(in: .whitespaces)
            while base.hasSuffix("/") { base.removeLast() }
            return await audius(base: base, q: q, name: s.name)
        case .template:
            return await template(s, q)
        }
    }

    static func fetch(_ url: URL) async -> Any? {
        guard SecureStream.allowed(url) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let cap = 3_000_000                                        // an answer bigger than this is not a song list
        guard let (bytes, resp) = try? await SecureStream.session.bytes(for: r) else { return nil }
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { bytes.task.cancel(); return nil }
        if resp.expectedContentLength > Int64(cap) { bytes.task.cancel(); return nil }
        var data = Data()
        do {
            for try await b in bytes {
                data.append(b)
                if data.count > cap { bytes.task.cancel(); return nil }
            }
        } catch { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    // Audius (and any Audius-compatible host)
    static func audius(base: String, q: String, name: String) async -> [OnlineSong] {
        guard var c = URLComponents(string: base + "/v1/tracks/search") else { return [] }
        c.queryItems = [URLQueryItem(name: "query", value: q), URLQueryItem(name: "app_name", value: "PU_IPAD"),
                        URLQueryItem(name: "limit", value: "30")]
        guard let u = c.url, let root = await fetch(u) as? [String: Any], let arr = root["data"] as? [[String: Any]] else { return [] }
        return arr.compactMap { audiusTrack($0, base: base, name: name) }
    }

    static func audiusTrack(_ t: [String: Any], base: String, name: String) -> OnlineSong? {
        guard let id = t["id"] as? String, let title = t["title"] as? String else { return nil }
        if (t["is_streamable"] as? Bool) == false { return nil }
        if AdFilter.rawFlag(t) { return nil }
        let artist = (t["user"] as? [String: Any])?["name"] as? String ?? ""
        let art = (t["artwork"] as? [String: Any]).flatMap { ($0["480x480"] ?? $0["150x150"] ?? $0["1000x1000"]) as? String }
        let dur = (t["duration"] as? NSNumber)?.doubleValue ?? 0
        return OnlineSong(id: "audius:" + id, title: title, artist: artist, artwork: art,
                          stream: "\(base)/v1/tracks/\(id)/stream?app_name=PU_IPAD", source: name, duration: dur)
    }

    // MARK: artists and playlists (Audius)

    private static func audiusImage(_ v: Any?) -> String? {
        (v as? [String: Any]).flatMap { ($0["480x480"] ?? $0["150x150"] ?? $0["1000x1000"]) as? String }
    }

    static func collections(_ q: String) async -> [OnlineCollection] {
        guard OnlinePrefs.enabled("audius") else { return [] }
        let base = await AudiusHosts.shared.host()
        func get(_ path: String, _ limit: Int) async -> Any? {
            var c = URLComponents(string: base + path)
            c?.queryItems = [URLQueryItem(name: "query", value: q), URLQueryItem(name: "limit", value: String(limit)),
                             URLQueryItem(name: "app_name", value: "PU_IPAD")]
            guard let u = c?.url else { return nil }
            return await fetch(u)
        }
        async let users: Any? = get("/v1/users/search", 6)
        async let lists: Any? = get("/v1/playlists/search", 10)
        var out: [OnlineCollection] = []
        if let root = await users as? [String: Any], let arr = root["data"] as? [[String: Any]] {
            for u in arr {
                guard let id = u["id"] as? String, let name = u["name"] as? String else { continue }
                let n = (u["track_count"] as? NSNumber)?.intValue ?? 0
                if n == 0 { continue }
                out.append(OnlineCollection(id: "artist:" + id, kind: .artist, title: name, subtitle: "\(n) songs",
                                            artwork: audiusImage(u["profile_picture"]), base: base, rawId: id))
            }
        }
        if let root = await lists as? [String: Any], let arr = root["data"] as? [[String: Any]] {
            for p in arr {
                guard let id = p["id"] as? String, let name = p["playlist_name"] as? String else { continue }
                let n = (p["track_count"] as? NSNumber)?.intValue ?? 0
                if n == 0 { continue }
                let by = (p["user"] as? [String: Any])?["name"] as? String ?? ""
                out.append(OnlineCollection(id: "playlist:" + id, kind: .playlist, title: name,
                                            subtitle: by.isEmpty ? "\(n) songs" : "\(by) · \(n) songs",
                                            artwork: audiusImage(p["artwork"]), base: base, rawId: id))
            }
        }
        return out
    }

    static func tracks(of c: OnlineCollection) async -> [OnlineSong] {
        if c.kind == .album { return await LangSearch.albumTracks(c.rawId) }
        if c.id.hasPrefix("webpl:") {                                   // a playlist of one of your websites
            guard let site = OnlinePrefs.webSites.first(where: { $0.id == c.rawId }) else { return [] }
            if let hit = PlaylistCache.get(c.id) { return hit }              // opened a moment ago: no reload
            let l = await WebEngine.playlistTracks(site, c.base)
            PlaylistCache.put(c.id, l)
            return l
        }
        let path = c.kind == .playlist ? "/v1/playlists/\(c.rawId)/tracks" : "/v1/users/\(c.rawId)/tracks"
        var comps = URLComponents(string: c.base + path)
        var items = [URLQueryItem(name: "app_name", value: "PU_IPAD")]
        if c.kind == .artist { items += [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "sort", value: "plays")] }
        comps?.queryItems = items
        guard let u = comps?.url, let root = await fetch(u) as? [String: Any], let arr = root["data"] as? [[String: Any]] else { return [] }
        return arr.compactMap { audiusTrack($0, base: c.base, name: "Audius") }.filter { !AdFilter.isAd($0) && SecureStream.allowed($0.stream) }
    }

    // MARK: Internet Archive (full tracks, free and public-domain)

    static func archive(_ q: String, name: String) async -> [OnlineSong] {
        guard var c = URLComponents(string: "https://archive.org/advancedsearch.php") else { return [] }
        let esc = q.replacingOccurrences(of: "\"", with: " ")
        c.queryItems = [URLQueryItem(name: "q", value: "(title:(\(esc)) OR creator:(\(esc))) AND mediatype:audio"),
                        URLQueryItem(name: "fl[]", value: "identifier"), URLQueryItem(name: "fl[]", value: "title"),
                        URLQueryItem(name: "fl[]", value: "creator"), URLQueryItem(name: "rows", value: "10"),
                        URLQueryItem(name: "sort[]", value: "downloads desc"), URLQueryItem(name: "output", value: "json")]
        guard let u = c.url, let root = await fetch(u) as? [String: Any],
              let docs = (root["response"] as? [String: Any])?["docs"] as? [[String: Any]] else { return [] }
        var lists = Array(repeating: [OnlineSong](), count: docs.count)
        await withTaskGroup(of: (Int, [OnlineSong]).self) { g in
            for (i, d) in docs.enumerated() {
                guard let id = d["identifier"] as? String else { continue }
                let title = (d["title"] as? String) ?? id
                let creator: String = (d["creator"] as? String) ?? ((d["creator"] as? [String])?.first ?? "")
                g.addTask { (i, await OnlineSearch.archiveTracks(id: id, itemTitle: title, artist: creator, name: name)) }
            }
            for await (i, r) in g { lists[i] = r }
        }
        return lists.flatMap { $0 }
    }

    private static func seconds(_ v: Any?) -> Double {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String {
            if let d = Double(s) { return d }
            let p = s.split(separator: ":").compactMap { Double($0) }
            if p.count == 2 { return p[0] * 60 + p[1] }
            if p.count == 3 { return p[0] * 3600 + p[1] * 60 + p[2] }
        }
        return 0
    }

    private static func archiveTracks(id: String, itemTitle: String, artist: String, name: String) async -> [OnlineSong] {
        guard let u = URL(string: "https://archive.org/metadata/\(id)"), let root = await fetch(u) as? [String: Any],
              let files = root["files"] as? [[String: Any]] else { return [] }
        var out: [OnlineSong] = []
        for f in files {
            guard let fname = f["name"] as? String, (f["format"] as? String)?.lowercased().contains("mp3") == true,
                  !fname.lowercased().contains("sample"),
                  let enc = fname.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { continue }
            let dur = seconds(f["length"])
            if dur > 0 && dur < 45 { continue }
            let t = (f["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (fname as NSString).deletingPathExtension
            out.append(OnlineSong(id: "archive:\(id)/\(fname)", title: t, artist: (f["creator"] as? String) ?? (artist.isEmpty ? itemTitle : artist),
                                  artwork: "https://archive.org/services/img/\(id)",
                                  stream: "https://archive.org/download/\(id)/\(enc)", source: name, duration: dur))
            if out.count >= 4 { break }
        }
        return out
    }

    // MARK: ccMixter (full tracks, Creative Commons)

    static func ccmixter(_ q: String, name: String) async -> [OnlineSong] {
        guard var c = URLComponents(string: "https://ccmixter.org/api/query") else { return [] }
        c.queryItems = [URLQueryItem(name: "f", value: "json"), URLQueryItem(name: "search", value: q), URLQueryItem(name: "limit", value: "25")]
        guard let u = c.url, let root = await fetch(u) as? [[String: Any]] else { return [] }
        return root.compactMap { t in
            guard let title = t["upload_name"] as? String else { return nil }
            let files = (t["files"] as? [[String: Any]]) ?? []
            guard let url = files.compactMap({ $0["download_url"] as? String }).first(where: { $0.lowercased().hasSuffix(".mp3") }) else { return nil }
            let id = (t["upload_id"] as? NSNumber)?.stringValue ?? (t["upload_id"] as? String) ?? "\(stableId(url))"
            return OnlineSong(id: "ccmixter:" + id, title: title, artist: (t["user_name"] as? String) ?? "",
                              artwork: nil, stream: url, source: name, duration: 0)
        }
    }

    // MARK: Jamendo (full tracks, needs a free client id)

    static func jamendo(_ q: String, name: String) async -> [OnlineSong] {
        let key = OnlinePrefs.jamendoId
        guard !key.isEmpty, var c = URLComponents(string: "https://api.jamendo.com/v3.0/tracks/") else { return [] }
        c.queryItems = [URLQueryItem(name: "client_id", value: key), URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "limit", value: "25"), URLQueryItem(name: "search", value: q),
                        URLQueryItem(name: "audioformat", value: "mp32"), URLQueryItem(name: "imagesize", value: "300")]
        guard let u = c.url, let root = await fetch(u) as? [String: Any], let arr = root["results"] as? [[String: Any]] else { return [] }
        return arr.compactMap { t in
            guard let id = (t["id"] as? String) ?? (t["id"] as? NSNumber)?.stringValue, let title = t["name"] as? String,
                  let audio = t["audio"] as? String, !audio.isEmpty else { return nil }
            let dur = (t["duration"] as? NSNumber)?.doubleValue ?? seconds(t["duration"])
            return OnlineSong(id: "jamendo:" + id, title: title, artist: (t["artist_name"] as? String) ?? "",
                              artwork: t["image"] as? String, stream: audio, source: name, duration: dur)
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
                              stream: prev, source: name, duration: min(ms / 1000, 30), preview: true)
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
            if AdFilter.rawFlag(t) { return nil }
            let fullKeys = ["stream_url", "streamUrl", "stream", "audio_url", "audioUrl", "audio", "src", "file", "link", "url"]
            let isPreview = string(lookup(t, fullKeys)) == nil && string(lookup(t, ["previewUrl", "preview_url", "preview"])) != nil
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
            let isShort = dur > 0 && dur <= 31
            return OnlineSong(id: "\(name):\(stableId(s))", title: title, artist: string(lookup(t, artistKeys)) ?? "",
                              artwork: art, stream: s, source: name, duration: dur, preview: (isPreview || isShort) ? true : nil)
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
    /// Adverts skipped inside a website's player (before, in the middle of, or after a song) since the queue was started.
    @Published private(set) var adsSkipped = 0
    /// A few words about how the current website song is being played (shown small in Now playing, handy when something misbehaves).
    @Published private(set) var trace = ""
    /// The picture of a website song: the player that plays its sound can also draw it (the video panel in Now playing).
    var videoPlayer: AVPlayer { player }
    @Published private(set) var hasVideo = false
    /// The picture comes from the website's own page (not from the app's player).
    @Published private(set) var videoIsPage = false
    @Published private(set) var videoQualities: [String] = []
    @Published private(set) var qualityBusy = false
    @Published private(set) var qualityPref = OnlinePrefs.webQuality
    private var videoObs: NSKeyValueObservation?
    private var nativeSrc = ""
    private var pictureTick = 0
    private var preparedFor = ""
    /// Data saving: while the picture is hidden a website song is played at the site's lowest picture quality (it is only listened to).
    @Published private(set) var videoBlocked = false
    private var panelOpen = 0
    private var blockOverride = false
    private var lowFor = ""
    private var lowBusy = false
    private var lowTask: Task<Void, Never>?
    private var raiseTask: Task<Void, Never>?
    private let preloader = AVPlayer()
    // auto radio, crossfade, favourites
    private var radioFor = ""
    private var radioTask: Task<Void, Never>?
    private var radioHistory = Set<String>()
    private var crossing = false
    private var crossItemId = ""
    private var crossTimer: Timer?
    private var countedFor = ""
    private var startupUntil = Date.distantPast
    private var startupResumes = 0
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
    private var preflight = UUID()
    // a song that plays inside a website's page (see MusicWebSource.swift) instead of in our own AVPlayer
    private var webMode = false
    private var webToken = UUID()
    private var webTimer: Timer?
    private var webPolling = false
    private var webNulls = 0
    private var lastAds = 0
    private var endedHandled = false
    private var cmdAt = Date.distantPast
    private var wantPlay = true
    private var nowTick = 0
    private var nativeWebId: String?              // a website song that the app plays itself: if AVPlayer cannot, the page plays it
    private var pageOnly = Set<String>()
    private var guardTask: Task<Void, Never>?
    private var bgObservers: [NSObjectProtocol] = []

    var current: OnlineSong? { queue.indices.contains(index) ? queue[index] : nil }

    private init() {
        _ = NetWatch.shared
        preloader.isMuted = true
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            Task { @MainActor in self?.tick(t) }
        }
        rateObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let s = p.timeControlStatus
            Task { @MainActor in
                guard let self, !self.webMode else { return }
                // the system paused a website song in its first seconds (not the user): start it again
                if s == .paused, self.wantPlay, self.active, Date() < self.startupUntil, self.startupResumes < 8, self.player.currentItem != nil {
                    self.startupResumes += 1
                    self.note("paused by the system, restarted")
                    self.activateSession(); self.player.play()
                    return
                }
                self.playing = s != .paused
                self.loading = s == .waitingToPlayAtSpecifiedRate
                if s == .playing { self.releaseAwake(); self.kickAhead(); self.fillRadio() }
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
                if type == .began {
                    if self.wantPlay, Date() < self.startupUntil {
                        self.note("interruption ignored")
                        if !self.webMode { self.activateSession(); self.player.play() }
                    }
                    else { self.note("interruption"); self.pause() }
                }
                else if type == .ended, opts?.contains(.shouldResume) == true { self.resume() }
            }
        }
        // the screen is locked / the app is minimised: a website's page may pause itself then, so tell it to go on
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            bgObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.backgroundKick() }
            })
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
        guard active, !webMode else { return }
        let s = t.seconds
        clock.position = s.isFinite ? max(s, 0) : 0
        let d = player.currentItem?.duration.seconds ?? 0
        let nd = (d.isFinite && d > 0) ? d : (current?.duration ?? 0)
        if abs(nd - duration) > 0.5 { duration = nd }
        if let cur = current {
            if countedFor != cur.id, s > min(30, max(nd * 0.5, 8)) { countedFor = cur.id; registerPlay(cur) }
            maybeCrossfade(pos: s, dur: nd, cur: cur)
        }
    }

    // MARK: transport

    func play(_ list: [OnlineSong], start: Int) {
        guard list.indices.contains(start) else { return }
        queue = list
        unshuffled = []
        failures = 0
        adsSkipped = 0
        radioFor = ""; radioHistory = []; radioTask?.cancel()
        finishCrossfade(keepItem: false)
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

    /// A 30 second preview is swapped for a full-length copy from the other sources when one exists.
    private func load(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        let song = queue[i]
        guard song.isPreview else { startLoad(i); return }
        index = i
        clock.position = 0
        duration = song.duration
        active = true
        loading = true
        local?.pause()
        let custom = settings?.onlineSources ?? []
        Task { @MainActor in
            let full = await OnlineSearch.fullVersion(of: song, custom: custom)
            guard self.queue.indices.contains(i), self.queue[i].id == song.id, self.index == i else { return }
            if let f = full { self.queue[i] = f }
            else { self.errorNote = "Only a 30 second preview of “\(song.title)” could be found." }
            self.startLoad(i)
        }
    }

    private func startLoad(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        let song = queue[i]
        clock.position = 0
        duration = song.duration
        wantPlay = true
        countedFor = ""
        if crossing, song.id != crossItemId { finishCrossfade(keepItem: false) }
        guardTask?.cancel()
        startupUntil = .distantPast; startupResumes = 0
        hasVideo = false; videoIsPage = false; videoQualities = []; preparedFor = ""; videoObs = nil; nativeSrc = ""
        lowFor = ""; lowBusy = false; lowTask?.cancel(); raiseTask?.cancel()
        if failures == 0 { trace = "" }
        // saved on this iPad: play that file, no link and no internet needed
        if !song.id.hasPrefix("local:"), let f = OnlineDownloads.shared.url(for: song.id) {
            leaveWeb()
            webToken = UUID(); preflight = UUID(); nativeWebId = nil
            local?.pause()
            active = true
            loading = false
            activateSession()
            note("playing the saved copy")
            attach(song, f)
            return
        }
        if WebEngine.isWebSong(song) { startupUntil = Date().addingTimeInterval(40); startWeb(i, song); return }
        leaveWeb()
        webToken = UUID()
        // a song from this iPad inside a mixed playlist: play the file itself
        if song.id.hasPrefix("local:") {
            guard let url = URL(string: song.stream), url.isFileURL else { fail(song); return }
            local?.pause()
            active = true
            loading = false
            activateSession()
            attach(song, url)
            return
        }
        guard let url = URL(string: song.stream) else { fail(song); return }
        guard SecureStream.allowed(url) else {
            errorNote = "Blocked “\(song.title)”: its link isn't a safe HTTPS address."
            fail(song)
            return
        }
        local?.pause()
        active = true
        loading = true
        activateSession()
        // look at the link first (where it really goes, and that it is audio), then start playing
        let token = UUID()
        preflight = token
        Task { @MainActor in
            if SecureStream.on, case .blocked(let why) = await SecureStream.check(url) {
                guard self.preflight == token else { return }
                self.errorNote = why
                self.fail(song)
                return
            }
            guard self.preflight == token, self.queue.indices.contains(i), self.queue[i].id == song.id else { return }
            self.attach(song, url)
        }
    }

    private func activateSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default)
        try? s.setActive(true)
    }

    // MARK: songs played by a website's own player

    private func startWeb(_ i: Int, _ song: OnlineSong) {
        guard SecureStream.allowed(song.stream) else { errorNote = "Blocked “\(song.title)”: its link isn't a safe HTTPS address."; fail(song); return }
        local?.pause()
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemObs = nil
        preflight = UUID()
        webTimer?.invalidate(); webTimer = nil
        webMode = true; endedHandled = false; webNulls = 0; lastAds = 0; wantPlay = true; nativeWebId = nil
        active = true; loading = true; playing = false
        activateSession()
        settings?.pushRecent(song)
        artwork = nil
        updateNowPlaying()
        loadArtwork(song)
        // this song's address was found while the last one played: start it at once
        if OnlinePrefs.webNative, !pageOnly.contains(song.id), let a = ahead, a.id == song.id, Date().timeIntervalSince(a.at) < 600 {
            ahead = nil
            webToken = UUID()
            webMode = false
            nativeWebId = song.id
            nativeSrc = a.src
            loading = true
            note(crossing ? "app player (crossfaded)" : "app player (was ready)")
            finishCrossfade(keepItem: true)
            preloader.replaceCurrentItem(with: nil)
            attach(song, a.url, headers: a.headers, ready: a.item)
            return
        }
        if crossing { finishCrossfade(keepItem: false) }
        let token = UUID()
        webToken = token
        let native = OnlinePrefs.webNative && !pageOnly.contains(song.id)
        Task { @MainActor in
            let played = await WebEngine.play(song, native: native)
            guard self.webToken == token, self.webMode else { return }
            if played != nil, song.title == LinkImport.songTitle, let raw = await WebEngine.pageTitle(), self.webToken == token { self.retitle(song, raw) }
            var found = played?.src ?? ""
            if native, played != nil, found.isEmpty, let sn = await WebEngine.sniffedMedia() {       // the page's player shows a blob: address: use the one it fetched
                guard self.webToken == token, self.webMode else { return }
                found = sn
            }
            if played != nil, !found.isEmpty, SecureStream.allowed(found), let u = URL(string: found) {
                // The page only showed where the audio is. The app plays it with its own player, which keeps going when the screen is off.
                let ref = WebRef.parse(song.stream).url
                self.leaveWeb(keepPage: true)
                self.note("app player")
                let headers = await WebEngine.audioHeaders(src: found, referer: ref)
                guard self.webToken == token, self.queue.indices.contains(i), self.queue[i].id == song.id else { return }
                self.nativeWebId = song.id
                self.nativeSrc = found
                self.loading = true
                self.attach(song, u, headers: headers)
            } else if played != nil {
                self.note("page player")
                if native { self.note(found.isEmpty ? "no usable address" : "address refused"); self.note("looked: " + WebEngine.lastSniff) }
                WebEngine.releaseQuiet()
                WebEngine.audioOnlyNow()
                self.loading = false
                self.cmdAt = Date()
                if self.wantPlay { self.playing = true; WebEngine.command("play") } else { WebEngine.command("pause"); self.playing = false }
                self.startWebTimer()
                self.updateNowPlaying()
                Task { @MainActor in try? await Task.sleep(nanoseconds: 6_000_000_000); self.releaseAwake() }
            } else {
                self.note("page gave nothing: " + String(WebEngine.lastPlayDiag.prefix(80)))
                if self.errorNote == nil { self.errorNote = "Couldn't play “\(song.title)” from \(song.source).\n\(WebEngine.lastPlayDiag)" }
                self.fail(song)
            }
        }
    }

    private func startWebTimer() {
        webTimer?.invalidate()
        let my = webToken
        let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.webMode, self.webToken == my, !self.webPolling else { return }
                self.webPolling = true
                let st = await WebEngine.poll()
                self.webPolling = false
                self.onWebState(my, st)
                self.pictureTick += 1
                if !self.hasVideo, self.pictureTick % 5 == 0, self.webMode, self.webToken == my, await WebEngine.hasPicture() {
                    self.hasVideo = true; self.videoIsPage = true
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        webTimer = t
    }

    private func onWebState(_ my: UUID, _ st: WebEngine.State?) {
        guard my == webToken, webMode, active, !loading else { return }
        guard let st else {
            webNulls += 1
            if webNulls == 8 { WebEngine.reinject() }
            if webNulls > 50 { webNulls = 0; if let c = current { note("page player lost"); errorNote = "The website's player stopped."; fail(c) } }
            return
        }
        webNulls = 0
        if st.ads > lastAds { adsSkipped += st.ads - lastAds; lastAds = st.ads }
        // An advert is running (the page script is muting and skipping it). Its time, its length and its end are not the song's:
        // do not show them and above all do not take its end for the end of the song.
        if st.ad { return }
        let d = Double(st.dur) / 1000
        if st.dur > 0, abs(d - duration) > 0.5 { duration = d }
        clock.position = Double(st.pos) / 1000
        // the page stopped by itself while we want music and the app is in the background (a page may do that when it is "hidden"): go on
        if wantPlay, !st.playing, !st.ended, Date().timeIntervalSince(cmdAt) > 2, UIApplication.shared.applicationState != .active {
            cmdAt = Date(); activateSession(); WebEngine.command("play")
            return
        }
        // right after our own play / pause command the page may still report the old state: don't flip back and forth
        if Date().timeIntervalSince(cmdAt) > 1.5, st.playing != playing { playing = st.playing; updateNowPlaying() }
        nowTick += 1
        if nowTick % 6 == 0 { updateNowPlaying() }                 // the browser also writes to the lock screen: keep ours on top
        if st.ended && !endedHandled { endedHandled = true; note("page said ended"); ended() }
    }

    private func leaveWeb(keepPage: Bool = false) {
        guard webMode else { return }
        webMode = false
        webTimer?.invalidate(); webTimer = nil
        WebEngine.stopPlayer(keepPage: keepPage)
    }

    /// For a few seconds after the app took over a website's song: the page's player has just stopped, and the system may switch the shared
    /// audio output off with it (you hear the song for a second, then nothing while the time keeps running). Switch it on again, and once
    /// restart the player the way pressing pause and play would.
    private func protectOutput(_ id: String) {
        guardTask?.cancel()
        guardTask = Task { @MainActor in
            for _ in 1...24 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return }
                guard self.active, !self.webMode, self.wantPlay, self.current?.id == id else { return }
                self.activateSession()
                if self.player.timeControlStatus == .paused, self.player.currentItem != nil { self.note("restarted"); self.player.play() }
            }
        }
    }

    // MARK: the picture of a website song

    /// The video panel opened (true) or closed (false) for a song the page plays itself.
    func setPicture(_ on: Bool) {
        guard webMode, videoIsPage else { return }
        WebEngine.setPicture(on)
        guard on, let id = current?.id else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard self.current?.id == id else { return }
            WebEngine.setPicture(true)                  // once more: the page may have redrawn itself
            try? await Task.sleep(nanoseconds: 700_000_000)
            if let d = await WebEngine.pictureDiag(), !d.isEmpty { self.note("picture: " + d) }
        }
    }

    private func watchVideo(_ item: AVPlayerItem, id: String) {
        videoObs = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] it, _ in
            let has = it.presentationSize.width > 1 && it.presentationSize.height > 1
            Task { @MainActor in
                guard let self, self.player.currentItem === it, self.current?.id == id else { return }
                if self.hasVideo != has { self.hasVideo = has }
            }
        }
    }

    /// The video panel opened: use the quality the user chose (the highest the site offers unless told otherwise) and learn the choices.
    func prepareVideo() async {
        guard let song = current, nativeWebId == song.id || videoIsPage, preparedFor != song.id else { return }
        preparedFor = song.id
        if !blockOverride, OnlinePrefs.videoWifiOnly, !NetWatch.shared.onWifi { videoBlocked = true }
        if videoBlocked { return }                                // Wi-Fi only: stay at the lowest quality
        lowTask?.cancel()
        var waited = 0
        while lowBusy, waited < 30 { try? await Task.sleep(nanoseconds: 300_000_000); waited += 1 }      // let a quality change in progress finish first
        guard current?.id == song.id, panelOpen > 0 else { return }
        let pref = OnlinePrefs.webQuality
        await changeQuality(pref == "max" ? nil : pref, id: song.id)
    }

    /// "Show anyway" on mobile data: this once the picture is shown at the quality the user chose.
    func showVideoAnyway() {
        blockOverride = true
        videoBlocked = false
        preparedFor = ""
        Task { @MainActor in await prepareVideo() }
    }

    /// The video panel appeared / went away. Open: the quality the user chose. Closed for a few seconds: back to the lowest (data saving).
    func panelOpened() {
        panelOpen += 1
        raiseTask?.cancel()
        videoBlocked = !blockOverride && OnlinePrefs.videoWifiOnly && !NetWatch.shared.onWifi
    }
    func panelClosed() {
        panelOpen = max(0, panelOpen - 1)
        if panelOpen == 0 { blockOverride = false }
        guard panelOpen == 0, OnlinePrefs.saveData, let id = current?.id else { return }
        raiseTask?.cancel()
        raiseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.panelOpen == 0, self.current?.id == id, self.nativeWebId == id else { return }
            self.lowFor = ""
            self.preparedFor = ""
            self.lowerQuality(id)
        }
    }

    /// A website song that only plays (nobody watches): take the site's lowest picture quality so far less data is used.
    private func lowerQuality(_ id: String) {
        guard OnlinePrefs.saveData, panelOpen == 0, !videoIsPage, lowFor != id else { return }
        lowFor = id
        lowBusy = true
        lowTask?.cancel()
        lowTask = Task { @MainActor in
            defer { if self.lowFor == id { self.lowBusy = false } }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, self.current?.id == id, self.nativeWebId == id, self.panelOpen == 0 else { return }
            await self.changeQuality(nil, id: id, low: true)
        }
    }

    /// nil = the highest.
    func chooseQuality(_ label: String?) {
        guard let song = current, nativeWebId == song.id || videoIsPage else { return }
        OnlinePrefs.webQuality = label ?? "max"
        qualityPref = label ?? "max"
        Task { @MainActor in await changeQuality(label, id: song.id) }
    }

    private func changeQuality(_ label: String?, id: String, low: Bool = false) async {
        if !low { qualityBusy = true }
        defer { if !low { qualityBusy = false } }
        let before = nativeSrc
        guard let r = await WebEngine.quality(low ? "min" : (label == nil ? "max" : "set"), label: label ?? "") else { if !low { note("quality: the page is not there") }; return }
        if current?.id == id { videoQualities = r.list }
        if r.list.isEmpty { if !low { note("quality: none found on the page") }; return }
        if videoIsPage { return }                                  // the page changes its own picture
        // the page changes its video address a moment after the choice: take the new one
        for _ in 0..<16 {
            guard current?.id == id, nativeWebId == id else { return }
            if let s = await WebEngine.currentSrc(), s != before, SecureStream.allowed(s), let u = URL(string: s) { await switchSource(u, id: id); return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    /// Plays the same song from another address (another picture quality) from where it is now.
    private func switchSource(_ url: URL, id: String) async {
        guard let song = current, song.id == id, let old = player.currentItem else { return }
        let t = player.currentTime()
        let headers = await WebEngine.audioHeaders(src: url.absoluteString, referer: WebRef.parse(song.stream).url)
        guard current?.id == id, player.currentItem === old else { return }
        var opts: [String: Any] = [AVURLAssetHTTPUserAgentKey: WebEngine.userAgent]
        opts["AVURLAssetHTTPHeaderFieldsKey"] = headers
        let asset = AVURLAsset(url: url, options: opts)
        let item = AVPlayerItem(asset: asset)
        let resume = wantPlay
        itemObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === it else { return }
                if it.status == .failed {                          // the other copy would not play: back to the one that did
                    self.note("quality: would not play, kept the old one")
                    self.player.replaceCurrentItem(with: old)
                    _ = await old.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
                    if resume { self.player.play() }
                } else if it.status == .readyToPlay {
                    _ = await it.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
                    if resume, self.wantPlay { self.player.play() }
                }
            }
        }
        player.replaceCurrentItem(with: item)
        nativeSrc = url.absoluteString
        watchVideo(item, id: id)
        OnlineEQ.shared.attach(to: item, asset: asset)
        if lowFor != id || panelOpen > 0 { note("quality switched") }
    }

    private func note(_ s: String) {
        trace = trace.isEmpty ? s : trace + " · " + s
        if trace.count > 300 { trace = String(trace.suffix(300)) }
    }

    /// Screen lock or minimise while a website's own page is playing: keep the audio session on and tell the page to keep playing.
    private func backgroundKick() {
        guard active, wantPlay, webMode else { return }
        activateSession()
        WebEngine.audioOnlyNow()
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
        Task { @MainActor in
            for ms in [100, 400, 900, 1800, 3000, 5000] {
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                guard self.webMode, self.wantPlay else { break }
                self.activateSession()
                WebEngine.command("play")
            }
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
        }
    }

    private func attach(_ song: OnlineSong, _ url: URL, headers: [String: String]? = nil, ready: AVPlayerItem? = nil) {
        var opts: [String: Any] = [AVURLAssetHTTPUserAgentKey: WebEngine.userAgent]
        if let headers { opts["AVURLAssetHTTPHeaderFieldsKey"] = headers }
        let asset = (ready?.asset as? AVURLAsset) ?? AVURLAsset(url: url, options: opts)
        let item = ready ?? AVPlayerItem(asset: asset)
        itemObs = item.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
            let st = it.status
            Task { @MainActor in
                guard let self, self.player.currentItem === it else { return }
                if st == .failed {
                    self.note("player error: " + String((it.error?.localizedDescription ?? "unknown").prefix(70)))
                    // a website's address the app could not play itself: let the website's own page play it instead
                    if self.nativeWebId == song.id, self.queue.indices.contains(self.index), self.queue[self.index].id == song.id {
                        self.nativeWebId = nil
                        self.pageOnly.insert(song.id)
                        self.startWeb(self.index, song)
                    } else { self.fail(song) }
                }
                else if st == .readyToPlay { self.failures = 0; self.updateNowPlaying() }
            }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        if headers != nil { watchVideo(item, id: song.id) }
        OnlineEQ.shared.attach(to: item, asset: asset)            // the app's equalizer, bass and 3D on streamed songs too
        if headers != nil { startupUntil = Date().addingTimeInterval(12); startupResumes = 0; protectOutput(song.id); lowerQuality(song.id) }
        if !song.id.hasPrefix("local:") { settings?.pushRecent(song) }
        artwork = nil
        updateNowPlaying()
        loadArtwork(song)
    }

    /// Songs whose link broke and were already looked for again (so it never goes round in circles).
    private var refound = Set<String>()

    private func fail(_ song: OnlineSong) {
        startupUntil = .distantPast
        // a saved link stopped working: find the same song somewhere else and use that from now on
        if !song.id.hasPrefix("local:"), !OnlineDownloads.shared.has(song.id), queue.indices.contains(index), queue[index].id == song.id, refound.insert(song.id).inserted {
            let i = index, custom = settings?.onlineSources ?? [], avoid = refound
            leaveWeb()
            player.pause()
            loading = true; playing = false
            note("link broke, looking for the same song")
            Task { @MainActor in
                let other = await OnlineSearch.refind(song, custom: custom, avoid: avoid)
                guard self.queue.indices.contains(i), self.queue[i].id == song.id, self.index == i else { return }
                if let other {
                    self.queue[i] = other
                    self.swapSaved(song, other)
                    self.errorNote = nil
                    self.note("found another copy on \(other.source)")
                    self.load(i)
                } else {
                    self.note("no other copy found")
                    self.failNext(song)
                }
            }
            return
        }
        failNext(song)
    }

    /// The same song everywhere it is saved (playlists, recently played, mixed playlists) now points at the copy that works.
    private func swapSaved(_ old: OnlineSong, _ new: OnlineSong) {
        func fix(_ l: [OnlineSong]) -> [OnlineSong] {
            var seen = Set<String>()
            return l.map { $0.id == old.id ? new : $0 }.filter { seen.insert($0.id).inserted }
        }
        if let s = settings {
            for (n, l) in s.onlinePlaylists where l.contains(where: { $0.id == old.id }) { s.onlinePlaylists[n] = fix(l) }
            if s.onlineRecent.contains(where: { $0.id == old.id }) { s.onlineRecent = fix(s.onlineRecent) }
        }
        let m = MixedStore.shared
        for (n, l) in m.lists where l.contains(where: { $0.online?.id == old.id }) {
            var seen = Set<String>()
            m.lists[n] = l.map { $0.online?.id == old.id ? MixedItem(online: new) : $0 }.filter { seen.insert($0.id).inserted }
        }
    }

    private func failNext(_ song: OnlineSong) {
        failures += 1
        if failures < min(queue.count, 4), index + 1 < queue.count { load(index + 1); return }
        failures = 0
        leaveWeb()
        player.pause()
        loading = false
        playing = false
        if errorNote == nil { errorNote = "Couldn't play “\(song.title)”. The link may be down or not an audio stream." }
    }

    // MARK: saving a song on this iPad

    func downloadCurrent() {
        guard let song = current, !song.id.hasPrefix("local:") else { return }
        let dl = OnlineDownloads.shared
        if dl.has(song.id) || dl.progress[song.id] != nil { return }
        guard !webMode, let src = (player.currentItem?.asset as? AVURLAsset)?.url, !src.isFileURL else {
            errorNote = "This song plays inside the website's own page, so it can't be saved. Turn on “Play with the app's own player” for the website and play it again."
            return
        }
        let native = nativeWebId == song.id
        Task { @MainActor in
            var headers: [String: String]? = nil
            if native { headers = await WebEngine.audioHeaders(src: src.absoluteString, referer: WebRef.parse(song.stream).url) }
            if let why = await dl.download(song, from: src, headers: headers) { self.errorNote = why }
            else { self.note("saved on this iPad") }
        }
    }

    // MARK: the next song, found while this one plays

    private struct Ahead { let id: String; let url: URL; let src: String; let headers: [String: String]; let at: Date; let item: AVPlayerItem? }
    private var ahead: Ahead?
    private var aheadTask: Task<Void, Never>?
    private var kickTask: Task<Void, Never>?

    /// A few seconds after a song starts, find the audio address of the next website song with the hidden page, so that the next
    /// song starts at once when this one ends (or when you press next), even with the screen off.
    private func kickAhead() {
        guard !webMode, let cur = current, nativeWebId == cur.id else { return }
        kickTask?.cancel()
        kickTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            self.prefetchNext()
        }
    }

    private var aheadRunning = ""

    private func prefetchNext() {
        guard OnlinePrefs.webNative, !webMode, active, wantPlay, let cur = current, nativeWebId == cur.id else { return }
        let ni = index + 1 < queue.count ? index + 1 : (repeatMode == 1 && !queue.isEmpty ? 0 : -1)
        guard ni >= 0, queue.indices.contains(ni), ni != index else { return }
        let song = queue[ni]
        guard WebEngine.isWebSong(song), !pageOnly.contains(song.id), !OnlineDownloads.shared.has(song.id) else { return }
        if let a = ahead, a.id == song.id, Date().timeIntervalSince(a.at) < 480 { return }
        if aheadRunning == song.id { return }
        aheadTask?.cancel()
        aheadRunning = song.id
        let curId = cur.id
        // The address is looked for in a SPARE hidden page, so the page that plays keeps the current song (its picture quality can still change).
        aheadTask = Task { @MainActor in
            defer { if self.aheadRunning == song.id { self.aheadRunning = "" } }
            guard let got = await WebEngine.prefetch(song), !Task.isCancelled, self.current?.id == curId, let u = URL(string: got.src) else { return }
            // the start of the file is fetched and a few seconds are buffered now, so the next song starts without a gap
            var opts: [String: Any] = [AVURLAssetHTTPUserAgentKey: WebEngine.userAgent]
            opts["AVURLAssetHTTPHeaderFieldsKey"] = got.headers
            let asset = AVURLAsset(url: u, options: opts)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 15
            self.preloader.isMuted = true
            self.preloader.automaticallyWaitsToMinimizeStalling = false
            self.preloader.replaceCurrentItem(with: item)
            self.ahead = Ahead(id: song.id, url: u, src: got.src, headers: got.headers, at: Date(), item: item)
            self.note("next song ready")
        }
    }

    /// When a song ends nothing is playing for a few seconds while the next one is found, and iOS may freeze the app in the background
    /// right then (so the next song never starts). Ask iOS for time to finish the hand-over; let go as soon as the next song plays.
    private var nextBg = UIBackgroundTaskIdentifier.invalid
    private func holdAwake() {
        guard nextBg == .invalid else { return }
        nextBg = UIApplication.shared.beginBackgroundTask(withName: "pu.nextsong") { [weak self] in self?.releaseAwake() }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 40_000_000_000)
            self.releaseAwake()
        }
    }
    private func releaseAwake() {
        guard nextBg != .invalid else { return }
        UIApplication.shared.endBackgroundTask(nextBg)
        nextBg = .invalid
    }

    private func ended() {
        if index + 1 < queue.count || repeatMode == 1 { holdAwake(); activateSession(); note("song ended, starting the next") }
        if repeatMode == 2 {
            if webMode { endedHandled = false; WebEngine.command("seek", 0); WebEngine.command("play") }
            else { player.seek(to: .zero); player.play() }
            return
        }
        if index + 1 < queue.count { load(index + 1) }
        else if repeatMode == 1, !queue.isEmpty { load(0) }
        else if OnlinePrefs.autoRadio, repeatMode == 0, let cur = current, !cur.id.hasPrefix("local:") { radioContinue(cur) }
        else { stopAtEnd() }
    }

    private func stopAtEnd() {
        if webMode { playing = false; clock.position = 0; WebEngine.command("pause"); WebEngine.command("seek", 0); updateNowPlaying() }
        else { player.seek(to: .zero); player.pause(); updateNowPlaying() }
    }

    // MARK: auto radio: when the queue runs out, songs like the last one are added

    /// While the LAST song of the queue plays, look for similar songs already, so the next one starts without a gap.
    private func fillRadio() {
        guard OnlinePrefs.autoRadio, repeatMode == 0, let cur = current, index == queue.count - 1, radioFor != cur.id, !cur.id.hasPrefix("local:") else { return }
        radioFor = cur.id
        radioTask?.cancel()
        let custom = settings?.onlineSources ?? []
        let snapshot = queue, history = radioHistory
        radioTask = Task { @MainActor in
            let more = await OnlineRadio.similar(to: cur, queue: snapshot, custom: custom, history: history)
            guard !Task.isCancelled, self.current?.id == cur.id, self.index == self.queue.count - 1, !more.isEmpty else { return }
            self.queue.append(contentsOf: more)
            self.radioHistory.formUnion(more.map(\.id))
            self.note("radio: \(more.count) similar songs added")
        }
    }

    /// The queue ended before the radio had anything (the song played in the website's page, or the search was slow): look now, then go on.
    private func radioContinue(_ cur: OnlineSong) {
        holdAwake(); activateSession()
        note("queue ended: looking for similar songs")
        radioTask?.cancel()
        let custom = settings?.onlineSources ?? []
        let snapshot = queue, history = radioHistory
        radioTask = Task { @MainActor in
            let more = await OnlineRadio.similar(to: cur, queue: snapshot, custom: custom, history: history)
            guard !Task.isCancelled, self.current?.id == cur.id else { return }
            if more.isEmpty { self.releaseAwake(); self.stopAtEnd(); return }
            self.queue.append(contentsOf: more)
            self.radioHistory.formUnion(more.map(\.id))
            self.radioFor = cur.id
            self.load(self.index + 1)
        }
    }

    // MARK: crossfade: the next song (already made ready) fades in while the end of this one fades out

    private func maybeCrossfade(pos: Double, dur: Double, cur: OnlineSong) {
        let n = Double(OnlinePrefs.crossfadeSecs)
        guard n > 0, !crossing, playing, wantPlay, repeatMode != 2, nativeWebId == cur.id, dur > n * 2 + 6, dur - pos <= n, dur - pos > 0.4 else { return }
        let ni = index + 1 < queue.count ? index + 1 : (repeatMode == 1 && !queue.isEmpty ? 0 : -1)
        guard ni >= 0, queue.indices.contains(ni), ni != index else { return }
        let next = queue[ni]
        guard let a = ahead, a.id == next.id, let item = a.item, item.status != .failed, Date().timeIntervalSince(a.at) < 600 else { return }
        crossing = true
        crossItemId = next.id
        note("crossfade")
        preloader.volume = 0
        preloader.isMuted = false
        preloader.play()
        let t0 = Date()
        let secs = max(dur - pos, 0.5)
        crossTimer?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] tm in
            Task { @MainActor in
                guard let self, self.crossing else { tm.invalidate(); return }
                let p = min(1, Date().timeIntervalSince(t0) / secs)
                self.player.volume = Float(cos(p * .pi / 2))
                self.preloader.volume = Float(sin(p * .pi / 2))
                if p >= 1 { tm.invalidate() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        crossTimer = t
    }

    /// The fade is over or was cancelled. keepItem: the next song's item goes on playing (it is handed to the player).
    private func finishCrossfade(keepItem: Bool) {
        crossTimer?.invalidate(); crossTimer = nil
        guard crossing else { return }
        crossing = false
        player.volume = 1
        preloader.volume = 1
        preloader.pause()
        if !keepItem {
            preloader.currentItem?.seek(to: .zero, completionHandler: nil)
            preloader.isMuted = true
        }
    }

    // MARK: songs you play often are saved on the iPad

    /// A song was listened to for a while: count it, and save it when it reached the number of plays set in Online sources.
    private func registerPlay(_ song: OnlineSong) {
        guard !song.id.hasPrefix("local:") else { return }
        let n = PlayCounts.bump(song.id)
        guard OnlinePrefs.autoSave, n >= OnlinePrefs.autoSaveCount, !song.isPreview else { return }
        let dl = OnlineDownloads.shared
        if dl.has(song.id) || dl.progress[song.id] != nil { return }
        if OnlinePrefs.autoSaveWifi, !NetWatch.shared.onWifi { return }
        if AutoSaved.summary.count >= 150 { return }
        guard !webMode, let src = (player.currentItem?.asset as? AVURLAsset)?.url, !src.isFileURL else { return }
        let native = nativeWebId == song.id
        let id = song.id
        Task { @MainActor in
            var headers: [String: String]? = nil
            if native { headers = await WebEngine.audioHeaders(src: src.absoluteString, referer: WebRef.parse(song.stream).url) }
            _ = await dl.download(song, from: src, headers: headers)
            if dl.has(id) { AutoSaved.add(id); self.note("saved on this iPad (played \(n) times)") }
        }
    }

    /// A song opened from a pasted link had no name: take it from the website's page.
    private func retitle(_ song: OnlineSong, _ raw: String) {
        let t = LinkImport.clean(raw, site: WebEngine.siteFor(song)?.name)
        guard !t.isEmpty, let i = queue.firstIndex(where: { $0.id == song.id }) else { return }
        queue[i].title = t
        settings?.pushRecent(queue[i])
        updateNowPlaying()
    }

    func pause() {
        wantPlay = false
        if crossing { preloader.pause() }
        startupUntil = .distantPast
        if webMode {
            cmdAt = Date()
            WebEngine.command("pause"); playing = false
            updateNowPlaying()
            return
        }
        player.pause()
    }
    func resume() {
        guard active else { return }
        wantPlay = true
        if webMode {
            if loading { return }                                   // starts by itself when the page is ready
            endedHandled = false
            cmdAt = Date()
            WebEngine.command("play"); playing = true
            startWebTimer()
            updateNowPlaying()
            return
        }
        if crossing { preloader.play() }
        player.play()
    }
    func toggle() { playing ? pause() : resume() }
    func next() { if index + 1 < queue.count { load(index + 1) } else if !queue.isEmpty { load(0) } }
    func prev() {
        if clock.position > 3 { seek(to: 0); return }
        if index > 0 { load(index - 1) } else { seek(to: 0) }
    }
    func seek(to s: Double) {
        if webMode {
            let t = max(0, duration > 0 ? min(s, duration) : s)
            WebEngine.command("seek", t * 1000)
            clock.position = t; endedHandled = false
            updateNowPlaying()
            return
        }
        if crossing { finishCrossfade(keepItem: false) }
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
        leaveWeb()
        WebEngine.stopPlayer()
        guardTask?.cancel()
        startupUntil = .distantPast; trace = ""
        hasVideo = false; videoIsPage = false; videoQualities = []; preparedFor = ""; videoObs = nil; nativeSrc = ""
        lowFor = ""; lowBusy = false; lowTask?.cancel(); raiseTask?.cancel()
        aheadTask?.cancel(); ahead = nil; finishCrossfade(keepItem: false); preloader.replaceCurrentItem(with: nil); radioTask?.cancel()
        webToken = UUID()
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemObs = nil
        adsSkipped = 0
        queue = []; unshuffled = []; index = 0; playing = false; loading = false; active = false
        clock.position = 0; duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: lock screen

    private func loadArtwork(_ s: OnlineSong) {
        guard let a = s.artwork, let u = URL(string: a), SecureStream.allowed(u) else { return }
        Task {
            guard let (data, _) = try? await SecureStream.session.data(from: u), data.count < 8_000_000, let img = UIImage(data: data) else { return }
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
        let t = webMode ? clock.position : player.currentTime().seconds
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: s.title, MPMediaItemPropertyArtist: s.artist, MPMediaItemPropertyAlbumTitle: s.source,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: t.isFinite ? t : 0,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        let d = webMode ? duration : (player.currentItem?.duration.seconds ?? 0)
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
            Image(systemName: "music.note").font(.system(size: size / 2.4)).foregroundStyle(Color.ink.opacity(0.55))
            if let s = url, let u = URL(string: s), SecureStream.allowed(u) {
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
    @ObservedObject private var sel = SelectionState.shared

    var body: some View {
        let hot = online.active && online.current?.id == song.id
        HStack(spacing: 12) {
            if sel.on { SelectDot(picked: sel.has(song)) }
            OnlineThumb(url: song.artwork)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(.system(size: 17)).foregroundStyle(hot ? st.accentColor : Color.ink).lineLimit(1)
                Text((song.artist.isEmpty ? song.source : "\(song.artist) · \(song.source)") + (song.isPreview ? " · 30 s preview" : ""))
                    .font(.system(size: 14)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
            }
            Spacer()
            if hot && online.loading { PumaLoader(size: 22) }
            if song.isPreview { FullVersionButton(song: song) }
            Menu {
                Button("Play next") { online.playNext(song); ui.toast("Playing next") }
                Button("Add to queue") { online.addToQueue(song); ui.toast("Added to queue") }
                Button("Add to playlist") { ui.addToOnline = song }
                if let playlist { Button("Remove from playlist", role: .destructive) { st.removeFromOnlinePlaylist(playlist, song.id) } }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(Color.ink.opacity(0.6)).frame(width: 48, height: 48)
            }
        }
        .padding(.leading, 12).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { if sel.on { sel.toggle(song) } else { online.play(list, start: index) } }
        .onLongPressGesture(minimumDuration: 0.4) { if !sel.on { sel.begin(song) } }
    }
}

/// The "Online" tab: search the internet for songs and play them, with a recently played strip.
struct MorePage: View {
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var online: OnlinePlayer
    @EnvironmentObject var ui: MusicUI
    @EnvironmentObject var lib: MusicLibrary
    @EnvironmentObject var player: MusicPlayer
    @State private var q = ""
    @State private var results: [OnlineSong] = []
    @State private var loading = false
    @State private var searched = false
    @State private var filter = "all"
    @State private var task: Task<Void, Never>?
    @State private var lastQuery = ""
    @State private var collections: [OnlineCollection] = []
    @State private var hiddenAds = 0
    @State private var openColl: OnlineCollection?
    @State private var mixes: [OnlineCollection] = []
    @State private var mixesLoading = false
    @State private var suggestions: [String] = []
    @State private var recentSearches = RecentSearches.list
    @State private var askLink: LinkImport.Link?
    @State private var suggestTask: Task<Void, Never>?
    @ObservedObject private var saved = OnlineDownloads.shared
    @FocusState private var focused: Bool
    // read here so the chips follow the switches in Settings → Online sources
    @AppStorage("music_preset_audius") private var pAudius = true
    @AppStorage("music_preset_archive") private var pArchive = true
    @AppStorage("music_preset_ccmixter") private var pCC = true
    @AppStorage("music_preset_jamendo") private var pJam = false
    @AppStorage("music_preset_itunes") private var pItunes = true
    @AppStorage("music_jamendo_id") private var jamId = ""
    @AppStorage("music_web_sites") private var webData = Data()

    private var searching: Bool { !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// "all", or the chosen sources' ids joined with commas (any number of them).
    private func includes(_ id: String) -> Bool { filter == "all" || filter.split(separator: ",").contains(Substring(id)) }
    private func toggle(_ id: String) {
        let ids = OnlineSource.all(st.onlineSources).map { $0.id }
        var on = Set(filter == "all" ? [] : filter.split(separator: ",").map(String.init)).intersection(ids)
        if on.contains(id) { on.remove(id) } else { on.insert(id) }
        filter = (on.isEmpty || on.count >= ids.count) ? "all" : ids.filter { on.contains($0) }.joined(separator: ",")
        if searched { run() }
    }

    var body: some View {
        let sources = OnlineSource.all(st.onlineSources)
        let _ = (pAudius, pArchive, pCC, pJam, pItunes, jamId, webData)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.ink.opacity(0.5))
                TextField("Search songs online", text: $q)
                    .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search).onSubmit { suggestions = []; run() }
                if q.isEmpty, UIPasteboard.general.hasStrings {
                    Button {
                        if let s = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { q = s; run() }
                    } label: { Image(systemName: "doc.on.clipboard").foregroundStyle(Color.ink.opacity(0.5)) }
                }
                if !q.isEmpty {
                    Button { q = ""; results = []; collections = []; searched = false; task?.cancel(); loading = false; lastQuery = ""; suggestions = []; suggestTask?.cancel() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.ink.opacity(0.5))
                    }
                }
            }
            .foregroundStyle(Color.ink).padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.ink.opacity(0.08)))
            .padding(.horizontal, 16).padding(.top, 8)

            if !suggestions.isEmpty && focused { suggestionList }
            else if !searching && !recentSearches.isEmpty { recentSearchList }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("all", "All")
                    ForEach(sources) { chip($0.id, $0.name) }
                }.padding(.horizontal, 16).padding(.vertical, 10)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !searching && (!mixes.isEmpty || mixesLoading) { mixesStrip }
                    if !searching && !st.onlineRecent.isEmpty { recent(grid: true) }
                    if !searching && !saved.entries.isEmpty { savedShelf }
                    if loading && results.isEmpty {
                        HStack { Spacer(); PumaLoader(); Spacer() }.padding(24)
                    } else if !results.isEmpty || !collections.isEmpty {
                        if !collections.isEmpty { collectionsStrip }
                        if !ownCopies.isEmpty { ownCopySection }
                        HStack(spacing: 8) {
                            Text("RESULTS").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
                            if loading { PumaLoader(size: 14) }
                        }.padding(.horizontal, 16).padding(.bottom, 4)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 8)], spacing: 0) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { i, s in OnlineRow(song: s, list: results, index: i) }
                        }
                        if hiddenAds > 0 {
                            Text("\(hiddenAds) ad\(hiddenAds == 1 ? "" : "s") hidden").font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.65))
                                .frame(maxWidth: .infinity).padding(.top, 10)
                        }
                    } else if searched {
                        Text("No results. Try another search or source.")
                            .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Color.ink.opacity(0.65))
                            .frame(maxWidth: .infinity).padding(28)
                    }
                    if searching && !st.onlineRecent.isEmpty { recent(grid: false).padding(.top, 14) }
                }
                .padding(.bottom, 90)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: q) { _, v in schedule(v); fetchSuggestions(v) }
        // the pager builds this page early: load websites only once it is really on screen
        .task(id: ui.mainPage == 5) {
            guard ui.mainPage == 5 else { return }
            try? await Task.sleep(nanoseconds: 600_000_000)
            if !Task.isCancelled { await loadMixes(force: false) }
        }
        // signing in or out changes what the site shows: forget what was kept and look again
        .onReceive(NotificationCenter.default.publisher(for: WebAccount.changed)) { _ in
            results = []; collections = []; searched = false; lastQuery = ""
            ui.onlineCache = ("", [], false, "all")
            if searching { run(keepKeyboard: true) }
            Task { await loadMixes(force: true) }
        }
        .sheet(item: $openColl) { c in OnlineCollectionSheet(coll: c).environmentObject(st).environmentObject(online).environmentObject(ui) }
        .confirmationDialog("What is this link?", isPresented: Binding(get: { askLink != nil }, set: { if !$0 { askLink = nil } }), titleVisibility: .visible, presenting: askLink) { l in
            Button("A playlist: import its songs") { openColl = LinkImport.collection(l) }
            Button("One song: play it") { online.play([LinkImport.song(l)], start: 0) }
            Button("Cancel", role: .cancel) {}
        } message: { l in Text(l.site.name) }
        .onAppear {
            (q, results, searched, filter) = ui.onlineCache
            let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
            lastQuery = searched ? t : ""
            if !t.isEmpty {
                // coming back to a search: show it again at once (a search still on its way is not cancelled by leaving the page)
                let key = OnlineSearchCache.key(t, filter, OnlineSource.all(st.onlineSources).filter { includes($0.id) })
                if let hit = OnlineSearchCache.get(key) { results = hit.results; collections = hit.collections; hiddenAds = hit.hidden; searched = true; lastQuery = t; loading = false }
                else if !searched { run(keepKeyboard: true) }
            }
        }
        .onDisappear { ui.onlineCache = (q, results, searched && !results.isEmpty, filter) }
    }

    private func chip(_ id: String, _ title: String) -> some View {
        let sel = id == "all" ? filter == "all" : (filter != "all" && includes(id))
        return Button { if id == "all" { filter = "all"; if searched { run() } } else { toggle(id) } } label: {
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                .foregroundStyle(sel ? Color.black : Color.ink)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Capsule().fill(sel ? st.accentColor : Color.ink.opacity(0.10)))
        }
    }

    /// The playlists ("mixes") of your websites' home pages. They are kept, so they do not load again every time.
    private var mixesStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("MIXES").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
                if mixesLoading { PumaLoader(size: 14) }
                Spacer()
                Button { Task { await loadMixes(force: true) } } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink.opacity(0.7))
                }.disabled(mixesLoading)
            }.padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(mixes) { c in
                        VStack(alignment: .leading, spacing: 4) {
                            OnlineThumb(url: c.artwork, size: 112, corner: 12)
                            Text(c.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.ink).lineLimit(1)
                            Text(c.subtitle).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
                        }
                        .frame(width: 112)
                        .contentShape(Rectangle())
                        .onTapGesture { openColl = c }
                    }
                }.padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 14)
    }

    /// Shows the saved mixes at once and looks at the sites' home pages again only when they are older than 6 hours (or when asked).
    @MainActor private func loadMixes(force: Bool) async {
        let sites = OnlinePrefs.webSites
        var shown: [OnlineCollection] = []
        var stale: [WebSite] = []
        for w in sites {
            if force { MixCache.expire(w.id); EmptyMixes.seen[w.home] = nil }
            else if let at = EmptyMixes.seen[w.home], Date().timeIntervalSince(at) < 120 { continue }
            if let c = MixCache.load(w.id) { shown += c.items; if !c.fresh { stale.append(w) } } else { stale.append(w) }
        }
        mixes = shown
        guard !stale.isEmpty, !mixesLoading, !searching, !loading else { return }
        mixesLoading = true
        defer { mixesLoading = false }
        for w in stale {
            let got = await WebEngine.homeMixes(w)
            if got.isEmpty { EmptyMixes.seen[w.home] = Date() }
            if !got.isEmpty { MixCache.save(w.id, got) }
        }
        var again: [OnlineCollection] = []
        for w in sites { if let c = MixCache.load(w.id) { again += c.items } }
        mixes = again
    }

    /// Artists and playlists that match the search (a movie or an artist name finds its playlists here).
    private var collectionsStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ARTISTS, ALBUMS & PLAYLISTS").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(collections) { c in
                        VStack(alignment: .leading, spacing: 4) {
                            OnlineThumb(url: c.artwork, size: 112, corner: c.kind == .artist ? 56 : 12)
                            Text(c.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.ink).lineLimit(1)
                            Text(c.kind == .artist ? "Artist · \(c.subtitle)" : (c.kind == .album ? "Album · \(c.subtitle)" : c.subtitle)).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
                        }
                        .frame(width: 112)
                        .contentShape(Rectangle())
                        .onTapGesture { openColl = c }
                    }
                }.padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 14)
    }

    /// Songs you already own that match the search (so you don't settle for a 30 second clip).
    private var ownCopies: [Song] { searched ? LocalMatch.find(q, in: lib.songs) : [] }

    private var ownCopySection: some View {
        let list = ownCopies
        return VStack(alignment: .leading, spacing: 2) {
            Text("IN YOUR LIBRARY").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
                .padding(.horizontal, 16).padding(.bottom, 4)
            ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                HStack(spacing: 12) {
                    OnlineThumb(url: nil)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.title).font(.system(size: 17)).foregroundStyle(Color.ink).lineLimit(1)
                        Text("\(s.artist.isEmpty ? "" : s.artist + " · ")On this iPad").font(.system(size: 14)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "play.fill").foregroundStyle(Color.ink.opacity(0.7)).padding(.trailing, 16)
                }
                .padding(.leading, 12).padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture { online.stop(); player.playList(list, start: i) }
            }
        }
        .padding(.bottom, 14)
    }

    /// Songs saved on this iPad (they play without the internet).
    private var savedShelf: some View {
        let list = saved.songs
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SAVED ON THIS IPAD · \(OnlineDownloads.sizeText(saved.totalBytes))").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
                Spacer()
                Button("Remove all") { saved.removeAll() }.font(.system(size: 13)).foregroundStyle(Color.ink.opacity(0.6))
            }.padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                        VStack(alignment: .leading, spacing: 4) {
                            OnlineThumb(url: s.artwork, size: 112, corner: 12)
                            Text(s.title).font(.system(size: 14, weight: .medium)).foregroundStyle(online.active && online.current?.id == s.id ? st.accentColor : Color.ink).lineLimit(1)
                            Text(OnlineDownloads.sizeText(saved.bytes(s.id))).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
                        }
                        .frame(width: 112)
                        .contentShape(Rectangle())
                        .onTapGesture { online.play(list, start: i) }
                        .contextMenu {
                            Button("Add to playlist") { ui.addToOnline = s }
                            Button("Remove from this iPad", role: .destructive) { saved.remove(s.id) }
                        }
                    }
                }.padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.ink.opacity(0.05)))
        .padding(.horizontal, 12).padding(.bottom, 14)
    }

    /// Recently played: every song in a grid with as many rows as it needs while nothing is searched, one row to scroll once results are on screen.
    private func recent(grid: Bool) -> some View {
        func cell(_ i: Int, _ s: OnlineSong) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                OnlineThumb(url: s.artwork, size: 112, corner: 12)
                Text(s.title).font(.system(size: 14, weight: .medium)).foregroundStyle(online.active && online.current?.id == s.id ? st.accentColor : Color.ink).lineLimit(1)
                Text(s.artist.isEmpty ? s.source : s.artist).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
            }
            .frame(width: 112, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { online.play(st.onlineRecent, start: i) }
            .contextMenu { Button("Add to playlist") { ui.addToOnline = s } }
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("RECENTLY PLAYED").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
                Spacer()
                Button("Clear") { st.clearRecent() }.font(.system(size: 13)).foregroundStyle(Color.ink.opacity(0.6))
            }.padding(.horizontal, 16)
            if grid {
                RecentCluster(songs: st.onlineRecent) { i, s, d in
                    VStack(spacing: 6) {
                        OnlineThumb(url: s.artwork, size: d, corner: 0).clipShape(WavyCircle())
                        Text(s.title).font(.system(size: d > 200 ? 17 : 13, weight: .medium)).lineLimit(1)
                            .foregroundStyle(online.active && online.current?.id == s.id ? st.accentColor : Color.ink)
                    }
                    .frame(width: d)
                    .contentShape(Rectangle())
                    .onTapGesture { online.play(st.onlineRecent, start: i) }
                    .contextMenu { Button("Add to playlist") { ui.addToOnline = s } }
                }.padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(Array(st.onlineRecent.enumerated()), id: \.element.id) { i, s in cell(i, s) }
                    }.padding(.horizontal, 16)
                }
            }
        }
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.ink.opacity(0.05)))
        .padding(.horizontal, 12).padding(.bottom, 14)
    }

    /// Typing only shows suggestions (see fetchSuggestions); nothing is searched until you press search or pick one.
    private func schedule(_ v: String) {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { task?.cancel(); results = []; collections = []; searched = false; loading = false; lastQuery = "" }
    }

    /// What your website's own search box offers under the typed words. Picking one searches it.
    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suggestions.prefix(8), id: \.self) { s in
                Button { q = s; suggestions = []; run() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.45))
                        Text(s).font(.system(size: 15)).foregroundStyle(Color.ink).lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.left").font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.35))
                            .onTapGesture { q = s }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
                }
                if s != suggestions.prefix(8).last { Divider().overlay(Color.ink.opacity(0.08)) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.ink.opacity(0.10)))
        .padding(.horizontal, 16).padding(.top, 6)
        .transition(.opacity)
    }

    /// The last searches, under the search bar while nothing is typed.
    private var recentSearchList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("RECENT SEARCHES").font(.system(size: 11, weight: .semibold)).foregroundStyle(st.accentColor)
                Spacer()
                Button("Clear") { RecentSearches.clear(); recentSearches = [] }.font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.6))
            }.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
            ForEach(recentSearches.prefix(6), id: \.self) { s in
                HStack(spacing: 10) {
                    Button { q = s; suggestions = []; run() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath").font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.45))
                            Text(s).font(.system(size: 15)).foregroundStyle(Color.ink).lineLimit(1)
                            Spacer()
                        }.contentShape(Rectangle())
                    }
                    Button { RecentSearches.remove(s); recentSearches = RecentSearches.list } label: {
                        Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Color.ink.opacity(0.4)).frame(width: 28, height: 28)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.ink.opacity(0.07)))
        .padding(.horizontal, 16).padding(.top, 6)
    }

    private func fetchSuggestions(_ v: String) {
        suggestTask?.cancel()
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != lastQuery, !LinkImport.looksLikeLink(t) else { suggestions = []; return }
        // at once: your earlier searches that contain the typed words
        let local = RecentSearches.list.filter { $0.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) != nil && $0.caseInsensitiveCompare(t) != .orderedSame }
        suggestions = Array(local.prefix(4))
        let sites = OnlineSource.all(st.onlineSources).filter { $0.kind == .web && includes($0.id) }
            .compactMap { src in OnlinePrefs.webSites.first { "web:" + $0.id == src.id } }
        guard t.count >= 2, !sites.isEmpty else { return }
        suggestTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            if Task.isCancelled { return }
            var list: [String] = []
            for site in sites {
                for s in await WebEngine.suggest(site, t) where !list.contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) { list.append(s) }
                if Task.isCancelled { return }
            }
            for s in local where !list.contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) { list.append(s) }
            if q.trimmingCharacters(in: .whitespacesAndNewlines) == t && !list.isEmpty { suggestions = list }
        }
    }

    private func run(keepKeyboard: Bool = false, webToo: Bool = true) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        guard !t.isEmpty else { results = []; collections = []; searched = false; loading = false; lastQuery = ""; return }
        // a pasted link of one of your websites: a playlist is imported, a song is played
        if LinkImport.looksLikeLink(t) {
            if keepKeyboard { return }
            focused = false
            if let l = LinkImport.parse(t, sites: OnlinePrefs.webSites) {
                q = ""
                switch l.kind {
                case .playlist: openColl = LinkImport.collection(l)
                case .song: online.play([LinkImport.song(l)], start: 0)
                case .unknown: askLink = l
                }
            } else { ui.toast("That link is not from one of your websites, or is not a safe https link.", color: .orange) }
            return
        }
        if !keepKeyboard { focused = false; RecentSearches.add(t); recentSearches = RecentSearches.list }
        lastQuery = t
        searched = true
        var chosen = OnlineSource.all(st.onlineSources).filter { includes($0.id) && (webToo || $0.kind != .web) }
        if chosen.isEmpty && filter != "all" {            // the chosen places were removed meanwhile: search everywhere
            filter = "all"
            chosen = OnlineSource.all(st.onlineSources).filter { webToo || $0.kind != .web }
        }
        if chosen.isEmpty { results = []; collections = []; searched = false; loading = false; lastQuery = ""; return }
        let key = OnlineSearchCache.key(t, filter, chosen)
        // seen before: show it again, no search
        if let hit = OnlineSearchCache.get(key) { results = hit.results; collections = hit.collections; hiddenAds = hit.hidden; loading = false; return }
        loading = true
        // your websites are slower (a hidden browser opens them), so the other sources are shown first and yours are added when they answer
        let webs = chosen.filter { $0.kind == .web }
        let rest = chosen.filter { $0.kind != .web }
        let wantCollections = includes("audius")
        let intent = LangSearch.intent(t)
        let wantApple = intent != nil && includes("itunes") && OnlinePrefs.enabled("itunes")
        // "tamil love songs" asks for what is popular in a language: only the other words ("love") are matched against titles
        let scoreQuery = intent?.extra ?? t
        task = Task { @MainActor in
            if !webs.isEmpty { WebEngine.beginSearch() }
            async let webRes = OnlineSearch.merged(webs, t, natural: true)
            async let extra: [OnlineCollection] = wantCollections ? OnlineSearch.collections(intent.map { "\($0.language) \($0.extra)".trimmingCharacters(in: .whitespaces) } ?? t) : []
            async let langSongs: [OnlineSong] = wantApple ? LangSearch.songs(intent!) : []
            async let langAlbums: [OnlineCollection] = wantApple ? LangSearch.albums(intent!) : []
            let merged = await OnlineSearch.merged(rest, t, natural: true)
            let cols = await extra
            let ls = await langSongs
            let albums = await langAlbums
            if Task.isCancelled { return }
            let have = Set(ls.map { $0.id })
            let base = ls + merged.songs.filter { !have.contains($0.id) }
            let boosted = Set(ls.map { $0.id })
            let baseCols = albums + cols
            // every source in ONE list, the best answer to what was typed on top
            results = Relevance.rank(base, scoreQuery, boosted: boosted)
            hiddenAds = merged.hidden
            collections = baseCols
            var unfinished = false
            if !webs.isEmpty {
                var w = await webRes
                if Task.isCancelled { return }
                // a website that did not finish (slow page, or the hidden browser was busy) is asked once more
                unfinished = webs.contains { WebEngine.isUnfinished($0.id) }
                if unfinished {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    if Task.isCancelled { return }
                    w = await OnlineSearch.merged(webs, t, natural: true)
                    if Task.isCancelled { return }
                    unfinished = webs.contains { WebEngine.isUnfinished($0.id) }
                }
                let all = w.songs + base.filter { b in !w.songs.contains { OnlineSearch.sameSong($0, b) } }
                results = Relevance.rank(all, scoreQuery, boosted: boosted)
                collections = WebEngine.lastCollections.isEmpty ? baseCols : WebEngine.lastCollections + baseCols      // your playlists first
                hiddenAds = merged.hidden + w.hidden
            }
            loading = false
            if !unfinished { OnlineSearchCache.put(key, results, collections, hiddenAds) }          // an answer that is missing a website is never kept
        }
    }
}

/// The songs of one artist or online playlist.
struct OnlineCollectionSheet: View {
    let coll: OnlineCollection
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var online: OnlinePlayer
    @EnvironmentObject var ui: MusicUI
    @Environment(\.dismiss) private var dismiss
    @State private var songs: [OnlineSong] = []
    @State private var loading = true
    @State private var shownTitle = ""
    private var name: String { shownTitle.isEmpty ? coll.title : shownTitle }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        OnlineThumb(url: coll.artwork, size: 96, corner: coll.kind == .artist ? 48 : 14)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name).font(.system(size: 20, weight: .bold)).foregroundStyle(Color.ink).lineLimit(2)
                            Text(coll.subtitle).font(.system(size: 13)).foregroundStyle(Color.ink.opacity(0.65))
                        }
                        Spacer()
                    }.padding(16)
                    HStack(spacing: 10) {
                        Button("Play") { online.play(songs, start: 0); dismiss() }.buttonStyle(.borderedProminent).disabled(songs.isEmpty)
                        Button("Shuffle") { online.play(songs.shuffled(), start: 0); dismiss() }.buttonStyle(.bordered).disabled(songs.isEmpty)
                        Button("Save as playlist") {
                            for s in songs { st.addToOnlinePlaylist(name, s) }
                            ui.toast("Saved as “\(name)”")
                        }.buttonStyle(.bordered).disabled(songs.isEmpty)
                        Spacer()
                    }.padding(.horizontal, 16).padding(.bottom, 8)
                    if loading { PumaLoader().padding(30) }
                    else if songs.isEmpty { Text("Nothing to play here.").font(.footnote).foregroundStyle(Color.ink.opacity(0.65)).padding(30) }
                    else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 8)], spacing: 0) {
                            ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in OnlineRow(song: s, list: songs, index: i) }
                        }
                    }
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(coll.kind == .artist ? "Artist" : (coll.kind == .album ? "Album" : "Playlist")).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task {
                songs = await OnlineSearch.tracks(of: coll)
                loading = false
                if coll.title == LinkImport.playlistTitle {
                    let t = LinkImport.clean(WebEngine.lastPlaylistTitle, site: OnlinePrefs.webSites.first { $0.id == coll.rawId }?.name)
                    if !t.isEmpty { shownTitle = t }
                }
            }
        }
        .preferredColorScheme(.dark)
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
                MixedAddSection(items: [MixedItem(online: song)], done: { n in ui.toast("Added to \(n)"); dismiss() })
            }
            .navigationTitle("Add to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .presentationDetents([.medium])
    }
}

/// Settings → Online sources: extra places to search for songs.
/// Settings → Online sources: one page. The built-in places, your own sources and your websites sit on it; adding a source or a website opens its own tray.
struct OnlineSourcesPage: View {
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @State private var rev = 0
    @State private var addSource = false
    @State private var addSite = false
    @State private var editSite: WebSite?
    @State private var loginSite: WebSite?

    private func card<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.ink.opacity(0.06)))
    }
    private func note(_ t: String) -> some View { Text(t).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.65)) }

    var body: some View {
        let _ = rev
        return VStack(spacing: 0) {
            MusicTopBar("Online sources")
            ScrollView {
                VStack(spacing: 12) {
                    card("BUILT-IN SOURCES") {
                        note("Switch the places the Online tab searches on or off.")
                        ForEach(OnlinePrefs.presets, id: \.id) { p in
                            VStack(alignment: .leading, spacing: 3) {
                                Toggle(p.name, isOn: Binding(get: { OnlinePrefs.enabled(p.id) }, set: { OnlinePrefs.set(p.id, $0); rev += 1 })).tint(st.accentColor)
                                note(p.note)
                                if p.id == "jamendo" {
                                    TextField("Jamendo client ID", text: Binding(get: { OnlinePrefs.jamendoId }, set: { OnlinePrefs.jamendoId = $0; rev += 1 }))
                                        .textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote)
                                        .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.ink.opacity(0.08)))
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    card("YOUR SOURCES") {
                        if st.onlineSources.isEmpty { note("None yet.") }
                        ForEach(st.onlineSources, id: \.self) { src in
                            HStack {
                                Text(src).font(.system(size: 13)).lineLimit(2)
                                Spacer()
                                Button { st.onlineSources.removeAll { $0 == src } } label: { Image(systemName: "xmark").foregroundStyle(Color.ink.opacity(0.6)) }
                            }
                        }
                        Button { addSource = true } label: { Label("Add a source", systemImage: "plus.circle") }.foregroundStyle(st.accentColor)
                    }

                    card("YOUR WEBSITES") {
                        note("A website is opened in a hidden browser: the app searches it, lists what it finds in the Online tab and plays songs from it.")
                        ForEach(OnlinePrefs.webSites) { w in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top) {
                                    Button { editSite = w } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(w.name)
                                            Text(w.home).font(.caption).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
                                            if !w.searchUrl.isEmpty { Text("search page: " + w.searchUrl).font(.caption2).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1) }
                                        }
                                    }.buttonStyle(.plain)
                                    Spacer()
                                    Button { OnlinePrefs.removeWebSite(w.id); rev += 1 } label: { Image(systemName: "xmark").foregroundStyle(Color.ink.opacity(0.6)) }
                                }
                                WebLoginRow(site: w) { loginSite = w }
                                SiteHealthRow(site: w)
                            }
                            .padding(.vertical, 4)
                        }
                        Button { addSite = true } label: { Label("Add a website", systemImage: "plus.circle") }.foregroundStyle(st.accentColor)
                        Divider().overlay(Color.ink.opacity(0.1))
                        Toggle("Play with the app's own player", isOn: Binding(get: { OnlinePrefs.webNative }, set: { OnlinePrefs.webNative = $0; rev += 1 })).tint(st.accentColor)
                        note("On: the app reads the audio address from your page and plays it itself, so it keeps going with the screen off and the lock screen controls work like for any song (and a song can be saved on this iPad). If it cannot play an address, your page plays the song instead. Off: your page always plays the song.")
                    }

                    card("PROTECTION") {
                        Toggle("Secure streaming", isOn: Binding(get: { OnlinePrefs.secure }, set: { OnlinePrefs.secure = $0; rev += 1 })).tint(st.accentColor)
                        note("HTTPS links only, nothing that points into your own network, no cookies or cache, a size limit on search answers, and each song's link is checked (where it really goes, and that it is audio) before it plays.")
                    }

                    card("PLAYBACK") { PlaybackCard() }

                    card("DATA SAVING") {
                        Toggle("Save data while only listening", isOn: Binding(get: { OnlinePrefs.saveData }, set: { OnlinePrefs.saveData = $0; rev += 1 })).tint(st.accentColor)
                        note("A song from your websites is a video. While the picture is hidden it plays at the site's lowest picture quality (the sound stays), and the best quality is used again when you open the video.")
                        Toggle("Show the video only on Wi-Fi", isOn: Binding(get: { OnlinePrefs.videoWifiOnly }, set: { OnlinePrefs.videoWifiOnly = $0; rev += 1 })).tint(st.accentColor)
                        note("On mobile data (or Personal Hotspot, or Low Data Mode) the video panel stays closed unless you tap Show anyway.")
                    }

                    card("BACKUP AND RESTORE") { BackupCard() }

                    card("FILTERS") {
                        Toggle("Block ads", isOn: Binding(get: { OnlinePrefs.adBlock }, set: { OnlinePrefs.adBlock = $0; rev += 1 })).tint(st.accentColor)
                        note("Hides advert and sponsored clips and anything served from an ad network. On your websites it also mutes and skips adverts that the page's player plays before, in the middle of, or after a song, and the hidden browser refuses ad requests itself.")
                    }
                }
                .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 100)
                .foregroundStyle(Color.ink)
            }
            MiniPlayer()
        }
        .sheet(isPresented: $addSource, onDismiss: { rev += 1 }) { AddSourceSheet() }
        .sheet(isPresented: $addSite, onDismiss: { rev += 1 }) { WebSiteSheet() }
        .sheet(item: $editSite, onDismiss: { rev += 1 }) { WebSiteSheet(editing: $0) }
        .sheet(item: $loginSite, onDismiss: { rev += 1 }) { WebLoginSheet(site: $0) }
    }
}

/// Add a source: a link to search with, tested before it is added.
struct AddSourceSheet: View {
    @EnvironmentObject var st: MusicSettings
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var testNote: String?
    @State private var testing = false

    private var trimmed: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { trimmed.lowercased().hasPrefix("https://") }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("A link with {q} in it, like https://example.com/search?q={q}, is asked for JSON and the tracks in the answer are played. A link without {q} is treated as an Audius-compatible server.")
                        .font(.footnote).foregroundStyle(.secondary)
                    TextField("https://…?q={q}", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .onChange(of: url) { _, _ in testNote = nil }
                }
                Section {
                    Button(testing ? "Testing…" : "Test") { test() }.disabled(!valid || testing)
                    if testing { PumaLoader(size: 22) }
                    if let testNote { Text(testNote).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Add a source").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add") { st.addOnlineSource(trimmed); dismiss() }.disabled(!valid) }
            }
        }
        .presentationDetents([.medium, .large])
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


/// Settings → Online sources → Add a website: the address, and (only if the guess is wrong) how to read its pages.
struct WebSiteSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let editing: WebSite?
    private let video: Bool
    @State private var name: String
    @State private var home: String
    @State private var search: String
    @State private var more: Bool
    @State private var item: String
    @State private var title: String
    @State private var artist: String
    @State private var art: String
    @State private var link: String
    @State private var play: String

    init(editing e: WebSite? = nil, video: Bool = false) {
        editing = e
        self.video = video
        _word = State(initialValue: video ? "video" : "back in black")
        _name = State(initialValue: e?.name ?? "")
        _home = State(initialValue: e?.home ?? "https://")
        _search = State(initialValue: e?.searchUrl ?? "")
        _item = State(initialValue: e?.item ?? "")
        _title = State(initialValue: e?.title ?? "")
        _artist = State(initialValue: e?.artist ?? "")
        _art = State(initialValue: e?.art ?? "")
        _link = State(initialValue: e?.link ?? "")
        _play = State(initialValue: e?.play ?? "")
        _more = State(initialValue: !(e?.item.isEmpty ?? true) || !(e?.title.isEmpty ?? true) || !(e?.link.isEmpty ?? true) || !(e?.play.isEmpty ?? true))
    }
    @State private var word: String
    @State private var note: String?
    @State private var testing = false

    private var site: WebSite {
        let h = home.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return WebSite(name: n.isEmpty ? (URL(string: h)?.host ?? h) : n, home: h, searchUrl: search.trimmingCharacters(in: .whitespacesAndNewlines),
                       item: item.trimmingCharacters(in: .whitespacesAndNewlines), title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                       artist: artist.trimmingCharacters(in: .whitespacesAndNewlines), art: art.trimmingCharacters(in: .whitespacesAndNewlines),
                       link: link.trimmingCharacters(in: .whitespacesAndNewlines), play: play.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private var valid: Bool { let h = home.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(); return h.hasPrefix("https://") && SecureStream.allowed(h) && !site.host.isEmpty }

    private func field(_ hint: String, _ text: Binding<String>) -> some View {
        TextField(hint, text: text).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote)
            .onChange(of: text.wrappedValue) { _, _ in note = nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    field("Name (optional)", $name)
                    field("https://mysite.com", $home).keyboardType(.URL)
                    field("Search page, e.g. https://mysite.com/search?q={q}  (optional)", $search).keyboardType(.URL)
                    Text("Without a search page the app types into the site's own search box, and remembers the page it lands on. If searches stop finding anything, clear the search page above.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !search.isEmpty { Button("Clear the search page") { search = "" } }
                }
                Section {
                    Button(more ? "Hide reading options" : "Reading options (only if results are wrong)") { more.toggle() }
                    if more {
                        Text("CSS selectors. The app guesses these when they are empty.").font(.caption).foregroundStyle(.secondary)
                        field("One result, e.g. .song-card", $item)
                        field("Title inside a result", $title)
                        field("Artist inside a result", $artist)
                        field("Cover inside a result", $art)
                        field("Link to the song page", $link)
                        field("Play button on the song page", $play)
                    }
                }
                Section("Test") {
                    field("Word to test with", $word)
                    Button(testing ? "Testing…" : "Test search") {
                        testing = true; note = nil
                        let s = site, w = word.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { @MainActor in
                            let r = await WebEngine.search(s, w.isEmpty ? "a" : w)
                            testing = false
                            let kind = video ? "videos" : "songs"
                            note = r.isEmpty ? "No \(kind) came back for “\(w)”.\n\nWhat the app saw:\n" + WebEngine.lastDiag : "Found \(r.count) \(kind), e.g. “\(r[0].title)”."
                        }
                    }.disabled(!valid || testing)
                    if testing { PumaLoader(size: 22) }
                    if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                    if !valid && home.count > 8 { Text("Needs a public https:// address.").font(.caption).foregroundStyle(.red) }
                }
            }
            .navigationTitle(editing == nil ? "Add a website" : "Edit website").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editing == nil ? "Add" : "Save") {
                        if video {
                            if let e = editing, e.id != site.id { VideoWebPrefs.remove(e.id) }
                            VideoWebPrefs.add(site)
                        } else {
                            if let e = editing, e.id != site.id { OnlinePrefs.removeWebSite(e.id) }
                            OnlinePrefs.addWebSite(site)
                        }
                        dismiss()
                    }.disabled(!valid)
                }
            }
        }
    }
}
