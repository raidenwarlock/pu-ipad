import SwiftUI
import AVFoundation
import Combine

// MARK: - an added audio file (a dub, another language, a better mix) played along with the video

/// A second player that follows the video: same play / pause / speed / seeks, shifted by a sync offset.
/// While it is on, the video's own sound is muted.
@MainActor
final class ExtAudio: ObservableObject {
    @Published private(set) var name: String? = nil
    /// Positive = the added audio plays later than the picture.
    @Published var offsetMs: Int64 = 0 {
        didSet { if offsetMs != oldValue { resync(); onChange?() } }
    }
    var active: Bool { name != nil }
    /// Called when the file or its offset changes (the model mutes the video's sound and saves per video).
    var onChange: (() -> Void)?
    private(set) var bookmark: Data? = nil

    private let ap = AVPlayer()
    private var timer: Timer?
    private var scoped: URL? = nil
    private var ownedCopy: URL? = nil
    private var clock: Clock?
    private var lastWant: Double = -1

    /// What the video is doing right now (works for the system player and for the MKV engine alike).
    struct Clock {
        let timeMs: () -> Int64
        let playing: () -> Bool
        let rate: () -> Float
    }

    init() {
        ap.actionAtItemEnd = .pause
        ap.automaticallyWaitsToMinimizeStalling = false
    }

