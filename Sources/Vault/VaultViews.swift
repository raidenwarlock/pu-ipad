import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import UIKit

private let vAccent = PU.cyan
private let vRed = Color(red: 1, green: 0.32, blue: 0.32)

// MARK: - root

struct VaultRoot: View {
    let close: () -> Void
    @ObservedObject private var s = VaultSession.shared
    @Environment(\.scenePhase) private var phase
    @State private var recording = false

    private func captured() -> Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.contains { $0.screen.isCaptured }
    }

    var body: some View {
        ZStack {
            PU.bg.ignoresSafeArea()
            switch s.state {
            case .none: VaultSetup(close: leave)
            case .locked: VaultLock(close: leave)
            case .open: VaultMain(close: leave)
            }
            if s.busy {
                ZStack {
                    Color.black.opacity(0.55).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().tint(.white).controlSize(.large)
                        Text(s.busyText).font(.system(size: 15)).foregroundStyle(.white)
                    }
                    .padding(24)
                    .background(RoundedRectangle(cornerRadius: 16).fill(PU.card))
                }
            }
            if let t = s.toast {
                VStack {
                    Spacer()
                    Text(t).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(Capsule().fill(Color(white: 0.18)))
                        .padding(.bottom, 40)
                }
                .allowsHitTesting(false)
            }
            if phase != .active || recording {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 10) {
                        Image(systemName: recording ? "eye.slash.fill" : "lock.fill").font(.system(size: 40)).foregroundStyle(PU.sub)
                        if recording { Text("Hidden while the screen is recorded").font(.system(size: 15)).foregroundStyle(PU.sub) }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { s.refresh(); recording = captured() }
        .onDisappear { s.lock() }
        .onChange(of: phase) { _, p in
            if p == .background { s.appWentBackground() } else if p == .active { s.appBecameActive() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in s.lock() }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in recording = captured() }
    }

    private func leave() { s.lock(); close() }
}

// MARK: - entering a lock

enum SecretKind { case password, pin, pattern }

enum VWeak {
    static func pin(_ p: String) -> String? {
        if p.count < 6 { return "Use at least 6 digits." }
        let d = p.compactMap { $0.wholeNumberValue }
        if Set(d).count == 1 { return "Not all the same digit." }
        var up = true, down = true
        for i in 1..<d.count {
            if d[i] != d[i - 1] + 1 { up = false }
            if d[i] != d[i - 1] - 1 { down = false }
        }
        if up || down { return "Not a simple run like 123456." }
        return nil
    }

    static func password(_ p: String) -> (text: String, color: Color, ok: Bool) {
        let common = ["password", "12345678", "qwertyui", "11111111", "iloveyou", "abcdefgh", "letmein1", "admin123"]
        if p.count < 8 { return ("Too short: use at least 8 characters", vRed, false) }
        if common.contains(where: { p.lowercased().contains($0) }) { return ("Too common", vRed, false) }
        var classes = 0
        if p.contains(where: { $0.isLowercase }) { classes += 1 }
        if p.contains(where: { $0.isUppercase }) { classes += 1 }
        if p.contains(where: { $0.isNumber }) { classes += 1 }
        if p.contains(where: { !$0.isLetter && !$0.isNumber }) { classes += 1 }
        if p.count >= 14 || (p.count >= 12 && classes >= 3) { return ("Strong", Color.green, true) }
        if p.count >= 10 && classes >= 2 { return ("Good", Color.yellow, true) }
        return ("Fair: longer is safer", Color.orange, true)
    }
}

struct PinPad: View {
    @Binding var pin: String
    let maxLen: Int
    var disabled = false

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                ForEach(0..<max(min(pin.count + 1, maxLen), 6), id: \.self) { i in
                    Circle().fill(i < pin.count ? vAccent : Color.white.opacity(0.18)).frame(width: 14, height: 14)
                }
            }
            .frame(height: 20)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 18), count: 3), spacing: 14) {
                ForEach(1...9, id: \.self) { n in key(String(n)) }
                Color.clear.frame(height: 62)
                key("0")
                Button {
                    if !pin.isEmpty { pin.removeLast() }
                } label: {
                    Image(systemName: "delete.left").font(.system(size: 22)).foregroundStyle(.white)
                        .frame(width: 78, height: 62)
                }
                .disabled(disabled)
            }
        }
        .opacity(disabled ? 0.4 : 1)
    }

    private func key(_ d: String) -> some View {
        Button {
            if pin.count < maxLen { pin.append(d); UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        } label: {
            Text(d).font(.system(size: 28, weight: .medium)).foregroundStyle(.white)
                .frame(width: 78, height: 62)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.09)))
        }
        .disabled(disabled)
    }
}

