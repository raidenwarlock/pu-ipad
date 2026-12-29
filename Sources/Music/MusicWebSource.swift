import SwiftUI
import WebKit
import UIKit

// ======================================================================================================
// Website sources: your own website used as a music source through a hidden browser (a WKWebView that is
// never shown). Searching opens the site in it and reads the results; playing opens the song's page in it
// and lets the page's own player make the sound (or, with "Play with the app's own player", the app only
// reads the audio address from the page and plays it itself). The page-side script is WebScript.swift.
// ======================================================================================================

// MARK: - model

/// A website added as a source. Only `name` and `home` are required; the rest tunes how its pages are read.
struct WebSite: Codable, Hashable, Identifiable {
    var name: String
    var home: String
    var searchUrl = ""        // e.g. https://mysite.com/search?q={q}. Empty: the engine types into the site's own search box
    var item = ""             // CSS selector of one result card (optional, otherwise guessed)
    var title = ""
    var artist = ""
    var art = ""
    var link = ""
    var play = ""
    var type: Int? = nil      // nil or 1: normal site. 2: plain rows, opens a song page with a Play button
    var isT2: Bool { type == 2 }

    /// A short stable id made from the address (FNV-1a), so the same site always has the same id.
    var id: String { "w" + WebText.fnv(WebSite.trimEnd(home.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())) }
    var host: String { (URL(string: home.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "").lowercased() }

    fileprivate static func trimEnd(_ s: String) -> String { var t = s; while t.hasSuffix("/") { t.removeLast() }; return t }

    var history: String? = nil          // the page listing recent searches, cleaned after recommendations

    func searchLink(_ q: String) -> String? {
        guard searchUrl.contains("{q}") || searchUrl.contains("{query}") else { return nil }
        let e = WebText.encode(q)
        return searchUrl.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "{query}", with: e).replacingOccurrences(of: "{q}", with: e)
    }

    /// How the page script should read this site's pages.
    func cfg() -> String {
        WebText.json(["item": item, "title": title, "artist": artist, "art": art, "link": link, "play": play, "ab": OnlinePrefs.adBlock, "t2": isT2])
    }
}

enum WebText {
    private static let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: safe) ?? s }
    /// A short stable hash (FNV-1a) as hex.
    static func fnv(_ s: String) -> String {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return String(h, radix: 16)
    }
    static func decode(_ s: String) -> String { s.removingPercentEncoding ?? s }

    /// A JavaScript string literal (quoted and escaped).
    static func quote(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed]), let t = String(data: d, encoding: .utf8) else { return "\"\"" }
        return t
    }

    static func json(_ o: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o), let t = String(data: d, encoding: .utf8) else { return "{}" }
        return t
    }

    static func parse(_ s: String?) -> [String: Any]? {
        guard let s, let d = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
}

/// What the `stream` of a website song holds: the page to open, plus (after "#pu:") hints for finding the song there.
/// a = direct audio link (fallback), t = title and q = search word (to find the song again), i = the site's own id, u = 1 if `url` is a search page.
struct WebRef {
    var url: String
    var audio: String? = nil
    var title: String? = nil
    var query: String? = nil
    var id: String? = nil
    var urlBased = false

    static let tag = "#pu:"

    func encode() -> String {
        var p: [String] = []
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { p.append(k + "=" + WebText.encode(v)) } }
        add("a", audio); add("t", title); add("q", query); add("i", id)
        if urlBased { p.append("u=1") }
        return p.isEmpty ? url : url + WebRef.tag + p.joined(separator: "&")
    }

    static func parse(_ stream: String) -> WebRef {
        guard let r = stream.range(of: tag) else { return WebRef(url: stream) }
        var m: [String: String] = [:]
        for part in stream[r.upperBound...].split(separator: "&", omittingEmptySubsequences: true) {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if let k = kv.first, !k.isEmpty { m[String(k)] = WebText.decode(kv.count > 1 ? String(kv[1]) : "") }
        }
        return WebRef(url: String(stream[..<r.lowerBound]), audio: m["a"], title: m["t"], query: m["q"], id: m["i"], urlBased: m["u"] == "1")
    }
}

// MARK: - the engine

@MainActor
enum WebEngine {
    /// A song that is ready: `src` is the address of its audio when the page revealed one (then the app plays it itself), else "" (the page plays it).
    struct Played { let src: String }

    /// What the page's player is doing right now.
    struct State {
        let playing: Bool
        let pos: Int          // ms
        let dur: Int          // ms
        let ended: Bool
        let buffering: Bool
        let err: Bool
        let ad: Bool          // an advert is running right now (the page script mutes and skips it): its time, length and end are not the song's
        let ads: Int          // how many adverts the page script has skipped on this page so far
    }

    /// The identity the pages are opened with. The audio request of "play with the app's own player" uses the same one.
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    static let userAgent = "Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private static var searchS: Session?
    private static var playS: Session?
    private static var searchGen = 0
    private static var suggestGen = 0
    private static var searchBusy = 0
    private static var siteGen: [String: Int] = [:]          // per website: a newer search of the SAME website replaces the older one
    private static var playGen = 0
    private static var watching = false

    /// What the hidden browser saw the last time a search found nothing (shown by "Test search").
    static var lastDiag = ""
    /// false = the last search of that website did not finish (slow page, or another job took the hidden browser): its answer is not to be kept.
    private static var completeBySite: [String: Bool] = [:]
    /// `sourceId` is the website's source id ("web:" + the site's id).
    static func isUnfinished(_ sourceId: String) -> Bool { completeBySite[String(sourceId.dropFirst(4))] == false }
    /// Why the last song would not start: what kind of player the page has (shown in the error message).
    static var lastPlayDiag = ""
    /// Playlists found by the last search (the Online tab shows them next to artists and albums).
    private static var colls: [String: [OnlineCollection]] = [:]
    private static var collOrder: [String] = []
    static var lastCollections: [OnlineCollection] { collOrder.flatMap { colls[$0] ?? [] } }
    /// A new round of searches: forget the playlists the last round found.
    static func beginSearch() { colls = [:]; collOrder = [] }

    static func isWebSong(_ s: OnlineSong) -> Bool { s.id.hasPrefix("web:") }
    static func siteFor(_ s: OnlineSong) -> WebSite? {
        let parts = s.id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count > 1 else { return nil }
        return OnlinePrefs.webSites.first { $0.id == String(parts[1]) }
    }

