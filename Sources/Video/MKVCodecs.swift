import Foundation
import AVFoundation
import CoreMedia
import AudioToolbox
import VideoToolbox
import UIKit

// MARK: - codec glue: turns Matroska packets into sample buffers the system decoders understand

struct MKVAudioSetup {
    var desc: CMAudioFormatDescription
    var framesPerPacket: Int          // 0 = varies per packet
    var isPCM: Bool
    var bytesPerFrame: Int
    var sampleRate: Double
}

/// Re-orders decode-order timestamps: Matroska stores only presentation times, but video with B-frames needs decode times.
struct MKVDTSMaker {
    let depth: Int
    let frameNs: Int64
    private var sorted: [Int64] = []
    private var index = 0
    private var firstPts: Int64 = 0
    private var lastDts: Int64 = Int64.min

    init(depth: Int, frameNs: Int64) {
        self.depth = depth
        self.frameNs = max(frameNs, 1)
    }

    mutating func next(pts: Int64) -> Int64 {
        if index == 0 { firstPts = pts }
        var at = sorted.count
        while at > 0 && sorted[at - 1] > pts { at -= 1 }
        sorted.insert(pts, at: at)
        var dts: Int64
        if index < depth {
            dts = firstPts - Int64(2 * depth + 1 - index) * frameNs
        } else {
            dts = sorted.removeFirst()
        }
        index += 1
        if dts <= lastDts { dts = lastDts + 1 }
        lastDts = dts
        return dts
    }
}

enum MKVCodecs {
    // MARK: names

    static func friendlyName(_ codecID: String) -> String {
        if codecID.hasPrefix("A_AAC") { return "AAC" }
        if codecID.hasPrefix("A_DTS") { return "DTS" }
        if codecID.hasPrefix("A_TRUEHD") { return "TrueHD" }
        if codecID.hasPrefix("A_EAC3") { return "E-AC-3" }
        if codecID.hasPrefix("A_AC3") { return "AC-3" }
        if codecID.hasPrefix("A_MPEG/L3") { return "MP3" }
        if codecID.hasPrefix("A_MPEG/L2") { return "MP2" }
        if codecID.hasPrefix("A_PCM") { return "PCM" }
        switch codecID {
        case "A_FLAC": return "FLAC"
        case "A_OPUS": return "Opus"
        case "A_VORBIS": return "Vorbis"
        case "A_ALAC": return "ALAC"
        case "V_MPEG4/ISO/AVC": return "H.264"
        case "V_MPEGH/ISO/HEVC": return "HEVC"
        case "V_AV1": return "AV1"
        case "V_VP9": return "VP9"
        case "V_VP8": return "VP8"
        case "V_MPEG2": return "MPEG-2"
        case "V_MPEG4/ISO/ASP": return "MPEG-4 ASP"
        case "V_MS/VFW/FOURCC": return "legacy video (VFW)"
        default: return codecID
        }
    }

    static func channelLabel(_ n: Int) -> String {
        switch n {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(n)ch"
        }
    }

    static func languageName(_ code: String) -> String {
        let c = code.lowercased()
        if c.isEmpty || c == "und" { return "" }
        let map: [String: String] = ["fre": "fr", "ger": "de", "chi": "zh", "dut": "nl", "gre": "el", "cze": "cs", "rum": "ro",
                                     "slo": "sk", "per": "fa", "ice": "is", "mac": "mk", "may": "ms", "bur": "my", "wel": "cy",
                                     "baq": "eu", "alb": "sq", "arm": "hy", "geo": "ka", "tib": "bo"]
        let id = map[c] ?? c
        if let n = Locale.current.localizedString(forLanguageCode: id), n.lowercased() != id { return n.prefix(1).uppercased() + n.dropFirst() }
        return code.uppercased()
    }

    // MARK: video

