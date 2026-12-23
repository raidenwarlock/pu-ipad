import SwiftUI
import AuthenticationServices
import CryptoKit
import Security

enum DriveError: LocalizedError {
    case setup, cancelled, signIn(String), http(Int, String), other(String)
    var errorDescription: String? {
        switch self {
        case .setup: return "Add your Google client ID first."
        case .cancelled: return "Sign-in cancelled."
        case .signIn(let e): return "Sign in again for \(e)."
        case .http(let c, let m): return m.isEmpty ? "Drive error \(c)." : m
        case .other(let m): return m
        }
    }
}

/// Google sign-in for several mail ids (browser sign-in with PKCE). Only a refresh token per mail is kept, in the Keychain.
@MainActor
final class DriveAuth: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = DriveAuth()
    @Published private(set) var accounts: [String] = UserDefaults.standard.stringArray(forKey: "drive.accounts") ?? []
    @Published var clientID: String = UserDefaults.standard.string(forKey: "drive.clientID") ?? "" {
        didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "drive.clientID") }
    }
    private var cache: [String: (token: String, until: Date)] = [:]

    var ready: Bool { !cid.isEmpty }
    private var cid: String { clientID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var scheme: String { "com.googleusercontent.apps." + cid.replacingOccurrences(of: ".apps.googleusercontent.com", with: "") }
    private var redirect: String { scheme + ":/oauth2redirect" }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow }) ?? ASPresentationAnchor()
    }

    // MARK: sign in

    func addAccount() async throws -> String {
        guard ready else { throw DriveError.setup }
        let verifier = Self.random(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: cid), .init(name: "redirect_uri", value: redirect), .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "https://www.googleapis.com/auth/drive email"), .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "select_account consent")
        ]
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: scheme) { url, err in
                if let url { cont.resume(returning: url) }
                else if (err as? ASWebAuthenticationSessionError)?.code == .canceledLogin { cont.resume(throwing: DriveError.cancelled) }
                else { cont.resume(throwing: err ?? DriveError.other("Sign-in failed.")) }
            }
            s.presentationContextProvider = self
            if !s.start() { cont.resume(throwing: DriveError.other("Could not open the sign-in page.")) }
        }
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { throw DriveError.other("Google did not return a code.") }
        let r = try await post([("code", code), ("client_id", cid), ("code_verifier", verifier), ("redirect_uri", redirect), ("grant_type", "authorization_code")])
        guard let access = r["access_token"] as? String, let refresh = r["refresh_token"] as? String else { throw DriveError.other("Google did not allow offline access.") }
        var q = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)")!)
        q.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let (d, _) = try await URLSession.shared.data(for: q)
        guard let u = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["user"] as? [String: Any], let email = (u["emailAddress"] as? String)?.lowercased()
        else { throw DriveError.other("Could not read the mail id.") }
        Self.keySet(email, refresh)
        cache[email] = (access, Date().addingTimeInterval(((r["expires_in"] as? Double) ?? 3600) - 60))
        if !accounts.contains(email) { accounts.append(email); save() }
        return email
    }

    func remove(_ email: String) {
        Self.keyDelete(email)
        cache[email] = nil
        accounts.removeAll { $0 == email }
        save()
    }

    func forget(_ email: String) { cache[email] = nil }

    func token(_ email: String) async throws -> String {
        if let t = cache[email], t.until > Date() { return t.token }
        guard let refresh = Self.keyGet(email) else { throw DriveError.signIn(email) }
        let r: [String: Any]
        do { r = try await post([("client_id", cid), ("refresh_token", refresh), ("grant_type", "refresh_token")]) }
        catch DriveError.http(_, let m) where m.contains("invalid_grant") { throw DriveError.signIn(email) }
        guard let access = r["access_token"] as? String else { throw DriveError.signIn(email) }
        cache[email] = (access, Date().addingTimeInterval(((r["expires_in"] as? Double) ?? 3600) - 60))
        return access
    }

    private func save() { UserDefaults.standard.set(accounts, forKey: "drive.accounts") }

    private func post(_ f: [(String, String)]) async throws -> [String: Any] {
        var q = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        q.httpMethod = "POST"
        q.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        q.httpBody = f.map { $0.0 + "=" + ($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }.joined(separator: "&").data(using: .utf8)
        let (d, resp) = try await URLSession.shared.data(for: q)
        let obj = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw DriveError.http(code, [obj["error"] as? String, obj["error_description"] as? String].compactMap { $0 }.joined(separator: ": "))
        }
        return obj
    }

    private static func random(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<n).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    // MARK: Keychain

    private static func base(_ email: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "pu.drive", kSecAttrAccount as String: email]
    }
    private static func keySet(_ email: String, _ v: String) {
        keyDelete(email)
        var q = base(email)
        q[kSecValueData as String] = Data(v.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
    private static func keyGet(_ email: String) -> String? {
        var q = base(email)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    private static func keyDelete(_ email: String) { SecItemDelete(base(email) as CFDictionary) }
}
