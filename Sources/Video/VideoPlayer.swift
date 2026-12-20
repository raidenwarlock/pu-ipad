import SwiftUI
import AVFoundation
import AVKit
import MediaPlayer
import Combine
import UIKit

// MARK: - small value types

struct PlayerOverlay: Equatable {
    var serial: Int
    var icon: String?
    var text: String
    var hold: Bool
}

struct PlayerFlash: Equatable {
    var serial: Int
    var icon: String
}

struct PlayerAspect {
    let name: String
    let kind: Int          // 0 fit, 1 stretch, 2 zoom to fill, 3 fixed ratio
    let ratio: CGFloat
}

let playerAspects: [PlayerAspect] = [
    PlayerAspect(name: "Fit", kind: 0, ratio: 0),
    PlayerAspect(name: "Stretch", kind: 1, ratio: 0),
    PlayerAspect(name: "Zoom to fill", kind: 2, ratio: 0),
    PlayerAspect(name: "16:9", kind: 3, ratio: 16.0 / 9.0),
    PlayerAspect(name: "4:3", kind: 3, ratio: 4.0 / 3.0),
    PlayerAspect(name: "21:9", kind: 3, ratio: 21.0 / 9.0),
]

let playerSpeeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

// MARK: - the device volume (iOS only lets an app set it through a hidden volume slider)

@MainActor
final class PlayerSystemVolume {
    static let shared = PlayerSystemVolume()
    private var volumeView: MPVolumeView?

    func attach(to host: UIView) {
        volumeView?.removeFromSuperview()
        let v = MPVolumeView(frame: CGRect(x: -3000, y: -3000, width: 10, height: 10))
        v.alpha = 0.01
        host.addSubview(v)
        volumeView = v
    }

    private var slider: UISlider? {
        guard let v = volumeView else { return nil }
        for sub in v.subviews {
            if let s = sub as? UISlider { return s }
        }
        return nil
    }

    func get() -> Float { AVAudioSession.sharedInstance().outputVolume }

    func set(_ value: Float) {
        guard let s = slider else { return }
        s.value = min(max(value, 0), 1)
    }
}

// MARK: - delegates

final class PlayerLegibleDelegate: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    var onText: (@Sendable (String) -> Void)?

    func legibleOutput(_ output: AVPlayerItemLegibleOutput,
                       didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers nativeSamples: [Any],
                       forItemTime itemTime: CMTime) {
        var parts: [String] = []
        for s in strings {
            let t: String = s.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { parts.append(t) }
        }
        onText?(parts.joined(separator: "\n"))
    }
}

final class PlayerPipDelegate: NSObject, AVPictureInPictureControllerDelegate {
    var onChange: (@Sendable (Bool) -> Void)?
    /// When the floating video was tapped to come back full size.
    var restoredAt: Date? = nil

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        onChange?(true)
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        onChange?(false)
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        restoredAt = Date()
        completionHandler(true)
    }
}

final class PlayerSamplePipDelegate: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    weak var engine: MKVEngine?

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        if playing { engine?.play() } else { engine?.pause() }
    }
    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        let d: Int64 = engine?.durationNs ?? 0
        return CMTimeRange(start: .zero, duration: CMTime(value: d, timescale: 1_000_000_000))
    }
    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        return !(engine?.wantsPlay ?? false)
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) { }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        if let e = engine {
            let d: Int64 = Int64(skipInterval.seconds * 1000)
            e.seek(ms: e.currentMs + d)
        }
        completionHandler()
    }
}

enum PlayerSubLoader {
    static func load(bookmark: Data, fallbackName: String?) -> ExtSub? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        let ok: Bool = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count <= 8_000_000 else { return nil }
        let cues: [SubCue] = SubParser.parse(SubParser.decode(data))
        if cues.isEmpty { return nil }
        return ExtSub(uri: url.absoluteString, name: fallbackName ?? url.lastPathComponent, cues: cues)
    }
}

// MARK: - the player's brain

/// How long the "up next" fill takes before the next video starts by itself.
let kAutoNextSeconds: Double = 5

@MainActor
final class PlayerModel: ObservableObject {
    // what the screen shows
    @Published var hud = true
    @Published var hudBump = 0                     // restarts the auto-hide timer
    @Published var locked = false
    @Published var isPlaying = false
    @Published var buffering = false
    @Published var title = ""
    @Published var pos: Int64 = 0
    @Published var dur: Int64 = 0
    @Published var scrub: Double? = nil
    @Published var ratio: CGFloat = 0
    @Published var aspectIdx = 0
    @Published var zoom: CGFloat = 1               // two-finger resize
    @Published var panX: CGFloat = 0
    @Published var panY: CGFloat = 0
    @Published var speedIdx = 2
    @Published var looping = false
    @Published var muted = false
    @Published var overlay: PlayerOverlay? = nil
    @Published var flash: PlayerFlash? = nil
    @Published var brightness: Double = 0.5
    @Published var volume: Double = 1
    @Published var capStyle = CaptionStyle()
    @Published var showTracks = false
    @Published var showIntro = false
    /// the queue is a list of network channels: shows the channel list button
    @Published var isNetList = false
    @Published var showChannels = false
    @Published var syncTarget: SyncTarget? = nil
    @Published var showCap = false
    @Published var showSubPicker = false
    @Published var showSubSearch = false
    @Published var showAudioPicker = false
    @Published var showAudioSearch = false
    let ext = ExtAudio()
    @Published var introStart: Int64? = nil
    @Published var introEnd: Int64? = nil
    @Published var introActive = false
    @Published var outroStart: Int64? = nil
    @Published var outroEnd: Int64? = nil
    @Published var outroActive = false
    @Published var suggestResult = VideoSuggestResult()
    @Published var showNext = false
    /// the suggestion that is filling up (it starts when the fill is full); nil when nothing is counting down
    @Published var autoNextId: String? = nil
    /// the next video of the play list when it isn't among the suggestions
    @Published var nextPick: VideoSuggestion? = nil
    private var autoTask: Task<Void, Never>? = nil
    private var legibleOut: AVPlayerItemLegibleOutput? = nil
    private var legibleSeen = false
    @Published var embeddedText = ""
    @Published var hasPrev = false
    @Published var hasNext = false
    @Published var inPip = false {
        didSet {
            if inPip { hud = false; zoom = 1; panX = 0; panY = 0; overlay = nil }
            else { hud = true; hudBump += 1 }
        }
    }
    @Published var alertTitle: String? = nil
    @Published var alertText = ""
    @Published var audioChoices: [TrackChoice] = []
    @Published var textChoices: [TrackChoice] = []
    @Published var audioOff = false
    @Published var textOff = true

    let player = AVPlayer()
    let sampleLayer = AVSampleBufferDisplayLayer()      // picture of the MKV engine
    @Published var useSampleLayer = false
    let upscaler = Upscaler()
    @Published var showUpscale = false
    var engine: MKVEngine? = nil
    let sub = SubState()
    /// Caption box in the gesture view's coordinates (so a finger on it drags / resizes the caption).
    var captionRect: CGRect? = nil

    // playlist
    private var items: [PlayItem] = []
    private var library: [Video] = []
    private var suggestTask: Task<Void, Never>? = nil
    private(set) var index = 0
    var currentIndex: Int { index }
    private var generation = 0
    private var itemKey = ""
    private var started = false
    private var finished = false
    private var ended = false
    var isEnded: Bool { ended }
    private var accessURL: URL? = nil

    // observers
    private var bag = Set<AnyCancellable>()
    private var itemBag = Set<AnyCancellable>()
    private let legibleDelegate = PlayerLegibleDelegate()

    // tracks
    private var audioGroup: AVMediaSelectionGroup? = nil
    private var textGroup: AVMediaSelectionGroup? = nil
    private var audioOptions: [AVMediaSelectionOption] = []
    private var textOptions: [AVMediaSelectionOption] = []
    private var autoKey = ""
    private var subReady = false
    private var tracksReady = false

    // levels
    private var initialBrightness: CGFloat = 0.5
    private var brightnessTouched = false
    private var volumeTouched = false
    private var levelItem: PlayItem? = nil

    // window
    private var prevIdle = false
    private var orientationMode = 0
    private var serial = 0

    // picture in picture
    private var pipController: AVPictureInPictureController? = nil
    private var samplePip: AVPictureInPictureController? = nil
    private let pipDelegate = PlayerPipDelegate()
    private let samplePipDelegate = PlayerSamplePipDelegate()
    private var activePip: AVPictureInPictureController? { return useSampleLayer ? samplePip : pipController }
    private var hasMedia: Bool { return player.currentItem != nil || engine != nil }

    // MARK: start / stop

