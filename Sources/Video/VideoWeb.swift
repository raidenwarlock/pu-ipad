import SwiftUI
import WebKit

// MARK: - the websites (Videos → Websites)

/// The video websites you added. Kept apart from the Music page's websites; the log-in is shared when it is the same address.
enum VideoWebPrefs {
    private static let key = "video_web_sites"
    static var sites: [WebSite] {
        get {
            guard let d = UserDefaults.standard.data(forKey: key), let l = try? JSONDecoder().decode([WebSite].self, from: d) else { return [] }
            return l
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
    static func add(_ w: WebSite) { sites = sites.filter { $0.id != w.id } + [w] }
    static func remove(_ id: String) { sites = sites.filter { $0.id != id } }
}

/// The video that is open on its watch page.
struct VideoWebWatch: Identifiable, Hashable {
    let site: WebSite
    let song: OnlineSong
    var id: String { site.id + "|" + song.id }
}

/// The video address the page's player was using when "maximise" was pressed.
struct VideoWebFs {
    var src: String
    var time: Double
    var page: String
    var title: String
}

// MARK: - ad blocker for the websites

/// Request blocking for the watch page: ad networks, and the ad calls video players make to their own site.
@MainActor enum VideoAdRules {
    private static var cached: WKContentRuleList?

    static func list() async -> WKContentRuleList? {
        if let cached { return cached }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: ".", with: "\\.").replacingOccurrences(of: "-", with: "\\-") }
        func rule(_ filter: String, thirdParty: Bool) -> [String: Any] {
            var t: [String: Any] = ["url-filter": filter, "url-filter-is-case-sensitive": false,
                                    "resource-type": ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "popup"]]
            if thirdParty { t["load-type"] = ["third-party"] }
            return ["trigger": t, "action": ["type": "block"]]
        }
        var r: [[String: Any]] = []
        for h in AdFilter.networkHosts { r.append(rule("^https?://[^/]*" + esc(h), thirdParty: true)) }
        // ad calls a player makes to its own site (the rule language has no "or", so one rule each)
        for p in ["/pagead/", "/api/stats/ads", "/ptracking", "/get_midroll_info", "/youtubei/v1/player/ad_break", "/get_ad_break", "/ads/ga-audiences"] {
            r.append(rule(esc(p), thirdParty: false))
        }
        guard let d = try? JSONSerialization.data(withJSONObject: r), let json = String(data: d, encoding: .utf8) else { return nil }
        cached = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "pu_video_ads_v1", encodedContentRuleList: json)
        return cached
    }
}

// MARK: - the list page

/// Home feed and search of a video website, shown in the app's own look. A tap opens the site's watch page.
struct VideoWebPage: View {
    @Binding var watching: VideoWebWatch?
    let onPlay: ([PlayItem], Int) -> Void
    let toast: (String) -> Void

    @State private var sites: [WebSite] = VideoWebPrefs.sites
    @State private var siteId = ""
    @State private var videos: [OnlineSong] = []
    @State private var query = ""
    @State private var shown = ""
    @State private var loading = false
    @State private var adding = false
    @State private var editing: WebSite?
    @State private var loginSite: WebSite?
    @State private var task: Task<Void, Never>?
    @State private var diag = ""

    private var site: WebSite? { sites.first { $0.id == siteId } ?? sites.first }