/// One way of entering a lock. With `confirm` it asks twice and checks that the lock is not too weak.
struct SecretPrompt: View {
    let kind: SecretKind
    let confirm: Bool
    let actionTitle: String
    var disabled = false
    var invisiblePattern = false
    let onSecret: (String) -> Void

    @State private var pw1 = ""
    @State private var pw2 = ""
    @State private var pin = ""
    @State private var pinFirst: String?
    @State private var patFirst: String?
    @State private var note: String?
    @State private var patBad = false
    @FocusState private var focus: Bool

    var body: some View {
        VStack(spacing: 16) {
            switch kind {
            case .password: passwordBody
            case .pin: pinBody
            case .pattern: patternBody
            }
            if let n = note {
                Text(n).font(.system(size: 14)).foregroundStyle(vRed).multilineTextAlignment(.center)
            }
        }
    }

    // password
    private var passwordBody: some View {
        VStack(spacing: 12) {
            SecureField(confirm ? "New password" : "Password", text: $pw1)
                .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focus)
                .padding(14).background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.09)))
                .submitLabel(confirm ? .next : .go)
                .onSubmit { if !confirm { submitPassword() } }
            if confirm {
                SecureField("Repeat the password", text: $pw2)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(14).background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.09)))
                    .onSubmit { submitPassword() }
                if !pw1.isEmpty {
                    let w = VWeak.password(pw1)
                    HStack { Circle().fill(w.color).frame(width: 9, height: 9); Text(w.text).font(.system(size: 13)).foregroundStyle(w.color); Spacer() }
                }
                Text("Longer is stronger. A phrase of four or more random words is easy to remember and very hard to guess.")
                    .font(.system(size: 12)).foregroundStyle(PU.sub)
            }
            Button(actionTitle) { submitPassword() }
                .buttonStyle(VBigButton())
                .disabled(disabled || pw1.isEmpty)
        }
        .onAppear { focus = true }
    }

    private func submitPassword() {
        if disabled || pw1.isEmpty { return }
        if confirm {
            let w = VWeak.password(pw1)
            if !w.ok { note = w.text; return }
            if pw1 != pw2 { note = "The two passwords are different."; return }
        }
        note = nil
        let v = pw1
        pw1 = ""; pw2 = ""
        onSecret(v)
    }

    // pin
    private var pinBody: some View {
        VStack(spacing: 18) {
            if confirm { Text(pinFirst == nil ? "Choose a PIN (6 to 12 digits)" : "Repeat the PIN").font(.system(size: 15)).foregroundStyle(PU.sub) }
            PinPad(pin: $pin, maxLen: 12, disabled: disabled)
            Button(confirm && pinFirst == nil ? "Next" : actionTitle) { submitPin() }
                .buttonStyle(VBigButton())
                .disabled(disabled || pin.count < (confirm ? 6 : 4))
        }
    }

    private func submitPin() {
        if confirm {
            if pinFirst == nil {
                if let w = VWeak.pin(pin) { note = w; return }
                note = nil; pinFirst = pin; pin = ""
                return
            }
            if pin != pinFirst { note = "The PINs are different. Start again."; pin = ""; pinFirst = nil; return }
        }
        note = nil
        let v = pin
        pin = ""; pinFirst = nil
        onSecret(v)
    }

    // pattern
    private var patternBody: some View {
        VStack(spacing: 14) {
            if confirm { Text(patFirst == nil ? "Draw a pattern through at least 6 dots" : "Draw it again").font(.system(size: 15)).foregroundStyle(PU.sub) }
            PatternLock(invisible: invisiblePattern && !confirm, error: patBad, disabled: disabled) { path in
                let v = path.map(String.init).joined(separator: "-")
                if confirm {
                    if patFirst == nil {
                        if path.count < 6 { flash("Connect at least 6 dots."); return }
                        patFirst = v; note = nil
                        return
                    }
                    if v != patFirst { patFirst = nil; flash("The patterns are different. Start again."); return }
                }
                note = nil
                patFirst = nil
                onSecret(v)
            }
            .frame(maxWidth: 340)
        }
    }

    private func flash(_ t: String) {
        note = t; patBad = true
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { patBad = false }
    }
}

struct VBigButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(.black)
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 14).fill(vAccent))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - choosing and entering a NEW lock (setup and "change lock")

struct NewLockFlow: View {
    var showBio: Binding<Bool>? = nil
    let onDone: (VCred, String) -> Void

    @State private var stage = 0
    @State private var cred: VCred = .password
    @State private var pw = ""