    /// Tells the decoder / screen how the colours are meant to look (HDR10, HLG, wide colour...), from the file's Colour info.
    /// Only what the file states is set, so anything already in the video stream itself is left alone.
    private static func addColorInfo(_ t: MKVTrack, into ext: inout [String: Any]) {
        switch t.colorPrimaries {
        case 1: ext[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        case 5: ext[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_EBU_3213
        case 6, 7: ext[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_SMPTE_C
        case 9: ext[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_ITU_R_2020
        case 11: ext[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_DCI_P3
        case 12: ext[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_P3_D65
        default: break
        }
        switch t.colorTransfer {
        case 1, 6, 14, 15: ext[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_ITU_R_709_2
        case 16: ext[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        case 18: ext[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        case 13: ext[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_sRGB
        case 8: ext[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_Linear
        default: break
        }
        switch t.colorMatrix {
        case 1: ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        case 5, 6: ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4
        case 7: ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCMFormatDescriptionYCbCrMatrix_SMPTE_240M_1995
        case 9, 10: ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        default: break
        }
        if t.colorRange == 1 { ext[kCMFormatDescriptionExtension_FullRangeVideo as String] = false }
        if t.colorRange == 2 { ext[kCMFormatDescriptionExtension_FullRangeVideo as String] = true }
        if let m = t.mastering {
            func be16(_ v: Double, _ unit: Double) -> [UInt8] {
                let n: UInt16 = UInt16(max(0, min(65535, (v * unit).rounded())))
                return [UInt8(n >> 8), UInt8(n & 0xFF)]
            }
            func be32(_ v: Double, _ unit: Double) -> [UInt8] {
                let n: UInt32 = UInt32(max(0, min(Double(UInt32.max), (v * unit).rounded())))
                return [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
            }
            var b: [UInt8] = []
            // green, blue, red primaries, then white point (chromaticity in 0.00002 steps)
            b += be16(m[2], 50000) + be16(m[3], 50000)
            b += be16(m[4], 50000) + be16(m[5], 50000)
            b += be16(m[0], 50000) + be16(m[1], 50000)
            b += be16(m[6], 50000) + be16(m[7], 50000)
            // max / min luminance in 0.0001 cd/m2
            b += be32(m[8], 10000) + be32(m[9], 10000)
            ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume as String] = Data(b)
        }
        if t.maxCLL > 0 || t.maxFALL > 0 {
            let a: UInt16 = UInt16(min(max(t.maxCLL, 0), 65535))
            let f: UInt16 = UInt16(min(max(t.maxFALL, 0), 65535))
            ext[kCMFormatDescriptionExtension_ContentLightLevelInfo as String] = Data([UInt8(a >> 8), UInt8(a & 0xFF), UInt8(f >> 8), UInt8(f & 0xFF)])
        }
    }

    static func videoFormat(_ t: MKVTrack) -> (desc: CMVideoFormatDescription?, error: String?) {
        if t.unsupportedEncoding { return (nil, "This video track is compressed or encrypted in a way that isn't supported.") }
        var codec: CMVideoCodecType = 0
        var atom = ""
        switch t.codecID {
        case "V_MPEG4/ISO/AVC": codec = kCMVideoCodecType_H264; atom = "avcC"
        case "V_MPEGH/ISO/HEVC": codec = kCMVideoCodecType_HEVC; atom = "hvcC"
        case "V_AV1": codec = CMVideoCodecType(0x61763031); atom = "av1C"
        default:
            return (nil, "The video format \(friendlyName(t.codecID)) isn't supported yet. H.264, HEVC and AV1 videos play.")
        }
        guard let priv = t.codecPrivate, priv.count > 4 else {
            return (nil, "The video track has no decoder setup data.")
        }
        if codec != CMVideoCodecType(0x61763031) && priv[0] != 1 {
            return (nil, "The video track's decoder setup data isn't in a supported form.")
        }
        var ext: [String: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String: [atom: priv] as [String: Data]
        ]
        if t.displayW > 0 && t.displayH > 0 && t.pixelW > 0 && t.pixelH > 0 {
            var hs = t.displayW * t.pixelH
            var vs = t.displayH * t.pixelW
            var a = hs, b = vs
            while b != 0 { let r = a % b; a = b; b = r }
            if a > 1 { hs /= a; vs /= a }
            if hs != vs {
                ext[kCMFormatDescriptionExtension_PixelAspectRatio as String] = [
                    kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String: hs,
                    kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String: vs
                ] as [String: Int]
            }
        }
        addColorInfo(t, into: &ext)
        var fd: CMVideoFormatDescription? = nil
        let st = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codec,
                                                width: Int32(max(t.pixelW, 16)), height: Int32(max(t.pixelH, 16)),
                                                extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        if st != noErr || fd == nil { return (nil, "The system couldn't set up the \(friendlyName(t.codecID)) decoder.") }
        return (fd, nil)
    }

    static func videoSample(data: Data, desc: CMVideoFormatDescription, ptsNs: Int64, dtsNs: Int64, durNs: Int64, key: Bool) -> CMSampleBuffer? {
        let n = data.count
        if n == 0 { return nil }
        var bb: CMBlockBuffer? = nil
        var st = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: n,
                                                    blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                    offsetToData: 0, dataLength: n,
                                                    flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb)
        guard st == noErr, let block = bb else { return nil }
        st = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n)
        }
        if st != noErr { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: max(durNs, 0), timescale: 1_000_000_000),
                                        presentationTimeStamp: CMTime(value: ptsNs, timescale: 1_000_000_000),
                                        decodeTimeStamp: CMTime(value: dtsNs, timescale: 1_000_000_000))
        var sizeEntry = n
        var sb: CMSampleBuffer? = nil
        st = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc,
                                       sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                       sampleSizeEntryCount: 1, sampleSizeArray: &sizeEntry, sampleBufferOut: &sb)
        guard st == noErr, let out = sb else { return nil }
        if !key, let atts = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return out
    }

    // MARK: audio

    private static let aacRates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    private static func lenBytes(_ n: Int) -> [UInt8] {
        return [0x80 | UInt8((n >> 21) & 0x7F), 0x80 | UInt8((n >> 14) & 0x7F), 0x80 | UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)]
    }

    /// The AAC decoder wants its AudioSpecificConfig wrapped in an MPEG-4 ES descriptor ("esds" contents).
    static func esdsCookie(asc: Data) -> Data {
        let dsi: [UInt8] = [0x05] + lenBytes(asc.count) + [UInt8](asc)
        let dcdBody: [UInt8] = [0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + dsi
        let dcd: [UInt8] = [0x04] + lenBytes(dcdBody.count) + dcdBody
        let sl: [UInt8] = [0x06, 0x80, 0x80, 0x80, 0x01, 0x02]
        let esBody: [UInt8] = [0x00, 0x00, 0x00] + dcd + sl
        return Data([0x03] + lenBytes(esBody.count) + esBody)
    }

    static func audioFormat(_ t: MKVTrack) -> (setup: MKVAudioSetup?, error: String?) {
        if t.unsupportedEncoding { return (nil, "compressed or encrypted audio") }
        var asbd = AudioStreamBasicDescription()
        var cookie: Data? = nil
        var rate: Double = t.outputSampleRate > 0 ? t.outputSampleRate : t.sampleRate
        if rate < 8000 { rate = 48000 }
        let ch = max(t.channels, 1)
        var fpp = 0
        var pcm = false
        var bpf = 0
        let id = t.codecID

        if id.hasPrefix("A_AAC") {
            asbd.mFormatID = kAudioFormatMPEG4AAC
            fpp = (t.outputSampleRate > t.sampleRate + 1) ? 2048 : 1024
            if let p = t.codecPrivate, p.count >= 2 {
                cookie = esdsCookie(asc: p)
            } else {
                var idx = 4
                for (i, r) in aacRates.enumerated() where abs(r - t.sampleRate) < 1 { idx = i }
                let asc: UInt16 = UInt16(2 << 11) | UInt16(idx << 7) | UInt16(min(ch, 15) << 3)
                cookie = esdsCookie(asc: Data([UInt8(asc >> 8), UInt8(asc & 0xFF)]))
            }
        } else if id.hasPrefix("A_EAC3") {
            asbd.mFormatID = kAudioFormatEnhancedAC3
            fpp = 1536
        } else if id.hasPrefix("A_AC3") {
            asbd.mFormatID = kAudioFormatAC3
            fpp = 1536
        } else if id == "A_MPEG/L3" {
            asbd.mFormatID = kAudioFormatMPEGLayer3
            fpp = rate < 32000 ? 576 : 1152
        } else if id == "A_MPEG/L2" {
            asbd.mFormatID = kAudioFormatMPEGLayer2
            fpp = 1152
        } else if id == "A_FLAC" {
            asbd.mFormatID = kAudioFormatFLAC
            fpp = 4096
            if var p = t.codecPrivate, p.count >= 4 {
                if p.count >= 42 { fpp = Int(p[8]) << 8 | Int(p[9]) }      // max block size from STREAMINFO
                if !(p[0] == 0x66 && p[1] == 0x4C && p[2] == 0x61 && p[3] == 0x43) { p = Data([0x66, 0x4C, 0x61, 0x43]) + p }
                cookie = p
            }
        } else if id == "A_ALAC" {
            asbd.mFormatID = kAudioFormatAppleLossless
            fpp = 4096
            cookie = t.codecPrivate
        } else if id == "A_OPUS" {
            asbd.mFormatID = kAudioFormatOpus
            rate = 48000
            fpp = 960
        } else if id == "A_PCM/INT/LIT" && (t.bitDepth == 16 || t.bitDepth == 24 || t.bitDepth == 32) && ch <= 2 {
            asbd.mFormatID = kAudioFormatLinearPCM
            asbd.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
            asbd.mBitsPerChannel = UInt32(t.bitDepth)
            bpf = ch * t.bitDepth / 8
            asbd.mBytesPerFrame = UInt32(bpf)
            asbd.mBytesPerPacket = UInt32(bpf)
            asbd.mFramesPerPacket = 1
            pcm = true
        } else if id == "A_PCM/FLOAT/IEEE" && (t.bitDepth == 32 || t.bitDepth == 64) && ch <= 2 {
            asbd.mFormatID = kAudioFormatLinearPCM
            asbd.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
            asbd.mBitsPerChannel = UInt32(t.bitDepth)
            bpf = ch * t.bitDepth / 8
            asbd.mBytesPerFrame = UInt32(bpf)
            asbd.mBytesPerPacket = UInt32(bpf)
            asbd.mFramesPerPacket = 1
            pcm = true
        } else {
            return (nil, friendlyName(id))
        }
        asbd.mSampleRate = rate
        asbd.mChannelsPerFrame = UInt32(ch)
        if !pcm { asbd.mFramesPerPacket = UInt32(fpp) }

        var fd: CMAudioFormatDescription? = nil
        var st: OSStatus
        if let c = cookie, !c.isEmpty {
            st = c.withUnsafeBytes { raw in
                CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                               magicCookieSize: c.count, magicCookie: raw.baseAddress,
                                               extensions: nil, formatDescriptionOut: &fd)
            }
        } else {
            st = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        }
        guard st == noErr, let desc = fd else { return (nil, friendlyName(id)) }
        return (MKVAudioSetup(desc: desc, framesPerPacket: fpp, isPCM: pcm, bytesPerFrame: bpf, sampleRate: rate), nil)
    }

    static func audioSample(data: Data, setup: MKVAudioSetup, ptsNs: Int64, durNs: Int64) -> CMSampleBuffer? {
        let n = data.count
        if n == 0 { return nil }
        var bb: CMBlockBuffer? = nil
        var st = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: n,
                                                    blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                    offsetToData: 0, dataLength: n,
                                                    flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb)
        guard st == noErr, let block = bb else { return nil }
        st = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n)
        }
        if st != noErr { return nil }
        let pts = CMTime(value: ptsNs, timescale: 1_000_000_000)
        var sb: CMSampleBuffer? = nil
        if setup.isPCM {
            let frames = n / max(setup.bytesPerFrame, 1)
            if frames == 0 { return nil }
            st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block,
                                                                      formatDescription: setup.desc, sampleCount: frames,
                                                                      presentationTimeStamp: pts, packetDescriptions: nil,
                                                                      sampleBufferOut: &sb)
        } else {
            var variable: UInt32 = 0
            if setup.framesPerPacket == 0 { variable = UInt32(max(Int(Double(durNs) / 1e9 * setup.sampleRate), 1)) }
            var pd = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: variable, mDataByteSize: UInt32(n))
            st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block,
                                                                      formatDescription: setup.desc, sampleCount: 1,
                                                                      presentationTimeStamp: pts, packetDescriptions: &pd,
                                                                      sampleBufferOut: &sb)
        }
        return st == noErr ? sb : nil
    }
}