    private static let audioFile = try! NSRegularExpression(pattern: #"\.(mp3|m4a|aac|ogg|oga|opus|wav|flac|weba|mpga)(\?|#|$)"#, options: [.caseInsensitive])
    private static func isAudioFile(_ u: String) -> Bool { audioFile.firstMatch(in: u, range: NSRange(u.startIndex..., in: u)) != nil }

    fileprivate static func sameSite(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased(), y = b.lowercased()
        if x.isEmpty || y.isEmpty { return false }
        if x == y || x.hasSuffix("." + y) || y.hasSuffix("." + x) { return true }
        return x.split(separator: ".").suffix(2) == y.split(separator: ".").suffix(2)
    }
    private static func hostOf(_ u: String) -> String { URL(string: u)?.host ?? "" }

    // ------------------------------------------------------------ the hidden browsers

    private static func searcher() -> Session { if let s = searchS { mount(s); return s }; let s = Session(); searchS = s; mount(s); return s }
    private static func player() -> Session { if let s = playS { mount(s); return s }; let s = Session(); playS = s; mount(s); return s }

    /// The hidden pages sit behind the app's own screen, inside a window, so the browser still counts them as shown (some sites draw nothing otherwise).
    private static func mount(_ s: Session) {
        if !watching {
            watching = true
            NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in listOfSessions().forEach { mount($0) } }
            }
        }
        guard let w = hostWindow() else { return }
        if s.web.superview === w { return }
        s.web.removeFromSuperview()
        s.web.frame = w.bounds
        s.web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        w.insertSubview(s.web, at: 0)
    }
    private static func listOfSessions() -> [Session] {
        var l: [Session] = tabs
        if let s = searchS { l.append(s) }
        if let p = playS { l.append(p) }
        return l
    }

    // ---- the searching pages: one hidden page per website, at most `maxTabs` open together (more websites wait for a free page = the next batch)

    static let maxTabs = 4
    private static var tabs: [Session] = []
    private static var tabBusy: [Bool] = []
    private static var tabWaiters: [CheckedContinuation<Int, Never>] = []

    private static func leaseTab() async -> (Session, Int) {
        while true {
            if let i = tabBusy.firstIndex(of: false), i < tabs.count { tabBusy[i] = true; mount(tabs[i]); return (tabs[i], i) }
            if tabs.count < maxTabs {
                let s = Session()
                tabs.append(s); tabBusy.append(true)
                mount(s)
                return (s, tabs.count - 1)
            }
            let i = await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in tabWaiters.append(c) }
            if i >= 0 && i < tabs.count { mount(tabs[i]); return (tabs[i], i) }
        }
    }

    private static func returnTab(_ i: Int) {
        guard i < tabs.count, i < tabBusy.count else { return }
        if !tabWaiters.isEmpty {
            tabWaiters.removeFirst().resume(returning: i)            // handed straight to the next website in line
        } else {
            tabBusy[i] = false
            tabs[i].web.load(URLRequest(url: URL(string: "about:blank")!))        // an idle page does not keep a whole site in memory
        }
    }

    private static func hostWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState != .unattached }.flatMap { $0.windows }
        return windows.first(where: { $0.isKeyWindow }) ?? windows.first
    }

    /// The browser's web content process died: forget the pages, new ones are made on demand.
    fileprivate static func dropAll() {
        for s in listOfSessions() { s.web.removeFromSuperview() }
        searchS = nil; playS = nil
        tabs = []; tabBusy = []
        let w = tabWaiters; tabWaiters = []
        for c in w { c.resume(returning: -1) }
    }

    /// Unsafe addresses are refused in both browsers. Adverts are refused only in the PLAYING browser: blocking the searching browser
    /// can leave a site's own page empty (its scripts and data calls look like adverts), so no results were found.
    private static var safeRules: WKContentRuleList?
    private static var adRules: WKContentRuleList?

    /// The same safety and advert rules for another browser (the video websites' watch page).
    static func ruleLists(ads: Bool) async -> [WKContentRuleList] {
        if safeRules == nil {
            safeRules = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "pu_web_rules_safe_v2", encodedContentRuleList: ruleJSON(ads: false))
        }
        if adRules == nil {
            adRules = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "pu_web_rules_ads_v2", encodedContentRuleList: ruleJSON(ads: true))
        }
        var out: [WKContentRuleList] = []
        if let safeRules { out.append(safeRules) }
        if ads, let adRules { out.append(adRules) }
        return out
    }

    private static func refreshRules(_ s: Session, playing: Bool = false) async {
        if safeRules == nil {
            safeRules = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "pu_web_rules_safe_v2", encodedContentRuleList: ruleJSON(ads: false))
        }
        if adRules == nil {
            adRules = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "pu_web_rules_ads_v2", encodedContentRuleList: ruleJSON(ads: true))
        }
        let ucc = s.web.configuration.userContentController
        ucc.removeAllContentRuleLists()
        if let safeRules { ucc.add(safeRules) }
        if OnlinePrefs.adBlock, s === playS || playing, let adRules { ucc.add(adRules) }
    }

    private static func ruleJSON(ads: Bool) -> String {
        func rule(_ filter: String, types: [String]? = nil, thirdParty: Bool = false) -> [String: Any] {
            var t: [String: Any] = ["url-filter": filter, "url-filter-is-case-sensitive": false]
            if let types { t["resource-type"] = types }
            if thirdParty { t["load-type"] = ["third-party"] }
            return ["trigger": t, "action": ["type": "block"]]
        }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: ".", with: "\\.").replacingOccurrences(of: "-", with: "\\-") }
        var r: [[String: Any]] = []
        if !ads {
            // never plain http, never this iPad or the local network (the rule language has no "or", so one rule each)
            r.append(rule("^http://"))
            for h in ["localhost", "127\\.", "10\\.", "192\\.168\\.", "169\\.254\\.", "0\\.0\\.0\\.0", "\\["] { r.append(rule("^https?://" + h)) }
            for h in [".local", ".localhost", ".internal", ".lan", ".home"] { r.append(rule("^https?://[^/]*" + esc(h) + "[/:]")) }
        } else {
            // ad networks: any request (not a page you open) to such a host
            let sub = ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "popup"]
            for h in AdFilter.networkHosts { r.append(rule("^https?://[^/]*" + esc(h), types: sub, thirdParty: true)) }
            r.append(rule("^https?://ads\\.", types: sub, thirdParty: true))
            r.append(rule("^https?://[^/]*\\.ads\\.", types: sub, thirdParty: true))
            // ad calls to other sites: /ads/, /preroll.mp3, ?adid=… (the site's own calls are left alone)
            for w in AdFilter.pathWords {
                for sep in ["/", ".", "-", "_"] { r.append(rule("/" + esc(w) + esc(sep), types: sub, thirdParty: true)) }
            }
            for q in AdFilter.queryKeys { r.append(rule("[?&]" + q + "=", types: sub, thirdParty: true)) }
        }
        guard let d = try? JSONSerialization.data(withJSONObject: r), let t = String(data: d, encoding: .utf8) else { return "[]" }
        return t
    }

    internal static func navAllowed(_ s: Session, _ url: URL, mainFrame: Bool) -> Bool {
        if url.absoluteString == "about:blank" { return true }
        guard url.scheme?.lowercased() == "https", let h = url.host, !h.isEmpty else { return false }
        if SecureStream.privateHost(h) { return false }
        if !mainFrame { return true }
        return s.allowHost.isEmpty || sameSite(h, s.allowHost)
    }

    // ------------------------------------------------------------ searching

    /// Opens the site in the hidden browser, searches it and returns the songs found. Takes at most ~25 s.
    static func search(_ site: WebSite, _ q: String, onPartial: PartialResults? = nil) async -> [OnlineSong] { await runSearch(site, q, onPartial) }

    private static func runSearch(_ site: WebSite, _ q: String, _ onPartial: PartialResults?) async -> [OnlineSong] {
        let t0 = Date()
        lastDiag = ""
        let r = await runSearchInner(site, q, onPartial)
        // how this website did (shown under it in Online sources)
        if !Task.isCancelled, SecureStream.allowed(site.home) {
            let n = r.count + (colls[site.id]?.count ?? 0)
            SiteHealth.record(site.id, finished: completeBySite[site.id] != false, count: n,
                              ms: Int(Date().timeIntervalSince(t0) * 1000), diag: n == 0 ? lastDiag : "")
        }
        return r
    }

    private static func runSearchInner(_ site: WebSite, _ q: String, _ onPartial: PartialResults?) async -> [OnlineSong] {
        guard SecureStream.allowed(site.home) else { return [] }
        let first = await attempt(site, q, useSearchUrl: true, onPartial: onPartial)
        if !first.songs.isEmpty || !(colls[site.id] ?? []).isEmpty || Task.isCancelled {
            completeBySite[site.id] = first.finished && !Task.isCancelled
            return first.songs
        }
        // Nothing came back. The site may have drawn its results late, the saved search page may have been learned wrongly, or the site changed:
        // once more, typing into the site's own search box. If that finds songs the saved page is forgotten (a good one is learned again).
        try? await Task.sleep(nanoseconds: 700_000_000)
        if Task.isCancelled { completeBySite[site.id] = false; return first.songs }
        let again = await attempt(site, q, useSearchUrl: false, onPartial: onPartial)
        completeBySite[site.id] = again.finished && !Task.isCancelled
        if !again.songs.isEmpty, !site.searchUrl.isEmpty, OnlinePrefs.webSites.contains(where: { $0.id == site.id }) {
            var fixed = site; fixed.searchUrl = ""
            OnlinePrefs.addWebSite(fixed)
        }
        return again.songs
    }

    /// One search of one website in its own hidden page. `finished` = the page answered (even with nothing); false = it was too slow,
    /// failed, or a newer search of the same website replaced it.
    private static func attempt(_ site: WebSite, _ q: String, useSearchUrl: Bool, onPartial: PartialResults? = nil) async -> (songs: [OnlineSong], finished: Bool) {
        siteGen[site.id, default: 0] += 1
        let gen = siteGen[site.id] ?? 0
        func current() -> Bool { siteGen[site.id] == gen && !Task.isCancelled }
        searchBusy += 1; defer { searchBusy -= 1 }
        colls[site.id] = []
        if !collOrder.contains(site.id) { collOrder.append(site.id) }
        let (s, tab) = await leaseTab()
        defer { returnTab(tab) }
        if !current() { return ([], false) }
        await WebAccount.restoreIfNeeded(site)
        await refreshRules(s)
        s.allowHost = site.host; s.setDesktop(site.isT2)
        let direct = (useSearchUrl && !site.isT2) ? site.searchLink(q) : nil
        let start = direct ?? site.home.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SecureStream.allowed(start) else { return ([], true) }
        _ = await s.load(start, timeout: 15)
        let cfg = site.cfg()
        let query = WebText.quote(q)
        var launched = false
        var navAtLaunch = -1
        let end = Date().addingTimeInterval(22)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !current() { return ([], false) }
            let st = await s.state()
            switch st?["s"] as? String {
            case nil, "nolib":
                s.inject()
            // "idle" = a page without a running job. A fresh page (or a job lost without a new page): start the search.
            // A NEW page after we started (a search form reloaded the site): just read it.
            case "idle":
                if !launched || s.navCount == navAtLaunch { s.run("__pu.startSearch(\(query), \(cfg), \(direct != nil))") }
                else { s.run("__pu.startExtract(\(cfg))") }
                launched = true; navAtLaunch = s.navCount
            case "done":
                let l = songs(site, q, direct, st?["items"] as? [[String: Any]])
                if current() {
                    colls[site.id] = collections(site, st?["lists"] as? [[String: Any]])
                    if direct == nil, !site.isT2 { learnSearchUrl(site, q, st?["url"] as? String ?? "") }
                }
                if l.isEmpty && (colls[site.id] ?? []).isEmpty { lastDiag = await s.diag() }
                return (l, true)
            case "fail":
                lastDiag = "search failed: " + (st?["err"] as? String ?? "") + "\n" + (await s.diag())
                return ([], false)
            // the first screenful, while the page is still being scrolled for more
            case "running":
                if st?["partial"] as? Bool == true, let onPartial, current() {
                    onPartial(songs(site, q, direct, st?["items"] as? [[String: Any]]))
                }
            }
        }
        lastDiag = "timed out\n" + (await s.diag())
        return ([], false)
    }

    /// The site's search history page. remove = false: which of `terms` are listed. remove = true: presses Remove on each. nil = unreadable.
    static func history(_ site: WebSite, _ terms: [String], remove: Bool) async -> Set<String>? {
        let page = (site.history ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = page.isEmpty ? site.home.trimmingCharacters(in: .whitespacesAndNewlines) : page
        if terms.isEmpty || !SecureStream.allowed(url) || !sameSite(hostOf(url), site.host) { return nil }
        let (s, tab) = await leaseTab()
        defer { returnTab(tab) }
        await WebAccount.restoreIfNeeded(site)
        s.allowHost = site.host; s.setDesktop(site.isT2)
        _ = await s.load(url, timeout: 12)
        let list = WebText.json(["t": terms])
        var found = Set<String>(), misses = 0, turns = 0, read = false
        while turns < 30 && misses < 4 {
            turns += 1
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let raw = await s.evalString("(window.__pu?__pu.history((\(list)).t,\(remove)):null)"),
                  let data = raw.data(using: .utf8), let a = try? JSONSerialization.jsonObject(with: data) as? [String] else {
                s.inject(); misses += 1; continue
            }
            read = true
            found.formUnion(a)
            if !remove && !a.isEmpty { break }
            misses = a.isEmpty ? misses + 1 : 0
        }
        return read ? found : nil
    }

    /// The playlists in the signed-in website's library side bar (desktop page).
    static func library(_ site: WebSite) async -> [OnlineCollection] {
        guard let u = URL(string: site.home.trimmingCharacters(in: .whitespacesAndNewlines)), let h = u.host else { return [] }
        let url = "https://\(h)/collection/tracks"
        if !SecureStream.allowed(url) { return [] }
        let (s, tab) = await leaseTab()
        defer { s.setDesktop(false); returnTab(tab) }
        await WebAccount.restoreIfNeeded(site)
        s.allowHost = site.host; s.setDesktop(true)
        _ = await s.load(url, timeout: 15)
        var found: [[String: Any]] = [], same = 0, turns = 0
        while turns < 30 && !(same >= 5 && found.count > 1) {          // "Liked Songs" shows first, the others later
            turns += 1
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let raw = await s.evalString("(window.__pu?__pu.library():null)"), let data = raw.data(using: .utf8),
                  let a = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { s.inject(); continue }
            same = !a.isEmpty && a.count == found.count ? same + 1 : 0
            if a.count >= found.count { found = a }
        }
        return found.compactMap { o in
            guard let page = o["url"] as? String, SecureStream.allowed(page), sameSite(hostOf(page), site.host) else { return nil }
            let art = o["art"] as? String ?? ""
            return OnlineCollection(id: "webpl:\(site.id):" + WebText.fnv(page), kind: .playlist, title: o["title"] as? String ?? "Playlist", subtitle: site.name,
                                    artwork: SecureStream.allowed(art) ? art : nil, base: page, rawId: site.id)
        }
    }

    /// After a typed search worked, remember the results page's address as the site's search page: later searches open it directly.
    private static func learnSearchUrl(_ site: WebSite, _ q: String, _ url: String) {
        if !site.searchUrl.isEmpty || q.count < 3 || url.isEmpty || !SecureStream.allowed(url) { return }
        if !OnlinePrefs.webSites.contains(where: { $0.id == site.id }) { return }        // a Videos website is not added to Music's list
        if !sameSite(hostOf(url), site.host) || WebSite.trimEnd(url) == WebSite.trimEnd(site.home.trimmingCharacters(in: .whitespacesAndNewlines)) { return }
        // the typed words must sit in the part of the address that carries them: after "?" or "#", else in the last path piece, and the LAST such place
        // ("ar" must not be taken from "se[ar]ch")
        let cut = url.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? url.lastIndex(of: "/").map { url.index(after: $0) } ?? url.startIndex
        let tail = url[cut...]
        let enc = WebText.encode(q)
        let forms = [enc, q.replacingOccurrences(of: " ", with: "+"), q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q, q]
        for f in forms where !f.isEmpty {
            if let r = tail.range(of: f, options: [.caseInsensitive, .backwards]) {
                var s2 = site
                s2.searchUrl = String(url[..<r.lowerBound]) + "{q}" + String(url[r.upperBound...])
                // it must reproduce the page we are on, or it is not the search page
                func norm(_ u: String) -> String { WebSite.trimEnd((u.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? u).lowercased()) }
                if s2.searchLink(q).map({ norm($0) == norm(url) }) != true { continue }
                OnlinePrefs.addWebSite(s2)
                return
            }
        }
    }

    private static func collections(_ site: WebSite, _ arr: [[String: Any]]?) -> [OnlineCollection] {
        guard let arr else { return [] }
        var out: [OnlineCollection] = []
        for o in arr {
            let title = (o["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let page = o["page"] as? String ?? ""
            if title.isEmpty || !sameSite(hostOf(page), site.host) || !SecureStream.allowed(page) { continue }
            let artRaw = o["art"] as? String ?? ""
            let art: String? = (!artRaw.isEmpty && SecureStream.allowed(artRaw)) ? artRaw : nil
            let count = o["count"] as? String ?? ""
            out.append(OnlineCollection(id: "webpl:\(site.id):" + WebText.fnv(page),
                                        kind: .playlist, title: title, subtitle: site.name + (count.isEmpty ? " · playlist" : " · \(count)"),
                                        artwork: art, base: page, rawId: site.id))
        }
        return out
    }

    /// The songs of one of the site's playlists (its page is opened in the hidden browser and read like a results page).
    /// The title of the page the last playlist was read from (a playlist opened from a pasted link is named with it).
    static var lastPlaylistTitle = ""

    /// The title of the page the player is on.
    static func pageTitle() async -> String? {
        guard let s = playS, let t = await s.evalString("document.title"), !t.isEmpty else { return nil }
        return t
    }

    private static var trackCache: [String: [OnlineSong]] = [:]

    /// The tracking parts are dropped. A "mix" (list=RD + a video's id) has no page of its own: it opens beside that video.
    private static func pageFor(_ url: String) -> String {
        guard let c = URLComponents(string: url), let host = c.host,
              let list = c.queryItems?.first(where: { $0.name == "list" })?.value else { return url }
        let base = "https://\(host)"
        var path = c.path
        while path.hasSuffix("/") { path.removeLast() }
        if path == "/playlist" && list.hasPrefix("RD") && list.count == 13 { return "\(base)/watch?v=\(list.dropFirst(2))&list=\(list)" }
        if let v = c.queryItems?.first(where: { $0.name == "v" })?.value { return "\(base)/watch?v=\(v)&list=\(list)" }
        return "\(base)\(c.path)?list=\(list)"
    }

    private static func videoOf(_ s: OnlineSong) -> String {
        let page = WebRef.parse(s.stream).url
        return URLComponents(string: page)?.queryItems?.first(where: { $0.name == "v" })?.value ?? page
    }

    /// A playlist link. A mix panel holds about 25 songs: opening it again at the last one brings up the next ones.
    static func linkTracks(_ site: WebSite, _ url: String) async -> [OnlineSong] {
        let mix = url.contains("list=RD")
        var all: [OnlineSong] = [], seen = Set<String>()         // by video, so overlaps count once
        var next = pageFor(url), title = ""
        for round in 0..<5 {
            let l = await playlistTracks(site, next)
            if round == 0 { title = lastPlaylistTitle }
            if Task.isCancelled { break }
            let before = all.count
            for s in l where !AdFilter.isAd(s) && seen.insert(videoOf(s)).inserted { all.append(s) }
            if !mix || all.count == before || all.count >= 50 { break }
            guard let last = all.last else { break }
            next = WebRef.parse(last.stream).url
        }
        lastPlaylistTitle = title
        return Array(all.prefix(mix ? 50 : 500))
    }
    static func clearPlaylistCache() { trackCache = [:] }

    static func playlistTracks(_ site: WebSite, _ url: String) async -> [OnlineSong] {
        if let c = trackCache[url] { return c }
        var l = await readPlaylist(site, url)
        if l.isEmpty && site.isT2 && !Task.isCancelled { l = await readPlaylist(site, url) }
        if !l.isEmpty { trackCache[url] = l }
        return l
    }

    private static func readPlaylist(_ site: WebSite, _ url: String) async -> [OnlineSong] {
        guard SecureStream.allowed(url) else { return [] }
        lastPlaylistTitle = ""
        searchGen += 1
        searchBusy += 1; defer { searchBusy -= 1 }
        let gen = searchGen
        let s = searcher()
        // close the site afterwards, unless something newer is using the browser
        defer { if searchBusy == 1, gen == searchGen { s.web.load(URLRequest(url: URL(string: "about:blank")!)) } }
        await WebAccount.restoreIfNeeded(site)
        await refreshRules(s)
        s.allowHost = site.host; s.setDesktop(site.isT2)
        _ = await s.load(url, timeout: 15)
        let cfg = site.cfg()
        let end = Date().addingTimeInterval(url.contains("list=") ? 32 : 22)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if gen != searchGen || Task.isCancelled { return [] }
            let st = await s.state()
            switch st?["s"] as? String {
            case nil, "nolib": s.inject()
            case "idle": if site.isT2 { s.run("__pu.wide()") }; s.run("__pu.startPlaylist(\(cfg))")
            case "done":
                lastPlaylistTitle = (await s.evalString("document.title")) ?? ""
                return songs(site, "", nil, st?["items"] as? [[String: Any]])
            case "fail": return []
            default: break
            }
        }
        return []
    }

    /// What the site's own search box offers under it for the words typed so far (type-ahead). Nothing is submitted, so the site is not searched for every letter.
    static func suggest(_ site: WebSite, _ text: String) async -> [String] {
        if site.isT2 { return [] }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2, searchBusy == 0 else { return [] }
        suggestGen += 1
        let mine = suggestGen, gen = searchGen
        func stale() -> Bool { mine != suggestGen || gen != searchGen || searchBusy > 0 || Task.isCancelled }
        let s = searcher()
        await WebAccount.restoreIfNeeded(site)
        await refreshRules(s)
        s.allowHost = site.host; s.setDesktop(site.isT2)
        let home = site.home.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SecureStream.allowed(home) else { return [] }
        if !sameSite(s.web.url?.host ?? "", site.host) { _ = await s.load(home, timeout: 15) }
        if stale() { return [] }
        let cfg = site.cfg()
        var started = false
        let end = Date().addingTimeInterval(14)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if stale() { return [] }
            let st = await s.state()
            switch st?["s"] as? String {
            case nil, "nolib": s.inject()
            case "done":
                if started { return (st?["list"] as? [[String: Any]] ?? []).compactMap { $0["t"] as? String } }
                s.run("__pu.startSuggest(\(WebText.quote(t)), \(cfg))"); started = true
            case "fail": return []
            case "idle": s.run("__pu.startSuggest(\(WebText.quote(t)), \(cfg))"); started = true
            default: break
            }
        }
        return []
    }

    /// The videos the site shows on its home page (suggested, from people you follow …), read with the hidden browser.
    static func homeVideos(_ site: WebSite) async -> [OnlineSong] {
        if site.isT2 { return [] }
        let start = site.home.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SecureStream.allowed(start) else { return [] }
        searchGen += 1
        searchBusy += 1; defer { searchBusy -= 1 }
        let gen = searchGen
        let s = searcher()
        await WebAccount.restoreIfNeeded(site)
        await refreshRules(s)
        s.allowHost = site.host; s.setDesktop(site.isT2)
        _ = await s.load(start, timeout: 15)
        let cfg = site.cfg()
        var empties = 0
        let end = Date().addingTimeInterval(30)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if gen != searchGen || Task.isCancelled { return [] }
            let st = await s.state()
            switch st?["s"] as? String {
            case nil, "nolib": s.inject()
            case "idle": s.run("__pu.startExtract(\(cfg))")
            case "done":
                let l = songs(site, "", nil, st?["items"] as? [[String: Any]])
                if l.isEmpty && empties < 3 {
                    // a single-page site often draws its feed a moment after the page opens: look again
                    empties += 1
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if gen != searchGen || Task.isCancelled { return [] }
                    s.run("__pu.startExtract(\(cfg))")
                    continue
                }
                if l.isEmpty { lastDiag = "home page read, nothing found\n" + (await s.diag()) }
                return l
            case "fail":
                lastDiag = "reading the home page failed: " + (st?["err"] as? String ?? "") + "\n" + (await s.diag())
                return []
            default: break
            }
        }
        lastDiag = "the home page timed out\n" + (await s.diag())
        return []
    }

    /// The playlists ("mixes") the site shows on its home page.
    static func homeMixes(_ site: WebSite) async -> [OnlineCollection] {
        if site.isT2 { return [] }
        let start = site.home.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SecureStream.allowed(start) else { return [] }
        searchGen += 1
        searchBusy += 1; defer { searchBusy -= 1 }
        let gen = searchGen
        let s = searcher()
        // close the site afterwards, unless something newer is using the browser
        defer { if searchBusy == 1, gen == searchGen { s.web.load(URLRequest(url: URL(string: "about:blank")!)) } }
        await WebAccount.restoreIfNeeded(site)
        await refreshRules(s)
        s.allowHost = site.host; s.setDesktop(site.isT2)
        _ = await s.load(start, timeout: 15)
        let cfg = site.cfg()
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if gen != searchGen || Task.isCancelled { return [] }          // a search started meanwhile: it has the browser now
            let st = await s.state()
            switch st?["s"] as? String {
            case nil, "nolib": s.inject()
            case "idle": s.run("__pu.startExtract(\(cfg))")
            case "done": return Array(collections(site, st?["lists"] as? [[String: Any]]).prefix(30))
            case "fail": return []
            default: break
            }
        }
        return []
    }

    private static func songs(_ site: WebSite, _ q: String, _ direct: String?, _ arr: [[String: Any]]?) -> [OnlineSong] {
        guard let arr else { return [] }
        var out: [OnlineSong] = []
        var seen = Set<String>()
        for o in arr {
            let title = (o["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { continue }
            let page = o["page"] as? String ?? ""
            let audio = o["audio"] as? String ?? ""
            let sid = o["id"] as? String ?? ""
            let pageOk = !page.isEmpty && sameSite(hostOf(page), site.host) && SecureStream.allowed(page)
            let audioOk = !audio.isEmpty && SecureStream.allowed(audio)
            let ref: WebRef
            if pageOk { ref = WebRef(url: page, audio: audioOk ? audio : nil, id: sid) }
            else if audioOk { ref = WebRef(url: audio, id: sid) }
            else { ref = WebRef(url: direct ?? site.home.trimmingCharacters(in: .whitespacesAndNewlines), title: title, query: site.isT2 ? "\(title) \((o["artist"] as? String) ?? "")".trimmingCharacters(in: .whitespaces) : q, id: sid, urlBased: direct != nil) }
            let stream = ref.encode()
            let id = "web:\(site.id):" + WebText.fnv(stream)
            if !seen.insert(id).inserted { continue }
            let artRaw = o["art"] as? String ?? ""
            let art: String? = (!artRaw.isEmpty && SecureStream.allowed(artRaw)) ? artRaw : nil
            out.append(OnlineSong(id: id, title: title, artist: o["artist"] as? String ?? "", artwork: art, stream: stream, source: site.name,
                                  duration: (o["dur"] as? NSNumber)?.doubleValue ?? 0))
        }
        return out
    }

    // ------------------------------------------------------------ playing

    /// Opens the song in the hidden browser and waits until the page's player is really playing.
    static func play(_ song: OnlineSong, native: Bool) async -> Played? { await playCore(song, native: native, spare: nil) }

    /// Finds the audio address of a song in a SPARE hidden page (not the one that plays), so the next song can be made ready while this one plays
    /// and the page that plays keeps the current song (its picture quality can still be changed).
    static func prefetch(_ song: OnlineSong) async -> (src: String, headers: [String: String])? {
        let (s, i) = await leaseTab()
        defer { s.run("window.__pu&&__pu.cmd&&__pu.cmd('pause',0)"); returnTab(i) }
        guard let played = await playCore(song, native: true, spare: s), !Task.isCancelled else { return nil }
        var found = played.src
        if found.isEmpty, let sn = await sniffedMedia(s) { found = sn }
        guard !found.isEmpty, SecureStream.allowed(found), !Task.isCancelled else { return nil }
        let headers = await audioHeaders(src: found, referer: WebRef.parse(song.stream).url)
        return (found, headers)
    }

    private static func findTrack(_ s: Session, _ site: WebSite, _ song: OnlineSong) async -> String? {
        guard let host = URL(string: site.home.trimmingCharacters(in: .whitespaces))?.host else { return nil }
        let artist = (song.artist.components(separatedBy: CharacterSet(charactersIn: "|,&")).first ?? "").trimmingCharacters(in: .whitespaces)
        let q = "\(song.title) \(artist)".trimmingCharacters(in: .whitespaces)
        guard let words = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        _ = await s.load("https://\(host)/search/\(words)/tracks", timeout: 12)
        let args = WebText.json(["t": song.title, "a": artist])
        let end = Date().addingTimeInterval(12)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return nil }
            guard let link = await s.evalString("(window.__pu?__pu.trackLink((\(args)).t,(\(args)).a):null)") else { s.inject(); continue }
            if !link.isEmpty && SecureStream.allowed(link) && sameSite(URL(string: link)?.host?.lowercased() ?? "", site.host) { return link }
        }
        return nil
    }

    private static func playCore(_ song: OnlineSong, native: Bool, spare: Session?) async -> Played? {
        guard let site = siteFor(song) else { return nil }
        var ref = WebRef.parse(song.stream)
        guard SecureStream.allowed(ref.url) else { return nil }
        if isAudioFile(ref.url) { return Played(src: ref.url) }          // already a direct audio link: no page needed
        let main = spare == nil
        if main { playGen += 1 }
        let gen = playGen
        let s = spare ?? player()
        await WebAccount.restoreIfNeeded(site)
        await refreshRules(s, playing: true)
        s.allowHost = site.host; s.setDesktop(site.isT2)
        // Type 2: tapping search rows is unreliable, so first find the song's own /track/ page and play it there
        if site.isT2 && ref.title != nil, let found = await findTrack(s, site, song) { ref = WebRef(url: found) }
        if main && gen != playGen { return nil }
        _ = await s.load(videoPage(ref.url), timeout: 20)
        let cfg = site.cfg()
        var first = true
        var gestured = false
        var triedAudio = false
        let end = Date().addingTimeInterval(site.isT2 ? 55 : 34)    // desktop players can take half a minute
        var reloaded = false
        var blankPolls = 0
        while Date() < end {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if (main && gen != playGen) || Task.isCancelled { return nil }
            let st = await s.state()
            switch st?["s"] as? String {
            case nil, "nolib":
                s.inject(); blankPolls += 1
                if blankPolls > 30 && !reloaded { reloaded = true; _ = await s.load(videoPage(ref.url), timeout: 20); first = true }    // still blank: once more
            case "idle":
                s.run("__pu.startPlay(\(cfg), \(opts(ref, full: first, gesture: gestured, native: native, want: song)))")
                first = false
            case "done": return Played(src: st?["src"] as? String ?? "")
            case "fail": lastPlayDiag = await s.playDiag(); return nil
            // the page refuses to play without a real touch: tap its player once, then look again
            case "gesture":
                if gestured { lastPlayDiag = "the page needs a tap but still would not play. " + (await s.playDiag()); return nil }
                gestured = true
                s.run("__pu.job=null")
                s.tap((st?["x"] as? NSNumber)?.doubleValue ?? 0, (st?["y"] as? NSNumber)?.doubleValue ?? 0)
            case "fallback":
                guard !triedAudio, let a = ref.audio else { lastPlayDiag = await s.playDiag(); return nil }
                triedAudio = true; first = false
                s.allowHost = hostOf(a)
                _ = await s.load(a, timeout: 15)
            default: break
            }
        }
        lastPlayDiag = "timed out. " + (await s.playDiag())
        return nil
    }

    /// Every song page is opened with pu=video added: a site that understands it shows just the picture (clean, reliable); others ignore it.
    private static func videoPage(_ u: String) -> String {
        if u.range(of: "[?&]pu=", options: .regularExpression) != nil { return u }
        var base = u, frag = ""
        if let h = u.firstIndex(of: "#") { base = String(u[..<h]); frag = String(u[h...]) }
        return base + (base.contains("?") ? "&" : "?") + "pu=video" + frag
    }

    /// Options for the page: on the first try everything we know, after a reload of the page only "find the player".
    private static func opts(_ r: WebRef, full: Bool, gesture: Bool, native: Bool, want: OnlineSong) -> String {
        var o: [String: Any] = [:]
        o["want"] = want.title                               // so the site's last-played song isn't mistaken for this one
        if want.duration > 0 { o["dur"] = want.duration }
        if gesture { o["g"] = true }
        if native { o["r"] = true }          // ask the page for the audio address (the app then plays it itself)
        o["ab"] = OnlinePrefs.adBlock                       // skip adverts before, inside and after the song
        if full {
            if let t = r.title { o["t"] = t }
            if let q = r.query { o["q"] = q }
            if let i = r.id, !i.isEmpty { o["i"] = i }
            if r.urlBased { o["u"] = true }
        }
        if let a = r.audio { o["a"] = a }
        return WebText.json(o)
    }

    /// Asks the page's player what it is doing. nil = no player found (yet).
    static func poll() async -> State? {
        guard let s = playS else { return nil }
        guard let j = WebText.parse(await s.evalString("(window.__pu?__pu.state():null)")), (j["has"] as? Bool) == true else { return nil }
        func n(_ k: String) -> Int { (j[k] as? NSNumber)?.intValue ?? 0 }
        func b(_ k: String) -> Bool { (j[k] as? Bool) ?? false }
        return State(playing: b("playing"), pos: n("pos"), dur: n("dur"), ended: b("ended"), buffering: b("buf"), err: b("err"), ad: b("ad"), ads: n("ads"))
    }

    /// "play", "pause", "seek" (arg = milliseconds) or "vol" (arg = 0..1).
    static func command(_ name: String, _ arg: Double = 0) {
        playS?.web.evaluateJavaScript("window.__pu&&__pu.cmd(\(WebText.quote(name)),\(arg))", completionHandler: nil)
    }

    static func reinject() { playS?.inject() }

    struct QualityInfo { var list: [String] }

    /// Asks the page's player for the picture qualities the site offers and (what = "max") picks the highest or (what = "set") the given one.
    static func quality(_ what: String, label: String) async -> QualityInfo? {
        guard let s = playS else { return nil }
        s.run("window.__pu&&__pu.startQuality&&__pu.startQuality(\(WebText.quote(what)), \(WebText.quote(label)))")
        for _ in 0..<80 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let j = WebText.parse(await s.evalString("JSON.stringify(window.__pu&&__pu.qjob||null)")) else { continue }
            switch j["s"] as? String {
            case "done": return QualityInfo(list: (j["list"] as? [String]) ?? [])
            case "fail": return QualityInfo(list: [])
            default: break
            }
        }
        return QualityInfo(list: [])
    }

    /// The address the page's player is playing right now.
    static func currentSrc() async -> String? {
        guard let s = playS, let r = await s.evalString("(window.__pu&&__pu.curSrc)?__pu.curSrc():''"), !r.isEmpty else { return nil }
        return r
    }

    /// Switches off the picture of the page's videos so iOS treats them as audio (it pauses videos with a picture when the app is minimised).
    static func audioOnlyNow() {
        playS?.web.evaluateJavaScript("window.__pu&&__pu.audioOnly&&__pu.audioOnly()", completionHandler: nil)
    }

    /// The page may be heard again (it plays the song itself).
    static func releaseQuiet() {
        playS?.web.evaluateJavaScript("window.__pu&&__pu.release&&__pu.release()", completionHandler: nil)
    }

    /// What the last look for the page's media address found (shown small in Now playing).
    static var lastSniff = ""

    /// The audio address the page asked for when its player shows a blob: address: the last HLS playlist, else the last audio / video file.
    static func sniffedMedia(_ session: Session? = nil) async -> String? {
        guard let s = session ?? playS,
              let raw = await s.evalString("JSON.stringify((window.__puSniff||[]).concat(performance.getEntriesByType('resource').map(function(e){return e.name})))"),
              let data = raw.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { lastSniff = "nothing to read"; return nil }
        func path(_ u: String) -> String { (u.split(separator: "?").first.map(String.init) ?? u).lowercased() }
        let all = [".m3u8", ".mpd", ".mp4", ".m4a", ".mp3", ".aac", ".mov", ".m4v", ".webm", ".ogg", ".opus", ".flac"]
        let media = arr.filter { u in let p = path(u); return all.contains(where: { p.hasSuffix($0) }) }
        lastSniff = "\(arr.count) requests, \(media.count) media" + (media.isEmpty ? "" : ": " + media.suffix(2).map { String($0.suffix(46)) }.joined(separator: " | "))
        let playable = media.filter { u in
            let p = path(u)
            guard !p.hasSuffix(".mpd"), !p.hasSuffix(".webm"), SecureStream.allowed(u), let h = URL(string: u)?.host else { return false }
            return !AdFilter.blockedHost(h)
        }
        return playable.last(where: { path($0).hasSuffix(".m3u8") }) ?? playable.last
    }

    /// Does the page's player have a picture?
    static func hasPicture() async -> Bool {
        guard let s = playS, let r = await s.evalString("(window.__pu&&__pu.picInfo)?String(__pu.picInfo()):'0'") else { return false }
        return r == "1"
    }

    /// How the page's picture looks to the page (for the grey line when the video panel is blank).
    static func pictureDiag() async -> String? {
        guard let s = playS else { return nil }
        return await s.evalString("(window.__pu&&__pu.vdiag)?__pu.vdiag():''")
    }

    /// Picture on or off for the page's videos, and the video-only look.
    static func setPicture(_ on: Bool) {
        playS?.run("window.__pu&&__pu.picture&&__pu.picture(\(on))")
        playS?.run("window.__pu&&__pu.clean&&__pu.clean(\(on))")
    }

    /// Shows the player's browser inside the video panel (it normally sits behind the app's screen).
    static func showPlayer(in container: UIView) {
        guard let s = playS, s.web.superview !== container else { return }
        s.web.removeFromSuperview()
        s.web.frame = container.bounds
        s.web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        s.web.isUserInteractionEnabled = false              // the app's own buttons control it
        container.addSubview(s.web)
    }

    /// Back behind the app's screen (only when the panel being closed is the one showing it).
    static func hidePlayer(from container: UIView) {
        guard let s = playS, s.web.superview === container else { return }
        mount(s)
    }

    /// Silences the page and sends the hidden browser to a blank page.
    static func stopPlayer(keepPage: Bool = false) {
        playGen += 1
        guard let s = playS else { return }
        command("pause")
        if keepPage { return }          // the app plays the song itself now: leave the page alone, tearing it down can switch the shared audio output off
        s.web.stopLoading()
        if let u = URL(string: "about:blank") { s.web.load(URLRequest(url: u)) }
    }

    /// Headers for "play with the app's own player": the audio is asked for the way the site's own page would (same identity, referrer and cookies).
    static func audioHeaders(src: String, referer: String) async -> [String: String] {
        var h = ["User-Agent": userAgent, "Referer": referer]
        if let host = URL(string: src)?.host {
            let cookies = await withCheckedContinuation { (c: CheckedContinuation<[HTTPCookie], Never>) in
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { c.resume(returning: $0) }
            }.filter { ck in
                let d = ck.domain.hasPrefix(".") ? String(ck.domain.dropFirst()) : ck.domain
                return host == d || host.hasSuffix("." + d)
            }
            if !cookies.isEmpty { h["Cookie"] = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ") }
        }
        return h
    }

    // ------------------------------------------------------------ one hidden browser

    @MainActor final class Session: NSObject, WKNavigationDelegate, WKUIDelegate {
        let web: WKWebView
        var allowHost = ""
        private(set) var desktop = false
        var navCount = 0                          // pages that started loading so far
        private var started = false               // has the page we are waiting for started loading yet?
        private var waiter: CheckedContinuation<Bool, Never>?
        private var waitToken: UUID?
        private var navTarget: WKNavigation?          // the page we are waiting for: a page that was cut short by it (the idle blank page) must not end the wait

        override init() {
            let c = WKWebViewConfiguration()
            c.allowsInlineMediaPlayback = true
            c.mediaTypesRequiringUserActionForPlayback = []            // the page may start its own player without a tap
            c.websiteDataStore = .default()                            // your own site may keep a login
            c.preferences.javaScriptCanOpenWindowsAutomatically = false
            c.defaultWebpagePreferences.allowsContentJavaScript = true
            c.userContentController.addUserScript(WKUserScript(source: WebScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            web = WKWebView(frame: CGRect(x: 0, y: 0, width: 820, height: 1180), configuration: c)
            super.init()
            web.customUserAgent = WebEngine.userAgent
            web.isUserInteractionEnabled = false                       // a finger must never reach the hidden page
            web.isOpaque = false
            web.alpha = 0.01                                           // in the window (so it counts as shown) but not to be seen
            web.backgroundColor = .clear
            web.scrollView.backgroundColor = .clear
            web.isAccessibilityElement = false
            web.accessibilityElementsHidden = true
            web.navigationDelegate = self
            web.uiDelegate = self
        }

        // navigation: https only, nothing into the local network, the main page stays on the site
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
                     decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
            if desktop { preferences.preferredContentMode = .desktop }
            guard let u = navigationAction.request.url else { decisionHandler(.cancel, preferences); return }
            if navigationAction.targetFrame == nil { decisionHandler(.cancel, preferences); return }            // a pop-up window
            decisionHandler(WebEngine.navAllowed(self, u, mainFrame: navigationAction.targetFrame?.isMainFrame ?? true) ? .allow : .cancel, preferences)
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if navigationResponse.isForMainFrame, let t = navigationResponse.response.mimeType?.lowercased(),
               t == "application/zip" || t == "application/x-msdownload" || t == "application/octet-stream" && !navigationResponse.canShowMIMEType {
                decisionHandler(.cancel); return                                                  // no downloads
            }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { navCount += 1; started = true }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { inject() }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            inject()
            if webView.url?.absoluteString != "about:blank" && started { finish(true) }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if navigation === navTarget || navTarget == nil { finish(false) } }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { if navigation === navTarget || navTarget == nil { finish(false) } }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { WebEngine.dropAll() }

        // pop-ups, alerts and permission questions are all refused
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) { completionHandler() }
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { completionHandler(false) }
        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) { completionHandler(nil) }
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

        private func finish(_ ok: Bool) {
            let c = waiter; waiter = nil; waitToken = nil
            c?.resume(returning: ok)
        }

        /// Loads a page and waits (up to `timeout` seconds) until it has finished loading.
        func load(_ url: String, timeout: TimeInterval) async -> Bool {
            finish(false)
            started = false
            // the old page must neither keep playing nor leave a finished job behind that the new page would be mistaken for
            web.evaluateJavaScript("window.__pu&&(__pu.job=null,__pu.cmd('pause'))", completionHandler: nil)
            guard let u = URL(string: url) else { return false }
            let token = UUID()
            return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                waiter = c
                waitToken = token
                navTarget = web.load(URLRequest(url: u))
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    if let self, self.waitToken == token { self.finish(false) }
                }
            }
        }

        /// Desktop view (a computer's browser and a wide page) for sites that refuse a mobile browser.
        func setDesktop(_ on: Bool) {
            if on == desktop { return }
            desktop = on
            web.customUserAgent = on ? WebEngine.desktopUserAgent : WebEngine.userAgent
            web.frame = CGRect(x: 0, y: 0, width: on ? 1366 : 820, height: on ? 1024 : 1180)
        }

        func run(_ js: String) { web.evaluateJavaScript(js, completionHandler: nil) }
        func inject() { web.evaluateJavaScript(WebScript.source, completionHandler: nil) }

        func evalString(_ js: String) async -> String? {
            await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
                web.evaluateJavaScript(js) { r, _ in c.resume(returning: r as? String) }
            }
        }

        /// The page script's current job as JSON, or nil when the script is not in the page (yet).
        func state() async -> [String: Any]? {
            WebText.parse(await evalString("(window.__pu?__pu.jobState():'{\"s\":\"nolib\"}')"))
        }

        /// A short description of the page as the hidden browser sees it (for finding out why nothing was found).
        func diag() async -> String {
            guard let j = WebText.parse(await evalString("(window.__pu?__pu.diag():null)")) else { return "script not loaded in the page" }
            return "page: \(j["url"] as? String ?? "")\ntitle: \(j["title"] as? String ?? "")\nsearch box found: \(j["searchBox"] as? Bool ?? false), search icon found: \(j["toggle"] as? Bool ?? false)\n" +
                "links: \(j["links"] as? Int ?? 0), headings: \(j["headings"] as? Int ?? 0), songs read: \(j["found"] as? Int ?? 0)\ntext: \(j["text"] as? String ?? "")"
        }

        /// What kind of player the page has, in one line.
        func playDiag() async -> String {
            guard let j = WebText.parse(await evalString("(window.__pu?__pu.playDiag():null)")) else { return "the page's script did not load" }
            let m = (j["media"] as? [String] ?? []).joined(separator: " ")
            let f = (j["iframes"] as? [String] ?? []).joined(separator: ",")
            return "page \(j["url"] as? String ?? "") | audio/video: \(m.isEmpty ? "none" : m) | iframes: \(f.isEmpty ? "none" : f) | buttons: \(j["buttons"] as? Int ?? 0)"
        }

        /// A tap on the hidden page (x, y in page pixels): some pages only start playing after one.
        func tap(_ x: Double, _ y: Double) {
            run("""
            (function(x,y){var e=document.elementFromPoint(x,y);if(!e)return;
            ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(t){
              try{e.dispatchEvent(new MouseEvent(t,{bubbles:true,cancelable:true,clientX:x,clientY:y,view:window}));}catch(_){}});})(\(x),\(y))
            """)
        }
    }
}

