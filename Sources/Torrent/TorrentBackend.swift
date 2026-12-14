import Foundation
#if canImport(LibTorrent)
import LibTorrent
#endif

/// What the download engine reports about one torrent.
struct LiveStatus {
    enum State { case checking, metadata, downloading, finished, seeding, paused, error }
    var state: State = .paused
    var name = ""
    var hasMeta = false
    var progress: Double = 0
    var done: Int64 = 0
    var wanted: Int64 = 0
    var total: Int64 = 0
    var down: Int64 = 0
    var up: Int64 = 0
    var seeds = 0
    var peers = 0
    var totalUpload: Int64 = 0
    var numPieces = 0
    var pieceLen = 0
    var availability: Float = 0
    var numFiles = 0
    var error: String?
}

/// The download engine behind the Torrent screens. The screens only talk to this protocol.
protocol TorrentBackend: AnyObject {
    var available: Bool { get }
    var unavailableReason: String { get }
    var port: Int { get }
    func start()
    func applySettings()
    func addMagnet(_ uri: String, savePath: String) -> String?
    func addFile(_ data: Data, savePath: String) -> String?
    func remove(_ hash: String, deleteFiles: Bool)
    func setPaused(_ hash: String, _ paused: Bool)
    func status(_ hash: String) -> LiveStatus?
    func files(_ hash: String) -> [FileRow]
    func trackers(_ hash: String) -> [TrackerRow]
    func peers(_ hash: String) -> [PeerRow]
    func pieces(_ hash: String) -> [Bool]?
    func setSequential(_ hash: String, _ on: Bool)
    func setFirstLast(_ hash: String, _ on: Bool)
    func setFilePriorities(_ hash: String, _ prios: [Int])
    func addTrackers(_ hash: String, _ urls: [String])
    func addPeer(_ hash: String, ip: String, port: Int)
    func recheck(_ hash: String)
    func reannounce(_ hash: String)
    func magnet(_ hash: String) -> String?
}

/// Used when the libtorrent framework is not part of the build: the screens work, nothing downloads.
final class NullBackend: TorrentBackend {
    let available = false
    let unavailableReason = "The download engine (libtorrent) is not part of this build yet."
    let port = 0
    func start() {}
    func applySettings() {}
    func addMagnet(_ uri: String, savePath: String) -> String? { nil }
    func addFile(_ data: Data, savePath: String) -> String? { nil }
    func remove(_ hash: String, deleteFiles: Bool) {}
    func setPaused(_ hash: String, _ paused: Bool) {}
    func status(_ hash: String) -> LiveStatus? { nil }
    func files(_ hash: String) -> [FileRow] { [] }
    func trackers(_ hash: String) -> [TrackerRow] { [] }
    func peers(_ hash: String) -> [PeerRow] { [] }
    func pieces(_ hash: String) -> [Bool]? { nil }
    func setSequential(_ hash: String, _ on: Bool) {}
    func setFirstLast(_ hash: String, _ on: Bool) {}
    func setFilePriorities(_ hash: String, _ prios: [Int]) {}
    func addTrackers(_ hash: String, _ urls: [String]) {}
    func addPeer(_ hash: String, ip: String, port: Int) {}
    func recheck(_ hash: String) {}
    func reannounce(_ hash: String) {}
    func magnet(_ hash: String) -> String? { nil }
}

#if canImport(LibTorrent)
/// libtorrent through the XITRIX/LibTorrent-Swift wrapper (built by the GitHub workflow).
final class LibTorrentBackend: TorrentBackend {
    let available = true
    let unavailableReason = ""
    private(set) var port = 0
    private var session: Session?

    private func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    private func handle(_ hash: String) -> TorrentHandle? {
        session?.torrents.first { hex($0.infoHashes.best) == hash || hex($0.infoHashes.v1) == hash }
    }
    private func snap(_ hash: String) -> TorrentHandle.Snapshot? {
        guard let h = handle(hash) else { return nil }
        h.updateSnapshot()
        let s = h.snapshot
        return s.isValid ? s : nil
    }