    var body: some View {
        VStack(spacing: 18) {
            if stage == 0 {
                Text("Choose how the Vault locks").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                VStack(spacing: 10) {
                    option(.password, "Password", "Letters, numbers, symbols. The strongest single lock.", "textformat.abc")
                    option(.pin, "PIN", "6 to 12 digits.", "number")
                    option(.pattern, "Pattern", "Draw through at least 6 dots. Quick, but the weakest.", "circle.grid.3x3.fill")
                    option(.both, "Password + pattern", "Both are needed. The strongest choice.", "lock.shield.fill")
                }
                if let b = showBio, VCrypto.bioAvailable() {
                    Toggle(isOn: b) {
                        Text("Also open with Face ID / Touch ID").font(.system(size: 15)).foregroundStyle(.white)
                    }
                    .tint(vAccent).padding(.top, 6)
                }
            } else {
                HStack {
                    Button { stage = stage == 2 ? 1 : 0; pw = "" } label: { Label("Back", systemImage: "chevron.left").font(.system(size: 15)) }
                    Spacer()
                }
                if cred == .both {
                    Text(stage == 1 ? "Step 1 of 2: password" : "Step 2 of 2: pattern").font(.system(size: 13)).foregroundStyle(PU.sub)
                }
                switch cred {
                case .password:
                    SecretPrompt(kind: .password, confirm: true, actionTitle: "Continue") { onDone(.password, "pwd:" + $0) }
                case .pin:
                    SecretPrompt(kind: .pin, confirm: true, actionTitle: "Continue") { onDone(.pin, "pin:" + $0) }
                case .pattern:
                    SecretPrompt(kind: .pattern, confirm: true, actionTitle: "Continue") { onDone(.pattern, "pat:" + $0) }
                case .both:
                    if stage == 1 {
                        SecretPrompt(kind: .password, confirm: true, actionTitle: "Next") { pw = $0; stage = 2 }
                    } else {
                        SecretPrompt(kind: .pattern, confirm: true, actionTitle: "Continue") { onDone(.both, "pwd:" + pw + "|pat:" + $0) }
                    }
                }
            }
        }
    }

    private func option(_ c: VCred, _ title: String, _ sub: String, _ icon: String) -> some View {
        Button { cred = c; stage = 1 } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 22)).foregroundStyle(vAccent).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    Text(sub).font(.system(size: 13)).foregroundStyle(PU.sub).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(PU.sub)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(PU.card))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(PU.stroke, lineWidth: 1))
        }
    }
}

// MARK: - setup

struct VaultSetup: View {
    let close: () -> Void
    @ObservedObject private var s = VaultSession.shared
    @State private var intro = true
    @State private var bio = false
    @State private var code: String?
    @State private var saved = false
    @State private var err: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                HStack { closeButton; Spacer() }
                if let c = code {
                    recovery(c)
                } else if intro {
                    introBody
                } else {
                    NewLockFlow(showBio: $bio) { cred, secret in
                        Task {
                            if let c = await s.create(cred: cred, secret: secret, bio: bio) { code = c }
                            else { err = "Could not create the Vault. Try again." }
                        }
                    }
                    if let e = err { Text(e).foregroundStyle(vRed).font(.system(size: 14)) }
                }
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
    }

    private var closeButton: some View {
        Button(action: close) { Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).frame(width: 40, height: 40) }
    }

    private var introBody: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill").font(.system(size: 64)).foregroundStyle(vAccent).padding(.top, 20)
            Text("Vault").font(.system(size: 30, weight: .bold)).foregroundStyle(.white)
            Text("A separate, heavily encrypted safe for photos, videos, documents and notes. It has its own lock and is not connected to the Files Safe.")
                .font(.system(size: 15)).foregroundStyle(PU.sub).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 10) {
                point("AES-256 encryption with a separate key for every file")
                point("The lock is stretched 800,000 times and tied to this iPad's Secure Enclave, so a copy of the files cannot be cracked elsewhere")
                point("File names and sizes are encrypted too")
                point("Locks itself when you leave, and hides from screen recordings and the app switcher")
                point("A recovery code is the only way back if you forget the lock. There is no other way to open it.")
            }
            .padding(16).background(RoundedRectangle(cornerRadius: 14).fill(PU.card))
            Button("Set up the Vault") { intro = false }.buttonStyle(VBigButton())
        }
    }

    private func point(_ t: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(vAccent).font(.system(size: 15)).padding(.top, 2)
            Text(t).font(.system(size: 14)).foregroundStyle(.white)
        }
    }

    private func recovery(_ c: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "key.fill").font(.system(size: 44)).foregroundStyle(Color.yellow).padding(.top, 10)
            Text("Your recovery code").font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
            Text("Write it down and keep it somewhere safe, away from this iPad. It is shown only once. If you forget your lock and lose this code, the files are gone for good.")
                .font(.system(size: 14)).foregroundStyle(PU.sub).multilineTextAlignment(.center)
            Text(VCrypto.prettyCode(c))
                .font(.system(size: 20, weight: .semibold, design: .monospaced)).foregroundStyle(.white)
                .multilineTextAlignment(.center).textSelection(.enabled)
                .padding(18).frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 14).fill(PU.card))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.yellow.opacity(0.6), lineWidth: 1))
            Button { UIPasteboard.general.setItems([["public.utf8-plain-text": VCrypto.prettyCode(c)]], options: [.expirationDate: Date().addingTimeInterval(60)]); s.say("Copied for 60 seconds") } label: {
                Label("Copy", systemImage: "doc.on.doc").font(.system(size: 15)).foregroundStyle(vAccent)
            }
            Toggle(isOn: $saved) { Text("I have saved my recovery code").font(.system(size: 15)).foregroundStyle(.white) }.tint(vAccent)
            Button("Open the Vault") { s.finishSetup() }.buttonStyle(VBigButton()).disabled(!saved)
        }
    }
}

