import Foundation

// MARK: - Matroska / WebM demuxer
//
// Our own container reader. It memory-maps the file, walks the EBML tree and hands out the compressed
// packets (video, audio, subtitles) with their timestamps. It decodes nothing: the packets go to the
// system's hardware decoders (see MKVEngine / MKVCodecs).

enum MKVError: Error {
    case notMatroska
    case damaged(String)
    case unsupported(String)

    var message: String {
        switch self {
        case .notMatroska: return "This doesn't look like a Matroska (MKV) file."
        case .damaged(let s): return s
        case .unsupported(let s): return s
        }
    }
}

struct MKVTrack {
    var number: Int = 0
    var uid: UInt64 = 0
    var type: Int = 0                    // 1 video, 2 audio, 17 subtitle
    var codecID: String = ""
    var codecPrivate: Data? = nil
    var name: String = ""
    var language: String = "eng"
    var isDefault: Bool = true
    var isForced: Bool = false
    var isEnabled: Bool = true
    var defaultDurationNs: Int64 = 0
    var codecDelayNs: Int64 = 0
    // video
    var pixelW: Int = 0
    var pixelH: Int = 0
    var displayW: Int = 0
    var displayH: Int = 0
    // video colour (Matroska "Colour" element, H.273 numbering); 0 = not stated
    var colorMatrix: Int = 0
    var colorRange: Int = 0              // 1 limited, 2 full
    var colorTransfer: Int = 0
    var colorPrimaries: Int = 0
    var maxCLL: Int = 0
    var maxFALL: Int = 0
    var mastering: [Double]? = nil       // Rx Ry Gx Gy Bx By Wx Wy Lmax Lmin
    // audio
    var sampleRate: Double = 8000
    var outputSampleRate: Double = 0
    var channels: Int = 1
    var bitDepth: Int = 0
    // content encoding
    var headerStrip: Data? = nil
    var unsupportedEncoding: Bool = false
}

struct MKVCue {
    var timeNs: Int64
    var track: Int
    var pos: Int                         // absolute file offset of the cluster
}

struct MKVClusterRef {
    var pos: Int
    var ticks: Int64
    var timeNs: Int64 = 0
}

struct MKVChapter {
    var title: String
    var startNs: Int64
    var endNs: Int64
}

struct MKVPacket {
    var track: Int
    var ptsNs: Int64
    var durationNs: Int64                // 0 = unknown
    var isKey: Bool
    var start: Int                       // payload range in the file
    var end: Int
}

// MARK: - the file

final class MKVFile {
    private let nsData: NSData
    let base: UnsafeRawPointer
    let size: Int

    private(set) var docType: String = "matroska"
    private(set) var segmentStart: Int = 0
    private(set) var segmentEnd: Int = 0
    private(set) var firstClusterPos: Int = -1
    private(set) var timestampScale: Int64 = 1_000_000
    private(set) var durationNs: Int64 = 0
    private(set) var title: String = ""
    private(set) var tracks: [MKVTrack] = []
    private(set) var cues: [MKVCue] = []
    private(set) var clusters: [MKVClusterRef] = []
    private(set) var chapters: [MKVChapter] = []

    private var trackIndex: [Int: Int] = [:]
    private var durationTicks: Double = 0
    private var rawCues: [(ticks: Int64, track: Int, pos: Int)] = []

    static let level1IDs: Set<UInt32> = [0x1F43B675, 0x1C53BB6B, 0x114D9B74, 0x1549A966,
                                         0x1654AE6B, 0x1043A770, 0x1941A469, 0x1254C367]

    init?(url: URL) {
        guard let d = try? NSData(contentsOf: url, options: .alwaysMapped) else { return nil }
        nsData = d
        base = d.bytes
        size = d.length
    }

    func track(number: Int) -> MKVTrack? {
        guard let i = trackIndex[number] else { return nil }
        return tracks[i]
    }

    // MARK: byte readers (all bounds-checked by the callers)

    @inline(__always) func u8(_ p: Int) -> UInt8 {
        return base.load(fromByteOffset: p, as: UInt8.self)
    }

    func readID(_ p: Int) -> (id: UInt32, len: Int)? {
        guard p >= 0, p < size else { return nil }
        let b: UInt8 = u8(p)
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 4 && (b & mask) == 0 { len += 1; mask = mask >> 1 }
        if len > 4 || p + len > size { return nil }
        var v: UInt32 = 0
        for i in 0..<len { v = (v << 8) | UInt32(u8(p + i)) }
        return (v, len)
    }

