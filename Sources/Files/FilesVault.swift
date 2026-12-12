import SwiftUI
import UIKit
import CryptoKit
import CommonCrypto
import UserNotifications

// The Safe folder (Vault.kt, VaultPolicy.kt, VaultUi.kt).
// Files are encrypted with AES-256-GCM in 4 MB pieces; the key lives in the Keychain. The pattern only gates the screen,
// it is stored as a PBKDF2-HMAC-SHA256 hash (200,000 rounds). Wrong patterns are counted BEFORE they are checked,
// 4 are free, then the app locks for 30 s, 1 m, 5 m, 15 m and 1 h (the last repeats). A reboot restarts a running lock.

struct VEntry: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var dir: String
    var size: Int64
    var orig: String
    var added: Double
    var stored: String
}

enum VaultStore {
    /// paths waiting to be moved into the Safe once it is unlocked (set by More > Move to Safe folder)
    static var pendingAdd: [String]?

    struct Err: Error {}
    private static let chunk = 4 << 20

    static var root: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: u.appendingPathComponent("data"), withIntermediateDirectories: true)
        return u
    }
    static var data: URL { root.appendingPathComponent("data", isDirectory: true) }
    static var tmp: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("vault_view", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var isSetUp: Bool { Keychain.read("fs_vault_pw") != nil }

    private static var key: SymmetricKey {
        if let s = Keychain.read("fs_vault_key"), let d = Data(base64Encoded: s) { return SymmetricKey(data: d) }
        let k = SymmetricKey(size: .bits256)
        Keychain.write("fs_vault_key", k.withUnsafeBytes { Data($0) }.base64EncodedString())
        return k
    }

    // ---- index
    static func loadIndex() -> [VEntry] {
        guard let d = try? Data(contentsOf: root.appendingPathComponent("index.json")) else { return [] }
        return (try? JSONDecoder().decode([VEntry].self, from: d)) ?? []
    }
    static func saveIndex(_ e: [VEntry]) {
        if let d = try? JSONEncoder().encode(e) { try? d.write(to: root.appendingPathComponent("index.json"), options: .atomic) }
    }

    // ---- crypto
    static func encrypt(_ src: String, to dst: String) throws {
        guard let r = FileHandle(forReadingAtPath: src) else { throw Err() }
        FileManager.default.createFile(atPath: dst, contents: nil)
        guard let w = FileHandle(forWritingAtPath: dst) else { throw Err() }
        defer { try? r.close(); try? w.close() }
        let k = key
        while true {
            let piece = (try r.read(upToCount: chunk)) ?? Data()
            if piece.isEmpty { break }
            guard let c = try AES.GCM.seal(piece, using: k).combined else { throw Err() }
            var n = UInt32(c.count).littleEndian
            w.write(withUnsafeBytes(of: &n) { Data($0) })
            w.write(c)
        }
    }

    static func decrypt(_ src: String, sink: (Data) throws -> Void) throws {
        guard let r = FileHandle(forReadingAtPath: src) else { throw Err() }
        defer { try? r.close() }
        let k = key
        while true {
            let h = (try r.read(upToCount: 4)) ?? Data()
            if h.isEmpty { break }
            guard h.count == 4 else { throw Err() }
            let n = Int(h.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            guard n > 0, n < chunk + 64, let c = try r.read(upToCount: n), c.count == n else { throw Err() }
            try sink(try AES.GCM.open(try AES.GCM.SealedBox(combined: c), using: k))
        }
    }

    static func decryptToFile(_ e: VEntry, dst: String) -> Bool {
        FileManager.default.createFile(atPath: dst, contents: nil)
        guard let w = FileHandle(forWritingAtPath: dst) else { return false }
        defer { try? w.close() }
        do { try decrypt(data.appendingPathComponent(e.stored).path) { w.write($0) }; return true } catch { try? FileManager.default.removeItem(atPath: dst); return false }
    }

    static func decryptImage(_ e: VEntry, px: Int) -> UIImage? {
        guard e.size <= 40_000_000 else { return nil }
        var all = Data()
        do { try decrypt(data.appendingPathComponent(e.stored).path) { all.append($0) } } catch { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: px]
        guard let s = CGImageSourceCreateWithData(all as CFData, nil), let cg = CGImageSourceCreateThumbnailAtIndex(s, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    // ---- add / restore / delete

    /// Encrypts, records and then deletes the original. Folders add every file inside them.
    static func add(_ paths: [String]) -> (added: [VEntry], failed: Int) {
        var out: [VEntry] = []
        var failed = 0
        func one(_ p: String) {
            if Fs.isDir(p) {
                let kids = (try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []
                for k in kids where !k.hasPrefix(Fs.undoPrefix) { one(p + "/" + k) }
                if ((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? ["x"]).isEmpty { try? FileManager.default.removeItem(atPath: p) }
                return
            }
            let id = UUID().uuidString
            let stored = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24)).lowercased()
            let dst = data.appendingPathComponent(stored).path
            do {
                try encrypt(p, to: dst)
                let sz = (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int64) ?? 0
                out.append(VEntry(id: id, name: (p as NSString).lastPathComponent, dir: Fs.parent(p) ?? "/", size: sz, orig: p,
                                  added: Date().timeIntervalSince1970, stored: stored))
                saveIndex(loadIndex() + [out.last!])
                _ = Fs.delete(p)
            } catch { try? FileManager.default.removeItem(atPath: dst); failed += 1 }
        }
        for p in paths { one(p) }
        return (out, failed)
    }

    /// Back to the original folder, or Restored inside On My iPad when that is gone.
    static func restore(_ es: [VEntry]) -> Int {
        var n = 0
        var idx = loadIndex()
        for e in es {
            var dir = e.dir
            if !Fs.isDir(dir) { dir = FsAccess.docs + "/Restored"; try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
            let dst = Fs.unique(dir, e.name)
            var ok = decryptToFile(e, dst: dst)
            if !ok {   // the old folder may be read-only now
                let alt = FsAccess.docs + "/Restored"
                try? FileManager.default.createDirectory(atPath: alt, withIntermediateDirectories: true)
                ok = decryptToFile(e, dst: Fs.unique(alt, e.name))
            }
            if ok { try? FileManager.default.removeItem(at: data.appendingPathComponent(e.stored)); idx.removeAll { $0.id == e.id }; n += 1 }
        }
        saveIndex(idx)
        return n
    }

    static func delete(_ es: [VEntry]) {
        var idx = loadIndex()
        for e in es { try? FileManager.default.removeItem(at: data.appendingPathComponent(e.stored)); idx.removeAll { $0.id == e.id } }
        saveIndex(idx)
    }

    static func clearStaged() { try? FileManager.default.removeItem(at: tmp) }
}

// MARK: - pattern policy (VaultPolicy.kt)

enum VaultPolicy {
    static let freeTries = 4
    static let steps = [30, 60, 300, 900, 3600]
    private static let d = UserDefaults.standard

    enum Result { case ok, wrong(left: Int), locked(secs: Int) }

    private static func pbkdf2(_ pw: String, _ salt: Data, _ iter: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        let s = [UInt8](salt)
        _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw, pw.utf8.count, s, s.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iter), &out, 32)
        return out
    }

    static func setPattern(_ p: String) {
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let iter = 200_000
        let h = pbkdf2(p, salt, iter)
        Keychain.write("fs_vault_pw", "\(iter):\(salt.base64EncodedString()):\(Data(h).base64EncodedString())")
        d.set(0, forKey: "vp_fails"); d.set(0, forKey: "vp_lock")
    }

    private static func verify(_ p: String) -> Bool {
        guard let s = Keychain.read("fs_vault_pw") else { return false }
        let a = s.split(separator: ":").map(String.init)
        guard a.count == 3, let it = Int(a[0]), let salt = Data(base64Encoded: a[1]), let hash = Data(base64Encoded: a[2]) else { return false }
        let h = pbkdf2(p, salt, it)
        var diff: UInt8 = h.count == hash.count ? 0 : 1
        for (x, y) in zip(h, [UInt8](hash)) { diff |= x ^ y }
        return diff == 0
    }

    private static func mono() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }
    private static func bootSig() -> Double {
        var tv = timeval(); var sz = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        sysctl(&mib, 2, &tv, &sz, nil, 0)
        return Double(tv.tv_sec)
    }

    /// Seconds left of a running lock (0 = free to try).
    static func lockRemaining() -> Int {
        let step = d.integer(forKey: "vp_lock")
        if step <= 0 { return 0 }
        let boot = d.double(forKey: "vp_boot")
        if abs(boot - bootSig()) > 3 { d.set(mono(), forKey: "vp_start"); d.set(bootSig(), forKey: "vp_boot"); return step }   // reboot: starts over
        let left = Double(step) - (mono() - d.double(forKey: "vp_start"))
        if left <= 0 { d.set(0, forKey: "vp_lock"); return 0 }
        return Int(left.rounded(.up))
    }

    static func check(_ p: String) -> Result {
        let rem = lockRemaining()
        if rem > 0 { return .locked(secs: rem) }
        let f = d.integer(forKey: "vp_fails") + 1
        d.set(f, forKey: "vp_fails")
        d.set(d.integer(forKey: "vp_report") + 1, forKey: "vp_report")
        d.set(Date().timeIntervalSince1970, forKey: "vp_last")
        if verify(p) {
            d.set(0, forKey: "vp_fails")
            d.set(d.integer(forKey: "vp_report") - 1, forKey: "vp_report")
            return .ok
        }
        if f > freeTries {
            let step = steps[min(f - freeTries - 1, steps.count - 1)]
            d.set(step, forKey: "vp_lock"); d.set(mono(), forKey: "vp_start"); d.set(bootSig(), forKey: "vp_boot")
            notify(d.integer(forKey: "vp_report"))
            return .locked(secs: step)
        }
        return .wrong(left: freeTries - f + 1)
    }

    /// "N wrong pattern attempt(s) since your last unlock (latest <date>)", shown once.
    static func takeFailReport() -> String? {
        let n = d.integer(forKey: "vp_report")
        guard n > 0 else { return nil }
        let t = d.double(forKey: "vp_last")
        d.set(0, forKey: "vp_report")
        return "\(n) wrong pattern attempt(s) since your last unlock (latest \(fsDate(t)))"
    }

    static func fmtWait(_ s: Int) -> String {
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        if s >= 60 { return "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }

    static func askNotifications() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
    private static func notify(_ n: Int) {
        let c = UNMutableNotificationContent()
        c.title = "Safe folder: wrong pattern x\(n)"
        c.body = "Someone entered the wrong pattern. The Safe is locked for a while."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "vault_wrong", content: c, trigger: nil))
    }

    static var invisible: Bool { get { d.bool(forKey: "vp_invisible") } set { d.set(newValue, forKey: "vp_invisible") } }
}

// MARK: - 3x3 pattern lock

struct PatternLock: View {
    var invisible = false
    var error = false
    var disabled = false
    let onDone: ([Int]) -> Void
    @State private var path: [Int] = []
    @State private var cur: CGPoint?

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            let cell = s / 3
            let pts: [CGPoint] = (0..<9).map { CGPoint(x: (CGFloat($0 % 3) + 0.5) * cell, y: (CGFloat($0 / 3) + 0.5) * cell) }
            Canvas { ctx, _ in
                let col: Color = error ? FC.red : FC.blue
                if !invisible, path.count > 0 {
                    var l = Path()
                    l.move(to: pts[path[0]])
                    for i in path.dropFirst() { l.addLine(to: pts[i]) }
                    if let c = cur, !disabled { l.addLine(to: c) }
                    ctx.stroke(l, with: .color(col.opacity(0.85)), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
                for i in 0..<9 {
                    let on = !invisible && path.contains(i)
                    let r: CGFloat = on ? 13 : 9
                    ctx.fill(Path(ellipseIn: CGRect(x: pts[i].x - r, y: pts[i].y - r, width: r * 2, height: r * 2)), with: .color(on ? col : Color.white.opacity(0.55)))
                    if on { ctx.stroke(Path(ellipseIn: CGRect(x: pts[i].x - 24, y: pts[i].y - 24, width: 48, height: 48)), with: .color(col.opacity(0.4)), lineWidth: 2) }
                }
            }
            .frame(width: s, height: s)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if disabled { return }
                    cur = v.location
                    for i in 0..<9 where hypot(pts[i].x - v.location.x, pts[i].y - v.location.y) < cell * 0.3 && !path.contains(i) {
                        if let last = path.last {
                            // a line across a dot picks the dot in the middle
                            let ax = last % 3, ay = last / 3, bx = i % 3, by = i / 3
                            if (bx - ax) % 2 == 0, (by - ay) % 2 == 0, abs(bx - ax) == 2 || abs(by - ay) == 2 {
                                let mid = ((ay + by) / 2) * 3 + (ax + bx) / 2
                                if !path.contains(mid) { path.append(mid); UISelectionFeedbackGenerator().selectionChanged() }
                            }
                        }
                        path.append(i)
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                }
                .onEnded { _ in
                    cur = nil
                    let p = path
                    if !p.isEmpty && !disabled { onDone(p) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { path = [] }
                })
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - the Safe screen

@MainActor
final class VaultModel: ObservableObject {
    @Published var entries: [VEntry] = []
    @Published var selection = Set<String>()
    @Published var busy = false
    @Published var msg: String?
    @Published var invisible = VaultPolicy.invisible { didSet { VaultPolicy.invisible = invisible } }

    func load() { entries = VaultStore.loadIndex().sorted { $0.added > $1.added } }

    func add(_ paths: [String]) {
        busy = true
        Task { [self] in
            let r = await Task.detached(priority: .userInitiated) { VaultStore.add(paths) }.value
            busy = false; load()
            msg = r.failed > 0 ? "\(r.added.count) added, \(r.failed) failed" : "Moved \(r.added.count) item(s) to the Safe"
        }
    }
    func restore(_ es: [VEntry]) {
        busy = true; selection.removeAll()
        Task { [self] in
            let n = await Task.detached(priority: .userInitiated) { VaultStore.restore(es) }.value
            busy = false; load(); msg = "Restored \(n) item(s)"
        }
    }
    func delete(_ es: [VEntry]) {
        selection.removeAll()
        Task { [self] in await Task.detached { VaultStore.delete(es) }.value; load(); msg = "Deleted" }
    }
}

struct VaultHost: View {
    @EnvironmentObject var m: FilesModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var vm = VaultModel()
    @State private var unlocked = false
    @State private var setUp = VaultStore.isSetUp

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !setUp { VaultCreate(done: { setUp = true; unlocked = true }, cancel: { dismiss() }) }
            else if !unlocked { VaultLockScreen(unlock: { unlocked = true }, cancel: { dismiss() }) }
            else { VaultMain(vm: vm, lock: { lockNow() }, close: { lockNow(); dismiss() }) }
            if phase != .active { Color.black.ignoresSafeArea() }   // nothing on the app switcher
        }
        .preferredColorScheme(.dark)
        .onChange(of: phase) { _, p in if p != .active { VaultStore.clearStaged(); if p == .background { unlocked = false } } }
        .onDisappear { VaultStore.clearStaged(); m.refreshAll() }
    }

    private func lockNow() { VaultStore.clearStaged(); unlocked = false; vm.selection.removeAll() }
}

struct VaultCreate: View {
    let done: () -> Void
    let cancel: () -> Void
    @State private var first: String?
    @State private var err: String?
    var body: some View {
        VStack(spacing: 22) {
            HStack { Button(action: cancel) { Image(systemName: "xmark").font(.system(size: 18)).foregroundStyle(.white).frame(width: 44, height: 44) }; Spacer() }
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(FC.blue)
            Text(first == nil ? "Draw a pattern" : "Draw it again to confirm").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
            Text(err ?? "Connect at least 4 dots. This hides your Safe folder; keep it to yourself.").font(.system(size: 14)).foregroundStyle(err == nil ? FC.sub : FC.red)
                .multilineTextAlignment(.center).padding(.horizontal, 30)
            PatternLock(error: err != nil) { p in
                let s = p.map(String.init).joined()
                if p.count < 4 { err = "Connect at least 4 dots"; return }
                if let f = first {
                    if f == s { VaultPolicy.setPattern(s); VaultPolicy.askNotifications(); done() }
                    else { err = "The patterns don't match. Start again."; first = nil }
                } else { err = nil; first = s }
            }.frame(maxWidth: 320).padding(.horizontal, 30)
            Spacer()
        }
    }
}

struct VaultLockScreen: View {
    let unlock: () -> Void
    let cancel: () -> Void
    @State private var msg = ""
    @State private var err = false
    @State private var wait = VaultPolicy.lockRemaining()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 22) {
            HStack { Button(action: cancel) { Image(systemName: "xmark").font(.system(size: 18)).foregroundStyle(.white).frame(width: 44, height: 44) }; Spacer() }
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(wait > 0 ? FC.red : FC.blue)
            Text("Safe folder").font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
            Text(wait > 0 ? "Too many wrong patterns. Try again in \(VaultPolicy.fmtWait(wait))" : (msg.isEmpty ? "Draw your pattern" : msg))
                .font(.system(size: 14)).foregroundStyle(err || wait > 0 ? FC.red : FC.sub).multilineTextAlignment(.center).padding(.horizontal, 30)
            PatternLock(invisible: VaultPolicy.invisible, error: err, disabled: wait > 0) { p in
                switch VaultPolicy.check(p.map(String.init).joined()) {
                case .ok: unlock()
                case .wrong(let left): err = true; msg = "Wrong pattern. \(left) free \(left == 1 ? "try" : "tries") left"; UINotificationFeedbackGenerator().notificationOccurred(.error)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { err = false }
                case .locked(let s): wait = s; err = true; UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            }.frame(maxWidth: 320).padding(.horizontal, 30)
            Spacer()
        }
        .onReceive(tick) { _ in wait = VaultPolicy.lockRemaining(); if wait == 0 { err = false } }
    }
}

struct VaultMain: View {
    @ObservedObject var vm: VaultModel
    let lock: () -> Void
    let close: () -> Void
    @State private var showPicker = false
    @State private var askDelete = false
    @State private var report: String?
    @State private var view: URL?
    @State private var changing = false
    private let cols = [GridItem(.adaptive(minimum: 130), spacing: 3)]

    var body: some View {
        VStack(spacing: 0) {
            header
            if let r = report {
                HStack { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(FC.amber); Text(r).font(.system(size: 13)).foregroundStyle(.white); Spacer()
                    Button { report = nil } label: { Image(systemName: "xmark").foregroundStyle(FC.sub) } }
                    .padding(12).background(FC.card)
            }
            if vm.entries.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "lock.shield").font(.system(size: 44)).foregroundStyle(FC.sub)
                    Text("Your Safe is empty").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    Text("Tap + to hide files here. They are also deleted if you uninstall this app or clear its data, so keep a copy of anything you can't lose.")
                        .font(.system(size: 13)).foregroundStyle(FC.sub).multilineTextAlignment(.center).padding(.horizontal, 40)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 3) { ForEach(vm.entries) { e in VaultCell(e: e, vm: vm, open: { open(e) }) } }.padding(3).padding(.bottom, 90)
                }
            }
            if !vm.selection.isEmpty {
                HStack {
                    bar("arrow.uturn.backward", "Restore") { vm.restore(vm.entries.filter { vm.selection.contains($0.id) }) }
                    bar("trash", "Delete", tint: FC.red) { askDelete = true }
                }.padding(.top, 8).padding(.bottom, 14).background(FC.card)
            }
        }
        .overlay { if vm.busy { ProgressView().tint(.white).padding(24).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 14)) } }
        .overlay(alignment: .bottom) { if let t = vm.msg { ToastBubble(text: t).padding(.bottom, 90).task { try? await Task.sleep(nanoseconds: 2_200_000_000); vm.msg = nil } } }
        .onAppear {
            vm.load(); report = VaultPolicy.takeFailReport()
            if let p = VaultStore.pendingAdd { VaultStore.pendingAdd = nil; vm.add(p) }
        }
        .sheet(isPresented: $showPicker) { VaultPicker { vm.add($0) } }
        .sheet(isPresented: $changing) { VaultCreate(done: { changing = false }, cancel: { changing = false }) }
        .fullScreenCover(item: Binding(get: { view.map { FilesURL(url: $0) } }, set: { view = $0?.url })) { FilesQuickLook(url: $0.url) }
        .alert("Delete \(vm.selection.count) item(s) for good?", isPresented: $askDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { vm.delete(vm.entries.filter { vm.selection.contains($0.id) }) }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { if vm.selection.isEmpty { close() } else { vm.selection.removeAll() } } label: {
                Image(systemName: vm.selection.isEmpty ? "chevron.left" : "xmark").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white).frame(width: 44, height: 44)
            }
            Text(vm.selection.isEmpty ? "Safe folder" : "Selected \(vm.selection.count) item(s)").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
            Spacer()
            if vm.selection.isEmpty {
                Button { showPicker = true } label: { Image(systemName: "plus").font(.system(size: 20, weight: .medium)).foregroundStyle(.white).frame(width: 44, height: 44) }
                Menu {
                    Button { changing = true } label: { Label("Change pattern", systemImage: "lock.rotation") }
                    Button { vm.invisible.toggle() } label: { Label("Invisible pattern: \(vm.invisible ? "ON" : "OFF")", systemImage: "eye.slash") }
                    Button { lock() } label: { Label("Lock now", systemImage: "lock.fill") }
                } label: { Image(systemName: "ellipsis").font(.system(size: 19, weight: .bold)).foregroundStyle(.white).frame(width: 44, height: 44) }
            } else {
                Button { vm.selection = vm.selection.count == vm.entries.count ? [] : Set(vm.entries.map { $0.id }) } label: {
                    Image(systemName: "checkmark.circle").font(.system(size: 20)).foregroundStyle(.white).frame(width: 44, height: 44)
                }
            }
        }
        .padding(.horizontal, 10).frame(height: 52)
    }

    private func bar(_ sf: String, _ t: String, tint: Color = .white, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { VStack(spacing: 4) { Image(systemName: sf).font(.system(size: 20)); Text(t).font(.system(size: 11)) }.foregroundStyle(tint).frame(maxWidth: .infinity) }.buttonStyle(.plain)
    }

    /// Decrypts into a temporary copy, which is wiped when the Safe locks or closes.
    private func open(_ e: VEntry) {
        if !vm.selection.isEmpty { vm.selection.formSymmetricDifference([e.id]); return }
        vm.busy = true
        Task { @MainActor in
            let dst = VaultStore.tmp.appendingPathComponent(e.id + "_" + e.name).path
            let ok = await Task.detached(priority: .userInitiated) { VaultStore.decryptToFile(e, dst: dst) }.value
            vm.busy = false
            if ok { view = URL(fileURLWithPath: dst) } else { vm.msg = "Could not open this file" }
        }
    }
}

