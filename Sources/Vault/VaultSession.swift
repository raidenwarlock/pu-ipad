import SwiftUI
import CryptoKit
import UIKit
import PhotosUI
import UniformTypeIdentifiers

/// Everything the Vault screens need. The master key only exists in memory while the Vault is open.
@MainActor
final class VaultSession: ObservableObject {
    static let shared = VaultSession()

    enum State { case none, locked, open }
    enum Unlock { case ok, wrong(left: Int), locked(secs: Int), failed(String), erased }
    private enum Opened { case key(SymmetricKey), wrong, noDevice }

    @Published var state: State = .none
    @Published var items: [VItem] = []
    @Published var busy = false
    @Published var busyText = ""
    @Published var header: VHeader?
    @Published var toast: String?
    @Published var mustReset = false

    private var master: SymmetricKey?
    private var leftAt: Date?

    init() { VStore.clearTmp(); refresh() }

    func refresh() {
        header = VStore.loadHeader()
        state = master != nil ? .open : (header == nil ? .none : .locked)
    }

    var cred: VCred { header?.cred ?? .password }
    var hasBio: Bool { header?.wrapBio != nil }

    func say(_ t: String) {
        toast = t
        Task { try? await Task.sleep(nanoseconds: 2_200_000_000); if toast == t { toast = nil } }
    }

    // MARK: create

    /// Returns the recovery code (shown once), or nil when something failed.
    func create(cred: VCred, secret: String, bio: Bool) async -> String? {
        busy = true; busyText = "Creating the Vault…"
        defer { busy = false }
        let result: (VHeader, SymmetricKey, String)? = await Task.detached(priority: .userInitiated) { () -> (VHeader, SymmetricKey, String)? in
            let masterKey = SymmetricKey(size: .bits256)
            let masterData = masterKey.withUnsafeBytes { Data($0) }
            let device = VCrypto.deviceSecret(create: true)
            var h = VHeader(cred: cred, iter: VCrypto.iterations, salt: VCrypto.b64(VCrypto.random(32)),
                            wrapSalt: VCrypto.b64(VCrypto.random(32)), device: device != nil, wrapPw: "", created: Date().timeIntervalSince1970)
            let wk = VCrypto.wrapKey(secret: secret, hdr: h, device: device)
            guard let wrapped = try? VCrypto.seal(masterData, key: wk, aad: VCrypto.aad(cred)) else { return nil }
            h.wrapPw = VCrypto.b64(wrapped)
            let code = VCrypto.newRecoveryCode()
            let rs = VCrypto.random(32)
            guard let rw = try? VCrypto.seal(masterData, key: VCrypto.recoveryKey(code: code, salt: rs), aad: VCrypto.hdrAAD) else { return nil }
            h.recSalt = VCrypto.b64(rs); h.wrapRec = VCrypto.b64(rw)
            if bio, VCrypto.bioAvailable() {
                let bk = VCrypto.random(32)
                if VCrypto.bioStore(bk), let bw = try? VCrypto.seal(masterData, key: SymmetricKey(data: bk), aad: VCrypto.hdrAAD) {
                    h.wrapBio = VCrypto.b64(bw)
                }
            }
            do { try VStore.saveHeader(h); try VStore.saveIndex([], master: masterKey) } catch { return nil }
            return (h, masterKey, code)
        }.value
        guard let r = result else { return nil }
        header = r.0
        master = r.1
        items = []
        VPolicy.success()
        return r.2
    }

    /// Called once the new recovery code has been saved by the user.
    func finishSetup() { if master != nil { state = .open } }

    // MARK: unlock

