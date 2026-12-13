import SwiftUI
import WidgetKit
import AppIntents

func wc(_ hex: UInt32, _ a: Double = 1) -> Color {
    Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
          blue: Double(hex & 0xFF) / 255, opacity: a)
}

// MARK: - options (the Android widget settings, as widget configuration)

enum WTheme: String, AppEnum {
    case dark, light, glass, clear
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Theme" }
    static var caseDisplayRepresentations: [WTheme: DisplayRepresentation] {
        [.dark: "Dark", .light: "Light", .glass: "Glass", .clear: "Clear"]
    }
}

enum WOpacity: String, AppEnum {
    case auto, p100, p85, p70, p55, p40, p25
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Opacity" }
    static var caseDisplayRepresentations: [WOpacity: DisplayRepresentation] {
        [.auto: "Automatic", .p100: "100%", .p85: "85%", .p70: "70%", .p55: "55%", .p40: "40%", .p25: "25%"]
    }
}

enum WAccent: String, AppEnum {
    case blue, pink, green, orange, purple, yellow
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Accent" }
    static var caseDisplayRepresentations: [WAccent: DisplayRepresentation] {
        [.blue: "Blue", .pink: "Pink", .green: "Green", .orange: "Orange", .purple: "Purple", .yellow: "Yellow"]
    }
}

enum WCorners: String, AppEnum {
    case round, pill, square
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Corners" }
    static var caseDisplayRepresentations: [WCorners: DisplayRepresentation] {
        [.round: "Round", .pill: "Pill", .square: "Square"]
    }
}

enum WQuickStyle: String, AppEnum {
    case iconText, iconOnly
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Style" }
    static var caseDisplayRepresentations: [WQuickStyle: DisplayRepresentation] {
        [.iconText: "Icon and text", .iconOnly: "Icon only"]
    }
}

enum WVideoStyle: String, AppEnum {
    case iconText, iconOnly, lastVideo
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Style" }
    static var caseDisplayRepresentations: [WVideoStyle: DisplayRepresentation] {
        [.iconText: "Icon and text", .iconOnly: "Icon only", .lastVideo: "Icon and last played video"]
    }
}

enum WTorrentStyle: String, AppEnum {
    case iconText, iconOnly, status
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Style" }
    static var caseDisplayRepresentations: [WTorrentStyle: DisplayRepresentation] {
        [.iconText: "Icon and text", .iconOnly: "Icon only", .status: "Icon and torrent status"]
    }
}

enum WMusicStyle: String, AppEnum {
    case iconText, iconOnly, nowPlaying
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Style" }
    static var caseDisplayRepresentations: [WMusicStyle: DisplayRepresentation] {
        [.iconText: "Icon and text", .iconOnly: "Icon only", .nowPlaying: "Now playing"]
    }
}

// MARK: - configuration intents (long-press the widget, Edit Widget)

struct InfoWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Information"
    static var description = IntentDescription("Clock, battery, memory and connection at a glance.")
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.auto) var opacity: WOpacity
}

struct MusicWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Music"
    static var description = IntentDescription("Opens Music, or shows what is playing with play, previous and next buttons.")
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.auto) var opacity: WOpacity
    @Parameter(title: "Accent", default: WAccent.blue) var accent: WAccent
    @Parameter(title: "Style", default: WMusicStyle.nowPlaying) var style: WMusicStyle
    @Parameter(title: "Corners", default: WCorners.round) var corners: WCorners
    @Parameter(title: "Label", default: "Music") var label: String
}

struct VideoWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Video"
    static var description = IntentDescription("Opens the Video page.")
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.auto) var opacity: WOpacity
    @Parameter(title: "Accent", default: WAccent.orange) var accent: WAccent
    @Parameter(title: "Style", default: WVideoStyle.iconText) var style: WVideoStyle
    @Parameter(title: "Corners", default: WCorners.round) var corners: WCorners
    @Parameter(title: "Label", default: "Video") var label: String
}

struct TorrentWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Torrent"
    static var description = IntentDescription("Opens the Torrent page.")
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.auto) var opacity: WOpacity
    @Parameter(title: "Accent", default: WAccent.yellow) var accent: WAccent
    @Parameter(title: "Style", default: WTorrentStyle.iconText) var style: WTorrentStyle
    @Parameter(title: "Corners", default: WCorners.round) var corners: WCorners
    @Parameter(title: "Label", default: "Torrent") var label: String
}

