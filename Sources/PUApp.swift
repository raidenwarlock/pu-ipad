import SwiftUI

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case home = "Home", battery = "Battery", network = "Network", music = "Music"
    case video = "Video", pets = "Pets", settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: return "circle.hexagongrid.fill"
        case .battery: return "bolt.fill"
        case .network: return "globe"
        case .music: return "music.note"
        case .video: return "film"
        case .pets: return "pawprint.fill"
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
                .onAppear { UIApplication.shared.isIdleTimerDisabled = keepAwake }
                .onChange(of: keepAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
        }
    }
}

struct RootView: View {
    @State private var selection: AppSection? = .home

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(AppSection.allCases) { s in
                    Label(s.rawValue, systemImage: s.icon).tag(s)
                }
            }
            .navigationTitle("probably useless")
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
        } detail: {
            switch selection ?? .home {
            case .home: HomeView(selection: $selection)
            case .battery: BatteryView()
            case .network: NetworkView()
            case .music: MusicEntry(selection: $selection)
            case .video: VideoEntry(selection: $selection)
            case .pets: PetsView()
            case .settings: SettingsView()
            }
        }
    }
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
                    Text("An iPad version of the Android app \"probably useless\". Torrents, the downloader, file manager, antivirus, voice control, Wheel dial and home-screen widgets aren't included: iPadOS doesn't allow apps to do those things.")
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
