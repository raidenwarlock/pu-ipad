import SwiftUI
import AVFoundation

/// Online songs saved on this iPad, so they play without the internet and never depend on a link that can expire.
@MainActor
final class OnlineDownloads: ObservableObject {
    static let shared = OnlineDownloads()

    struct Entry: Codable {
        let song: OnlineSong
        let file: String
        let bytes: Int64
        let at: Date
    }

    @Published private(set) var entries: [String: Entry] = [:]
    @Published private(set) var progress: [String: Double] = [:]        // song id → 0…1 while it downloads
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private let dir: URL
    private static let key = "music_online_downloads"
    private static let maxBytes: Int64 = 400_000_000

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var d = base.appendingPathComponent("OnlineDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true
        try? d.setResourceValues(rv)                                  // saved songs are not part of the iPad backup
        dir = d
        if let data = UserDefaults.standard.data(forKey: Self.key), let v = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = v.filter { FileManager.default.fileExists(atPath: d.appendingPathComponent($0.value.file).path) }
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    func has(_ id: String) -> Bool { entries[id] != nil }
    func url(for id: String) -> URL? {
        guard let e = entries[id] else { return nil }
        let u = dir.appendingPathComponent(e.file)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
    var songs: [OnlineSong] { entries.values.sorted { $0.at > $1.at }.map(\.song) }
    var totalBytes: Int64 { entries.values.reduce(0) { $0 + $1.bytes } }
    func bytes(_ id: String) -> Int64 { entries[id]?.bytes ?? 0 }

    static func sizeText(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    func remove(_ id: String) {
        tasks[id]?.cancel(); tasks[id] = nil; progress[id] = nil
        if let e = entries[id] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(e.file)) }
        entries[id] = nil
        save()
    }
    func removeAll() { for id in Array(entries.keys) { remove(id) } }
    func cancel(_ id: String) { tasks[id]?.cancel(); tasks[id] = nil; progress[id] = nil }

    /// Saves the audio at `url` for `song`. Returns nil when it worked, otherwise a short sentence saying why not.
    func download(_ song: OnlineSong, from url: URL, headers: [String: String]?) async -> String? {
        guard progress[song.id] == nil, entries[song.id] == nil else { return nil }
        guard SecureStream.allowed(url.absoluteString) else { return "That song's address is not a safe HTTPS link, so it was not saved." }
        if url.pathExtension.lowercased() == "m3u8" { return "This song streams in small pieces and can't be saved as one file." }
        progress[song.id] = 0
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
        defer {
            progress[song.id] = nil; tasks[song.id] = nil
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 40
        req.setValue(WebEngine.userAgent, forHTTPHeaderField: "User-Agent")
        headers?.forEach { req.setValue($1, forHTTPHeaderField: $0) }

        let id = song.id
        let fetch = Fetch { [weak self] p in Task { @MainActor in self?.progress[id] = p } }
        let session = URLSession(configuration: .default, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: req)
        tasks[id] = task
        let result: (URL, HTTPURLResponse)? = await withCheckedContinuation { c in
            fetch.finish = { c.resume(returning: $0) }
            task.resume()
        }
        guard let (tmp, http) = result else { return Task.isCancelled || tasks[id] == nil ? nil : "The download did not finish. Check the connection and try again." }
        guard (200..<300).contains(http.statusCode) else { try? FileManager.default.removeItem(at: tmp); return "The website refused the download (\(http.statusCode))." }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.hasPrefix("text/") || type.contains("html") || type.contains("json") || type.contains("mpegurl") {
            try? FileManager.default.removeItem(at: tmp)
            return "That link is not an audio file, so it was not saved."
        }
        if type.contains("webm") { try? FileManager.default.removeItem(at: tmp); return "This song is in a format (WebM) the iPad can't play offline." }

        let ext = Self.ext(url: url, type: type)
        let name = UUID().uuidString + "." + ext
        let dest = dir.appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: tmp, to: dest) } catch { return "Couldn't store the file." }
        let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
        if size < 20_000 { try? FileManager.default.removeItem(at: dest); return "The file that came back was too small to be a song." }
        let playable = (try? await AVURLAsset(url: dest).load(.isPlayable)) ?? false
        if !playable { try? FileManager.default.removeItem(at: dest); return "The saved file can't be played on this iPad, so it was removed." }
        entries[song.id] = Entry(song: song, file: name, bytes: size, at: Date())
        save()
        return nil
    }

    private static func ext(url: URL, type: String) -> String {
        let e = url.pathExtension.lowercased()
        if ["mp3", "m4a", "aac", "ogg", "opus", "wav", "flac", "mp4", "caf", "aif", "aiff"].contains(e) { return e }
        if type.contains("mpeg") && !type.contains("video") { return "mp3" }
        if type.contains("ogg") { return "ogg" }
        if type.contains("wav") { return "wav" }
        if type.contains("flac") { return "flac" }
        if type.contains("video/mp4") { return "mp4" }
        return "m4a"
    }

    /// URLSession's download callbacks (progress, finished file).
    private final class Fetch: NSObject, URLSessionDownloadDelegate {
        let onProgress: (Double) -> Void
        var finish: (((URL, HTTPURLResponse)?) -> Void)?
        private var done: (URL, HTTPURLResponse)?
        init(_ p: @escaping (Double) -> Void) { onProgress = p }

        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
            if w > OnlineDownloads.maxBytes { t.cancel(); return }
            if e > 0 { onProgress(min(1, Double(w) / Double(e))) }
        }
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
            // the system deletes this file when the method returns: move it first
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            if (try? FileManager.default.moveItem(at: loc, to: tmp)) != nil, let r = t.response as? HTTPURLResponse { done = (tmp, r) }
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let f = finish; finish = nil
            f?(error == nil ? done : nil)
        }
    }
}

/// The download button on the Now playing page.
struct DownloadButton: View {
    let song: OnlineSong
    @ObservedObject private var dl = OnlineDownloads.shared
    @EnvironmentObject var online: OnlinePlayer
    @EnvironmentObject var st: MusicSettings
    @State private var confirm = false

    var body: some View {
        let saved = dl.has(song.id)
        let p = dl.progress[song.id]
        Button {
            if saved { confirm = true }
            else if p != nil { dl.cancel(song.id) }
            else { online.downloadCurrent() }
        } label: {
            ZStack {
                Circle().fill(saved ? st.accentColor : Color.black.opacity(0.55))
                if let p {
                    Circle().trim(from: 0, to: max(0.04, p)).stroke(st.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90)).padding(5)
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                } else {
                    Image(systemName: saved ? "checkmark" : "arrow.down.to.line")
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(saved ? .black : .white)
                }
            }
            .frame(width: 44, height: 44)
        }
        .confirmationDialog("Saved on this iPad (\(OnlineDownloads.sizeText(dl.bytes(song.id))))", isPresented: $confirm, titleVisibility: .visible) {
            Button("Remove the saved copy", role: .destructive) { dl.remove(song.id) }
            Button("Keep it", role: .cancel) {}
        }
    }
}