    /// An EBML variable-length integer (marker bit removed). `allOnes` = the "unknown size" value.
    func readVInt(_ p: Int) -> (value: Int64, len: Int, allOnes: Bool)? {
        guard p >= 0, p < size else { return nil }
        let b: UInt8 = u8(p)
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 8 && (b & mask) == 0 { len += 1; mask = mask >> 1 }
        if len > 8 || p + len > size { return nil }
        let low: UInt8 = mask &- 1
        var v: Int64 = Int64(b & low)
        var ones: Bool = (b & low) == low
        if len > 1 {
            for i in 1..<len {
                let c: UInt8 = u8(p + i)
                v = (v << 8) | Int64(c)
                if c != 0xFF { ones = false }
            }
        }
        return (v, len, ones)
    }

    func readUInt(_ s: Int, _ e: Int) -> UInt64 {
        var v: UInt64 = 0
        var i = s
        let end = min(e, s + 8, size)
        while i < end { v = (v << 8) | UInt64(u8(i)); i += 1 }
        return v
    }

    func readInt(_ s: Int, _ e: Int) -> Int64 {
        let n = min(e - s, 8)
        if n <= 0 { return 0 }
        var v = Int64(bitPattern: readUInt(s, e))
        if n < 8 && (v & (Int64(1) << Int64(8 * n - 1))) != 0 { v -= Int64(1) << Int64(8 * n) }
        return v
    }

    func readFloat(_ s: Int, _ e: Int) -> Double {
        let n = e - s
        if n == 4 { return Double(Float(bitPattern: UInt32(truncatingIfNeeded: readUInt(s, e)))) }
        if n == 8 { return Double(bitPattern: readUInt(s, e)) }
        return 0
    }

    func readString(_ s: Int, _ e: Int) -> String {
        let end = min(e, size)
        var q = s
        while q < end && u8(q) != 0 { q += 1 }
        if q <= s { return "" }
        let buf = UnsafeBufferPointer(start: base.advanced(by: s).assumingMemoryBound(to: UInt8.self), count: q - s)
        return String(decoding: buf, as: UTF8.self)
    }

    func readData(_ s: Int, _ e: Int) -> Data {
        let n = min(e, size) - s
        if n <= 0 { return Data() }
        return Data(bytes: base.advanced(by: s), count: n)
    }

    /// The compressed bytes of a packet (with the track's stripped header put back, if it had one).
    func payload(_ pk: MKVPacket) -> Data {
        let n = pk.end - pk.start
        if n <= 0 { return Data() }
        let body = Data(bytes: base.advanced(by: pk.start), count: n)
        if let i = trackIndex[pk.track], let strip = tracks[i].headerStrip, !strip.isEmpty {
            var d = Data(strip)
            d.append(body)
            return d
        }
        return body
    }

    /// Calls `body(id, dataStart, dataEnd)` for every child element between `start` and `end`.
    func forEachElement(from start: Int, to end: Int, _ body: (UInt32, Int, Int) -> Void) {
        var p = start
        let limit = min(end, size)
        while p < limit {
            guard let idr = readID(p), let szr = readVInt(p + idr.len) else { return }
            let ds = p + idr.len + szr.len
            if ds > limit { return }
            var de = szr.allOnes ? limit : ds + Int(szr.value)
            if de > limit { de = limit }
            body(idr.id, ds, de)
            if de <= p { return }
            p = de
        }
    }

    // MARK: parsing

    func parse() throws {
        guard size > 16, u8(0) == 0x1A, u8(1) == 0x45, u8(2) == 0xDF, u8(3) == 0xA3 else { throw MKVError.notMatroska }
        var p = 0
        var found = false
        while p < size {
            guard let idr = readID(p), let szr = readVInt(p + idr.len) else { break }
            let ds = p + idr.len + szr.len
            if idr.id == 0x18538067 {
                segmentStart = ds
                segmentEnd = szr.allOnes ? size : min(ds + Int(szr.value), size)
                found = true
                break
            }
            if szr.allOnes { break }
            let de = min(ds + Int(szr.value), size)
            if idr.id == 0x1A45DFA3 {
                forEachElement(from: ds, to: de) { id, s, e in
                    if id == 0x4282 { self.docType = self.readString(s, e) }
                }
            }
            if de <= p { break }
            p = de
        }
        guard found else { throw MKVError.damaged("The file has no Matroska segment.") }
        walkSegment()
        finish()
        if tracks.isEmpty { throw MKVError.damaged("The file has no tracks (it may be incomplete).") }
    }

