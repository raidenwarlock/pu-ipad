import Foundation
import AVFoundation
import MediaToolbox

/// The app's equalizer (5 bands + bass + "3D") for streamed songs.
///
/// Local songs go through an AVAudioEngine that has the equalizer in it. Streamed songs are played by an AVPlayer, which has no such slot,
/// so this puts the same settings into the player's own audio path (an audio processing tap): the same 5 peaking bands, the same bass shelf,
/// and for "3D" a widening of the stereo picture. It is a pass-through while everything is flat.
/// Limits: it works on songs the app plays itself (Audius, Internet Archive, ccMixter, Jamendo, iTunes clips, custom links, and website songs
/// when "Play with the app's own player" is on). A website's page that plays by itself is out of reach, and so are HLS (.m3u8) streams,
/// which AVPlayer does not let anything tap.
final class OnlineEQ {
    static let shared = OnlineEQ()

    private let lock = NSLock()
    private var levels: [Float] = [0, 0, 0, 0, 0]
    private var bass: Float = 0          // dB
    private var width: Float = 1         // 1 = unchanged
    private var version = 1

    /// Called by the player whenever the equalizer settings change (see MusicPlayer.applyEffects).
    func set(levels: [Float], bass: Int, virt: Int) {
        lock.lock()
        self.levels = (0..<5).map { $0 < levels.count ? max(-12, min(12, levels[$0])) : 0 }
        self.bass = Float(bass) / 100 * 12
        self.width = 1 + Float(virt) / 100 * 0.8
        version += 1
        let item = pendingItem, asset = pendingAsset
        let need = !isFlat && item != nil && !attached.contains(item!)
        lock.unlock()
        if need, let item, let asset { DispatchQueue.main.async { self.install(item, asset) } }
    }

    private weak var pendingItem: AVPlayerItem?
    private var pendingAsset: AVAsset?
    private let attached = NSHashTable<AVPlayerItem>.weakObjects()
    private var isFlat: Bool { levels.allSatisfy { abs($0) < 0.01 } && abs(bass) < 0.01 && abs(width - 1) < 0.001 }

    fileprivate func snapshot() -> (levels: [Float], bass: Float, width: Float, version: Int)? {
        guard lock.try() else { return nil }                  // the audio thread never waits: it keeps the last settings for one more block
        defer { lock.unlock() }
        return (levels, bass, width, version)
    }

    /// Puts the equalizer on a player item, but only while the equalizer is really in use: a flat equalizer leaves the player alone (a tap that
    /// is switched on a moment after the song started can make the player hiccup). Switching it on later attaches it to the song playing then.
    func attach(to item: AVPlayerItem, asset: AVAsset) {
        lock.lock()
        pendingItem = item; pendingAsset = asset
        let flat = isFlat
        lock.unlock()
        if !flat { install(item, asset) }
    }

