import SwiftUI

struct DupGroup: Identifiable {
    let id: String
    let files: [DFile]
    var extraBytes: Int64 { files.dropFirst().reduce(0) { $0 + $1.size } }
}

func driveSize(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

@MainActor
final class DriveModel: ObservableObject {
    static let shared = DriveModel()
    @Published var files: [String: [DFile]] = [:]
    @Published var quotas: [String: DQuota] = [:]
    @Published var roots: [String: String] = [:]
    @Published var errors: [String: String] = [:]
    @Published var loading = false
    @Published var message: String?
    @Published var busy: String?

    private var auth: DriveAuth { DriveAuth.shared }

    func reload(_ only: [String]? = nil) async {
        loading = true
        defer { loading = false }
        let list = only ?? auth.accounts
        await withTaskGroup(of: (String, [DFile]?, DQuota?, String?, String?).self) { g in
            for e in list {
                g.addTask {
                    do {
                        async let f = DriveAPI.list(e)
                        async let q = DriveAPI.about(e)
                        async let r = DriveAPI.rootID(e)
                        return (e, try await f, try await q, try await r, nil)
                    } catch { return (e, nil, nil, nil, error.localizedDescription) }
                }
            }
            for await (e, f, q, r, err) in g {
                if let err { errors[e] = err; continue }
                errors[e] = nil
                files[e] = f; quotas[e] = q; roots[e] = r
            }
        }
        for e in Array(files.keys) where !auth.accounts.contains(e) { files[e] = nil; quotas[e] = nil; roots[e] = nil; errors[e] = nil }
    }

    func forget(_ email: String) {
        auth.remove(email)
        files[email] = nil; quotas[email] = nil; roots[email] = nil; errors[email] = nil
    }

    var all: [DFile] { auth.accounts.flatMap { files[$0] ?? [] }.filter { !$0.isFolder } }

    func folders(_ email: String) -> [String: DFile] {
        Dictionary((files[email] ?? []).filter { $0.isFolder }.map { ($0.fid, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func children(_ email: String, of folder: String) -> [DFile] { (files[email] ?? []).filter { $0.parents.contains(folder) } }

    func path(_ f: DFile) -> String {
        let fo = folders(f.email)
        var parts: [String] = []
        var p = f.parents.first
        var guardN = 0
        while let id = p, let d = fo[id], guardN < 40 { parts.insert(d.name, at: 0); p = d.parents.first; guardN += 1 }
        return parts.joined(separator: "/")
    }

    var totalLimit: Int64 { quotas.values.filter { $0.limit > 0 }.reduce(0) { $0 + $1.limit } }
    var totalUsed: Int64 { quotas.values.reduce(0) { $0 + $1.usage } }
    var limitedUsed: Int64 { quotas.values.filter { $0.limit > 0 }.reduce(0) { $0 + $1.usage } }

    /// Same content (checksum and size) in more than one mail id.
    func duplicates() -> [DupGroup] {
        let order = auth.accounts
        let groups = Dictionary(grouping: all.filter { !$0.md5.isEmpty && $0.size > 0 }, by: { $0.md5 + ":" + String($0.size) })
        return groups.compactMap { k, v -> DupGroup? in
            guard Set(v.map { $0.email }).count > 1 else { return nil }
            let s = v.sorted { (order.firstIndex(of: $0.email) ?? 0, $0.name) < (order.firstIndex(of: $1.email) ?? 0, $1.name) }
            return DupGroup(id: k, files: s)
        }.sorted { $0.extraBytes > $1.extraBytes }
    }

    /// Moves the other copies to the Trash after checking that the copy to keep is still there and unchanged.
    func trashOthers(_ groups: [(DupGroup, String)]) async {
        var done = 0, skipped = 0
        for (g, keepID) in groups {
            guard let keep = g.files.first(where: { $0.id == keepID }) else { skipped += 1; continue }
            busy = "Moving copies to the Trash… \(done + skipped + 1) of \(groups.count)"
            do {
                let now = try await DriveAPI.current(keep)
                guard !now.trashed, now.md5 == keep.md5 else { skipped += 1; continue }
                for f in g.files where f.id != keep.id { try await DriveAPI.trash(f) }
                done += 1
            } catch { message = error.localizedDescription; skipped += 1 }
        }
        busy = nil
        await reload()
        message = "\(done) set\(done == 1 ? "" : "s") cleaned" + (skipped > 0 ? ", \(skipped) skipped." : ".")
    }

    // MARK: file actions

    func run(_ text: String, _ work: () async throws -> Void, reload mails: [String]) async {
        busy = text
        do { try await work() } catch { message = error.localizedDescription }
        busy = nil
        await reload(mails)
    }

    func rename(_ f: DFile, _ name: String) async { await run("Renaming…", { try await DriveAPI.rename(f, name) }, reload: [f.email]) }
    func trash(_ f: DFile) async { await run("Moving to the Trash…", { try await DriveAPI.trash(f) }, reload: [f.email]) }

    /// Move or copy into any folder of any account. Another account means: download, upload, (move: Trash the original).
    func transfer(_ f: DFile, move: Bool, toEmail: String, parent: String) async {
        await run(move ? "Moving…" : "Copying…", {
            if toEmail == f.email {
                if f.parents.contains(parent) && move { return }
                if move { try await DriveAPI.move(f, to: parent) } else { try await DriveAPI.copy(f, to: parent) }
            } else {
                let tmp = try await DriveAPI.download(f, forBackup: true)
                defer { try? FileManager.default.removeItem(at: tmp) }
                var name = f.name, mime = f.mime
                if f.isNative, let e = DriveAPI.exportInfo(f.mime, forBackup: true) { name += "." + e.ext; mime = e.mime }
                try await DriveAPI.upload(toEmail, local: tmp, name: name, mime: mime, parent: parent)
                if move { try await DriveAPI.trash(f) }
            }
        }, reload: Array(Set([f.email, toEmail])))
    }
}
