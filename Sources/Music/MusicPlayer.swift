import SwiftUI
import AVFoundation
import MediaPlayer
import UIKit

/// Audio engine player: queue, shuffle, repeat, sleep timer and a 5-band equalizer with bass and "3D".
/// Plays through AVAudioEngine so the effects can sit in the signal path.
@MainActor
final class PlaybackClock: ObservableObject { @Published var position: Double = 0 }

@MainActor
final class MusicPlayer: ObservableObject {
    @Published private(set) var queue: [Song] = []
    @Published private(set) var index = 0
    @Published private(set) var playing = false
    let clock = PlaybackClock()
    /// Seconds. Not @Published: it changes 4x a second and would redraw every list; screens that need it watch `clock`.
    private(set) var position: Double = 0 { didSet { clock.position = position } }
    @Published private(set) var duration: Double = 0
    @Published var shuffle = UserDefaults.standard.bool(forKey: "music_shuffle")
    @Published var repeatMode = UserDefaults.standard.integer(forKey: "music_repeat")   // 0 off, 1 all, 2 one
    @Published var sleepAt: Date?
    /// Set when a song the user picked can't be opened; the music screen shows it as a message.
    @Published var errorNote: String?

    // effects
    static let eqFreqs: [Float] = [60, 230, 910, 3600, 14000]
    static let eqLabels = ["60 Hz", "230 Hz", "910 Hz", "3.6 kHz", "14 kHz"]
    static let presets: [(String, [Float])] = [
        ("Normal", [3, 0, 0, 0, 3]), ("Classical", [5, 3, -2, 4, 4]), ("Dance", [6, 0, 2, 4, 1]),
        ("Flat", [0, 0, 0, 0, 0]), ("Folk", [3, 0, 0, 2, -1]), ("Heavy Metal", [4, 1, 9, 3, 0]),
        ("Hip Hop", [5, 3, 0, 1, 3]), ("Jazz", [4, 2, -2, 2, 5]), ("Pop", [-1, 2, 5, 1, -2]), ("Rock", [5, 3, -1, 3, 5]),
    ]
    @Published var eqPreset: Int = UserDefaults.standard.object(forKey: "music_eq_preset") == nil ? 3 : UserDefaults.standard.integer(forKey: "music_eq_preset")
    @Published var eqLevels: [Float] = (UserDefaults.standard.array(forKey: "music_eq_levels") as? [Float]) ?? [0, 0, 0, 0, 0]
    @Published var bass: Int = UserDefaults.standard.integer(forKey: "music_bass")
    @Published var virt: Int = UserDefaults.standard.integer(forKey: "music_virt")