    func start(_ request: PlayRequest) {
        if started { return }
        started = true
        items = request.items
        isNetList = request.items.count > 1 && request.items.allSatisfy { $0.key.hasPrefix("net:") }
        library = request.library
        index = min(max(request.start, 0), max(items.count - 1, 0))
        initialBrightness = UIScreen.main.brightness
        brightness = Double(initialBrightness)
        prevIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        capStyle = CaptionPrefs.load()

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        volume = Double(PlayerSystemVolume.shared.get())

        player.actionAtItemEnd = .none
        player.allowsExternalPlayback = true
        ext.bind(ExtAudio.Clock(
            timeMs: { [weak self] in self?.currentMs() ?? 0 },
            playing: { [weak self] in (self?.isPlaying ?? false) && !(self?.buffering ?? false) },
            rate: { [weak self] in
                guard let s = self else { return 1 }
                return Float(playerSpeeds[s.speedIdx])
            }))
        ext.onChange = { [weak self] in
            self?.applyMute()
            self?.saveAudioState()
            self?.objectWillChange.send()
        }
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] st in
                guard let self = self, self.engine == nil else { return }
                self.isPlaying = (st == .playing)
                self.buffering = (st == .waitingToPlayAtSpecifiedRate)
            }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.didBackground() }
            .store(in: &bag)

        legibleDelegate.onText = { [weak self] text in
            Task { @MainActor in
                guard let self = self else { return }
                if !text.isEmpty {
                    self.legibleSeen = true
                    self.legibleOut?.suppressesPlayerRendering = true
                }
                // embedded subtitles can be delayed (not shown earlier than the player hands them over)
                let d: Int64 = max(self.sub.embOffsetMs, 0)
                if d == 0 { self.embeddedText = text }
                else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Double(d) / 1000) { [weak self] in self?.embeddedText = text }
                }
            }
        }
        pipDelegate.onChange = { [weak self] on in
            Task { @MainActor in self?.pipChanged(on) }
        }
        NotificationCenter.default.publisher(for: UIScene.didActivateNotification)
            .sink { [weak self] n in self?.sceneActivated(n.object as? UIWindowScene) }
            .store(in: &bag)

        if items.isEmpty {
            alertTitle = "Nothing to play"
            alertText = ""
            return
        }
        load(index)
    }

    func shutdown() {
        if finished { return }
        finished = true
        if !started { return }
        savePosition()
        if let it = levelItem { saveLevels(it) }
        ext.clear(silent: true)
        upscaler.stop()
        player.pause()
        player.replaceCurrentItem(with: nil)
        closeEngine()
        itemBag.removeAll()
        bag.removeAll()
        endAccess()
        suggestTask?.cancel()
        if activePip?.isPictureInPictureActive == true { activePip?.stopPictureInPicture() }
        UIScreen.main.brightness = initialBrightness
        UIApplication.shared.isIdleTimerDisabled = prevIdle
        requestOrientation(.all)
    }

    private var pipStartedAt: Date = .distantPast

    private func pipChanged(_ on: Bool) {
        inPip = on
        guard on else { return }
        pipStartedAt = Date()
        // Started with the video window in front: show the app's main window so the app can be used while the video floats.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self = self, self.inPip else { return }
            if self.videoSceneActive() { WidgetRoute.showMainWindow() }
        }
    }

    private func videoSceneActive() -> Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .contains { $0.title == "Video" && $0.activationState == .foregroundActive }
    }

    /// The video window came to the front while the video floats. If that wasn't a tap on the floating video and no
    /// widget or link asked for it, the app was just launched, so show the main window instead.
    private func sceneActivated(_ sc: UIWindowScene?) {
        guard inPip, let sc = sc, sc.title == "Video" else { return }
        if Date().timeIntervalSince(pipStartedAt) < 2 { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self = self, self.inPip, self.videoSceneActive() else { return }
            if let r = self.pipDelegate.restoredAt, Date().timeIntervalSince(r) < 4 { return }
            if WidgetRoute.recent { return }
            WidgetRoute.showMainWindow()
        }
    }

    private func didBackground() {
        savePosition()
        if let it = levelItem { saveLevels(it) }
        // with picture-in-picture available the system shrinks the video; otherwise stop it (like leaving the page on Android)
        if activePip?.isPictureInPictureActive == true { return }
        if AVPictureInPictureController.isPictureInPictureSupported() { return }
        pausePlayback()
    }

    private func closeEngine() {
        if let e = engine {
            upscaler.bind(engine: nil)
            e.close()
            engine = nil
        }
        samplePipDelegate.engine = nil
    }

    // MARK: loading an item

    private func load(_ i: Int) {
        guard items.indices.contains(i) else { return }
        if hasMedia { savePosition() }
        if let old = levelItem { saveLevels(old) }
        generation += 1
        let gen: Int = generation
        endAccess()
        itemBag.removeAll()
        closeEngine()
        useSampleLayer = false
        index = i
        let item: PlayItem = items[i]
        title = item.title
        itemKey = item.key
        hasPrev = i > 0
        hasNext = i < items.count - 1
        ended = false
        pos = 0
        dur = 0
        scrub = nil
        ratio = 0
        embeddedText = ""
        sub.embOffsetMs = 0
        ext.clear(silent: true)
        introStart = nil
        introEnd = nil
        introActive = false
        outroStart = nil
        outroEnd = nil
        outroActive = false
        showIntro = false
        syncTarget = nil
        legibleSeen = false
        audioChoices = []
        textChoices = []
        audioGroup = nil
        textGroup = nil
        audioOptions = []
        textOptions = []
        audioOff = false
        textOff = true
        tracksReady = false
        subReady = false
        applyMute()

        let url: URL = resolveURL(item)
        if !item.key.hasPrefix("net:") { VideoHistory.record(uri: item.key, title: item.title, bookmark: item.bookmark) }
        switchLevels(to: item)

        if url.isFileURL && MKVProbe.isMatroska(url) {
            loadMatroska(item: item, url: url, gen: gen)
            return
        }

        let pItem: AVPlayerItem
        if !item.headers.isEmpty && !url.isFileURL {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": item.headers])
            pItem = AVPlayerItem(asset: asset)
        } else {
            pItem = AVPlayerItem(url: url)
        }
        pItem.preferredPeakBitRate = 0                  // never cap the quality
        pItem.preferredMaximumResolution = .zero
        if !url.isFileURL {
            pItem.preferredForwardBufferDuration = 20   // a longer cushion for streams = fewer stalls
            pItem.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        }
        player.automaticallyWaitsToMinimizeStalling = true
        let out = AVPlayerItemLegibleOutput(mediaSubtypesForNativeRepresentation: [])
        out.suppressesPlayerRendering = true
        out.setDelegate(legibleDelegate, queue: DispatchQueue.main)
        pItem.add(out)
        legibleOut = out

        pItem.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] st in
                guard let self = self else { return }
                if st == .failed {
                    self.alertTitle = "Can't play this video"
                    self.alertText = pItem.error?.localizedDescription ?? ""
                } else if st == .readyToPlay {
                    let d: Int64 = self.itemDurationMs()
                    if d > 0 { self.dur = d }
                }
            }
            .store(in: &itemBag)
        pItem.publisher(for: \.presentationSize)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in
                if size.width > 0 && size.height > 0 { self?.ratio = size.width / size.height }
            }
            .store(in: &itemBag)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: pItem)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.itemEnded() }
            .store(in: &itemBag)

        player.replaceCurrentItem(with: pItem)
        upscaler.bind(engine: nil)
        upscaler.setItem(pItem)
        let saved: Int64 = item.key.hasPrefix("net:") ? 0 : (PerVideo.get(item.key).positionMs ?? 0)      // streams start from the top
        if saved > 0 {
            pos = saved
            player.seek(to: cm(saved), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in self?.startPlayback() }
            }
        } else {
            startPlayback()
        }
        loadTracks(for: pItem, gen: gen)
        restoreExternalSub(for: item, gen: gen)
        restoreExternalAudio(for: item, gen: gen)
        loadIntro(for: item, pItem: pItem, gen: gen)
        loadOutro(for: item, pItem: pItem, gen: gen)
        refreshSuggestions(for: item, gen: gen)
    }

    // MARK: MKV (our own engine)

    private func loadMatroska(item: PlayItem, url: URL, gen: Int) {
        player.pause()
        player.replaceCurrentItem(with: nil)
        legibleOut = nil
        let eng: MKVEngine
        do {
            eng = try MKVEngine.open(url: url, layer: sampleLayer)
        } catch {
            alertTitle = "Can't play this video"
            if let e = error as? MKVError { alertText = e.message } else { alertText = error.localizedDescription }
            return
        }
        engine = eng
        samplePipDelegate.engine = eng
        useSampleLayer = true
        dur = eng.durationMs
        if eng.displayRatio > 0 { ratio = eng.displayRatio }
        eng.onState = { [weak self, weak eng] playing, buffering in
            Task { @MainActor in
                guard let self = self, let eng = eng, self.engine === eng else { return }
                self.isPlaying = playing
                self.buffering = buffering
                self.samplePip?.invalidatePlaybackState()
            }
        }
        eng.onEnded = { [weak self, weak eng] in
            Task { @MainActor in
                guard let self = self, let eng = eng, self.engine === eng else { return }
                self.itemEnded()
            }
        }
        eng.onFailure = { [weak self, weak eng] text in
            Task { @MainActor in
                guard let self = self, let eng = eng, self.engine === eng else { return }
                self.alertTitle = "Can't play this video"
                self.alertText = text
            }
        }
        eng.onSubtitle = { [weak self, weak eng] text in
            Task { @MainActor in
                guard let self = self, let eng = eng, self.engine === eng else { return }
                if self.sub.ext != nil && self.sub.extOn { return }
                self.embeddedText = text
            }
        }
        eng.onNotice = { [weak self, weak eng] text in
            Task { @MainActor in
                guard let self = self, let eng = eng, self.engine === eng else { return }
                self.setOverlay(nil, text)
            }
        }
        upscaler.setItem(nil)
        upscaler.bind(engine: eng)
        applyMute()
        eng.setRate(Float(playerSpeeds[speedIdx]))
        tracksReady = true
        refreshChoices()
        let saved: Int64 = PerVideo.get(item.key).positionMs ?? 0
        pos = saved
        eng.start(atMs: saved, play: true)
        restoreExternalSub(for: item, gen: gen)
        restoreExternalAudio(for: item, gen: gen)
        loadIntro(for: item, pItem: nil, gen: gen)
        loadOutro(for: item, pItem: nil, gen: gen)
        refreshSuggestions(for: item, gen: gen)
        applySubPref()
    }

    // MARK: watch next

    private func refreshSuggestions(for item: PlayItem, gen: Int) {
        suggestTask?.cancel()
        cancelAutoNext()
        nextPick = nil
        suggestResult = VideoSuggestResult()
        showNext = false
        guard item.key.hasPrefix("lib:") else { return }
        let rel = String(item.key.dropFirst(4))
        guard let cur = library.first(where: { $0.rel == rel }) else { return }
        let lib = library
        suggestTask = Task { [weak self] in
            let r = await VideoSuggest.compute(current: cur, library: lib)
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            self.suggestResult = r
        }
    }

    // MARK: network channel list

    /// (queue index, title) of the channels that match the search words.
    func channelRows(_ q: String) -> [(Int, String)] {
        let words: [String] = q.lowercased().split(separator: " ").map(String.init)
        var out: [(Int, String)] = []
        for (i, it) in items.enumerated() {
            if words.isEmpty || words.allSatisfy({ it.title.lowercased().contains($0) }) { out.append((i, it.title)) }
        }
        return out
    }

    func jump(_ i: Int) {
        guard items.indices.contains(i), i != index else { return }
        savePosition()
        load(i)
        hudBump += 1
    }

    // MARK: up next (the tray that fills up, then plays the next video)

    var trayItems: [VideoSuggestion] {
        if let p = nextPick { return [p] + suggestResult.items.filter { $0.id != p.id } }
        return suggestResult.items
    }
    var trayHeading: String { nextPick != nil ? "Up next" : suggestResult.heading }

    /// What should start by itself when this video ends: the next play-list entry, or the next episode.
    private func autoNextTarget() -> VideoSuggestion? {
        let r: VideoSuggestResult = suggestResult
        if hasNext, index + 1 < items.count {
            let k: String = items[index + 1].key
            guard k.hasPrefix("lib:") else { return nil }
            let rel: String = String(k.dropFirst(4))
            if let s = r.items.first(where: { $0.video.rel == rel }) { return s }
            guard let v = library.first(where: { $0.rel == rel }) else { return nil }
            let s = VideoSuggestion(video: v, label: "", progress: 0, leftMs: 0)
            nextPick = s
            return s
        }
        if r.isSeries { return r.items.first }
        return nil
    }

    private func startAutoNext(_ s: VideoSuggestion) {
        autoTask?.cancel()
        autoNextId = s.id
        let gen: Int = generation
        autoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(kAutoNextSeconds * 1_000_000_000))
            guard let self = self, !Task.isCancelled, self.generation == gen, self.autoNextId == s.id else { return }
            self.activateSuggestion(s)
        }
    }

    func cancelAutoNext() {
        autoTask?.cancel()
        autoTask = nil
        autoNextId = nil
    }

    /// Tapping a card: cancels the fill if it is filling, otherwise plays it.
    func tapSuggestion(_ s: VideoSuggestion) {
        if autoNextId == s.id { cancelAutoNext() }
        else { activateSuggestion(s) }
    }

    func dismissNext() {
        cancelAutoNext()
        showNext = false
        hudBump += 1
    }

    private func activateSuggestion(_ s: VideoSuggestion) {
        cancelAutoNext()
        if hasNext, index + 1 < items.count, items[index + 1].key == "lib:" + s.video.rel {
            showNext = false
            load(index + 1)          // keeps the play list
        } else {
            playSuggestion(s)
        }
    }

    func playSuggestion(_ s: VideoSuggestion) {
        cancelAutoNext()
        showNext = false
        let r = suggestResult
        if r.isSeries, let i = r.playlist.firstIndex(where: { $0.rel == s.video.rel }) {
            items = r.playlist.map { PlayItem(video: $0) }      // prev / next now follow the episodes
            load(i)
        } else {
            items = [PlayItem(video: s.video)]
            load(0)
        }
    }

    private func startPlayback() {
        ended = false
        player.defaultRate = Float(playerSpeeds[speedIdx])
        player.play()
    }

    private func resolveURL(_ item: PlayItem) -> URL {
        var url: URL = item.url
        if let bm = item.bookmark {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: bm, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) { url = u }
        }
        if item.scoped || item.bookmark != nil {
            if url.startAccessingSecurityScopedResource() { accessURL = url }
        }
        return url
    }

    private func endAccess() {
        accessURL?.stopAccessingSecurityScopedResource()
        accessURL = nil
    }

    private func itemEnded() {
        if looping {
            if let e = engine {
                e.seek(ms: 0)
                e.play()
            } else {
                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor in self?.player.play() }
                }
            }
        } else if let t = autoNextTarget() {
            // show the tray with the next video; its fill runs out, then that video starts (a tap cancels it)
            savePosition()
            pausePlayback()
            ended = true
            hud = true
            hudBump += 1
            showNext = true
            startAutoNext(t)
        } else if hasNext {
            savePosition()
            load(index + 1)
        } else {
            pausePlayback()
            ended = true
            hud = true
            hudBump += 1
            if !suggestResult.items.isEmpty { showNext = true }
        }
    }

    func next() { if index + 1 < items.count { load(index + 1) } }
    func prev() { if index > 0 { load(index - 1) } }

    // MARK: position / seeking

    func cm(_ ms: Int64) -> CMTime { CMTime(value: ms, timescale: 1000) }

    func currentMs() -> Int64 {
        if let e = engine { return e.currentMs }
        let s: Double = player.currentTime().seconds
        return s.isFinite ? Int64(max(s, 0) * 1000) : 0
    }

    func itemDurationMs() -> Int64 {
        if let e = engine { return e.durationMs }
        guard let d = player.currentItem?.duration, d.isNumeric else { return 0 }
        let s: Double = d.seconds
        return s.isFinite && s > 0 ? Int64(s * 1000) : 0
    }

    /// Fresh duration (0 = not known yet).
    func durationNow() -> Int64 {
        let d: Int64 = itemDurationMs()
        if d > 0 { dur = d }
        return d
    }

    func refreshPosition() {
        if scrub != nil { return }
        pos = currentMs()
        let d: Int64 = itemDurationMs()
        if d > 0 { dur = d }
    }

    var wantsPlay: Bool {
        if let e = engine { return e.wantsPlay }
        return player.timeControlStatus != .paused
    }

    func pausePlayback() {
        if let e = engine { e.pause() } else { player.pause() }
    }
    func resumePlayback() {
        if let e = engine { e.play() } else { player.play() }
    }

    func togglePlay() {
        if wantsPlay {
            pausePlayback()
        } else {
            if ended { seekExact(0) }
            ended = false
            resumePlayback()
        }
    }

    func seekExact(_ ms: Int64) {
        if let e = engine { e.seek(ms: ms); pos = ms; return }
        player.seek(to: cm(ms), toleranceBefore: .zero, toleranceAfter: .zero)
        pos = ms
    }

    /// Seeks while a finger is still dragging: a little slack keeps the frames following smoothly.
    func seekScrub(_ ms: Int64) {
        if let e = engine { e.seek(ms: ms); return }
        let tol: CMTime = CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: cm(ms), toleranceBefore: tol, toleranceAfter: tol)
    }

    func seekBy(_ delta: Int64) {
        let d: Int64 = itemDurationMs()
        let top: Int64 = d > 0 ? d : Int64.max
        let target: Int64 = min(max(currentMs() + delta, 0), top)
        seekExact(target)
        setOverlay(delta > 0 ? "forward.fill" : "backward.fill", delta > 0 ? "+10s" : "−10s")
    }

    func savePosition() {
        guard hasMedia, index < items.count else { return }
        let it: PlayItem = items[index]
        let d: Int64 = itemDurationMs()
        let p: Int64 = currentMs()
        if d > 0 { VideoHistory.updateProgress(uri: it.key, positionMs: p, durationMs: d) }
        let keep: Bool = d > 0 && p > 5_000 && p < d - 8_000
        PerVideo.update(it.key) { $0.positionMs = keep ? p : nil }
    }

    // MARK: overlay + flash

    func setOverlay(_ icon: String?, _ text: String, hold: Bool = false) {
        serial += 1
        overlay = PlayerOverlay(serial: serial, icon: icon, text: text, hold: hold)
    }

    func releaseOverlay() {
        guard var o = overlay else { return }
        serial += 1
        o.serial = serial
        o.hold = false
        overlay = o
    }

    func showFlash(_ icon: String) {
        serial += 1
        flash = PlayerFlash(serial: serial, icon: icon)
    }

    // MARK: buttons

    func cycleSpeed() {
        speedIdx = (speedIdx + 1) % playerSpeeds.count
        let r: Float = Float(playerSpeeds[speedIdx])
        if let e = engine {
            e.setRate(r)
        } else {
            player.defaultRate = r
            if player.timeControlStatus != .paused { player.rate = r }
        }
        hudBump += 1
    }

    func toggleLoop() { looping.toggle(); hudBump += 1 }

    func toggleMute() { muted.toggle(); applyMute(); hudBump += 1 }

    func applyMute() {
        let m: Bool = muted || audioOff || ext.active
        player.isMuted = m
        engine?.setMuted(m)
        ext.setMuted(muted)
    }

    func cycleAspect() {
        aspectIdx = (aspectIdx + 1) % playerAspects.count
        zoom = 1; panX = 0; panY = 0
        setOverlay(nil, playerAspects[aspectIdx].name)
        hudBump += 1
    }

    func rotateTapped() {
        setOverlay("rotate.left", cycleOrientation())
        hudBump += 1
    }

    private func cycleOrientation() -> String {
        orientationMode = (orientationMode + 1) % 3
        if orientationMode == 1 { requestOrientation(.landscape); return "Landscape" }
        if orientationMode == 2 { requestOrientation(.portrait); return "Portrait" }
        requestOrientation(.all)
        return "Auto-rotate"
    }

    private func requestOrientation(_ mask: UIInterfaceOrientationMask) {
        var scene: UIWindowScene? = nil
        for s in UIApplication.shared.connectedScenes {
            if let ws = s as? UIWindowScene { scene = ws; break }
        }
        guard let sc = scene else { return }
        sc.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { [weak self] _ in
            Task { @MainActor in self?.setOverlay("rotate.left", "Rotation isn't available in this window") }
        }
    }

    func saveCaption() { CaptionPrefs.save(capStyle) }

    // MARK: brightness / volume

    func setBrightness(_ b: Double) {
        brightness = min(max(b, 0.01), 1)
        brightnessTouched = true
        UIScreen.main.brightness = CGFloat(brightness)
    }

    func setVolume(_ v: Double) {
        volume = min(max(v, 0), 1)
        volumeTouched = true
        PlayerSystemVolume.shared.set(Float(volume))
    }

    /// Saves the levels of the video that was playing, then applies the next one's (or the device's own, if new).
    private func switchLevels(to item: PlayItem) {
        levelItem = item
        let d: PerVideoData = PerVideo.get(item.key)
        if let b = d.brightness {
            brightness = min(max(b, 0.01), 1)
            UIScreen.main.brightness = CGFloat(brightness)
            brightnessTouched = true
        } else {
            UIScreen.main.brightness = initialBrightness
            brightness = Double(initialBrightness)
            brightnessTouched = false
        }
        if let v = d.volume {
            volume = min(max(v, 0), 1)
            PlayerSystemVolume.shared.set(Float(volume))
            volumeTouched = true
        } else {
            volume = Double(PlayerSystemVolume.shared.get())
            volumeTouched = false
        }
    }

    private func saveLevels(_ item: PlayItem) {
        let b: Double? = brightnessTouched ? Double(UIScreen.main.brightness) : nil
        let v: Double? = volumeTouched ? volume : nil
        if b == nil && v == nil { return }
        PerVideo.update(item.key) { d in
            if let b = b { d.brightness = b }
            if let v = v { d.volume = v }
        }
    }

    // MARK: picture in picture

    func attachLayer(_ layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let c = AVPictureInPictureController(playerLayer: layer)
        c?.delegate = pipDelegate
        c?.canStartPictureInPictureAutomaticallyFromInline = true
        pipController = c
    }

    func attachSampleLayer() {
        guard samplePip == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let src = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: sampleLayer, playbackDelegate: samplePipDelegate)
        let c = AVPictureInPictureController(contentSource: src)
        c.delegate = pipDelegate
        c.canStartPictureInPictureAutomaticallyFromInline = true
        samplePip = c
    }

    func enterPip() {
        guard AVPictureInPictureController.isPictureInPictureSupported(), let c = activePip else {
            setOverlay(nil, "Picture-in-picture isn't available on this device")
            return
        }
        if c.isPictureInPicturePossible { c.startPictureInPicture() }
        else { setOverlay(nil, "Picture-in-picture isn't ready yet") }
    }

    func stopPip() {
        if activePip?.isPictureInPictureActive == true { activePip?.stopPictureInPicture() }
    }

    // MARK: audio / subtitle tracks

    static func subPref() -> Bool? {
        let d = UserDefaults.standard
        return d.object(forKey: "video_sub_on") == nil ? nil : d.bool(forKey: "video_sub_on")
    }
    static func setSubPref(_ on: Bool) { UserDefaults.standard.set(on, forKey: "video_sub_on") }

    private func loadTracks(for item: AVPlayerItem, gen: Int) {
        Task { @MainActor in
            let asset: AVAsset = item.asset
            let aud: AVMediaSelectionGroup? = try? await asset.loadMediaSelectionGroup(for: .audible)
            let leg: AVMediaSelectionGroup? = try? await asset.loadMediaSelectionGroup(for: .legible)
            if gen != self.generation { return }
            self.audioGroup = aud
            self.textGroup = leg
            if let g = aud { self.audioOptions = AVMediaSelectionGroup.playableMediaSelectionOptions(from: g.options) }
            else { self.audioOptions = [] }
            if let g = leg { self.textOptions = AVMediaSelectionGroup.playableMediaSelectionOptions(from: g.options) }
            else { self.textOptions = [] }
            self.tracksReady = true
            self.refreshChoices()
            if self.sub.ext != nil && self.sub.extOn { self.disableText(true) }
            self.applySubPref()
        }
    }

    private func optionLabel(_ o: AVMediaSelectionOption, _ n: Int) -> String {
        let name: String = o.displayName
        return name.isEmpty ? "Track \(n + 1)" : name
    }

    private func refreshChoices() {
        if let e = engine {
            audioChoices = e.audioChoices()
            textChoices = e.subChoices()
            textOff = e.activeSubNumber == nil
            return
        }
        guard let item = player.currentItem else { return }
        let sel: AVMediaSelection = item.currentMediaSelection
        if let g = audioGroup {
            let chosen: AVMediaSelectionOption? = sel.selectedMediaOption(in: g)
            var out: [TrackChoice] = []
            for (i, o) in audioOptions.enumerated() {
                out.append(TrackChoice(id: i, label: optionLabel(o, i), selected: chosen != nil && chosen == o))
            }
            audioChoices = out
        } else {
            audioChoices = []
        }
        if let g = textGroup {
            let chosen: AVMediaSelectionOption? = sel.selectedMediaOption(in: g)
            var out: [TrackChoice] = []
            for (i, o) in textOptions.enumerated() {
                out.append(TrackChoice(id: i, label: optionLabel(o, i), selected: chosen != nil && chosen == o))
            }
            textChoices = out
            textOff = (chosen == nil)
        } else {
            textChoices = []
            textOff = true
        }
    }

    func setAudioOff() {
        audioOff = true
        applyMute()
        hudBump += 1
    }

    func selectAudio(_ i: Int) {
        if let e = engine {
            e.selectAudio(index: i)
            audioOff = false
            applyMute()
            refreshChoices()
            rememberAudio()
            hudBump += 1
            return
        }
        guard let item = player.currentItem, let g = audioGroup, audioOptions.indices.contains(i) else { return }
        item.select(audioOptions[i], in: g)
        audioOff = false
        if ext.active { ext.clear() }          // picking one of the video's own tracks switches the added audio off
        applyMute()
        refreshChoices()
        rememberAudio()
        hudBump += 1
    }

    func disableText(_ off: Bool) {
        if let e = engine {
            if off {
                e.selectSubtitle(index: nil)
                if !(sub.ext != nil && sub.extOn) { embeddedText = "" }
            } else if let i = e.preferredSubIndex() {
                e.selectSubtitle(index: i)
            }
            refreshChoices()
            return
        }
        guard let item = player.currentItem, let g = textGroup else { return }
        if off {
            if g.allowsEmptySelection { item.select(nil, in: g) }
        } else {
            item.selectMediaOptionAutomatically(in: g)
        }
        refreshChoices()
    }

    func setTextOff(remember: Bool = true) {
        disableText(true)
        if remember { rememberText(off: true) }
        hudBump += 1
    }

    func selectText(_ i: Int) {
        if let e = engine {
            e.selectSubtitle(index: i)
            refreshChoices()
            rememberText(off: false)
            hudBump += 1
            return
        }
        guard let item = player.currentItem, let g = textGroup, textOptions.indices.contains(i) else { return }
        item.select(textOptions[i], in: g)
        refreshChoices()
        rememberText(off: false)
        hudBump += 1
        watchLegible()
    }

    /// If the picture-drawn captions never arrive, let the system draw them instead.
    private func watchLegible() {
        let g: Int = generation
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if g != self.generation || self.legibleSeen || self.textOff { return }
            if self.sub.ext != nil && self.sub.extOn { return }
            self.legibleOut?.suppressesPlayerRendering = false
        }
    }

    // MARK: skip intro

    private func loadIntro(for item: PlayItem, pItem: AVPlayerItem?, gen: Int) {
        let d: PerVideoData = PerVideo.get(item.key)
        if let s = d.introStartMs, let e = d.introEndMs, e > s {
            introStart = s; introEnd = e
            return
        }
        if let ep = VideoNaming.episode(item.title), let w = IntroStore.get(ep.show) {
            introStart = w.0; introEnd = w.1
            return
        }
        Task { @MainActor in
            func looksLikeIntro(_ name: String) -> Bool {
                let low: String = name.lowercased()
                return low.contains("intro") || low.contains("opening") || low == "op" || low.hasPrefix("op ") || low.contains("title sequence")
            }
            if let eng = self.engine, pItem == nil {
                for c in eng.chapters where looksLikeIntro(c.title) {
                    let s: Int64 = c.startNs / 1_000_000
                    let e: Int64 = c.endNs / 1_000_000
                    if gen == self.generation && e > s {
                        self.introStart = s
                        self.introEnd = e
                    }
                    return
                }
            }
            if let pItem = pItem {
                let asset: AVAsset = pItem.asset
                guard let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["en"]) else { return }
                for g in groups {
                    var name = ""
                    for md in g.items where md.identifier == .commonIdentifierTitle {
                        if let t = try? await md.load(.stringValue) { name = t }
                    }
                    if looksLikeIntro(name) {
                        let s: Int64 = Int64(max(g.timeRange.start.seconds, 0) * 1000)
                        let e: Int64 = Int64(max(g.timeRange.end.seconds, 0) * 1000)
                        if gen == self.generation && e > s {
                            self.introStart = s
                            self.introEnd = e
                        }
                        return
                    }
                }
            }
            // nothing in the file: ask the internet once per video
            guard IntroOnline.enabled, gen == self.generation, PerVideo.get(item.key).introTried != true else { return }
            let t: String = item.title
            let dur: Int64 = max(self.itemDurationMs(), self.dur)
            let found: (Int64, Int64)? = await IntroOnline.find(title: t, durationMs: dur)
            if gen != self.generation { return }
            PerVideo.update(item.key) { d in
                d.introTried = true
                if let f = found { d.introStartMs = f.0; d.introEndMs = f.1 }
            }
            if let f = found { self.introStart = f.0; self.introEnd = f.1 }
        }
    }

    // MARK: skip outro (end credits)

    private func loadOutro(for item: PlayItem, pItem: AVPlayerItem?, gen: Int) {
        let d0: PerVideoData = PerVideo.get(item.key)
        if let s = d0.outroStartMs {
            outroStart = s; outroEnd = d0.outroEndMs
            return
        }
        Task { @MainActor in
            func looksLikeOutro(_ name: String) -> Bool {
                let low: String = name.lowercased()
                if low.contains("opening") { return false }
                return low.contains("outro") || low.contains("credits") || low.contains("closing")
                    || low == "ending" || low.hasPrefix("ending ") || low == "ed" || low.hasPrefix("ed ")
            }
            // the picture's length is needed to know whether a window runs to the very end
            var total: Int64 = 0
            for _ in 0..<24 {
                total = max(self.itemDurationMs(), 0)
                if total > 0 || gen != self.generation { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            if gen != self.generation { return }
            func window(_ s: Int64, _ e: Int64) -> (Int64, Int64?) {
                return (s, (total > 0 && e >= total - 3000) ? nil : e)
            }
            if let eng = self.engine, pItem == nil {
                for c in eng.chapters where looksLikeOutro(c.title) {
                    let s: Int64 = c.startNs / 1_000_000
                    let e: Int64 = c.endNs / 1_000_000
                    if s > 0 && e > s {
                        let w = window(s, e)
                        self.outroStart = w.0
                        self.outroEnd = w.1
                    }
                    return
                }
            }
            if let pItem = pItem {
                if let groups = try? await pItem.asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["en"]) {
                    for g in groups {
                        var name = ""
                        for md in g.items where md.identifier == .commonIdentifierTitle {
                            if let t = try? await md.load(.stringValue) { name = t }
                        }
                        if looksLikeOutro(name) {
                            let s: Int64 = Int64(max(g.timeRange.start.seconds, 0) * 1000)
                            let e: Int64 = Int64(max(g.timeRange.end.seconds, 0) * 1000)
                            if gen == self.generation && s > 0 && e > s {
                                let w = window(s, e)
                                self.outroStart = w.0
                                self.outroEnd = w.1
                            }
                            return
                        }
                    }
                }
            }
            if gen != self.generation { return }
            // same show, earlier episode: credits start this long before the end
            if total > 0, let ep = VideoNaming.episode(item.title), let tail = OutroStore.get(ep.show), tail < total {
                self.outroStart = total - tail
                self.outroEnd = nil
                return
            }
            guard IntroOnline.enabled, PerVideo.get(item.key).outroTried != true else { return }
            let found: (Int64, Int64?)? = await IntroOnline.findCredits(title: item.title, durationMs: total)
            if gen != self.generation { return }
            PerVideo.update(item.key) { d in
                d.outroTried = true
                if let f = found { d.outroStartMs = f.0; d.outroEndMs = f.1 }
            }
            if let f = found { self.outroStart = f.0; self.outroEnd = f.1 }
        }
    }

    /// Jump past the credits, or when they run to the end, finish the video (next episode / Watch Next).
    func skipOutro() {
        outroActive = false
        let d: Int64 = max(itemDurationMs(), dur)
        if let e = outroEnd, d <= 0 || e < d - 2500 {
            seekExact(e)
            hudBump += 1
            return
        }
        itemEnded()
    }

    func markOutroStart() {
        outroStart = currentMs()
        outroEnd = nil
        saveOutro()
        hudBump += 1
    }

    func clearOutro() {
        outroStart = nil
        outroEnd = nil
        outroActive = false
        saveOutro()
        hudBump += 1
    }

    private func saveOutro() {
        guard index < items.count else { return }
        let it: PlayItem = items[index]
        let s: Int64? = outroStart
        let e: Int64? = outroEnd
        PerVideo.update(it.key) { d in
            d.outroStartMs = s
            d.outroEndMs = e
            if s == nil { d.outroTried = true }
        }
        if let ep = VideoNaming.episode(it.title) {
            let total: Int64 = max(itemDurationMs(), dur)
            if let s = s, e == nil, total > s { OutroStore.set(ep.show, tailMs: total - s) }
            else if s == nil { OutroStore.remove(ep.show) }
        }
    }

    func skipIntro() {
        guard let e = introEnd else { return }
        introActive = false
        seekExact(e)
        hudBump += 1
    }

    func markIntroStart() {
        let p: Int64 = currentMs()
        introStart = p
        if let e = introEnd, e <= p { introEnd = nil }
        saveIntro()
        hudBump += 1
    }

    func markIntroEnd() {
        guard let s = introStart else { return }
        let p: Int64 = currentMs()
        if p <= s { return }
        introEnd = p
        saveIntro()
        hudBump += 1
    }

    func clearIntro() {
        introStart = nil
        introEnd = nil
        introActive = false
        saveIntro()
    }

    private func saveIntro() {
        guard index < items.count else { return }
        let it: PlayItem = items[index]
        let s: Int64? = introStart
        let e: Int64? = introEnd
        let ok: Bool = s != nil && e != nil
        PerVideo.update(it.key) { d in
            d.introStartMs = ok ? s : nil
            d.introEndMs = ok ? e : nil
        }
        if let ep = VideoNaming.episode(it.title) {
            if ok, let s = s, let e = e { IntroStore.set(ep.show, s, e) } else if s == nil { IntroStore.remove(ep.show) }
        }
    }

    // MARK: remembered audio language / subtitle choice (per video)

    private var memKey = ""
    private var restoringChoice = false

    private func rememberAudio() {
        guard !restoringChoice, !itemKey.isEmpty, !ext.active, let c = audioChoices.first(where: { $0.selected }) else { return }
        let label: String = c.label
        PerVideo.update(itemKey) { $0.audioLabel = label }
    }

    private func rememberText(off: Bool) {
        guard !restoringChoice, !itemKey.isEmpty else { return }
        if off {
            PerVideo.update(itemKey) { $0.subOff = true }
        } else if let c = textChoices.first(where: { $0.selected }) {
            let label: String = c.label
            PerVideo.update(itemKey) { $0.subOff = false; $0.subLabel = label }
        }
    }

    /// Puts back the audio language and subtitle track picked the last time this video was watched.
    /// Returns true when a remembered subtitle choice decided the subtitle state.
    private func applyRemembered() -> Bool {
        guard subReady, tracksReady, !itemKey.isEmpty else { return false }
        let d: PerVideoData = PerVideo.get(itemKey)
        if memKey != itemKey {
            memKey = itemKey
            restoringChoice = true
            defer { restoringChoice = false }
            if d.audioBookmark == nil, let l = d.audioLabel,
               let c = audioChoices.first(where: { $0.label == l }), !c.selected {
                selectAudio(c.id)
            }
            if sub.ext == nil {
                if d.subOff == true {
                    if !textOff { disableText(true) }
                } else if let l = d.subLabel, let c = textChoices.first(where: { $0.label == l }) {
                    if !(c.selected && !textOff) { selectText(c.id) }
                }
            }
        }
        if sub.ext != nil { return false }
        return d.subOff == true || (d.subLabel != nil && textChoices.contains { $0.label == d.subLabel })
    }

    /// Carries the last on/off choice over to this video's own subtitle tracks.
    private func applySubPref() {
        if applyRemembered() { return }
        if let e = engine {
            guard subReady, tracksReady, sub.ext == nil, let want = PlayerModel.subPref() else { return }
            if !want {
                if e.activeSubNumber != nil { disableText(true) }
            } else if autoKey != itemKey {
                autoKey = itemKey
                if e.activeSubNumber == nil, let i = e.preferredSubIndex() {
                    e.selectSubtitle(index: i)
                    refreshChoices()
                }
            }
            return
        }
        guard subReady, tracksReady, sub.ext == nil, let want = PlayerModel.subPref(),
              let item = player.currentItem, let g = textGroup, !textOptions.isEmpty else { return }
        let chosen: AVMediaSelectionOption? = item.currentMediaSelection.selectedMediaOption(in: g)
        if !want {
            if chosen != nil { disableText(true) }
        } else if autoKey != itemKey {
            autoKey = itemKey
            if chosen == nil, let first = textOptions.first {
                item.select(first, in: g)
                refreshChoices()
                watchLegible()
            }
        }
    }

    // MARK: opened subtitle file (kept per video, with its sync)

    private func restoreExternalSub(for item: PlayItem, gen: Int) {
        Task { @MainActor in
            let d: PerVideoData = PerVideo.get(item.key)
            var loaded: ExtSub? = nil
            if let bm = d.subBookmark {
                let name: String? = d.subName
                loaded = await Task.detached { PlayerSubLoader.load(bookmark: bm, fallbackName: name) }.value
            }
            if gen != self.generation { return }
            if let e = loaded {
                self.sub.ext = e
                self.sub.extOn = PlayerModel.subPref() != false
                self.sub.offsetMs = d.subOffsetMs ?? 0
                self.sub.speed = d.subSpeed ?? 1
                self.sub.disabledByExt = true
                if self.tracksReady { self.disableText(true) }
            } else {
                self.sub.ext = nil
                self.sub.extOn = false
                self.sub.offsetMs = 0
                self.sub.speed = 1
                self.sub.disabledByExt = false
            }
            self.subReady = true
            self.applySubPref()
        }
    }

    // MARK: added audio file (kept per video, with its sync)

    private func restoreExternalAudio(for item: PlayItem, gen: Int) {
        let d: PerVideoData = PerVideo.get(item.key)
        guard let bm = d.audioBookmark else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bm, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
              FileManager.default.fileExists(atPath: url.path) || url.startAccessingSecurityScopedResource() else {
            PerVideo.update(item.key) { x in x.audioBookmark = nil; x.audioName = nil; x.audioOffsetMs = nil }
            return
        }
        if gen != generation { return }
        let owned: Bool = url.path.hasPrefix(ExtAudio.folder.path)
        ext.load(url: url, name: d.audioName ?? url.lastPathComponent, bookmark: bm, offsetMs: d.audioOffsetMs ?? 0, owned: owned, silent: true)
        applyMute()
    }

    func saveAudioState() {
        guard index < items.count else { return }
        let key: String = items[index].key
        let bm: Data? = ext.bookmark
        let nm: String? = ext.name
        let off: Int64 = ext.offsetMs
        PerVideo.update(key) { d in
            if nm == nil { d.audioBookmark = nil; d.audioName = nil; d.audioOffsetMs = nil }
            else { d.audioBookmark = bm; d.audioName = nm; d.audioOffsetMs = off }
        }
    }

    /// A downloaded or picked audio file starts playing with the video.
    func addAudio(url: URL, name: String, owned: Bool) {
        ext.load(url: url, name: name, bookmark: nil, offsetMs: 0, owned: owned)
        applyMute()
        hudBump += 1
    }

    func pickedAudio(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        addAudio(url: url, name: url.lastPathComponent, owned: false)
    }

    func saveSubState() {
        guard subReady, index < items.count else { return }
        let key: String = items[index].key
        let hasExt: Bool = sub.ext != nil
        let off: Int64 = sub.offsetMs
        let spd: Double = sub.speed
        PerVideo.update(key) { d in
            if !hasExt {
                d.subBookmark = nil; d.subName = nil; d.subOffsetMs = nil; d.subSpeed = nil
            } else {
                d.subOffsetMs = off
                d.subSpeed = spd
            }
        }
    }

    func pickedSubtitle(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first, index < items.count else { return }
        let key: String = items[index].key
        Task { @MainActor in
            let loaded: (ExtSub, Data?)? = await Task.detached { () -> (ExtSub, Data?)? in
                let ok: Bool = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url), data.count <= 8_000_000 else { return nil }
                let cues: [SubCue] = SubParser.parse(SubParser.decode(data))
                if cues.isEmpty { return nil }
                let bm: Data? = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                return (ExtSub(uri: url.absoluteString, name: url.lastPathComponent, cues: cues), bm)
            }.value
            guard let (e, bm) = loaded else {
                self.alertTitle = "Couldn't read that subtitle file"
                self.alertText = "SRT, VTT and ASS files work."
                return
            }
            if key != (self.index < self.items.count ? self.items[self.index].key : "") { return }
            self.sub.ext = e
            self.sub.extOn = true
            self.sub.offsetMs = 0
            self.sub.speed = 1
            self.sub.disabledByExt = true
            self.disableText(true)
            PlayerModel.setSubPref(true)
            PerVideo.update(key) { d in
                d.subBookmark = bm
                d.subName = e.name
                d.subOffsetMs = 0
                d.subSpeed = 1
            }
            self.subReady = true
        }
    }
}

