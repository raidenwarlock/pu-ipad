import SwiftUI
import UIKit
import Network
import CryptoKit
import CommonCrypto
import LocalAuthentication

// MARK: - Wi-Fi or not (for "video only on Wi-Fi")

/// Watches the connection. Cellular, Personal Hotspot and Low Data Mode count as "not Wi-Fi".
final class NetWatch: @unchecked Sendable {
    static let shared = NetWatch()
    private let mon = NWPathMonitor()
    private let lock = NSLock()
    private var wifi = true
    var onWifi: Bool { lock.lock(); defer { lock.unlock() }; return wifi }

    private init() {
        mon.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            let ok = p.status != .satisfied || !(p.isExpensive || p.isConstrained)
            self.lock.lock(); self.wifi = ok; self.lock.unlock()
        }
        mon.start(queue: DispatchQueue(label: "pu.netwatch"))
    }
}

extension OnlinePrefs {
    /// Website songs play at the site's lowest picture quality while nobody is watching the picture.
    static var saveData: Bool {
        get { UserDefaults.standard.object(forKey: "music_save_data") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "music_save_data") }
    }
    /// The picture of a website song is shown only on Wi-Fi.
    static var videoWifiOnly: Bool {
        get { UserDefaults.standard.object(forKey: "music_video_wifi") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "music_video_wifi") }
    }
}

extension Notification.Name {
    static let puSongLink = Notification.Name("pu.songlink")
}

// MARK: - recent searches

enum RecentSearches {
    private static let key = "music_recent_searches"
    static var list: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2, t.count <= 80 else { return }
        var l = list.filter { $0.lowercased() != t.lowercased() }
        l.insert(t, at: 0)
        UserDefaults.standard.set(Array(l.prefix(10)), forKey: key)
    }
    static func remove(_ q: String) { UserDefaults.standard.set(list.filter { $0 != q }, forKey: key) }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

// MARK: - how each website did on its last search

struct SiteHealthRec: Codable {
    var at: Double
    var finished: Bool
    var count: Int
    var ms: Int
    var diag: String
}

enum SiteHealth {
    private static let key = "music_site_health"
    static func all() -> [String: SiteHealthRec] {
        guard let d = UserDefaults.standard.data(forKey: key), let m = try? JSONDecoder().decode([String: SiteHealthRec].self, from: d) else { return [:] }
        return m
    }
    static func get(_ id: String) -> SiteHealthRec? { all()[id] }
    static func record(_ id: String, finished: Bool, count: Int, ms: Int, diag: String) {
        var m = all()
        m[id] = SiteHealthRec(at: Date().timeIntervalSince1970, finished: finished, count: count, ms: ms, diag: String(diag.prefix(1500)))
        if let d = try? JSONEncoder().encode(m) { UserDefaults.standard.set(d, forKey: key) }
    }
    static func summary(_ r: SiteHealthRec) -> (text: String, color: Color) {
        let secs = String(format: "%.1f", Double(r.ms) / 1000)
        if !r.finished { return ("Did not finish last time (slow, or the browser was busy)", .orange) }
        if r.count == 0 { return ("Found nothing last time. The page may have changed, or that search has no match.", .orange) }
        if r.ms > 12_000 { return ("Working, but slow (\(secs) s, \(r.count) found)", .yellow) }
        return ("Working (\(r.count) found in \(secs) s)", .green)
    }
}