    private var base: [Song] = []
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 6)
    private let reverb = AVAudioUnitReverb()
    private var file: AVAudioFile?
    private var generation = 0
    private var startOffset: Double = 0
    private var pausedPos: Double = 0
    private var attached = false
    private var timer: Timer?
    private var sleepTask: Task<Void, Never>?
    private var failures = 0
    private var artwork: MPMediaItemArtwork?
    private var connectedFormat: AVAudioFormat?
    private var lastPos: Double = 0            // last position we saw the engine actually render
    private var stalledTicks = 0
    private var lastSample: Double = -1

    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }

    init() {
        setupGraph()
        applyEffects()
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0) }
            Task { @MainActor in
                guard let self, !OnlinePlayer.shared.active else { return }
                if type == .began { self.pause() }
                else if type == .ended, opts?.contains(.shouldResume) == true { self.play() }
            }
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engineChanged() }
        }
        // headphones / AirPods connecting, leaving or switching to another device
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let why = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor in
                guard let self else { return }
                if why == .oldDeviceUnavailable { self.pause() }          // unplugged: stop, like every music app
                else if self.playing, why == .newDeviceAvailable || why == .override || why == .routeConfigurationChange { self.recover() }
            }
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rebuildAfterReset() }
        }
        setupRemote()
    }

    // MARK: graph + effects

    private func setupGraph() {
        engine.attach(node); engine.attach(eq); engine.attach(reverb)
        for i in 0..<5 {
            let b = eq.bands[i]
            b.filterType = .parametric
            b.frequency = Self.eqFreqs[i]
            b.bandwidth = 1.0
            b.bypass = false
        }
        let bs = eq.bands[5]
        bs.filterType = .lowShelf
        bs.frequency = 100
        bs.bypass = false
        reverb.loadFactoryPreset(.mediumHall)
        reverb.wetDryMix = 0
    }

    func applyEffects() {
        for i in 0..<5 { eq.bands[i].gain = max(-12, min(12, eqLevels[i])) }
        eq.bands[5].gain = Float(bass) / 100 * 12
        reverb.wetDryMix = Float(virt) / 100 * 35
        OnlineEQ.shared.set(levels: eqLevels, bass: bass, virt: virt)       // streamed songs use the same settings
    }

    func setPreset(_ i: Int) {
        guard Self.presets.indices.contains(i) else { return }
        eqPreset = i
        eqLevels = Self.presets[i].1
        saveEffects()
    }
    func setBand(_ b: Int, _ v: Float) {
        guard eqLevels.indices.contains(b) else { return }
        eqLevels[b] = max(-12, min(12, v)); eqPreset = -1; saveEffects()
    }
    func setBass(_ v: Int) { bass = v; saveEffects() }
    func setVirt(_ v: Int) { virt = v; saveEffects() }
    private func saveEffects() {
        applyEffects()
        let d = UserDefaults.standard
        d.set(eqLevels, forKey: "music_eq_levels"); d.set(eqPreset, forKey: "music_eq_preset")
        d.set(bass, forKey: "music_bass"); d.set(virt, forKey: "music_virt")
    }

    // MARK: transport

    private func ensureSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default)
        try? s.setActive(true)
    }

    private func sameFormat(_ a: AVAudioFormat?, _ b: AVAudioFormat) -> Bool {
        guard let a else { return false }
        return a.sampleRate == b.sampleRate && a.channelCount == b.channelCount
    }

    /// Rewires the graph only when the file's format differs from the last one (or `force`), so changing songs does not
    /// stop and restart the audio engine every time.
    private func connect(_ fmt: AVAudioFormat, force: Bool = false) {
        if !force, engine.isRunning, sameFormat(connectedFormat, fmt) { return }
        if engine.isRunning { engine.stop() }
        engine.disconnectNodeOutput(node); engine.disconnectNodeOutput(eq); engine.disconnectNodeOutput(reverb)
        engine.connect(node, to: eq, format: fmt)
        engine.connect(eq, to: reverb, format: fmt)
        engine.connect(reverb, to: engine.mainMixerNode, format: fmt)
        connectedFormat = fmt
        engine.prepare()
    }

    /// Starts the engine, trying once more after re-activating the audio session.
    @discardableResult private func startEngine() -> Bool {
        if engine.isRunning { return true }
        do { try engine.start(); return true } catch {
            ensureSession()
            do { try engine.start(); return true } catch { return false }
        }
    }

    /// Opens an audio file, asking for access to it once more if the first try fails.
    private func openFile(_ url: URL) throws -> AVAudioFile {
        do { return try AVAudioFile(forReading: url) } catch {
            _ = url.startAccessingSecurityScopedResource()
            return try AVAudioFile(forReading: url)
        }
    }

    private func whyNotOpened(_ song: Song) -> String {
        let fm = FileManager.default
        if let v = try? song.url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           v.isUbiquitousItem == true, v.ubiquitousItemDownloadingStatus != .current {
            try? fm.startDownloadingUbiquitousItem(at: song.url)
            return "“\(song.title)” is in iCloud. Downloading it now, try again in a moment."
        }
        if !fm.fileExists(atPath: song.url.path) { return "“\(song.title)” isn't there any more. Reload the folder." }
        if !fm.isReadableFile(atPath: song.url.path) { return "No access to “\(song.title)”. Add its folder again." }
        return "This iPad can't play the format of “\(song.title)”."
    }

    func load(_ i: Int, at t: Double = 0, autoplay: Bool = true, manual: Bool = false) {
        guard queue.indices.contains(i) else { return }
        index = i
        let song = queue[i]
        do {
            let f = try openFile(song.url)
            guard f.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
            file = f
            duration = Double(f.length) / f.processingFormat.sampleRate
            ensureSession()
            connect(f.processingFormat)
            guard startEngine() else { throw CocoaError(.fileReadUnknown) }
            failures = 0
        } catch {
            if manual {
                // the user picked this song: say why it can't play instead of silently jumping to the next one
                failures = 0
                node.stop()
                playing = false
                errorNote = whyNotOpened(song)
                return
            }
            failures += 1
            if failures < min(queue.count, 5) { next(); return }
            failures = 0; playing = false; return
        }
        if autoplay { OnlinePlayer.shared.stop() }
        playing = autoplay
        schedule(at: t)
        if !autoplay { pausedPos = t; position = t }
        startTimer()
        artwork = nil
        updateNowPlaying()
        loadArtworkForLockScreen(song)
        saveState()
    }

    private func schedule(at t: Double) {
        guard let f = file else { return }
        generation += 1
        let gen = generation
        node.stop()
        let sr = f.processingFormat.sampleRate
        let start = AVAudioFramePosition(max(0, min(t, max(duration - 0.1, 0))) * sr)
        let frames = AVAudioFrameCount(max(0, f.length - start))
        startOffset = Double(start) / sr
        position = startOffset
        if frames == 0 { trackEnded(); return }
        node.scheduleSegment(f, startingFrame: start, frameCount: frames, at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.trackEnded()
            }
        }
        if playing, engine.isRunning { node.play() }
        lastPos = startOffset; stalledTicks = 0; lastSample = -1
    }

    private func currentPosition() -> Double {
        guard playing else { return pausedPos }
        if let nt = node.lastRenderTime, let pt = node.playerTime(forNodeTime: nt), pt.sampleRate > 0, pt.sampleTime >= 0 {
            let p = min(duration, startOffset + Double(pt.sampleTime) / pt.sampleRate)
            lastPos = p
            return p
        }
        return lastPos          // not rendering right now: keep the last good position, never jump back
    }

    func syncPosition() { position = currentPosition() }

    func play() {
        guard current != nil else { return }
        if file == nil { load(index, at: pausedPos); return }
        OnlinePlayer.shared.stop()
        ensureSession()
        playing = true
        if !startEngine() { recover(); return }
        if !node.isPlaying { node.play() }
        startTimer(); updateNowPlaying()
    }

    func pause() {
        guard playing else { return }
        pausedPos = currentPosition()
        node.pause()
        playing = false
        position = pausedPos
        updateNowPlaying(); saveState()
    }

    func toggle() { playing ? pause() : play() }

    func seek(to s: Double) {
        let t = max(0, min(s, max(duration - 0.1, 0)))
        pausedPos = t; position = t
        schedule(at: t)
        updateNowPlaying()
    }

    func skip(by seconds: Int) { seek(to: currentPosition() + Double(seconds)) }

    func next() {
        guard !queue.isEmpty else { return }
        load((index + 1) % queue.count)
    }

    func prev() {
        guard !queue.isEmpty else { return }
        if currentPosition() > 3 { seek(to: 0); return }
        load(index > 0 ? index - 1 : queue.count - 1)
    }

    func playAt(_ i: Int) { load(i, manual: true) }

    private func trackEnded() {
        // keep the app awake while the next song is opened with the screen off
        let task = UIApplication.shared.beginBackgroundTask()
        defer { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { UIApplication.shared.endBackgroundTask(task) } }
        if repeatMode == 2 { load(index); return }
        if index + 1 < queue.count || repeatMode == 1 { next(); return }
        // end of queue: stop on the first song, paused
        node.stop(); playing = false; pausedPos = 0; position = 0
        generation += 1
        load(0, autoplay: false)
    }

    private func engineChanged() { recover() }

    /// The audio route or the engine changed under us (AirPods, another device, system sounds): rebuild the graph and
    /// carry on from the last position we really rendered, so the sound never goes silent while the clock keeps running.
    private func recover() {
        guard let f = file else { return }
        let was = playing
        let t = was ? (lastPos > 0 ? lastPos : currentPosition()) : pausedPos
        pausedPos = t
        ensureSession()
        connect(f.processingFormat, force: true)
        playing = was
        if startEngine() { schedule(at: t) } else { playing = false; position = t }
        updateNowPlaying()
    }

    private func rebuildAfterReset() {
        node.stop(); engine.stop()
        connectedFormat = nil
        recover()
    }

    /// Runs on the position timer: if we think we are playing but the engine is stopped or the clock is not moving, recover.
    private func watchdog() {
        guard playing, file != nil else { stalledTicks = 0; return }
        if !engine.isRunning || !node.isPlaying { stalledTicks += 1 }
        else {
            let now = position
            if abs(now - lastSample) < 0.001 { stalledTicks += 1 } else { stalledTicks = 0 }
            lastSample = now
        }
        if stalledTicks >= 8 {            // about two seconds
            stalledTicks = 0
            recover()
        }
    }

    // MARK: queue

    private func unique(_ l: [Song]) -> [Song] {
        var seen = Set<Int64>()
        return l.filter { seen.insert($0.id).inserted }
    }

    func playList(_ input: [Song], start: Int) {
        guard input.indices.contains(start) else { return }
        let startId = input[start].id
        let songs = unique(input)
        let start = songs.firstIndex(where: { $0.id == startId }) ?? 0
        base = songs
        if shuffle {
            queue = [songs[start]] + songs.enumerated().filter { $0.offset != start }.map(\.element).shuffled()
            load(0, manual: true)
        } else {
            queue = songs
            load(start, manual: true)
        }
    }

    func shuffleAll(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        shuffle = true; UserDefaults.standard.set(true, forKey: "music_shuffle")
        let u = unique(songs)
        base = u; queue = u.shuffled()
        load(0)
    }

    func toggleShuffle() {
        shuffle.toggle()
        UserDefaults.standard.set(shuffle, forKey: "music_shuffle")
        guard let cur = current else { return }
        if shuffle {
            queue = [cur] + queue.enumerated().filter { $0.offset != index }.map(\.element).shuffled()
            index = 0
        } else {
            let ord = base.contains(cur) ? base : queue
            queue = ord
            index = ord.firstIndex(of: cur) ?? 0
        }
        saveState()
    }

    func cycleRepeat() {
        repeatMode = (repeatMode + 1) % 3
        UserDefaults.standard.set(repeatMode, forKey: "music_repeat")
    }

    func playNext(_ s: Song) {
        if queue.isEmpty { playList([s], start: 0); return }
        queue.insert(s, at: index + 1)
        if let bi = base.firstIndex(where: { $0.id == current?.id }) { base.insert(s, at: bi + 1) } else { base.append(s) }
        saveState()
    }

    func addToQueue(_ s: Song) {
        if queue.isEmpty { playList([s], start: 0); return }
        queue.append(s); base.append(s); saveState()
    }

    func removeAt(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        if queue.count == 1 { stopAll(); return }
        let removingCurrent = i == index
        queue.remove(at: i)
        if i < index { index -= 1 }
        if removingCurrent { load(min(index, queue.count - 1), autoplay: playing) }
        saveState()
    }

    func removeSong(id: Int64) {
        base.removeAll { $0.id == id }
        while let i = queue.firstIndex(where: { $0.id == id }) { removeAt(i) }
    }

    func syncTitles(_ songs: [Song]) {
        let by = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        queue = queue.map { by[$0.id] ?? $0 }
        base = base.map { by[$0.id] ?? $0 }
    }

    func stopAll() {
        generation += 1
        node.stop(); engine.stop()
        OnlinePlayer.shared.stop()
        queue = []; base = []; index = 0; playing = false; position = 0; duration = 0; file = nil; pausedPos = 0
        setSleep(0)
        timer?.invalidate()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UserDefaults.standard.removeObject(forKey: "music_queue")
    }

    // MARK: sleep timer

    func setSleep(_ minutes: Int) {
        sleepTask?.cancel()
        guard minutes > 0 else { sleepAt = nil; return }
        sleepAt = Date().addingTimeInterval(Double(minutes) * 60)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.pause(); OnlinePlayer.shared.pause(); self?.sleepAt = nil
        }
    }

    // MARK: timer / persistence / lock screen

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playing else { return }
                self.position = self.currentPosition()
                self.watchdog()
            }
        }
    }

    func saveState() {
        let d: [String: Any] = ["ids": queue.map { String($0.id) }, "index": index, "pos": currentPosition(),
                                "base": base.map { String($0.id) }]
        UserDefaults.standard.set(d, forKey: "music_queue")
    }

    /// Puts the last queue back (paused) once the library is known.
    func restore(from songs: [Song]) {
        guard queue.isEmpty, let d = UserDefaults.standard.dictionary(forKey: "music_queue"),
              let ids = d["ids"] as? [String] else { return }
        let by = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seenQ = Set<Int64>()
        let q = ids.compactMap { Int64($0).flatMap { by[$0] } }.filter { seenQ.insert($0.id).inserted }
        guard !q.isEmpty else { return }
        queue = q
        base = ((d["base"] as? [String]) ?? []).compactMap { Int64($0).flatMap { by[$0] } }
        let i = min(max(d["index"] as? Int ?? 0, 0), q.count - 1)
        load(i, at: d["pos"] as? Double ?? 0, autoplay: false)
    }

    private func loadArtworkForLockScreen(_ s: Song) {
        Task {
            if let img = await ArtStore.shared.load(s, px: 512), current?.id == s.id {
                artwork = Self.makeArtwork(img)
                updateNowPlaying()
            }
        }
    }

    /// Built outside the main actor: MediaPlayer calls the image closure on a background queue.
    private nonisolated static func makeArtwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }

    private func updateNowPlaying() {
        guard !OnlinePlayer.shared.active, let s = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: s.title, MPMediaItemPropertyArtist: s.artist,
            MPMediaItemPropertyAlbumTitle: s.album, MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentPosition(),
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in if OnlinePlayer.shared.active { OnlinePlayer.shared.resume() } else { self?.play() } }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in if OnlinePlayer.shared.active { OnlinePlayer.shared.pause() } else { self?.pause() } }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in if OnlinePlayer.shared.active { OnlinePlayer.shared.toggle() } else { self?.toggle() } }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in if OnlinePlayer.shared.active { OnlinePlayer.shared.next() } else { self?.next() } }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in if OnlinePlayer.shared.active { OnlinePlayer.shared.prev() } else { self?.prev() } }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { let t = e.positionTime; Task { @MainActor in if OnlinePlayer.shared.active { OnlinePlayer.shared.seek(to: t) } else { self?.seek(to: t) } } }
            return .success
        }
    }
}