// MARK: - lock screen

struct VaultLock: View {
    let close: () -> Void
    @ObservedObject private var s = VaultSession.shared
    @State private var msg: String?
    @State private var wait = 0
    @State private var first: String?
    @State private var showRecovery = false
    @State private var triedBio = false
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                HStack {
                    Button(action: close) { Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).frame(width: 40, height: 40) }
                    Spacer()
                }
                Image(systemName: "lock.fill").font(.system(size: 46)).foregroundStyle(vAccent)
                Text("Vault is locked").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                Text(prompt).font(.system(size: 15)).foregroundStyle(PU.sub)
                if wait > 0 {
                    Text("Too many wrong tries.\nTry again in \(VPolicy.fmtWait(wait))").font(.system(size: 16, weight: .semibold)).foregroundStyle(vRed).multilineTextAlignment(.center)
                }
                entry
                if let m = msg { Text(m).font(.system(size: 14)).foregroundStyle(vRed).multilineTextAlignment(.center) }
                if s.hasBio {
                    Button { Task { await bio() } } label: { Label("Use Face ID / Touch ID", systemImage: "faceid").font(.system(size: 16)).foregroundStyle(vAccent) }
                        .disabled(wait > 0)
                }
                Button("Forgot the lock? Use the recovery code") { showRecovery = true }
                    .font(.system(size: 14)).foregroundStyle(PU.sub)
            }
            .padding(24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .onAppear { wait = VPolicy.lockRemaining() }
        .onReceive(tick) { _ in if wait > 0 { wait = VPolicy.lockRemaining() } }
        .task { if s.hasBio && !triedBio && wait == 0 { triedBio = true; await bio() } }
        .sheet(isPresented: $showRecovery) { VaultRecoverySheet() }
    }

    private var prompt: String {
        switch s.cred {
        case .password: return "Enter your password"
        case .pin: return "Enter your PIN"
        case .pattern: return "Draw your pattern"
        case .both: return first == nil ? "Enter your password, then your pattern" : "Now draw your pattern"
        }
    }

    @ViewBuilder private var entry: some View {
        switch s.cred {
        case .password: SecretPrompt(kind: .password, confirm: false, actionTitle: "Unlock", disabled: wait > 0 || s.busy) { go("pwd:" + $0) }
        case .pin: SecretPrompt(kind: .pin, confirm: false, actionTitle: "Unlock", disabled: wait > 0 || s.busy) { go("pin:" + $0) }
        case .pattern: SecretPrompt(kind: .pattern, confirm: false, actionTitle: "Unlock", disabled: wait > 0 || s.busy, invisiblePattern: VPolicy.invisible) { go("pat:" + $0) }
        case .both:
            if first == nil {
                SecretPrompt(kind: .password, confirm: false, actionTitle: "Next", disabled: wait > 0 || s.busy) { first = $0 }
            } else {
                SecretPrompt(kind: .pattern, confirm: false, actionTitle: "Unlock", disabled: wait > 0 || s.busy, invisiblePattern: VPolicy.invisible) {
                    let pw = first ?? ""
                    first = nil
                    go("pwd:" + pw + "|pat:" + $0)
                }
            }
        }
    }

    private func go(_ secret: String) {
        Task {
            switch await s.unlock(secret: secret) {
            case .ok: msg = nil
            case .wrong(let left): msg = "Wrong lock. \(left) \(left == 1 ? "try" : "tries") left before a wait."; first = nil
            case .locked(let secs): wait = secs; msg = nil; first = nil
            case .failed(let t): msg = t; first = nil
            case .erased: msg = "Too many wrong tries: the Vault was erased."
            }
        }
    }

    private func bio() async { if !(await s.unlockBio()) { msg = "Face ID / Touch ID did not open the Vault. Use your lock." } }
}