struct DocsWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Documents"
    static var description = IntentDescription("Opens the Documents page.")
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.auto) var opacity: WOpacity
    @Parameter(title: "Accent", default: WAccent.blue) var accent: WAccent
    @Parameter(title: "Style", default: WQuickStyle.iconText) var style: WQuickStyle
    @Parameter(title: "Corners", default: WCorners.round) var corners: WCorners
    @Parameter(title: "Label", default: "Documents") var label: String
}

// MARK: - resolved look

struct WStyle {
    let theme: WTheme
    let opacityValue: Double
    let accent: Color
    let corners: WCorners

    init(theme: WTheme, opacity: WOpacity, accent: WAccent = .blue, corners: WCorners = .round) {
        self.theme = theme
        switch opacity {
        case .auto: opacityValue = theme == .glass ? 0.35 : (theme == .clear ? 0 : 0.90)
        case .p100: opacityValue = 1
        case .p85: opacityValue = 0.85
        case .p70: opacityValue = 0.70
        case .p55: opacityValue = 0.55
        case .p40: opacityValue = 0.40
        case .p25: opacityValue = 0.25
        }
        switch accent {
        case .blue: self.accent = wc(0x4DA3FF)
        case .pink: self.accent = wc(0xFF5C8A)
        case .green: self.accent = wc(0x2ED573)
        case .orange: self.accent = wc(0xFFB74D)
        case .purple: self.accent = wc(0xB388FF)
        case .yellow: self.accent = wc(0xFFD60A)
        }
        self.corners = corners
    }

    var bg: Color { theme == .light ? wc(0xF5F7FA) : wc(0x050A14) }
    var main: Color { theme == .light ? wc(0x1B2430) : .white }
    var sub: Color { theme == .light ? wc(0x4A5663) : wc(0xCFD8DC) }
}

/// The widget's rounded panel: Dark, Light, Glass (blurred) or Clear, with the chosen opacity and corner shape.
struct WBackground: View {
    let st: WStyle
    var art: UIImage? = nil

    private var shape: AnyShape {
        switch st.corners {
        case .round: return AnyShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        case .pill: return AnyShape(Capsule())
        case .square: return AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    var body: some View {
        ZStack {
            if let a = art {
                GeometryReader { geo in
                    Image(uiImage: a)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: 22)
                        .scaleEffect(1.25)
                }
                st.bg.opacity(0.30 + 0.45 * st.opacityValue)
                LinearGradient(colors: [st.bg.opacity(0), st.bg.opacity(0.38)], startPoint: .center, endPoint: .bottom)
            } else if st.theme == .glass {
                Rectangle().fill(.ultraThinMaterial)
                st.bg.opacity(st.opacityValue * 0.6)
            } else {
                st.bg.opacity(st.opacityValue)
            }
        }
        .clipShape(shape)
        .padding(st.corners == .round ? 0 : 5)
    }
}

extension View {
    /// Full-bleed content with the panel behind it.
    func puWidget(_ st: WStyle, art: UIImage? = nil, url: URL) -> some View {
        self
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WBackground(st: st, art: art))
            .widgetURL(url)
            .containerBackground(for: .widget) { Color.clear }
    }
}

// MARK: - the size classes of an 11 inch iPad (small 155x155, medium 329x155, large 329x345, extra large 690x345 pt)

enum WSize {
    static func isSmall(_ f: WidgetFamily) -> Bool { f == .systemSmall }
    static func isWide(_ f: WidgetFamily) -> Bool { f == .systemMedium || f == .systemExtraLarge }
}

// MARK: - generic provider

struct PUEntry<I: WidgetConfigurationIntent>: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot
    let config: I
}

struct PUProvider<I: WidgetConfigurationIntent>: AppIntentTimelineProvider {
    typealias Entry = PUEntry<I>
    typealias Intent = I
    var refreshMinutes: Double = 15

    func placeholder(in context: Context) -> PUEntry<I> {
        PUEntry(date: Date(), snap: WidgetSnapshot(), config: I())
    }

    func snapshot(for configuration: I, in context: Context) async -> PUEntry<I> {
        PUEntry(date: Date(), snap: WidgetBridge.load(), config: configuration)
    }

    func timeline(for configuration: I, in context: Context) async -> Timeline<PUEntry<I>> {
        let e = PUEntry(date: Date(), snap: WidgetBridge.load(), config: configuration)
        return Timeline(entries: [e], policy: .after(Date().addingTimeInterval(refreshMinutes * 60)))
    }
}
