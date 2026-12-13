import UIKit

/// Keeps a copy of every saved setting in a file, and puts it back if the settings ever come back empty
/// (iPadOS can hand an app empty settings when it starts in the background, e.g. before the first unlock after a restart).
enum PrefsBackup {
    private static let url: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("prefs-backup.plist")
    }()
    private static let skip = ["Apple", "NS", "com.apple", "AK", "WebKit", "PayloadUUID", "INNext", "ABDated", "SBShows", "pu_prefs_ok"]
    private static var last = Data()

    static func restoreIfNeeded() {
        let d = UserDefaults.standard
        if d.bool(forKey: "pu_prefs_ok") { return }
        if let data = try? Data(contentsOf: url),
           let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
            for (k, v) in dict where d.object(forKey: k) == nil { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "pu_prefs_ok")
    }

    static func start() {
        for n in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in save() }
        }
        Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { _ in save() }
    }

    static func save() {
        let d = UserDefaults.standard
        guard d.bool(forKey: "pu_prefs_ok") else { return }
        var out: [String: Any] = [:]
        for (k, v) in d.dictionaryRepresentation() where !skip.contains(where: { k.hasPrefix($0) }) { out[k] = v }
        guard !out.isEmpty, let data = try? PropertyListSerialization.data(fromPropertyList: out, format: .binary, options: 0), data != last else { return }
        last = data
        try? data.write(to: url, options: [.atomic, .noFileProtection])
    }
}