struct VaultRecoverySheet: View {
    @ObservedObject private var s = VaultSession.shared
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var err: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Type the recovery code you saved when you set up the Vault. After it opens, you will choose a new lock.")
                    .font(.system(size: 14)).foregroundStyle(PU.sub)
                TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .font(.system(size: 16, design: .monospaced))
                    .padding(14).background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.09)))
                if let e = err { Text(e).foregroundStyle(vRed).font(.system(size: 14)) }
                Button("Open with the code") {
                    Task {
                        if await s.unlockRecovery(code: code) { dismiss() } else { err = "That code does not open the Vault." }
                    }
                }
                .buttonStyle(VBigButton()).disabled(VCrypto.normalizeCode(code).count < 32)
                Spacer()
            }
            .padding(20)
            .background(PU.bg.ignoresSafeArea())
            .navigationTitle("Recovery code").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - the open Vault

private struct VURLs: Identifiable { let id = UUID(); let urls: [URL] }
private struct VPreview: Identifiable { let id = UUID(); let url: URL }
private struct VNote: Identifiable { let id = UUID(); let item: VItem?; let title: String; let text: String }

struct VaultMain: View {
    let close: () -> Void
    @ObservedObject private var s = VaultSession.shared
    @State private var filter = "all"
    @State private var query = ""
    @State private var selecting = false
    @State private var sel = Set<String>()
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var preview: VPreview?
    @State private var exporting: VURLs?
    @State private var note: VNote?
    @State private var renaming: VItem?
    @State private var newName = ""
    @State private var confirmDelete: [VItem]?
    @State private var showSettings = false
    @State private var showReset = false

    private let kinds: [(String, String)] = [("all", "All"), ("photo", "Photos"), ("video", "Videos"), ("audio", "Audio"), ("doc", "Documents"), ("note", "Notes")]

