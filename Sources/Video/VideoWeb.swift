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

/// The site's own watch page (player with its gear button, description, comments, suggestions), using the whole screen so the site shows
/// its wide layout. Its maximise button opens the app's own player; a swipe from the left edge goes back.
struct VideoWatchScreen: View {
    let site: WebSite
    let song: OnlineSong
    let onPlay: ([PlayItem], Int) -> Void
    let onBack: () -> Void
    let toast: (String) -> Void
    @State private var busy = false

    var body: some View {
        ZStack {
            VideoWebView(site: site,
                         start: WebRef.parse(song.stream).url,
                         onFullscreen: { openPlayer($0) },
                         onBack: onBack,
                         onBlocked: { toast("Blocked a link that leaves the website.") })
            if busy { ProgressView().padding(20).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)) }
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
    let onFullscreen: (VideoWebFs) -> Void
    let onBack: () -> Void
    let onBlocked: () -> Void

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
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        let uc = WKUserContentController()
        uc.addUserScript(WKUserScript(source: VideoWebView.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        uc.add(VideoWebHandler(context.coordinator), name: "puFs")
        cfg.userContentController = uc

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.customUserAgent = VideoWebView.desktopUA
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

    @MainActor final class Coord: NSObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
        var parent: VideoWebView
        weak var web: WKWebView?
        init(_ p: VideoWebView) { parent = p }

        static func sameSite(_ a: String, _ b: String) -> Bool {
            if a.isEmpty || b.isEmpty { return false }
            return a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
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