// MARK: - picture layer (aspect presets, two-finger resize)

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { return layer as! AVPlayerLayer }
}

final class PlayerSampleHostView: UIView {
    var sampleLayer: AVSampleBufferDisplayLayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let l = sampleLayer {
                layer.addSublayer(l)
                l.frame = bounds
            }
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sampleLayer?.frame = bounds
        CATransaction.commit()
    }
}

final class PlayerContainerView: UIView {
    let picture = PlayerLayerView()
    let sampleHost = PlayerSampleHostView()
    let upscaleHost = UpscaleHostView()
    private var useSample = false
    private var kind = 0
    private var ratio: CGFloat = 0
    private var zoom: CGFloat = 1
    private var panX: CGFloat = 0
    private var panY: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        addSubview(picture)
        addSubview(sampleHost)
        addSubview(upscaleHost)
        sampleHost.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var laidOut = false

    func update(kind: Int, ratio: CGFloat, zoom: CGFloat, panX: CGFloat, panY: CGFloat, useSample: Bool) {
        // SwiftUI calls this for every change anywhere in the player (position ticks, HUD...): only re-lay the picture when it really changed
        if laidOut && self.useSample == useSample && self.kind == kind && self.ratio == ratio
            && self.zoom == zoom && self.panX == panX && self.panY == panY { return }
        laidOut = true
        self.useSample = useSample
        self.kind = kind
        self.ratio = ratio
        self.zoom = zoom
        self.panX = panX
        self.panY = panY
        applyLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyLayout()
    }

