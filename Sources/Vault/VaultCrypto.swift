import Foundation
import CryptoKit
import CommonCrypto
import Security
import LocalAuthentication

// MARK: - The Vault (separate from the Files Safe)
//
//  Lock → key:      password / PIN / pattern  →  PBKDF2-HMAC-SHA512 (800,000 rounds, random salt)
//                   + a key that lives inside the Secure Enclave (never leaves this iPad)  →  HKDF-SHA256  →  wrapping key
//  Wrapping key:    AES-256-GCM encrypts a random 256-bit MASTER key. A wrong lock simply fails to open it (no stored hash to attack).
//  Files:           every file gets its own key (HKDF of the master key and a random salt) and is sealed in 1 MB AES-256-GCM chunks;
//                   each chunk is bound to its position and to "this is the last chunk", so reordering or cutting a file is detected.
//  Index:           names, sizes and dates are inside one AES-GCM sealed index. File names on disk are random.
//  Recovery:        a random 160-bit code (shown once) opens a second copy of the master key.
//  Face ID:         optional third copy, opened by a Keychain key that needs your face or finger.

enum VCred: String, Codable { case password, pin, pattern, both }

enum VErr: Error { case io, format, crypto, unavailable }

struct VHeader: Codable {
    var v: Int = 1
    var cred: VCred
    var iter: Int
    var salt: String
    var wrapSalt: String
    var device: Bool
    var wrapPw: String
    var recSalt: String?
    var wrapRec: String?
    var wrapBio: String?
    var created: Double
}

struct VItem: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var size: Int64
    var kind: String       // photo, video, audio, doc, note, other
    var added: Double
    var stored: String
}

enum VCrypto {
    static let hdrAAD = Data("PUV-hdr1".utf8)
    static let iterations = 800_000

    static func random(_ n: Int) -> Data {
        var d = Data(count: n)
        let r = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        if r != errSecSuccess { fatalError("no randomness") }
        return d
    }

    static func b64(_ d: Data) -> String { d.base64EncodedString() }
    static func unb64(_ s: String) -> Data { Data(base64Encoded: s) ?? Data() }

