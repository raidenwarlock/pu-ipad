import SwiftUI

final class FeedItem {
    let title: String, link: String, seenAt: Int64
    var added: Bool
    init(title: String, link: String, seenAt: Int64, added: Bool) { self.title = title; self.link = link; self.seenAt = seenAt; self.added = added }
}

final class Feed: Identifiable {
    let id: String
    var name: String, url: String, filter: String, auto: Bool
    var lastRefresh: Int64 = 0
    var error: String?
    var items: [FeedItem] = []
    init(id: String, name: String, url: String, filter: String, auto: Bool) {
        self.id = id; self.name = name; self.url = url; self.filter = filter; self.auto = auto
    }
}

/// RSS / Atom feeds: refreshed on the engine tick, items can be added by hand or automatically by a keyword / regex filter.
@MainActor
final class TorrentFeeds: ObservableObject {
    static let shared = TorrentFeeds()
    @Published private(set) var feeds: [Feed] = []
    @Published private(set) var refreshing = false
    @Published private(set) var version = 0
    private var loaded = false

    private var file: URL { TorrentStore.dir.appendingPathComponent("feeds.json") }

    func load() {
        if loaded { return }
        loaded = true
        guard let d = try? Data(contentsOf: file), let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return }
        for o in arr {
            guard let id = o["id"] as? String, let name = o["name"] as? String, let url = o["url"] as? String else { continue }
            let f = Feed(id: id, name: name, url: url, filter: o["filter"] as? String ?? "", auto: o["auto"] as? Bool ?? false)
            f.lastRefresh = (o["last"] as? NSNumber)?.int64Value ?? 0
            for x in (o["items"] as? [[String: Any]] ?? []) {
                guard let t = x["t"] as? String, let l = x["l"] as? String else { continue }
                f.items.append(FeedItem(title: t, link: l, seenAt: (x["s"] as? NSNumber)?.int64Value ?? 0, added: x["a"] as? Bool ?? false))
            }
            feeds.append(f)
        }
    }

    func save() {
        let arr: [[String: Any]] = feeds.map { f in
            ["id": f.id, "name": f.name, "url": f.url, "filter": f.filter, "auto": f.auto, "last": f.lastRefresh,
             "items": f.items.map { ["t": $0.title, "l": $0.link, "s": $0.seenAt, "a": $0.added] as [String: Any] }]
        }
        if let d = try? JSONSerialization.data(withJSONObject: arr) { try? d.write(to: file, options: .atomic) }
        version += 1
    }

    @discardableResult
    func add(name: String, url: String, filter: String, auto: Bool) -> Feed {
        load()
        let u = url.trimmingCharacters(in: .whitespaces)
        let f = Feed(id: String(Int(Date().timeIntervalSince1970 * 1000)), name: name.isEmpty ? u : name, url: u,
                     filter: filter.trimmingCharacters(in: .whitespaces), auto: auto)
        feeds.append(f); save()
        return f
    }

    func remove(_ f: Feed) { feeds.removeAll { $0 === f }; save() }

    func refreshAll(done: (() -> Void)? = nil) {
        load()
        if refreshing || feeds.isEmpty { done?(); return }
        refreshing = true
        Task {
            for f in feeds { await refresh(f) }
            refreshing = false
            save()
            done?()
        }
    }

    private func refresh(_ f: Feed) async {
        do {
            let data = try await TorrentEngine.shared.httpGet(f.url, maxBytes: 4_000_000)
            let entries = RSSParser.parse(data)
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            var re: NSRegularExpression?
            if f.auto && !f.filter.isEmpty {
                re = (try? NSRegularExpression(pattern: f.filter, options: .caseInsensitive))
                    ?? (try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: f.filter), options: .caseInsensitive))
            }
            for (title, link) in entries.reversed() {
                if f.items.contains(where: { $0.link == link }) { continue }
                let item = FeedItem(title: title, link: link, seenAt: now, added: false)
                f.items.insert(item, at: 0)
                if let re, re.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil {
                    item.added = true
                    TorrentEngine.shared.addFromUrl(link) { _ in }
                }
            }
            let cutoff = now - Int64(max(1, TPrefs.feedKeepDays)) * 86_400_000
            f.items.removeAll { $0.seenAt < cutoff }
            f.lastRefresh = now
            f.error = nil
        } catch {
            f.error = (error as? URLError)?.localizedDescription ?? "Could not refresh"
        }
    }
}

/// (title, link) pairs. The magnet link wins, then the enclosure, then the plain link.
final class RSSParser: NSObject, XMLParserDelegate {
    private var out: [(String, String)] = []
    private var inItem = false
    private var title = "", link = "", enclosure = "", magnet = ""
    private var text = ""
    private var element = ""

    static func parse(_ data: Data) -> [(String, String)] {
        let p = RSSParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return p.out
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        if name == "item" || name == "entry" { inItem = true; title = ""; link = ""; enclosure = ""; magnet = "" }
        guard inItem else { return }
        element = name; text = ""
        if name == "link", let h = a["href"] { link = h }
        if name == "enclosure", let u = a["url"] { enclosure = u }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if inItem { text += string } }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { if inItem { text += String(decoding: CDATABlock, as: UTF8.self) } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if inItem {
            if name == "title" { title = t }
            else if name == "link", link.isEmpty { link = t }
            else if name.lowercased().hasSuffix("magneturi") { magnet = t }
        }
        if (name == "item" || name == "entry") && inItem {
            inItem = false
            if let best = [magnet, enclosure, link].first(where: { !$0.isEmpty }) { out.append((title.isEmpty ? best : title, best)) }
        }
        text = ""
    }
}