    private func applyLayout() {
        let b: CGRect = bounds
        var f: CGRect = b
        var gravity: AVLayerVideoGravity = .resizeAspect
        switch kind {
        case 1:
            gravity = .resize
        case 2:
            gravity = .resizeAspectFill
        case 3:
            gravity = .resize
            if ratio > 0 && b.width > 0 && b.height > 0 {
                var w: CGFloat = b.width
                var h: CGFloat = w / ratio
                if h > b.height { h = b.height; w = h * ratio }
                f = CGRect(x: (b.width - w) / 2, y: (b.height - h) / 2, width: w, height: h)
            }
        default:
            gravity = .resizeAspect
        }
        picture.playerLayer.videoGravity = gravity
        sampleHost.sampleLayer?.videoGravity = gravity
        picture.isHidden = useSample
        sampleHost.isHidden = !useSample
        let targets: [UIView] = [picture, sampleHost, upscaleHost]
        for v in targets {
            v.transform = .identity
            v.frame = f
            if zoom != 1 || panX != 0 || panY != 0 {
                v.transform = CGAffineTransform(translationX: panX, y: panY).scaledBy(x: zoom, y: zoom)
            }
        }
    }
}

struct PlayerPictureView: UIViewRepresentable {
    @ObservedObject var model: PlayerModel

