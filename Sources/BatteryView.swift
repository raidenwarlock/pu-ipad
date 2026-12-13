import SwiftUI

struct BatteryView: View {
    @EnvironmentObject var battery: BatteryStore
    @State private var guardOn = BatteryGuard.shared.isOn
    @State private var replay = 0
    @State private var settingsNote = false

    private static let notReported = "Not reported"

    private var charging: Bool { battery.state == .charging }

    var body: some View {
        ZStack {
            PU.bg.ignoresSafeArea()
            GeometryReader { geo in
                let wide = geo.size.width >= 900
                ScrollView {
                    if wide {
                        // iPad landscape: the big gauge on the left, the details on the right
                        HStack(alignment: .top, spacing: 28) {
                            VStack(spacing: 0) {
                                gauge(maxW: 460).staggerIn(0, trigger: replay)
                                saverButton.staggerIn(1, trigger: replay)
                                tiles.staggerIn(2, trigger: replay)
                            }
                            .frame(width: min(geo.size.width * 0.42, 500))
                            VStack(spacing: 0) {
                                activity.staggerIn(3, trigger: replay)
                                healthRows.staggerIn(4, trigger: replay)
                                cards.staggerIn(5, trigger: replay)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 28)
                        .frame(maxWidth: 1200)
                        .frame(maxWidth: .infinity)
                    } else {
                        VStack(spacing: 0) {
                            gauge(maxW: 440).staggerIn(0, trigger: replay)
                            saverButton.staggerIn(1, trigger: replay)
                            tiles.staggerIn(2, trigger: replay)
                            activity.staggerIn(3, trigger: replay)
                            healthRows.staggerIn(4, trigger: replay)
                            cards.staggerIn(5, trigger: replay)
                        }
                        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
                        .frame(maxWidth: 720)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .navigationTitle("Battery")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { replay += 1; guardOn = BatteryGuard.shared.isOn }
        .alert("Low Power Mode", isPresented: $settingsNote) {
            Button("Open Settings") {
                if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("iPadOS only lets you switch Low Power Mode in Settings \u{203A} Battery (or Control Center).")
        }
    }

    // MARK: gauge + button

    private var gaugeSub: String {
        if charging { return "Charging \u{2022} Power adapter" }
        return battery.plugged ? "Full \u{2022} Power adapter" : "Discharging \u{2022} Battery"
    }

    private var healthRows: some View {
        VStack(spacing: 12) {
            row(tile("Health", Self.notReported), tile("State of health", Self.notReported))
            row(tile("Charge cycles", Self.notReported), tile("Est. full capacity", Self.notReported))
        }
    }

    private var cards: some View {
        VStack(spacing: 12) {
            patternCard
            daysCard
            guardCard
            limitsNote
        }
        .padding(.top, 12)
    }

    private func gauge(maxW: CGFloat) -> some View {
        LiquidGauge(value: Double(max(battery.level, 0)), charging: charging, subtitle: gaugeSub)
            .frame(maxWidth: maxW)
            .aspectRatio(288.0 / 350.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
            .padding(.bottom, 16)
    }

    private var saverButton: some View {
        Button { settingsNote = true } label: {
            Text("\u{1F50B} Low Power Mode: \(battery.lowPower ? "ON" : "OFF")")
                .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(LinearGradient(colors: [Color(hex: 0x1E5BFF), Color(hex: 0x00A3FF)], startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .padding(.bottom, 10)
    }

    // MARK: tiles

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 12)).foregroundStyle(PU.sub)
            Text(value).font(.system(size: 17, weight: .bold)).foregroundStyle(PU.text)
                .lineLimit(2).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PU.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(PU.stroke, lineWidth: 1))
    }

    private func row<A: View, B: View>(_ a: A, _ b: B) -> some View {
        HStack(spacing: 12) { a; b }
    }

    private var usageText: String {
        if charging, let p = battery.pattern, p.ratePerHour > 0 { return String(format: "+%.0f%% per hour", p.ratePerHour) }
        if charging { return "Charging" }
        if battery.drainPerHour > 0 { return String(format: "\u{2212}%.1f%% per hour", battery.drainPerHour) }
        return "Measuring\u{2026}"
    }

    private var tiles: some View {
        VStack(spacing: 12) {
            row(tile("Status", battery.statusText), tile("Power source", battery.plugged ? "Power adapter" : "Battery"))
            row(tile("Current / power", usageText), tile("Battery saver", battery.lowPower ? "ON" : "OFF"))
            row(tile("Temperature", battery.thermalText), tile("Voltage", Self.notReported))
        }
        .padding(.bottom, 12)
    }

    // MARK: battery activity chart

    private var activity: some View {
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let pts = Array(battery.samples.filter { $0.t >= cutoff }.suffix(100))
        return VStack(alignment: .leading, spacing: 0) {
            Text("Battery Activity").font(.system(size: 14)).foregroundStyle(PU.sub)
                .padding(.top, 12).padding(.bottom, 4)
            ActivityChart(points: pts)
                .frame(height: 140)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: charging pattern

    private static let dayTimeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM, h:mm a"
        return f
    }()
    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f
    }()
    private static let dayNameFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        return f
    }()

    private func kv(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.system(size: 13)).foregroundStyle(PU.sub)
            Spacer(minLength: 12)
            Text(v).font(.system(size: 14, weight: .bold)).foregroundStyle(PU.text).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 5)
    }

    private var divider: some View {
        Rectangle().fill(PU.stroke).frame(height: 1).padding(.vertical, 8)
    }

    private var patternCard: some View {
        PUCard {
            Text("Charging pattern").font(.system(size: 16, weight: .bold)).foregroundStyle(PU.text)
            if let since = battery.trackedSince {
                Text("Tracked since \(Self.dayTimeFmt.string(from: since))")
                    .font(.system(size: 12)).foregroundStyle(PU.sub).padding(.top, 4).padding(.bottom, 6)
            }
            if let p = battery.pattern {
                kv("Charges recorded", "\(p.count)")
                kv("You usually plug in around", Fmt.hour(p.usualHour))
                kv("Plug in at / unplug at", "\(p.avgStart)% \u{2192} \(p.avgEnd)%")
                kv("Reached 100%", "\(p.reached100Pct)% of charges")
                if p.avgHeldHigh > 0 { kv("Time held at 95%+ per charge", Fmt.dur(p.avgHeldHigh)) }
                kv("Overnight charges", "\(p.overnight)")
                if p.ratePerHour > 0 { kv("Charge speed (below 80%)", String(format: "%.0f%% per hour", p.ratePerHour)) }
                Text(tip(p)).font(.system(size: 12)).foregroundStyle(PU.cyan).padding(.top, 8)
                let recent = Array(battery.sessions.suffix(5).reversed())
                if !recent.isEmpty {
                    divider
                    Text("Recent charges").font(.system(size: 13, weight: .bold)).foregroundStyle(PU.sub)
                    ForEach(0..<recent.count, id: \.self) { i in
                        recentRow(recent[i])
                    }
                }
            } else {
                Text("No finished charge recorded yet. Plug the iPad in and unplug it later; your pattern shows up here.")
                    .font(.system(size: 13)).foregroundStyle(PU.sub)
            }
        }
    }

    private func recentRow(_ s: ChargeSession) -> some View {
        let l1 = s.ongoing ? "Charging now \u{00B7} since \(Self.dayTimeFmt.string(from: s.start))"
            : "\(Self.dayTimeFmt.string(from: s.start)) \u{2192} \(Self.timeFmt.string(from: s.end))"
        return VStack(alignment: .leading, spacing: 0) {
            Text(l1).font(.system(size: 13)).foregroundStyle(PU.text).padding(.top, 8)
            Text("\(s.startLevel)% \u{2192} \(s.endLevel)% \u{00B7} \(Fmt.dur(s.duration))")
                .font(.system(size: 12)).foregroundStyle(PU.sub)
        }
    }

    private func tip(_ p: ChargePattern) -> String {
        if p.avgHeldHigh > 3600 {
            return "Your iPad often sits at 95%+ on the charger for a long time. That ages the battery faster; Optimized Battery Charging in Settings \u{203A} Battery \u{203A} Battery Health, or the charge limit alert below, can help."
        }
        if p.avgEnd >= 98 && p.avgStart > 50 { return "You usually top up from a high level to full. Shorter top-ups to ~80% are gentler on the battery." }
        if p.avgStart < 15 { return "You often start charging below 15%. Plugging in a bit earlier is easier on the battery." }
        return "Your charging habits look healthy."
    }

    // MARK: past 7 days

    private func dayName(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return Self.dayNameFmt.string(from: d)
    }

    private func dayBlock(_ d: DayStat, _ sessions: [ChargeSession]) -> some View {
        let empty = d.drained == 0 && d.charged == 0 && d.onBattery == 0 && d.plugged == 0
        let n = sessions.filter { Calendar.current.isDate($0.start, inSameDayAs: d.dayStart) }.count
        return VStack(alignment: .leading, spacing: 0) {
            divider
            Text(dayName(d.dayStart)).font(.system(size: 14, weight: .bold)).foregroundStyle(PU.text)
            if empty {
                Text("No data recorded").font(.system(size: 12)).foregroundStyle(PU.sub)
            } else {
                Text("Used \(d.drained)%  \u{00B7}  Charged +\(d.charged)%  \u{00B7}  \(n) charge\(n == 1 ? "" : "s")")
                    .font(.system(size: 13)).foregroundStyle(PU.sub)
                if d.plugged > 0 {
                    Text("On charger \(Fmt.dur(d.plugged))").font(.system(size: 12)).foregroundStyle(PU.sub)
                }
            }
        }
    }

    private var daysCard: some View {
        let days = battery.days
        let sessions = battery.sessions
        return PUCard {
            Text("Past 7 days").font(.system(size: 16, weight: .bold)).foregroundStyle(PU.text)
            Text("Battery used and charged each day").font(.system(size: 12)).foregroundStyle(PU.sub)
                .padding(.top, 4).padding(.bottom, 6)
            DayBars(days: days).frame(height: 150)
            ForEach(Array(days.reversed()), id: \.id) { d in
                dayBlock(d, sessions)
            }
            if battery.drainPerHour > 0 {
                divider
                kv("Average drain on battery", String(format: "%.1f%% per hour", battery.drainPerHour))
                kv("Full battery lasts about", Fmt.dur(100 / battery.drainPerHour * 3600))
            }
        }
    }

    // MARK: charge limit alert

    private var guardCard: some View {
        PUCard {
            Toggle(isOn: Binding(
                get: { guardOn },
                set: { on in BatteryGuard.shared.setOn(on) { result in guardOn = result } }
            )) {
                Text("Charge limit alert at \(BatteryGuard.limit)%").font(.system(size: 16)).foregroundStyle(PU.text)
            }
            Text("iPadOS doesn't let apps stop charging, so this alerts you to unplug at \(BatteryGuard.limit)%. The alert comes while Probably Useless is open or playing music.")
                .font(.system(size: 12)).foregroundStyle(PU.sub).padding(.top, 8)
        }
    }

    private var limitsNote: some View {
        Text("Apple doesn't let apps read battery current, voltage, temperature, cycle count or health. For cycle count and maximum capacity see Settings \u{203A} Battery \u{203A} Battery Health. History is recorded only while this app is open.")
            .font(.system(size: 12)).foregroundStyle(PU.sub)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - last 24 hours, like Android's ChartView

struct ActivityChart: View {
    let points: [BatterySample]

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let padL: CGFloat = 32, padR: CGFloat = 16, padT: CGFloat = 12, padB: CGFloat = 24
            let cw = w - padL - padR, ch = h - padT - padB
            let sub = PU.sub
            if points.isEmpty {
                ctx.draw(ctx.resolve(Text("No data yet").font(.system(size: 13)).foregroundColor(sub)),
                         at: CGPoint(x: w / 2, y: h / 2), anchor: .center)
                return
            }
            for i in 0...4 {
                let y = padT + ch * CGFloat(i) / 4
                var g = Path()
                g.move(to: CGPoint(x: padL, y: y))
                g.addLine(to: CGPoint(x: w - padR, y: y))
                ctx.stroke(g, with: .color(PU.stroke), lineWidth: 1)
                ctx.draw(ctx.resolve(Text("\(100 - i * 25)%").font(.system(size: 10)).foregroundColor(sub)),
                         at: CGPoint(x: padL - 4, y: y), anchor: .trailing)
            }
            let now = Date()
            let span: TimeInterval = 24 * 3600
            let minT = now.addingTimeInterval(-span)
            func xy(_ s: BatterySample) -> CGPoint {
                CGPoint(x: padL + cw * CGFloat(s.t.timeIntervalSince(minT) / span),
                        y: padT + ch * (1 - CGFloat(s.level) / 100))
            }
            var line = Path()
            var area = Path()
            var first = true
            var lastX = padL
            for s in points {
                let p = xy(s)
                if first {
                    line.move(to: p)
                    area.move(to: CGPoint(x: p.x, y: h - padB))
                    area.addLine(to: p)
                    first = false
                } else {
                    line.addLine(to: p)
                    area.addLine(to: p)
                }
                lastX = p.x
            }
            if !first {
                area.addLine(to: CGPoint(x: lastX, y: h - padB))
                area.closeSubpath()
                ctx.fill(area, with: .linearGradient(
                    Gradient(colors: [Color(red: 47.0 / 255, green: 128.0 / 255, blue: 1).opacity(80.0 / 255),
                                      Color(red: 0, green: 212.0 / 255, blue: 1).opacity(20.0 / 255)]),
                    startPoint: CGPoint(x: 0, y: padT), endPoint: CGPoint(x: 0, y: h - padB)))
                ctx.stroke(line, with: .linearGradient(Gradient(colors: [PU.blue, PU.cyan]),
                                                       startPoint: CGPoint(x: 0, y: padT), endPoint: CGPoint(x: 0, y: h - padB)),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                for s in points {
                    let p = xy(s)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(PU.cyan))
                }
            }
            let cal = Calendar.current
            for i in 0...6 {
                let t = minT.addingTimeInterval(span * Double(i) / 6)
                let label = String(format: "%02d:00", cal.component(.hour, from: t))
                ctx.draw(ctx.resolve(Text(label).font(.system(size: 9)).foregroundColor(sub)),
                         at: CGPoint(x: padL + cw * CGFloat(i) / 6, y: h - 6), anchor: .bottom)
            }
        }
    }
}

// MARK: - two bars per day: used (blue) and charged (green)

struct DayBars: View {
    let days: [DayStat]

    private static let wd: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f
    }()

    var body: some View {
        Canvas { ctx, size in
            if days.isEmpty { return }
            let w = size.width, h = size.height
            let top: CGFloat = 14
            let bottom = h - 20
            let maxV = CGFloat(max(40, days.map { max($0.drained, $0.charged) }.max() ?? 40))
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: bottom))
            axis.addLine(to: CGPoint(x: w, y: bottom))
            ctx.stroke(axis, with: .color(PU.stroke), lineWidth: 1)
            let slot = w / CGFloat(days.count)
            let bw = slot * 0.24
            for (i, d) in days.enumerated() {
                let cx = slot * CGFloat(i) + slot / 2
                let uh = (bottom - top) * CGFloat(d.drained) / maxV
                let chh = (bottom - top) * CGFloat(d.charged) / maxV
                ctx.fill(Path(roundedRect: CGRect(x: cx - bw - 1, y: bottom - uh, width: bw, height: uh), cornerRadius: 3), with: .color(PU.blue))
                ctx.fill(Path(roundedRect: CGRect(x: cx + 1, y: bottom - chh, width: bw, height: chh), cornerRadius: 3), with: .color(Color(hex: 0x3DDC97)))
                if d.drained > 0 {
                    ctx.draw(ctx.resolve(Text("\(d.drained)").font(.system(size: 10)).foregroundColor(PU.sub)),
                             at: CGPoint(x: cx - bw / 2 - 1, y: bottom - uh - 3), anchor: .bottom)
                }
                ctx.draw(ctx.resolve(Text(String(Self.wd.string(from: d.dayStart).prefix(3))).font(.system(size: 10)).foregroundColor(PU.sub)),
                         at: CGPoint(x: cx, y: h - 5), anchor: .bottom)
            }
        }
    }
}
