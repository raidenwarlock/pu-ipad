import Foundation
import UIKit
import AppIntents
import WidgetKit

/// Compiled into both the app and the widget extension.
enum WidgetBridge {
    static let group = "group.com.rwproductions.probablyuseless.ipad"
    static let scheme = "probablyuseless"
    static let port: UInt16 = 49821

    /// The App Group this build was really signed with. Sideloading tools can rename the group, so ask the signing
    /// profile inside the app instead of trusting the name in the code.
    static let resolvedGroup: String = {
        guard let p = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
              let s = String(data: d, encoding: .isoLatin1),
              let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>", range: a.lowerBound..<s.endIndex),
              let pd = String(s[a.lowerBound..<b.upperBound]).data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: pd, format: nil) as? [String: Any],
              let ent = plist["Entitlements"] as? [String: Any],
              let groups = ent["com.apple.security.application-groups"] as? [String], !groups.isEmpty else { return group }
        return groups.contains(group) ? group : groups[0]
    }()

    /// nil when this install has no shared App Group (a free Apple ID may not give one).
    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: resolvedGroup) }
    static var shared: Bool { container != nil }
    /// With a shared group the app and widget read the same values; without one the widget keeps its own copy.
    static var defaults: UserDefaults? { shared ? UserDefaults(suiteName: resolvedGroup) : UserDefaults.standard }
    static var artURL: URL? { container?.appendingPathComponent("widget-art.jpg") }
    private static var localArt: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("widget-art-copy.jpg")
    }

    /// probablyuseless://open/<page> opens a page of the app.
    static func url(_ page: String) -> URL { URL(string: "\(scheme)://open/\(page)")! }

    static func load() -> WidgetSnapshot {
        guard let d = defaults?.data(forKey: shared ? "snapshot" : "snapshot_copy"),
              let s = try? JSONDecoder().decode(WidgetSnapshot.self, from: d) else { return WidgetSnapshot() }
        return s
    }

    static func save(_ s: WidgetSnapshot) {
        guard let d = try? JSONEncoder().encode(s) else { return }
        if shared { defaults?.set(d, forKey: "snapshot") }
        NotificationCenter.default.post(name: .widgetSnapshotSaved, object: d)   // the app's local server serves this copy
    }

    static func loadArt() -> UIImage? {
        let u = shared ? artURL : localArt
        guard let u, let d = try? Data(contentsOf: u) else { return nil }
        return UIImage(data: d)
    }

    /// Without a shared group the widget asks the running app for the latest data over the device's own loopback address.
    static func refresh() async {
        if shared { return }
        func get(_ path: String) async -> Data? {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(path)")!)
            r.timeoutInterval = 1.5
            r.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return d
        }
        guard let snap = await get("snap"), !snap.isEmpty else { return }
        UserDefaults.standard.set(snap, forKey: "snapshot_copy")
        if let art = await get("art"), !art.isEmpty { try? art.write(to: localArt, options: .atomic) }
        else { try? FileManager.default.removeItem(at: localArt) }
    }
}

extension Notification.Name {
    static let widgetSnapshotSaved = Notification.Name("pu.widget.snapshotSaved")
}

/// What the app tells the widgets (iPadOS does not let a widget look inside the app, so the app writes it down).
struct WidgetSnapshot: Codable {
    var time: Double = 0
    // battery / system
    var level = -1
    var charging = false
    var full = false
    var lowPower = false
    var drainPerHour = 0.0
    var timeLeftSec = 0.0
    var netLine = ""
    // music
    var hasSong = false
    var songId: Int64 = 0
    var title = ""
    var artist = ""
    var playing = false
    var position = 0.0
    var duration = 0.0
    var positionAt = 0.0        // when `position` was true (seconds since 1970)
    // video
    var lastVideo = ""
    // torrent
    var torrentTotal = 0
    var torrentActive = 0
    var torrents: [WTorrent] = []
}

/// One torrent as the widget shows it. state: 0 downloading, 1 done / seeding, 2 paused, 3 queued.
struct WTorrent: Codable, Hashable {
    var hash = ""
    var name = ""
    var progress: Float = 0
    var down: Int64 = 0
    var state = 2
}

extension Notification.Name {
    static let widgetMusicCommand = Notification.Name("pu.widget.musicCommand")
    static let widgetTorrentCommand = Notification.Name("pu.widget.torrentCommand")
}

/// Pause or resume one torrent from the widget (runs inside the app, like the music buttons).
struct WidgetTorrentToggleIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Pause or resume torrent"
    @Parameter(title: "Torrent") var hash: String
    init() {}
    init(hash: String) { self.hash = hash }
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .widgetTorrentCommand, object: nil, userInfo: ["hash": hash])
        return .result()
    }
}

/// Scrolls the torrent widget's list (a widget cannot be swiped, so it has up and down buttons).
struct WidgetTorrentPageIntent: AppIntent {
    static var title: LocalizedStringResource = "Scroll torrents"
    @Parameter(title: "Step") var step: Int
    init() {}
    init(step: Int) { self.step = step }
    func perform() async throws -> some IntentResult {
        let d = WidgetBridge.defaults
        let count = WidgetBridge.load().torrents.count
        let cur = d?.integer(forKey: "torrentOffset") ?? 0
        d?.set(max(0, min(cur + step, max(0, count - 1))), forKey: "torrentOffset")
        WidgetCenter.shared.reloadTimelines(ofKind: "PUTorrents")
        return .result()
    }
}

// The music buttons of the widget. AudioPlaybackIntent makes iPadOS run them inside the app, so playback can be controlled
// without opening it.

struct WidgetMusicToggleIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or pause"
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .widgetMusicCommand, object: nil, userInfo: ["cmd": "toggle"])
        return .result()
    }
}

struct WidgetMusicNextIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next song"
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .widgetMusicCommand, object: nil, userInfo: ["cmd": "next"])
        return .result()
    }
}

struct WidgetMusicPrevIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous song"
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .widgetMusicCommand, object: nil, userInfo: ["cmd": "prev"])
        return .result()
    }
}
