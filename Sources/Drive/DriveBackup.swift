import SwiftUI

/// Copies your Drive files into this app's folder (Files app › On My iPad › probably useless › Drive Backup › mail id), keeping the folders.
/// Files that were already copied and have not changed are skipped.
@MainActor
final class DriveBackup: ObservableObject {
    static let shared = DriveBackup()
    @Published var running = false
    @Published var done = 0
    @Published var total = 0
    @Published var current = ""
    @Published var summary: String = UserDefaults.standard.string(forKey: "drive.backup.summary") ?? ""
    private var cancelled = false

    var root: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Drive Backup", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func manifestURL(_ email: String) -> URL {
        let d = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? FileManager.default.temporaryDirectory
        return d.appendingPathComponent("drivebackup_" + WebText.fnv(email) + ".json")
    }

    private func clean(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "_" : t
    }

    func localSize() -> Int64 {
        var n: Int64 = 0
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let u as URL in e { n += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        return n
    }

    func cancel() { cancelled = true }

    func start(_ emails: [String], exportDocs: Bool, keepAwake: Bool) {
        if running { return }
        running = true; cancelled = false; done = 0; total = 0; current = ""
        if keepAwake { BackgroundKeeper.shared.update(wanted: true) }
        UIApplication.shared.isIdleTimerDisabled = true
        Task { @MainActor in
            await self.work(emails, exportDocs)
            UIApplication.shared.isIdleTimerDisabled = false
            if keepAwake { BackgroundKeeper.shared.update(wanted: false) }
            self.running = false
            self.current = ""
        }
    }

    private func work(_ emails: [String], _ exportDocs: Bool) async {
        let m = DriveModel.shared
        await m.reload(emails)
        var jobs: [(DFile, String)] = []
        for e in emails {
            for f in m.files[e] ?? [] where !f.isFolder {
                if f.isNative && (!exportDocs || DriveAPI.exportInfo(f.mime, forBackup: true) == nil) { continue }
                jobs.append((f, m.path(f)))
            }
        }
        total = jobs.count
        var manifests: [String: [String: [String]]] = [:]       // email -> file id -> [signature, relative path]
        for e in emails {
            let flat = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: manifestURL(e)))) ?? [:]
            manifests[e] = flat.mapValues { $0.components(separatedBy: "\u{1}") }
        }
        var fresh = 0, skipped = 0, failed = 0
        var used = Set<String>()
        func save(_ e: String) {
            let flat = (manifests[e] ?? [:]).mapValues { $0.joined(separator: "\u{1}") }
            if let d = try? JSONEncoder().encode(flat) { try? d.write(to: manifestURL(e), options: .atomic) }
        }
        for (f, path) in jobs {
            if cancelled { break }
            current = f.name
            let sig = (f.md5.isEmpty ? String(f.modified?.timeIntervalSince1970 ?? 0) : f.md5) + ":" + String(f.size)
            var name = clean(f.name)
            if f.isNative, let ex = DriveAPI.exportInfo(f.mime, forBackup: true), !name.lowercased().hasSuffix("." + ex.ext) { name += "." + ex.ext }
            let dirRel = path.split(separator: "/").map { clean(String($0)) }.joined(separator: "/")
            var rel = (dirRel.isEmpty ? "" : dirRel + "/") + name
            if let old = manifests[f.email]?[f.fid], old.count == 2, old[0] == sig,
               FileManager.default.fileExists(atPath: root.appendingPathComponent(f.email).appendingPathComponent(old[1]).path) {
                skipped += 1; done += 1; used.insert(f.email + "/" + old[1]); continue
            }
            if used.contains(f.email + "/" + rel) {
                let ns = name as NSString
                let ext = ns.pathExtension
                rel = (dirRel.isEmpty ? "" : dirRel + "/") + ns.deletingPathExtension + " (" + String(f.fid.prefix(6)) + ")" + (ext.isEmpty ? "" : "." + ext)
            }
            do {
                let tmp = try await DriveAPI.download(f, forBackup: true)
                let dest = root.appendingPathComponent(f.email).appendingPathComponent(rel)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                manifests[f.email, default: [:]][f.fid] = [sig, rel]
                used.insert(f.email + "/" + rel)
                fresh += 1
            } catch { failed += 1 }
            done += 1
            if done % 20 == 0 { emails.forEach(save) }
        }
        emails.forEach(save)
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        summary = (cancelled ? "Stopped " : "Finished ") + f.string(from: Date()) + " · \(fresh) copied, \(skipped) already there" + (failed > 0 ? ", \(failed) failed" : "")
        UserDefaults.standard.set(summary, forKey: "drive.backup.summary")
    }
}
