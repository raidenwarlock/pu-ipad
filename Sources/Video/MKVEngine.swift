import Foundation
import AVFoundation
import CoreMedia
import UIKit

// MARK: - the MKV player
//
// Own pipeline: MKVFile/MKVReader (demux) → compressed samples → AVSampleBufferDisplayLayer (VideoToolbox decodes)
// and AVSampleBufferAudioRenderer (AudioToolbox decodes), kept in step by one AVSampleBufferRenderSynchronizer.
// Seeking, speed, audio tracks and subtitle tracks are all handled here.

private struct MKVFifo<T> {
    private var items: [T] = []
    private var head = 0
    var count: Int { return items.count - head }
    var isEmpty: Bool { return head >= items.count }
    mutating func push(_ x: T) { items.append(x) }
    mutating func pop() -> T? {
        if head >= items.count { return nil }
        let x = items[head]
        head += 1
        if head > 64 && head * 2 > items.count {
            items.removeFirst(head)
            head = 0
        }
        return x
    }
    mutating func removeAll() { items.removeAll(); head = 0 }
}

final class MKVEngine: NSObject {
    // MARK: what the file holds
    let file: MKVFile
    let videoTrack: MKVTrack
    let audioTracks: [MKVTrack]              // the ones that can be played
    let subTracks: [MKVTrack]                // text subtitles
    let durationNs: Int64
    var durationMs: Int64 { return durationNs / 1_000_000 }
    let displayRatio: CGFloat
    let chapters: [MKVChapter]
    let startNotice: String?

    // MARK: callbacks (always on the main thread)
    var onState: ((Bool, Bool) -> Void)?     // playing, buffering
    var onEnded: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var onSubtitle: ((String) -> Void)?
    var onNotice: ((String) -> Void)?

    // MARK: rendering
    private let displayLayer: AVSampleBufferDisplayLayer
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let audioRenderer = AVSampleBufferAudioRenderer()
    private let queue = DispatchQueue(label: "pu.mkv.pump")
    private let videoDesc: CMVideoFormatDescription
    private var audioSetups: [Int: MKVAudioSetup] = [:]
    private var cueStores: [Int: MKVCueStore] = [:]
    private let seekTable: [(timeNs: Int64, pos: Int)]
    private let reorderDepth: Int
    private let frameNs: Int64

