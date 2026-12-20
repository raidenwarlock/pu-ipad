import SwiftUI
import AVKit
import UIKit

// MARK: - saved streams and channel lists

struct NetStream: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var url: String
    var isPlaylist: Bool          // an M3U channel list with many channels
    var count: Int                // channels (playlists only)
    var added: Double
}

struct NetChannel: Codable, Identifiable, Hashable {
    var id: Int
    var name: String
    var url: String
    var group: String
    var logo: String
}

enum NetStore {
    private static let key = "video_net_streams"

    static func load() -> [NetStream] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let l = try? JSONDecoder().decode([NetStream].self, from: d) else { return [] }
        return l
    }

    static func save(_ l: [NetStream]) {
        if let d = try? JSONEncoder().encode(l) { UserDefaults.standard.set(d, forKey: key) }
    }

    private static var dir: URL {
        let base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d: URL = base.appendingPathComponent("NetStreams", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func channels(_ id: String) -> [NetChannel] {
        let f: URL = dir.appendingPathComponent(id + ".json")
        guard let d = try? Data(contentsOf: f), let l = try? JSONDecoder().decode([NetChannel].self, from: d) else { return [] }
        return l
    }

    static func saveChannels(_ id: String, _ c: [NetChannel]) {
        let f: URL = dir.appendingPathComponent(id + ".json")
        if let d = try? JSONEncoder().encode(c) { try? d.write(to: f, options: .atomic) }
    }

    static func removeChannels(_ id: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(id + ".json"))
    }

    /// "example.com/live.m3u8" → https://example.com/live.m3u8; anything but http(s) is refused.
    static func normalize(_ raw: String) -> URL? {
        var t: String = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if !t.contains("://") { t = "https://" + t }
        guard let u = URL(string: t), let s = u.scheme?.lowercased(), s == "http" || s == "https",
              let h = u.host, !h.isEmpty else { return nil }
        return u
    }

    static func playItem(url: String, title: String) -> PlayItem? {
        guard let u = URL(string: url) else { return nil }
        let key: String = "net:" + String(Fnv.hash(url), radix: 16)
        return PlayItem(url: u, title: title, key: key, bookmark: nil, scoped: false)
    }
}

// MARK: - protection: secure streaming and ad filter (same idea as the Music page)

enum NetGuard {
    private static func flag(_ k: String) -> Bool { UserDefaults.standard.object(forKey: k) as? Bool ?? true }
    /// https only, no logins inside links, no addresses that point at this iPad
    static var secure: Bool { flag("video_net_secure") }
    /// with secure streaming on: still allow addresses on your own network (a NAS)
    static var allowLocal: Bool { flag("video_net_local") }
    /// hide channels and links that look like ads
    static var adFilter: Bool { flag("video_net_adfilter") }

    private static func loopback(_ host: String) -> Bool {
        let h: String = host.lowercased()
        return h == "localhost" || h.hasSuffix(".localhost") || h == "::1" || h == "[::1]" || h.hasPrefix("127.") || h == "0.0.0.0"
    }

    /// nil when the link may be used, otherwise the reason it can't.
    static func check(_ u: URL) -> String? {
        guard let s = u.scheme?.lowercased(), s == "http" || s == "https", let host = u.host, !host.isEmpty else {
            return "Only http and https links are supported."
        }
        guard secure else { return nil }
        if u.user != nil || u.password != nil { return "Secure streaming blocks links with a user name or password inside." }
        if SecureStream.privateHost(host) {
            if loopback(host) { return "Secure streaming blocks addresses that point at this iPad." }
            if !allowLocal { return "Secure streaming blocks addresses on your own network. Turn on “Allow my home network” for a NAS." }
            return nil                                  // a device on your own network may use plain http
        }
        if s != "https" { return "Secure streaming only plays https links. Turn it off to allow plain http." }
        return nil
    }

    static func check(_ s: String) -> String? {
        guard let u = URL(string: s) else { return "That link can't be read." }
        return check(u)
    }
}

