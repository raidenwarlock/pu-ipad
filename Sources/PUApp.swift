import SwiftUI

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case hub = "Hub", home = "Home", battery = "Battery", network = "Network", music = "Music"
    case video = "Video", torrent = "Torrent", files = "Files", documents = "Documents", settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .hub: return "line.3.horizontal"
        case .home: return "circle.hexagongrid.fill"
        case .battery: return "bolt.fill"
        case .network: return "globe"
        case .music: return "music.note"
        case .video: return "film"
        case .torrent: return "arrow.down.circle"
        case .files: return "folder"
        case .documents: return "doc.text"
        case .settings: return "gearshape.fill"
        }
    }
}

@main
struct PUApp: App {
    @StateObject private var battery = BatteryStore()
    @StateObject private var network = NetworkStore()
    @StateObject private var musicLib = MusicLibrary()
    @StateObject private var musicPlayer = MusicPlayer()
    @StateObject private var musicSettings = MusicSettings()
    @AppStorage("keepAwake") private var keepAwake = false

    init() {
        PrefsBackup.restoreIfNeeded(); PrefsBackup.start()
        Task { @MainActor in NetCombine.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(battery)
                .environmentObject(network)
                .environmentObject(musicLib)
                .environmentObject(musicPlayer)
                .environmentObject(musicSettings)
                .preferredColorScheme(.dark)
                .tint(Theme.emerald)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = keepAwake
                    WidgetSync.shared.start(battery: battery, player: musicPlayer, network: network)
                }
                .onChange(of: keepAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
        }
        // widget taps and shared links always go to the main window, which decides what to open
        .handlesExternalEvents(matching: ["*"])

        // Music and Video open in their own windows, like the separate screens on Android. The player, library and
        // settings are the same objects in every window, so music keeps playing whichever window is in front.
        WindowGroup("Music", id: "music", for: String.self) { $token in
            SceneHost(title: "Music", token: token) { close in MusicRootView(close: close) }
                .onOpenURL { WidgetRoute.post($0) }
                .environmentObject(musicLib)
                .environmentObject(musicPlayer)
                .environmentObject(musicSettings)
                .preferredColorScheme(.dark)
                .tint(Theme.emerald)
        }
        WindowGroup("Video", id: "video", for: String.self) { $token in
            SceneHost(title: "Video", token: token) { close in VideoRootView(close: close) }
                .onOpenURL { WidgetRoute.post($0) }
                .preferredColorScheme(.dark)
                .tint(Theme.emerald)
        }
        WindowGroup("Torrent", id: "torrent", for: String.self) { $token in
            SceneHost(title: "Torrent", token: token) { close in TorrentRootView(close: close) }
                .onOpenURL { WidgetRoute.post($0) }
                .preferredColorScheme(TT.systemScheme)
                .tint(TT.accent)
        }
        WindowGroup("Files", id: "files", for: String.self) { $token in
            SceneHost(title: "Files", token: token) { close in FilesRootView(close: close) }
                .onOpenURL { WidgetRoute.post($0) }
                .preferredColorScheme(.dark)
                .tint(FC.blue)
        }
    }
}

// MARK: - separate windows