    private func install(_ item: AVPlayerItem, _ asset: AVAsset) {
        lock.lock()
        if attached.contains(item) { lock.unlock(); return }
        attached.add(item)
        lock.unlock()
        Task {
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio), let track = tracks.first else { return }
            guard let tap = Self.makeTap() else { return }
            let params = AVMutableAudioMixInputParameters(track: track)
            params.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [params]
            await MainActor.run { item.audioMix = mix }
        }
    }

    private static func makeTap() -> MTAudioProcessingTap? {
        let ctx = Context()
        let raw = Unmanaged.passRetained(ctx).toOpaque()
        var cb = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: raw,
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: { _ in },
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut)
                if status != noErr { return }
                Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(bufferList, Int(framesOut.pointee))
            })
        var out: Unmanaged<MTAudioProcessingTap>?
        let st = MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &out)
        guard st == noErr, let made = out else { Unmanaged<Context>.fromOpaque(raw).release(); return nil }
        return made.takeRetainedValue()
    }

    // MARK: the filter, run on the audio thread

    private struct Biquad {
        var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
        var z1: Float = 0, z2: Float = 0
        var identity = true

        /// RBJ "Audio EQ Cookbook" peaking filter, one octave wide.
        mutating func peaking(_ f: Float, _ gainDb: Float, _ fs: Float) {
            guard abs(gainDb) > 0.01, f < fs / 2.2 else { identity = true; return }
            let A = powf(10, gainDb / 40), w0 = 2 * Float.pi * f / fs
            let alpha = sinf(w0) * sinhf(logf(2) / 2 * 1.0 * w0 / sinf(w0))
            let a0 = 1 + alpha / A
            b0 = (1 + alpha * A) / a0; b1 = (-2 * cosf(w0)) / a0; b2 = (1 - alpha * A) / a0
            a1 = (-2 * cosf(w0)) / a0; a2 = (1 - alpha / A) / a0
            identity = false
        }

        /// Low shelf (slope 1), for the bass boost.
        mutating func lowShelf(_ f: Float, _ gainDb: Float, _ fs: Float) {
            guard abs(gainDb) > 0.01 else { identity = true; return }
            let A = powf(10, gainDb / 40), w0 = 2 * Float.pi * f / fs
            let cs = cosf(w0), alpha = sinf(w0) / 2 * sqrtf(2), t = 2 * sqrtf(A) * alpha
            let a0 = (A + 1) + (A - 1) * cs + t
            b0 = A * ((A + 1) - (A - 1) * cs + t) / a0
            b1 = 2 * A * ((A - 1) - (A + 1) * cs) / a0
            b2 = A * ((A + 1) - (A - 1) * cs - t) / a0
            a1 = -2 * ((A - 1) + (A + 1) * cs) / a0
            a2 = ((A + 1) + (A - 1) * cs - t) / a0
            identity = false
        }

        @inline(__always) mutating func run(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    private final class Context {
        var fs: Float = 44100
        var channels = 2
        var interleaved = false
        var usable = false
        var chains: [[Biquad]] = []             // per channel: 5 bands + bass shelf
        var seen = 0
        var width: Float = 1
        var flat = true

        func prepare(_ f: AudioStreamBasicDescription) {
            fs = Float(f.mSampleRate)
            channels = max(1, Int(f.mChannelsPerFrame))
            interleaved = (f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
            usable = (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && f.mBitsPerChannel == 32 && channels <= 8
            chains = Array(repeating: Array(repeating: Biquad(), count: 6), count: channels)
            seen = 0
        }

        private func refresh() {
            guard let s = OnlineEQ.shared.snapshot(), s.version != seen else { return }
            seen = s.version
            for c in 0..<channels {
                for b in 0..<5 { chains[c][b].peaking(OnlineEQ.freqs[b], s.levels[b], fs) }
                chains[c][5].lowShelf(100, s.bass, fs)
            }
            width = s.width
            flat = s.width <= 1.001 && !chains[0].contains { !$0.identity }
        }

        func process(_ list: UnsafeMutablePointer<AudioBufferList>, _ frames: Int) {
            guard usable, frames > 0 else { return }
            refresh()
            if flat { return }
            let abl = UnsafeMutableAudioBufferListPointer(list)
            if interleaved {
                guard let first = abl.first, let p = first.mData?.assumingMemoryBound(to: Float.self) else { return }
                let ch = channels
                for c in 0..<ch {
                    for i in 0..<frames { p[i * ch + c] = filter(p[i * ch + c], c) }
                }
                if ch == 2, width > 1.001 { for i in 0..<frames { widen(&p[i * 2], &p[i * 2 + 1]) } }
            } else {
                for (c, buf) in abl.enumerated() where c < channels {
                    guard let p = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let n = min(frames, Int(buf.mDataByteSize) / MemoryLayout<Float>.size)
                    for i in 0..<n { p[i] = filter(p[i], c) }
                }
                if channels == 2, abl.count >= 2, width > 1.001,
                   let l = abl[0].mData?.assumingMemoryBound(to: Float.self), let r = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                    for i in 0..<frames { widen(&l[i], &r[i]) }
                }
            }
        }

        @inline(__always) private func filter(_ x: Float, _ c: Int) -> Float {
            var v = x
            for b in 0..<6 where !chains[c][b].identity { v = chains[c][b].run(v) }
            return max(-1, min(1, v))
        }

        /// "3D": push the difference between left and right out a little (mid/side widening).
        @inline(__always) private func widen(_ l: inout Float, _ r: inout Float) {
            let m = (l + r) * 0.5, s = (l - r) * 0.5 * width
            l = max(-1, min(1, m + s)); r = max(-1, min(1, m - s))
        }
    }

    fileprivate static let freqs: [Float] = [60, 230, 910, 3600, 14000]
}
