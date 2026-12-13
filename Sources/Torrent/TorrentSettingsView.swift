import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Torrent settings (Android TorrentSettingsActivity). page == "" is the list of sections.

private let tSections: [(String, String, String)] = [
    ("Storage", "storage", "folder"),
    ("Bandwidth", "bandwidth", "speedometer"),
    ("Torrent", "torrent", "arrow.down.circle"),
    ("Interface", "interface", "rectangle.on.rectangle"),
    ("Network", "network", "globe"),
    ("Privacy & Security", "privacy", "lock"),
    ("Power management", "power", "bolt"),
    ("Scheduling", "scheduling", "clock"),
    ("Feeds", "feeds", "list.bullet"),
    ("Advanced", "advanced", "gearshape"),
    ("About", "about", "info.circle")
]

struct TorrentSettingsView: View {
    let page: String
    let push: (String) -> Void
    let back: () -> Void
    @ObservedObject private var eng = TorrentEngine.shared
    @State private var rev = 0                       // bumps to redraw after a preference changes
    @State private var prompt: PromptSpec?
    @State private var choice: ChoiceSpec?
    @State private var showFolder = false
    @State private var pathCallback: ((String) -> Void)?
    @State private var timeSpec: TimeSpec?
    @State private var showProxy = false
    @State private var born = TorrentEngine.shared.exitStamp

    struct ChoiceSpec: Identifiable {
        let id = UUID()
        var title: String
        var options: [String]
        var selected: Int
        var onPick: (Int) -> Void
    }
    struct TimeSpec: Identifiable {
        let id = UUID()
        var title: String
        var minutes: Int
        var set: (Int) -> Void
    }

    private var title: String { tSections.first { $0.1 == page }?.0 ?? "Settings" }

