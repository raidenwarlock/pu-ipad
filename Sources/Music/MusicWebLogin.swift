import SwiftUI
import WebKit
import CryptoKit
import Security

/// Optional sign-in for one of the user's websites.
///
/// The user signs in on the site's own page in a visible browser (the app never sees the password). The site sets its cookie in the shared
/// browser storage, which the two hidden browsers use too, so searches and playback are the signed-in user's. To stay signed in until
/// "Log out" the app makes session cookies long-lived (a year), keeps an encrypted backup of them, and puts them back if iOS cleared them.
@MainActor
enum WebAccount {
    static let changed = Notification.Name("pu.web.login.changed")
    private static var restored = Set<String>()

    // MARK: state

    static func user(_ s: WebSite) -> String? {
        let u = UserDefaults.standard.string(forKey: "music_web_user_" + s.id) ?? ""
        return u.isEmpty ? nil : u
    }
    static func signedIn(_ s: WebSite) -> Bool { UserDefaults.standard.bool(forKey: "music_web_in_" + s.id) }

    private static func setState(_ s: WebSite, signedIn: Bool, user: String?) {
        let d = UserDefaults.standard
        d.set(signedIn, forKey: "music_web_in_" + s.id)
        if let user, !user.isEmpty { d.set(user, forKey: "music_web_user_" + s.id) } else if !signedIn { d.removeObject(forKey: "music_web_user_" + s.id) }
    }

    // MARK: cookies

    nonisolated static func matches(_ c: HTTPCookie, host: String) -> Bool {
        let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
        let h = host.lowercased(), dd = d.lowercased()
        if h.isEmpty || dd.isEmpty { return false }
        return h == dd || h.hasSuffix("." + dd) || dd.hasSuffix("." + h)
    }

    private static var store: WKHTTPCookieStore { WKWebsiteDataStore.default().httpCookieStore }

    static func cookies(for host: String) async -> [HTTPCookie] {
        await withCheckedContinuation { (c: CheckedContinuation<[HTTPCookie], Never>) in
            store.getAllCookies { c.resume(returning: $0.filter { matches($0, host: host) }) }
        }
    }

