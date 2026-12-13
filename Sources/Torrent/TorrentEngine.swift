import SwiftUI
import UIKit
import Network
import UserNotifications
import CryptoKit

// MARK: - folder access (folders chosen with the Files picker need their permission kept)

enum FolderAccess {
    private static let key = "t_bookmarks"
    @discardableResult static func remember(_ url: URL) -> String {
        _ = url.startAccessingSecurityScopedResource()
        if let bm = try? url.bookmarkData() {
            var d = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
            d[url.path] = bm
            UserDefaults.standard.set(d, forKey: key)
        }
        return url.path
    }
    static func restoreAll() {
        let d = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        for (_, bm) in d {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: bm, bookmarkDataIsStale: &stale) { _ = u.startAccessingSecurityScopedResource() }
        }
    }
}

// MARK: - a tiny bencode reader, only to learn the hash and size of a .torrent file

struct TorrentMeta { let hash: String; let name: String; let totalSize: Int64; let numFiles: Int; let pieceLen: Int; let numPieces: Int }

enum Bencode {
    indirect enum V { case int(Int64), bytes([UInt8]), list([V]), dict([String: V]) }

    private struct P {
        let b: [UInt8]
        var i = 0
        var infoRange: Range<Int>?
        init(_ d: Data) { b = [UInt8](d) }
        mutating func value(top: Bool = false) -> V? {
            guard i < b.count else { return nil }
            switch b[i] {
            case UInt8(ascii: "i"):
                i += 1; var s = ""
                while i < b.count, b[i] != UInt8(ascii: "e") { s.append(Character(UnicodeScalar(b[i]))); i += 1 }
                i += 1
                return Int64(s).map { .int($0) }
            case UInt8(ascii: "l"):
                i += 1; var out = [V]()
                while i < b.count, b[i] != UInt8(ascii: "e") { guard let v = value() else { return nil }; out.append(v) }
                i += 1; return .list(out)
            case UInt8(ascii: "d"):
                i += 1; var out = [String: V]()
                while i < b.count, b[i] != UInt8(ascii: "e") {
                    guard case .bytes(let kb)? = value() else { return nil }
                    let key = String(decoding: kb, as: UTF8.self)
                    let start = i
                    guard let v = value() else { return nil }
                    if top, key == "info" { infoRange = start..<i }
                    out[key] = v
                }
                i += 1; return .dict(out)
            default:
                var n = 0
                while i < b.count, b[i] >= 48, b[i] <= 57 { n = n * 10 + Int(b[i] - 48); i += 1 }
                guard i < b.count, b[i] == UInt8(ascii: ":"), i + 1 + n <= b.count else { return nil }
                i += 1
                let r = Array(b[i..<(i + n)]); i += n
                return .bytes(r)
            }
        }
    }

    static func meta(_ data: Data) -> TorrentMeta? {
        var p = P(data)
        guard case .dict(let top)? = p.value(top: true), let r = p.infoRange, case .dict(let info)? = top["info"] else { return nil }
        let hash = Insecure.SHA1.hash(data: data.subdata(in: r)).map { String(format: "%02x", $0) }.joined()
        var name = hash
        if case .bytes(let n)? = info["name"] { name = String(decoding: n, as: UTF8.self) }
        var size: Int64 = 0, files = 1
        if case .int(let l)? = info["length"] { size = l }
        else if case .list(let fl)? = info["files"] {
            files = fl.count
            for f in fl { if case .dict(let fd) = f, case .int(let l)? = fd["length"] { size += l } }
        }
        var pl = 0, np = 0
        if case .int(let x)? = info["piece length"] { pl = Int(x) }
        if case .bytes(let pcs)? = info["pieces"] { np = pcs.count / 20 }
        return TorrentMeta(hash: hash, name: name, totalSize: size, numFiles: files, pieceLen: pl, numPieces: np)
    }
}

// MARK: - the engine

