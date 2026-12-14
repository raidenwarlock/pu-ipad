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
        if FileIdentity.coversAppRoot(url) { if ok { url.stopAccessingSecurityScopedResource() }; lastRejected = "That is this app's own folder, so its videos and songs are already listed."; return false }
        for s in a {
            guard let u = resolve(s, kind: kind) else { continue }
            if FileIdentity.same(u, url) || (s.isDir && FileIdentity.inside(url, of: u)) { return true }    // already linked, or inside a linked folder
        }
        guard let bm = try? url.bookmarkData() else { if ok { url.stopAccessingSecurityScopedResource() }; return false }
        let base = isDir ? PickedName.of(url) : url.lastPathComponent
        var name = base, n = 2
        let used = Set(a.map { $0.name }).union(taken)
        while used.contains(name) { name = (isDir ? base + " (\(n))" : (url.deletingPathExtension().lastPathComponent + " (\(n))." + url.pathExtension)); n += 1 }
        let src = Src(id: String(UUID().uuidString.prefix(8)).lowercased(), name: name, bookmark: bm, isDir: isDir)
        a.append(src); save(a, kind)
        lock.lock(); opened.insert(src.id); lock.unlock()
        return true
    }

    /// Renames a linked source (used when iPadOS did not give a real folder name).
    static func rename(_ id: String, kind: String, to new: String, taken: Set<String> = []) {
        var a = all(kind)
        guard let i = a.firstIndex(where: { $0.id == id }) else { return }
        var name = new, n = 2
        let used = Set(a.filter { $0.id != id }.map { $0.name }).union(taken)
        while used.contains(name) { name = new + " (\(n))"; n += 1 }
        a[i].name = name
        save(a, kind)
    }

    /// The id and name of the newest source, so a caller can offer a rename.
    static func newest(_ kind: String) -> Src? { all(kind).last }

    /// Why the last add was refused, for a message.
    nonisolated(unsafe) static var lastRejected: String?

    /// Removes sources that list the same files twice: the same folder linked two times, or a folder inside another linked folder.
    static func cleanup(_ kind: String) {
        let a = all(kind)
        guard a.count > 0 else { return }
        let urls = a.map { resolve($0, kind: kind) }
        var keep: [Src] = []
        for (i, s) in a.enumerated() {
            guard let u = urls[i] else { keep.append(s); continue }
            if FileIdentity.coversAppRoot(u) && s.isDir { continue }
            var dup = false
            for (j, p) in urls.enumerated() where j != i {
                guard let p else { continue }
                if j < i, FileIdentity.same(p, u) { dup = true; break }
                if a[j].isDir, FileIdentity.inside(u, of: p) { dup = true; break }
            }
            if !dup { keep.append(s) }
        }
        if keep.count != a.count { save(keep, kind) }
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

let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp", "mkv", "webm"]

/// File types the video pickers accept: everything the system calls a movie, plus MKV / WebM (which iOS doesn't list as movies).
let videoPickerTypes: [UTType] = {
    var t: [UTType] = [.movie, .audiovisualContent]
    for e in ["mkv", "webm"] {
        if let u = UTType(filenameExtension: e, conformingTo: .movie) { t.append(u) }
    }
    return t
}()


/// The real name of a folder picked with the Files picker. iPadOS often hands over the inside of an app's container,
/// whose last path part is just "Documents"; those names are replaced or, failing that, the person is asked.
enum PickedName {
    static let generic: Set<String> = ["Documents", "File Provider Storage", "Data", "Library", "tmp", ""]

    static func isGeneric(_ n: String) -> Bool { generic.contains(n) }

    static func of(_ url: URL) -> String {
        let rv = try? url.resourceValues(forKeys: [.localizedNameKey, .nameKey])
        let n = rv?.localizedName ?? rv?.name ?? url.lastPathComponent
        if n == "File Provider Storage" { return "On My iPad" }
        guard generic.contains(n) else { return n }
        // …/Containers/Data/Application/<id>/Documents: the container remembers which app it belongs to
        let c = url.pathComponents
        if let i = c.firstIndex(of: "Application"), i + 1 < c.count {
            let box = URL(fileURLWithPath: "/" + c[1...(i + 1)].joined(separator: "/"))
            let meta = box.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            if let d = try? Data(contentsOf: meta),
               let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
               let id = p["MCMMetadataIdentifier"] as? String { return nice(id) }
        }
        return n
    }

    private static func nice(_ bundleId: String) -> String {
        let known = ["google.chrome": "Chrome", "mobilesafari": "Safari", "firefox": "Firefox", "vlc": "VLC", "brave": "Brave",
                     "telegram": "Telegram", "whatsapp": "WhatsApp", "instagram": "Instagram", "youtube": "YouTube"]
        let l = bundleId.lowercased()
        for (k, v) in known where l.contains(k) { return v }
        let last = bundleId.split(separator: ".").last.map(String.init) ?? bundleId
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    /// Asks for a name (shown after the picker has closed).
    static func ask(current: String, _ done: @escaping @MainActor (String) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
                  var vc = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene.windows.first?.rootViewController else { return }
            while let p = vc.presentedViewController { vc = p }
            let a = UIAlertController(title: "Name this folder", message: "iPadOS did not say what this folder is called.", preferredStyle: .alert)
            a.addTextField { $0.text = current; $0.clearButtonMode = .whileEditing; $0.autocapitalizationType = .words }
            a.addAction(UIAlertAction(title: "Keep \"\(current)\"", style: .cancel))
            a.addAction(UIAlertAction(title: "Save", style: .default) { _ in
                let t = (a.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { Task { @MainActor in done(t) } }
            })
            vc.present(a, animated: true)
        }
    }
}


/// Is this the same folder as that one, even when iPadOS gave two different paths to it?
enum FileIdentity {
    private static func norm(_ u: URL) -> String { u.resolvingSymlinksInPath().standardizedFileURL.path }

    static func same(_ a: URL, _ b: URL) -> Bool {
        if norm(a) == norm(b) { return true }
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .volumeIdentifierKey]
        guard let ra = try? a.resourceValues(forKeys: keys), let rb = try? b.resourceValues(forKeys: keys),
              let ia = ra.fileResourceIdentifier, let ib = rb.fileResourceIdentifier,
              let va = ra.volumeIdentifier, let vb = rb.volumeIdentifier else { return false }
        return ia.isEqual(ib) && va.isEqual(vb)
    }

    /// `child` is somewhere inside `parent`
    static func inside(_ child: URL, of parent: URL) -> Bool { norm(child).hasPrefix(norm(parent) + "/") }

    static var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// The app's own folder (or one that contains it): its Music and Videos are already listed, so linking it would list them twice.
    static func coversAppRoot(_ u: URL) -> Bool { same(u, docs) || inside(docs, of: u) }
}