struct SiteHealthRow: View {
    let site: WebSite
    @State private var rec: SiteHealthRec?
    @State private var checking = false
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if checking {
                    ProgressView().controlSize(.mini).tint(.white)
                    Text("Checking…").font(.caption)
                } else if let rec {
                    let s = SiteHealth.summary(rec)
                    Circle().fill(s.color).frame(width: 8, height: 8)
                    Text(s.text).font(.caption).lineLimit(3)
                } else {
                    Circle().fill(Color.gray).frame(width: 8, height: 8)
                    Text("Not searched yet").font(.caption)
                }
                Spacer()
                Button("Check now") {
                    checking = true
                    Task { @MainActor in
                        _ = await WebEngine.search(site, "love")
                        rec = SiteHealth.get(site.id)
                        checking = false
                    }
                }
                .font(.caption.weight(.semibold)).buttonStyle(.borderless).disabled(checking)
            }
            .foregroundStyle(Color(hex: 0xB4B9C4))
            if let rec, !rec.diag.isEmpty {
                Button { details.toggle() } label: { Text(details ? "Hide details" : "Why?").font(.caption2.weight(.semibold)) }
                    .buttonStyle(.borderless)
                if details {
                    Text(rec.diag).font(.system(size: 10, design: .monospaced)).foregroundStyle(Color(hex: 0x8C92A0))
                        .textSelection(.enabled).padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
                }
            }
        }
        .onAppear { rec = SiteHealth.get(site.id) }
    }
}

// MARK: - song links (share a song, open it in the app)

/// A shared song is a link of the app's own kind (probablyuseless://song?d=…). Websites cannot be opened by an https "universal link" from
/// a sideloaded app, so the share text carries the song's normal page address as well as the app link.
@MainActor
enum SongLink {
    static var pending: OnlineSong?

    private struct Wire: Codable { var i: String; var t: String; var a: String; var s: String; var o: String; var d: Double; var w: String? }

    static func appURL(_ s: OnlineSong) -> URL? {
        guard !s.id.hasPrefix("local:") else { return nil }
        let w = Wire(i: s.id, t: s.title, a: s.artist, s: s.stream, o: s.source, d: s.duration, w: s.artwork)
        guard let d = try? JSONEncoder().encode(w) else { return nil }
        let b = d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: "\(WidgetBridge.scheme)://song?d=\(b)")
    }

    static func shareText(for s: OnlineSong) -> String {
        var lines = [s.artist.isEmpty ? s.title : "\(s.title) – \(s.artist)"]
        let page = WebEngine.isWebSong(s) ? WebRef.parse(s.stream).url : s.stream
        if page.hasPrefix("https://") { lines.append(page) }
        if let u = appURL(s) { lines.append("Open in the app: " + u.absoluteString) }
        return lines.joined(separator: "\n")
    }

    /// Reads a song link. Anything odd is refused: not https, a website that is not one of yours, a page on another host.
    static func parse(_ url: URL) -> OnlineSong? {
        guard url.scheme?.lowercased() == WidgetBridge.scheme, url.host?.lowercased() == "song",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let d = comps.queryItems?.first(where: { $0.name == "d" })?.value, d.count < 8000 else { return nil }
        var b = d.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let data = Data(base64Encoded: b), let w = try? JSONDecoder().decode(Wire.self, from: data) else { return nil }
        let title = String(w.t.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !title.isEmpty, !w.i.isEmpty, w.i.count < 400, !w.i.hasPrefix("local:"), w.s.count < 4000, SecureStream.allowed(w.s) else { return nil }
        let art = (w.w?.hasPrefix("https://") == true && (w.w?.count ?? 0) < 1000) ? w.w : nil
        let song = OnlineSong(id: w.i, title: title, artist: String(w.a.prefix(200)), artwork: art, stream: w.s, source: String(w.o.prefix(60)), duration: max(0, min(w.d, 36_000)))
        if WebEngine.isWebSong(song) {
            guard let site = WebEngine.siteFor(song), let host = URL(string: WebRef.parse(w.s).url)?.host?.lowercased() else { return nil }
            let h = site.host
            guard host == h || host.hasSuffix("." + h) || h.hasSuffix("." + host) else { return nil }
        }
        return song
    }
}

// MARK: - the backup file

enum BackupKit {
    struct Login: Codable { var site: String; var user: String?; var cookies: Data }