    private func makeSettings() -> Session.Settings {
        let s = Session.Settings()
        s.maxDownloadSpeed = UInt(max(0, TPrefs.maxDown)) * 1024
        s.maxUploadSpeed = UInt(max(0, TPrefs.maxUp)) * 1024
        // The wrapper turns these straight into C strings. A missing (nil) one crashes libtorrent as soon as the session starts.
        s.agentName = "probably useless"
        s.peerFingerprint = "-PU0001-"
        s.validateHttpsTrackers = true
        s.portBindRetries = 10
        s.maxActiveTorrents = 1000
        s.maxDownloadingTorrents = 1000
        s.maxUploadingTorrents = 1000
        s.isDhtEnabled = TPrefs.dht
        s.isLsdEnabled = TPrefs.lsd
        s.isUtpEnabled = TPrefs.utp
        s.isUpnpEnabled = TPrefs.upnp
        s.isNatEnabled = TPrefs.natpmp
        s.encryptionPolicy = (TPrefs.encIncoming || TPrefs.encOutgoing) ? (TPrefs.encLevel == 0 ? .disabled : .enabled) : .disabled
        port = TPrefs.randomPort ? Int.random(in: 49152...65535) : TPrefs.port
        s.port = port
        s.listenInterfaces = "0.0.0.0:\(port),[::]:\(port)"
        switch TPrefs.proxyType {
        case 1: s.proxyType = .socks4
        case 2: s.proxyType = .socks5
        case 3: s.proxyType = .http
        default: s.proxyType = .none
        }
        if TPrefs.proxyType != 0 {
            s.proxyHostname = TPrefs.proxyHost
            s.proxyHostPort = TPrefs.proxyPort
            s.proxyAuthRequired = !TPrefs.proxyUser.isEmpty
            s.proxyUsername = TPrefs.proxyUser
            s.proxyPassword = TPrefs.proxyPass
            s.proxyPeerConnections = true
        }
        // "Combine connections" (Network tab) spreads peer connections over Wi-Fi, mobile data and Ethernet
        let combined: String = NetCombine.torrentInterfaces()
        s.outgoingInterfaces = combined.isEmpty ? TPrefs.netIface : combined
        return s
    }