    func makeUIView(context: Context) -> PlayerContainerView {
        let v = PlayerContainerView()
        v.picture.playerLayer.player = model.player
        let layer: AVPlayerLayer = v.picture.playerLayer
        let m: PlayerModel = model
        v.sampleHost.sampleLayer = model.sampleLayer
        v.upscaleHost.upscaler = model.upscaler
        let metal: CAMetalLayer = v.upscaleHost.metalLayer
        Task { @MainActor in
            m.attachLayer(layer)
            m.attachSampleLayer()
            m.upscaler.bind(layer: metal)
        }
        return v
    }

    func updateUIView(_ v: PlayerContainerView, context: Context) {
        let idx: Int = min(max(model.aspectIdx, 0), playerAspects.count - 1)
        let a: PlayerAspect = playerAspects[idx]
        let pip: Bool = model.inPip
        let r: CGFloat = a.kind == 3 ? a.ratio : 0
        v.upscaleHost.isHidden = pip
        model.upscaler.gravity = pip ? 0 : a.kind
        v.update(kind: pip ? 0 : a.kind, ratio: r, zoom: pip ? 1 : model.zoom, panX: pip ? 0 : model.panX, panY: pip ? 0 : model.panY,
                 useSample: model.useSampleLayer)
    }
}

// MARK: - gesture layer: the Android pointer state machine, ported touch by touch