    struct Payload: Codable {
        var version = 1
        var made: Double
        var playlists: [String: [OnlineSong]]
        var mixed: [String: [MixedItem]]
        var recent: [OnlineSong]?
        var sources: [String]
        var webSites: [WebSite]
        var presets: [String: Bool]
        var jamendoId: String
        var prefs: [String: Bool]
        var webQuality: String
        var searches: [String]
        var logins: [Login]?
        var nums: [String: Int]?
    }

    enum Failure: LocalizedError {
        case wrongPassphrase, notABackup, tooNew
        var errorDescription: String? {
            switch self {
            case .wrongPassphrase: return "That passphrase does not open this file (or the file was changed)."
            case .notABackup: return "This is not a backup made by this app."
            case .tooNew: return "This backup was made by a newer version of the app."
            }
        }
    }

    private static let magic = Data("PUBK1".utf8)
    private static let rounds: UInt32 = 600_000

    // ---- protection: passphrase -> PBKDF2-HMAC-SHA256 (600 000 rounds, random salt) -> AES-256-GCM, the header is authenticated too

    private static func derive(_ pass: String, salt: Data, rounds: UInt32) -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        let saltB = [UInt8](salt)
        _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pass, pass.utf8.count, saltB, saltB.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &out, out.count)
        return SymmetricKey(data: out)
    }

    static func encrypt(_ p: Payload, passphrase: String) async throws -> Data {
        let json = try JSONEncoder().encode(p)
        return try await Task.detached(priority: .userInitiated) {
            var salt = Data(count: 16)
            let ok = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
            guard ok == errSecSuccess else { throw Failure.notABackup }
            var r = rounds.bigEndian
            let header = magic + Data(bytes: &r, count: 4) + salt
            let key = derive(passphrase, salt: salt, rounds: rounds)
            let box = try AES.GCM.seal(json, using: key, authenticating: header)
            guard let body = box.combined else { throw Failure.notABackup }
            return header + body
        }.value
    }

    static func decrypt(_ data: Data, passphrase: String) async throws -> Payload {
        guard data.count > 5 + 4 + 16 + 28, data.prefix(5) == magic else { throw Failure.notABackup }
        let json: Data = try await Task.detached(priority: .userInitiated) {
            let header = data.prefix(25)
            let rd = data.subdata(in: 5..<9).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian
            guard rd >= 100_000, rd <= 5_000_000 else { throw Failure.notABackup }
            let salt = data.subdata(in: 9..<25)
            let key = derive(passphrase, salt: salt, rounds: rd)
            do {
                let box = try AES.GCM.SealedBox(combined: data.suffix(from: 25))
                return try AES.GCM.open(box, using: key, authenticating: Data(header))
            } catch { throw Failure.wrongPassphrase }
        }.value
        guard let p = try? JSONDecoder().decode(Payload.self, from: json) else { throw Failure.notABackup }
        if p.version > 1 { throw Failure.tooNew }
        return p
    }

    /// Face ID / Touch ID / passcode before a backup is made (skipped when the iPad has no passcode at all).
    static func authenticate(_ reason: String) async -> Bool {
        let c = LAContext()
        var e: NSError?
        guard c.canEvaluatePolicy(.deviceOwnerAuthentication, error: &e) else { return true }
        return (try? await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    // ---- what goes in, and how it comes back

    @MainActor static func build(st: MusicSettings, logins: Bool, recents: Bool) async -> Payload {
        var p = Payload(made: Date().timeIntervalSince1970, playlists: st.onlinePlaylists, mixed: MixedStore.shared.lists,
                        recent: recents ? st.onlineRecent : nil, sources: st.onlineSources, webSites: OnlinePrefs.webSites, presets: [:],
                        jamendoId: OnlinePrefs.jamendoId,
                        prefs: ["secure": OnlinePrefs.secure, "adBlock": OnlinePrefs.adBlock, "native": OnlinePrefs.webNative,
                                "saveData": OnlinePrefs.saveData, "videoWifi": OnlinePrefs.videoWifiOnly,
                                "autoRadio": OnlinePrefs.autoRadio, "autoSave": OnlinePrefs.autoSave, "autoSaveWifi": OnlinePrefs.autoSaveWifi],
                        webQuality: OnlinePrefs.webQuality, searches: RecentSearches.list, logins: nil,
                        nums: ["crossfade": OnlinePrefs.crossfadeSecs, "autoSaveCount": OnlinePrefs.autoSaveCount])
        for pr in OnlinePrefs.presets { p.presets[pr.id] = OnlinePrefs.enabled(pr.id) }
        if logins {
            var out: [Login] = []
            for s in OnlinePrefs.webSites where WebAccount.signedIn(s) {
                if let d = await WebAccount.exportSaved(s) { out.append(Login(site: s.id, user: WebAccount.user(s), cookies: d)) }
            }
            p.logins = out
        }
        return p
    }

    /// Puts a backup back. Nothing is thrown away: playlists with the same name are joined, songs already there are not doubled.
    @MainActor static func apply(_ p: Payload, st: MusicSettings) async -> String {
        var added = 0
        for (n, l) in p.playlists {
            var cur = st.onlinePlaylists[n] ?? []
            let have = Set(cur.map(\.id))
            let new = l.filter { !have.contains($0.id) }
            added += new.count
            cur += new
            st.onlinePlaylists[n] = cur
        }
        for (n, l) in p.mixed {
            _ = MixedStore.shared.create(n)
            MixedStore.shared.add(n, l)
        }
        if let r = p.recent {
            let have = Set(st.onlineRecent.map(\.id))
            st.onlineRecent = Array((st.onlineRecent + r.filter { !have.contains($0.id) }).prefix(60))
        }
        for u in p.sources where !st.onlineSources.contains(u) { st.onlineSources.append(u) }
        var sites = 0
        for w in p.webSites where SecureStream.allowed(w.home) { OnlinePrefs.addWebSite(w); sites += 1 }
        for (id, on) in p.presets { OnlinePrefs.set(id, on) }
        if !p.jamendoId.isEmpty { OnlinePrefs.jamendoId = p.jamendoId }
        if let v = p.prefs["secure"] { OnlinePrefs.secure = v }
        if let v = p.prefs["adBlock"] { OnlinePrefs.adBlock = v }
        if let v = p.prefs["native"] { OnlinePrefs.webNative = v }
        if let v = p.prefs["saveData"] { OnlinePrefs.saveData = v }
        if let v = p.prefs["videoWifi"] { OnlinePrefs.videoWifiOnly = v }
        if let v = p.prefs["autoRadio"] { OnlinePrefs.autoRadio = v }
        if let v = p.prefs["autoSave"] { OnlinePrefs.autoSave = v }
        if let v = p.prefs["autoSaveWifi"] { OnlinePrefs.autoSaveWifi = v }
        if let v = p.nums?["crossfade"] { OnlinePrefs.crossfadeSecs = v }
        if let v = p.nums?["autoSaveCount"] { OnlinePrefs.autoSaveCount = v }
        OnlinePrefs.webQuality = p.webQuality
        for s in p.searches.reversed() { RecentSearches.add(s) }
        var back = 0
        for l in p.logins ?? [] {
            if let site = OnlinePrefs.webSites.first(where: { $0.id == l.site }) { await WebAccount.importSaved(site, l.cookies, user: l.user); back += 1 }
        }
        var out = "Restored \(p.playlists.count) playlist\(p.playlists.count == 1 ? "" : "s") (\(added) new song\(added == 1 ? "" : "s")), \(p.mixed.count) mixed playlist\(p.mixed.count == 1 ? "" : "s") and \(sites) website\(sites == 1 ? "" : "s")."
        if back > 0 { out += " \(back) login\(back == 1 ? "" : "s") put back: if a site no longer accepts it, tap Log in again." }
        return out
    }
}

// MARK: - backup screens (inside Online sources)

struct BackupCard: View {
    @EnvironmentObject var st: MusicSettings
    @State private var exportOpen = false
    @State private var picking = false
    @State private var picked: Data?
    @State private var pass = ""
    @State private var askPass = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Keep your online playlists, mixed playlists and sources in one protected file, and put them back after a reinstall or on another iPad. The file is locked with a passphrase you choose.")
                .font(.system(size: 12)).foregroundStyle(Color(hex: 0xB4B9C4))
            HStack {
                Button { exportOpen = true } label: { Label("Back up…", systemImage: "square.and.arrow.up") }
                Spacer()
                Button { picking = true } label: { Label("Restore…", systemImage: "square.and.arrow.down") }.disabled(busy)
            }
            .foregroundStyle(st.accentColor)
            if busy { HStack(spacing: 6) { ProgressView().controlSize(.mini).tint(.white); Text("Working…").font(.caption) }.foregroundStyle(Color(hex: 0xB4B9C4)) }
            if let message { Text(message).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85)) }
        }
        .sheet(isPresented: $exportOpen) { BackupExportSheet().environmentObject(st) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let d = try? Data(contentsOf: url), d.count < 40_000_000 else { message = "Could not read that file."; return }
            picked = d; pass = ""; askPass = true
        }
        .alert("Passphrase", isPresented: $askPass) {
            SecureField("Passphrase", text: $pass)
            Button("Restore") { restore() }
            Button("Cancel", role: .cancel) { picked = nil; pass = "" }
        } message: { Text("The one you typed when you made this backup.") }
    }

    private func restore() {
        guard let data = picked else { return }
        let p = pass
        pass = ""; picked = nil
        busy = true; message = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let payload = try await BackupKit.decrypt(data, passphrase: p)
                message = await BackupKit.apply(payload, st: st)
            } catch { message = (error as? LocalizedError)?.errorDescription ?? "Could not open the backup." }
        }
    }
}