/// Finds the window scene a view lives in, so the page can name it and close it.
private struct WindowGrabber: UIViewRepresentable {
    let onScene: (UIWindowScene?) -> Void
    func makeUIView(context: Context) -> GrabView { let v = GrabView(); v.cb = onScene; v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: GrabView, context: Context) {}
    final class GrabView: UIView {
        var cb: ((UIWindowScene?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            let s = window?.windowScene
            DispatchQueue.main.async { [cb] in cb?(s) }
        }
    }
}

/// Windows the user just asked for. A Music or Video window that is NOT on this list was restored by iPadOS from the
/// previous run (even after the app was swiped away), so it is closed again and the app opens on its home page.
enum AppWindows {
    /// Windows this run asked for. A window restored from an earlier run isn't in here, so it is closed.
    @MainActor static var valid: Set<String> = []
    /// True when the page was opened from a widget or a link, so closing it leaves the app instead of going to its home page.
    @MainActor static var fromWidget: [String: Bool] = [:]
    @MainActor static var lastOpen: [String: Date] = [:]
}

/// Goes back to the app's main window first, then closes this one (closing the front window alone dropped to the home screen).
@MainActor func closeAppWindow(_ s: UIWindowScene) {
    let titles: Set<String> = ["Music", "Video", "Torrent", "Files"]
    let fromWidget: Bool = AppWindows.fromWidget[s.title ?? ""] ?? false
    func main() -> UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0 !== s && !titles.contains($0.title ?? "") }
    }
    func destroy() { UIApplication.shared.requestSceneSessionDestruction(s.session, options: nil, errorHandler: nil) }
    // Opened from a widget: closing leaves the app, like any other app opened from a widget.
    guard !fromWidget, let m = main() else { destroy(); return }
    // Opened from inside the app: show the app's own window first and only close this one once it is really in front.
    UIApplication.shared.requestSceneSessionActivation(m.session, userActivity: nil, options: nil, errorHandler: nil)
    var tries = 0
    func wait() {
        tries += 1
        if m.activationState == .foregroundActive || tries > 20 { destroy(); return }
        if tries % 4 == 0 {
            UIApplication.shared.requestSceneSessionActivation(m.session, userActivity: nil, options: nil, errorHandler: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { wait() }
}

/// Hosts one page (Music, Video …) as the content of its own window; `close` closes that window.
struct SceneHost<Content: View>: View {
    let title: String
    let token: String?
    let build: (@escaping () -> Void) -> Content
    @State private var scene: UIWindowScene?
    @State private var checked = false

    var body: some View {
        build { if let s = scene { closeAppWindow(s) } }
            .background(WindowGrabber { s in
                scene = s
                guard let s else { return }
                if let t = token, AppWindows.valid.contains(t) {
                    s.title = title
                } else if !checked {
                    // restored from an earlier run (or not asked for): close it so the app starts on its own page
                    checked = true
                    s.title = ""
                    UIApplication.shared.requestSceneSessionDestruction(s.session, options: nil, errorHandler: nil)
                }
            })
    }
}

/// Brings the window to the front if it is already open, otherwise opens a new one.
@MainActor func openAppWindow(_ id: String, title: String, _ open: OpenWindowAction, fromWidget: Bool = false) {
    func scene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.title == title }
    }
    AppWindows.fromWidget[title] = fromWidget
    if let existing = scene() {
        UIApplication.shared.requestSceneSessionActivation(existing.session, userActivity: nil, options: nil, errorHandler: nil)
    } else if let t = AppWindows.lastOpen[title], Date().timeIntervalSince(t) < 1.5 {
        // the same link reached several windows: one window is enough
    } else {
        AppWindows.lastOpen[title] = Date()
        let tok: String = UUID().uuidString
        AppWindows.valid.insert(tok)
        open(id: id, value: tok)
    }
    // A widget tap wakes whichever window iPadOS picks (often the main one or the last one you used) a moment later,
    // which would cover the page that was asked for. Bring it to the front again once that settles.
    // While a video floats in picture-in-picture, iPadOS keeps bringing the video window back, so keep asking until
    // the requested window has stayed in front for a moment (up to about 5 seconds).
    func poll(_ n: Int, _ stable: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            var st: Int = stable
            if let sc = scene(), sc.activationState == .foregroundActive { st += 1 }
            else {
                st = 0
                if let sc = scene() {
                    UIApplication.shared.requestSceneSessionActivation(sc.session, userActivity: nil, options: nil, errorHandler: nil)
                }
            }
            if st < 3 && n < 20 { poll(n + 1, st) }
        }
    }
    poll(0, 0)
}


struct RootView: View {
    @State private var selection: AppSection? = .home
    @State private var columns: NavigationSplitViewVisibility = .automatic
    @AppStorage("home_pond") private var homePond = 0
    @EnvironmentObject var musicSettings: MusicSettings
    @Environment(\.openWindow) private var openWindow