    func start() {
        guard session == nil else { return }
        let base = TorrentStore.dir
        let torrents = base.appendingPathComponent("torrents"), resume = base.appendingPathComponent("resume")
        let dl = URL(fileURLWithPath: TPrefs.savePathOrDefault())
        for u in [torrents, resume, dl] { try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        let s = Session(dl, torrentsPath: torrents, fastResumePath: resume, settings: makeSettings(), storages: [:])
        session = s
    }

    func applySettings() { session?.settings = makeSettings() }

    private func prepare(_ savePath: String) {
        try? FileManager.default.createDirectory(atPath: savePath, withIntermediateDirectories: true)
        session?.downloadPath = savePath
    }

    func addMagnet(_ uri: String, savePath: String) -> String? {
        guard let s = session, let url = URL(string: uri) else { return nil }
        prepare(savePath)
        let m = MagnetURI(unsafeWithMagnetURI: url)
        return s.addTorrent(m).map { hex($0.infoHashes.best) }
    }

    func addFile(_ data: Data, savePath: String) -> String? {
        guard let s = session else { return nil }
        let f = TorrentFile(unsafeWithFileWith: data)
        guard f.isValid else { return nil }
        prepare(savePath)
        return s.addTorrent(f).map { hex($0.infoHashes.best) }
    }

    func remove(_ hash: String, deleteFiles: Bool) {
        if let h = handle(hash) { session?.removeTorrent(h, deleteFiles: deleteFiles) }
    }
    func setPaused(_ hash: String, _ paused: Bool) { if let h = handle(hash) { paused ? h.pause() : h.resume() } }

    func status(_ hash: String) -> LiveStatus? {
        guard let s = snap(hash) else { return nil }
        var l = LiveStatus()
        l.name = s.name
        l.hasMeta = s.hasMetadata
        l.progress = s.progressWanted
        l.done = Int64(s.totalWantedDone)
        l.wanted = Int64(s.totalWanted)
        l.total = Int64(s.total)
        l.down = Int64(s.downloadRate)
        l.up = Int64(s.uploadRate)
        l.seeds = Int(s.numberOfSeeds)
        l.peers = Int(s.numberOfPeers)
        l.totalUpload = Int64(s.totalUpload)
        l.numFiles = s.files.count
        l.pieceLen = 0
        l.numPieces = s.pieces?.count ?? 0
        if s.isPaused { l.state = .paused }
        else {
            switch s.state {
            case .checkingFiles, .checkingResumeData: l.state = .checking
            case .downloadingMetadata: l.state = .metadata
            case .downloading: l.state = .downloading
            case .finished: l.state = .finished
            case .seeding: l.state = .seeding
            case .paused: l.state = .paused
            case .storageError: l.state = .error; l.error = "Storage error"
            @unknown default: l.state = .paused
            }
        }
        return l
    }

    func files(_ hash: String) -> [FileRow] {
        guard let s = snap(hash) else { return [] }
        return s.files.map { FileRow(index: Int($0.index), path: $0.path, size: Int64($0.size), done: Int64($0.downloaded), prio: Int($0.priority.rawValue)) }
    }

    func trackers(_ hash: String) -> [TrackerRow] {
        guard let s = snap(hash) else { return [] }
        return s.trackers.map { tr in
            let st: String
            switch tr.state {
            case .notContacted: st = "Not contacted yet"
            case .working: st = "Working"
            case .updating: st = "Contacting..."
            case .notWorking: st = "Not working"
            case .trackerError: st = "Tracker error"
            case .unreachable: st = "Unreachable"
            @unknown default: st = ""
            }
            let msg = (tr.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return TrackerRow(url: tr.trackerUrl, tier: Int(tr.tire), status: msg.isEmpty ? st : "\(st): \(msg)", seeds: Int(tr.seeds), peers: Int(tr.peers))
        }
    }

    func peers(_ hash: String) -> [PeerRow] { [] }   // the wrapper does not expose a peer list

    func pieces(_ hash: String) -> [Bool]? {
        guard let s = snap(hash), let p = s.pieces else { return nil }
        return p.map { $0.boolValue }
    }

    func setSequential(_ hash: String, _ on: Bool) { handle(hash)?.setSequentialDownload(on) }
    func setFirstLast(_ hash: String, _ on: Bool) { handle(hash)?.setFirstLastPriorityDownload(on) }
    func setFilePriorities(_ hash: String, _ prios: [Int]) {
        guard let h = handle(hash) else { return }
        func map(_ p: Int) -> FileEntry.Priority { p == 0 ? .dontDownload : (p >= 7 ? .topPriority : .defaultPriority) }
        // The wrapper reads the current priorities, changes some and applies them, one call at a time, so many calls in a
        // row overwrite each other. Send one batch call per priority group, with a pause between them.
        var groups: [(FileEntry.Priority, [NSNumber])] = []
        for fp in [FileEntry.Priority.dontDownload, .defaultPriority, .topPriority] {
            let idx = prios.enumerated().filter { map($0.element) == fp }.map { NSNumber(value: $0.offset) }
            if !idx.isEmpty { groups.append((fp, idx)) }
        }
        if groups.count == 1 { h.setAllFilesPriority(groups[0].0); return }
        Task.detached {
            for g in groups {
                h.setFilesPriority(g.0, at: g.1)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }
    func addTrackers(_ hash: String, _ urls: [String]) { handle(hash)?.importTrackerList(urls) }
    func addPeer(_ hash: String, ip: String, port: Int) {}   // not exposed by the wrapper
    func recheck(_ hash: String) { handle(hash)?.rehash() }
    func reannounce(_ hash: String) { handle(hash)?.forceReannounce() }
    func magnet(_ hash: String) -> String? { snap(hash)?.magnetLink }
}
#endif
