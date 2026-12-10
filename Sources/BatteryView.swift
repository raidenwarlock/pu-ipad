import SwiftUI
import Charts

struct BatteryView: View {
    @EnvironmentObject var battery: BatteryStore
    @State private var range = Span.day

    enum Span: String, CaseIterable, Identifiable {
        case sixHours = "6 h", day = "24 h", week = "7 days"
        var id: String { rawValue }
        var seconds: TimeInterval {
            switch self {
            case .sixHours: return 6 * 3600
            case .day: return 24 * 3600
            case .week: return 7 * 24 * 3600
            }
        }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 16, alignment: .top)], spacing: 16) {
                gaugeCard
                detailsCard
                chartCard
                patternCard
                daysCard
                limitsCard
            }
            .padding(20)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Battery")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: cards

    private var gaugeCard: some View {
        CardBox {
            VStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Theme.stroke, lineWidth: 22)
                    Circle()
                        .trim(from: 0, to: CGFloat(max(battery.level, 0)) / 100)
                        .stroke(Theme.batteryColor(battery.level),
                                style: StrokeStyle(lineWidth: 22, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.6), value: battery.level)
                    VStack(spacing: 4) {
                        Text(battery.level >= 0 ? "\(battery.level)%" : "--")
                            .font(.system(size: 64, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.text)
                        HStack(spacing: 6) {
                            if battery.plugged { Image(systemName: "bolt.fill").foregroundStyle(Theme.emerald) }
                            Text(battery.statusText).foregroundStyle(Theme.sub)
                        }
                    }
                }
                .frame(width: 240, height: 240)
                .padding(.vertical, 10)
                if battery.level < 0 {
                    Text("Battery level isn't available (this happens in the simulator).")
                        .font(.footnote).foregroundStyle(Theme.sub)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var detailsCard: some View {
        CardBox("Status") {
            KVRow("State", battery.statusText)
            KVRow("Low Power Mode", battery.lowPower ? "On" : "Off")
            KVRow("Thermal state", battery.thermalText)
            if let left = battery.timeLeft {
                KVRow("Time left (estimate)", Fmt.dur(left))
            }
            if battery.drainPerHour > 0 {
                KVRow("Drain", String(format: "%.1f%% per hour", battery.drainPerHour))
            }
            if let since = battery.trackedSince {
                KVRow("Tracked since", since.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    private var chartCard: some View {
        let cutoff = Date().addingTimeInterval(-range.seconds)
        let data = battery.samples.filter { $0.t >= cutoff }
        return CardBox("Battery level") {
            Picker("Span", selection: $range) {
                ForEach(Span.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if data.count < 2 {
                Text("Keep the app open for a while and the graph fills in.")
                    .font(.footnote).foregroundStyle(Theme.sub)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                Chart(data, id: \.t) { s in
                    AreaMark(x: .value("Time", s.t), y: .value("Level", s.level))
                        .foregroundStyle(LinearGradient(colors: [Theme.emerald.opacity(0.35), .clear],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Time", s.t), y: .value("Level", s.level))
                        .foregroundStyle(Theme.emerald)
                }
                .chartYScale(domain: 0...100)
                .frame(height: 200)
            }
        }
    }

    private var patternCard: some View {
        CardBox("Charging pattern") {
            if let p = battery.pattern {
                KVRow("Charges recorded", "\(p.count)")
                KVRow("You usually plug in around", Fmt.hour(p.usualHour))
                KVRow("Plug in at / unplug at", "\(p.avgStart)% → \(p.avgEnd)%")
                KVRow("Reached 100%", "\(p.reached100Pct)% of charges")
                if p.avgHeldHigh > 0 { KVRow("Held at 95%+ per charge", Fmt.dur(p.avgHeldHigh)) }
                KVRow("Overnight charges", "\(p.overnight)")
                if p.ratePerHour > 0 { KVRow("Charge speed (below 80%)", String(format: "%.0f%% per hour", p.ratePerHour)) }
                if p.avgHeldHigh > 3600 {
                    Text("Your iPad often sits at 95%+ on the charger for a long time. Optimized Battery Charging in Settings › Battery › Battery Health can reduce that.")
                        .font(.footnote).foregroundStyle(Theme.sub)
                }
            } else {
                Text("No finished charge recorded yet. Plug the iPad in, unplug it later, and your pattern shows up here.")
                    .font(.footnote).foregroundStyle(Theme.sub)
            }
        }
    }

    private var daysCard: some View {
        let days = battery.days
        return CardBox("Last 7 days") {
            Chart {
                ForEach(days) { d in
                    BarMark(x: .value("Day", d.dayStart, unit: .day), y: .value("%", d.drained))
                        .foregroundStyle(by: .value("Type", "Used"))
                    BarMark(x: .value("Day", d.dayStart, unit: .day), y: .value("%", d.charged))
                        .foregroundStyle(by: .value("Type", "Charged"))
                }
            }
            .chartForegroundStyleScale(["Used": Color(hex: 0xFB923C), "Charged": Theme.emerald])
            .frame(height: 180)
            ForEach(days.reversed().filter { $0.onBattery > 0 || $0.plugged > 0 }.prefix(4)) { d in
                KVRow(d.dayStart.formatted(.dateTime.weekday(.abbreviated).day()),
                      "used \(d.drained)% • on battery \(Fmt.dur(d.onBattery))")
            }
        }
    }

    private var limitsCard: some View {
        CardBox("What iPadOS doesn't share") {
            Text("Apple doesn't let apps read battery current, voltage, temperature, cycle count or health percentage, so those Android gauges can't exist here. For cycle count and maximum capacity, see Settings › Battery › Battery Health. This app records history only while it is open.")
                .font(.footnote).foregroundStyle(Theme.sub)
        }
    }
}
