import SwiftUI
import WidgetKit
import AppIntents

struct BatteryWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Battery"
    static var description = IntentDescription("A liquid battery gauge that fills to your charge level.")
    @Parameter(title: "Theme", default: WTheme.dark) var theme: WTheme
    @Parameter(title: "Opacity", default: WOpacity.p100) var opacity: WOpacity
    @Parameter(title: "Corners", default: WCorners.round) var corners: WCorners
}

private func levelColor(_ pct: Int) -> (Color, Color) {
    switch pct {
    case ..<16: return (wc(0xFF6B6B), wc(0xD93636))
    case ..<31: return (wc(0xFFA04D), wc(0xE0701A))
    case ..<51: return (wc(0xFFD84D), wc(0xE0B000))
    case ..<76: return (wc(0xA6E34D), wc(0x6FBF1F))
    default: return (wc(0x4ADE9A), wc(0x16A874))
    }
}

/// Liquid that fills from the bottom up to the level, with a wavy surface.
private struct LiquidFill: View {
    let level: Double
    let top: Color
    let bottom: Color
    var body: some View {
        Canvas { ctx, size in
            let y = size.height * (1 - CGFloat(min(max(level, 0), 100)) / 100)
            func wave(_ phase: CGFloat, _ amp: CGFloat) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height))
                p.addLine(to: CGPoint(x: 0, y: y))
                var x: CGFloat = 0
                while x <= size.width {
                    let yy = y + sin(x / size.width * .pi * 2.2 + phase) * amp
                    p.addLine(to: CGPoint(x: x, y: yy))
                    x += 4
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                return p
            }
            let a = level >= 99.5 ? 0 : size.height * 0.022
            ctx.fill(wave(1.6, a), with: .color(top.opacity(0.45)))
            ctx.fill(wave(0, a), with: .linearGradient(Gradient(colors: [top, bottom]),
                                                       startPoint: CGPoint(x: 0, y: y), endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}

struct BatteryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let e: PUEntry<BatteryWidgetIntent>

    private var st: WStyle { WStyle(theme: e.config.theme, opacity: e.config.opacity, accent: .green, corners: e.config.corners) }

    private func left(_ sec: Double) -> String {
        let m = Int(sec / 60)
        return m >= 60 ? "\(m / 60)h \(String(format: "%02d", m % 60))m" : "\(m)m"
    }

    var body: some View {
        let s = e.snap
        let pct = max(0, s.level)
        let (top, bottom) = levelColor(pct)
        let state = s.level < 0 ? "Open the app once" : (s.charging ? "Charging" : (s.full ? "Full" : "On battery"))
        let sub: String = {
            if s.level < 0 { return "" }
            if s.lowPower { return "Low Power Mode" }
            if s.timeLeftSec > 60 { return s.charging ? "\(left(s.timeLeftSec)) to full" : "\(left(s.timeLeftSec)) left" }
            return ""
        }()
        let big: CGFloat = family == .systemSmall ? 52 : (family == .systemMedium ? 58 : 84)
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: s.charging ? "bolt.fill" : "battery.100").font(.system(size: 13, weight: .bold))
                    Text(state).font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.92))
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(s.level < 0 ? "--" : "\(pct)").font(.system(size: big, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("%").font(.system(size: big * 0.45, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.white)
                if !sub.isEmpty {
                    Text(sub).font(.system(size: family == .systemSmall ? 12 : 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                }
            }
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            .padding(family == .systemSmall ? 14 : 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(WidgetBridge.url("battery"))
        .containerBackground(for: .widget) {
            ZStack {
                WBackground(st: st)
                LiquidFill(level: Double(pct), top: top, bottom: bottom)
            }
        }
    }
}

struct BatteryWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PUBattery", intent: BatteryWidgetIntent.self, provider: PUProvider<BatteryWidgetIntent>(refreshMinutes: 10)) { e in
            BatteryWidgetView(e: e)
        }
        .configurationDisplayName("Battery")
        .description("A liquid gauge that fills to your charge level. Tap to open the Battery page.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