// MARK: - subtitle lines read from the file

final class MKVCueStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cues: [SubCue] = []
    private var seen = Set<Int>()

    func add(_ c: SubCue) {
        var h = Hasher()
        h.combine(c.start)
        h.combine(c.text)
        let key = h.finalize()
        lock.lock()
        defer { lock.unlock() }
        if seen.contains(key) { return }
        seen.insert(key)
        var at = cues.count
        while at > 0 && cues[at - 1].start > c.start { at -= 1 }
        cues.insert(c, at: at)
    }

    func text(at ms: Int64) -> String {
        lock.lock()
        defer { lock.unlock() }
        if cues.isEmpty { return "" }
        var lo = 0
        var hi = cues.count - 1
        var idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= ms { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        if idx < 0 { return "" }
        var lines: [String] = []
        var i = idx
        while i >= 0 && idx - i < 8 {
            if cues[i].end > ms { lines.insert(cues[i].text, at: 0) }
            i -= 1
        }
        return lines.joined(separator: "\n")
    }
}

enum MKVSubText {
    /// One subtitle block → text. UTF-8 tracks are plain text; ASS/SSA blocks carry nine comma-separated fields, the last is the text.
    static func text(from data: Data, ass: Bool) -> String {
        var s = String(decoding: data, as: UTF8.self)
        if ass {
            let parts = s.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            if parts.count < 9 { return "" }
            s = String(parts[8])
        }
        return clean(s)
    }

