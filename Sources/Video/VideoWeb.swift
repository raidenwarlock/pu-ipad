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

/// What the watch page knew about its player when "maximise" was pressed.
struct VideoWebSnapshot {
    var current: String
    var sniffed: [String]
    var resources: [String]
    var page: String
    var title: String
    var time: Double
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

    private var site: WebSite? { sites.first { $0.id == siteId } ?? sites.first }

    var body: some View {
        if let w = watching {
            VideoWatchScreen(site: w.site, song: w.song, onPlay: onPlay, toast: toast)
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

/// The site's own watch page (player with its gear button, description, comments, suggestions), in a column that fits the iPad.
/// Its maximise button opens the app's own player.
struct VideoWatchScreen: View {
    let site: WebSite
    let song: OnlineSong
    let onPlay: ([PlayItem], Int) -> Void
    let toast: (String) -> Void
    @State private var busy = false

    var body: some View {
        GeometryReader { geo in
            let w: CGFloat = min(geo.size.width - 24, 760)
            ZStack {
                VideoWebView(site: site,
                             start: WebRef.parse(song.stream).url,
                             onFullscreen: { openPlayer($0) },
                             onBlocked: { toast("Blocked a link that leaves the website.") })
                    .frame(width: w, height: max(geo.size.height - 16, 100))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .sketchBorder(47, 12)
                if busy { ProgressView().padding(20).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func openPlayer(_ s: VideoWebSnapshot) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            guard let src = Self.pick(s), let url = URL(string: src) else {
                toast("Couldn't find this video's address. Try another quality in the gear menu.")
                return
            }
            let referer: String = s.page.isEmpty ? site.home : s.page
            let headers = await WebEngine.audioHeaders(src: src, referer: referer)
            let title: String = s.title.isEmpty ? song.title : s.title
            var item = PlayItem(url: url, title: title, key: "net:web:" + String(Fnv.hash(src), radix: 16), bookmark: nil, scoped: false)
            item.headers = headers
            onPlay([item], 0)
        }
    }

    /// The video address the page's player is using: its current source, else the last playlist / video file it asked for.
    private static func pick(_ s: VideoWebSnapshot) -> String? {
        func path(_ u: String) -> String {
            let a: String = u.split(separator: "?").first.map(String.init) ?? u
            return (a.split(separator: "#").first.map(String.init) ?? a).lowercased()
        }
        func ok(_ u: String) -> Bool {
            guard !u.isEmpty, !u.hasPrefix("blob:"), let url = URL(string: u), let h = url.host,
                  url.scheme == "https" || url.scheme == "http", SecureStream.allowed(u) else { return false }
            return !AdFilter.blockedHost(h)
        }
        if ok(s.current) { return s.current }
        let media: [String] = (s.sniffed + s.resources).filter { u in
            let p = path(u)
            return ok(u) && (p.hasSuffix(".m3u8") || p.hasSuffix(".mp4") || p.hasSuffix(".m4v") || p.hasSuffix(".mov"))
        }
        return media.last(where: { path($0).hasSuffix(".m3u8") }) ?? media.last
    }
}

/// Passes the page's "maximise" message on without the page holding the web view alive.
private final class VideoWebHandler: NSObject, WKScriptMessageHandler {
    weak var target: VideoWebView.Coord?
    init(_ t: VideoWebView.Coord) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        Task { @MainActor [weak target] in target?.fullscreen() }
    }
}

struct VideoWebView: UIViewRepresentable {
    let site: WebSite
    let start: String
    let onFullscreen: (VideoWebSnapshot) -> Void
    let onBlocked: () -> Void

    func makeCoordinator() -> Coord { Coord(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let uc = WKUserContentController()
        uc.addUserScript(WKUserScript(source: VideoWebView.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        uc.add(VideoWebHandler(context.coordinator), name: "puFs")
        cfg.userContentController = uc

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.customUserAgent = WebEngine.userAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.backgroundColor = .clear
        context.coordinator.web = web

        let s = site, first = start
        Task { @MainActor in
            await WebAccount.restoreIfNeeded(s)
            for l in await WebEngine.ruleLists(ads: NetGuard.adFilter) { uc.add(l) }
            if let u = URL(string: first), SecureStream.allowed(u) { web.load(URLRequest(url: u)) }
        }
        return web
    }

    func updateUIView(_ v: WKWebView, context: Context) { context.coordinator.parent = self }

    static func dismantleUIView(_ v: WKWebView, coordinator: Coord) {
        v.stopLoading()
        v.configuration.userContentController.removeAllUserScripts()
        v.configuration.userContentController.removeScriptMessageHandler(forName: "puFs")
    }

    @MainActor final class Coord: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: VideoWebView
        weak var web: WKWebView?
        init(_ p: VideoWebView) { parent = p }

        static func sameSite(_ a: String, _ b: String) -> Bool {
            if a.isEmpty || b.isEmpty { return false }
            return a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
        }

        /// The page's maximise button was pressed: gather what its player is using and hand it to the app's player.
        func fullscreen() {
            guard let web else { return }
            let js = "JSON.stringify({cur:(function(){var v=document.querySelector('video');return v?(v.currentSrc||v.src||''):''})(),"
                + "t:(function(){var v=document.querySelector('video');return v?v.currentTime:0})(),"
                + "sn:window.__puVs||[],rs:(performance.getEntriesByType('resource')||[]).map(function(e){return e.name}).slice(-150)})"
            let page: String = web.url?.absoluteString ?? ""
            let title: String = web.title ?? ""
            web.evaluateJavaScript(js) { [weak self] r, _ in
                guard let str = r as? String, let d = str.data(using: .utf8),
                      let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
                let snap = VideoWebSnapshot(current: o["cur"] as? String ?? "",
                                            sniffed: o["sn"] as? [String] ?? [],
                                            resources: o["rs"] as? [String] ?? [],
                                            page: page, title: title,
                                            time: (o["t"] as? NSNumber)?.doubleValue ?? 0)
                Task { @MainActor in self?.parent.onFullscreen(snap) }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let u = action.request.url else { decisionHandler(.cancel); return }
            let scheme: String = u.scheme?.lowercased() ?? ""
            if scheme == "about" { decisionHandler(.allow); return }
            guard scheme == "https" || (scheme == "http" && !SecureStream.on) else { decisionHandler(.cancel); return }
            let host: String = (u.host ?? "").lowercased()
            if SecureStream.on && SecureStream.privateHost(host) { decisionHandler(.cancel); return }
            if action.targetFrame?.isMainFrame ?? true {
                if !Self.sameSite(host, parent.site.host) { parent.onBlocked(); decisionHandler(.cancel); return }
            }
            decisionHandler(.allow)
        }

        /// Links that want a new window: ones on the same website open here, the rest (usually ads) are dropped.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let u = action.request.url, Self.sameSite((u.host ?? "").lowercased(), parent.site.host) { webView.load(action.request) }
            return nil
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
    }

    /// Makes the site's maximise buttons open the app's player, and notes the video addresses the page asks for (a blob: player hides its own).
    static let script: String = #"""
;(function () {
  if (window.__puVsInit) return; window.__puVsInit = 1;
  var found = window.__puVs = [];
  function note(u) {
    try {
      u = new URL(String(u), location.href).href;
      if (/^https?:/i.test(u) && /\.(m3u8|mp4|m4v|mov)(\?|#|$)/i.test(u)) { found.push(u); if (found.length > 60) found.shift(); }
    } catch (e) {}
  }
  try {
    var ox = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (m, u) { note(u); return ox.apply(this, arguments); };
    var of = window.fetch;
    if (of) window.fetch = function (i) { try { note(typeof i === 'string' ? i : (i && i.url) || ''); } catch (e) {} return of.apply(this, arguments); };
  } catch (e) {}
  function vid(x) {
    try {
      if (x && x.tagName === 'VIDEO') return x;
      if (x && x.querySelector) { var v = x.querySelector('video'); if (v) return v; }
    } catch (e) {}
    return document.querySelector('video');
  }
  function go(x) {
    var v = vid(x);
    try { if (v) v.pause(); } catch (e) {}
    try { window.webkit.messageHandlers.puFs.postMessage('fs'); } catch (e) {}
    return Promise.resolve();
  }
  try {
    var E = Element.prototype;
    E.requestFullscreen = function () { return go(this); };
    E.webkitRequestFullscreen = E.requestFullscreen;
    E.webkitRequestFullScreen = E.requestFullscreen;
    var H = HTMLVideoElement.prototype;
    H.webkitEnterFullscreen = function () { go(this); };
    H.webkitEnterFullScreen = H.webkitEnterFullscreen;
    try { Object.defineProperty(document, 'fullscreenEnabled', { get: function () { return true; } }); } catch (e) {}
    try { Object.defineProperty(document, 'webkitFullscreenEnabled', { get: function () { return true; } }); } catch (e) {}
  } catch (e) {}
})();
"""#
}