    // shared state (guarded by `lock`)
    private let lock = NSLock()
    private var tapVideo: ((CMSampleBuffer) -> Void)? = nil
    private var tapFlush: (() -> Void)? = nil
    /// Gets every compressed picture frame that goes to the screen (used by the upscaler's own decoder).
    var videoTap: ((CMSampleBuffer) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return tapVideo }
        set { lock.lock(); tapVideo = newValue; lock.unlock() }
    }
    var flushTap: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return tapFlush }
        set { lock.lock(); tapFlush = newValue; lock.unlock() }
    }
    private var wantsPlayFlag = true
    private var rateValue: Float = 1
    private var waitingStart = true
    private var eofFlag = false
    private var endedFlag = false
    private var closedFlag = false
    private var activeAudio: Int? = nil
    private var activeSub: Int? = nil
    private var pendingSeekNs: Int64? = nil
    private var lastMediaEndNs: Int64 = 0
    private var mutedFlag = false

    // queue-owned state
    private var reader: MKVReader
    private var videoQ = MKVFifo<CMSampleBuffer>()
    private var audioQ = MKVFifo<CMSampleBuffer>()
    private var dts: MKVDTSMaker
    private var needKeyframe = true
    private var seekTargetNs: Int64 = 0
    private var videoEnqueued = 0
    private var audioEnqueued = 0
    private var requesting = false
    private var started = false

    // main-thread state
    private var timer: DispatchSourceTimer?
    private var lastPlaying = false
    private var lastBuffering = false
    private var lastSubText = ""
    private var failedReported = false
    private var audioFailedReported = false

    // MARK: open

    static func open(url: URL, layer: AVSampleBufferDisplayLayer) throws -> MKVEngine {
        guard let f = MKVFile(url: url) else { throw MKVError.damaged("Couldn't read the file.") }
        try f.parse()
        if f.firstClusterPos < 0 { throw MKVError.damaged("The file has no picture data (it may be incomplete).") }
        guard let v = f.tracks.first(where: { $0.type == 1 && $0.isEnabled }) ?? f.tracks.first(where: { $0.type == 1 }) else {
            throw MKVError.unsupported("There is no video in this file.")
        }
        let vf = MKVCodecs.videoFormat(v)
        guard let vdesc = vf.desc else { throw MKVError.unsupported(vf.error ?? "This video format isn't supported.") }
        return MKVEngine(file: f, video: v, videoDesc: vdesc, layer: layer)
    }

    private init(file f: MKVFile, video v: MKVTrack, videoDesc vd: CMVideoFormatDescription, layer: AVSampleBufferDisplayLayer) {
        file = f
        videoTrack = v
        videoDesc = vd
        displayLayer = layer
        durationNs = f.durationNs
        chapters = f.chapters
        displayRatio = (v.displayW > 0 && v.displayH > 0) ? CGFloat(v.displayW) / CGFloat(v.displayH)
            : (v.pixelH > 0 ? CGFloat(v.pixelW) / CGFloat(v.pixelH) : 16.0 / 9.0)
        seekTable = f.seekTable(videoTrack: v.number)

        // how far video frames are reordered, learned from the first frames
        let probe = MKVReader(file: f)
        var pts: [Int64] = []
        while pts.count < 600, let pk = probe.next() {
            if pk.track == v.number { pts.append(pk.ptsNs) }
        }
        var depth = 0
        for i in 0..<pts.count {
            var c = 0
            for j in 0..<i where pts[j] > pts[i] { c += 1 }
            depth = max(depth, c)
        }
        reorderDepth = min(depth, 16)
        var fr = v.defaultDurationNs
        if fr <= 0 {
            let s = pts.sorted()
            var best = Int64.max
            if s.count > 1 {
                for i in 1..<s.count {
                    let d = s[i] - s[i - 1]
                    if d > 0 && d < best { best = d }
                }
            }
            fr = best == Int64.max ? 41_666_667 : best
        }
        frameNs = fr
        dts = MKVDTSMaker(depth: min(depth, 16), frameNs: fr)
        reader = MKVReader(file: f)

        // audio
        var playable: [MKVTrack] = []
        var setups: [Int: MKVAudioSetup] = [:]
        var stores: [Int: MKVCueStore] = [:]
        var skipped: [String] = []
        for t in f.tracks where t.type == 2 && t.isEnabled {
            let a = MKVCodecs.audioFormat(t)
            if let s = a.setup {
                playable.append(t)
                setups[t.number] = s
            } else {
                skipped.append(a.error ?? t.codecID)
            }
        }
        audioTracks = playable
        var chosen: Int? = nil
        if let d = playable.first(where: { $0.isDefault }) ?? playable.first { chosen = d.number }
        activeAudio = chosen
        startNotice = (playable.isEmpty && !skipped.isEmpty)
            ? "This video's sound (\(skipped[0])) isn't supported yet, so it plays without sound." : nil

        // subtitles (text only)
        var subs: [MKVTrack] = []
        for t in f.tracks where t.type == 17 && t.isEnabled && !t.unsupportedEncoding {
            if t.codecID == "S_TEXT/UTF8" || t.codecID == "S_TEXT/ASS" || t.codecID == "S_TEXT/SSA" || t.codecID == "S_ASS" || t.codecID == "S_SSA" {
                subs.append(t)
                stores[t.number] = MKVCueStore()
            }
        }
        subTracks = subs
        audioSetups = setups
        cueStores = stores

        super.init()
        displayLayer.videoGravity = .resizeAspect
        audioRenderer.audioTimePitchAlgorithm = .timeDomain
        synchronizer.addRenderer(displayLayer)
        synchronizer.addRenderer(audioRenderer)
    }

    // MARK: control (any thread)

    var currentNs: Int64 {
        let s = synchronizer.currentTime().seconds
        if !s.isFinite { return 0 }
        return max(Int64(s * 1e9), 0)
    }
    var currentMs: Int64 { return currentNs / 1_000_000 }

    var wantsPlay: Bool {
        lock.lock(); defer { lock.unlock() }
        return wantsPlayFlag
    }

    var activeAudioNumber: Int? {
        lock.lock(); defer { lock.unlock() }
        return activeAudio
    }

    var activeSubNumber: Int? {
        lock.lock(); defer { lock.unlock() }
        return activeSub
    }

    func start(atMs ms: Int64, play: Bool) {
        lock.lock()
        wantsPlayFlag = play
        lock.unlock()
        startTimer()
        if let n = startNotice { DispatchQueue.main.async { [weak self] in self?.onNotice?(n) } }
        let t = max(ms, 0) * 1_000_000
        queue.async { [weak self] in
            self?.started = true
            self?.restart(atNs: t)
        }
    }

    func play() {
        lock.lock()
        wantsPlayFlag = true
        let r = rateValue
        let waiting = waitingStart
        let ended = endedFlag
        lock.unlock()
        if !waiting && !ended { synchronizer.rate = r }
        publishOnMain()
    }

    func pause() {
        lock.lock()
        wantsPlayFlag = false
        lock.unlock()
        synchronizer.rate = 0
        publishOnMain()
    }

    func seek(ms: Int64) {
        var t = max(ms, 0) * 1_000_000
        if durationNs > 0 && t >= durationNs { t = max(durationNs - 500_000_000, 0) }
        lock.lock()
        pendingSeekNs = t
        endedFlag = false
        lock.unlock()
        queue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let target = self.pendingSeekNs
            self.pendingSeekNs = nil
            self.lock.unlock()
            if let tt = target { self.restart(atNs: tt) }
        }
    }

    func setRate(_ r: Float) {
        lock.lock()
        rateValue = r
        let go = wantsPlayFlag && !waitingStart && !endedFlag
        lock.unlock()
        if go { synchronizer.rate = r }
    }

    func setMuted(_ m: Bool) {
        lock.lock()
        mutedFlag = m
        lock.unlock()
        audioRenderer.isMuted = m
    }

    // MARK: tracks

    func audioChoices() -> [TrackChoice] {
        let cur = activeAudioNumber
        var out: [TrackChoice] = []
        for (i, t) in audioTracks.enumerated() {
            out.append(TrackChoice(id: i, label: label(for: t, index: i), selected: cur == t.number))
        }
        return out
    }

    func subChoices() -> [TrackChoice] {
        let cur = activeSubNumber
        var out: [TrackChoice] = []
        for (i, t) in subTracks.enumerated() {
            out.append(TrackChoice(id: i, label: label(for: t, index: i), selected: cur == t.number))
        }
        return out
    }

    private func label(for t: MKVTrack, index: Int) -> String {
        var parts: [String] = []
        let lang = MKVCodecs.languageName(t.language)
        if !t.name.isEmpty { parts.append(t.name) } else if !lang.isEmpty { parts.append(lang) }
        if t.type == 2 {
            parts.append(MKVCodecs.friendlyName(t.codecID) + " " + MKVCodecs.channelLabel(t.channels))
        } else if t.isForced {
            parts.append("Forced")
        }
        return parts.isEmpty ? "Track \(index + 1)" : parts.joined(separator: " · ")
    }

    /// Index of the subtitle track to turn on by default: a default-flagged one, else the first.
    func preferredSubIndex() -> Int? {
        if subTracks.isEmpty { return nil }
        return subTracks.firstIndex(where: { $0.isDefault }) ?? 0
    }

    func selectAudio(index: Int) {
        guard audioTracks.indices.contains(index) else { return }
        let n = audioTracks[index].number
        lock.lock()
        let same = activeAudio == n
        activeAudio = n
        lock.unlock()
        if same { return }
        seek(ms: currentMs)
    }

    func selectSubtitle(index: Int?) {
        lock.lock()
        if let i = index, subTracks.indices.contains(i) { activeSub = subTracks[i].number } else { activeSub = nil }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.tick() }
    }

    func close() {
        lock.lock()
        if closedFlag { lock.unlock(); return }
        closedFlag = true
        lock.unlock()
        timer?.cancel()
        timer = nil
        synchronizer.rate = 0
        queue.async { [weak self] in
            guard let self = self else { return }
            self.stopRequesting()
            self.videoQ.removeAll()
            self.audioQ.removeAll()
        }
        displayLayer.flushAndRemoveImage()
        audioRenderer.flush()
        synchronizer.removeRenderer(displayLayer, at: .zero, completionHandler: nil)
        synchronizer.removeRenderer(audioRenderer, at: .zero, completionHandler: nil)
        onState = nil; onEnded = nil; onFailure = nil; onSubtitle = nil; onNotice = nil
    }

    private var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closedFlag
    }

    // MARK: restart at a time (queue)

    private func restart(atNs t: Int64) {
        if isClosed { return }
        stopRequesting()
        synchronizer.setRate(0, time: CMTime(value: t, timescale: 1_000_000_000))
        displayLayer.flush()
        flushTap?()
        audioRenderer.flush()
        videoQ.removeAll()
        audioQ.removeAll()
        lock.lock()
        eofFlag = false
        endedFlag = false
        waitingStart = true
        lock.unlock()
        seekTargetNs = t
        videoEnqueued = 0
        audioEnqueued = 0
        needKeyframe = true
        dts = MKVDTSMaker(depth: reorderDepth, frameNs: frameNs)
        let pos = MKVFile.position(in: seekTable, forNs: t, fallback: file.firstClusterPos)
        scanSubtitleLookback(before: pos)
        reader.seek(toFilePos: pos)
        publishOnMain()
        startRequesting()
        pump()
    }

    /// Subtitle lines that started in the clusters just before the seek point are still on screen: read them.
    private func scanSubtitleLookback(before pos: Int) {
        if subTracks.isEmpty { return }
        guard let start = file.clusterStart(before: pos, back: 3), start < pos else { return }
        let r = MKVReader(file: file)
        r.seek(toFilePos: start)
        while r.position < pos, let pk = r.next() {
            if cueStores[pk.track] != nil { handleSubtitle(pk) }
        }
    }

    private func startRequesting() {
        if requesting { return }
        requesting = true
        displayLayer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.pump() }
        if activeAudioNumber != nil {
            audioRenderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.pump() }
        }
    }

    private func stopRequesting() {
        if !requesting { return }
        requesting = false
        displayLayer.stopRequestingMediaData()
        audioRenderer.stopRequestingMediaData()
    }

    // MARK: the pump (queue)

    private func drain() {
        while !videoQ.isEmpty && displayLayer.isReadyForMoreMediaData {
            if let s = videoQ.pop() { displayLayer.enqueue(s); videoTap?(s); videoEnqueued += 1 }
        }
        while !audioQ.isEmpty && audioRenderer.isReadyForMoreMediaData {
            if let s = audioQ.pop() { audioRenderer.enqueue(s); audioEnqueued += 1 }
        }
    }

    private func pump() {
        if isClosed || !started { return }
        let hasAudio = activeAudioNumber != nil
        while !isClosed {
            drain()
            let vNeed = displayLayer.isReadyForMoreMediaData && videoQ.isEmpty
            let aNeed = hasAudio && audioRenderer.isReadyForMoreMediaData && audioQ.isEmpty
            if !vNeed && !aNeed { break }
            if videoQ.count > 400 || audioQ.count > 1500 { break }
            guard let pk = reader.next() else {
                lock.lock(); eofFlag = true; lock.unlock()
                stopRequesting()
                break
            }
            handle(pk)
        }
        drain()
        checkStart()
    }

    private func handle(_ pk: MKVPacket) {
        if pk.track == videoTrack.number {
            handleVideo(pk)
        } else if let a = activeAudioNumber, pk.track == a {
            handleAudio(pk, a)
        } else if cueStores[pk.track] != nil {
            handleSubtitle(pk)
        }
    }

    private func handleVideo(_ pk: MKVPacket) {
        if needKeyframe {
            if !pk.isKey { return }
            needKeyframe = false
        }
        let d = dts.next(pts: pk.ptsNs)
        let dur = pk.durationNs > 0 ? pk.durationNs : frameNs
        guard let sb = MKVCodecs.videoSample(data: file.payload(pk), desc: videoDesc, ptsNs: pk.ptsNs, dtsNs: d, durNs: dur, key: pk.isKey) else { return }
        videoQ.push(sb)
        noteEnd(pk.ptsNs + dur)
    }

    private func handleAudio(_ pk: MKVPacket, _ number: Int) {
        guard let setup = audioSetups[number] else { return }
        let dur = pk.durationNs > 0 ? pk.durationNs : Int64(Double(max(setup.framesPerPacket, 1)) / setup.sampleRate * 1e9)
        if pk.ptsNs + dur < seekTargetNs { return }
        guard let sb = MKVCodecs.audioSample(data: file.payload(pk), setup: setup, ptsNs: pk.ptsNs, durNs: dur) else { return }
        audioQ.push(sb)
        noteEnd(pk.ptsNs + dur)
    }

    private func handleSubtitle(_ pk: MKVPacket) {
        guard let store = cueStores[pk.track], let tr = file.track(number: pk.track) else { return }
        let ass = tr.codecID != "S_TEXT/UTF8"
        let text = MKVSubText.text(from: file.payload(pk), ass: ass)
        if text.isEmpty { return }
        let start = pk.ptsNs / 1_000_000
        let dur = pk.durationNs > 0 ? pk.durationNs / 1_000_000 : 3000
        store.add(SubCue(start: start, end: start + dur, text: text))
    }

    private func noteEnd(_ ns: Int64) {
        lock.lock()
        if ns > lastMediaEndNs { lastMediaEndNs = ns }
        lock.unlock()
    }

    /// Playback begins once a few pictures (and some sound) are queued, so sound never runs ahead of the picture.
    private func checkStart() {
        lock.lock()
        let waiting = waitingStart
        let eof = eofFlag
        lock.unlock()
        if !waiting { return }
        let vHave = videoEnqueued + videoQ.count
        let aHave = audioEnqueued + audioQ.count
        let vOK = vHave >= 4 || eof
        let aOK = activeAudioNumber == nil || aHave >= 3 || eof
        if !(vOK && aOK) { return }
        lock.lock()
        waitingStart = false
        let go = wantsPlayFlag && !endedFlag
        let r = rateValue
        lock.unlock()
        if go { synchronizer.rate = r }
        publishOnMain()
    }

    // MARK: state to the screen (main thread)

    private func publishOnMain() {
        if Thread.isMainThread { publish() } else { DispatchQueue.main.async { [weak self] in self?.publish() } }
    }

    private func publish() {
        lock.lock()
        let want = wantsPlayFlag
        let waiting = waitingStart
        let ended = endedFlag
        let closed = closedFlag
        lock.unlock()
        if closed { return }
        let playing = want && !waiting && !ended
        let buffering = want && waiting && !ended
        if playing != lastPlaying || buffering != lastBuffering {
            lastPlaying = playing
            lastBuffering = buffering
            onState?(playing, buffering)
        }
    }

    private func startTimer() {
        if timer != nil { return }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        t.schedule(deadline: .now() + 0.1, repeating: 0.12)
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    private func tick() {
        if isClosed { return }
        publish()

        // embedded subtitle line
        var text = ""
        if let n = activeSubNumber, let store = cueStores[n] { text = store.text(at: currentMs) }
        if text != lastSubText {
            lastSubText = text
            onSubtitle?(text)
        }

        // decoder trouble
        if displayLayer.status == .failed && !failedReported {
            failedReported = true
            let name = MKVCodecs.friendlyName(videoTrack.codecID)
            onFailure?("This device couldn't decode the \(name) video. \(displayLayer.error?.localizedDescription ?? "")")
        }
        if audioRenderer.status == .failed && !audioFailedReported {
            audioFailedReported = true
            var name = "audio"
            if let n = activeAudioNumber, let t = file.track(number: n) { name = MKVCodecs.friendlyName(t.codecID) + " audio" }
            onNotice?("This device couldn't play the \(name). The video continues without sound.")
        }

        // the end
        lock.lock()
        let eof = eofFlag
        let waiting = waitingStart
        let want = wantsPlayFlag
        let ended = endedFlag
        let endNs = lastMediaEndNs
        lock.unlock()
        if eof && !waiting && want && !ended {
            let cur = currentNs
            if cur >= endNs - 40_000_000 || (durationNs > 0 && cur >= durationNs) {
                lock.lock(); endedFlag = true; lock.unlock()
                synchronizer.rate = 0
                publish()
                onEnded?()
            }
        }
    }
}