// MARK: - how well a song answers what was typed

/// Used to put the best match on top no matter which source it came from (your websites, Audius, Internet Archive, ccMixter, Jamendo,
/// iTunes, custom links): the same song gets the same score everywhere.
enum Relevance {
    private static let stop: Set<String> = ["the", "a", "an", "of", "in", "on", "to", "and", "feat", "ft", "by", "from", "for", "with", "is", "at", "el", "la"]
    private static let variantWords: Set<String> = ["live", "remix", "acoustic", "instrumental", "cover", "karaoke", "slowed", "reverb", "sped", "demo", "mashup",
                                                     "edit", "version", "tribute", "nightcore", "lofi", "8d"]

    /// Lower case words without accents ("Beyoncé" and "beyonce" are the same word).
    static func words(_ s: String) -> [String] {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// True when `a` and `b` are at most `max` edits apart (a typo or two).
    private static func within(_ a: String, _ b: String, _ max: Int) -> Bool {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > max { return false }
        var prev = Array(0...y.count)
        if x.isEmpty { return prev[y.count] <= max }
        for i in 1...x.count {
            var cur = [Int](repeating: 0, count: y.count + 1)
            cur[0] = i
            var best = cur[0]
            if y.count >= 1 {
                for j in 1...y.count {
                    cur[j] = Swift.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
                    if cur[j] < best { best = cur[j] }
                }
            }
            if best > max { return false }
            prev = cur
        }
        return prev[y.count] <= max
    }

    /// How well one typed word is found among `cands`: the same word, the start of a word (still typing), or a typo.
    private static func match(_ q: String, _ cands: [String]) -> Double {
        var best = 0.0
        for c in cands {
            let v: Double
            if c == q { v = 1.0 }
            else if q.count >= 2 && c.hasPrefix(q) { v = 0.9 }
            else if q.count == 1 && c.hasPrefix(q) { v = 0.5 }
            else if q.count >= 4 && c.count >= 4 && within(q, c, q.count >= 8 ? 2 : 1) { v = 0.7 }
            else { v = 0 }
            if v > best { best = v; if v >= 1 { break } }
        }
        return best
    }

    /// Share of the typed words that are found (small words like "the" or "of" count for less).
    private static func coverage(_ q: [String], _ cands: [String]) -> Double {
        if q.isEmpty || cands.isEmpty { return 0 }
        var got = 0.0, all = 0.0
        for t in q {
            let w = stop.contains(t) ? 0.3 : 1.0
            all += w; got += w * match(t, cands)
        }
        return all == 0 ? 0 : got / all
    }

    private static func variants(_ w: [String]) -> Set<String> { Set(w.filter { variantWords.contains($0) }) }

    /// Higher = better answer to `query`. Roughly: exact title ≈ 100+, title starts with it ≈ 75+, all words found ≈ 60+, only some words < 20.
    static func score(_ s: OnlineSong, _ query: String) -> Double {
        let q = words(query)
        if q.isEmpty { return 0 }
        let qn = q.joined()
        let t = words(s.title), a = words(s.artist)
        let tn = t.joined(), an = a.joined()
        var sc: Double
        if tn == qn { sc = 100 }
        else if !an.isEmpty && (tn + an == qn || an + tn == qn) { sc = 100 }              // "title artist" or "artist title"
        else if tn.hasPrefix(qn) { sc = 75 }
        else if tn.contains(qn) { sc = 60 }
        else if !an.isEmpty && ((an + tn).contains(qn) || (tn + an).contains(qn)) { sc = 50 }
        else { sc = 0 }
        if !an.isEmpty {                                                                    // searching an artist by name
            if an == qn { sc += 85 } else if an.hasPrefix(qn) { sc += 60 } else if an.contains(qn) { sc += 45 }
        }
        let covAll = coverage(q, t + a)
        sc += 45 * covAll + 25 * coverage(q, t)
        if covAll >= 0.99 { sc += 15 }                                                      // every typed word is there
        if !a.isEmpty && coverage(q, a) >= 0.99 { sc += 12 }
        sc -= Double(Swift.min(Swift.max(t.count - q.count, 0), 8))                         // a plain title beats one with lots of extra words
        if !variants(t).subtracting(variants(q)).isEmpty { sc -= 18 }                       // live / remix / karaoke … when it was not asked for
        if s.isPreview { sc -= 10 }                                                         // a 30 s clip loses against the same match as a full song
        if covAll < 0.5 { sc -= 40 }                                                        // most of what was typed is not there at all
        return sc
    }

    /// All songs of all sources in one list, best answer first. `songs` must be in their natural order (the best of each source first):
    /// that order only breaks ties and keeps the sources mixed when several answers are equally good. Songs in `boosted`
    /// (the popular songs of a language search) get a head start.
    static func rank(_ songs: [OnlineSong], _ query: String, boosted: Set<String> = []) -> [OnlineSong] {
        var seen = Set<String>()
        var scored: [(Double, Int, OnlineSong)] = []
        for s in songs where seen.insert(s.id).inserted {
            let i = scored.count
            var sc = score(s, query) + Swift.max(0, 6 - Double(i) * 0.12)
            if s.id.hasPrefix("web:") { sc += 6 }                                           // your own website is a small favourite
            if boosted.contains(s.id) { sc += 25 }
            scored.append((sc, i, s))
        }
        return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.map { $0.2 }
    }
}

// MARK: - finished searches

/// Finished searches, kept for as long as the app runs: coming back to the Online tab (from Now playing, a playlist …) or switching the
/// source chip back and forth shows the same results again instead of searching again.
enum OnlineSearchCache {
    struct Snap { let results: [OnlineSong]; let collections: [OnlineCollection]; let hidden: Int; let at: Date }
    private static let lock = NSLock()
    private static var map: [String: Snap] = [:]
    private static var order: [String] = []
    private static let maxAge: TimeInterval = 20 * 60

    static func key(_ q: String, _ filter: String, _ sources: [OnlineSource]) -> String {
        q.lowercased() + "|" + filter + "|" + sources.map { $0.id }.joined(separator: ",") + "|" + String(OnlinePrefs.adBlock)
    }

    static func get(_ k: String) -> Snap? {
        lock.lock(); defer { lock.unlock() }
        guard let s = map[k] else { return nil }
        if Date().timeIntervalSince(s.at) > maxAge { map[k] = nil; order.removeAll { $0 == k }; return nil }
        return s
    }

    static func clear() { lock.lock(); map = [:]; order = []; lock.unlock() }

    static func put(_ k: String, _ results: [OnlineSong], _ collections: [OnlineCollection], _ hidden: Int) {
        if results.isEmpty && collections.isEmpty { return }          // an empty answer is more likely a bad connection than the truth
        lock.lock(); defer { lock.unlock() }
        order.removeAll { $0 == k }
        map[k] = Snap(results: results, collections: collections, hidden: hidden, at: Date())
        order.append(k)
        while order.count > 16 { map[order.removeFirst()] = nil }
    }
}