    static func pbkdf2(_ secret: String, salt: Data, iter: Int) -> Data {
        var out = [UInt8](repeating: 0, count: 64)
        let s = [UInt8](salt)
        _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.utf8.count, s, s.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), UInt32(iter), &out, 64)
        return Data(out)
    }

    // ---- Secure Enclave key (device-bound)

    static func deviceSecret(create: Bool) -> Data? {
        guard SecureEnclave.isAvailable else { return nil }
        do {
            if let blob = try? Data(contentsOf: VStore.deviceKeyURL) {
                let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob)
                return try derive(k)
            }
            guard create else { return nil }
            let k = try SecureEnclave.P256.KeyAgreement.PrivateKey()
            try k.dataRepresentation.write(to: VStore.deviceKeyURL, options: [.atomic, .completeFileProtection])
            return try derive(k)
        } catch { return nil }
    }

    private static func derive(_ k: SecureEnclave.P256.KeyAgreement.PrivateKey) throws -> Data {
        let sec = try k.sharedSecretFromKeyAgreement(with: k.publicKey)
        let key = sec.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("PU-Vault-device-v1".utf8), sharedInfo: Data(), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    // ---- wrapping

    static func wrapKey(secret: String, hdr: VHeader, device: Data?) -> SymmetricKey {
        let norm = secret.precomposedStringWithCompatibilityMapping
        var ikm = pbkdf2(norm, salt: unb64(hdr.salt), iter: hdr.iter)
        if let d = device { ikm.append(d) }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: unb64(hdr.wrapSalt),
                                      info: Data("PU-Vault-wrap-v1".utf8), outputByteCount: 32)
    }

    static func aad(_ cred: VCred) -> Data { hdrAAD + Data(cred.rawValue.utf8) }

    static func seal(_ plain: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard let c = try AES.GCM.seal(plain, using: key, authenticating: aad).combined else { throw VErr.crypto }
        return c
    }

    static func open(_ blob: Data, key: SymmetricKey, aad: Data) throws -> Data {
        try AES.GCM.open(try AES.GCM.SealedBox(combined: blob), using: key, authenticating: aad)
    }

    static func indexKey(_ master: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: Data(), info: Data("PU-Vault-index-v1".utf8), outputByteCount: 32)
    }

    // ---- recovery code (32 characters = 160 bits)

    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func newRecoveryCode() -> String {
        let bytes = [UInt8](random(20))
        var bits = 0, acc = 0
        var out = ""
        for b in bytes {
            acc = (acc << 8) | Int(b); bits += 8
            while bits >= 5 { bits -= 5; out.append(alphabet[(acc >> bits) & 31]) }
            acc &= (1 << bits) - 1
        }
        return out
    }

    static func prettyCode(_ c: String) -> String {
        stride(from: 0, to: c.count, by: 4).map { i -> String in
            let a = c.index(c.startIndex, offsetBy: i)
            let b = c.index(a, offsetBy: min(4, c.count - i))
            return String(c[a..<b])
        }.joined(separator: "-")
    }

    static func normalizeCode(_ s: String) -> String {
        String(s.uppercased().filter { $0.isLetter || $0.isNumber }.map { ch -> Character in
            switch ch { case "O": return "0"; case "I", "L": return "1"; default: return ch }
        })
    }

    static func recoveryKey(code: String, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(normalizeCode(code).utf8)), salt: salt,
                               info: Data("PU-Vault-recovery-v1".utf8), outputByteCount: 32)
    }

    // ---- Face ID / Touch ID copy

    private static let bioAccount = "pu_vault2_bio"

    static func bioAvailable() -> Bool {
        var e: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &e)
    }

    static func bioStore(_ key: Data) -> Bool {
        bioRemove()
        var err: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &err) else { return false }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: bioAccount,
                                kSecAttrAccessControl as String: ac, kSecValueData as String: key]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    /// Asks for your face or finger. Blocks until answered, so call it off the main thread.
    static func bioRead() -> Data? {
        let ctx = LAContext()
        ctx.localizedReason = "Open the Vault"
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: bioAccount,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                                kSecUseAuthenticationContext as String: ctx]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func bioRemove() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: bioAccount] as CFDictionary)
    }
}

// MARK: - files

enum VFile {
    static let magic = Data("PUV1".utf8)
    static let chunk = 1 << 20

