import SwiftUI
import Combine
import WidgetKit

/// Keeps the home-screen widgets up to date: writes what they show into the shared app group and asks WidgetKit to redraw.
@MainActor
final class WidgetSync {
    static let shared = WidgetSync()

    private var bag = Set<AnyCancellable>()
    private weak var battery: BatteryStore?
    private weak var player: MusicPlayer?
    private weak var network: NetworkStore?
    private var started = false
    private var lastKey = ""
    private var artSongId: Int64 = -1
    private var timer: Timer?
    private var videoDirty = true
    private var lastTorrentKey = ""
    private var lastVideo = ""

    func start(battery: BatteryStore, player: MusicPlayer, network: NetworkStore) {
        if started { return }
        started = true
        self.battery = battery
        self.player = player
        self.network = network

        battery.objectWillChange
            .merge(with: player.objectWillChange)
            .merge(with: network.objectWillChange)
            .throttle(for: .seconds(3), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.push() } }   // after the change has landed
            .store(in: &bag)
        NotificationCenter.default.publisher(for: .videoHistoryChanged)
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.videoDirty = true; self?.push() }
            .store(in: &bag)
        TorrentEngine.shared.objectWillChange
            .throttle(for: .seconds(20), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.push() } }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: .widgetTorrentCommand)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] n in self?.toggleTorrent(n.userInfo?["hash"] as? String) }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: .widgetMusicCommand)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] n in self?.handle(n.userInfo?["cmd"] as? String) }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.push(force: true) }
            .store(in: &bag)
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.push() }
        }
        push(force: true)
    }

    private func toggleTorrent(_ hash: String?) {
        guard let h = hash, let t = TorrentEngine.shared.items.first(where: { $0.hash == h }) else { return }
        if t.userPaused { TorrentEngine.shared.resume(t) } else { TorrentEngine.shared.pause(t) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.push(force: true) }
    }

    private func handle(_ cmd: String?) {
        guard let p = player else { return }
        switch cmd {
        case "toggle": p.toggle()
        case "next": p.next()
        case "prev": p.prev()
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.push(force: true) }
    }

    func push(force: Bool = false) {
        var s = WidgetSnapshot()
        s.time = Date().timeIntervalSince1970
        if let b = battery {
            s.level = b.level
            s.charging = b.state == .charging
            s.full = b.state == .full
            s.lowPower = b.lowPower
            s.drainPerHour = b.drainPerHour
            s.timeLeftSec = b.timeLeft ?? 0
        }
        if let n = network {
            var line = n.online ? n.kind : "Offline"
            if let r = SpeedResult.parse(UserDefaults.standard.string(forKey: "speedtest.last")), !r.down.isNaN {
                line += String(format: " \u{2022} last test \u{2193} %.0f \u{2191} %.0f Mbps", r.down, r.up.isNaN ? 0 : r.up)
            }
            s.netLine = line
        }
        if let p = player, let song = p.current {
            s.hasSong = true
            s.songId = song.id
            s.title = song.title
            s.artist = song.artist
            s.playing = p.playing
            s.position = p.clock.position
            s.duration = p.duration > 0 ? p.duration : song.duration
            s.positionAt = Date().timeIntervalSince1970
            if song.id != artSongId { artSongId = song.id; saveArt(song) }
        } else if artSongId != -1 {
            artSongId = -1
            if let u = WidgetBridge.artURL { try? FileManager.default.removeItem(at: u) }
        }
        if videoDirty { videoDirty = false; lastVideo = VideoHistory.load().first?.title ?? "" }
        s.lastVideo = lastVideo
        let items = TorrentEngine.shared.items
        s.torrentTotal = items.count
        s.torrentActive = items.filter { $0.running }.count
        func state(_ t: TItem) -> Int { t.complete ? 1 : (t.userPaused ? 2 : ((t.queued || t.waiting) ? 3 : (t.running ? 0 : 2))) }
        s.torrents = items.map { WTorrent(hash: $0.hash, name: $0.title, progress: $0.progress, down: $0.down, state: state($0)) }
            .sorted { ($0.state == 0 ? 0 : ($0.state == 3 ? 1 : ($0.state == 2 ? 2 : 3))) < ($1.state == 0 ? 0 : ($1.state == 3 ? 1 : ($1.state == 2 ? 2 : 3))) }
            .prefix(40).map { $0 }
        let tkey = s.torrents.map { "\($0.hash.prefix(6))\($0.state)\(Int($0.progress * 50))" }.joined(separator: ",")

        WidgetBridge.save(s)
        let key = "\(s.level)|\(s.charging)|\(s.full)|\(s.lowPower)|\(Int(s.drainPerHour * 10))|\(s.songId)|\(s.playing)|\(s.lastVideo)|\(s.torrentTotal)|\(s.torrentActive)|\(s.netLine)"
        if force || key != lastKey {
            lastKey = key
            lastTorrentKey = tkey
            WidgetCenter.shared.reloadAllTimelines()
        } else if tkey != lastTorrentKey {
            lastTorrentKey = tkey
            WidgetCenter.shared.reloadTimelines(ofKind: "PUTorrents")
        }
    }

    private func saveArt(_ song: Song) {
        Task {
            guard let img = await ArtStore.shared.load(song, px: 320), let url = WidgetBridge.artURL,
                  let d = img.jpegData(compressionQuality: 0.8) else {
                if let u = WidgetBridge.artURL { try? FileManager.default.removeItem(at: u) }
                WidgetCenter.shared.reloadTimelines(ofKind: "PUNowPlaying")
                return
            }
            try? d.write(to: url, options: .atomic)
            WidgetCenter.shared.reloadTimelines(ofKind: "PUNowPlaying")
        }
    }
}