/// Everything the Torrent screens use: the list, queue rules, settings policy, scheduling and the download backend.
@MainActor
final class TorrentEngine: ObservableObject {
    static let shared = TorrentEngine()

    /// Bumped every second so the screens redraw.
    @Published private(set) var tick = 0
    /// A magnet link or .torrent file opened from outside; the Torrent window takes it when it appears.
    var pendingURL: URL?
    private(set) var items: [TItem] = []
    let backend: TorrentBackend
    private(set) var running = false
    private(set) var block: String?
    private(set) var exitStamp = 0
    private var scheduledStop = false
    private var timer: Timer?
    private var uiVisible = 0
    private var lastMinute = -1
    private var ticks = 0
    private var lastTick = Date()
    private var lastFeeds = Date.distantPast
    private let monitor = NWPathMonitor()
    private var onWifi = true
    private var onVPN = false
    private var dirty = false

    private init() {
        #if canImport(LibTorrent)
        backend = LibTorrentBackend()
        #else
        backend = NullBackend()
        #endif
        FolderAccess.restoreAll()
        items = TorrentStore.read()
        monitor.pathUpdateHandler = { [weak self] p in
            let wifi = !p.isExpensive && (p.usesInterfaceType(.wifi) || p.usesInterfaceType(.wiredEthernet))
            Task { @MainActor in self?.onWifi = wifi || !p.usesInterfaceType(.cellular) }
        }
        monitor.start(queue: DispatchQueue(label: "torrent.net"))
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    private var dir: URL { TorrentStore.dir }

    // MARK: lifecycle

    func uiOpened() { uiVisible += 1; startEngine(); if TPrefs.keepCpu { UIApplication.shared.isIdleTimerDisabled = true } }
    func uiClosed() {
        if uiVisible > 0 { uiVisible -= 1 }
        if uiVisible == 0 && TPrefs.keepCpu { UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.bool(forKey: "keepAwake") }
    }

    func startEngine() {
        scheduledStop = false
        if running { return }
        running = true
        backend.start()
        applySettings()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        lastTick = Date()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step() }
        }
        step()
    }

    /// Pauses everything, stops the engine and tells the open screens to close.
    func shutdown() {
        for t in items where t.running { backend.setPaused(t.hash, true); t.running = false }
        BackgroundKeeper.shared.stop()
        save()
        running = false
        timer?.invalidate(); timer = nil
        exitStamp += 1
        UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.bool(forKey: "keepAwake")
    }

    func applySettings() { backend.applySettings() }

    private func save() { TorrentStore.write(items); dirty = false }

    // MARK: adding

    private func finishAdd(_ t: TItem) -> String {
        t.sequential = TPrefs.sequential
        t.firstLast = TPrefs.firstLast
        if backend.available {
            if t.sequential { backend.setSequential(t.hash, true) }
            if t.firstLast { backend.setFirstLast(t.hash, true) }
            let tr = TPrefs.defaultTrackers.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !tr.isEmpty { backend.addTrackers(t.hash, tr); t.trackersAdded = true }
            if t.userPaused { backend.setPaused(t.hash, true) }
        } else {
            t.error = backend.unavailableReason
        }
        if TPrefs.addOnTop { items.insert(t, at: 0) } else { items.append(t) }
        save()
        step()
        return backend.available ? "Torrent added" : "Added to the list, but downloading is not available in this build"
    }

    @discardableResult
    func addMagnet(_ uri: String, paused: Bool = false) -> String {
        startEngine()
        let link = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hash = TMagnet.parseHash(link) else { return "That is not a valid magnet link" }
        if items.contains(where: { $0.hash == hash }) { return "That torrent is already in the list" }
        let t = TItem(hash)
        t.magnet = link
        t.name = TMagnet.displayName(link) ?? hash
        t.savePath = TPrefs.savePathOrDefault()
        t.userPaused = paused
        if backend.available, backend.addMagnet(link, savePath: t.savePath) == nil { return "Could not add that link" }
        return finishAdd(t)
    }

    @discardableResult
    func addTorrentBytes(_ data: Data, paused: Bool = false) -> String {
        startEngine()
        guard let m = Bencode.meta(data) else { return "That is not a valid .torrent file" }
        if items.contains(where: { $0.hash == m.hash }) { return "That torrent is already in the list" }
        let t = TItem(m.hash)
        t.name = m.name; t.totalSize = m.totalSize; t.numFiles = m.numFiles; t.pieceLen = m.pieceLen; t.numPieces = m.numPieces
        t.hasMeta = true
        t.savePath = TPrefs.savePathOrDefault()
        t.userPaused = paused
        try? data.write(to: dir.appendingPathComponent("\(m.hash).torrent"))
        if backend.available, backend.addFile(data, savePath: t.savePath) == nil { return "Could not add that file" }
        if TPrefs.copyTorrentFiles { copyTorrent(t, data) }
        return finishAdd(t)
    }

    func addFromUrl(_ url: String, done: @escaping (String) -> Void) {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.lowercased().hasPrefix("magnet:") { done(addMagnet(u)); return }
        guard u.lowercased().hasPrefix("http"), URL(string: u) != nil else { done("That is not a valid link"); return }
        Task {
            do {
                let d = try await httpGet(u, maxBytes: 8_000_000)
                done(addTorrentBytes(d))
            } catch { done("Could not download that link") }
        }
    }

    func httpGet(_ url: String, maxBytes: Int = 8_000_000) async throws -> Data {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var r = URLRequest(url: u, timeoutInterval: 20)
        r.setValue("probably-useless", forHTTPHeaderField: "User-Agent")
        let (d, resp) = try await URLSession.shared.data(for: r)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw URLError(.badServerResponse) }
        if d.count > maxBytes { throw URLError(.dataLengthExceedsMaximum) }
        return d
    }

    private func copyTorrent(_ t: TItem, _ data: Data) {
        let to = TPrefs.copyTorrentTo.isEmpty ? TPrefs.savePathOrDefault() : TPrefs.copyTorrentTo
        try? FileManager.default.createDirectory(atPath: to, withIntermediateDirectories: true)
        let safe = t.name.replacingOccurrences(of: "[\\\\/:*?\"<>|]", with: "_", options: .regularExpression)
        try? data.write(to: URL(fileURLWithPath: to).appendingPathComponent(safe + ".torrent"))
    }

    // MARK: per-torrent actions

    func pause(_ t: TItem) { t.userPaused = true; save(); step() }
    func resume(_ t: TItem) {
        t.userPaused = false; t.error = nil
        if t.complete { t.seedMs = 0 }
        save(); startEngine(); step()
    }
    func pauseAll() { items.forEach { $0.userPaused = true }; save(); step() }
    func resumeAll() { items.forEach { $0.userPaused = false }; save(); startEngine(); step() }

    func remove(_ t: TItem, deleteFiles: Bool) {
        backend.remove(t.hash, deleteFiles: deleteFiles)
        items.removeAll { $0 === t }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(t.hash).torrent"))
        save(); tick += 1
    }
    func recheck(_ t: TItem) { backend.recheck(t.hash) }
    func reannounce(_ t: TItem) { backend.reannounce(t.hash) }
    func rename(_ t: TItem, _ name: String) { t.customName = name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name; save(); tick += 1 }
    func setSequential(_ t: TItem, _ on: Bool) { t.sequential = on; backend.setSequential(t.hash, on); save() }
    func setFirstLast(_ t: TItem, _ on: Bool) { t.firstLast = on; backend.setFirstLast(t.hash, on); save() }
    func setSeedLimit(_ t: TItem, mode: Int, value: Float) { t.seedMode = mode; t.seedValue = value; save() }

    func setSavePath(_ t: TItem, _ path: String) {
        guard path != t.savePath else { return }
        let old = t.savePath
        t.savePath = path
        guard backend.available else { save(); return }
        // The engine cannot move a running torrent, so: remove it, move the files, add it again.
        backend.remove(t.hash, deleteFiles: false)
        let fm = FileManager.default
        try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        let from = URL(fileURLWithPath: old).appendingPathComponent(t.name)
        let to = URL(fileURLWithPath: path).appendingPathComponent(t.name)
        if fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) { try? fm.moveItem(at: from, to: to) }
        readd(t)
        save()
    }

    private func readd(_ t: TItem) {
        let f = dir.appendingPathComponent("\(t.hash).torrent")
        if let d = try? Data(contentsOf: f) { _ = backend.addFile(d, savePath: t.savePath) }
        else if let m = t.magnet { _ = backend.addMagnet(m, savePath: t.savePath) }
        if t.sequential { backend.setSequential(t.hash, true) }
        if t.firstLast { backend.setFirstLast(t.hash, true) }
        if let p = t.filePrios { backend.setFilePriorities(t.hash, p) }
        if t.userPaused { backend.setPaused(t.hash, true) }
        t.running = false
    }

    func applyFilePriorities(_ t: TItem, _ prios: [Int]) { t.filePrios = prios; t.prioAt = Date(); backend.setFilePriorities(t.hash, prios); save() }
    func addTrackers(_ t: TItem, _ urls: [String]) {
        let clean = urls.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !t.extraTrackers.contains($0) }
        guard !clean.isEmpty else { return }
        t.extraTrackers += clean; backend.addTrackers(t.hash, clean); save()
    }
    func addPeer(_ t: TItem, ip: String, port: Int) { backend.addPeer(t.hash, ip: ip, port: port) }

    func magnetFor(_ t: TItem) -> String {
        if let m = backend.magnet(t.hash), !m.isEmpty { return m }
        if let m = t.magnet { return m }
        return "magnet:?xt=urn:btih:\(t.hash)&dn=" + (t.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t.name)
    }

    func move(_ t: TItem, to newIndex: Int) {
        guard let i = items.firstIndex(where: { $0 === t }) else { return }
        let to = max(0, min(newIndex, items.count - 1))
        guard to != i else { return }
        items.remove(at: i); items.insert(t, at: to)
        save(); tick += 1
    }

    func sessionInfo() -> SessionInfo {
        var s = SessionInfo()
        s.torrents = items.count
        for t in items {
            s.down += t.down; s.up += t.up; s.peers += t.peers; s.seeds += t.seeds; s.uploaded += t.uploaded
            if t.running { s.active += 1 }
            if t.queued { s.queued += 1 }
            if t.finished { s.finished += 1 }
        }
        s.port = backend.port; s.running = running; s.block = block
        return s
    }

    // MARK: details (asked for by the detail screen)

    func files(_ t: TItem) -> [FileRow] {
        let l = backend.files(t.hash)
        if l.isEmpty, let p = t.filePrios, t.numFiles == p.count { return [] }
        // show what was applied until the engine reports it (the change lands a moment later)
        if let p = t.filePrios, p.count == l.count, Date().timeIntervalSince(t.prioAt) < 8 {
            return l.map { FileRow(index: $0.index, path: $0.path, size: $0.size, done: $0.done, prio: $0.index < p.count ? p[$0.index] : $0.prio) }
        }
        return l
    }
    func trackers(_ t: TItem) -> [TrackerRow] {
        var l = backend.trackers(t.hash)
        for u in t.extraTrackers where !l.contains(where: { $0.url == u }) { l.append(TrackerRow(url: u, tier: 0)) }
        return l
    }
    func peers(_ t: TItem) -> [PeerRow] { backend.peers(t.hash) }
    func pieceMap(_ t: TItem) -> PieceMap? {
        if let p = backend.pieces(t.hash), !p.isEmpty { return PieceMap(total: p.count, have: p) }
        if t.complete, t.numPieces > 0 { return PieceMap(total: t.numPieces, have: Array(repeating: true, count: t.numPieces)) }
        return nil
    }

    // MARK: the one-second tick

    private func batteryBlock() -> String? {
        let d = UIDevice.current
        let charging = d.batteryState == .charging || d.batteryState == .full
        if TPrefs.chargingOnly && !charging { return "not charging" }
        if TPrefs.batteryLimitOn && !charging && d.batteryLevel >= 0 && Int(d.batteryLevel * 100) < TPrefs.batteryLimit {
            return "battery below \(TPrefs.batteryLimit)%"
        }
        return nil
    }

    private func vpnUp() -> Bool {
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0, let first = ifa else { return false }
        defer { freeifaddrs(ifa) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let c = p {
            let n = String(cString: c.pointee.ifa_name)
            if ["utun", "ipsec", "ppp", "tap", "tun"].contains(where: { n.hasPrefix($0) }) && (c.pointee.ifa_flags & UInt32(IFF_UP)) != 0 { return true }
            p = c.pointee.ifa_next
        }
        return false
    }

    private func schedule() {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        guard m != lastMinute else { return }
        lastMinute = m
        if TPrefs.startMin == m {
            scheduledStop = false
            if TPrefs.resumeAllOnStart { items.forEach { $0.userPaused = false } }
            if TPrefs.runOnce { TPrefs.startMin = -1 }
        }
        if TPrefs.stopMin == m {
            scheduledStop = true
            if TPrefs.runOnce { TPrefs.stopMin = -1 }
        }
    }

    private func step() {
        let now = Date()
        let dt = Int64(max(0, min(5, now.timeIntervalSince(lastTick))) * 1000)
        lastTick = now
        ticks += 1
        schedule()

        // why everything is held, if it is
        block = nil
        if scheduledStop { block = "scheduled stop" }
        else if TPrefs.wifiOnly && !onWifi { block = "WiFi only" }
        else if TPrefs.vpnOnly && !vpnUp() { block = "no VPN connection" }
        else if let b = batteryBlock() { block = b }

        var dl = 0, ul = 0, tot = 0
        var allDone = !items.isEmpty
        for t in items {
            sync(t, dt)
            if !t.complete { allDone = false }

            // seeding limits
            if t.complete && !t.userPaused {
                let mode = t.seedMode >= 0 ? t.seedMode : TPrefs.seedMode
                let value: Float = t.seedMode >= 0 ? t.seedValue : (mode == 1 ? TPrefs.seedRatio : Float(TPrefs.seedMinutes))
                if TPolicy.seedLimitReached(mode: mode, value: value, uploaded: t.uploaded, totalSize: t.totalSize, seedMs: t.seedMs) {
                    t.userPaused = true; dirty = true
                }
            }

            // queue rules
            var allow = !t.userPaused && block == nil && t.error == nil
            t.waiting = !t.userPaused && block != nil
            if allow {
                allow = tot < max(1, TPrefs.activeTorrents) && (t.complete ? ul < max(0, TPrefs.activeUploads) : dl < max(1, TPrefs.activeDownloads))
                if allow { tot += 1; if t.complete { ul += 1 } else { dl += 1 } }
                t.queued = !allow
            } else { t.queued = false }
            if backend.available && allow != t.running {
                backend.setPaused(t.hash, !allow)
                t.running = allow
            }
            label(t)
        }
        BackgroundKeeper.shared.update(wanted: TPrefs.bgAudio && items.contains { $0.running })
        if TPrefs.shutdownWhenComplete && allDone && uiVisible == 0 { BackgroundKeeper.shared.stop(); shutdown(); return }
        if !TPrefs.keepRunning && uiVisible == 0 && !items.contains(where: { $0.running }) { shutdown(); return }

        // feeds + watch folder
        if now.timeIntervalSince(lastFeeds) >= Double(max(5, TPrefs.feedRefreshMin)) * 60 {
            lastFeeds = now
            TorrentFeeds.shared.refreshAll()
        }
        if ticks % 5 == 0 { watchFolder() }
        if dirty || ticks % 30 == 0 { save() }
        tick += 1
    }

    private func sync(_ t: TItem, _ dt: Int64) {
        guard let l = backend.status(t.hash) else { return }
        if l.hasMeta {
            if !t.hasMeta { t.hasMeta = true; dirty = true }
            if l.total > 0 { t.totalSize = l.total }
            if l.numFiles > 0 { t.numFiles = l.numFiles }
            if l.numPieces > 0 { t.numPieces = l.numPieces }
            if l.pieceLen > 0 { t.pieceLen = l.pieceLen }
            if !l.name.isEmpty, t.name != l.name { t.name = l.name; dirty = true }
        }
        t.done = l.done; t.wanted = l.wanted
        t.progress = TPolicy.percent(l.done, l.wanted)
        t.down = l.down; t.up = l.up; t.seeds = l.seeds; t.peers = l.peers
        t.uploaded = max(t.uploadedBase, l.totalUpload)
        t.availability = Float(l.seeds)
        t.havePieces = t.numPieces > 0 ? Int(Double(t.numPieces) * Double(t.progress)) : 0
        t.eta = (l.down > 0 && l.wanted > l.done) ? (l.wanted - l.done) / l.down : -1
        t.running = l.state != .paused
        if t.running { t.activeMs += dt }
        let wasComplete = t.complete
        t.complete = t.hasMeta && l.wanted > 0 && l.done >= l.wanted
        if l.state == .seeding || (t.complete && t.running) { t.seedMs += dt }
        if let e = l.error { t.error = e } else if t.error == backend.unavailableReason { /* keep */ } else { t.error = nil }
        if t.complete && !wasComplete {
            if t.finishedAt == 0 { t.finishedAt = Int64(Date().timeIntervalSince1970 * 1000); dirty = true; justFinished(t) }
        } else if !t.complete && t.hasMeta && t.finishedAt != 0 && l.done < l.wanted { t.finishedAt = 0; dirty = true }
        t.status = {
            switch l.state {
            case .checking: return "Checking files"
            case .metadata: return "Downloading metadata"
            case .downloading: return "Downloading"
            case .finished, .seeding: return "Seeding"
            case .error: return "Error"
            case .paused: return t.complete ? "Finished" : "Paused"
            }
        }()
    }

    private func label(_ t: TItem) {
        if let e = t.error { t.status = "Error: \(e)"; return }
        if t.userPaused { t.status = t.complete ? "Finished" : "Paused" }
        else if t.waiting, let b = block { t.status = "Waiting: \(b)" }
        else if t.queued { t.status = "Queued" }
        else if !backend.available { t.status = "Engine not available" }
    }

    private func justFinished(_ t: TItem) {
        if TPrefs.notifyFinish {
            let c = UNMutableNotificationContent()
            c.title = "Download finished"; c.body = t.title
            if TPrefs.notifySound { c.sound = .default }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: t.hash, content: c, trigger: nil))
        }
        if TPrefs.moveAfter, !TPrefs.moveTo.isEmpty, TPrefs.moveTo != t.savePath, backend.available {
            let hash = t.hash
            Task { @MainActor in
                if let t = self.items.first(where: { $0.hash == hash }) { self.setSavePath(t, TPrefs.moveTo) }
            }
        }
    }

    private func watchFolder() {
        guard TPrefs.watchDir, !TPrefs.watchPath.isEmpty else { return }
        let fm = FileManager.default
        let dirURL = URL(fileURLWithPath: TPrefs.watchPath)
        guard let files = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension.lowercased() == "torrent" {
            if let d = try? Data(contentsOf: f), d.count < 8_000_000 {
                let r = addTorrentBytes(d)
                if r.hasPrefix("Torrent added") || r.hasPrefix("Added") || r.contains("already") { try? fm.removeItem(at: f) }
            }
        }
    }
}