    static func fileKey(_ master: SymmetricKey, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: salt, info: Data("PU-Vault-file-v1".utf8), outputByteCount: 32)
    }

    private static func nonce(_ i: UInt32) throws -> AES.GCM.Nonce {
        var d = Data(count: 12)
        d.withUnsafeMutableBytes { $0.storeBytes(of: i.littleEndian, as: UInt32.self) }
        return try AES.GCM.Nonce(data: d)
    }

    private static func aad(_ salt: Data, _ i: UInt32, _ last: Bool) -> Data {
        var a = magic
        a.append(salt)
        var n = i.littleEndian
        a.append(Data(bytes: &n, count: 4))
        a.append(last ? 1 : 0)
        return a
    }

    /// `read` hands over the next piece (up to 1 MB); an empty piece means the end.
    static func encrypt(read: () throws -> Data, to dst: URL, master: SymmetricKey) throws -> Int64 {
        FileManager.default.createFile(atPath: dst.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete])
        let w = try FileHandle(forWritingTo: dst)
        defer { try? w.close() }
        let salt = VCrypto.random(16)
        let key = fileKey(master, salt: salt)
        try w.write(contentsOf: magic + salt)
        var idx: UInt32 = 0
        var total: Int64 = 0
        var cur = try read()
        while true {
            let next = try read()
            let last = next.isEmpty
            let box = try AES.GCM.seal(cur, using: key, nonce: nonce(idx), authenticating: aad(salt, idx, last))
            var blob = box.ciphertext
            blob.append(box.tag)
            var n = UInt32(blob.count).littleEndian
            try w.write(contentsOf: Data(bytes: &n, count: 4))
            try w.write(contentsOf: blob)
            total += Int64(cur.count)
            idx += 1
            if last { break }
            cur = next
        }
        return total
    }

    static func encrypt(path: String, to dst: URL, master: SymmetricKey) throws -> Int64 {
        guard let r = FileHandle(forReadingAtPath: path) else { throw VErr.io }
        defer { try? r.close() }
        return try encrypt(read: { (try r.read(upToCount: chunk)) ?? Data() }, to: dst, master: master)
    }

    static func encrypt(data: Data, to dst: URL, master: SymmetricKey) throws -> Int64 {
        var given = false
        return try encrypt(read: { if given { return Data() }; given = true; return data }, to: dst, master: master)
    }

    static func decrypt(_ src: URL, master: SymmetricKey, sink: (Data) throws -> Void) throws {
        let r = try FileHandle(forReadingFrom: src)
        defer { try? r.close() }
        guard let head = try r.read(upToCount: 20), head.count == 20, Data(head.prefix(4)) == magic else { throw VErr.format }
        let salt = Data(head.suffix(16))
        let key = fileKey(master, salt: salt)
        func piece() throws -> Data? {
            let h = (try r.read(upToCount: 4)) ?? Data()
            if h.isEmpty { return nil }
            guard h.count == 4 else { throw VErr.format }
            let n = Int(h.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            guard n >= 16, n <= chunk + 16, let c = try r.read(upToCount: n), c.count == n else { throw VErr.format }
            return c
        }
        guard var cur = try piece() else { throw VErr.format }
        var idx: UInt32 = 0
        while true {
            let next = try piece()
            let box = try AES.GCM.SealedBox(nonce: nonce(idx), ciphertext: Data(cur.prefix(cur.count - 16)), tag: Data(cur.suffix(16)))
            try sink(try AES.GCM.open(box, using: key, authenticating: aad(salt, idx, next == nil)))
            idx += 1
            guard let nx = next else { break }
            cur = nx
        }
    }
}

// MARK: - storage on disk

enum VStore {
    static var root: URL {
        var u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("vault2", isDirectory: true)
        if !FileManager.default.fileExists(atPath: u.path) {
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            try? u.setResourceValues(rv)
        }
        return u
    }
    static var data: URL {
        let d = root.appendingPathComponent("data", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        }
        return d
    }
    static var headerURL: URL { root.appendingPathComponent("vault.hdr") }
    static var indexURL: URL { root.appendingPathComponent("index.pvi") }
    static var deviceKeyURL: URL { root.appendingPathComponent("dev.key") }