@MainActor
final class PlayerGestureView: UIView {
    weak var model: PlayerModel?

    private var active: [UITouch] = []
    private var started = false
    private var axis = 0            // 0 undecided / tap, 1 horizontal seek, 2 vertical, 3 pinch, 4 caption drag, 5 caption resize, 6 swipe down (PiP)
    private var zone = 1
    private var leftSide = true
    private var capHit = false
    private var pipFired = false
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var downTime: Double = 0
    private var lastTime: Double = 0

    // kept between gestures (double taps)
    private var lastTap: Double = 0
    private var lastTapZone = -1
    private var chainUntil: Double = 0
    private var hudBefore = true

    // live scrubbing
    private var seekStart: Int64 = 0
    private var seekTarget: Int64 = 0
    private var seekSpan: Int64 = 60_000
    private var scrubbing = false
    private var wasPlaying = false
    private var lastSeekAt: Double = 0

    // hold the left / right half to keep seeking (the position moves, the speed doesn't change)
    private var holdGen = 0
    private var holdStart: Double = 0
    private let holdAfter: Double = 0.45

    private let slop: CGFloat = 10
    private let capPad: CGFloat = 28
    private let pipDist: CGFloat = 72

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches { active.append(t) }
        if !started, let first = active.first { begin(first) }
        if active.count >= 2 && started {
            // a second finger means a pinch: settle the hold seek first
            holdGen += 1
            if axis == 7, let m = model {
                scrubbing = false
                m.seekExact(seekTarget)
                m.scrub = nil
                if wasPlaying { m.resumePlayback() }
                m.releaseOverlay()
                axis = 3
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard started, let m = model else { return }
        if let t = touches.first { lastTime = t.timestamp * 1000 }
        if m.locked { return }
        let w: CGFloat = max(bounds.width, 1)
        let h: CGFloat = max(bounds.height, 1)
        if active.count >= 2 { pinch(m, w, h); return }
        if axis == 3 || axis == 5 || axis == 7 { return }          // one finger left after a pinch, or holding to seek: ignore
        guard let ch = active.first else { return }
        let p: CGPoint = ch.location(in: self)
        let pp: CGPoint = ch.previousLocation(in: self)
        let d = CGPoint(x: p.x - pp.x, y: p.y - pp.y)
        if axis == 0 { decide(m, d, w, h) } else { act(m, d, w, h) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            lastTime = t.timestamp * 1000
            active.removeAll { $0 === t }
        }
        if active.isEmpty && started { finish(lifted: true) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            lastTime = t.timestamp * 1000
            active.removeAll { $0 === t }
        }
        if active.isEmpty && started { finish(lifted: false) }
    }

    private func begin(_ t: UITouch) {
        guard let m = model else { return }
        started = true
        let p: CGPoint = t.location(in: self)
        let w: CGFloat = max(bounds.width, 1)
        let xFrac: CGFloat = p.x / w
        zone = xFrac < 0.33 ? 0 : (xFrac > 0.67 ? 2 : 1)
        leftSide = xFrac < 0.5
        capHit = false
        if !m.locked, let r = m.captionRect {
            capHit = r.insetBy(dx: -capPad, dy: -capPad).contains(p)
        }
        axis = 0
        pipFired = false
        dx = 0
        dy = 0
        downTime = t.timestamp * 1000
        lastTime = downTime
        armHold()
    }

    private func armHold() {
        holdGen += 1
        let g: Int = holdGen
        DispatchQueue.main.asyncAfter(deadline: .now() + holdAfter) { [weak self] in
            guard let self = self, self.holdGen == g else { return }
            self.beginHold(g)
        }
    }

    private func beginHold(_ g: Int) {
        guard started, axis == 0, active.count == 1, !capHit, let m = model, !m.locked else { return }
        axis = 7
        lastTap = 0
        lastTapZone = -1
        seekStart = m.currentMs()
        seekTarget = seekStart
        wasPlaying = m.wantsPlay
        scrubbing = true
        m.pausePlayback()
        m.hud = true
        m.hudBump += 1
        holdStart = CACurrentMediaTime()
        holdTick(g)
    }

    private func holdTick(_ g: Int) {
        guard holdGen == g, axis == 7, let m = model else { return }
        let t: Double = CACurrentMediaTime() - holdStart
        let rate: Double = min(15_000 + 10_000 * t, 80_000)           // milliseconds of video per second, speeding up
        let dir: Double = leftSide ? -1 : 1
        let total: Int64 = m.durationNow()
        let top: Int64 = total > 0 ? max(total - 500, 0) : Int64.max
        seekTarget = min(max(seekTarget + Int64(dir * rate * 0.06), 0), top)
        m.seekScrub(seekTarget)
        m.pos = seekTarget
        if total > 0 { m.scrub = Double(seekTarget) / Double(total) }
        m.hudBump += 1
        let diff: Int64 = (seekTarget - seekStart) / 1000
        let sign: String = diff >= 0 ? "+" : "−"
        m.setOverlay(dir > 0 ? "forward.fill" : "backward.fill",
                     "\(sign)\(fmtDuration(abs(diff) * 1000))   \(fmtDuration(seekTarget))", hold: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.holdTick(g) }
    }

    private func clampD(_ v: Double, _ lo: Double, _ hi: Double) -> Double { return min(max(v, lo), hi) }

    private func moveCaption(_ m: PlayerModel, _ ddx: CGFloat, _ ddy: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        var s: CaptionStyle = m.capStyle
        s.dx = clampD(s.dx + Double(ddx / w), -0.5, 0.5)
        s.dy = clampD(s.dy + Double(ddy / h), -0.95, 0.08)
        m.capStyle = s
    }

    private func decide(_ m: PlayerModel, _ d: CGPoint, _ w: CGFloat, _ h: CGFloat) {
        dx += d.x
        dy += d.y
        if abs(dx) <= slop && abs(dy) <= slop { return }
        if capHit { axis = 4 }
        else if abs(dx) > abs(dy) { axis = 1 }
        else if zone == 1 { axis = 6 }
        else { axis = 2 }

        if axis == 6 {
            // middle of the screen: only a swipe DOWN does something (shrink into picture-in-picture)
            dx = 0
        } else if axis == 4 {
            // dragging a caption: it follows the finger from the first pixel
            moveCaption(m, dx, dy, w, h)
            dx = 0
            dy = 0
        } else if axis == 1 {
            seekStart = m.currentMs()
            let total: Int64 = m.durationNow()
            seekSpan = total <= 0 ? 60_000 : min(max(total / 2, 60_000), 300_000)
            dx = 0
            // live scrubbing: hold playback, show the progress bar, and let the frames follow the finger
            seekTarget = seekStart
            wasPlaying = m.wantsPlay
            scrubbing = true
            lastSeekAt = 0
            m.pausePlayback()
            m.hud = true
            m.hudBump += 1
        } else {
            dy = 0
            if !leftSide { m.volume = Double(PlayerSystemVolume.shared.get()) }     // pick up hardware-key changes
        }
    }

    private func act(_ m: PlayerModel, _ d: CGPoint, _ w: CGFloat, _ h: CGFloat) {
        if axis == 6 {
            dy += d.y
            if !pipFired && dy > pipDist {
                pipFired = true
                if m.wantsPlay {
                    m.setOverlay(nil, "Picture-in-picture")
                    m.enterPip()
                } else {
                    m.setOverlay(nil, "Play the video to use picture-in-picture")
                }
            } else if !pipFired && dy > pipDist / 3 {
                m.setOverlay(nil, "Keep swiping down for picture-in-picture", hold: true)
            }
        } else if axis == 4 {
            moveCaption(m, d.x, d.y, w, h)
        } else if axis == 1 {
            dx += d.x
            let total: Int64 = m.durationNow()
            let delta: Int64 = Int64(dx / w * CGFloat(seekSpan))
            let top: Int64 = total > 0 ? total : Int64.max
            seekTarget = min(max(seekStart + delta, 0), top)
            let diff: Int64 = (seekTarget - seekStart) / 1000
            let sign: String = diff >= 0 ? "+" : "−"
            // the picture follows the finger and the bar moves with it
            if lastTime - lastSeekAt >= 60 {
                lastSeekAt = lastTime
                m.seekScrub(seekTarget)
            }
            m.pos = seekTarget
            if total > 0 { m.scrub = Double(seekTarget) / Double(total) }
            m.hudBump += 1
            let text: String = "\(sign)\(fmtDuration(abs(diff) * 1000))   \(fmtDuration(seekTarget))"
            m.setOverlay(diff >= 0 ? "forward.fill" : "backward.fill", text, hold: true)
        } else {
            let f: Double = Double(-d.y / h)
            if leftSide {
                m.setBrightness(m.brightness + f * 1.2)
                m.setOverlay("sun.max.fill", "\(Int((m.brightness * 100).rounded()))%")
            } else {
                m.setVolume(m.volume + f * 1.6)
                if m.muted && m.volume > 0 { m.muted = false; m.applyMute() }
                let icon: String = m.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"
                m.setOverlay(icon, "\(Int((m.volume * 100).rounded()))%")
            }
        }
    }

    private func pinch(_ m: PlayerModel, _ w: CGFloat, _ h: CGFloat) {
        guard active.count >= 2 else { return }
        let a: UITouch = active[0]
        let b: UITouch = active[1]
        let a1: CGPoint = a.location(in: self)
        let a0: CGPoint = a.previousLocation(in: self)
        let b1: CGPoint = b.location(in: self)
        let b0: CGPoint = b.previousLocation(in: self)
        let cur: CGFloat = hypot(a1.x - b1.x, a1.y - b1.y)
        let prev: CGFloat = hypot(a0.x - b0.x, a0.y - b0.y)
        let factor: CGFloat = prev > 0.5 ? cur / prev : 1
        let mid = CGPoint(x: (a1.x + b1.x) / 2, y: (a1.y + b1.y) / 2)
        let panDX: CGFloat = (a1.x + b1.x) / 2 - (a0.x + b0.x) / 2
        let panDY: CGFloat = (a1.y + b1.y) / 2 - (a0.y + b0.y) / 2

        if axis != 3 && axis != 5 {
            var onCap: Bool = capHit
            if !onCap, let r = m.captionRect { onCap = r.insetBy(dx: -capPad, dy: -capPad).contains(mid) }
            axis = onCap ? 5 : 3
        }
        if axis == 5 {
            var s: CaptionStyle = m.capStyle
            s.scale = clampD(s.scale * Double(factor), 0.4, 4)
            m.capStyle = s
            m.setOverlay(nil, "Caption \(Int((s.scale * 100).rounded()))%", hold: true)
            return
        }
        m.zoom = min(max(m.zoom * factor, 0.5), 4)
        let mx: CGFloat = max(0, m.zoom - 1) * w / 2
        let my: CGFloat = max(0, m.zoom - 1) * h / 2
        m.panX = min(max(m.panX + panDX, -mx), mx)
        m.panY = min(max(m.panY + panDY, -my), my)
        m.setOverlay("plus.magnifyingglass", "\(Int((m.zoom * 100).rounded()))%", hold: true)
    }

    private func finish(lifted: Bool) {
        started = false
        holdGen += 1
        guard let m = model else { return }
        if scrubbing {
            // finger up (or a second finger arrived): settle on the exact frame under the finger and carry on
            scrubbing = false
            if axis == 1 || axis == 7 { m.seekExact(seekTarget) }
            m.scrub = nil
            if wasPlaying { m.resumePlayback() }
        }
        switch axis {
        case 1, 3, 6, 7:
            m.releaseOverlay()
        case 4, 5:
            m.saveCaption()
            m.releaseOverlay()
        case 0:
            if lifted && lastTime - downTime < 350 { handleTap(m) }
        default:
            break
        }
    }

    private func handleTap(_ m: PlayerModel) {
        let now: Double = lastTime
        let chain: Bool = zone != 1 && now < chainUntil                 // keep tapping the side to keep seeking
        let dbl: Bool = lastTapZone == zone && now - lastTap < 300
        if !m.locked && (chain || dbl) {
            lastTap = 0
            lastTapZone = -1
            m.hud = hudBefore
            if zone == 1 {
                m.togglePlay()
                m.showFlash(m.wantsPlay ? "play.fill" : "pause.fill")
            } else if zone == 0 {
                m.seekBy(-10_000)
            } else {
                m.seekBy(10_000)
            }
            if zone != 1 { chainUntil = now + 450 }
        } else {
            hudBefore = m.hud
            m.hud.toggle()
            m.hudBump += 1
            lastTap = now
            lastTapZone = zone
        }
    }
}

struct PlayerGestureLayer: UIViewRepresentable {
    let model: PlayerModel

