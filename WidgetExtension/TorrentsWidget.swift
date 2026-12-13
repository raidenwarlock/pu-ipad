import SwiftUI
import WidgetKit
import AppIntents

struct TorrentsWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Torrents"
    static var description = IntentDescription("Progress of your downloads, with pause and resume for each.")
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.auto) var opacity: WOpacity
    @Parameter(title: "Accent", default: WAccent.yellow) var accent: WAccent
    @Parameter(title: "Corners", default: WCorners.round) var corners: WCorners
}

private func speed(_ b: Int64) -> String {
    if b <= 0 { return "" }
    let v = Double(b)
    if v >= 1_048_576 { return String(format: "%.1f MB/s", v / 1_048_576) }
    return String(format: "%.0f KB/s", v / 1024)
}

struct TorrentsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let e: PUEntry<TorrentsWidgetIntent>

    private var st: WStyle { WStyle(theme: e.config.theme, opacity: e.config.opacity, accent: e.config.accent, corners: e.config.corners) }
    private var rowsPerPage: Int { family == .systemMedium ? 2 : 5 }

    private func statusText(_ t: WTorrent) -> String {
        switch t.state {
        case 0: return "\(Int(t.progress * 100))%" + (t.down > 0 ? " \u{2022} \(speed(t.down))" : "")
        case 1: return "Done"
        case 3: return "Queued \u{2022} \(Int(t.progress * 100))%"
        default: return "Paused \u{2022} \(Int(t.progress * 100))%"
        }
    }

    private func row(_ t: WTorrent, _ h: CGFloat) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(st.main).lineLimit(1)
                ProgressView(value: Double(min(max(t.progress, 0), 1))).progressViewStyle(.linear)
                    .tint(t.state == 1 ? wc(0x2ED573) : st.accent)
                Text(statusText(t)).font(.system(size: 11)).foregroundStyle(st.sub).lineLimit(1)
            }
            if t.state != 1 {
                Button(intent: WidgetTorrentToggleIntent(hash: t.hash)) {
                    Image(systemName: t.state == 0 || t.state == 3 ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(wc(0x10151C))
                        .frame(width: 34, height: 34).background(Circle().fill(st.accent))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: h)
    }

    private func arrow(_ symbol: String, step: Int, on: Bool) -> some View {
        Button(intent: WidgetTorrentPageIntent(step: step)) {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold))
                .foregroundStyle(on ? st.main : st.sub.opacity(0.35))
                .frame(width: 30, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(st.main.opacity(on ? 0.12 : 0.05)))
        }
        .buttonStyle(.plain)
        .disabled(!on)
    }

    var body: some View {
        let list = e.snap.torrents
        let n = rowsPerPage
        let off = min(max(0, WidgetBridge.defaults?.integer(forKey: "torrentOffset") ?? 0), max(0, list.count - 1))
        let shown = Array(list.dropFirst(off).prefix(n))
        let active = list.filter { $0.state == 0 }.count
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Link(destination: WidgetBridge.url("torrent")) {
                    HStack(spacing: 8) {
                        VectorIconView(icon: Icons.bottle, color: st.accent).frame(width: 20, height: 20)
                        Text("Torrents").font(.system(size: 16, weight: .bold)).foregroundStyle(st.main)
                        Text(list.isEmpty ? "" : "\(active) active \u{2022} \(list.count) total")
                            .font(.system(size: 12)).foregroundStyle(st.sub).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                arrow("chevron.up", step: -n, on: off > 0)
                arrow("chevron.down", step: n, on: off + n < list.count)
            }
            if shown.isEmpty {
                Spacer()
                Text(WidgetBridge.container == nil ? "App Group unavailable" : (e.snap.time == 0 ? "Open the app once" : "No torrents"))
                    .font(.system(size: 14)).foregroundStyle(st.sub)
                Spacer()
            } else {
                GeometryReader { geo in
                    let h = min(60, (geo.size.height - CGFloat(n - 1) * 6) / CGFloat(n))
                    VStack(spacing: 6) {
                        ForEach(shown, id: \.hash) { t in row(t, h) }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WBackground(st: st))
        .containerBackground(for: .widget) { Color.clear }
    }
}

struct TorrentsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PUTorrents", intent: TorrentsWidgetIntent.self, provider: PUProvider<TorrentsWidgetIntent>(refreshMinutes: 5)) { e in
            TorrentsWidgetView(e: e)
        }
        .configurationDisplayName("Torrents")
        .description("Download progress, with pause and resume for each. Use the arrows to see more.")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}