    private var shown: [VItem] {
        s.items.filter { (filter == "all" || $0.kind == filter) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            filters
            if shown.isEmpty { empty } else { grid }
            if selecting && !sel.isEmpty { selectionBar }
        }
        .photosPicker(isPresented: $showPhotos, selection: $picks, matching: .any(of: [.images, .videos]))
        .onChange(of: picks) { _, new in
            guard !new.isEmpty else { return }
            Task {
                let r = await s.addPhotos(new)
                picks = []
                s.say(r.ok > 0 ? "Added \(r.ok). Delete the originals from Photos yourself." : "Could not add those.")
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { res in
            guard case .success(let urls) = res else { return }
            Task {
                let r = await s.add(urls: urls, deleteOriginals: VPolicy.removeOriginals, scoped: true)
                s.say(r.failed == 0 ? "Added \(r.ok)" : "Added \(r.ok), \(r.failed) failed (folders are not supported)")
            }
        }
        .fullScreenCover(item: $preview, onDismiss: { VStore.clearTmp() }) { p in VQuickLook(url: p.url) { preview = nil } }
        .sheet(item: $exporting, onDismiss: { VStore.clearTmp() }) { e in VExportPicker(urls: e.urls).ignoresSafeArea() }
        .sheet(item: $note) { n in VaultNoteEditor(item: n.item, title: n.title, text: n.text) }
        .sheet(isPresented: $showSettings) { VaultSettings(close: close) }
        .sheet(isPresented: $showReset) { VaultChangeLock(forced: true) }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") { if let r = renaming { s.rename(r, to: newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Delete from the Vault?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
            Button("Delete for good", role: .destructive) {
                if let d = confirmDelete { s.delete(d); sel.subtract(d.map { $0.id }); if sel.isEmpty { selecting = false } }
                confirmDelete = nil
            }
        } message: { Text("This cannot be undone.") }
        .onAppear { if s.mustReset { showReset = true } }
    }

    // top
    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: close) {
                Label("Lock", systemImage: "lock.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 14).padding(.vertical, 9).background(Capsule().fill(vAccent))
            }
            Text("Vault").font(.system(size: 22, weight: .bold)).foregroundStyle(.white).padding(.leading, 6)
            Spacer()
            Button { selecting.toggle(); sel = [] } label: {
                Text(selecting ? "Done" : "Select").font(.system(size: 16)).foregroundStyle(vAccent).padding(.horizontal, 8)
            }
            .disabled(s.items.isEmpty)
            Menu {
                Button { showPhotos = true } label: { Label("Photos & videos", systemImage: "photo.on.rectangle") }
                Button { showFiles = true } label: { Label("Files", systemImage: "folder") }
                Button { note = VNote(item: nil, title: "", text: "") } label: { Label("New note", systemImage: "note.text") }
            } label: {
                Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).frame(width: 42, height: 42)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 18)).foregroundStyle(.white).frame(width: 42, height: 42)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var filters: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.5))
                TextField("Search the Vault", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(.white)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.5)) } }
            }
            .padding(10).background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(kinds, id: \.0) { k in
                        let n = k.0 == "all" ? s.items.count : s.items.filter { $0.kind == k.0 }.count
                        Button { filter = k.0 } label: {
                            Text(n > 0 ? "\(k.1) \(n)" : k.1).font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(filter == k.0 ? Color.black : .white)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Capsule().fill(filter == k.0 ? vAccent : Color.white.opacity(0.10)))
                        }
                    }
                }.padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 8)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: s.items.isEmpty ? "lock.shield" : "magnifyingglass").font(.system(size: 46)).foregroundStyle(PU.sub)
            Text(s.items.isEmpty ? "Nothing in the Vault yet" : "Nothing found").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
            if s.items.isEmpty { Text("Tap + to add photos, videos, files or a note.").font(.system(size: 14)).foregroundStyle(PU.sub) }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)], spacing: 14) {
                ForEach(shown) { it in
                    VaultCell(item: it, selected: sel.contains(it.id), selecting: selecting)
                        .onTapGesture { tap(it) }
                        .contextMenu {
                            Button { open(it) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                            Button { newName = it.name; renaming = it } label: { Label("Rename", systemImage: "pencil") }
                            Button { export([it]) } label: { Label("Export to Files", systemImage: "square.and.arrow.up") }
                            Button(role: .destructive) { confirmDelete = [it] } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            }
            .padding(16)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 24) {
            Text("\(sel.count) selected").font(.system(size: 15)).foregroundStyle(PU.sub)
            Spacer()
            Button { export(s.items.filter { sel.contains($0.id) }) } label: { Label("Export", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) { confirmDelete = s.items.filter { sel.contains($0.id) } } label: { Label("Delete", systemImage: "trash") }
        }
        .font(.system(size: 16)).foregroundStyle(vAccent)
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(PU.card)
    }

    private func tap(_ it: VItem) {
        if selecting { if sel.contains(it.id) { sel.remove(it.id) } else { sel.insert(it.id) } } else { open(it) }
    }

    private func open(_ it: VItem) {
        Task {
            if it.kind == "note" {
                if let t = s.readNote(it) { note = VNote(item: it, title: (it.name as NSString).deletingPathExtension, text: t) }
                else { s.say("Could not open the note") }
                return
            }
            if let u = await s.decryptToTemp(it) { preview = VPreview(url: u) } else { s.say("Could not decrypt that file") }
        }
    }

    private func export(_ list: [VItem]) {
        Task {
            var urls: [URL] = []
            for it in list { if let u = await s.decryptToTemp(it) { urls.append(u) } }
            if urls.isEmpty { s.say("Could not decrypt") } else { exporting = VURLs(urls: urls) }
        }
    }
}

struct VaultCell: View {
    let item: VItem
    let selected: Bool
    let selecting: Bool
    @ObservedObject private var s = VaultSession.shared
    @State private var thumb: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(PU.card)
                if let t = thumb {
                    Image(uiImage: t).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: icon).font(.system(size: 34)).foregroundStyle(PU.blueLight)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? vAccent : PU.stroke, lineWidth: selected ? 3 : 1))
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 22))
                        .foregroundStyle(selected ? vAccent : Color.white.opacity(0.8)).padding(8)
                }
            }
            Text(item.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1)
            Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)).font(.system(size: 11)).foregroundStyle(PU.sub)
        }
        .task(id: item.id) {
            guard item.kind == "photo" else { return }
            if let c = ThumbCache.shared.get(item.id) { thumb = c; return }
            guard let m = s.masterKey else { return }
            let it = item
            let img = await Task.detached(priority: .utility) { VaultSession.makeThumb(it, master: m, px: 360) }.value
            if let img { ThumbCache.shared.set(it.id, img); thumb = img }
        }
    }

    private var icon: String {
        switch item.kind {
        case "photo": return "photo"
        case "video": return "film"
        case "audio": return "music.note"
        case "doc": return "doc.text"
        case "note": return "note.text"
        default: return "doc"
        }
    }
}