    func makeUIView(context: Context) -> PlayerGestureView {
        let v = PlayerGestureView()
        v.model = model
        PlayerSystemVolume.shared.attach(to: v)
        return v
    }

    func updateUIView(_ uiView: PlayerGestureView, context: Context) {
        uiView.model = model
    }
}

// MARK: - small controls

struct PlayerThinSeekBar: View {
    let progress: Double
    let onChange: (Double) -> Void
    let onFinish: () -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            Canvas { ctx, size in
                let cy: CGFloat = size.height / 2
                let th: CGFloat = 3
                let x: CGFloat = CGFloat(min(max(progress, 0), 1)) * size.width
                let track = CGRect(x: 0, y: cy - th / 2, width: size.width, height: th)
                ctx.fill(Path(roundedRect: track, cornerRadius: th / 2), with: .color(Color.white.opacity(0.33)))
                let done = CGRect(x: 0, y: cy - th / 2, width: x, height: th)
                ctx.fill(Path(roundedRect: done, cornerRadius: th / 2), with: .color(VP.accent))
                let r: CGFloat = dragging ? 8 : 6
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: cy - r, width: r * 2, height: r * 2)), with: .color(VP.accent))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        dragging = true
                        onChange(Double(min(max(v.location.x / max(g.size.width, 1), 0), 1)))
                    }
                    .onEnded { _ in
                        dragging = false
                        onFinish()
                    }
            )
        }
        .frame(height: 30)
    }
}

struct PlayerAspectIcon: View {
    let tint: Color
    var body: some View {
        Canvas { ctx, size in
            let sw: CGFloat = 2
            let rect = CGRect(x: sw / 2, y: size.height * 0.2, width: size.width - sw, height: size.height * 0.6)
            ctx.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(tint), lineWidth: sw)
            let cy: CGFloat = size.height / 2
            let l: CGFloat = size.width * 0.28
            let r: CGFloat = size.width * 0.72
            let a: CGFloat = 3
            var p = Path()
            p.move(to: CGPoint(x: l, y: cy)); p.addLine(to: CGPoint(x: r, y: cy))
            p.move(to: CGPoint(x: l, y: cy)); p.addLine(to: CGPoint(x: l + a, y: cy - a))
            p.move(to: CGPoint(x: l, y: cy)); p.addLine(to: CGPoint(x: l + a, y: cy + a))
            p.move(to: CGPoint(x: r, y: cy)); p.addLine(to: CGPoint(x: r - a, y: cy - a))
            p.move(to: CGPoint(x: r, y: cy)); p.addLine(to: CGPoint(x: r - a, y: cy + a))
            ctx.stroke(p, with: .color(tint), style: StrokeStyle(lineWidth: sw, lineCap: .butt))
        }
        .frame(width: 26, height: 26)
    }
}

struct PlayerPipIcon: View {
    let tint: Color
    var body: some View {
        Canvas { ctx, size in
            let sw: CGFloat = 2
            let rect = CGRect(x: sw / 2, y: size.height * 0.2, width: size.width - sw, height: size.height * 0.6)
            ctx.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(tint), lineWidth: sw)
            let small = CGRect(x: size.width * 0.5, y: size.height * 0.5, width: size.width * 0.38, height: size.height * 0.22)
            ctx.fill(Path(small), with: .color(tint))
            let a: CGFloat = 3
            let s = CGPoint(x: size.width * 0.2, y: size.height * 0.35)
            let e = CGPoint(x: size.width * 0.42, y: size.height * 0.55)
            var p = Path()
            p.move(to: s); p.addLine(to: e)
            p.move(to: e); p.addLine(to: CGPoint(x: e.x - a * 1.4, y: e.y))
            p.move(to: e); p.addLine(to: CGPoint(x: e.x, y: e.y - a * 1.4))
            ctx.stroke(p, with: .color(tint), style: StrokeStyle(lineWidth: sw, lineCap: .butt))
        }
        .frame(width: 26, height: 26)
    }
}

struct PlayerRoundBtn<Content: View>: View {
    let action: () -> Void
    let content: Content

    init(action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            content
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color(hex: 0x555555).opacity(0.4)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 8)
    }
}