enum NetAds {
    private static let domains: [String] = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adnxs.com", "adsrvr.org", "pubmatic.com",
        "taboola.com", "outbrain.com", "criteo.com", "criteo.net", "adform.net", "moatads.com", "rubiconproject.com",
        "openx.net", "smartadserver.com", "imasdk.googleapis.com", "advertising.com", "adcolony.com", "applovin.com",
        "unityads.unity3d.com", "mopub.com", "yieldmo.com", "amazon-adsystem.com", "casalemedia.com", "serving-sys.com",
    ]

    static func badHost(_ host: String) -> Bool {
        let h: String = host.lowercased()
        if h.hasPrefix("ads.") || h.hasPrefix("adserver.") || h.hasPrefix("adservice.") || h.hasPrefix("adserv.") { return true }
        return domains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    private static let nameRx: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\\badvert(isement|isements|isers?|ising)?\\b|\\bsponsored\\b|[\\[(]\\s*ads?\\s*[\\])]|\\bads?\\s*(break|only|channel|stream)\\b",
        options: [.caseInsensitive])

    static func isAd(_ c: NetChannel) -> Bool {
        if let h = URL(string: c.url)?.host, badHost(h) { return true }
        let g: String = c.group.lowercased().trimmingCharacters(in: .whitespaces)
        if g == "ads" || g == "ad" || g == "advertisement" || g == "advertisements" || g == "advertising" { return true }
        guard let rx = nameRx else { return false }
        let n: String = c.name
        return rx.firstMatch(in: n, range: NSRange(location: 0, length: (n as NSString).length)) != nil
    }
}

// MARK: - M3U / M3U8

enum M3U {
    /// A channel list (many separate streams) rather than one HLS stream.
    static func isChannelList(_ t: String) -> Bool {
        if t.contains("#EXT-X-STREAM-INF") || t.contains("#EXT-X-TARGETDURATION") || t.contains("#EXT-X-MEDIA-SEQUENCE") || t.contains("#EXT-X-ENDLIST") {
            return false
        }
        return t.contains("#EXTINF") || t.contains("#EXTM3U")
    }

    private static let attrRx: NSRegularExpression? = try? NSRegularExpression(pattern: "([A-Za-z0-9_\\-]+)=\"([^\"]*)\"")