    private func walkSegment() {
        var p = segmentStart
        while p < segmentEnd {
            guard let idr = readID(p), let szr = readVInt(p + idr.len) else { break }
            let ds = p + idr.len + szr.len
            if ds > segmentEnd { break }
            var de = szr.allOnes ? segmentEnd : ds + Int(szr.value)
            let clamped = min(de, segmentEnd)
            switch idr.id {
            case 0x1549A966: parseInfo(ds, clamped)
            case 0x1654AE6B: parseTracks(ds, clamped)
            case 0x1C53BB6B: parseCues(ds, clamped)
            case 0x1043A770: parseChapters(ds, clamped)
            case 0x1F43B675:
                if firstClusterPos < 0 { firstClusterPos = p }
                clusters.append(MKVClusterRef(pos: p, ticks: peekClusterTicks(ds, clamped)))
                if szr.allOnes { de = endOfUnknownCluster(ds) }
            default: break
            }
            if de <= p { break }
            p = de
        }
    }

    private func peekClusterTicks(_ s: Int, _ e: Int) -> Int64 {
        var q = s
        var n = 0
        while q < e && n < 8 {
            guard let idr = readID(q), let szr = readVInt(q + idr.len) else { return 0 }
            let ds = q + idr.len + szr.len
            if idr.id == 0xE7 { return Int64(bitPattern: readUInt(ds, min(ds + Int(szr.value), e))) }
            if szr.allOnes { return 0 }
            q = ds + Int(szr.value)
            n += 1
        }
        return 0
    }

    private func endOfUnknownCluster(_ s: Int) -> Int {
        var q = s
        while q < segmentEnd {
            guard let idr = readID(q), let szr = readVInt(q + idr.len) else { return segmentEnd }
            if MKVFile.level1IDs.contains(idr.id) { return q }
            if szr.allOnes { return segmentEnd }
            q = q + idr.len + szr.len + Int(szr.value)
        }
        return segmentEnd
    }

    private func parseInfo(_ s: Int, _ e: Int) {
        forEachElement(from: s, to: e) { id, ds, de in
            switch id {
            case 0x2AD7B1:
                let v = Int64(bitPattern: self.readUInt(ds, de))
                if v > 0 { self.timestampScale = v }
            case 0x4489: self.durationTicks = self.readFloat(ds, de)
            case 0x7BA9: self.title = self.readString(ds, de)
            default: break
            }
        }
    }

    private func parseTracks(_ s: Int, _ e: Int) {
        forEachElement(from: s, to: e) { id, ds, de in
            if id == 0xAE { self.tracks.append(self.parseTrackEntry(ds, de)) }
        }
    }

