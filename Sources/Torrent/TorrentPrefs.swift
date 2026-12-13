import Foundation
import Security

/// Every Torrent setting in one place (UserDefaults, same keys as the Android TPrefs).
enum TPrefs {
    private static let d = UserDefaults.standard
    private static func s(_ k: String, _ def: String) -> String { d.string(forKey: "t_" + k) ?? def }
    private static func b(_ k: String, _ def: Bool) -> Bool { d.object(forKey: "t_" + k) == nil ? def : d.bool(forKey: "t_" + k) }
    private static func i(_ k: String, _ def: Int) -> Int { d.object(forKey: "t_" + k) == nil ? def : d.integer(forKey: "t_" + k) }
    private static func f(_ k: String, _ def: Float) -> Float { d.object(forKey: "t_" + k) == nil ? def : d.float(forKey: "t_" + k) }
    private static func set(_ k: String, _ v: Any) { d.set(v, forKey: "t_" + k) }

    /// Default download folder: the app's Documents/Torrents (visible in the Files app).
    static var defaultDir: String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Torrents").path
    }

    // Storage
    static var savePath: String { get { s("save_path", "") } set { set("save_path", newValue) } }
    static var moveAfter: Bool { get { b("move_after", false) } set { set("move_after", newValue) } }
    static var moveTo: String { get { s("move_to", "") } set { set("move_to", newValue) } }
    static var copyTorrentFiles: Bool { get { b("copy_torrents", false) } set { set("copy_torrents", newValue) } }
    static var copyTorrentTo: String { get { s("copy_torrents_to", "") } set { set("copy_torrents_to", newValue) } }
    static var watchDir: Bool { get { b("watch_dir", false) } set { set("watch_dir", newValue) } }
    static var watchPath: String { get { s("watch_path", "") } set { set("watch_path", newValue) } }
    static func savePathOrDefault() -> String { savePath.isEmpty ? defaultDir : savePath }

    // Bandwidth (KB/s, 0 = unlimited)
    static var maxDown: Int { get { i("max_down", 0) } set { set("max_down", newValue) } }
    static var maxUp: Int { get { i("max_up", 0) } set { set("max_up", newValue) } }
    static var maxConnections: Int { get { i("max_conn", 300) } set { set("max_conn", newValue) } }
    static var maxConnPerTorrent: Int { get { i("max_conn_torrent", 100) } set { set("max_conn_torrent", newValue) } }

    // Torrent / queue
    static var activeDownloads: Int { get { i("active_dl", 3) } set { set("active_dl", newValue) } }
    static var activeUploads: Int { get { i("active_ul", 3) } set { set("active_ul", newValue) } }
    static var activeTorrents: Int { get { i("active_total", 5) } set { set("active_total", newValue) } }
    static var addOnTop: Bool { get { b("add_on_top", false) } set { set("add_on_top", newValue) } }
    static var defaultTrackers: String { get { s("default_trackers", "") } set { set("default_trackers", newValue) } }
    static var sequential: Bool { get { b("sequential", false) } set { set("sequential", newValue) } }
    static var firstLast: Bool { get { b("first_last", false) } set { set("first_last", newValue) } }
    /// 0 off, 1 share ratio, 2 minutes
    static var seedMode: Int { get { i("seed_mode", 0) } set { set("seed_mode", newValue) } }
    static var seedRatio: Float { get { f("seed_ratio", 2) } set { set("seed_ratio", newValue) } }
    static var seedMinutes: Int { get { i("seed_minutes", 60) } set { set("seed_minutes", newValue) } }

    // Interface
    /// 0 squares, 1 dots, 2 bars
    static var pieceStyle: Int { get { i("piece_style", 0) } set { set("piece_style", newValue) } }
    static var notifyFinish: Bool { get { b("notify_finish", true) } set { set("notify_finish", newValue) } }
    static var notifySound: Bool { get { b("notify_sound", false) } set { set("notify_sound", newValue) } }
    static var sortKey: Int { get { i("sort_key", 0) } set { set("sort_key", newValue) } }

    // Network
    static var randomPort: Bool { get { b("random_port", true) } set { set("random_port", newValue) } }
    static var port: Int { get { i("port", 55623) } set { set("port", newValue) } }
    static var dht: Bool { get { b("dht", true) } set { set("dht", newValue) } }
    static var lsd: Bool { get { b("lsd", true) } set { set("lsd", newValue) } }
    static var upnp: Bool { get { b("upnp", true) } set { set("upnp", newValue) } }
    static var natpmp: Bool { get { b("natpmp", true) } set { set("natpmp", newValue) } }
    static var pex: Bool { get { b("pex", true) } set { set("pex", newValue) } }
    static var allTrackers: Bool { get { b("all_trackers", false) } set { set("all_trackers", newValue) } }
    static var utp: Bool { get { b("utp", true) } set { set("utp", newValue) } }

    // Privacy & security
    static var vpnOnly: Bool { get { b("vpn_only", false) } set { set("vpn_only", newValue) } }
    static var encIncoming: Bool { get { b("enc_in", true) } set { set("enc_in", newValue) } }
    static var encOutgoing: Bool { get { b("enc_out", true) } set { set("enc_out", newValue) } }
    /// 0 plaintext, 1 RC4, 2 both
    static var encLevel: Int { get { i("enc_level", 2) } set { set("enc_level", newValue) } }
    /// 0 none, 1 SOCKS4, 2 SOCKS5, 3 HTTP
    static var proxyType: Int { get { i("proxy_type", 0) } set { set("proxy_type", newValue) } }
    static var proxyHost: String { get { s("proxy_host", "") } set { set("proxy_host", newValue) } }
    static var proxyPort: Int { get { i("proxy_port", 1080) } set { set("proxy_port", newValue) } }
    static var proxyUser: String { get { s("proxy_user", "") } set { set("proxy_user", newValue) } }
    /// Kept in the Keychain, like the Android one is kept encrypted.
    static var proxyPass: String {
        get { Keychain.read("torrent_proxy_pass") ?? "" }
        set { Keychain.write("torrent_proxy_pass", newValue) }
    }

    // Power
    static var wifiOnly: Bool { get { b("wifi_only", false) } set { set("wifi_only", newValue) } }
    static var shutdownWhenComplete: Bool { get { b("shutdown_complete", false) } set { set("shutdown_complete", newValue) } }
    static var keepRunning: Bool { get { b("keep_running", true) } set { set("keep_running", newValue) } }
    static var bgAudio: Bool { get { b("bg_audio", true) } set { set("bg_audio", newValue) } }
    static var keepCpu: Bool { get { b("keep_cpu", false) } set { set("keep_cpu", newValue) } }
    static var chargingOnly: Bool { get { b("charging_only", false) } set { set("charging_only", newValue) } }
    static var batteryLimitOn: Bool { get { b("battery_limit_on", false) } set { set("battery_limit_on", newValue) } }
    static var batteryLimit: Int { get { i("battery_limit", 25) } set { set("battery_limit", newValue) } }

    // Scheduling (minutes after midnight, -1 = disabled)
    static var startMin: Int { get { i("start_min", -1) } set { set("start_min", newValue) } }
    static var stopMin: Int { get { i("stop_min", -1) } set { set("stop_min", newValue) } }
    static var runOnce: Bool { get { b("run_once", false) } set { set("run_once", newValue) } }
    static var resumeAllOnStart: Bool { get { b("resume_all_start", false) } set { set("resume_all_start", newValue) } }

    // Feeds
    static var feedRefreshMin: Int { get { i("feed_refresh", 60) } set { set("feed_refresh", newValue) } }
    static var feedKeepDays: Int { get { i("feed_keep_days", 5) } set { set("feed_keep_days", newValue) } }

    // Advanced
    static var netIface: String { get { s("net_iface", "") } set { set("net_iface", newValue) } }
}

enum Keychain {
    static func read(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func write(_ key: String, _ value: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