    var body: some View {
        if let w = watching {
            VideoWatchScreen(site: w.site, song: w.song, onPlay: onPlay, onBack: { watching = nil }, toast: toast)
        } else {
            list
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                chips
                if let s = site {
                    WebLoginRow(site: s) { loginSite = s }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .sketchBorder(41, 12)
                    searchBar(s)
                    content(s)
                } else {
                    MessageView("Add the website that has your videos, then log in and search it right here. Tap “+ Add website”.")
                        .frame(height: 220)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .onAppear { start() }
        .onReceive(NotificationCenter.default.publisher(for: WebAccount.changed)) { _ in
            if let s = site, watching == nil { query = ""; load(s, "") }
        }
        .sheet(isPresented: $adding, onDismiss: reloadSites) { WebSiteSheet(video: true) }
        .sheet(item: $editing, onDismiss: reloadSites) { WebSiteSheet(editing: $0, video: true) }
        .sheet(item: $loginSite) { WebLoginSheet(site: $0) }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(sites) { s in
                    let on: Bool = s.id == (site?.id ?? "")
                    Button { select(s) } label: {
                        Text(s.name).font(VP.mono(14, .bold)).foregroundStyle(on ? VP.paper : VP.ink)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(on ? VP.ink : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                            .sketchBorder(42, 10)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Edit") { editing = s }
                        Button("Remove", role: .destructive) { remove(s) }
                    }
                }
                Button { adding = true } label: {
                    Text("+ Add website").font(VP.mono(14, .bold)).foregroundStyle(VP.ink)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .sketchBorder(43, 10)
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
        }
    }

    private func searchBar(_ s: WebSite) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(VP.pageSub)
            TextField("Search \(s.name)", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .font(VP.mono(15)).foregroundStyle(VP.ink)
                .onSubmit { run(s) }
            if !query.isEmpty {
                Button {
                    query = ""
                    if !shown.isEmpty { load(s, "") }
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(VP.pageSub) }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .sketchBorder(44, 12)
    }

    @ViewBuilder private func content(_ s: WebSite) -> some View {
        if loading && videos.isEmpty {
            HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 50)
        } else if videos.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(shown.isEmpty
                     ? "The home page didn't show any videos. If the website needs a log-in, log in above."
                     : "No videos found for “\(shown)”.")
                    .font(VP.mono(14)).foregroundStyle(VP.pageSub)
                Button { load(s, shown) } label: {
                    Text("Try again").font(VP.mono(14, .bold)).foregroundStyle(VP.ink)
                        .padding(.horizontal, 14).padding(.vertical, 8).sketchBorder(45, 10)
                }
                .buttonStyle(.plain)
                if !diag.isEmpty {
                    Text("What the app saw:\n" + diag).font(VP.mono(10)).foregroundStyle(VP.pageSub)
                        .lineLimit(12).textSelection(.enabled)
                }
            }
            .padding(.vertical, 20)
        } else {
            Text(shown.isEmpty ? "From the home page" : "Results for “\(shown)”")
                .font(VP.mono(13, .bold)).foregroundStyle(VP.pageSub)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], alignment: .leading, spacing: 18) {
                ForEach(videos) { v in card(v, s) }
            }
            .opacity(loading ? 0.5 : 1)
        }
    }

    private func card(_ v: OnlineSong, _ s: WebSite) -> some View {
        Button { open(v, s) } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    thumb(v)
                    if v.duration > 0 {
                        Text(Self.clock(v.duration)).font(VP.mono(11, .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                Text(v.title).font(VP.mono(14, .bold)).foregroundStyle(VP.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                if !v.artist.isEmpty {
                    Text(v.artist).font(VP.mono(12)).foregroundStyle(VP.pageSub).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private func thumb(_ v: OnlineSong) -> some View {
        let icon = Image(systemName: "play.rectangle").font(.system(size: 30)).foregroundStyle(VP.pageSub)
        return VP.paper
            .overlay {
                if let a = v.artwork, let u = URL(string: a) {
                    AsyncImage(url: u) { phase in
                        switch phase {
                        case .success(let img): img.resizable().scaledToFill()
                        default: icon
                        }
                    }
                } else {
                    icon
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .sketchBorder(46, 10)
    }

    private static func clock(_ t: Double) -> String {
        let n = Int(t.rounded())
        let h = n / 3600, m = (n % 3600) / 60, s = n % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // MARK: actions

    private func start() {
        sites = VideoWebPrefs.sites
        if !sites.contains(where: { $0.id == siteId }) { siteId = sites.first?.id ?? "" }
        if videos.isEmpty, !loading, let s = site { load(s, "") }
    }

    private func reloadSites() {
        sites = VideoWebPrefs.sites
        if !sites.contains(where: { $0.id == siteId }) {
            siteId = sites.first?.id ?? ""
            videos = []; shown = ""; query = ""
            if let s = site { load(s, "") } else { task?.cancel(); loading = false }
        } else if videos.isEmpty, let s = site {
            load(s, "")
        }
    }

    private func select(_ s: WebSite) {
        guard s.id != siteId else { return }
        siteId = s.id
        query = ""; shown = ""; videos = []
        load(s, "")
    }

    private func remove(_ s: WebSite) {
        VideoWebPrefs.remove(s.id)
        reloadSites()
    }

    private func run(_ s: WebSite) {
        load(s, query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func load(_ s: WebSite, _ q: String) {
        task?.cancel()
        loading = true
        let id = s.id
        task = Task { @MainActor in
            let r: [OnlineSong] = q.isEmpty ? await WebEngine.homeVideos(s) : await WebEngine.search(s, q)
            if Task.isCancelled || siteId != id { return }
            videos = r
            shown = q
            diag = r.isEmpty ? WebEngine.lastDiag : ""
            loading = false
        }
    }

    private func open(_ v: OnlineSong, _ s: WebSite) {
        let page = WebRef.parse(v.stream).url
        guard let u = URL(string: page), SecureStream.allowed(u) else { toast("That link isn't allowed."); return }
        watching = VideoWebWatch(site: s, song: v)
    }
}

// MARK: - the watch page

/// The site's own watch page (player with its gear button, description, comments, suggestions), using the whole screen so the site shows
/// its wide layout. Its maximise button opens the app's own player; a swipe from the left edge goes back.
struct VideoWatchScreen: View {
    let site: WebSite
    let song: OnlineSong
    let onPlay: ([PlayItem], Int) -> Void
    let onBack: () -> Void
    let toast: (String) -> Void
    @State private var busy = false
    @State private var failure = ""
    @State private var reloadTick = 0

    var body: some View {
        let ref = WebRef.parse(song.stream)
        // a card without a link of its own (the app only knows its name / id): the site's home opens and the card is found and opened there
        let find: Bool = ref.title != nil
        ZStack {
            VideoWebView(site: site,
                         start: ref.url,
                         openId: find ? (ref.id ?? "") : "",
                         openTitle: find ? (ref.title ?? song.title) : "",
                         reloadTick: reloadTick,
                         onFullscreen: { openPlayer($0) },
                         onBack: onBack,
                         onBlocked: { toast("Blocked a link to \($0).") },
                         onFailed: { failure = $0 })
            if busy { ProgressView().padding(20).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)) }
            if !failure.isEmpty {
                VStack {
                    HStack(spacing: 10) {
                        Text("The page didn't load: \(failure)").font(VP.mono(12)).foregroundStyle(VP.ink).lineLimit(3)
                        Spacer(minLength: 8)
                        Button { failure = ""; reloadTick += 1 } label: {
                            Text("Reload").font(VP.mono(13, .bold)).foregroundStyle(VP.ink)
                                .padding(.horizontal, 12).padding(.vertical, 6).sketchBorder(48, 10)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(VP.paper, in: RoundedRectangle(cornerRadius: 12))
                    .sketchBorder(49, 12)
                    .padding(12)
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openPlayer(_ fs: VideoWebFs) {
        guard !busy else { return }
        guard let url = URL(string: fs.src), url.scheme == "https" || url.scheme == "http", let host = url.host,
              SecureStream.allowed(fs.src), !AdFilter.blockedHost(host) else {
            toast("This video can't be opened in the app's player.")
            return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let referer: String = fs.page.isEmpty ? site.home : fs.page
            let headers = await WebEngine.audioHeaders(src: fs.src, referer: referer)
            let title: String = fs.title.isEmpty ? song.title : fs.title
            var item = PlayItem(url: url, title: title, key: "net:web:" + String(Fnv.hash(fs.src), radix: 16), bookmark: nil, scoped: false)
            item.headers = headers
            onPlay([item], 0)
        }
    }
}

/// Passes the page's "maximise" message on without the page holding the web view alive.
private final class VideoWebHandler: NSObject, WKScriptMessageHandler {
    weak var target: VideoWebView.Coord?
    init(_ t: VideoWebView.Coord) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        let body: Any = m.body
        Task { @MainActor [weak target] in target?.gotFullscreen(body) }
    }
}

struct VideoWebView: UIViewRepresentable {
    let site: WebSite
    let start: String
    let openId: String
    let openTitle: String
    let reloadTick: Int
    let onFullscreen: (VideoWebFs) -> Void
    let onBack: () -> Void
    let onBlocked: (String) -> Void
    let onFailed: (String) -> Void

    /// The site is shown the way a desktop browser would see it: its wide layout (suggestions at the side) and its own comment buttons.
    static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    func makeCoordinator() -> Coord { Coord(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = true        // the page's own full screen, for players the app can't take over
        let wide = VideoSettings.wideLayout
        cfg.defaultWebpagePreferences.preferredContentMode = wide ? .desktop : .mobile
        let uc = WKUserContentController()
        uc.addUserScript(WKUserScript(source: VideoWebView.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let ads = VideoSettings.webAds
        if ads { uc.addUserScript(WKUserScript(source: VideoWebView.adScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
        uc.add(VideoWebHandler(context.coordinator), name: "puFs")
        cfg.userContentController = uc

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.customUserAgent = wide ? VideoWebView.desktopUA : WebEngine.userAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = false          // the edge swipe below does it, and closes the page when there is nothing to go back to
        web.isOpaque = false
        web.backgroundColor = .clear
        let edge = UIScreenEdgePanGestureRecognizer(target: context.coordinator, action: #selector(Coord.edge(_:)))
        edge.edges = .left
        edge.delegate = context.coordinator
        web.addGestureRecognizer(edge)
        context.coordinator.web = web

        let s = site, first = start
        Task { @MainActor in
            await WebAccount.restoreIfNeeded(s)
            for l in await WebEngine.ruleLists(ads: false) { uc.add(l) }
            if ads, let l = await VideoAdRules.list() { uc.add(l) }
            if let u = URL(string: first), SecureStream.allowed(u) { web.load(URLRequest(url: u)) }
        }
        return web
    }

    func updateUIView(_ v: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.lastTick != reloadTick {
            c.lastTick = reloadTick
            if v.url != nil { v.reload() } else if let u = URL(string: start), SecureStream.allowed(u) { v.load(URLRequest(url: u)) }
        }
    }

    static func dismantleUIView(_ v: WKWebView, coordinator: Coord) {
        v.stopLoading()
        v.configuration.userContentController.removeAllUserScripts()
        v.configuration.userContentController.removeScriptMessageHandler(forName: "puFs")
    }

    @MainActor final class Coord: NSObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
        var parent: VideoWebView
        weak var web: WKWebView?
        private var loaded = false                 // the first page finished loading
        private var opened = false                 // the card has been looked for (cards that have no link of their own)
        var lastTick = 0
        private var hopped = Set<String>()       // hosts the site itself sent us to while opening (log-in, region, desktop site)
        init(_ p: VideoWebView) { parent = p; lastTick = p.reloadTick }

        /// The part of a host that identifies the website: m.example.com, www.example.com and example.com are one site.
        private static let shared: Set<String> = ["vercel.app", "netlify.app", "github.io", "pages.dev", "workers.dev", "herokuapp.com", "web.app",
                                                  "firebaseapp.com", "onrender.com", "glitch.me", "repl.co", "fly.dev", "ngrok.io", "trycloudflare.com"]
        static func base(_ host: String) -> String {
            let h: String = host.lowercased()
            let parts: [String] = h.split(separator: ".").map(String.init)
            if parts.count <= 2 || parts.allSatisfy({ Int($0) != nil }) { return h }
            let second: Set<String> = ["co", "com", "org", "net", "gov", "edu", "ac"]
            if parts[parts.count - 1].count == 2, second.contains(parts[parts.count - 2]) { return parts.suffix(3).joined(separator: ".") }
            return parts.suffix(2).joined(separator: ".")
        }
        static func sameSite(_ a: String, _ b: String) -> Bool {
            if a.isEmpty || b.isEmpty { return false }
            if a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a) { return true }
            if shared.contains(base(a)) || shared.contains(base(b)) { return false }     // many unrelated sites live under these
            return base(a) == base(b)
        }

        /// The page's maximise button was pressed and its player uses an address the app can play.
        func gotFullscreen(_ body: Any) {
            guard let d = body as? [String: Any], let src = d["src"] as? String, !src.isEmpty else { return }
            let fs = VideoWebFs(src: src, time: (d["t"] as? NSNumber)?.doubleValue ?? 0,
                                page: web?.url?.absoluteString ?? "", title: web?.title ?? "")
            parent.onFullscreen(fs)
        }

        /// Swipe from the left edge: one page back inside the site, and when there is none, back to the list.
        @objc func edge(_ g: UIScreenEdgePanGestureRecognizer) {
            guard g.state == .ended, let web, g.translation(in: web).x > 60 else { return }
            if web.canGoBack { web.goBack() } else { parent.onBack() }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let u = action.request.url else { decisionHandler(.cancel); return }
            let scheme: String = u.scheme?.lowercased() ?? ""
            if scheme == "about" { decisionHandler(.allow); return }
            guard scheme == "https" || (scheme == "http" && !SecureStream.on) else { decisionHandler(.cancel); return }
            let host: String = (u.host ?? "").lowercased()
            if SecureStream.on && SecureStream.privateHost(host) { decisionHandler(.cancel); return }
            if action.targetFrame?.isMainFrame ?? true {
                if !Self.sameSite(host, parent.site.host) && !hopped.contains(host) {
                    if !loaded && action.navigationType == .other { hopped.insert(host) }     // a redirect while the page is still opening
                    else { parent.onBlocked(host); decisionHandler(.cancel); return }
                }
            }
            if action.targetFrame?.isMainFrame ?? true { parent.onFailed("") }
            decisionHandler(.allow)
        }

        /// A page the site answers with an error (404 …) is not a load failure for WebKit: say so.
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame, let h = response.response as? HTTPURLResponse, h.statusCode >= 400 {
                parent.onFailed("the site answered \(h.statusCode) for \(h.url?.path ?? "this page")")
            }
            decisionHandler(.allow)
        }

        private func failed(_ e: Error) {
            let ns = e as NSError
            if ns.code == NSURLErrorCancelled || (ns.domain == "WebKitErrorDomain" && ns.code == 102) { return }
            parent.onFailed(ns.localizedDescription)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }

        private static func quoted(_ s: String) -> String {
            guard let d = try? JSONSerialization.data(withJSONObject: [s]), let t = String(data: d, encoding: .utf8) else { return "\"\"" }
            return String(t.dropFirst().dropLast())
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            if !opened && !(parent.openId.isEmpty && parent.openTitle.isEmpty) {
                opened = true
                webView.evaluateJavaScript("(" + VideoWebView.openScript + ")(" + Self.quoted(parent.openId) + "," + Self.quoted(parent.openTitle) + ")", completionHandler: nil)
            }
        }

        /// Links that want a new window: ones on the same website open here, the rest (usually ads) are dropped.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let u = action.request.url, Self.sameSite((u.host ?? "").lowercased(), parent.site.host) { webView.load(action.request) }
            return nil
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
    }

    /// A card that has no link of its own (the app only knows its name and id): on the site's home page find the card's link (by id, then by name)
    /// and open it, waiting a few seconds for a single-page site to draw its feed.
    static let openScript: String = #"""
function (id, title) {
  var tries = 0;
  function norm(s) { return String(s || '').replace(/\s+/g, ' ').trim().toLowerCase(); }
  var want = norm(title);
  function attempt() {
    tries++;
    try {
      var all = document.querySelectorAll('a[href]'), a = null, i;
      if (id) for (i = 0; i < all.length; i++) { if ((all[i].getAttribute('href') || '').indexOf(id) >= 0) { a = all[i]; break; } }
      if (!a && want) {
        for (i = 0; i < all.length; i++) {
          var t = norm(all[i].getAttribute('title') || all[i].getAttribute('aria-label') || all[i].textContent);
          if (t && (t === want || (want.length > 8 && t.indexOf(want) >= 0))) { a = all[i]; break; }
        }
      }
      if (a) { a.click(); return true; }
      if (tries > 6 && id && window.puMusic && typeof window.puMusic.play === 'function') { window.puMusic.play(id); return true; }
    } catch (e) {}
    return false;
  }
  if (attempt()) return;
  var iv = setInterval(function () { if (attempt() || tries > 30) clearInterval(iv); }, 500);
}
"""#

    /// Ad blocker inside the page: hides ad slots, presses "Skip ad", and runs a short advert to its end (muted) when the player says an advert is playing.
    static let adScript: String = #"""
;(function () {
  if (window.__puAdInit) return; window.__puAdInit = 1;
  var hide = ['ytd-ad-slot-renderer', 'ytd-display-ad-renderer', 'ytd-promoted-sparkles-web-renderer', 'ytd-promoted-video-renderer',
    'ytd-in-feed-ad-layout-renderer', 'ytd-banner-promo-renderer', 'ytd-statement-banner-renderer', 'ytd-companion-slot-renderer',
    'ytm-promoted-sparkles-web-renderer', 'ytm-companion-ad-renderer', 'ytm-promoted-video-renderer', '#masthead-ad', '#player-ads',
    '.ytp-ad-overlay-container', '.ytp-ad-text-overlay', '.video-ads', 'ins.adsbygoogle', '.adsbygoogle', '[id^="google_ads_iframe"]',
    '[data-ad-slot]', '[data-ad-client]'].join(',') + '{display:none!important}';
  try { var st = document.createElement('style'); st.textContent = hide; (document.head || document.documentElement).appendChild(st); } catch (e) {}
  var FLAG = '.ad-showing,.ad-interrupting,.vjs-ad-playing,.vjs-ad-loading,.jw-flag-ads,.jw-flag-ads-vpaid,.jw-flag-ads-googleima,.ytp-ad-player-overlay,.ytp-ad-player-overlay-layout,.videoAdUi';
  var SKIP = '.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-skip-ad-button,.ytp-ad-skip-button-container button,.videoAdUiSkipButton,.jw-skip,.skip-ad,.skip-ad-button,[class~="skipAd"],button[aria-label*="skip ad" i]';
  var CLOSE = '.ytp-ad-overlay-close-button,.ytp-ad-overlay-close-container';
  var saved = null;
  function tick() {
    try {
      var flagged = document.querySelector(FLAG);
      var sk = document.querySelector(SKIP); if (sk) sk.click();
      var cl = document.querySelector(CLOSE); if (cl) cl.click();
      var v = document.querySelector('.html5-main-video') || document.querySelector('video');
      if (!v) return;
      if (flagged) {
        var d = v.duration;
        if (isFinite(d) && d > 0 && d <= 120) {     // adverts are short: a long video is never run to its end
          if (!saved) saved = { m: v.muted, r: v.playbackRate };
          v.muted = true; v.playbackRate = 16;
          if (v.currentTime < d - 0.3) v.currentTime = d - 0.1;
        }
      } else if (saved) {
        v.muted = saved.m; v.playbackRate = saved.r; saved = null;
      }
    } catch (e) {}
  }
  window.setInterval(tick, 400);
})();
"""#

    /// The site's maximise button: when the page's player uses an address the app can play (a direct file, or an HLS playlist) the app's own
    /// player takes over; when the page streams from memory (a blob: player) the page's own full screen is used instead.
    static let script: String = #"""
;(function () {
  if (window.__puVsInit) return; window.__puVsInit = 1;
  var found = window.__puVs = [];
  function note(u) {
    try {
      u = new URL(String(u), location.href).href;
      if (/^https?:/i.test(u) && /\.m3u8(\?|#|$)/i.test(u)) { found.push(u); if (found.length > 30) found.shift(); }
    } catch (e) {}
  }
  try {
    var ox = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (m, u) { note(u); return ox.apply(this, arguments); };
    var of = window.fetch;
    if (of) window.fetch = function (i) { try { note(typeof i === 'string' ? i : (i && i.url) || ''); } catch (e) {} return of.apply(this, arguments); };
  } catch (e) {}
  var E = Element.prototype, H = HTMLVideoElement.prototype;
  var origRF = E.requestFullscreen || E.webkitRequestFullscreen || E.webkitRequestFullScreen;
  var origEnter = H.webkitEnterFullscreen;
  function vid(x) {
    try {
      if (x && x.tagName === 'VIDEO') return x;
      if (x && x.querySelector) { var v = x.querySelector('video'); if (v) return v; }
    } catch (e) {}
    return document.querySelector('video');
  }
  function go(x) {
    var v = vid(x), c = '';
    try { c = v ? (v.currentSrc || v.src || '') : ''; } catch (e) {}
    var hls = '';
    for (var i = found.length - 1; i >= 0; i--) { if (/\.m3u8(\?|#|$)/i.test(found[i])) { hls = found[i]; break; } }
    var direct = /^https?:/i.test(c) ? c : hls;
    var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.puFs;
    if (direct && h) {
      var t = 0;
      try { if (v) { t = v.currentTime; v.pause(); } } catch (e) {}
      h.postMessage({ src: direct, t: t });
      return Promise.resolve();
    }
    try {
      if (origRF) return origRF.call(x || document.documentElement);
      if (v && origEnter) { origEnter.call(v); return Promise.resolve(); }
    } catch (e) {}
    return Promise.resolve();
  }
  try {
    E.requestFullscreen = function () { return go(this); };
    E.webkitRequestFullscreen = E.requestFullscreen;
    E.webkitRequestFullScreen = E.requestFullscreen;
    H.webkitEnterFullscreen = function () { go(this); };
    H.webkitEnterFullScreen = H.webkitEnterFullscreen;
    try { Object.defineProperty(document, 'fullscreenEnabled', { get: function () { return true; } }); } catch (e) {}
    try { Object.defineProperty(document, 'webkitFullscreenEnabled', { get: function () { return true; } }); } catch (e) {}
  } catch (e) {}
})();
"""#
}
