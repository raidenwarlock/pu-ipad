import Foundation

/// One torrent. Saved fields are written to state.json; live fields come from the engine every second.
final class TItem: Identifiable {
    let hash: String
    var id: String { hash }
    init(_ hash: String) { self.hash = hash; name = hash }

    // saved
    var name: String
    var customName: String?
    var savePath = ""
    var magnet: String?
    var addedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var finishedAt: Int64 = 0
    var userPaused = false
    var sequential = false
    var firstLast = false
    /// -1 = use the global limit, 0 = off, 1 = share ratio, 2 = minutes
    var seedMode = -1
    var seedValue: Float = 0
    var uploadedBase: Int64 = 0
    var activeMs: Int64 = 0
    var seedMs: Int64 = 0
    var trackersAdded = false
    var hasMeta = false
    var totalSize: Int64 = 0
    var numFiles = 0
    var numPieces = 0
    var pieceLen = 0
    var filePrios: [Int]?
    var prioAt = Date.distantPast
    var extraTrackers: [String] = []

    // live
    var running = false
    var queued = false
    var waiting = false
    var error: String?
    var status = "Queued"
    var progress: Float = 0
    var done: Int64 = 0
    var wanted: Int64 = 0
    var down: Int64 = 0
    var up: Int64 = 0
    var seeds = 0
    var peers = 0
    var uploaded: Int64 = 0
    var eta: Int64 = -1
    var havePieces = 0
    var availability: Float = 0
    var complete = false

    var title: String { (customName?.isEmpty == false ? customName! : name) }
    var finished: Bool { complete || finishedAt > 0 && progress >= 1 }
}

struct FileRow: Identifiable { let index: Int; let path: String; let size: Int64; let done: Int64; let prio: Int; var id: Int { index } }
struct PeerRow: Identifiable { let addr: String; let client: String; let down: Int64; let up: Int64; let progress: Float; var id: String { addr } }
struct TrackerRow: Identifiable { let url: String; let tier: Int; var status = ""; var seeds = 0; var peers = 0; var id: String { url } }
struct PieceMap { let total: Int; let have: [Bool] }
struct SessionInfo {
    var down: Int64 = 0, up: Int64 = 0, torrents = 0, active = 0, queued = 0, finished = 0
    var peers = 0, seeds = 0, uploaded: Int64 = 0, port = 0, running = false
    var block: String?
}

enum TPolicy {
    static func percent(_ done: Int64, _ wanted: Int64) -> Float {
        wanted <= 0 ? 0 : Float(min(1.0, Double(done) / Double(wanted)))
    }
    /// mode 1 = share ratio, 2 = minutes of seeding
    static func seedLimitReached(mode: Int, value: Float, uploaded: Int64, totalSize: Int64, seedMs: Int64) -> Bool {
        switch mode {
        case 1: return totalSize > 0 && Float(Double(uploaded) / Double(totalSize)) >= value
        case 2: return Float(seedMs) / 60000 >= value
        default: return false
        }
    }
}

enum TMagnet {
    /// 40-hex or 32-char base32 btih -> lower-case hex, or nil.
    static func parseHash(_ magnet: String) -> String? {
        guard let r = magnet.range(of: "xt=urn:btih:", options: .caseInsensitive) else { return nil }
        var h = ""
        for ch in magnet[r.upperBound...] { if ch == "&" { break }; h.append(ch) }
        if h.count == 40, h.allSatisfy({ $0.isHexDigit }) { return h.lowercased() }
        if h.count == 32 {
            let alpha = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
            var bits = 0, acc = 0
            var out = [UInt8]()
            for c in h.uppercased() {
                guard let v = alpha.firstIndex(of: c) else { return nil }
                acc = (acc << 5) | v; bits += 5
                if bits >= 8 { bits -= 8; out.append(UInt8((acc >> bits) & 0xFF)) }
            }
            return out.map { String(format: "%02x", $0) }.joined()
        }
        return nil
    }
    static func displayName(_ magnet: String) -> String? {
        guard let c = URLComponents(string: magnet), let dn = c.queryItems?.first(where: { $0.name == "dn" })?.value, !dn.isEmpty
        else { return nil }
        return dn
    }
    static func trackers(_ magnet: String) -> [String] {
        URLComponents(string: magnet)?.queryItems?.filter { $0.name == "tr" }.compactMap { $0.value } ?? []
    }
}
