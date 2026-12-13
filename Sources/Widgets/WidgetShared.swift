import Foundation
import UIKit
import AppIntents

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
}

extension Notification.Name {
    static let widgetMusicCommand = Notification.Name("pu.widget.musicCommand")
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