struct VaultCell: View {
    let e: VEntry
    @ObservedObject var vm: VaultModel
    let open: () -> Void
    @State private var img: UIImage?
    var body: some View {
        let sel = vm.selection.contains(e.id)
        let k = FsRules.kind(e.name)
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay(
                ZStack {
                    if let i = img { Image(uiImage: i).resizable().scaledToFill() }
                    else {
                        fsKindColor(k).opacity(0.85)
                        VStack(spacing: 6) {
                            Image(systemName: fsKindIcon(k)).font(.system(size: 28)).foregroundStyle(.white)
                            Text(e.name).font(.system(size: 11)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.center).padding(.horizontal, 6)
                        }
                    }
                }
            )
            .clipped()
            .overlay { if sel { Color(red: 0.18, green: 0.5, blue: 1).opacity(0.35) } }
            .overlay(alignment: .topLeading) {
                if !vm.selection.isEmpty { Image(systemName: sel ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(sel ? fcol(0x2F80FF) : .white).padding(6) }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .onLongPressGesture(minimumDuration: 0.4) { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); vm.selection.formSymmetricDifference([e.id]) }
            .task(id: e.id) {
                guard k == 1 else { return }
                let ent = e
                img = await Task.detached(priority: .utility) { VaultStore.decryptImage(ent, px: 400) }.value
            }
    }
}

/// Pick what to hide: a small browser with tick circles.
struct VaultPicker: View {
    let onPick: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var items: [FsItem] = []
    @State private var picked = Set<String>()
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(path.isEmpty ? "Cancel" : "Back") { if path.isEmpty { dismiss() } else { up() } }.foregroundStyle(FC.blue)
                Spacer()
                Text(path.isEmpty ? "Choose a place" : (path as NSString).lastPathComponent).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Spacer()
                Text("Back").opacity(0)
            }.padding(16)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if path.isEmpty {
                        ForEach(FsAccess.all) { l in
                            Button { go(l.path) } label: { HStack { Image(systemName: "folder.fill").foregroundStyle(FC.folder); Text(l.name).foregroundStyle(.white); Spacer(); Image(systemName: "chevron.right").foregroundStyle(FC.sub) }.padding(16).contentShape(Rectangle()) }.buttonStyle(.plain)
                        }
                    } else {
                        ForEach(items) { f in
                            HStack(spacing: 12) {
                                Button { if picked.contains(f.path) { picked.remove(f.path) } else { picked.insert(f.path) } } label: {
                                    Image(systemName: picked.contains(f.path) ? "checkmark.circle.fill" : "circle").font(.system(size: 22)).foregroundStyle(picked.contains(f.path) ? FC.blue : FC.sub)
                                }.buttonStyle(.plain)
                                Button { if f.isDir { go(f.path) } else if picked.contains(f.path) { picked.remove(f.path) } else { picked.insert(f.path) } } label: {
                                    HStack { Image(systemName: f.isDir ? "folder.fill" : fsKindIcon(FsRules.kind(f.name))).foregroundStyle(f.isDir ? FC.folder : fsKindColor(FsRules.kind(f.name)))
                                        Text(f.name).foregroundStyle(.white).lineLimit(1); Spacer()
                                        if f.isDir { Image(systemName: "chevron.right").foregroundStyle(FC.sub) } else { Text(fsSize(f.size)).font(.system(size: 12)).foregroundStyle(FC.sub) } }
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }.padding(.horizontal, 16).padding(.vertical, 10)
                        }
                    }
                }
            }
            if !picked.isEmpty {
                Button { onPick(Array(picked)); dismiss() } label: {
                    Text("Move to Safe (\(picked.count))").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 14).background(fcol(0x1E88E5), in: Capsule())
                }.buttonStyle(.plain).padding(16)
            }
        }
        .background(FC.card).presentationBackground(FC.card)
    }
    private func go(_ p: String) {
        path = p; picked.removeAll()
        Task { @MainActor in
            let list = await Task.detached { Fs.list(p).items }.value
            items = FsRules.sorted(list, key: 0, asc: true, hidden: false)
        }
    }
    private func up() {
        if let l = FsAccess.location(of: path), l.path == path { path = ""; items = [] } else { go(Fs.parent(path) ?? "") }
    }
}