    private static func set(_ c: HTTPCookie) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in store.setCookie(c) { k.resume() } }
    }
    private static func delete(_ c: HTTPCookie) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in store.delete(c) { k.resume() } }
    }

    /// Cookies that would die with the app (no date, or a short one) get a year, then everything is written to the encrypted backup.
    static func persist(_ s: WebSite) async {
        let all = await cookies(for: s.host)
        if all.isEmpty { return }
        let year = Date().addingTimeInterval(365 * 24 * 3600)
        var keep: [HTTPCookie] = []
        for c in all {
            if c.expiresDate == nil || c.expiresDate! < Date().addingTimeInterval(30 * 24 * 3600) {
                var p = c.properties ?? [:]
                p[.expires] = year
                p.removeValue(forKey: .discard)
                if let n = HTTPCookie(properties: p) { await set(n); keep.append(n); continue }
            }
            keep.append(c)
        }
        writeBackup(s, keep)
    }

    /// iOS cleared the browser's cookies (or the app was reinstalled over): put the saved sign-in back. Once per launch and website.
    static func restoreIfNeeded(_ s: WebSite) async {
        guard signedIn(s), restored.insert(s.id).inserted else { return }
        let have = await cookies(for: s.host)
        let saved = readBackup(s)
        for c in saved where !have.contains(where: { $0.name == c.name && $0.domain == c.domain && $0.path == c.path }) { await set(c) }
    }

    /// Signed in at the site's page: remember it (and who, when the site tells in <meta name="pu-user" content="Name">).
    static func loginFinished(_ s: WebSite, user: String?, cookiesAtOpen: Int) async {
        let now = await cookies(for: s.host)
        let signed = (user?.isEmpty == false) || now.count > cookiesAtOpen
        setState(s, signedIn: signed, user: user)
        if signed { await persist(s) }
        restored.insert(s.id)
        changedEverywhere(s)
    }

    /// Wipes the site's cookies and saved data and the backup; the app goes on working signed out.
    static func logout(_ s: WebSite) async {
        for c in await cookies(for: s.host) { await delete(c) }
        let types: Set<String> = [WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeCookies]
        let ds = WKWebsiteDataStore.default()
        let recs = await withCheckedContinuation { (c: CheckedContinuation<[WKWebsiteDataRecord], Never>) in ds.fetchDataRecords(ofTypes: types) { c.resume(returning: $0) } }
        let mine = recs.filter { r in
            let n = r.displayName.lowercased(), h = s.host
            return !n.isEmpty && (h == n || h.hasSuffix("." + n) || n.hasSuffix("." + h))
        }
        if !mine.isEmpty { await ds.removeData(ofTypes: types, for: mine) }
        try? FileManager.default.removeItem(at: backupURL(s))
        setState(s, signedIn: false, user: nil)
        restored.remove(s.id)
        changedEverywhere(s)
    }

    private static func changedEverywhere(_ s: WebSite) {
        OnlineSearchCache.clear()
        MixCache.clear(s.id)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    // MARK: the encrypted backup

    private struct Saved: Codable {
        var name: String, value: String, domain: String, path: String
        var expires: Double?, secure: Bool, httpOnly: Bool
    }

    private static func backupURL(_ s: WebSite) -> URL {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("weblogin_\(s.id).bin")
    }

    private static func key() -> SymmetricKey {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "pu.weblogin", kSecAttrAccount as String: "key"]
        var q = base
        q[kSecReturnData as String] = true
        var out: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, d.count == 32 { return SymmetricKey(data: d) }
        let k = SymmetricKey(size: .bits256)
        var add = base
        add[kSecValueData as String] = k.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemDelete(base as CFDictionary)
        SecItemAdd(add as CFDictionary, nil)
        return k
    }

    private static func writeBackup(_ s: WebSite, _ list: [HTTPCookie]) {
        let items = list.map { Saved(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                                     expires: $0.expiresDate?.timeIntervalSince1970, secure: $0.isSecure, httpOnly: $0.isHTTPOnly) }
        guard let json = try? JSONEncoder().encode(items), let box = try? AES.GCM.seal(json, using: key()), let data = box.combined else { return }
        try? data.write(to: backupURL(s), options: [.atomic, .completeFileProtection])
    }

    private static func readBackup(_ s: WebSite) -> [HTTPCookie] {
        guard let data = try? Data(contentsOf: backupURL(s)), let box = try? AES.GCM.SealedBox(combined: data),
              let json = try? AES.GCM.open(box, using: key()), let items = try? JSONDecoder().decode([Saved].self, from: json) else { return [] }
        let year = Date().addingTimeInterval(365 * 24 * 3600)
        return items.compactMap { i in
            var p: [HTTPCookiePropertyKey: Any] = [.name: i.name, .value: i.value, .domain: i.domain, .path: i.path.isEmpty ? "/" : i.path]
            let exp = i.expires.map { Date(timeIntervalSince1970: $0) } ?? year
            p[.expires] = exp > Date() ? exp : year
            if i.secure { p[.secure] = "TRUE" }
            if i.httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            return HTTPCookie(properties: p)
        }
    }

    // MARK: for the backup file (the file itself is locked with the user's passphrase)

    /// The site's sign-in as the backup holds it (cookies the site gave the app; the app never knows the password).
    static func exportSaved(_ s: WebSite) async -> Data? {
        let live = await cookies(for: s.host)
        let list = live.isEmpty ? readBackup(s) : live
        if list.isEmpty { return nil }
        let items = list.map { Saved(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                                     expires: $0.expiresDate?.timeIntervalSince1970, secure: $0.isSecure, httpOnly: $0.isHTTPOnly) }
        return try? JSONEncoder().encode(items)
    }

    /// Puts a saved sign-in back. Only cookies that belong to this very site are taken (a backup can never plant cookies for other sites).
    static func importSaved(_ s: WebSite, _ data: Data, user: String?) async {
        guard let items = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        let year = Date().addingTimeInterval(365 * 24 * 3600)
        var list: [HTTPCookie] = []
        for i in items {
            var p: [HTTPCookiePropertyKey: Any] = [.name: i.name, .value: i.value, .domain: i.domain, .path: i.path.isEmpty ? "/" : i.path]
            let exp = i.expires.map { Date(timeIntervalSince1970: $0) } ?? year
            p[.expires] = exp > Date() ? exp : year
            if i.secure { p[.secure] = "TRUE" }
            if i.httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let c = HTTPCookie(properties: p), matches(c, host: s.host) { list.append(c) }
        }
        for c in list { await set(c) }
        if !list.isEmpty { writeBackup(s, list) }
        setState(s, signedIn: !list.isEmpty, user: user)
        restored.insert(s.id)
        changedEverywhere(s)
    }
}

