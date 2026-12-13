import SwiftUI
import WidgetKit
import AppIntents

struct DashboardWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Dashboard"
    static var description = IntentDescription("Battery, music, downloads, video and network at a glance. Tap a card to open it.")
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.auto) var opacity: WOpacity
    @Parameter(title: "Corners", default: WCorners.round) var corners: WCorners
}

private struct Card: Identifiable {
    let id: String
    let title: String
    let value: String
    let sub: String
    let icon: VectorIcon?
    let sf: String?
    let c1: UInt32
    let c2: UInt32
    let progress: Double?
}

struct DashboardWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let e: PUEntry<DashboardWidgetIntent>
    private var st: WStyle { WStyle(theme: e.config.theme, opacity: e.config.opacity, accent: .blue, corners: e.config.corners) }

    private func cards() -> [Card] {
        let s = e.snap
        let first = s.torrents.first
        let batt = s.level < 0 ? "--" : "\(s.level)%"
        let battSub = s.level < 0 ? "Open the app once" : (s.charging ? "Charging" : (s.full ? "Full" : (s.lowPower ? "Low Power Mode" : "On battery")))
        let music = s.hasSong ? s.title : "Nothing playing"
        let musicSub = s.hasSong ? (s.playing ? "Playing \u{2022} \(s.artist)" : "Paused \u{2022} \(s.artist)") : "Tap to open"
        var tVal = "No torrents", tSub = "Tap to open"
        if s.torrentTotal > 0 {
            tVal = s.torrentActive > 0 ? "\(s.torrentActive) downloading" : "\(s.torrentTotal) torrents"
            if let f = first { tSub = "\(f.name) \u{2022} \(Int(f.progress * 100))%" }
        }
        return [
            Card(id: "battery", title: "Battery", value: batt, sub: battSub, icon: Icons.bolt, sf: nil, c1: 0x34D399, c2: 0x059669, progress: s.level < 0 ? nil : Double(s.level) / 100),
            Card(id: "music", title: "Music", value: music, sub: musicSub, icon: Icons.note, sf: nil, c1: 0xFF5C8A, c2: 0xD81B60, progress: s.hasSong && s.duration > 0 ? min(1, s.position / s.duration) : nil),
            Card(id: "torrent", title: "Torrent", value: tVal, sub: tSub, icon: Icons.bottle, sf: nil, c1: 0xFFD60A, c2: 0xC79A00, progress: first.map { Double($0.progress) }),
            Card(id: "video", title: "Video", value: s.lastVideo.isEmpty ? "No history" : s.lastVideo, sub: s.lastVideo.isEmpty ? "Tap to open" : "Last played", icon: Icons.film, sf: nil, c1: 0xFFB74D, c2: 0xF57C00, progress: nil),
            Card(id: "network", title: "Network", value: s.netLine.isEmpty ? "--" : s.netLine.components(separatedBy: " \u{2022} ").first ?? s.netLine,
                 sub: s.netLine.contains("last test") ? (s.netLine.components(separatedBy: " \u{2022} ").last ?? "") : "Tap to open", icon: Icons.globe, sf: nil, c1: 0x7C6CFF, c2: 0x4527A0, progress: nil),
            Card(id: "files", title: "Files", value: "Browse", sub: "Open your storage", icon: nil, sf: "folder.fill", c1: 0x42C0FF, c2: 0x0A84FF, progress: nil)
        ]
    }

    private func card(_ c: Card, compact: Bool) -> some View {
        Link(destination: WidgetBridge.url(c.id)) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: [wc(c.c1), wc(c.c2)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    if let sf = c.sf { Image(systemName: sf).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white) }
                    else if let ic = c.icon { VectorIconView(icon: ic, color: .white).frame(width: 18, height: 18) }
                }
                .frame(width: compact ? 34 : 40, height: compact ? 34 : 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(st.sub).tracking(0.8)
                    Text(c.value).font(.system(size: compact ? 14 : 16, weight: .bold)).foregroundStyle(st.main).lineLimit(1).minimumScaleFactor(0.7)
                    if let p = c.progress {
                        ProgressView(value: min(max(p, 0), 1)).progressViewStyle(.linear).tint(wc(c.c1)).scaleEffect(y: 0.8)
                    } else {
                        Text(c.sub).font(.system(size: 11)).foregroundStyle(st.sub).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(st.main.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(st.main.opacity(0.08), lineWidth: 1))
        }
    }

    var body: some View {
        let all = cards()
        let cols = family == .systemExtraLarge ? 3 : 2
        let count = family == .systemMedium ? 4 : 6
        let shown = Array(all.prefix(count))
        let rows = (shown.count + cols - 1) / cols
        VStack(spacing: 8) {
            ForEach(0..<rows, id: \.self) { r in
                HStack(spacing: 8) {
                    ForEach(0..<cols, id: \.self) { c in
                        let i = r * cols + c
                        if i < shown.count { card(shown[i], compact: family == .systemMedium) } else { Color.clear.frame(maxWidth: .infinity) }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WBackground(st: st))
        .containerBackground(for: .widget) { Color.clear }
    }
}

struct DashboardWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PUDashboard", intent: DashboardWidgetIntent.self, provider: PUProvider<DashboardWidgetIntent>(refreshMinutes: 10)) { e in
            DashboardWidgetView(e: e)
        }
        .configurationDisplayName("Dashboard")
        .description("Battery, music, downloads, video and network at a glance. Tap a card to open it.")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}