    private func parseTrackEntry(_ s: Int, _ e: Int) -> MKVTrack {
        var t = MKVTrack()
        forEachElement(from: s, to: e) { id, ds, de in
            switch id {
            case 0xD7: t.number = Int(self.readUInt(ds, de))
            case 0x73C5: t.uid = self.readUInt(ds, de)
            case 0x83: t.type = Int(self.readUInt(ds, de))
            case 0xB9: t.isEnabled = self.readUInt(ds, de) != 0
            case 0x88: t.isDefault = self.readUInt(ds, de) != 0
            case 0x55AA: t.isForced = self.readUInt(ds, de) != 0
            case 0x23E383: t.defaultDurationNs = Int64(bitPattern: self.readUInt(ds, de))
            case 0x56AA: t.codecDelayNs = Int64(bitPattern: self.readUInt(ds, de))
            case 0x536E: t.name = self.readString(ds, de)
            case 0x22B59C: t.language = self.readString(ds, de)
            case 0x22B59D:
                let l = self.readString(ds, de)
                if !l.isEmpty { t.language = l }
            case 0x86: t.codecID = self.readString(ds, de)
            case 0x63A2: t.codecPrivate = self.readData(ds, de)
            case 0xE0:
                self.forEachElement(from: ds, to: de) { id2, s2, e2 in
                    switch id2 {
                    case 0xB0: t.pixelW = Int(self.readUInt(s2, e2))
                    case 0xBA: t.pixelH = Int(self.readUInt(s2, e2))
                    case 0x54B0: t.displayW = Int(self.readUInt(s2, e2))
                    case 0x54BA: t.displayH = Int(self.readUInt(s2, e2))
                    case 0x55B0:
                        var m = [Double](repeating: -1, count: 10)
                        self.forEachElement(from: s2, to: e2) { id3, s3, e3 in
                            switch id3 {
                            case 0x55B1: t.colorMatrix = Int(self.readUInt(s3, e3))
                            case 0x55B9: t.colorRange = Int(self.readUInt(s3, e3))
                            case 0x55BA: t.colorTransfer = Int(self.readUInt(s3, e3))
                            case 0x55BB: t.colorPrimaries = Int(self.readUInt(s3, e3))
                            case 0x55BC: t.maxCLL = Int(self.readUInt(s3, e3))
                            case 0x55BD: t.maxFALL = Int(self.readUInt(s3, e3))
                            case 0x55D0:
                                self.forEachElement(from: s3, to: e3) { id4, s4, e4 in
                                    let idx: Int
                                    switch id4 {
                                    case 0x55D1: idx = 0
                                    case 0x55D2: idx = 1
                                    case 0x55D3: idx = 2
                                    case 0x55D4: idx = 3
                                    case 0x55D5: idx = 4
                                    case 0x55D6: idx = 5
                                    case 0x55D7: idx = 6
                                    case 0x55D8: idx = 7
                                    case 0x55D9: idx = 8
                                    case 0x55DA: idx = 9
                                    default: return
                                    }
                                    m[idx] = self.readFloat(s4, e4)
                                }
                                if !m.contains(where: { $0 < 0 }) { t.mastering = m }
                            default: break
                            }
                        }
                    default: break
                    }
                }
            case 0xE1:
                self.forEachElement(from: ds, to: de) { id2, s2, e2 in
                    switch id2 {
                    case 0xB5: t.sampleRate = self.readFloat(s2, e2)
                    case 0x78B5: t.outputSampleRate = self.readFloat(s2, e2)
                    case 0x9F: t.channels = Int(self.readUInt(s2, e2))
                    case 0x6264: t.bitDepth = Int(self.readUInt(s2, e2))
                    default: break
                    }
                }
            case 0x6D80:
                self.forEachElement(from: ds, to: de) { id2, s2, e2 in
                    if id2 != 0x6240 { return }
                    var kind: UInt64 = 0
                    var algo: UInt64 = 0
                    var settings: Data? = nil
                    self.forEachElement(from: s2, to: e2) { id3, s3, e3 in
                        if id3 == 0x5033 { kind = self.readUInt(s3, e3) }
                        if id3 == 0x5034 {
                            self.forEachElement(from: s3, to: e3) { id4, s4, e4 in
                                if id4 == 0x4254 { algo = self.readUInt(s4, e4) }
                                if id4 == 0x4255 { settings = self.readData(s4, e4) }
                            }
                        }
                    }
                    if kind == 0 && algo == 3 { t.headerStrip = settings }      // header stripping
                    else { t.unsupportedEncoding = true }                       // zlib, encryption, ...
                }
            default: break
            }
        }
        return t
    }

    private func parseCues(_ s: Int, _ e: Int) {
        forEachElement(from: s, to: e) { id, ds, de in
            if id != 0xBB { return }
            var ticks: Int64 = 0
            var positions: [(track: Int, pos: Int)] = []
            self.forEachElement(from: ds, to: de) { id2, s2, e2 in
                if id2 == 0xB3 { ticks = Int64(bitPattern: self.readUInt(s2, e2)) }
                if id2 == 0xB7 {
                    var tr = 0
                    var cp = -1
                    self.forEachElement(from: s2, to: e2) { id3, s3, e3 in
                        if id3 == 0xF7 { tr = Int(self.readUInt(s3, e3)) }
                        if id3 == 0xF1 { cp = Int(self.readUInt(s3, e3)) }
                    }
                    if cp >= 0 { positions.append((tr, cp)) }
                }
            }
            for p in positions { self.rawCues.append((ticks, p.track, p.pos)) }
        }
    }

    private func parseChapters(_ s: Int, _ e: Int) {
        forEachElement(from: s, to: e) { id, ds, de in
            if id != 0x45B9 { return }
            self.forEachElement(from: ds, to: de) { id2, s2, e2 in
                if id2 == 0xB6 { self.parseChapterAtom(s2, e2) }
            }
        }
    }

