import SwiftUI
import WidgetKit

/// Icon (and optional text) tile that opens one page, sized for the iPad widget families.
struct QuickTileView: View {
    @Environment(\.widgetFamily) private var family
    let icon: VectorIcon
    let st: WStyle
    let title: String
    let sub: String
    let iconOnly: Bool

    var body: some View {
        let small = family == .systemSmall
        let big = family == .systemLarge || family == .systemExtraLarge
        let iconSize: CGFloat = iconOnly ? (small ? 78 : (big ? 130 : 86)) : (small ? 54 : (big ? 90 : 64))
        Group {
            if iconOnly {
                VectorIconView(icon: icon, color: st.accent)
                    .frame(width: iconSize, height: iconSize)
            } else if small {
                VStack(spacing: 8) {
                    VectorIconView(icon: icon, color: st.accent).frame(width: iconSize, height: iconSize)
                    Text(title)
                        .font(.system(size: 17, weight: .bold)).foregroundStyle(st.main)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 12)).foregroundStyle(st.sub)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .padding(.horizontal, 12)
            } else {
                HStack(spacing: 18) {
                    VectorIconView(icon: icon, color: st.accent).frame(width: iconSize, height: iconSize)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.system(size: big ? 34 : 26, weight: .bold)).foregroundStyle(st.main)
                            .lineLimit(1).minimumScaleFactor(0.6)
                        if !sub.isEmpty {
                            Text(sub)
                                .font(.system(size: big ? 20 : 15)).foregroundStyle(st.sub)
                                .lineLimit(2).minimumScaleFactor(0.7)
                        }
                    }
                }
                .padding(.horizontal, 22)
            }
        }
    }
}

private func cap(_ s: String, _ fallback: String) -> String {
    s.trimmingCharacters(in: .whitespaces).isEmpty ? fallback : s
}

// MARK: Documents

struct DocsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PUDocs", intent: DocsWidgetIntent.self, provider: PUProvider<DocsWidgetIntent>()) { e in
            let st = WStyle(theme: e.config.theme, opacity: e.config.opacity, accent: e.config.accent, corners: e.config.corners)
            QuickTileView(icon: Icons.doc, st: st, title: cap(e.config.label, "Documents"), sub: "", iconOnly: e.config.style == .iconOnly)
                .puWidget(st, url: WidgetBridge.url("documents"))
        }
        .configurationDisplayName("Documents")
        .description("A shortcut to the Documents page.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

// MARK: Video

struct VideoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PUVideo", intent: VideoWidgetIntent.self, provider: PUProvider<VideoWidgetIntent>()) { e in
            let st = WStyle(theme: e.config.theme, opacity: e.config.opacity, accent: e.config.accent, corners: e.config.corners)
            let last = e.config.style == .lastVideo ? e.snap.lastVideo : ""
            QuickTileView(icon: Icons.film, st: st, title: cap(e.config.label, "Video"), sub: last, iconOnly: e.config.style == .iconOnly)
                .puWidget(st, url: WidgetBridge.url("video"))
        }
        .configurationDisplayName("Video")
        .description("A shortcut to the Video page, optionally showing the last video you played.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

// MARK: Torrent

struct TorrentWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PUTorrent", intent: TorrentWidgetIntent.self, provider: PUProvider<TorrentWidgetIntent>()) { e in
            let st = WStyle(theme: e.config.theme, opacity: e.config.opacity, accent: e.config.accent, corners: e.config.corners)
            var status = ""
            if e.config.style == .status {
                if e.snap.torrentTotal == 0 { status = "No torrents" }
                else if e.snap.torrentActive > 0 { status = "\(e.snap.torrentActive) active" }
                else { status = "\(e.snap.torrentTotal) torrents" }
            }
            QuickTileView(icon: Icons.bottle, st: st, title: cap(e.config.label, "Torrent"), sub: status, iconOnly: e.config.style == .iconOnly)
                .puWidget(st, url: WidgetBridge.url("torrent"))
        }
        .configurationDisplayName("Torrent")
        .description("A shortcut to the Torrent page, optionally showing how many torrents are active.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}
