import SwiftUI
import WidgetKit
import UIKit
import Darwin

/// What the widget reads itself when it is drawn.
struct LiveInfo {
    var level = -1
    var charging = false
    var full = false
    var lowPower = false
    var thermal = "Normal"
    var ramFreeMB = 0
    var ramTotalMB = 0
    var storageFreeGB = 0.0
    var storageTotalGB = 0.0
    var awake = ""

    static func read() -> LiveInfo {
        var i = LiveInfo()
        UIDevice.current.isBatteryMonitoringEnabled = true
        let l = UIDevice.current.batteryLevel
        i.level = l < 0 ? -1 : Int((l * 100).rounded())
        let s = UIDevice.current.batteryState
        i.charging = s == .charging
        i.full = s == .full
        i.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: i.thermal = "Normal"
        case .fair: i.thermal = "Warm"
        case .serious: i.thermal = "Hot"
        case .critical: i.thermal = "Very hot"
        @unknown default: i.thermal = "Normal"
        }
        // memory
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        var stats = vm_statistics64_data_t()
        let r = withUnsafeMutablePointer(to: &stats) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
        }
        let page = Double(getpagesize())
        if r == KERN_SUCCESS {
            i.ramFreeMB = Int((Double(stats.free_count) + Double(stats.inactive_count)) * page / 1_048_576)
        }
        i.ramTotalMB = Int(ProcessInfo.processInfo.physicalMemory / 1_048_576)
        // storage
        if let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            if let f = v.volumeAvailableCapacityForImportantUsage { i.storageFreeGB = Double(f) / 1_000_000_000 }
            if let t = v.volumeTotalCapacity { i.storageTotalGB = Double(t) / 1_000_000_000 }
        }
        let up = Int(ProcessInfo.processInfo.systemUptime)
        let d = up / 86400, h = (up % 86400) / 3600, m = (up % 3600) / 60
        i.awake = d > 0 ? "\(d)d \(h)h" : (h > 0 ? "\(h)h \(m)m" : "\(m)m")
        return i
    }
}

struct InfoEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot
    let live: LiveInfo
    let config: InfoWidgetIntent
}

struct InfoProvider: AppIntentTimelineProvider {
    typealias Entry = InfoEntry
    typealias Intent = InfoWidgetIntent

    func placeholder(in context: Context) -> InfoEntry {
        var l = LiveInfo()
        l.level = 76; l.ramFreeMB = 2100; l.ramTotalMB = 8192; l.storageFreeGB = 120; l.storageTotalGB = 256; l.awake = "2d 4h"
        return InfoEntry(date: Date(), snap: WidgetSnapshot(), live: l, config: InfoWidgetIntent())
    }
    func snapshot(for configuration: InfoWidgetIntent, in context: Context) async -> InfoEntry {
        await WidgetBridge.refresh()
        return InfoEntry(date: Date(), snap: WidgetBridge.load(), live: LiveInfo.read(), config: configuration)
    }
    func timeline(for configuration: InfoWidgetIntent, in context: Context) async -> Timeline<InfoEntry> {
        let e = InfoEntry(date: Date(), snap: WidgetBridge.load(), live: LiveInfo.read(), config: configuration)
        return Timeline(entries: [e], policy: .after(Date().addingTimeInterval(10 * 60)))
    }
}