    static func parse(_ text: String, base: URL?) -> (title: String?, channels: [NetChannel]) {
        var out: [NetChannel] = []
        var title: String? = nil
        var name: String? = nil
        var group: String = ""
        var logo: String = ""
        var extGroup: String = ""
        for raw in text.components(separatedBy: .newlines) {
            let line: String = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF") {
                var inQuote = false
                var comma: String.Index? = nil
                for i in line.indices {
                    let c: Character = line[i]
                    if c == "\"" { inQuote.toggle() }
                    else if c == "," && !inQuote { comma = i; break }
                }
                let attrs: String = comma.map { String(line[..<$0]) } ?? line
                let nm: String = comma.map { String(line[line.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? ""
                var g: String = ""
                var lg: String = ""
                var tvgName: String = ""
                if let rx = attrRx {
                    let ns: NSString = attrs as NSString
                    for m in rx.matches(in: attrs, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges == 3 {
                        let k: String = ns.substring(with: m.range(at: 1)).lowercased()
                        let v: String = ns.substring(with: m.range(at: 2))
                        if k == "group-title" { g = v }
                        else if k == "tvg-logo" { lg = v }
                        else if k == "tvg-name" { tvgName = v }
                    }
                }
                name = nm.isEmpty ? (tvgName.isEmpty ? nil : tvgName) : nm
                group = g
                logo = lg
            } else if line.hasPrefix("#EXTGRP:") {
                extGroup = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#PLAYLIST:") {
                title = String(line.dropFirst(10)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#") {
                continue
            } else {
                guard let u = URL(string: line, relativeTo: base)?.absoluteURL, let s = u.scheme?.lowercased(), s == "http" || s == "https" else {
                    name = nil; group = ""; logo = ""
                    continue
                }
                let fallback: String = u.deletingPathExtension().lastPathComponent
                let nm: String = name ?? (fallback.isEmpty ? (u.host ?? "Channel") : fallback)
                out.append(NetChannel(id: out.count, name: nm, url: u.absoluteString, group: group.isEmpty ? extGroup : group, logo: logo))
                name = nil; group = ""; logo = ""
            }
        }
        return (title, out)
    }
}

enum NetFetchError: Error {
    case http(Int)
    case tooBig
    case blocked(String)
    var message: String {
        switch self {
        case .http(let c): return "The server answered \(c)."
        case .tooBig: return "That list is too big."
        case .blocked(let why): return why
        }
    }
}

enum NetFetch {
    /// A redirect to an address the protection refuses is not followed.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let u = request.url, NetGuard.check(u) == nil { completionHandler(request) } else { completionHandler(nil) }
        }
    }

    /// No cookies, no cache, TLS 1.2 or newer.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        c.timeoutIntervalForRequest = 25
        return URLSession(configuration: c, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    static func text(_ url: URL) async throws -> String {
        if let why = NetGuard.check(url) { throw NetFetchError.blocked(why) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        req.setValue("Mozilla/5.0 (iPad; probably useless)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw NetFetchError.http(h.statusCode) }
        if data.count > 40_000_000 { throw NetFetchError.tooBig }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }
}

// MARK: - the model behind the Network page

@MainActor
final class NetStreamModel: ObservableObject {
    @Published var streams: [NetStream] = NetStore.load()
    @Published var busy = false
    @Published var error: String? = nil

    private func defaultName(_ url: URL, listTitle: String?) -> String {
        if let t = listTitle, !t.isEmpty { return t }
        let last: String = url.deletingPathExtension().lastPathComponent
        if !last.isEmpty && last != "/" && last.count > 2 { return last }
        return url.host ?? "Stream"
    }

    /// Saves a stream or a channel list (an .m3u / .m3u8 that lists many channels). Returns it, or nil with `error` set.
    func add(_ raw: String, name: String) async -> NetStream? {
        error = nil
        guard let url = NetStore.normalize(raw) else {
            error = "That isn't a web address. Use an http:// or https:// link."
            return nil
        }
        if let why = NetGuard.check(url) { error = why; return nil }
        if NetGuard.adFilter, NetAds.badHost(url.host ?? "") {
            error = "That link points at an ad server, so it was blocked."
            return nil
        }
        if let ex = streams.first(where: { $0.url == url.absoluteString }) { return ex }
        busy = true
        defer { busy = false }
        let ext: String = url.pathExtension.lowercased()
        var chans: [NetChannel] = []
        var listTitle: String? = nil
        if ext == "m3u" || ext == "m3u8" {
            do {
                let t: String = try await NetFetch.text(url)
                if M3U.isChannelList(t) {
                    let p = M3U.parse(t, base: url)
                    chans = p.channels
                    listTitle = p.title
                    if chans.isEmpty && ext == "m3u" {
                        error = "No channels were found in that list."
                        return nil
                    }
                }
            } catch {
                // an .m3u8 that can't be read here may still play; a plain .m3u list has to be readable
                if ext == "m3u" {
                    if let e = error as? NetFetchError { self.error = e.message } else { self.error = "Couldn't load that list. Check the link and your connection." }
                    return nil
                }
            }
        }
        let isList: Bool = !chans.isEmpty
        let trimmed: String = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = NetStream(id: UUID().uuidString, name: trimmed.isEmpty ? defaultName(url, listTitle: listTitle) : trimmed,
                          url: url.absoluteString, isPlaylist: isList, count: chans.count, added: Date().timeIntervalSince1970)
        if isList { NetStore.saveChannels(s.id, chans) }
        streams.insert(s, at: 0)
        NetStore.save(streams)
        return s
    }

    func remove(_ s: NetStream) {
        streams.removeAll { $0.id == s.id }
        NetStore.removeChannels(s.id)
        NetStore.save(streams)
    }

    func rename(_ s: NetStream, to n: String) {
        let t: String = n.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let i = streams.firstIndex(where: { $0.id == s.id }) else { return }
        streams[i].name = t
        NetStore.save(streams)
    }

    /// Loads a channel list again from its link.
    func refresh(_ s: NetStream) async -> String {
        guard s.isPlaylist, let url = URL(string: s.url) else { return "Nothing to refresh." }
        if let why = NetGuard.check(url) { return why }
        busy = true
        defer { busy = false }
        do {
            let t: String = try await NetFetch.text(url)
            let p = M3U.parse(t, base: url)
            if p.channels.isEmpty { return "No channels were found. The saved list was kept." }
            NetStore.saveChannels(s.id, p.channels)
            if let i = streams.firstIndex(where: { $0.id == s.id }) {
                streams[i].count = p.channels.count
                NetStore.save(streams)
            }
            return "Refreshed: " + plural(p.channels.count, "channel")
        } catch {
            if let e = error as? NetFetchError { return e.message }
            return "Couldn't reach the list. The saved copy was kept."
        }
    }
}

// MARK: - the Network page (on the Videos home screen)

struct NetworkPage: View {
    @Binding var open: NetStream?
    let onPlay: ([PlayItem], Int) -> Void
    let toast: (String) -> Void
    @StateObject private var m = NetStreamModel()
    @State private var urlText = ""
    @State private var nameText = ""
    @State private var renaming: NetStream? = nil
    @State private var renameText = ""
    @AppStorage("video_net_secure") private var secure = true
    @AppStorage("video_net_local") private var allowLocal = true
    @AppStorage("video_net_adfilter") private var adFilter = true

    var body: some View {
        if let s = open {
            NetChannelList(stream: s, m: m, onPlay: onPlay, toast: toast)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    addCard
                    Text("Secure streaming and the ad filter are in Settings (the gear at the top).")
                        .font(VP.mono(11)).foregroundStyle(VP.pageSub.opacity(0.85)).padding(.horizontal, 24).padding(.top, 12)
                    if m.streams.isEmpty {
                        Text("Nothing saved yet. Paste a stream link (HLS .m3u8, MP4 …) or an M3U playlist above. Saved streams stay in this list.")
                            .font(VP.mono(13)).foregroundStyle(VP.pageSub).padding(24)
                    }
                    ForEach(m.streams) { s in row(s) }
                    Text("Plays http(s) links: HLS (.m3u8), MP4 / MOV / M4V and M3U channel lists. Shares on a NAS work when the NAS gives out an http link, or when you mount it in the Files app and add the folder with “Add”.")
                        .font(VP.mono(11)).foregroundStyle(VP.pageSub.opacity(0.85)).padding(.horizontal, 24).padding(.top, 14)
                }
                .padding(.bottom, 30)
            }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Save") { if let s = renaming { m.rename(s, to: renameText) }; renaming = nil }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
        }
    }

    private var addCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a network stream").font(VP.mono(15, .bold)).foregroundStyle(VP.ink)
            HStack(spacing: 8) {
                TextField("https://…  stream, .m3u8 or .m3u list", text: $urlText)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .font(VP.mono(14)).foregroundStyle(VP.ink)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .sketchBorder(21, 12)
                Button { if let s = UIPasteboard.general.string { urlText = s } } label: {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 16)).foregroundStyle(VP.ink)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            TextField("Name (optional)", text: $nameText)
                .font(VP.mono(14)).foregroundStyle(VP.ink)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .sketchBorder(22, 12)
            HStack(spacing: 10) {
                pill("Save") { Task { await add(play: false) } }
                pill("Play") { Task { await add(play: true) } }
                if m.busy { ProgressView().padding(.leading, 6) }
                Spacer()
            }
            if let e = m.error {
                Text(e).font(VP.mono(12)).foregroundStyle(VP.teal)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var protectionCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Protection").font(VP.mono(15, .bold)).foregroundStyle(VP.ink)
            Toggle(isOn: $secure) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Secure streaming").font(VP.mono(14)).foregroundStyle(VP.ink)
                    Text("Only https links, no logins inside links, nothing pointing at this iPad. Playlists load without cookies or cache.")
                        .font(VP.mono(11)).foregroundStyle(VP.pageSub)
                }
            }
            if secure {
                Toggle(isOn: $allowLocal) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Allow my home network").font(VP.mono(14)).foregroundStyle(VP.ink)
                        Text("Lets a NAS or media server on your Wi-Fi use plain http.").font(VP.mono(11)).foregroundStyle(VP.pageSub)
                    }
                }
            }
            Toggle(isOn: $adFilter) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Hide ads").font(VP.mono(14)).foregroundStyle(VP.ink)
                    Text("Hides channels named like ads and links on ad-network servers. It can't remove ads inside a video.")
                        .font(VP.mono(11)).foregroundStyle(VP.pageSub)
                }
            }
        }
        .tint(VP.ink)
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func pill(_ text: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(VP.mono(14, .bold)).foregroundStyle(VP.ink)
                .padding(.horizontal, 18).padding(.vertical, 8)
                .contentShape(RoundedRectangle(cornerRadius: 18))
                .sketchBorder(Int(Fnv.hash(text)), 18)
        }
        .buttonStyle(.plain)
        .disabled(m.busy)
    }

    private func add(play: Bool) async {
        guard let s = await m.add(urlText, name: nameText) else { return }
        urlText = ""
        nameText = ""
        if s.isPlaylist { open = s; toast("Saved: " + plural(s.count, "channel")) }
        else if play { playStream(s) }
        else { toast("Saved") }
    }

    private func playStream(_ s: NetStream) {
        if let why = NetGuard.check(s.url) { toast(why); return }
        guard let item = NetStore.playItem(url: s.url, title: s.name) else { toast("That link can't be played."); return }
        onPlay([item], 0)
    }

    private func row(_ s: NetStream) -> some View {
        let host: String = URL(string: s.url)?.host ?? s.url
        let sub: String = s.isPlaylist ? plural(s.count, "channel") + " · " + host : host
        return HStack(spacing: 12) {
            Image(systemName: s.isPlaylist ? "list.bullet.rectangle" : "play.tv").font(.system(size: 22)).foregroundStyle(VP.ink)
                .frame(width: 50, height: 50)
                .sketchBorder(Int(Fnv.hash(s.id)) &+ 1, 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.name).font(VP.mono(16)).foregroundStyle(VP.ink).lineLimit(1)
                Text(sub).font(VP.mono(12)).foregroundStyle(VP.pageSub).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                if s.isPlaylist { open = s } else { playStream(s) }
            } label: {
                Image(systemName: s.isPlaylist ? "list.bullet" : "play.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(VP.ink)
                    .frame(width: 46, height: 46)
                    .sketchBorder(Int(Fnv.hash(s.id)) &+ 2, 16)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { if s.isPlaylist { open = s } else { playStream(s) } }
        .contextMenu {
            Button { renameText = s.name; renaming = s } label: { Label("Rename", systemImage: "pencil") }
            Button { UIPasteboard.general.string = s.url; toast("Link copied") } label: { Label("Copy link", systemImage: "doc.on.doc") }
            if s.isPlaylist {
                Button { Task { toast(await m.refresh(s)) } } label: { Label("Refresh list", systemImage: "arrow.clockwise") }
            }
            Button(role: .destructive) { m.remove(s); toast("Removed") } label: { Label("Remove", systemImage: "trash") }
        }
    }
}

// MARK: - a channel list with a search bar

struct NetChannelList: View {
    let stream: NetStream
    @ObservedObject var m: NetStreamModel
    let onPlay: ([PlayItem], Int) -> Void
    let toast: (String) -> Void
    @State private var channels: [NetChannel] = []
    @State private var query = ""
    @State private var group = ""
    @State private var loaded = false

    /// the channels without the ones that look like ads (when the ad filter is on)
    private var visible: [NetChannel] { NetGuard.adFilter ? channels.filter { !NetAds.isAd($0) } : channels }

    private var groups: [String] {
        var count: [String: Int] = [:]
        for c in visible where !c.group.isEmpty { count[c.group, default: 0] += 1 }
        return count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(40).map { $0.key }
    }

    private var filtered: [NetChannel] {
        let words: [String] = query.lowercased().split(separator: " ").map(String.init)
        return visible.filter { c in
            if !group.isEmpty && c.group != group { return false }
            if words.isEmpty { return true }
            let hay: String = (c.name + " " + c.group).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    var body: some View {
        let list: [NetChannel] = filtered
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(VP.pageSub)
                TextField("Search channels", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(VP.mono(14)).foregroundStyle(VP.ink)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(VP.pageSub)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .sketchBorder(31, 14)
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
            if groups.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("All", on: group.isEmpty) { group = "" }
                        ForEach(groups, id: \.self) { g in chip(g, on: group == g) { group = (group == g) ? "" : g } }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 6)
            }
            if !loaded {
                MessageView("Loading…")
            } else if channels.isEmpty {
                MessageView("This list has no channels. Long-press it on the Network page and choose “Refresh list”.")
            } else if list.isEmpty {
                MessageView("No channel matches “\(query)”.")
            } else {
                Text(plural(list.count, "channel") + (list.count == channels.count ? "" : " of \(channels.count)")
                     + (NetGuard.adFilter && visible.count < channels.count ? " · \(channels.count - visible.count) hidden as ads" : ""))
                    .font(VP.mono(11)).foregroundStyle(VP.pageSub).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list) { c in
                            channelRow(c)
                                .onTapGesture { play(c, in: list) }
                        }
                    }
                    .padding(.bottom, 30)
                }
            }
        }
        .onAppear {
            if !loaded {
                channels = NetStore.channels(stream.id)
                loaded = true
            }
        }
    }

    private func chip(_ t: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(VP.mono(12, .bold)).foregroundStyle(on ? VP.paper : VP.ink).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(on ? VP.ink : Color.clear))
                .overlay(Capsule().stroke(VP.ink.opacity(0.6), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func channelRow(_ c: NetChannel) -> some View {
        HStack(spacing: 12) {
            Group {
                if let u = URL(string: c.logo), !c.logo.isEmpty {
                    AsyncImage(url: u) { img in img.resizable().scaledToFit() } placeholder: {
                        Image(systemName: "tv").foregroundStyle(VP.pageSub)
                    }
                } else {
                    Image(systemName: "tv").foregroundStyle(VP.pageSub)
                }
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.name).font(VP.mono(15)).foregroundStyle(VP.ink).lineLimit(1)
                if !c.group.isEmpty { Text(c.group).font(VP.mono(11)).foregroundStyle(VP.pageSub).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: NetGuard.check(c.url) == nil ? "play.fill" : "lock.fill").font(.system(size: 13)).foregroundStyle(VP.pageSub)
        }
        .opacity(NetGuard.check(c.url) == nil ? 1 : 0.45)
        .padding(.horizontal, 18).padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private func play(_ c: NetChannel, in list: [NetChannel]) {
        if let why = NetGuard.check(c.url) { toast(why); return }
        // the whole filtered list (minus blocked links) becomes the queue, so previous / next and the in-player channel list follow it
        let items: [PlayItem] = list.filter { NetGuard.check($0.url) == nil }.compactMap { NetStore.playItem(url: $0.url, title: $0.name) }
        guard let i = items.firstIndex(where: { $0.url.absoluteString == c.url }) else { toast("That link can't be played."); return }
        onPlay(items, i)
    }
}

// MARK: - channel list inside the player

struct ChannelPanel: View {
    @ObservedObject var model: PlayerModel
    let container: CGSize
    @State private var query = ""

    var body: some View {
        let w: CGFloat = min(container.width * 0.92, 520)
        let h: CGFloat = min(container.height * 0.82, 660)
        let rows: [(Int, String)] = model.channelRows(query)
        VStack(spacing: 0) {
            HStack {
                Text("Channels").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Button { model.showChannels = false; model.hudBump += 1 } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 20).padding(.trailing, 6)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Color.white.opacity(0.6))
                TextField("Search channels", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.system(size: 16)).foregroundStyle(.white)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white.opacity(0.6)) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.12)))
            .padding(.horizontal, 16).padding(.bottom, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows, id: \.0) { r in
                            let on: Bool = r.0 == model.currentIndex
                            Button { model.jump(r.0); model.showChannels = false } label: {
                                HStack {
                                    Text(r.1).font(.system(size: 16)).foregroundStyle(on ? VP.accent : Color.white).lineLimit(1)
                                    Spacer()
                                    if on { Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(VP.accent) }
                                }
                                .padding(.horizontal, 20).frame(minHeight: 46)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(r.0)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(model.currentIndex, anchor: .center) }
            }
        }
        .padding(.top, 4)
        .frame(width: w, height: h)
        .background(Color(hex: 0x111114))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
        .contentShape(Rectangle())
        .onTapGesture { }
    }
}

// MARK: - AirPlay

/// The system AirPlay button (sends the picture to an Apple TV or an AirPlay screen).
struct PlayerRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = UIColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)
        v.prioritizesVideoDevices = true
        v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
