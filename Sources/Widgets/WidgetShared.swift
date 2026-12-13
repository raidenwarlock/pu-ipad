import Foundation
import UIKit
import AppIntents
import WidgetKit

/// Compiled into both the app and the widget extension.
enum WidgetBridge {
    static let group = "group.com.rwproductions.probablyuseless.ipad"
    static let scheme = "probablyuseless"

    static var defaults: UserDefaults? { UserDefaults(suiteName: group) }
    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }
    static var artURL: URL? { container?.appendingPathComponent("widget-art.jpg") }

    /// probablyuseless://open/<page> opens a page of the app.
    static func url(_ page: String) -> URL { URL(string: "\(scheme)://open/\(page)")! }

    static func load() -> WidgetSnapshot {
        guard let d = defaults?.data(forKey: "snapshot"), let s = try? JSONDecoder().decode(WidgetSnapshot.self, from: d) else {
            return WidgetSnapshot()
        }
        return s
    }

    static func save(_ s: WidgetSnapshot) {
        if let d = try? JSONEncoder().encode(s) { defaults?.set(d, forKey: "snapshot") }
    }

    static func loadArt() -> UIImage? {
        guard let u = artURL, let d = try? Data(contentsOf: u) else { return nil }
        return UIImage(data: d)
    }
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