struct InfoWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let e: InfoEntry

    private var st: WStyle { WStyle(theme: e.config.theme, opacity: e.config.opacity) }

    private var level: Int { e.live.level >= 0 ? e.live.level : max(e.snap.level, 0) }
    private var charging: Bool { e.live.level >= 0 ? e.live.charging : e.snap.charging }

    private var levelColor: Color {
        if level <= 15 { return wc(0xFF5252) }
        if level <= 30 { return wc(0xFFB74D) }
        return wc(0x4DA3FF)
    }

    private var statusText: String {
        if e.live.full || (e.live.level < 0 && e.snap.full) { return "Full \u{2022} Power adapter" }
        return charging ? "Charging \u{2022} Power adapter" : "Discharging \u{2022} Battery"
    }

    private func hm(_ sec: Double) -> String {
        let m = Int(sec / 60)
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    private var usageLine: String {
        if charging || e.snap.drainPerHour <= 0 { return charging ? "Charging" : "Open the app to learn your usage" }
        var s = String(format: "Using ~%.1f%% per hour", e.snap.drainPerHour)
        if e.snap.timeLeftSec > 0 { s += " \u{2022} ~" + hm(e.snap.timeLeftSec) + " left" }
        return s
    }

    private var lines: [String] {
        [
            "Thermal: \(e.live.thermal)",
            usageLine,
            "Awake since restart: \(e.live.awake)",
            "Low Power Mode: \(e.live.lowPower ? "ON" : "OFF")"
        ]
    }

    private var extra: [String] {
        var out: [String] = []
        out.append("Internet: " + (e.snap.netLine.isEmpty ? "open the app to check" : e.snap.netLine))
        out.append("RAM: \(e.live.ramFreeMB) / \(e.live.ramTotalMB) MB free")
        if e.live.storageTotalGB > 0 {
            out.append(String(format: "Storage: %.0f GB free of %.0f GB", e.live.storageFreeGB, e.live.storageTotalGB))
        }
        return out
    }

    private func clock(_ size: CGFloat, dateSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Date(), style: .time)
                .font(.system(size: size, weight: .light))
                .foregroundStyle(st.main)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(Date(), format: .dateTime.weekday(.wide).day().month(.wide))
                .font(.system(size: dateSize))
                .foregroundStyle(st.sub)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private func levelRow(_ big: CGFloat, _ small: CGFloat, bar: CGFloat) -> some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(level)%").font(.system(size: big, weight: .bold)).foregroundStyle(levelColor)
                Spacer(minLength: 6)
                Text(statusText).font(.system(size: small)).foregroundStyle(st.main).lineLimit(1).minimumScaleFactor(0.6)
            }
            ProgressView(value: Double(level), total: 100)
                .progressViewStyle(.linear)
                .tint(levelColor)
                .scaleEffect(x: 1, y: bar, anchor: .center)
        }
    }

    private func textLines(_ list: [String], _ size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: size * 0.28) {
            ForEach(0..<list.count, id: \.self) { i in
                Text(list[i]).font(.system(size: size)).foregroundStyle(st.main).lineLimit(1).minimumScaleFactor(0.6)
            }
        }
    }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                VStack(alignment: .leading, spacing: 0) {
                    clock(38, dateSize: 12)
                    Spacer(minLength: 4)
                    levelRow(26, 10, bar: 1.4)
                    Text(statusText).font(.system(size: 10)).foregroundStyle(st.sub).lineLimit(1)
                }
                .padding(14)
            case .systemMedium:
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 0) {
                        clock(40, dateSize: 13)
                        Spacer(minLength: 4)
                        levelRow(28, 11, bar: 1.4)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        textLines(lines, 11.5)
                        Spacer(minLength: 4)
                        textLines(Array(extra.prefix(2)), 11.5)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            case .systemExtraLarge:
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 0) {
                        clock(76, dateSize: 22)
                        Spacer(minLength: 8)
                        levelRow(54, 18, bar: 2.2)
                    }
                    .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 0) {
                        textLines(lines, 17)
                        Spacer(minLength: 8)
                        textLines(extra, 17)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(26)
            default:
                // large: 329 x 345, the tall layout of the Android widget
                VStack(alignment: .leading, spacing: 0) {
                    clock(52, dateSize: 16)
                    Spacer(minLength: 6)
                    levelRow(34, 13, bar: 1.8)
                    Spacer().frame(height: 8)
                    textLines(lines, 13)
                    Spacer(minLength: 6)
                    textLines(extra, 13)
                }
                .padding(18)
            }
        }
        .puWidget(st, url: WidgetBridge.url("battery"))
    }
}

struct InfoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PUInfo", intent: InfoWidgetIntent.self, provider: InfoProvider()) { e in
            InfoWidgetView(e: e)
        }
        .configurationDisplayName("Information")
        .description("Clock, battery, memory, storage and connection.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}