struct BackupExportSheet: View {
    @EnvironmentObject var st: MusicSettings
    @Environment(\.dismiss) private var dismiss
    @State private var pass = ""
    @State private var pass2 = ""
    @State private var withLogins = false
    @State private var withRecents = true
    @State private var busy = false
    @State private var err: String?
    @State private var file: URL?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Passphrase (8 or more characters)", text: $pass)
                    SecureField("Type it again", text: $pass2)
                } footer: {
                    Text("You type it again to restore. It is not saved anywhere: if you forget it, nobody can open the file.")
                }
                Section {
                    Toggle("Include recently played", isOn: $withRecents)
                    Toggle("Include saved logins", isOn: $withLogins)
                } footer: {
                    Text("Playlists, mixed playlists, your sources and websites, and the settings are always included. Logins are the sessions your websites gave the app (the app never knows your passwords). Off is safer; a site may ask you to log in again after a restore.")
                }
                Section {
                    if let file {
                        ShareLink(item: file) { Label("Save or share the file", systemImage: "square.and.arrow.up") }
                    } else {
                        Button { make() } label: {
                            HStack { Text("Make the backup"); if busy { Spacer(); ProgressView() } }
                        }.disabled(busy)
                    }
                    if let err { Text(err).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("Back up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }

    private func make() {
        guard pass.count >= 8 else { err = "Use at least 8 characters."; return }
        guard pass == pass2 else { err = "The two passphrases are different."; return }
        busy = true; err = nil
        let p = pass
        Task { @MainActor in
            defer { busy = false }
            guard await BackupKit.authenticate("Protect your backup") else { err = "Not confirmed."; return }
            let payload = await BackupKit.build(st: st, logins: withLogins, recents: withRecents)
            do {
                let data = try await BackupKit.encrypt(payload, passphrase: p)
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("PU-music-backup-\(f.string(from: Date())).pubackup")
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                file = url
            } catch { err = "Could not make the backup." }
        }
    }
}
