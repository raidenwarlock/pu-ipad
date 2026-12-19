import Foundation

/// The playlists ("mixes") a website shows on its home page, and the songs of any playlist, kept so they do not load again every time.
///
/// - the list of mixes is saved on the iPad and shown at once; it is looked for again only when it is older than 6 hours (or on the refresh button)
/// - the songs of a playlist are kept for 30 minutes in memory, so opening it again is instant
enum MixCache {
    private struct Item: Codable {
        var id: String, title: String, subtitle: String, artwork: String?, base: String, rawId: String
    }
    private struct Box: Codable { var at: Double; var items: [Item] }
    static let maxAge: TimeInterval = 6 * 3600

    private static func key(_ siteId: String) -> String { "music_web_mixes_" + siteId }

    static func load(_ siteId: String) -> (items: [OnlineCollection], fresh: Bool)? {
        guard let d = UserDefaults.standard.data(forKey: key(siteId)), let b = try? JSONDecoder().decode(Box.self, from: d), !b.items.isEmpty else { return nil }
        let list = b.items.map { OnlineCollection(id: $0.id, kind: .playlist, title: $0.title, subtitle: $0.subtitle, artwork: $0.artwork, base: $0.base, rawId: $0.rawId) }
        return (list, Date().timeIntervalSince1970 - b.at < maxAge)
    }

    static func save(_ siteId: String, _ list: [OnlineCollection]) {
        guard !list.isEmpty else { return }               // an empty answer is more likely a bad connection than the truth
        let b = Box(at: Date().timeIntervalSince1970,
                    items: list.map { Item(id: $0.id, title: $0.title, subtitle: $0.subtitle, artwork: $0.artwork, base: $0.base, rawId: $0.rawId) })
        if let d = try? JSONEncoder().encode(b) { UserDefaults.standard.set(d, forKey: key(siteId)) }
    }

    static func clear(_ siteId: String) {
        UserDefaults.standard.removeObject(forKey: key(siteId))
        PlaylistCache.clear()
    }

    /// Makes the next look at the home page happen (the refresh button).
    static func expire(_ siteId: String) {
        guard let d = UserDefaults.standard.data(forKey: key(siteId)), var b = try? JSONDecoder().decode(Box.self, from: d) else { return }
        b.at = 0
        if let n = try? JSONEncoder().encode(b) { UserDefaults.standard.set(n, forKey: key(siteId)) }
        PlaylistCache.clear()
    }
}

enum PlaylistCache {
    private static let lock = NSLock()
    private static var map: [String: (at: Date, songs: [OnlineSong])] = [:]
    private static let maxAge: TimeInterval = 30 * 60

    static func get(_ id: String) -> [OnlineSong]? {
        lock.lock(); defer { lock.unlock() }
        guard let e = map[id], Date().timeIntervalSince(e.at) < maxAge else { return nil }
        return e.songs
    }
    static func put(_ id: String, _ songs: [OnlineSong]) {
        guard !songs.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        map[id] = (Date(), songs)
        if map.count > 40, let oldest = map.min(by: { $0.value.at < $1.value.at })?.key { map[oldest] = nil }
    }
    static func clear() { lock.lock(); map = [:]; lock.unlock() }
}