// MARK: - notes, preview, export

struct VaultNoteEditor: View {
    let item: VItem?
    @State var title: String
    @State var text: String
    @ObservedObject private var s = VaultSession.shared
    @Environment(\.dismiss) private var dismiss

    init(item: VItem?, title: String, text: String) {
        self.item = item
        _title = State(initialValue: title)
        _text = State(initialValue: text)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                TextField("Title", text: $title).font(.system(size: 20, weight: .semibold)).padding(.horizontal, 16).padding(.top, 8)
                Divider()
                TextEditor(text: $text).scrollContentBackground(.hidden).padding(.horizontal, 12)
            }
            .background(PU.bg.ignoresSafeArea())
            .navigationTitle(item == nil ? "New note" : "Note").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { if s.saveNote(existing: item, title: title, text: text) { dismiss() } else { s.say("Could not save the note") } }
                        .disabled(text.isEmpty && title.isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct VQuickLook: UIViewControllerRepresentable {
    let url: URL
    let done: () -> Void
    func makeCoordinator() -> Coord { Coord(url: url) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let q = QLPreviewController()
        q.dataSource = context.coordinator
        q.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in done() })
        return UINavigationController(rootViewController: q)
    }
    func updateUIViewController(_ c: UINavigationController, context: Context) {}
    final class Coord: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}

struct VExportPicker: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: urls, asCopy: true)
    }
    func updateUIViewController(_ c: UIDocumentPickerViewController, context: Context) {}
}

// MARK: - settings

struct VaultChangeLock: View {
    var forced = false
    @ObservedObject private var s = VaultSession.shared
    @Environment(\.dismiss) private var dismiss
    @State private var verified = false
    @State private var err: String?
    @State private var newCode: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if newCode != nil {
                        Text("The lock was changed.").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                        Text("Your recovery code still works. You can make a new one in Settings.").font(.system(size: 14)).foregroundStyle(PU.sub)
                        Button("Done") { dismiss() }.buttonStyle(VBigButton())
                    } else if forced || verified {
                        if forced { Text("You opened the Vault with the recovery code. Choose a new lock now.").font(.system(size: 14)).foregroundStyle(PU.sub) }
                        NewLockFlow { cred, secret in
                            Task {
                                if await s.changeLock(cred: cred, secret: secret) { s.mustReset = false; newCode = "ok" }
                                else { err = "Could not change the lock." }
                            }
                        }
                        if let e = err { Text(e).foregroundStyle(vRed).font(.system(size: 14)) }
                    } else {
                        Text("Enter your current lock first").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                        verifyEntry
                        if let e = err { Text(e).foregroundStyle(vRed).font(.system(size: 14)) }
                    }
                }
                .padding(24).frame(maxWidth: 480).frame(maxWidth: .infinity)
            }
            .background(PU.bg.ignoresSafeArea())
            .navigationTitle("Change lock").navigationBarTitleDisplayMode(.inline)
            .toolbar { if !forced { Button("Cancel") { dismiss() } } }
        }
        .interactiveDismissDisabled(forced)
        .preferredColorScheme(.dark)
    }

    @State private var firstPart: String?
    @ViewBuilder private var verifyEntry: some View {
        switch s.cred {
        case .password: SecretPrompt(kind: .password, confirm: false, actionTitle: "Continue") { check("pwd:" + $0) }
        case .pin: SecretPrompt(kind: .pin, confirm: false, actionTitle: "Continue") { check("pin:" + $0) }
        case .pattern: SecretPrompt(kind: .pattern, confirm: false, actionTitle: "Continue") { check("pat:" + $0) }
        case .both:
            if firstPart == nil {
                SecretPrompt(kind: .password, confirm: false, actionTitle: "Next") { firstPart = $0 }
            } else {
                SecretPrompt(kind: .pattern, confirm: false, actionTitle: "Continue") { let p = firstPart ?? ""; firstPart = nil; check("pwd:" + p + "|pat:" + $0) }
            }
        }
    }

    private func check(_ secret: String) {
        Task { if await s.verify(secret: secret) { verified = true; err = nil } else { err = "That is not your current lock." } }
    }
}

struct VaultSettings: View {
    let close: () -> Void
    @ObservedObject private var s = VaultSession.shared
    @Environment(\.dismiss) private var dismiss
    @State private var grace = VPolicy.graceSeconds
    @State private var rmOrig = VPolicy.removeOriginals
    @State private var erase = VPolicy.eraseAfter
    @State private var invisible = VPolicy.invisible
    @State private var bio = false
    @State private var showChange = false
    @State private var code: String?
    @State private var confirmDestroy = false