    func unlock(secret: String) async -> Unlock {
        guard let h = header else { return .failed("No Vault found.") }
        let rem = VPolicy.lockRemaining()
        if rem > 0 { return .locked(secs: rem) }
        VPolicy.beginTry()
        busy = true; busyText = "Unlocking…"
        defer { busy = false }
        let opened: Opened = await Task.detached(priority: .userInitiated) { () -> Opened in
            var dev: Data? = nil
            if h.device {
                dev = VCrypto.deviceSecret(create: false)
                if dev == nil { return .noDevice }
            }
            let wk = VCrypto.wrapKey(secret: secret, hdr: h, device: dev)
            guard let m = try? VCrypto.open(VCrypto.unb64(h.wrapPw), key: wk, aad: VCrypto.aad(h.cred)) else { return .wrong }
            return .key(SymmetricKey(data: m))
        }.value
        switch opened {
        case .key(let k):
            openWith(k)
            VPolicy.success()
            return .ok
        case .noDevice:
            return .failed("This iPad's device key is not available, so the Vault cannot be opened here.")
        case .wrong:
            break
        }
        let f = VPolicy.failed()
        if VPolicy.eraseAfter > 0, VPolicy.fails >= VPolicy.eraseAfter {
            destroy()
            return .erased
        }
        return f.wait > 0 ? .locked(secs: f.wait) : .wrong(left: f.left)
    }

    func unlockRecovery(code: String) async -> Bool {
        guard let h = header, let salt = h.recSalt, let w = h.wrapRec else { return false }
        busy = true; busyText = "Checking the code…"
        defer { busy = false }
        let m: Data? = await Task.detached(priority: .userInitiated) {
            try? VCrypto.open(VCrypto.unb64(w), key: VCrypto.recoveryKey(code: code, salt: VCrypto.unb64(salt)), aad: VCrypto.hdrAAD)
        }.value
        guard let m else { return false }
        openWith(SymmetricKey(data: m))
        VPolicy.success()
        mustReset = true          // opened without the lock: set a new one right away
        return true
    }