    private var inPond: Bool { (selection ?? .home) == .home && homePond == 1 }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $selection) {
                ForEach(AppSection.allCases) { s in
                    if s == .hub {
                        HStack(spacing: 12) {
                            Image(systemName: s.icon).frame(width: 22)
                            SplitFlapText(musicSettings.sinsFound && musicSettings.hubSins ? "Sins" : "Hub",
                                          maxTile: 17, sizeChars: 4, tapToReplay: false, color: .primary)
                                .allowsHitTesting(false)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                        .tag(s)
                    } else {
                        Label(s.rawValue, systemImage: s.icon).tag(s)
                    }
                }
            }
            .navigationTitle("probably useless")
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
        } detail: {
            switch selection ?? .home {
            case .hub: HubView(selection: $selection)
            case .home: HomeView(selection: $selection)
            case .battery: BatteryView()
            case .network: NetworkView()
            case .music, .video, .torrent, .files: HomeView(selection: $selection)
            case .documents: DocsView()
            case .settings: SettingsView()
            }
        }
        .onChange(of: inPond) { _, on in
            withAnimation { columns = on ? .detailOnly : .automatic }
        }
        .onAppear { if inPond { columns = .detailOnly } }
        // Music and Video open in their own windows
        .onChange(of: selection) { _, new in
            switch new {
            case .music: openAppWindow("music", title: "Music", openWindow); selection = .home
            case .video: openAppWindow("video", title: "Video", openWindow); selection = .home
            case .torrent: openAppWindow("torrent", title: "Torrent", openWindow); selection = .home
            case .files: openAppWindow("files", title: "Files", openWindow); selection = .home
            default: break
            }
        }
        // The Hub's Torrent page, and magnet links / .torrent files opened from other apps, open the Torrent window.
        .onReceive(NotificationCenter.default.publisher(for: .openTorrent)) { _ in
            openAppWindow("torrent", title: "Torrent", openWindow)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openFiles)) { _ in
            openAppWindow("files", title: "Files", openWindow)
        }
        .onOpenURL { WidgetRoute.post($0) }
        .onReceive(NotificationCenter.default.publisher(for: .puRoute)) { n in
            if let url = n.object as? URL { route(url) }
        }
    }

    /// probablyuseless://open/<page> (home-screen widgets), magnet links and .torrent files.
    private func route(_ url: URL) {
        // a song shared from Now playing: probablyuseless://song?d=…
        if url.scheme?.lowercased() == WidgetBridge.scheme, url.host?.lowercased() == "song" {
            if let song = SongLink.parse(url) {
                SongLink.pending = song
                openAppWindow("music", title: "Music", openWindow, fromWidget: true)
                NotificationCenter.default.post(name: .puSongLink, object: nil)
            }
            return
        }
        if url.scheme?.lowercased() == WidgetBridge.scheme {
            let page = url.lastPathComponent.lowercased()
            switch page {
            case "music": openAppWindow("music", title: "Music", openWindow, fromWidget: true)
            case "video": openAppWindow("video", title: "Video", openWindow, fromWidget: true)
            case "torrent": openAppWindow("torrent", title: "Torrent", openWindow, fromWidget: true)
            case "files": openAppWindow("files", title: "Files", openWindow, fromWidget: true)
            default:
                switch page {
                case "hub": selection = .hub
                case "battery": selection = .battery
                case "network": selection = .network
                case "documents": selection = .documents
                case "settings": selection = .settings
                default: selection = .home
                }
                WidgetRoute.showMainWindow()
            }
            return
        }
        guard url.scheme?.lowercased() == "magnet" || url.isFileURL else { return }
        TorrentEngine.shared.pendingURL = url
        openAppWindow("torrent", title: "Torrent", openWindow, fromWidget: true)
        NotificationCenter.default.post(name: .torrentPending, object: nil)
    }
}

/// Every window passes links here, and the main window (the only one that listens) opens the right page.
enum WidgetRoute {
    private static var last: (String, Date)? = nil
    /// When a link or widget tap last arrived (the video window uses this to tell a launch from a restore).
    static var lastAt: Date = .distantPast
    static var recent: Bool { Date().timeIntervalSince(lastAt) < 6 }
    static func post(_ url: URL) {
        lastAt = Date()
        // a tap can reach several windows at once; handle it only once
        let k: String = url.absoluteString
        if let l = last, l.0 == k, Date().timeIntervalSince(l.1) < 1.2 { return }
        last = (k, Date())
        NotificationCenter.default.post(name: .puRoute, object: url)
    }
    @MainActor static func showMainWindow() {
        let titles: Set<String> = ["Music", "Video", "Torrent", "Files"]
        if let main = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { !titles.contains($0.title ?? "") }) {
            UIApplication.shared.requestSceneSessionActivation(main.session, userActivity: nil, options: nil, errorHandler: nil)
        }
    }
}

extension Notification.Name {
    static let openTorrent = Notification.Name("pu.openTorrent")
    static let openFiles = Notification.Name("pu.openFiles")
    static let puRoute = Notification.Name("pu.route")
    static let torrentPending = Notification.Name("pu.torrentPending")
}

struct SettingsView: View {
    @EnvironmentObject var battery: BatteryStore
    @AppStorage("keepAwake") private var keepAwake = false
    @State private var confirm = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                CardBox("Display") {
                    Toggle("Keep the screen on while the app is open", isOn: $keepAwake)
                    Text("Handy when the iPad sits on a stand as a battery monitor.")
                        .font(.footnote).foregroundStyle(Theme.sub)
                }
                CardBox("Data") {
                    Button("Clear battery history", role: .destructive) { confirm = true }
                        .confirmationDialog("Delete all recorded battery history?", isPresented: $confirm) {
                            Button("Delete", role: .destructive) { battery.clearHistory() }
                        }
                }
                CardBox("About") {
                    KVRow("Version", "1.0 (iPad)")
                    Text("An iPad version of the Android app \"probably useless\": battery and network monitors, music with online sources and your own websites, videos with network streams, torrents, a file manager, documents, a vault and home-screen widgets. A few Android-only things that iPadOS doesn't allow, like voice control and the Wheel dial, aren't included.")
                        .font(.footnote).foregroundStyle(Theme.sub)
                    Text("Your music and videos live in this app's folder: open the Files app › On My iPad › probably useless › Music / Videos and drop files there.")
                        .font(.footnote).foregroundStyle(Theme.sub)
                }
            }
            .padding(20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