// MARK: - the visible sign-in page

@MainActor
final class WebLoginModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    @Published var loading = true
    @Published var user: String?
    @Published var host = ""

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()                       // the same storage the hidden browsers use
        web = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        web.customUserAgent = WebEngine.userAgent
        web.allowsBackForwardNavigationGestures = true
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func open(_ site: WebSite) {
        host = site.host
        let home = site.home.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = URL(string: home), u.scheme?.lowercased() == "https" { web.load(URLRequest(url: u)) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = action.request.url else { decisionHandler(.cancel); return }
        if u.absoluteString == "about:blank" { decisionHandler(.allow); return }
        guard u.scheme?.lowercased() == "https", let h = u.host, !SecureStream.privateHost(h) else { decisionHandler(.cancel); return }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        webView.evaluateJavaScript("(document.querySelector('meta[name=\"pu-user\"]')||{}).content||''") { [weak self] r, _ in
            let n = (r as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Task { @MainActor in if !n.isEmpty { self?.user = n } }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading = false }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loading = false }

    // a link that wants a new window opens in this one
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, let u = action.request.url, u.scheme?.lowercased() == "https" { webView.load(URLRequest(url: u)) }
        return nil
    }
}

private struct WebLoginHost: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

struct WebLoginSheet: View {
    let site: WebSite
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = WebLoginModel()
    @State private var before = 0
    @State private var finishing = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let u = model.user {
                    Text("Signed in as \(u). Tap Done to keep it.").font(.footnote).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(8).background(Color.green.opacity(0.35))
                }
                WebLoginHost(web: model.web)
                Text("Sign in with email and password (or a link / code your site sends). Google and social sign-in is blocked by those companies inside apps. The app never sees your password.")
                    .font(.caption2).foregroundStyle(.secondary).padding(8)
            }
            .navigationTitle(site.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if model.loading || finishing { ProgressView() }
                    else { Button("Done") { finish() }.bold() }
                }
            }
            .task {
                before = await WebAccount.cookies(for: site.host).count
                await WebAccount.restoreIfNeeded(site)
                model.open(site)
            }
        }
    }

    private func finish() {
        finishing = true
        Task { @MainActor in
            await WebAccount.loginFinished(site, user: model.user, cookiesAtOpen: before)
            finishing = false
            dismiss()
        }
    }
}

/// One line under a website in Settings → Online sources.
struct WebLoginRow: View {
    let site: WebSite
    let onLogin: () -> Void
    @State private var tick = 0

    var body: some View {
        let _ = tick
        HStack(spacing: 10) {
            if WebAccount.signedIn(site) {
                Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(.green)
                Text("Logged in" + (WebAccount.user(site).map { " as \($0)" } ?? "")).font(.caption)
                Spacer()
                Button("Log out") {
                    Task { @MainActor in await WebAccount.logout(site); tick += 1 }
                }.font(.caption.weight(.semibold)).buttonStyle(.borderless).foregroundStyle(.red)
            } else {
                Image(systemName: "person.crop.circle").foregroundStyle(.secondary)
                Text("Not logged in (optional)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Log in", action: onLogin).font(.caption.weight(.semibold)).buttonStyle(.borderless)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: WebAccount.changed)) { _ in tick += 1 }
    }
}