    static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
        s = s.replacingOccurrences(of: "\\h", with: " ").replacingOccurrences(of: "\r", with: "")
        var out = ""
        var inBrace = false
        var inTag = false
        for ch in s {
            if inBrace { if ch == "}" { inBrace = false }; continue }
            if inTag { if ch == ">" { inTag = false }; continue }
            if ch == "{" { inBrace = true; continue }
            if ch == "<" { inTag = true; continue }
            out.append(ch)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - library helpers (duration and thumbnail of an MKV without playing it)

enum MKVProbe {
    static let exts: Set<String> = ["mkv", "webm", "mk3d"]

    static func handles(_ url: URL) -> Bool { exts.contains(url.pathExtension.lowercased()) }

    /// True for a Matroska file whatever it is called (checks the first four bytes unless the name already says MP4/MOV).
    static func isMatroska(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        if exts.contains(e) { return true }
        if ["mp4", "mov", "m4v", "3gp"].contains(e) { return false }
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 4), d.count == 4 else { return false }
        return d[0] == 0x1A && d[1] == 0x45 && d[2] == 0xDF && d[3] == 0xA3
    }

    static func durationMs(url: URL) -> Int64 {
        guard let f = MKVFile(url: url), (try? f.parse()) != nil else { return 0 }
        return f.durationNs / 1_000_000
    }

    private final class Box: @unchecked Sendable { var image: CVPixelBuffer? = nil }

    /// A picture from about 10% into the video (decoded from the nearest keyframe).
    static func thumbnail(url: URL, maxWidth: CGFloat) -> UIImage? {
        guard let f = MKVFile(url: url), (try? f.parse()) != nil else { return nil }
        guard let v = f.tracks.first(where: { $0.type == 1 }), let fd = MKVCodecs.videoFormat(v).desc else { return nil }
        let table = f.seekTable(videoTrack: v.number)
        let target = f.durationNs > 8_000_000_000 ? min(f.durationNs / 10, 30_000_000_000) : 0
        let reader = MKVReader(file: f)
        reader.seek(toFilePos: MKVFile.position(in: table, forNs: target, fallback: max(f.firstClusterPos, 0)))
        var key: MKVPacket? = nil
        var tries = 0
        while tries < 4000, let pk = reader.next() {
            tries += 1
            if pk.track == v.number && pk.isKey { key = pk; break }
        }
        guard let pk = key,
              let sb = MKVCodecs.videoSample(data: f.payload(pk), desc: fd, ptsNs: 0, dtsNs: 0, durNs: 40_000_000, key: true) else { return nil }
        var session: VTDecompressionSession? = nil
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        let cs = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: fd, decoderSpecification: nil,
                                              imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                              decompressionSessionOut: &session)
        guard cs == noErr, let sess = session else { return nil }
        defer { VTDecompressionSessionInvalidate(sess) }
        let box = Box()
        let ds = VTDecompressionSessionDecodeFrame(sess, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { status, _, buffer, _, _ in
            if status == noErr, let b = buffer { box.image = b }
        }
        if ds != noErr { return nil }
        VTDecompressionSessionFinishDelayedFrames(sess)
        VTDecompressionSessionWaitForAsynchronousFrames(sess)
        guard let pb = box.image else { return nil }
        var cg: CGImage? = nil
        VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cg)
        guard let img = cg else { return nil }
        let w = CGFloat(img.width)
        let h = CGFloat(img.height)
        if w <= maxWidth || w == 0 { return UIImage(cgImage: img) }
        let size = CGSize(width: maxWidth, height: (maxWidth * h / w).rounded())
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            UIImage(cgImage: img).draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