    private func parseChapterAtom(_ s: Int, _ e: Int) {
        var start: Int64 = 0
        var end: Int64 = 0
        var title = ""
        forEachElement(from: s, to: e) { id, ds, de in
            switch id {
            case 0x91: start = Int64(bitPattern: self.readUInt(ds, de))
            case 0x92: end = Int64(bitPattern: self.readUInt(ds, de))
            case 0x80:
                self.forEachElement(from: ds, to: de) { id2, s2, e2 in
                    if id2 == 0x85 && title.isEmpty { title = self.readString(s2, e2) }
                }
            case 0xB6: self.parseChapterAtom(ds, de)
            default: break
            }
        }
        chapters.append(MKVChapter(title: title, startNs: start, endNs: end))
    }

    private func finish() {
        for i in 0..<clusters.count { clusters[i].timeNs = clusters[i].ticks &* timestampScale }
        cues = rawCues.map { MKVCue(timeNs: $0.ticks &* timestampScale, track: $0.track, pos: segmentStart + $0.pos) }
            .sorted { $0.timeNs < $1.timeNs }
        rawCues = []
        durationNs = Int64(durationTicks * Double(timestampScale))
        if durationNs <= 0, let last = clusters.last { durationNs = last.timeNs + 2_000_000_000 }
        chapters.sort { $0.startNs < $1.startNs }
        for (i, t) in tracks.enumerated() { trackIndex[t.number] = i }
    }

    // MARK: seeking

    /// (time, file offset to start reading at) pairs for jumping around, best first choice = Cues of the video track.
    func seekTable(videoTrack: Int) -> [(timeNs: Int64, pos: Int)] {
        var c = cues.filter { $0.track == videoTrack }
        if c.isEmpty { c = cues }
        if !c.isEmpty {
            var out: [(timeNs: Int64, pos: Int)] = []
            for q in c { out.append((q.timeNs, q.pos)) }
            return out
        }
        // no Cues: use the clusters, starting one earlier so a keyframe is certainly met
        var out: [(timeNs: Int64, pos: Int)] = []
        for (i, cl) in clusters.enumerated() { out.append((cl.timeNs, clusters[max(i - 1, 0)].pos)) }
        return out
    }