struct PlayerHudIcon: View {
    let symbol: String
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(Color.white.opacity(enabled ? 1 : 0.3))
                .frame(width: 46, height: 46)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// Skip-intro settings, next to the CC button. Lit when this video has an intro window.
private struct PlayerIntroButton: View {
    @ObservedObject var model: PlayerModel
    let action: () -> Void
    var body: some View {
        let has: Bool = (model.introStart != nil && model.introEnd != nil) || model.outroStart != nil
        Button(action: action) {
            Image(systemName: "forward.end.alt.fill")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(has ? VP.accent : Color.white)
                .frame(width: 46, height: 46)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

private struct PlayerCCButton: View {
    @ObservedObject var sub: SubState
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text("CC").font(.system(size: 15, weight: .bold))
                .foregroundStyle((sub.ext != nil && sub.extOn) ? VP.accent : Color.white)
                .frame(width: 46, height: 46)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - captions on the picture

struct PlayerCaptionLayer: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var sub: SubState
    let size: CGSize
    @State private var extText = ""

    var body: some View {
        let useExt: Bool = sub.ext != nil && sub.extOn
        let text: String = useExt ? extText : model.embeddedText
        ZStack(alignment: .bottom) {
            Color.clear
            if !text.isEmpty {
                CaptionText(text: text, style: model.capStyle)
                    .background(
                        GeometryReader { g in
                            Color.clear
                                .onAppear { model.captionRect = g.frame(in: .named("pl")) }
                                .onChange(of: g.frame(in: .named("pl"))) { _, r in model.captionRect = r }
                                .onDisappear { model.captionRect = nil }
                        }
                    )
                    .padding(.horizontal, 24)
                    .padding(.bottom, 36)
                    .offset(x: CGFloat(model.capStyle.dx) * size.width, y: CGFloat(model.capStyle.dy) * size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .task(id: "\(sub.ext != nil)-\(sub.extOn)") {
            if sub.ext != nil && sub.extOn {
                while !Task.isCancelled {
                    let t: String = sub.at(model.currentMs())
                    if t != extText { extText = t }
                    try? await Task.sleep(nanoseconds: 70_000_000)
                }
            } else if !extText.isEmpty {
                extText = ""
            }
        }
    }
}

/// Saves the subtitle file's sync whenever it changes.
private struct PlayerSubSync: View {
    @ObservedObject var sub: SubState
    let model: PlayerModel
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: sub.offsetMs) { _, _ in model.saveSubState() }
            .onChange(of: sub.speed) { _, _ in model.saveSubState() }
            .onChange(of: sub.ext?.uri) { _, _ in model.saveSubState() }
    }
}

// MARK: - the HUD

struct PlayerHUD: View {
    @ObservedObject var model: PlayerModel
    let safe: EdgeInsets
    let size: CGSize
    let onBack: () -> Void

    var body: some View {
        ZStack {
            if model.locked {
                lockedView
            } else {
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    bottomBar
                }
            }
        }
    }

    private var lockedView: some View {
        HStack {
            Button { model.locked = false; model.hudBump += 1 } label: {
                Image(systemName: "lock.fill").font(.system(size: 24)).foregroundStyle(VP.accent)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(Color.black.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .padding(.leading, 24)
            Spacer()
        }
    }

    private var speedLabel: String {
        let s: String = String(playerSpeeds[model.speedIdx]) + "X"
        return s.replacingOccurrences(of: ".0X", with: "X").uppercased()
    }

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                PlayerHudIcon(symbol: "arrow.left", action: onBack)
                Text(model.title)
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .allowsHitTesting(false)
            }
            HStack(spacing: 0) {
                PlayerRoundBtn(action: { model.cycleSpeed() }) {
                    Text(speedLabel).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                }
                PlayerRoundBtn(action: { model.toggleLoop() }) {
                    Image(systemName: model.looping ? "repeat.1" : "repeat").font(.system(size: 20))
                        .foregroundStyle(model.looping ? VP.accent : Color.white)
                }
                PlayerRoundBtn(action: { model.toggleMute() }) {
                    Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 20))
                        .foregroundStyle(model.muted ? VP.accent : Color.white)
                }
                PlayerRoundBtn(action: { model.showTracks = true; model.hudBump += 1 }) {
                    Image(systemName: "headphones").font(.system(size: 20)).foregroundStyle(.white)
                }
                PlayerRoundBtn(action: { model.rotateTapped() }) {
                    Image(systemName: "rotate.left").font(.system(size: 20)).foregroundStyle(.white)
                }
                PlayerRoutePicker().frame(width: 44, height: 44)
                if !model.suggestResult.items.isEmpty {
                    Button { model.showNext = true; model.hudBump += 1 } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "safari").font(.system(size: 15))
                            Text("Watch Next").font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(height: 44)
                        .background(Capsule().fill(Color(hex: 0x555555).opacity(0.4)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 6)
            .padding(.top, 4)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .padding(.top, safe.top)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.7), Color.clear], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
    }

    private var bottomBar: some View {
        let shownMs: Int64 = model.scrub != nil ? Int64((model.scrub ?? 0) * Double(model.dur)) : model.pos
        let progress: Double = model.scrub ?? (model.dur > 0 ? min(max(Double(model.pos) / Double(model.dur), 0), 1) : 0)
        let peek: Bool = !model.suggestResult.items.isEmpty && !model.showNext
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(fmtDuration(shownMs)).font(.system(size: 13).monospacedDigit()).foregroundStyle(.white)
                    .allowsHitTesting(false)
                PlayerThinSeekBar(
                    progress: progress,
                    onChange: { f in model.scrub = f; model.hudBump += 1 },
                    onFinish: {
                        if let f = model.scrub { model.seekExact(Int64(f * Double(model.dur))) }
                        model.scrub = nil
                    }
                )
                .padding(.horizontal, 12)
                Text("-" + fmtDuration(max(model.dur - model.pos, 0))).font(.system(size: 13).monospacedDigit()).foregroundStyle(.white)
                    .allowsHitTesting(false)
            }
            ZStack {
                HStack(spacing: 0) {
                    PlayerHudIcon(symbol: "lock.fill") { model.locked = true; model.hud = true; model.hudBump += 1 }
                    PlayerCCButton(sub: model.sub) { model.showTracks = true; model.hudBump += 1 }
                    PlayerIntroButton(model: model) { model.showIntro = true; model.hudBump += 1 }
                    PlayerUpscaleButton(up: model.upscaler) { model.showUpscale = true; model.hudBump += 1 }
                    if model.isNetList {
                        PlayerHudIcon(symbol: "list.bullet") { model.showChannels = true; model.hudBump += 1 }
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 0) {
                    PlayerHudIcon(symbol: "backward.end.fill", enabled: model.hasPrev) { model.prev() }
                    Button { model.togglePlay(); model.hudBump += 1 } label: {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 34)).foregroundStyle(.white)
                            .frame(width: 56, height: 56)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 18)
                    PlayerHudIcon(symbol: "forward.end.fill", enabled: model.hasNext) { model.next() }
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    // picture size: presets (Fit, Stretch, Zoom, 16:9, 4:3, 21:9); pinch with two fingers for any size
                    Button { model.cycleAspect() } label: {
                        PlayerAspectIcon(tint: .white).frame(width: 46, height: 46).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    Button { model.enterPip() } label: {
                        PlayerPipIcon(tint: .white).frame(width: 46, height: 46).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if peek {
                // just the top of the Watch Next tray under the controls; tap it or swipe it up to open it
                PlayerWatchNextPeek(model: model, container: size)
                    .padding(.top, 6)
                    .padding(.horizontal, -16)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, peek ? 0 : 4 + safe.bottom)
        .background(
            LinearGradient(colors: [Color.clear, Color.black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
    }
}

private struct PlayerOverlayPill: View {
    let overlay: PlayerOverlay
    var body: some View {
        HStack(spacing: 10) {
            if let icon = overlay.icon {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(.white)
            }
            Text(overlay.text).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 24).fill(Color.black.opacity(0.7)))
    }
}

// MARK: - the screen

struct VideoPlayerScreen: View {
    let request: PlayRequest
    let close: () -> Void
    @StateObject private var model = PlayerModel()

    private var alertShown: Binding<Bool> {
        Binding<Bool>(get: { model.alertTitle != nil }, set: { v in if !v { model.alertTitle = nil } })
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                PlayerPictureView(model: model)
                PlayerCaptionLayer(model: model, sub: model.sub, size: geo.size)
                if model.inPip {
                    pipNote
                } else {
                    controls(geo)
                }
                if model.showTracks && !model.inPip {
                    Color.black.opacity(0.35).contentShape(Rectangle())
                        .onTapGesture { model.showTracks = false; model.hudBump += 1 }
                        .transition(.opacity)
                    TrackPanel(model: model, sub: model.sub, container: geo.size)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.showChannels && !model.inPip {
                    Color.black.opacity(0.35).contentShape(Rectangle())
                        .onTapGesture { model.showChannels = false; model.hudBump += 1 }
                        .transition(.opacity)
                    ChannelPanel(model: model, container: geo.size)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.showIntro && !model.inPip {
                    Color.black.opacity(0.35).contentShape(Rectangle())
                        .onTapGesture { model.showIntro = false; model.hudBump += 1 }
                    IntroPanel(model: model, container: geo.size)
                }
                if model.showUpscale && !model.inPip {
                    Color.black.opacity(0.35).contentShape(Rectangle())
                        .onTapGesture { model.showUpscale = false; model.hudBump += 1 }
                    UpscalePanel(model: model, up: model.upscaler, container: geo.size)
                }
                if let t = model.syncTarget, !model.inPip {
                    SyncFloat(model: model, sub: model.sub, ext: model.ext, target: t, container: geo.size)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if model.showNext && !model.inPip && !model.trayItems.isEmpty {
                    Color.black.opacity(0.35).contentShape(Rectangle())
                        .onTapGesture { model.dismissNext() }
                        .transition(.opacity)
                    PlayerWatchNext(model: model, container: geo.size)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.showCap && !model.inPip {
                    CaptionDialog(style: model.capStyle,
                                  onChange: { s in model.capStyle = s; CaptionPrefs.save(s) },
                                  onClose: { model.showCap = false; model.hudBump += 1 })
                }
                PlayerSubSync(sub: model.sub, model: model)
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: model.showNext)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: model.showTracks)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: model.showChannels)
            .animation(.easeInOut(duration: 0.32), value: model.syncTarget != nil)
            .coordinateSpace(name: "pl")
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onAppear { model.start(request) }
        .onDisappear { model.shutdown() }
        .task(id: model.hud) {
            // position is polled only while the HUD is showing
            while model.hud && !Task.isCancelled {
                model.refreshPosition()
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        .task(id: "\(model.hud)|\(model.isPlaying)|\(model.hudBump)|\(model.showTracks)|\(model.showCap)|\(model.showNext)|\(model.showIntro)|\(model.showUpscale)|\(model.showChannels)") {
            // auto-hide the HUD while playing
            if model.hud && model.isPlaying && !model.showTracks && !model.showCap && !model.showNext && !model.showIntro && !model.showUpscale && !model.showChannels {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                if !Task.isCancelled { model.hud = false }
            }
        }
        .task(id: "\(model.introStart ?? -1)|\(model.introEnd ?? -1)|\(model.outroStart ?? -1)|\(model.outroEnd ?? -1)|\(model.currentIndex)") {
            let hasIntro: Bool = model.introStart != nil && model.introEnd != nil
            if !hasIntro { model.introActive = false }
            if model.outroStart == nil { model.outroActive = false }
            guard hasIntro || model.outroStart != nil else { return }
            while !Task.isCancelled {
                let p: Int64 = model.currentMs()
                if let s = model.introStart, let e = model.introEnd {
                    let on: Bool = p >= s && p < e - 1500
                    if on != model.introActive { model.introActive = on }
                }
                if let s = model.outroStart {
                    let d: Int64 = max(model.itemDurationMs(), model.dur)
                    let stop: Int64 = model.outroEnd.map { $0 - 1500 } ?? (d > 0 ? d - 1000 : Int64.max)
                    let on: Bool = p >= s && p < stop && !model.isEnded
                    if on != model.outroActive { model.outroActive = on }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        .sheet(isPresented: $model.showSubSearch) {
            SubSearchSheet(model: model)
        }
        .task(id: model.overlay?.serial) {
            if let o = model.overlay, !o.hold {
                try? await Task.sleep(nanoseconds: 800_000_000)
                if !Task.isCancelled && model.overlay?.serial == o.serial { model.overlay = nil }
            }
        }
        .task(id: model.flash?.serial) {
            if let f = model.flash {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !Task.isCancelled && model.flash?.serial == f.serial { model.flash = nil }
            }
        }
        .fileImporter(isPresented: $model.showSubPicker, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            model.pickedSubtitle(result)
        }
        .background(
            Color.clear.fileImporter(isPresented: $model.showAudioPicker, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
                model.pickedAudio(result)
            }
        )
        .sheet(isPresented: $model.showAudioSearch) {
            AudioSearchSheet(model: model)
        }
        .alert(model.alertTitle ?? "", isPresented: alertShown) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(model.alertText)
        }
    }

    private func leave() {
        model.shutdown()
        close()
    }

    @ViewBuilder
    private func controls(_ geo: GeometryProxy) -> some View {
        ZStack {
            PlayerGestureLayer(model: model)
            if let f = model.flash {
                Image(systemName: f.icon).font(.system(size: 40)).foregroundStyle(.white)
                    .frame(width: 84, height: 84)
                    .background(Circle().fill(Color.black.opacity(0.6)))
                    .allowsHitTesting(false)
            }
            if let o = model.overlay {
                VStack {
                    PlayerOverlayPill(overlay: o).padding(.top, 56)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
            if model.buffering {
                ProgressView().progressViewStyle(.circular).tint(VP.accent).scaleEffect(1.4)
                    .allowsHitTesting(false)
            }
            if (model.introActive || model.outroActive) && !model.showTracks && !model.showNext && !model.showIntro {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button { if model.introActive { model.skipIntro() } else { model.skipOutro() } } label: {
                            HStack(spacing: 8) {
                                Text(model.introActive ? "Skip intro" : "Skip outro").font(.system(size: 17, weight: .semibold))
                                Image(systemName: "forward.end.fill").font(.system(size: 14))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20).padding(.vertical, 12)
                            .background(Capsule().fill(Color.black.opacity(0.72)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.trailing, max(geo.safeAreaInsets.trailing, 20) + 14)
                    .padding(.bottom, model.hud ? 116 : 56)
                }
                .animation(.easeInOut(duration: 0.2), value: model.hud)
            }
            PlayerHUD(model: model, safe: geo.safeAreaInsets, size: geo.size, onBack: { leave() })
                .opacity(model.hud ? 1 : 0)
                .allowsHitTesting(model.hud)
                .animation(.easeInOut(duration: 0.25), value: model.hud)
        }
    }

    private var pipNote: some View {
        ZStack {
            Color.black
            VStack(spacing: 14) {
                Text("Playing in picture-in-picture").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                Button { model.stopPip() } label: {
                    Text("Back to the player").font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 9)
                        .background(Capsule().fill(Color.white.opacity(0.2)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