    func unlockBio() async -> Bool {
        guard let h = header, let w = h.wrapBio else { return false }
        let m: Data? = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let bk = VCrypto.bioRead() else { return nil }
            return try? VCrypto.open(VCrypto.unb64(w), key: SymmetricKey(data: bk), aad: VCrypto.hdrAAD)
        }.value
        guard let m else { return false }
        openWith(SymmetricKey(data: m))
        return true
    }

    /// Checks a lock without counting it as a wrong try (used before changing the lock).
    func verify(secret: String) async -> Bool {
        guard let h = header else { return false }
        return await Task.detached(priority: .userInitiated) { () -> Bool in
            var dev: Data? = nil
            if h.device { dev = VCrypto.deviceSecret(create: false); if dev == nil { return false } }
            let wk = VCrypto.wrapKey(secret: secret, hdr: h, device: dev)
            return (try? VCrypto.open(VCrypto.unb64(h.wrapPw), key: wk, aad: VCrypto.aad(h.cred))) != nil
        }.value
    }

    private func openWith(_ k: SymmetricKey) {
        master = k
        items = VStore.loadIndex(master: k).sorted { $0.added > $1.added }
        state = .open
    }

    // MARK: lock

    func lock() {
        master = nil
        items = []
        ThumbCache.shared.clear()
        VStore.clearTmp()
        if header != nil { state = .locked } else { state = .none }
    }

    func appWentBackground() {
        guard state == .open else { return }
        if VPolicy.graceSeconds == 0 { lock() } else { leftAt = Date() }
    }

    func appBecameActive() {
        defer { leftAt = nil }
        if state == .open, let t = leftAt, Date().timeIntervalSince(t) > Double(VPolicy.graceSeconds) { lock() }
    }

    // MARK: change the lock / recovery code / Face ID (Vault must be open)

    func changeLock(cred: VCred, secret: String) async -> Bool {
        guard let m = master, let cur = header else { return false }
        busy = true; busyText = "Changing the lock…"
        defer { busy = false }
        let md = m.withUnsafeBytes { Data($0) }
        let out: VHeader? = await Task.detached(priority: .userInitiated) { () -> VHeader? in
            var h = cur
            let device = VCrypto.deviceSecret(create: true)
            h.cred = cred
            h.iter = VCrypto.iterations
            h.salt = VCrypto.b64(VCrypto.random(32))
            h.wrapSalt = VCrypto.b64(VCrypto.random(32))
            h.device = device != nil
            let wk = VCrypto.wrapKey(secret: secret, hdr: h, device: device)
            guard let w = try? VCrypto.seal(md, key: wk, aad: VCrypto.aad(cred)) else { return nil }
            h.wrapPw = VCrypto.b64(w)
            do { try VStore.saveHeader(h) } catch { return nil }
            return h
        }.value
        guard let nh = out else { return false }
        header = nh
        VPolicy.success()
        return true
    }

    /// A new recovery code (the old one stops working).
    func newRecoveryCode() async -> String? {
        guard let m = master, var h = header else { return nil }
        let md = m.withUnsafeBytes { Data($0) }
        let code = VCrypto.newRecoveryCode()
        let rs = VCrypto.random(32)
        guard let w = try? VCrypto.seal(md, key: VCrypto.recoveryKey(code: code, salt: rs), aad: VCrypto.hdrAAD) else { return nil }
        h.recSalt = VCrypto.b64(rs); h.wrapRec = VCrypto.b64(w)
        do { try VStore.saveHeader(h) } catch { return nil }
        header = h
        return code
    }

    func setBio(_ on: Bool) async -> Bool {
        guard let m = master, var h = header else { return false }
        if !on { VCrypto.bioRemove(); h.wrapBio = nil; try? VStore.saveHeader(h); header = h; return true }
        guard VCrypto.bioAvailable() else { return false }
        let md = m.withUnsafeBytes { Data($0) }
        let bk = VCrypto.random(32)
        guard VCrypto.bioStore(bk), let w = try? VCrypto.seal(md, key: SymmetricKey(data: bk), aad: VCrypto.hdrAAD) else { return false }
        h.wrapBio = VCrypto.b64(w)
        do { try VStore.saveHeader(h) } catch { return false }
        header = h
        return true
    }

    func destroy() {
        master = nil
        items = []
        ThumbCache.shared.clear()
        VStore.destroyAll()
        for k in ["vault2_fails", "vault2_lock"] { UserDefaults.standard.removeObject(forKey: k) }
        header = nil
        state = .none
    }

    // MARK: add files

    /// Encrypts files (from the Files picker or the Photos picker). Returns how many went in.
    func add(urls: [URL], deleteOriginals: Bool, scoped: Bool) async -> (ok: Int, failed: Int) {
        guard let m = master else { return (0, urls.count) }
        busy = true; busyText = "Encrypting…"
        defer { busy = false }
        let del = deleteOriginals
        let res: [(VItem?, URL)] = await Task.detached(priority: .userInitiated) { () -> [(VItem?, URL)] in
            var out: [(VItem?, URL)] = []
            for u in urls {
                let ok = scoped ? u.startAccessingSecurityScopedResource() : true
                defer { if scoped && ok { u.stopAccessingSecurityScopedResource() } }
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    out.append((nil, u)); continue
                }
                let stored = VCrypto.random(12).map { String(format: "%02x", $0) }.joined() + ".pv"
                let dst = VStore.data.appendingPathComponent(stored)
                do {
                    let size = try VFile.encrypt(path: u.path, to: dst, master: m)
                    let name = u.lastPathComponent
                    out.append((VItem(id: UUID().uuidString, name: name, size: size, kind: VStore.kind(of: name),
                                      added: Date().timeIntervalSince1970, stored: stored), u))
                    if del || !scoped { VStore.wipeAndDelete(u) }
                } catch {
                    try? FileManager.default.removeItem(at: dst)
                    out.append((nil, u))
                }
            }
            return out
        }.value
        let added = res.compactMap { $0.0 }
        if !added.isEmpty {
            items.insert(contentsOf: added, at: 0)
            persist()
        }
        return (added.count, res.count - added.count)
    }

    /// Photos picked from the library (copied to a private temporary folder first, then encrypted and wiped).
    func addPhotos(_ picks: [PhotosPickerItem]) async -> (ok: Int, failed: Int) {
        var urls: [URL] = []
        busy = true; busyText = "Reading the photos…"
        for p in picks {
            if let f = try? await p.loadTransferable(type: VaultPicked.self) { urls.append(f.url) }
        }
        busy = false
        if urls.isEmpty { return (0, picks.count) }
        let r = await add(urls: urls, deleteOriginals: true, scoped: false)
        return (r.ok, r.failed + (picks.count - urls.count))
    }

    func saveNote(existing: VItem?, title: String, text: String) -> Bool {
        guard let m = master else { return false }
        let stored = VCrypto.random(12).map { String(format: "%02x", $0) }.joined() + ".pv"
        let dst = VStore.data.appendingPathComponent(stored)
        let data = Data(text.utf8)
        do {
            let size = try VFile.encrypt(data: data, to: dst, master: m)
            var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = "Note" }
            if !name.lowercased().hasSuffix(".txt") { name += ".txt" }
            let it = VItem(id: existing?.id ?? UUID().uuidString, name: name, size: size, kind: "note",
                           added: existing?.added ?? Date().timeIntervalSince1970, stored: stored)
            if let e = existing, let i = items.firstIndex(where: { $0.id == e.id }) {
                try? FileManager.default.removeItem(at: VStore.data.appendingPathComponent(e.stored))
                items[i] = it
            } else {
                items.insert(it, at: 0)
            }
            persist()
            return true
        } catch { try? FileManager.default.removeItem(at: dst); return false }
    }

    // MARK: read

    func decryptToTemp(_ it: VItem) async -> URL? {
        guard let m = master else { return nil }
        let src = VStore.data.appendingPathComponent(it.stored)
        let dir = VStore.tmp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        let dst = dir.appendingPathComponent(it.name)
        busy = true; busyText = "Decrypting…"
        defer { busy = false }
        let ok: Bool = await Task.detached(priority: .userInitiated) {
            FileManager.default.createFile(atPath: dst.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete])
            guard let w = try? FileHandle(forWritingTo: dst) else { return false }
            defer { try? w.close() }
            do { try VFile.decrypt(src, master: m) { try w.write(contentsOf: $0) }; return true } catch { return false }
        }.value
        if !ok { try? FileManager.default.removeItem(at: dir); return nil }
        return dst
    }

    func readNote(_ it: VItem) -> String? {
        guard let m = master else { return nil }
        var all = Data()
        do { try VFile.decrypt(VStore.data.appendingPathComponent(it.stored), master: m) { all.append($0) } } catch { return nil }
        return String(data: all, encoding: .utf8)
    }

    var masterKey: SymmetricKey? { master }

    nonisolated static func makeThumb(_ it: VItem, master m: SymmetricKey, px: Int) -> UIImage? {
        guard it.kind == "photo", it.size <= 40_000_000 else { return nil }
        var all = Data()
        do { try VFile.decrypt(VStore.data.appendingPathComponent(it.stored), master: m) { all.append($0) } } catch { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: px]
        guard let src = CGImageSourceCreateWithData(all as CFData, nil), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: edit

    func delete(_ list: [VItem]) {
        for it in list { try? FileManager.default.removeItem(at: VStore.data.appendingPathComponent(it.stored)) }
        let ids = Set(list.map { $0.id })
        items.removeAll { ids.contains($0.id) }
        persist()
    }

    func rename(_ it: VItem, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = items.firstIndex(where: { $0.id == it.id }) else { return }
        items[i].name = n
        items[i].kind = VStore.kind(of: n) == "other" && items[i].kind == "note" ? "note" : VStore.kind(of: n)
        persist()
    }

    private func persist() {
        guard let m = master else { return }
        do { try VStore.saveIndex(items, master: m) } catch { say("Could not save the list.") }
    }
}

// MARK: - helpers

final class ThumbCache {
    static let shared = ThumbCache()
    private let c = NSCache<NSString, UIImage>()
    init() { c.countLimit = 120 }
    func get(_ k: String) -> UIImage? { c.object(forKey: k as NSString) }
    func set(_ k: String, _ i: UIImage) { c.setObject(i, forKey: k as NSString) }
    func clear() { c.removeAllObjects() }
}

/// A photo or video taken out of the Photos picker as a file in a private temporary folder.
struct VaultPicked: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .item) { f in SentTransferredFile(f.url) } importing: { r in
            let dst = VStore.incoming.appendingPathComponent(UUID().uuidString + "_" + r.file.lastPathComponent)
            try FileManager.default.copyItem(at: r.file, to: dst)
            return VaultPicked(url: dst)
        }
    }
}
