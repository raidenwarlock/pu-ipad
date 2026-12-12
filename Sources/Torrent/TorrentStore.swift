import Foundation

/// The torrent list on disk (state.json). Written to a temp file and renamed; the previous good copy is kept as
/// state.json.bak; an unreadable file is renamed to *.corrupt-<time>, never overwritten.
enum TorrentStore {
    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("torrent")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func toJSON(_ items: [TItem]) -> Data {
        let arr: [[String: Any]] = items.map { t in
            var o: [String: Any] = [
                "hash": t.hash, "name": t.name, "save": t.savePath, "added": t.addedAt, "fin": t.finishedAt,
                "paused": t.userPaused, "seq": t.sequential, "fl": t.firstLast, "sm": t.seedMode,
                "sv": Double(t.seedValue), "up": t.uploaded, "act": t.activeMs, "seed": t.seedMs,
                "trk": t.trackersAdded, "meta": t.hasMeta, "size": t.totalSize, "nf": t.numFiles,
                "np": t.numPieces, "pl": t.pieceLen, "xtr": t.extraTrackers,
            ]
            if let c = t.customName { o["custom"] = c }
            if let m = t.magnet { o["magnet"] = m }
            if let p = t.filePrios { o["prios"] = p.map(String.init).joined(separator: ",") }
            return o
        }
        return (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8)
    }

    static func parse(_ data: Data) throws -> [TItem] {
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw CocoaError(.coderReadCorrupt) }
        return try arr.map { o in
            guard let h = o["hash"] as? String else { throw CocoaError(.coderReadCorrupt) }
            let t = TItem(h)
            t.name = o["name"] as? String ?? h
            t.customName = o["custom"] as? String
            t.savePath = o["save"] as? String ?? ""
            t.magnet = o["magnet"] as? String
            t.addedAt = (o["added"] as? NSNumber)?.int64Value ?? t.addedAt
            t.finishedAt = (o["fin"] as? NSNumber)?.int64Value ?? 0
            t.userPaused = o["paused"] as? Bool ?? false
            t.sequential = o["seq"] as? Bool ?? false
            t.firstLast = o["fl"] as? Bool ?? false
            t.seedMode = o["sm"] as? Int ?? -1
            t.seedValue = Float((o["sv"] as? Double) ?? 0)
            t.uploadedBase = (o["up"] as? NSNumber)?.int64Value ?? 0
            t.uploaded = t.uploadedBase
            t.activeMs = (o["act"] as? NSNumber)?.int64Value ?? 0
            t.seedMs = (o["seed"] as? NSNumber)?.int64Value ?? 0
            t.trackersAdded = o["trk"] as? Bool ?? false
            t.hasMeta = o["meta"] as? Bool ?? false
            t.totalSize = (o["size"] as? NSNumber)?.int64Value ?? 0
            t.numFiles = o["nf"] as? Int ?? 0
            t.numPieces = o["np"] as? Int ?? 0
            t.pieceLen = o["pl"] as? Int ?? 0
            if let p = o["prios"] as? String {
                let parts = p.split(separator: ",").compactMap { Int($0) }
                if !parts.isEmpty { t.filePrios = parts }
            }
            t.extraTrackers = o["xtr"] as? [String] ?? []
            if t.hasMeta, t.totalSize > 0 { t.status = t.finishedAt > 0 ? "Finished" : "Paused" }
            return t
        }
    }

    static func write(_ items: [TItem]) {
        let fm = FileManager.default
        let main = dir.appendingPathComponent("state.json"), bak = dir.appendingPathComponent("state.json.bak")
        let tmp = dir.appendingPathComponent("state.json.tmp")
        do {
            try toJSON(items).write(to: tmp)
            if fm.fileExists(atPath: main.path) {
                try? fm.removeItem(at: bak)
                try fm.moveItem(at: main, to: bak)
            }
            try fm.moveItem(at: tmp, to: main)
        } catch { NSLog("TorrentStore: could not save: \(error)") }
    }

    static func read() -> [TItem] {
        let fm = FileManager.default
        for name in ["state.json", "state.json.bak"] {
            let f = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: f.path) else { continue }
            do { return try parse(Data(contentsOf: f)) }
            catch {
                NSLog("TorrentStore: \(name) is unreadable, keeping a copy: \(error)")
                try? fm.moveItem(at: f, to: dir.appendingPathComponent("\(name).corrupt-\(Int(Date().timeIntervalSince1970))"))
            }
        }
        return []
    }
}