    static var tmp: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("vault2_view", isDirectory: true)
        if !FileManager.default.fileExists(atPath: u.path) {
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        }
        return u
    }
    static var incoming: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("vault2_in", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func clearTmp() {
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("vault2_view"))
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("vault2_in"))
    }

    static func loadHeader() -> VHeader? {
        guard let d = try? Data(contentsOf: headerURL) else { return nil }
        return try? JSONDecoder().decode(VHeader.self, from: d)
    }
    static func saveHeader(_ h: VHeader) throws {
        let d = try JSONEncoder().encode(h)
        try d.write(to: headerURL, options: [.atomic, .completeFileProtection])
    }

    static func loadIndex(master: SymmetricKey) -> [VItem] {
        guard let blob = try? Data(contentsOf: indexURL),
              let plain = try? VCrypto.open(blob, key: VCrypto.indexKey(master), aad: Data("PUV-index".utf8)) else { return [] }
        return (try? JSONDecoder().decode([VItem].self, from: plain)) ?? []
    }
    static func saveIndex(_ items: [VItem], master: SymmetricKey) throws {
        let plain = try JSONEncoder().encode(items)
        let blob = try VCrypto.seal(plain, key: VCrypto.indexKey(master), aad: Data("PUV-index".utf8))
        try blob.write(to: indexURL, options: [.atomic, .completeFileProtection])
    }

    static func destroyAll() {
        try? FileManager.default.removeItem(at: root)
        VCrypto.bioRemove()
        clearTmp()
    }

    /// Best effort: overwrite a file inside the app with zeros before deleting it (flash storage may still keep old blocks).
    static func wipeAndDelete(_ url: URL) {
        if url.path.hasPrefix(NSHomeDirectory()),
           let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64, size > 0,
           let h = try? FileHandle(forWritingTo: url) {
            let zero = Data(count: 1 << 20)
            var left = size
            while left > 0 {
                let n = Int(min(left, Int64(zero.count)))
                try? h.write(contentsOf: zero.prefix(n))
                left -= Int64(n)
            }
            try? h.synchronize()
            try? h.close()
        }
        try? FileManager.default.removeItem(at: url)
    }

    static func kind(of name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff", "bmp", "dng": return "photo"
        case "mp4", "mov", "m4v", "3gp", "avi", "mkv", "webm": return "video"
        case "mp3", "m4a", "wav", "aac", "flac", "ogg", "aiff", "caf": return "audio"
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf", "csv", "epub": return "doc"
        case "txt", "md": return "note"
        default: return "other"
        }
    }
}

// MARK: - wrong-lock policy

enum VPolicy {
    static let free = 5
    static let steps = [30, 60, 300, 900, 3600]
    private static let d = UserDefaults.standard

    static var eraseAfter: Int { get { d.integer(forKey: "vault2_erase") } set { d.set(newValue, forKey: "vault2_erase") } }
    static var graceSeconds: Int { get { d.object(forKey: "vault2_grace") == nil ? 0 : d.integer(forKey: "vault2_grace") } set { d.set(newValue, forKey: "vault2_grace") } }
    static var removeOriginals: Bool { get { d.object(forKey: "vault2_rmorig") == nil ? true : d.bool(forKey: "vault2_rmorig") } set { d.set(newValue, forKey: "vault2_rmorig") } }
    static var invisible: Bool { get { d.bool(forKey: "vault2_invisible") } set { d.set(newValue, forKey: "vault2_invisible") } }
    static var fails: Int { d.integer(forKey: "vault2_fails") }

    private static func mono() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }
    private static func bootSig() -> Double {
        var tv = timeval(); var sz = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        sysctl(&mib, 2, &tv, &sz, nil, 0)
        return Double(tv.tv_sec)
    }

    static func lockRemaining() -> Int {
        let step = d.integer(forKey: "vault2_lock")
        if step <= 0 { return 0 }
        if abs(d.double(forKey: "vault2_boot") - bootSig()) > 3 {      // restart: the wait starts over
            d.set(mono(), forKey: "vault2_start"); d.set(bootSig(), forKey: "vault2_boot"); return step
        }
        let left = Double(step) - (mono() - d.double(forKey: "vault2_start"))
        if left <= 0 { d.set(0, forKey: "vault2_lock"); return 0 }
        return Int(left.rounded(.up))
    }

    /// Counts the try BEFORE it is checked, so closing the app mid-check does not give a free guess.
    static func beginTry() { d.set(fails + 1, forKey: "vault2_fails") }

    static func success() { d.set(0, forKey: "vault2_fails"); d.set(0, forKey: "vault2_lock") }

    /// After a wrong try: returns tries left, or the wait in seconds.
    static func failed() -> (left: Int, wait: Int) {
        let f = fails
        if f > free {
            let step = steps[min(f - free - 1, steps.count - 1)]
            d.set(step, forKey: "vault2_lock"); d.set(mono(), forKey: "vault2_start"); d.set(bootSig(), forKey: "vault2_boot")
            return (0, step)
        }
        return (free - f + 1, 0)
    }

    static func fmtWait(_ s: Int) -> String {
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        if s >= 60 { return "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }
}