    func bind(_ c: Clock) {
        clock = c
        timer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func setMuted(_ m: Bool) { ap.isMuted = m }

    /// `url` may be a picked file (security scoped) or a downloaded copy in the app's own folder.
    func load(url: URL, name n: String, bookmark bm: Data?, offsetMs off: Int64 = 0, owned: Bool = false, silent: Bool = false) {
        release()
        if url.startAccessingSecurityScopedResource() { scoped = url }
        ownedCopy = owned ? url : nil
        bookmark = bm ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
        ap.replaceCurrentItem(with: AVPlayerItem(url: url))
        name = n
        let same = (off == offsetMs)
        offsetMs = off                      // triggers a resync when it changed
        if same { resync() }
        if !silent { onChange?() }
    }

    /// Switches the added audio off. `silent` is used when the next video is loading (the file stays remembered for this one).
    func clear(silent: Bool = false, deleteCopy: Bool = false) {
        ap.pause()
        ap.replaceCurrentItem(with: nil)
        let owned = ownedCopy
        release()
        name = nil
        bookmark = nil
        if deleteCopy, let o = owned { try? FileManager.default.removeItem(at: o) }
        let had = offsetMs != 0
        if had {
            // reset without announcing twice
            let cb = onChange
            onChange = nil
            offsetMs = 0
            onChange = cb
        }
        if !silent { onChange?() }
    }

    private func release() {
        if let s = scoped { s.stopAccessingSecurityScopedResource(); scoped = nil }
        ownedCopy = nil
    }

    // MARK: following the video

    private func wanted() -> Double? {
        guard let c = clock else { return nil }
        return Double(c.timeMs() - offsetMs) / 1000
    }

    private func resync() {
        guard active, let want = wanted() else { return }
        lastWant = want
        if want < 0 { ap.pause(); ap.seek(to: .zero); return }
        ap.seek(to: CMTime(seconds: want, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func tick() {
        guard active, let c = clock, let want = wanted() else { return }
        if !c.playing() || want < 0 { if ap.rate != 0 { ap.pause() }; lastWant = want; return }
        let have = ap.currentTime().seconds
        // a jump in the video (seek) or drift: line up again
        if !have.isFinite || abs(have - want) > 0.2 || abs(want - lastWant) > 1.5 { resync() }
        lastWant = want
        let r = c.rate()
        if ap.rate != r { ap.rate = r }
    }

    /// Where downloaded audio lives (inside the app, so it can be removed again).
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let d = base.appendingPathComponent("ExtAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    var isDownloadedCopy: Bool { ownedCopy != nil }
}

// MARK: - search the internet for an audio file

@MainActor
final class AudioSearchModel: ObservableObject {
    @Published var query: String
    @Published var results: [OnlineSong] = []
    @Published var busy = false
    @Published var message: String? = nil
    @Published var workingOn: String? = nil

    init(title: String) { query = VideoNaming.searchName(title) }

    func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return }
        busy = true
        message = nil
        results = []
        defer { busy = false }
        let custom = (UserDefaults.standard.array(forKey: "music_online_sources") as? [String]) ?? []
        // Music sites (Audius, iTunes, ccMixter, Jamendo) only hold songs, so for a film or series only the
        // Internet Archive and sources you added yourself are searched.
        let chosen = OnlineSource.all(custom).filter { $0.kind == .archive || $0.kind == .template || $0.kind == .host }
        if chosen.isEmpty { message = "Switch on Internet Archive in Music → Settings → Online sources, or add a source of your own."; return }
        let r = await OnlineSearch.merged(chosen, q)
        let want = OnlineSearch.tokens(q)
        var kept: [(Double, OnlineSong)] = []
        var tooShort = 0
        var offTopic = 0
        for song in r.songs where !song.isPreview {
            // a film or an episode is long: short files are songs, jingles and samples
            if song.duration > 0 && song.duration < AudioSearchModel.minSeconds { tooShort += 1; continue }
            let idPart: String = song.id.split(separator: ":").dropFirst().joined(separator: " ")
            let have = OnlineSearch.tokens(song.title + " " + song.artist + " " + idPart)
            let cover: Double = want.isEmpty ? 0 : Double(want.intersection(have).count) / Double(want.count)
            if cover < (song.duration > 0 ? 0.5 : 0.8) { offTopic += 1; continue }
            kept.append((cover + min(song.duration, 7200) / 7200 * 0.3, song))
        }
        results = kept.sorted { $0.0 > $1.0 }.map { $0.1 }
        if results.isEmpty {
            var m = "No full-length audio found for “\(q)”."
            if tooShort + offTopic > 0 { m += " \(tooShort + offTopic) unrelated or short results were hidden." }
            m += " Free sites rarely have film or series dubs. Try the original title or a language word, or use “Open audio file…” for a file you already have."
            message = m
        }
    }

    /// Anything shorter than this is not a film or an episode.
    static let minSeconds: Double = 600

    /// Downloads one result into the app and returns the file.
    func fetch(_ s: OnlineSong) async -> URL? {
        workingOn = s.id
        message = nil
        defer { workingOn = nil }
        guard let url = URL(string: s.stream), SecureStream.allowed(url) else { message = "That link isn't a safe HTTPS address."; return nil }
        if case .blocked(let why) = await SecureStream.check(url) { message = why; return nil }
        do {
            var req = URLRequest(url: url, timeoutInterval: 90)
            req.setValue("audio/*, */*;q=0.5", forHTTPHeaderField: "Accept")
            let (tmp, resp) = try await SecureStream.session.download(for: req)
            let size: Int = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
            if size == 0 || size > 400_000_000 {
                try? FileManager.default.removeItem(at: tmp)
                message = size == 0 ? "The download was empty." : "That file is too big (over 400 MB)."
                return nil
            }
            var ext = (url.pathExtension).lowercased()
            if ext.isEmpty || ext.count > 5 { ext = ((resp.suggestedFilename ?? "") as NSString).pathExtension.lowercased() }
            if ext.isEmpty { ext = "mp3" }
            let dest = ExtAudio.folder.appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        } catch {
            message = "Download failed: \(error.localizedDescription)"
            return nil
        }
    }
}

struct AudioSearchSheet: View {
    @ObservedObject var model: PlayerModel
    @StateObject private var s: AudioSearchModel
    @Environment(\.dismiss) private var dismiss

    init(model: PlayerModel) {
        self.model = model
        _s = StateObject(wrappedValue: AudioSearchModel(title: model.title))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Name of the audio, movie or song", text: $s.query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search).onSubmit { Task { await s.search() } }
                    Button { Task { await s.search() } } label: {
                        HStack { Text("Search"); Spacer(); if s.busy { ProgressView() } }
                    }
                    .disabled(s.busy || s.query.trimmingCharacters(in: .whitespaces).isEmpty)
                    Text("Looks for long audio (over 10 minutes) that matches the title, on Internet Archive and any source you added. A pick is downloaded into the app and plays instead of the video's own sound; use the sync buttons to line it up.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                if let m = s.message { Section { Text(m).font(.system(size: 15)).foregroundStyle(.secondary) } }
                if !s.results.isEmpty {
                    Section("\(s.results.count) results") {
                        ForEach(s.results) { r in
                            Button {
                                Task {
                                    if let u = await s.fetch(r) {
                                        model.addAudio(url: u, name: r.title, owned: true)
                                        dismiss()
                                    }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(r.title).font(.system(size: 16)).lineLimit(2).multilineTextAlignment(.leading)
                                        Text((r.artist.isEmpty ? r.source : "\(r.artist) · \(r.source)") + (r.duration > 0 ? " · \(Int(r.duration) / 60):\(String(format: "%02d", Int(r.duration) % 60))" : ""))
                                            .font(.system(size: 12)).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if s.workingOn == r.id { ProgressView() } else { Image(systemName: "arrow.down.circle").font(.system(size: 20)) }
                                }
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(s.workingOn != nil)
                        }
                    }
                }
            }
            .navigationTitle("Search audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } } }
            .task { if s.results.isEmpty { await s.search() } }
        }
        .preferredColorScheme(.dark)
    }
}
