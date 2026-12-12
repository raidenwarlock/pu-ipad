import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// Music and videos are kept in the app's Documents folder, which shows up in the Files app
/// (UIFileSharingEnabled), so you can also drop files in there from a PC or the Files app.
enum Library {
    static func folder(_ name: String) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func files(in name: String, extensions: Set<String>) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder(name), includingPropertiesForKeys: nil)) ?? []
        return all.filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Copies picked files into the library. Never overwrites: adds " (1)" like the Android app.
    static func importFiles(_ urls: [URL], into name: String) {
        let dir = folder(name)
        for src in urls {
            let ok = src.startAccessingSecurityScopedResource()
            defer { if ok { src.stopAccessingSecurityScopedResource() } }
            var dest = dir.appendingPathComponent(src.lastPathComponent)
            var n = 1
            while FileManager.default.fileExists(atPath: dest.path) {
                let base = src.deletingPathExtension().lastPathComponent
                dest = dir.appendingPathComponent("\(base) (\(n)).\(src.pathExtension)")
                n += 1
            }
            try? FileManager.default.copyItem(at: src, to: dest)
        }
    }
}

/// Folders and single files you point to. They are played where they are (never copied) and remembered as security-scoped bookmarks.
enum LinkedMedia {
    struct Src: Codable, Identifiable { var id: String; var name: String; var bookmark: Data; var isDir: Bool }
    private static let lock = NSLock()
    private static var opened = Set<String>()
    private static func key(_ kind: String) -> String { "linked_" + kind }

    static func all(_ kind: String) -> [Src] {
        guard let d = UserDefaults.standard.data(forKey: key(kind)), let a = try? JSONDecoder().decode([Src].self, from: d) else { return [] }
        return a
    }
    private static func save(_ a: [Src], _ kind: String) {
        if let d = try? JSONEncoder().encode(a) { UserDefaults.standard.set(d, forKey: key(kind)) }
    }

    /// The real location, with access switched on for as long as the app runs.
    static func resolve(_ s: Src, kind: String) -> URL? {
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: s.bookmark, bookmarkDataIsStale: &stale) else { return nil }
        lock.lock(); let first = opened.insert(s.id).inserted; lock.unlock()
        if first { _ = u.startAccessingSecurityScopedResource() }
        if stale, let nb = try? u.bookmarkData() {
            var a = all(kind)
            if let i = a.firstIndex(where: { $0.id == s.id }) { a[i].bookmark = nb; save(a, kind) }
        }
        return u
    }

    /// Links a picked file or folder. `taken` = names that already exist at the top level (so a video folder name stays unique).
    @discardableResult
    static func add(_ url: URL, kind: String, taken: Set<String> = []) -> Bool {
        let ok = url.startAccessingSecurityScopedResource()
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        var a = all(kind)
        for s in a where resolve(s, kind: kind)?.path == url.path { return true }
        guard let bm = try? url.bookmarkData() else { if ok { url.stopAccessingSecurityScopedResource() }; return false }
        var name = url.lastPathComponent, n = 2
        let used = Set(a.map { $0.name }).union(taken)
        while used.contains(name) { name = (isDir ? url.lastPathComponent + " (\(n))" : (url.deletingPathExtension().lastPathComponent + " (\(n))." + url.pathExtension)); n += 1 }
        let src = Src(id: String(UUID().uuidString.prefix(8)).lowercased(), name: name, bookmark: bm, isDir: isDir)
        a.append(src); save(a, kind)
        lock.lock(); opened.insert(src.id); lock.unlock()
        return true
    }

    static func remove(_ id: String, kind: String) {
        var a = all(kind)
        if let s = a.first(where: { $0.id == id }), let u = resolve(s, kind: kind) { u.stopAccessingSecurityScopedResource() }
        a.removeAll { $0.id == id }
        save(a, kind)
    }

    /// Video paths ("Folder/sub/a.mp4") whose first part is a linked folder or file resolve to the real location.
    static func videoURL(_ rel: String) -> URL? {
        let parts = rel.split(separator: "/", maxSplits: 1).map(String.init)
        guard let first = parts.first, let s = all("video").first(where: { $0.name == first }), let base = resolve(s, kind: "video") else { return nil }
        if !s.isDir { return base }
        return parts.count > 1 ? base.appendingPathComponent(parts[1]) : base
    }
}

let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp"]