    var body: some View {
        ZStack {
            TT.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                TBar { TIconButton(system: "arrow.left") { back() }; Spacer() }
                HStack { TTitle(text: title); Spacer() }.padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 14)
                ScrollView {
                    VStack(spacing: 0) {
                        let _ = rev
                        content
                        Color.clear.frame(height: 60)
                    }
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
            }
        }
        .navigationBarHidden(true)
        .sheet(item: $prompt) { PromptSheet($0) }
        .sheet(item: $choice) { c in ChoiceSheet(title: c.title, options: c.options, selected: c.selected, instant: true, onPick: c.onPick) }
        .sheet(isPresented: $showProxy, onDismiss: { rev += 1 }) { ProxySheet() }
        .sheet(item: $timeSpec, onDismiss: { rev += 1 }) { TimeSheet(spec: $0) }
        .fileImporter(isPresented: $showFolder, allowedContentTypes: [.folder]) { r in
            if case .success(let u) = r { pathCallback?(FolderAccess.remember(u)); rev += 1 }
        }
        .onChange(of: eng.exitStamp) { _, s in if s != born { back() } }
        .onDisappear { eng.applySettings() }
    }

    // MARK: rows

    private func section(_ t: String) -> some View {
        HStack { Text(t).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(TT.accent); Spacer() }
            .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 4)
    }

    private func row(_ title: String, _ summary: String? = nil, enabled: Bool = true, trailing: AnyView? = nil, onTap: (() -> Void)? = nil) -> some View {
        VStack(spacing: 0) {
            Button { if enabled { onTap?() } } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 16)).foregroundStyle(enabled ? TT.text : TT.faint)
                        if let s = summary, !s.isEmpty {
                            Text(s).font(.system(size: 13.5)).foregroundStyle(enabled ? TT.sub : TT.faint).multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 8)
                    if let trailing { trailing }
                }
                .padding(.horizontal, 24).padding(.vertical, 15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            TDivider().padding(.horizontal, 24)
        }
    }

    private func hint(_ t: String) -> some View {
        HStack { Text(t).font(.system(size: 13)).foregroundStyle(TT.sub).lineSpacing(3); Spacer(minLength: 0) }
            .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 6)
    }

    private func toggle(_ title: String, _ desc: String? = nil, get: @escaping () -> Bool, set: @escaping (Bool) -> Void, enabled: Bool = true) -> some View {
        row(title, desc, enabled: enabled,
            trailing: AnyView(TToggle(isOn: Binding(get: get, set: { if enabled { set($0); rev += 1 } })).opacity(enabled ? 1 : 0.4).allowsHitTesting(enabled)),
            onTap: { set(!get()); rev += 1 })
    }

    private func number(_ title: String, _ summary: @escaping (Int) -> String, get: @escaping () -> Int, set: @escaping (Int) -> Void,
                        min: Int = 0, hint h: String = "", enabled: Bool = true) -> some View {
        row(title, summary(get()), enabled: enabled) {
            prompt = PromptSpec(title: h.isEmpty ? title : "\(title) (\(h))", initial: String(get()), keyboard: .numberPad) { v in
                if let n = Int(v) { set(max(n, min)); rev += 1 }
            }
        }
    }

    private func choiceRow(_ title: String, _ options: [String], get: @escaping () -> Int, set: @escaping (Int) -> Void) -> some View {
        row(title, options.indices.contains(get()) ? options[get()] : "") {
            choice = ChoiceSpec(title: title, options: options, selected: get()) { set($0); rev += 1 }
        }
    }

    private func pathRow(_ title: String, get: @escaping () -> String, set: @escaping (String) -> Void, enabled: Bool = true) -> some View {
        row(title, get().isEmpty ? "Not set" : get(), enabled: enabled) { pathCallback = set; showFolder = true }
    }

    private func timeRow(_ title: String, get: @escaping () -> Int, set: @escaping (Int) -> Void) -> some View {
        let m = get()
        return row(title, m < 0 ? "Disabled" : String(format: "%02d:%02d", m / 60, m % 60)) {
            timeSpec = TimeSpec(title: title, minutes: m, set: set)
        }
    }

    // MARK: pages

    @ViewBuilder private var content: some View {
        switch page {
        case "": home
        case "storage": storage
        case "bandwidth": bandwidth
        case "torrent": torrent
        case "interface": iface
        case "network": network
        case "privacy": privacy
        case "power": power
        case "scheduling": scheduling
        case "feeds": feeds
        case "advanced": advanced
        default: about
        }
    }

    private var home: some View {
        VStack(spacing: 0) {
            ForEach(tSections, id: \.1) { s in
                Button { push(s.1) } label: {
                    HStack(spacing: 20) {
                        Image(systemName: s.2).font(.system(size: 18)).foregroundStyle(TT.sub).frame(width: 22)
                        Text(s.0).font(.system(size: 17)).foregroundStyle(TT.text)
                        Spacer()
                    }
                    .padding(.horizontal, 24).padding(.vertical, 15).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private var storage: some View {
        VStack(spacing: 0) {
            pathRow("Storage path", get: { TPrefs.savePathOrDefault() }, set: { TPrefs.savePath = $0 })
            section("Move after download")
            toggle("Move after download", get: { TPrefs.moveAfter }, set: { TPrefs.moveAfter = $0 })
            pathRow("Move completed to location", get: { TPrefs.moveTo.isEmpty ? TPrefs.savePathOrDefault() : TPrefs.moveTo },
                    set: { TPrefs.moveTo = $0 }, enabled: TPrefs.moveAfter)
            section("Copy torrent files")
            toggle("Copy torrent files", "Torrent files for magnet links will be copied after metadata is downloaded",
                   get: { TPrefs.copyTorrentFiles }, set: { TPrefs.copyTorrentFiles = $0 })
            pathRow("Copy torrent files to location", get: { TPrefs.copyTorrentTo }, set: { TPrefs.copyTorrentTo = $0 }, enabled: TPrefs.copyTorrentFiles)
            section("Watch incoming directory")
            toggle("Watch incoming directory",
                   "While the torrent engine is running, the torrent files found in this directory are added automatically. The torrent files are deleted after adding.",
                   get: { TPrefs.watchDir }, set: { TPrefs.watchDir = $0 })
            pathRow("Select the directory to watch", get: { TPrefs.watchPath }, set: { TPrefs.watchPath = $0 }, enabled: TPrefs.watchDir)
        }
    }

    private var bandwidth: some View {
        VStack(spacing: 0) {
            section("Bandwidth")
            number("Maximum download speed", { $0 == 0 ? "\u{221E} \u{2193}" : "\($0) KB/s \u{2193}" }, get: { TPrefs.maxDown }, set: { TPrefs.maxDown = $0 }, hint: "KB/s, 0 = unlimited")
            number("Maximum upload speed", { $0 == 0 ? "\u{221E} \u{2191}" : "\($0) KB/s \u{2191}" }, get: { TPrefs.maxUp }, set: { TPrefs.maxUp = $0 }, hint: "KB/s, 0 = unlimited")
            hint("Tip: cap upload at about 80% of your max upload speed. Maxing it out chokes ACK packets and slows downloads. Don\u{2019}t set it near zero either; peers reward uploaders with better speeds.")
            section("Connection settings")
            number("Maximum number of connections", { "Current value is \($0)" }, get: { TPrefs.maxConnections }, set: { TPrefs.maxConnections = $0 }, min: 2, hint: "200\u{2013}500 recommended")
            number("Maximum connections per torrent", { $0 == 0 ? "Unlimited" : "Current value is \($0)" }, get: { TPrefs.maxConnPerTorrent }, set: { TPrefs.maxConnPerTorrent = $0 }, hint: "50\u{2013}100 recommended, 0 = unlimited")
            hint("Tip: very low limits starve you of peers.")
        }
    }

    private var torrent: some View {
        VStack(spacing: 0) {
            Group {
            section("Queue")
            number("Maximum active downloads", { "Current value is \($0)" }, get: { TPrefs.activeDownloads }, set: { TPrefs.activeDownloads = $0 }, min: 1)
            number("Maximum active uploads", { "Current value is \($0)" }, get: { TPrefs.activeUploads }, set: { TPrefs.activeUploads = $0 })
            number("Maximum active torrents", { "Current value is \($0)" }, get: { TPrefs.activeTorrents }, set: { TPrefs.activeTorrents = $0 }, min: 1)
            hint("Tip: 2\u{2013}5 active torrents at a time is often faster overall. Too many split your bandwidth.")
            toggle("Add new torrents on top of the queue", get: { TPrefs.addOnTop }, set: { TPrefs.addOnTop = $0 })
            }
            Group {
            section("Default settings")
            row("Default trackers", "These trackers will be added to every torrent that you add.") {
                prompt = PromptSpec(title: "Default trackers", initial: TPrefs.defaultTrackers, hint: "One tracker URL per line", multiline: true) {
                    TPrefs.defaultTrackers = $0; rev += 1
                }
            }
            toggle("Sequential download", get: { TPrefs.sequential }, set: { TPrefs.sequential = $0 })
            toggle("Download first and last pieces first", get: { TPrefs.firstLast }, set: { TPrefs.firstLast = $0 })
            section("Seeding limits")
            row("Seeding limits", seedSummary) {
                choice = ChoiceSpec(title: "Seeding limits", options: ["Off", "Share ratio", "Seeding time (minutes)"], selected: TPrefs.seedMode) { w in
                    switch w {
                    case 0: TPrefs.seedMode = 0; rev += 1
                    case 1:
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            prompt = PromptSpec(title: "Stop at share ratio", initial: String(TPrefs.seedRatio), keyboard: .decimalPad) {
                                TPrefs.seedRatio = Float($0) ?? 2; TPrefs.seedMode = 1; rev += 1
                            }
                        }
                    default:
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            prompt = PromptSpec(title: "Stop after minutes", initial: String(TPrefs.seedMinutes), keyboard: .numberPad) {
                                TPrefs.seedMinutes = Int($0) ?? 60; TPrefs.seedMode = 2; rev += 1
                            }
                        }
                    }
                }
            }
            }
        }
    }

    private var seedSummary: String {
        switch TPrefs.seedMode {
        case 1: return "Share ratio \(TPrefs.seedRatio)"
        case 2: return "Seeding time \(TPrefs.seedMinutes) min"
        default: return "Off"
        }
    }

    private var iface: some View {
        VStack(spacing: 0) {
            choiceRow("Piece map style", ["Squares", "Dots", "Bars"], get: { TPrefs.pieceStyle }, set: { TPrefs.pieceStyle = $0 })
            section("Notification settings")
            toggle("Torrent finish notification", "Show a notification when a torrent finishes downloading", get: { TPrefs.notifyFinish }, set: { TPrefs.notifyFinish = $0 })
            toggle("Play notification sound", "Play the notification sound when a torrent finishes downloading", get: { TPrefs.notifySound }, set: { TPrefs.notifySound = $0 })
        }
    }

    private var network: some View {
        VStack(spacing: 0) {
            Group {
            section("Port settings")
            toggle("Use random port", "A random port will be assigned from range 49152\u{2013}65535", get: { TPrefs.randomPort }, set: { TPrefs.randomPort = $0 })
            number("Set a port number", { "Current value is \($0)" }, get: { TPrefs.port }, set: { TPrefs.port = min(max($0, 1024), 65535) }, min: 1024, enabled: !TPrefs.randomPort)
            section("Network extras")
            }
            Group {
            toggle("Enable DHT", get: { TPrefs.dht }, set: { TPrefs.dht = $0 })
            toggle("Enable LSD", get: { TPrefs.lsd }, set: { TPrefs.lsd = $0 })
            toggle("Enable UPnP", get: { TPrefs.upnp }, set: { TPrefs.upnp = $0 })
            toggle("Enable NAT-PMP", get: { TPrefs.natpmp }, set: { TPrefs.natpmp = $0 })
            toggle("Enable peer exchange", get: { TPrefs.pex }, set: { TPrefs.pex = $0 })
            toggle("Always contact all trackers", get: { TPrefs.allTrackers }, set: { TPrefs.allTrackers = $0 })
            toggle("Enable uTP", get: { TPrefs.utp }, set: { TPrefs.utp = $0 })
            section("Tips")
            hint("\u{2022} Forward your listening port on the router (or keep UPnP / NAT-PMP on). Without it you can only connect out, which cuts available peers.\n" +
                 "\u{2022} Use a stable connection: Ethernet or strong Wi-Fi beats weak signal.\n" +
                 "\u{2022} Pause other bandwidth use (streaming, big downloads).\n" +
                 "\u{2022} DHT, PEX and LSD find more peers beyond the tracker. They are disabled on private-tracker torrents by design.")
            }
        }
    }

    private var privacy: some View {
        let types = ["(None)", "SOCKS4", "SOCKS5", "HTTP"]
        return VStack(spacing: 0) {
            toggle("VPN only", "If enabled, torrents will download and upload only if a VPN is connected", get: { TPrefs.vpnOnly }, set: { TPrefs.vpnOnly = $0 })
            section("Encryption")
            choiceRow("Incoming connections", ["Enabled", "Disabled"], get: { TPrefs.encIncoming ? 0 : 1 }, set: { TPrefs.encIncoming = $0 == 0 })
            choiceRow("Outgoing connections", ["Enabled", "Disabled"], get: { TPrefs.encOutgoing ? 0 : 1 }, set: { TPrefs.encOutgoing = $0 == 0 })
            choiceRow("Encryption level", ["Plaintext", "RC4", "Both"], get: { TPrefs.encLevel }, set: { TPrefs.encLevel = $0 })
            section("Proxy settings")
            hint("Tip: keep encryption enabled. Some ISPs throttle unencrypted BitTorrent traffic.\nIf normal downloads are fast but torrents are slow, your ISP may be throttling. A VPN can bypass it, but pick one that explicitly supports P2P, ideally with port forwarding.")
            row("Proxy settings", TPrefs.proxyType == 0 ? types[0] : "\(types[min(TPrefs.proxyType, 3)])  \(TPrefs.proxyHost):\(TPrefs.proxyPort)") { showProxy = true }
        }
    }

    private var power: some View {
        VStack(spacing: 0) {
            toggle("WiFi only", TPrefs.wifiOnly ? "Torrents will download and upload only on WiFi" : "Torrents will download and upload on both WiFi and mobile networks",
                   get: { TPrefs.wifiOnly }, set: { TPrefs.wifiOnly = $0 })
            toggle("Shutdown when downloads complete",
                   "If enabled, the app will shutdown when all downloads have completed in the background. It will shutdown even if \u{201C}Keep running in background\u{201D} is enabled.",
                   get: { TPrefs.shutdownWhenComplete }, set: { TPrefs.shutdownWhenComplete = $0 })
            toggle("Keep running in background",
                   "If enabled, the torrent engine will keep running even if all torrents are paused. This is useful when RSS feeds need to be refreshed automatically even when no torrents are running.",
                   get: { TPrefs.keepRunning }, set: { TPrefs.keepRunning = $0 })
            toggle("Continue in the background",
                   "iPadOS stops apps soon after you leave them. If enabled, a silent sound plays while torrents are running so downloads continue when you leave the app or the screen turns off. It uses more battery, and swiping the app away still stops it.",
                   get: { TPrefs.bgAudio }, set: { TPrefs.bgAudio = $0 })
            toggle("Keep CPU awake", "Enabling this will increase the battery usage. Use this option if the download speed reduces when screen turns off.",
                   get: { TPrefs.keepCpu }, set: { TPrefs.keepCpu = $0 })
            section("Battery settings")
            toggle("Download/upload only when charging", "If enabled, torrents will download/upload only when charging. All torrents will pause when not connected to charger.",
                   get: { TPrefs.chargingOnly }, set: { TPrefs.chargingOnly = $0 })
            toggle("Enable battery limit", "All torrents will be paused if the battery level goes below the specified limit. When charging, torrents are distributed regardless of the limit.",
                   get: { TPrefs.batteryLimitOn }, set: { TPrefs.batteryLimitOn = $0 })
            number("Battery level limit", { "\($0)%" }, get: { TPrefs.batteryLimit }, set: { TPrefs.batteryLimit = min(max($0, 1), 99) }, min: 1, enabled: TPrefs.batteryLimitOn)
        }
    }

    private var scheduling: some View {
        VStack(spacing: 0) {
            timeRow("Scheduled start time", get: { TPrefs.startMin }, set: { TPrefs.startMin = $0 })
            timeRow("Scheduled shutdown time", get: { TPrefs.stopMin }, set: { TPrefs.stopMin = $0 })
            toggle("Run only once", get: { TPrefs.runOnce }, set: { TPrefs.runOnce = $0 }, enabled: TPrefs.startMin >= 0 || TPrefs.stopMin >= 0)
            toggle("Resume all", get: { TPrefs.resumeAllOnStart }, set: { TPrefs.resumeAllOnStart = $0 }, enabled: TPrefs.startMin >= 0)
        }
    }

    private var feeds: some View {
        VStack(spacing: 0) {
            number("Feed refresh interval", { "Current value is \($0)" }, get: { TPrefs.feedRefreshMin }, set: { TPrefs.feedRefreshMin = $0 }, min: 5, hint: "minutes")
            number("Remove old items", { "Old items will be removed from feeds after every \($0) days" }, get: { TPrefs.feedKeepDays }, set: { TPrefs.feedKeepDays = $0 }, min: 1, hint: "days")
        }
    }

    private var advanced: some View {
        row("Network interface", TPrefs.netIface.isEmpty ? "Any interface" : TPrefs.netIface) {
            let all = ["Any interface"] + Self.interfaces()
            let cur = TPrefs.netIface.isEmpty ? 0 : max(0, all.firstIndex(of: TPrefs.netIface) ?? 0)
            choice = ChoiceSpec(title: "Network interface", options: all, selected: cur) { TPrefs.netIface = $0 == 0 ? "" : all[$0]; rev += 1 }
        }
    }

    private var about: some View {
        HStack {
            Text("A BitTorrent client built on libtorrent.\n\nDownloads are stored in the folder from Settings > Storage. Only download and share content you have the right to.")
                .font(.system(size: 15)).foregroundStyle(TT.sub).lineSpacing(4)
            Spacer(minLength: 0)
        }.padding(.horizontal, 24).padding(.vertical, 8)
    }

    static func interfaces() -> [String] {
        var out: [String] = []
        var ifa: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifa) == 0, let first = ifa {
            var p: UnsafeMutablePointer<ifaddrs>? = first
            while let c = p {
                let n = String(cString: c.pointee.ifa_name)
                if !out.contains(n) { out.append(n) }
                p = c.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        return out
    }
}

// MARK: - sheets

private struct TimeSheet: View {
    let spec: TorrentSettingsView.TimeSpec
    @State private var date: Date
    @Environment(\.dismiss) private var dismiss
    init(spec: TorrentSettingsView.TimeSpec) {
        self.spec = spec
        let m = spec.minutes < 0 ? 22 * 60 : spec.minutes
        _date = State(initialValue: Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date())
    }
    var body: some View {
        VStack(spacing: 8) {
            Text(spec.title).font(.system(size: 20, weight: .medium)).foregroundStyle(TT.text).frame(maxWidth: .infinity, alignment: .leading)
            DatePicker("", selection: $date, displayedComponents: .hourAndMinute).datePickerStyle(.wheel).labelsHidden()
            HStack {
                Button("Disable") { spec.set(-1); dismiss() }.foregroundStyle(TT.accent)
                Spacer()
                Button("Cancel") { dismiss() }.foregroundStyle(TT.accent).padding(.horizontal, 12)
                Button("OK") {
                    let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                    spec.set((c.hour ?? 0) * 60 + (c.minute ?? 0)); dismiss()
                }.foregroundStyle(TT.accent).fontWeight(.medium)
            }
        }
        .padding(22).background(TT.bg.ignoresSafeArea()).presentationDetents([.height(340)])
    }
}

private struct ProxySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var type = TPrefs.proxyType
    @State private var host = TPrefs.proxyHost
    @State private var port = String(TPrefs.proxyPort)
    @State private var user = TPrefs.proxyUser
    @State private var pass = TPrefs.proxyPass
    private let types = ["(None)", "SOCKS4", "SOCKS5", "HTTP"]

    private func box(_ hint: String, _ text: Binding<String>, secure: Bool = false, number: Bool = false) -> some View {
        Group {
            if secure { SecureField(hint, text: text) } else { TextField(hint, text: text).keyboardType(number ? .numberPad : .URL) }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .foregroundStyle(TT.text).padding(12).background(TT.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Proxy settings").font(.system(size: 20, weight: .medium)).foregroundStyle(TT.text)
                ForEach(types.indices, id: \.self) { i in
                    Button { type = i } label: {
                        HStack(spacing: 14) {
                            Image(systemName: type == i ? "largecircle.fill.circle" : "circle").foregroundStyle(type == i ? TT.accent : TT.faint)
                            Text(types[i]).font(.system(size: 16)).foregroundStyle(TT.text)
                            Spacer()
                        }.padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if type != 0 {
                    box("Host", $host)
                    box("Port", $port, number: true)
                    box("Username (optional)", $user)
                    box("Password (optional)", $pass, secure: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.foregroundStyle(TT.accent).padding(.horizontal, 12)
                    Button("Save") {
                        TPrefs.proxyType = type
                        if type != 0 {
                            TPrefs.proxyHost = host.trimmingCharacters(in: .whitespaces)
                            TPrefs.proxyPort = Int(port) ?? 1080
                            TPrefs.proxyUser = user.trimmingCharacters(in: .whitespaces)
                            TPrefs.proxyPass = pass
                        }
                        dismiss()
                    }.foregroundStyle(TT.accent).fontWeight(.medium)
                }
            }.padding(22)
        }
        .background(TT.bg.ignoresSafeArea())
        .presentationDetents([.large])
    }
}
