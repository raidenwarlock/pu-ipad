import SwiftUI
import WidgetKit
import AppIntents

// One widget that launches every page, like a small app grid.

enum WLines: String, AppEnum {
    case one, two
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Rows" }
    static var caseDisplayRepresentations: [WLines: DisplayRepresentation] { [.one: "1 row", .two: "2 rows"] }
}

enum WDirection: String, AppEnum {
    case horizontal, vertical
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Direction" }
    static var caseDisplayRepresentations: [WDirection: DisplayRepresentation] {
        [.horizontal: "Horizontal (icons run sideways)", .vertical: "Vertical (icons run downwards)"]
    }
}

struct LauncherWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Launcher"
    static var description = IntentDescription("Icons that open every page of the app.")
    @Parameter(title: "Direction", default: WDirection.horizontal) var direction: WDirection
    @Parameter(title: "Rows", default: WLines.two) var lines: WLines
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.auto) var opacity: WOpacity
    @Parameter(title: "Corners", default: WCorners.round) var corners: WCorners
    @Parameter(title: "Show names", default: false) var names: Bool
}

private struct LItem: Identifiable {
    let id: String
    let name: String
    let sf: String?
    let icon: VectorIcon?
    let c1: UInt32
    let c2: UInt32
}

private let lItems: [LItem] = [
    LItem(id: "home", name: "Home", sf: "circle.hexagongrid.fill", icon: nil, c1: 0x2D9CFF, c2: 0x1B4FD8),
    LItem(id: "music", name: "Music", sf: nil, icon: Icons.note, c1: 0xFF5C8A, c2: 0xD81B60),
    LItem(id: "video", name: "Video", sf: nil, icon: Icons.film, c1: 0xFFB74D, c2: 0xF57C00),
    LItem(id: "torrent", name: "Torrent", sf: nil, icon: Icons.bottle, c1: 0xFFD60A, c2: 0xC79A00),
    LItem(id: "documents", name: "Documents", sf: nil, icon: Icons.doc, c1: 0x4DA3FF, c2: 0x1565C0),
    LItem(id: "files", name: "Files", sf: "folder.fill", icon: nil, c1: 0x42C0FF, c2: 0x0A84FF),
    LItem(id: "battery", name: "Battery", sf: nil, icon: Icons.bolt, c1: 0x34D399, c2: 0x059669),
    LItem(id: "network", name: "Network", sf: nil, icon: Icons.globe, c1: 0x7C6CFF, c2: 0x4527A0),
    LItem(id: "hub", name: "Hub", sf: "line.3.horizontal", icon: nil, c1: 0xB388FF, c2: 0x7C4DFF),
    LItem(id: "settings", name: "Settings", sf: "gearshape.fill", icon: nil, c1: 0x9AA5B1, c2: 0x56616D)
]

private struct LTile: View {
    let item: LItem
    let size: CGFloat
    let names: Bool
    let st: WStyle

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(LinearGradient(colors: [wc(item.c1), wc(item.c2)], startPoint: .topLeading, endPoint: .bottomTrailing))
                if let sf = item.sf {
                    Image(systemName: sf)
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(.white)
                } else if let ic = item.icon {
                    VectorIconView(icon: ic, color: .white).frame(width: size * 0.5, height: size * 0.5)
                }
            }
            .frame(width: size, height: size)
            if names {
                Text(item.name)
                    .font(.system(size: max(10, size * 0.2), weight: .medium))
                    .foregroundStyle(st.main)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }
}

private struct LauncherView: View {
    let cfg: LauncherWidgetIntent
    let st: WStyle

    var body: some View {
        GeometryReader { geo in
            let pad: CGFloat = 14
            let w = geo.size.width - pad * 2
            let h = geo.size.height - pad * 2
            let lines = cfg.lines == .one ? 1 : 2
            let labelH: CGFloat = cfg.names ? 18 : 0
            let horizontal = cfg.direction == .horizontal
            let minCell: CGFloat = 58
            // how many icons run along the long side, how many lines across
            let along: Int = {
                let space = horizontal ? w : h
                let step = minCell + (horizontal ? 12 : 12 + labelH)
                let fit = max(1, Int((space + 12) / step))
                return min(fit, Int(ceil(Double(lItems.count) / Double(lines))))
            }()
            let cols = horizontal ? along : lines
            let rows = horizontal ? lines : along
            let gap: CGFloat = 12
            let cellW = (w - gap * CGFloat(cols - 1)) / CGFloat(cols)
            let cellH = (h - gap * CGFloat(rows - 1)) / CGFloat(rows) - labelH
            let size = max(34, min(min(cellW, cellH), 92))
            let shown = Array(lItems.prefix(cols * rows))
            VStack(spacing: gap) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(spacing: gap) {
                        ForEach(0..<cols, id: \.self) { c in
                            let i = r * cols + c
                            if i < shown.count {
                                Link(destination: WidgetBridge.url(shown[i].id)) {
                                    LTile(item: shown[i], size: size, names: cfg.names, st: st)
                                        .frame(maxWidth: .infinity)
                                }
                            } else {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
            .frame(width: w, height: h)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }
}

struct LauncherWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PULauncherV2", intent: LauncherWidgetIntent.self, provider: PUProvider<LauncherWidgetIntent>()) { e in
            let st = WStyle(theme: e.config.theme, opacity: e.config.opacity, accent: .blue, corners: e.config.corners)
            LauncherView(cfg: e.config, st: st)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WBackground(st: st))
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Launcher")
        .description("Icons that open every page. Long-press › Edit Widget for 1 or 2 rows, horizontal or vertical, and names.")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}