    var body: some View {
        NavigationStack {
            List {
                Section("Lock") {
                    HStack { Text("Lock type"); Spacer(); Text(label(s.cred)).foregroundStyle(PU.sub) }
                    Button("Change lock…") { showChange = true }
                    if VCrypto.bioAvailable() {
                        Toggle("Face ID / Touch ID", isOn: $bio)
                            .onChange(of: bio) { _, on in
                                Task { if !(await s.setBio(on)) { bio = s.hasBio; s.say("Could not change Face ID") } }
                            }
                    }
                    Toggle("Hide the pattern while drawing", isOn: $invisible).onChange(of: invisible) { _, v in VPolicy.invisible = v }
                    Button("Make a new recovery code…") { Task { code = await s.newRecoveryCode() } }
                }
                Section("Locking") {
                    Picker("Lock after leaving the app", selection: $grace) {
                        Text("Immediately").tag(0); Text("30 seconds").tag(30); Text("1 minute").tag(60); Text("5 minutes").tag(300)
                    }
                    .onChange(of: grace) { _, v in VPolicy.graceSeconds = v }
                    Text("It also locks when the iPad locks, and its contents are hidden in the app switcher and while the screen is recorded.")
                        .font(.system(size: 12)).foregroundStyle(PU.sub)
                }
                Section("Adding files") {
                    Toggle("Remove the original after adding", isOn: $rmOrig).onChange(of: rmOrig) { _, v in VPolicy.removeOriginals = v }
                    Text("Originals inside this app are overwritten with zeros before they are deleted. Photos in your Photos library cannot be removed by the app: delete them there yourself.")
                        .font(.system(size: 12)).foregroundStyle(PU.sub)
                }
                Section("Wrong tries") {
                    Text("After 5 wrong tries the Vault makes you wait: 30 s, 1 min, 5 min, 15 min, then 1 hour each time. A restart does not reset the wait.")
                        .font(.system(size: 12)).foregroundStyle(PU.sub)
                    Picker("Erase everything after", selection: $erase) {
                        Text("Never").tag(0); Text("10 wrong tries").tag(10); Text("20 wrong tries").tag(20)
                    }
                    .onChange(of: erase) { _, v in VPolicy.eraseAfter = v }
                    if erase > 0 { Text("Careful: after \(erase) wrong tries in a row the Vault and all its files are erased for good.").font(.system(size: 12)).foregroundStyle(vRed) }
                }
                Section("How it is protected") {
                    info("Files", "AES-256-GCM, a different key for every file, checked for tampering")
                    info("Your lock", "PBKDF2-HMAC-SHA512, 800,000 rounds, plus a key inside the Secure Enclave")
                    info("Names and dates", "Encrypted together with the list")
                    info("Backups", "The Vault is left out of iCloud and computer backups")
                    info("Limit", "Nothing can protect a file you open while someone is watching. An opened file is decrypted into a private temporary folder and wiped when you leave.")
                }
                Section {
                    Button("Lock now") { dismiss(); close() }
                    Button("Delete the Vault…", role: .destructive) { confirmDestroy = true }
                }
            }
            .scrollContentBackground(.hidden)
            .background(PU.bg.ignoresSafeArea())
            .navigationTitle("Vault settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { bio = s.hasBio }
            .sheet(isPresented: $showChange) { VaultChangeLock() }
            .alert("New recovery code", isPresented: Binding(get: { code != nil }, set: { if !$0 { code = nil } })) {
                Button("Copy") { if let c = code { UIPasteboard.general.setItems([["public.utf8-plain-text": VCrypto.prettyCode(c)]], options: [.expirationDate: Date().addingTimeInterval(60)]) } }
                Button("I saved it", role: .cancel) { code = nil }
            } message: { Text((code.map { VCrypto.prettyCode($0) } ?? "") + "\n\nWrite it down. It is shown only once and the old code no longer works.") }
            .confirmationDialog("Delete the Vault and everything in it?", isPresented: $confirmDestroy, titleVisibility: .visible) {
                Button("Delete everything for good", role: .destructive) { s.destroy(); dismiss(); close() }
            } message: { Text("The files cannot be recovered, even with the recovery code.") }
        }
        .preferredColorScheme(.dark)
    }

    private func info(_ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(a).font(.system(size: 15, weight: .semibold))
            Text(b).font(.system(size: 13)).foregroundStyle(PU.sub)
        }
    }

    private func label(_ c: VCred) -> String {
        switch c { case .password: return "Password"; case .pin: return "PIN"; case .pattern: return "Pattern"; case .both: return "Password + pattern" }
    }
}