    static func position(in table: [(timeNs: Int64, pos: Int)], forNs t: Int64, fallback: Int) -> Int {
        if table.isEmpty { return fallback }
        var lo = 0
        var hi = table.count - 1
        var idx = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if table[mid].timeNs <= t { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return table[idx].pos
    }

    /// Start of a cluster a few clusters before `pos` (used to find subtitle lines that began before a seek point).
    func clusterStart(before pos: Int, back: Int) -> Int? {
        if clusters.isEmpty { return nil }
        var lo = 0
        var hi = clusters.count - 1
        var idx = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if clusters[mid].pos <= pos { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return clusters[max(idx - back, 0)].pos
    }
}

// MARK: - sequential packet reader

final class MKVReader {
    private let f: MKVFile
    private var pos: Int
    private var inCluster = false
    private var clusterEnd = 0
    private var clusterUnknown = false
    private var clusterTicks: Int64 = 0
    private var pending: [MKVPacket] = []
    private var pendingIdx = 0

    init(file: MKVFile) {
        f = file
        pos = max(file.firstClusterPos, 0)
    }

    var position: Int { return pos }

    func seek(toFilePos p: Int) {
        pos = max(p, 0)
        inCluster = false
        clusterUnknown = false
        pending.removeAll(keepingCapacity: true)
        pendingIdx = 0
    }

    func next() -> MKVPacket? {
        while true {
            if pendingIdx < pending.count {
                let p = pending[pendingIdx]
                pendingIdx += 1
                return p
            }
            pending.removeAll(keepingCapacity: true)
            pendingIdx = 0
            if !step() { return nil }
        }
    }

    /// Reads one element. false = end of the data.
    private func step() -> Bool {
        let end = inCluster ? clusterEnd : f.segmentEnd
        if pos >= end {
            if inCluster { inCluster = false; return pos < f.segmentEnd }
            return false
        }
        guard let idr = f.readID(pos), let szr = f.readVInt(pos + idr.len) else { return false }
        let ds = pos + idr.len + szr.len
        if !szr.allOnes && ds + Int(szr.value) > f.size { return false }       // the rest of the file isn't there (yet)
        let de = szr.allOnes ? end : min(ds + Int(szr.value), end)

        if !inCluster {
            if idr.id == 0x1F43B675 {
                inCluster = true
                clusterTicks = 0
                clusterUnknown = szr.allOnes
                clusterEnd = szr.allOnes ? f.segmentEnd : min(de, f.segmentEnd)
                pos = ds
            } else {
                if szr.allOnes { return false }
                pos = de
            }
            return true
        }

        if clusterUnknown && MKVFile.level1IDs.contains(idr.id) {
            inCluster = false                      // the cluster ended; the same element is read again as a top-level one
            return true
        }
        switch idr.id {
        case 0xE7:
            clusterTicks = Int64(bitPattern: f.readUInt(ds, de))
        case 0xA3:
            addBlock(ds, de, group: false, key: false, duration: 0)
        case 0xA0:
            readGroup(ds, de)
        default:
            break
        }
        if de <= pos { return false }
        pos = de
        return true
    }

    private func readGroup(_ s: Int, _ e: Int) {
        var bs = -1
        var be = -1
        var dur: Int64 = 0
        var hasRef = false
        f.forEachElement(from: s, to: e) { id, ds, de in
            switch id {
            case 0xA1: bs = ds; be = de
            case 0x9B: dur = Int64(bitPattern: self.f.readUInt(ds, de))
            case 0xFB: hasRef = true
            default: break
            }
        }
        if bs >= 0 { addBlock(bs, be, group: true, key: !hasRef, duration: dur) }
    }

    private func addBlock(_ s: Int, _ e: Int, group: Bool, key: Bool, duration: Int64) {
        guard let tn = f.readVInt(s) else { return }
        var p = s + tn.len
        if p + 3 > e { return }
        let rel = Int16(bitPattern: (UInt16(f.u8(p)) << 8) | UInt16(f.u8(p + 1)))
        let flags: UInt8 = f.u8(p + 2)
        p += 3
        let number = Int(tn.value)
        guard let tr = f.track(number: number) else { return }
        let scale = f.timestampScale
        let ptsNs: Int64 = (clusterTicks + Int64(rel)) &* scale
        let isKey: Bool = group ? key : (flags & 0x80) != 0
        let blockDur: Int64 = duration > 0 ? duration &* scale : tr.defaultDurationNs
        let lacing = Int((flags >> 1) & 0x03)

        if lacing == 0 {
            if p >= e { return }
            pending.append(MKVPacket(track: number, ptsNs: ptsNs, durationNs: blockDur, isKey: isKey, start: p, end: e))
            return
        }
        if p >= e { return }
        let count = Int(f.u8(p)) + 1
        p += 1
        var sizes: [Int] = []
        if lacing == 1 {                                    // Xiph
            if count > 1 {
                for _ in 0..<(count - 1) {
                    var sz = 0
                    while p < e {
                        let b = Int(f.u8(p))
                        p += 1
                        sz += b
                        if b != 255 { break }
                    }
                    sizes.append(sz)
                }
            }
        } else if lacing == 3 {                             // EBML
            guard let first = f.readVInt(p) else { return }
            p += first.len
            var sz = Int(first.value)
            sizes.append(sz)
            if count > 2 {
                for _ in 0..<(count - 2) {
                    guard let d = f.readVInt(p) else { return }
                    p += d.len
                    let bias: Int64 = (Int64(1) << Int64(7 * d.len - 1)) - 1
                    sz += Int(d.value - bias)
                    sizes.append(sz)
                }
            }
        } else {                                            // fixed size
            let each = (e - p) / count
            for _ in 0..<(count - 1) { sizes.append(each) }
        }
        var used = 0
        for s in sizes { used += s }
        let lastSize = (e - p) - used
        if lastSize < 0 { return }
        sizes.append(lastSize)
        let frameDur: Int64 = tr.defaultDurationNs > 0 ? tr.defaultDurationNs : (blockDur > 0 ? blockDur / Int64(count) : 0)
        var q = p
        for (i, sz) in sizes.enumerated() {
            if sz < 0 || q + sz > e { return }
            pending.append(MKVPacket(track: number, ptsNs: ptsNs + Int64(i) * frameDur, durationNs: frameDur,
                                     isKey: isKey, start: q, end: q + sz))
            q += sz
        }
    }
}
