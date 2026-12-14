import SwiftUI
import Network

// MARK: - page model (1 s tick)

final class NetModel: ObservableObject {
    @Published var dlText = "0"
    @Published var dlFrac = 0.0
    @Published var upText = "0"
    @Published var upFrac = 0.0
    @Published var sigText = "--"
    @Published var sigUnit = ""
    @Published var sigFrac = 0.0
    @Published var spark: [Double] = []
    @Published var peakText: String? = nil
    @Published var sessionText: String? = nil
    @Published var sessionMobileText: String? = nil
    @Published var connection: [(String, String?)] = []
    @Published var showWifi = false
    @Published var wifiRows: [(String, String?)] = []
    @Published var showMobile = false
    @Published var mobileRows: [(String, String?)] = []
    @Published var usage: [(String, String)] = []

    private var last: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var lastT: TimeInterval = 0
    private var peak = 0.0
    private var lastInfo: TimeInterval = 0
    private let tracker = UsageTracker()

    func tick(_ net: NetworkStore) {
        let now = ProcessInfo.processInfo.systemUptime
        let cur = NetCounters.read()
        if !last.isEmpty && lastT > 0 && now - lastT > 0.2 && now - lastT < 3 {
            let dt = now - lastT
            var rx = 0.0, tx = 0.0
            for (name, v) in cur {
                if let p = last[name] {
                    rx += Double(v.rx &- p.rx)
                    tx += Double(v.tx &- p.tx)
                }
            }
            let down = rx / dt
            let up = tx / dt
            let dM = down * 8 / 1_000_000
            let uM = up * 8 / 1_000_000
            dlText = NetFmt.speedText(dM); dlFrac = NetFmt.speedFraction(dM)
            upText = NetFmt.speedText(uM); upFrac = NetFmt.speedFraction(uM)
            spark.append(down / 1024)
            if spark.count > 60 { spark.removeFirst() }
            peak = max(peak, down)
        }
        last = cur
        lastT = now
        if now - lastInfo >= 3 {
            lastInfo = now
            refresh(net, cur)
        }
    }

    private func refresh(_ net: NetworkStore, _ cur: [String: (rx: UInt32, tx: UInt32)]) {
        peakText = NetFmt.rate(peak)
        var allRx = 0.0, allTx = 0.0, mRx = 0.0, mTx = 0.0
        for (name, v) in cur {
            allRx += Double(v.rx); allTx += Double(v.tx)
            if name.hasPrefix("pdp_ip") { mRx += Double(v.rx); mTx += Double(v.tx) }
        }
        sessionText = "↓ \(NetFmt.bytes(allRx))  ↑ \(NetFmt.bytes(allTx))"
        sessionMobileText = cur.keys.contains(where: { $0.hasPrefix("pdp_ip") }) ? "↓ \(NetFmt.bytes(mRx))  ↑ \(NetFmt.bytes(mTx))" : nil

        let online = net.status == .satisfied
        var addr: (v4: [String], v6: [String]) = ([], [])
        var mtu: Int? = nil
        if let n = net.interfaceName {
            addr = NetCounters.addresses(of: n)
            mtu = NetCounters.mtu(of: n)
        }
        var status = "Offline"
        if net.status == .satisfied { status = "Connected" } else if net.status == .requiresConnection { status = "Connected, no internet" }
        connection = [
            ("Status", status),
            ("Network", online ? net.kind : "None"),
            ("Internet access", online ? "Working" : "No"),
            ("Metered", online ? (net.expensive ? "Yes" : "No") : nil),
            ("VPN", online ? (NetCounters.vpnActive() ? "On" : "Off") : nil),
            ("IPv4 address", addr.v4.isEmpty ? nil : addr.v4.joined(separator: "\n")),
            ("IPv6 address", addr.v6.isEmpty ? nil : addr.v6.prefix(2).joined(separator: "\n")),
            ("Gateway", net.gateways.first),
            ("Interface", net.interfaceName),
            ("MTU", mtu.map { String($0) }),
            ("Low Data Mode", online ? (net.constrained ? "On" : "Off") : nil)
        ]

        showWifi = net.isWifi
        if net.isWifi {
            wifiRows = [
                ("Network name", "Not shared by iPadOS"),
                ("Interface", net.interfaceName),
                ("IPv4 address", addr.v4.first),
                ("Router", net.gateways.first)
            ]
        }
        let radio = NetCounters.radioName()
        showMobile = radio != nil || net.isCellular
        if showMobile {
            mobileRows = [
                ("Network type", radio),
                ("Mobile data", net.isCellular ? "In use" : "Available")
            ]
        }
        if net.isCellular || online { sigText = "--"; sigUnit = ""; sigFrac = 0 }
        if !online { sigText = "0"; sigUnit = "%"; sigFrac = 0 }

        tracker.update()
        usage = tracker.lines()
    }
}

// MARK: - gauge

struct TickGauge: View, Animatable {
    var fraction: Double
    let label: String
    let value: String
    let unit: String

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    private static let dim: (Double, Double, Double) = (0x5F, 0x57, 0xA6)
    private static let bright: (Double, Double, Double) = (0x9D, 0x8D, 0xF7)
    private static let off = Color(hex: 0x363636)
    private static let sub = Color(hex: 0x8E8E93)

    private func lerp(_ t: Double) -> Color {
        let k = min(t * 1.6, 1)
        let a = Self.dim, b = Self.bright
        return Color(red: (a.0 + (b.0 - a.0) * k) / 255, green: (a.1 + (b.1 - a.1) * k) / 255, blue: (a.2 + (b.2 - a.2) * k) / 255)
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let cx = w / 2, cy = w / 2
            let r = w / 2 * 0.92
            let fr = min(max(fraction, 0), 1)
            for i in 0..<91 {
                let t = Double(i) / 90
                let a = (135 + 270 * t) * Double.pi / 180
                let major = i % 15 == 0
                let mid = i % 5 == 0
                let len = r * (major ? 0.14 : (mid ? 0.10 : 0.07))
                let lw = r * (major ? 0.026 : 0.018)
                let col: Color = t <= fr + 0.0001 ? lerp(t) : Self.off
                let ca = cos(a), sa = sin(a)
                var p = Path()
                p.move(to: CGPoint(x: cx + ca * (r - len), y: cy + sa * (r - len)))
                p.addLine(to: CGPoint(x: cx + ca * r, y: cy + sa * r))
                ctx.stroke(p, with: .color(col), style: StrokeStyle(lineWidth: lw, lineCap: .round))
            }
            // needle
            let na = (135 + 270 * fr) * Double.pi / 180
            var np = Path()
            np.move(to: CGPoint(x: cx + cos(na) * r * 0.70, y: cy + sin(na) * r * 0.70))
            np.addLine(to: CGPoint(x: cx + cos(na) * r * 1.05, y: cy + sin(na) * r * 1.05))
            ctx.stroke(np, with: .color(Color(hex: 0xF2F2F2)), style: StrokeStyle(lineWidth: r * 0.024, lineCap: .round))

            // number + unit, centred as one group
            let vs = r * 0.34 * (value.count > 5 ? 5.0 / Double(value.count) : 1)
            let us = r * 0.15
            let rv = ctx.resolve(Text(value).font(.system(size: vs, weight: .bold)).foregroundColor(Color(hex: 0xF2F2F2)))
            let ru = ctx.resolve(Text(unit).font(.system(size: us, weight: .medium)).foregroundColor(Self.sub))
            let big = CGSize(width: 1000, height: 400)
            let vw = rv.measure(in: big).width
            let uw = unit.isEmpty ? 0 : ru.measure(in: big).width
            let gap = r * 0.03
            let x0 = cx - (vw + gap + uw) / 2
            let base = cy + r * 0.17
            ctx.draw(rv, at: CGPoint(x: x0, y: base - vs * 0.35), anchor: .leading)
            if !unit.isEmpty { ctx.draw(ru, at: CGPoint(x: x0 + vw + gap, y: base - us * 0.35), anchor: .leading) }
            let rl = ctx.resolve(Text(label).font(.system(size: r * 0.165, weight: .medium)).foregroundColor(Self.sub))
            ctx.draw(rl, at: CGPoint(x: cx, y: cy + r * 0.74 - r * 0.165 * 0.3), anchor: .center)
        }
        .aspectRatio(1 / 0.88, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("\(label) \(value) \(unit)")
    }
}

struct SparkChart: View {
    let pts: [Double]
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let sub = ctx.resolve(Text("waiting for traffic…").font(.system(size: 11)).foregroundColor(PU.sub))
            if pts.count < 2 {
                ctx.draw(sub, at: CGPoint(x: 0, y: h / 2), anchor: .leading)
                return
            }
            let top = max(pts.max() ?? 50, 50)
            var path = Path()
            var area = Path()
            for (i, v) in pts.enumerated() {
                let x = w * CGFloat(i) / 59
                let y = h - (h - 8) * CGFloat(v / top) - 4
                if i == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                    area.move(to: CGPoint(x: x, y: h))
                    area.addLine(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                    area.addLine(to: CGPoint(x: x, y: y))
                }
            }
            area.addLine(to: CGPoint(x: w * CGFloat(pts.count - 1) / 59, y: h))
            area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [Color(red: 0, green: 212.0 / 255, blue: 1).opacity(90.0 / 255),
                                                                   Color(red: 0, green: 212.0 / 255, blue: 1).opacity(5.0 / 255)]),
                                                 startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: h)))
            ctx.stroke(path, with: .color(PU.cyan), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            let label = top >= 1024 ? String(format: "%.1f MB/s", top / 1024) : String(format: "%.0f KB/s", top)
            ctx.draw(ctx.resolve(Text(label).font(.system(size: 11)).foregroundColor(PU.sub)), at: CGPoint(x: 0, y: 10), anchor: .leading)
        }
    }
}

struct SpeedChart: View {
    let pts: [Double]
    let p90: Double
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let top: CGFloat = 16
            let bot = h - 2
            let grid = Color.white.opacity(0x55 / 255.0)
            if pts.isEmpty {
                var l = Path()
                l.move(to: CGPoint(x: 0, y: bot))
                l.addLine(to: CGPoint(x: w, y: bot))
                ctx.stroke(l, with: .color(grid), lineWidth: 1)
                return
            }
            let maxV = max(1, max(pts.max() ?? 1, p90.isNaN ? 0 : p90)) * 1.1
            func xAt(_ i: Int) -> CGFloat { pts.count == 1 ? 0 : w * CGFloat(i) / CGFloat(pts.count - 1) }
            func yAt(_ v: Double) -> CGFloat { bot - (bot - top) * CGFloat(v / maxV) }
            var path = Path()
            path.move(to: CGPoint(x: xAt(0), y: yAt(pts[0])))
            if pts.count > 1 {
                for i in 0..<(pts.count - 1) {
                    let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
                    let x0 = xAt(max(0, i - 1)), x1 = xAt(i), x2 = xAt(i + 1), x3 = xAt(min(pts.count - 1, i + 2))
                    let c1y = min(max(yAt(p1) + (yAt(p2) - yAt(p0)) / 6, top), bot)
                    let c2y = min(max(yAt(p2) - (yAt(p3) - yAt(p1)) / 6, top), bot)
                    path.addCurve(to: CGPoint(x: x2, y: yAt(p2)),
                                  control1: CGPoint(x: x1 + (x2 - x0) / 6, y: c1y),
                                  control2: CGPoint(x: x2 - (x3 - x1) / 6, y: c2y))
                }
            }
            var area = path
            area.addLine(to: CGPoint(x: xAt(pts.count - 1), y: h))
            area.addLine(to: CGPoint(x: xAt(0), y: h))
            area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(150.0 / 255), color.opacity(0)]),
                                                 startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bot)))
            if !p90.isNaN {
                let y = yAt(p90)
                var l = Path()
                l.move(to: CGPoint(x: 0, y: y))
                l.addLine(to: CGPoint(x: w, y: y))
                ctx.stroke(l, with: .color(grid), lineWidth: 1)
                ctx.draw(ctx.resolve(Text("90th percentile").font(.system(size: 12)).foregroundColor(Color.white.opacity(0xE6 / 255.0))),
                         at: CGPoint(x: 2, y: y - 10), anchor: .leading)
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            let step = max(1, pts.count / 8)
            for i in 0..<pts.count where i % step == 0 || i == pts.count - 1 {
                let c = CGPoint(x: xAt(i), y: yAt(pts[i]))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(color))
            }
        }
    }
}

// MARK: - speed test model

final class SpeedModel: ObservableObject {
    static let downColor = Color(hex: 0xFF8A1F)
    static let upColor = Color(hex: 0xD0A8FF)

    @Published var down = "--"
    @Published var up = "--"
    @Published var lat = "--"
    @Published var jit = "--"
    @Published var loss = "--"
    @Published var latDown = "--"
    @Published var latUp = "--"
    @Published var jitDown = "--"
    @Published var jitUp = "--"
    @Published var chartDown: [Double] = []
    @Published var chartUp: [Double] = []
    @Published var p90Down = Double.nan
    @Published var p90Up = Double.nan
    @Published var status = "Tap play to measure"
    @Published var stars: [Int] = [0, 0, 0]
    @Published var running = false
    @Published var compareOpen = false
    @Published var toast: String? = nil
    @Published var meteredAsk = false

    private var engine: SpeedEngine? = nil
    private var runId = 0
    private var current: SpeedResult? = nil
    private let d = UserDefaults.standard

    init() {
        if let saved = SpeedResult.parse(d.string(forKey: "speedtest.last")) {
            current = saved
            show(saved, done: true)
        }
    }

    // formatting
    private func num(_ v: Double, _ dec: Int = 1) -> String { v.isNaN ? "--" : String(format: "%.\(dec)f", v) }
    func ms(_ v: Double) -> String { v.isNaN ? "--" : String(format: "%.1f ms", v) }
    private func lossText(_ v: Double) -> String {
        if v.isNaN { return "--" }
        if v == v.rounded() { return "\(Int(v))" }
        return num(v)
    }

    private func show(_ r: SpeedResult?, done: Bool) {
        guard let r = r else {
            down = "--"; up = "--"; lat = "--"; jit = "--"; loss = "--"
            latDown = "--"; latUp = "--"; jitDown = "--"; jitUp = "--"
            chartDown = []; chartUp = []; p90Down = .nan; p90Up = .nan
            status = "Tap play to measure"
            stars = [0, 0, 0]
            return
        }
        down = num(r.down); up = num(r.up)
        chartDown = r.dS; chartUp = r.uS
        p90Down = done ? r.down : .nan
        p90Up = done ? r.up : .nan
        lat = num(r.latency); jit = num(r.jitter); loss = lossText(r.loss)
        latDown = ms(r.ldl); latUp = ms(r.lul); jitDown = ms(r.ldj); jitUp = ms(r.luj)
        if done {
            let f = DateFormatter()
            f.dateFormat = "h:mm:ss a"
            status = "🕒 Measured at " + f.string(from: Date(timeIntervalSince1970: r.time))
            stars = (r.down.isNaN || r.up.isNaN) ? [0, 0, 0] : scores(r)
        }
    }

    // network quality score
    private func hi(_ v: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Int? {
        if v.isNaN { return nil }
        if v >= a { return 5 }
        if v >= b { return 4 }
        if v >= c { return 3 }
        if v >= d { return 2 }
        return 1
    }
    private func lo(_ v: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Int? {
        if v.isNaN { return nil }
        if v <= a { return 5 }
        if v <= b { return 4 }
        if v <= c { return 3 }
        if v <= d { return 2 }
        return 1
    }
    private func worst(_ s: [Int?]) -> Int { s.compactMap { $0 }.min() ?? 0 }

    func scores(_ r: SpeedResult) -> [Int] {
        let l = max(r.ldl.isNaN ? 0 : r.ldl, r.lul.isNaN ? 0 : r.lul)
        let loaded: Double = l == 0 ? .nan : l
        let streaming = worst([hi(r.down, 50, 25, 10, 3), lo(r.loss, 0.1, 0.5, 1, 2.5), lo(r.latency, 150, 300, 500, 1000), lo(loaded, 250, 500, 1000, 2000)])
        let gaming = worst([lo(r.latency, 20, 40, 70, 120), lo(r.jitter, 10, 20, 40, 80), lo(loaded, 60, 120, 200, 400), lo(r.loss, 0.1, 0.5, 1, 2.5)])
        let video = worst([hi(r.down, 10, 5, 2.5, 1), hi(r.up, 10, 5, 2.5, 1), lo(r.latency, 100, 150, 250, 400), lo(r.jitter, 30, 50, 80, 150), lo(r.loss, 0.1, 0.5, 1, 2.5)])
        return [streaming, gaming, video]
    }

    // running
    func startTapped(_ net: NetworkStore) {
        if running { return }
        if !net.online { status = "No internet connection"; return }
        if net.expensive { meteredAsk = true } else { begin() }
    }

    func mainTapped(_ net: NetworkStore) {
        if running { engine?.cancel(); status = "Stopping…" } else { startTapped(net) }
    }

    func restart(_ net: NetworkStore) {
        if running { engine?.cancel(); runId += 1; running = false }
        startTapped(net)
    }

    private func ui(_ token: Int, _ block: @escaping (SpeedModel) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let s = self, s.runId == token else { return }
            block(s)
        }
    }

    func begin() {
        runId += 1
        let token = runId
        running = true
        show(nil, done: false)
        status = "Starting…"
        compareOpen = false
        let cbs = SpeedCallbacks(
            phase: { [weak self] t in self?.ui(token) { $0.status = t } },
            latency: { [weak self] l, j in self?.ui(token) { $0.lat = $0.num(l); $0.jit = $0.num(j) } },
            loss: { [weak self] p in self?.ui(token) { $0.loss = $0.lossText(p) } },
            sample: { [weak self] isDown, samples, cur in
                self?.ui(token) { m in
                    if isDown { m.down = m.num(cur); m.chartDown = samples } else { m.up = m.num(cur); m.chartUp = samples }
                }
            },
            phaseDone: { [weak self] isDown, v, samples in
                self?.ui(token) { m in
                    if isDown { m.down = m.num(v); m.chartDown = samples; m.p90Down = v } else { m.up = m.num(v); m.chartUp = samples; m.p90Up = v }
                }
            },
            loaded: { [weak self] isDown, l, j in
                self?.ui(token) { m in
                    if isDown { m.latDown = m.ms(l); m.jitDown = m.ms(j) } else { m.latUp = m.ms(l); m.jitUp = m.ms(j) }
                }
            },
            finished: { [weak self] r, completed, error in
                self?.ui(token) { m in
                    m.running = false
                    if completed {
                        if let old = m.d.string(forKey: "speedtest.last") { m.d.set(old, forKey: "speedtest.prev") }
                        m.d.set(r.ser(), forKey: "speedtest.last")
                        m.current = r
                        m.show(r, done: true)
                    } else {
                        m.status = error ?? "Stopped"
                        m.stars = [0, 0, 0]
                    }
                }
            }
        )
        let e = SpeedEngine(cbs)
        engine = e
        e.start()
    }

    func copyResults() {
        guard let r = current else { flash("Run the test first"); return }
        let s = scores(r)
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm:ss a"
        var t = "Speed test, " + f.string(from: Date(timeIntervalSince1970: r.time)) + "\n"
        t += "Download \(num(r.down)) Mbps\n"
        t += "Upload \(num(r.up)) Mbps\n"
        t += "Latency \(ms(r.latency))  (down \(ms(r.ldl)), up \(ms(r.lul)))\n"
        t += "Jitter \(ms(r.jitter))  (down \(ms(r.ldj)), up \(ms(r.luj)))\n"
        t += "Packet loss \(r.loss.isNaN ? "--" : num(r.loss)) %\n"
        t += "Streaming \(s[0])/5, Gaming \(s[1])/5, Video calls \(s[2])/5"
        UIPasteboard.general.string = t
        flash("Results copied")
    }

    func flash(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            withAnimation { if self?.toast == s { self?.toast = nil } }
        }
    }

    func compareRows() -> (header: String, rows: [(String, String, Color?)])? {
        guard let last = SpeedResult.parse(d.string(forKey: "speedtest.last")),
              let prev = SpeedResult.parse(d.string(forKey: "speedtest.prev")) else { return nil }
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm a"
        let header = "Latest (\(f.string(from: Date(timeIntervalSince1970: last.time)))) vs previous (\(f.string(from: Date(timeIntervalSince1970: prev.time))))"
        func row(_ name: String, _ a: Double, _ b: Double, _ unit: String, _ higher: Bool) -> (String, String, Color?) {
            if a.isNaN || b.isNaN { return (name, "--", nil) }
            let diff = a - b
            let better = higher ? diff > 0 : diff < 0
            let txt: String
            let col: Color
            if abs(diff) < 0.05 { txt = "same"; col = PU.sub } else {
                txt = (diff > 0 ? "▲ " : "▼ ") + String(format: "%.1f", abs(diff))
                col = better ? Color(hex: 0x4ADE80) : Color(hex: 0xFF6B6B)
            }
            return (name, String(format: "%.1f %@ ", a, unit) + txt, col)
        }
        return (header, [
            row("Download", last.down, prev.down, "Mbps", true),
            row("Upload", last.up, prev.up, "Mbps", true),
            row("Latency", last.latency, prev.latency, "ms", false),
            row("Jitter", last.jitter, prev.jitter, "ms", false),
            row("Packet loss", last.loss, prev.loss, "%", false)
        ])
    }

    static func info(_ key: String) -> (String, String) {
        switch key {
        case "download": return ("Download", "How fast data reaches your iPad, in megabits per second (Mbps). The number is the 90th percentile of the speed measured every 0.4 seconds during the test, so a few slow moments don't drag it down. It matters for streaming, downloads and loading pages.")
        case "upload": return ("Upload", "How fast your iPad can send data, in Mbps. Same method as download. It matters for video calls, backups and sharing photos and videos.")
        case "latency": return ("Latency", "The round-trip time to Cloudflare while nothing else is using your connection (median of 20 requests). Lower is more responsive.\n\n↓ and ↑ show latency while the connection is busy downloading and uploading. A big jump means the connection gets sluggish under load, which hurts calls and games.")
        case "jitter": return ("Jitter", "How much the latency changes from one request to the next (average difference). Lower means a steadier connection.\n\n↓ and ↑ show the jitter while downloading and uploading.")
        case "loss": return ("Packet loss", "The share of small UDP packets (DNS queries to 1.1.1.1) that got no answer within 0.8 seconds. 0% is ideal; above about 1% you may notice glitches in calls and games. Shows -- if the network blocks UDP.")
        default: return ("Network Quality Score", "Each activity gets 1 to 5 stars from the results above; the weakest factor decides.\n\n• Streaming: download speed, packet loss, latency\n• Gaming: latency, jitter, latency under load, packet loss\n• Video calls: download and upload speed, latency, jitter, packet loss\n\nIt is a rough guide computed on this iPad, not an official score.")
        }
    }
}

// MARK: - speed test card

private struct InfoNote: Identifiable {
    let key: String
    var id: String { key }
}

struct SpeedCard: View {
    @ObservedObject var m: SpeedModel
    @EnvironmentObject var network: NetworkStore
    @State private var info: InfoNote? = nil

    private let border = Color(hex: 0x2C2C2E)
    private let panel = Color(hex: 0x15151B)
    private let panelStroke = Color(hex: 0x26262E)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Speed test").font(.system(size: 22, weight: .bold)).foregroundStyle(PU.text)
                Spacer()
                Text("Cloudflare")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(PU.sub)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(border, lineWidth: 1))
            }
            Text("Press the big button. About 20 seconds, up to ~180 MB on a fast connection.")
                .font(.system(size: 12)).foregroundStyle(PU.sub)
                .padding(.top, 4).padding(.bottom, 14)

            HStack(spacing: 10) {
                speedPanel("Download", "download", SpeedModel.downColor, m.down, m.chartDown, m.p90Down)
                speedPanel("Upload", "upload", SpeedModel.upColor, m.up, m.chartUp, m.p90Up)
            }

            HStack(spacing: 8) {
                metricTile("Latency", "latency", m.lat, "ms", m.latDown, m.latUp)
                metricTile("Jitter", "jitter", m.jit, "ms", m.jitDown, m.jitUp)
                metricTile("Packet loss", "loss", m.loss, "%", nil, nil)
            }
            .padding(.top, 10)

            HStack(alignment: .top, spacing: 26) {
                labelled(roundButton(Icons.rotateCCW, 48, false) { m.restart(network) }, "Again")
                labelled(roundButton(m.running ? Icons.close : Icons.play, 74, true) { m.mainTapped(network) }, "Start / stop")
                labelled(roundButton(Icons.download, 48, false) { m.copyResults() }, "Copy")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 20)

            Text(m.status)
                .font(.system(size: 13)).foregroundStyle(PU.sub)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.top, 12)

            Button {
                withAnimation(.easeOut(duration: 0.2)) { m.compareOpen.toggle() }
            } label: {
                Text("⇄  Compare with previous run")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(PU.blueLight)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .overlay(RoundedRectangle(cornerRadius: 22).stroke(border, lineWidth: 1))
            }
            .buttonStyle(PressableStyle())
            .padding(.top, 12)

            if m.compareOpen { compareBox.padding(.top, 8) }

            HStack(spacing: 0) {
                Text("Network quality").font(.system(size: 17, weight: .bold)).foregroundStyle(PU.text)
                infoButton("quality", size: 17)
                Spacer()
                Button { info = InfoNote(key: "quality") } label: {
                    Text("Learn more").font(.system(size: 13, weight: .bold)).foregroundStyle(PU.blueLight)
                        .padding(.horizontal, 4).padding(.vertical, 6)
                }
            }
            .padding(.top, 22).padding(.bottom, 8)

            HStack(spacing: 8) {
                qualityTile("📺", "Streaming", m.stars[0])
                qualityTile("🎮", "Gaming", m.stars[1])
                qualityTile("📹", "Video calls", m.stars[2])
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 18)
        .background(LinearGradient(colors: [Color(hex: 0x14141A), Color(hex: 0x0A0A0D)], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Color(hex: 0x24242B), lineWidth: 1))
        .alert(item: $info) { n in
            let t = SpeedModel.info(n.key)
            return Alert(title: Text(t.0), message: Text(t.1), dismissButton: .default(Text("OK")))
        }
        .alert("Metered connection", isPresented: $m.meteredAsk) {
            Button("Run test") { m.begin() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You're on mobile data or another metered network. The test can use up to about 180 MB. Run it anyway?")
        }
    }

    private func infoButton(_ key: String, size: CGFloat) -> some View {
        Button { info = InfoNote(key: key) } label: {
            Text("ⓘ").font(.system(size: size)).foregroundStyle(PU.sub).padding(.horizontal, 7).padding(.vertical, 4)
        }
        .accessibilityLabel("About \(key)")
    }

    private func bigNumber(_ value: String, _ unit: String, _ vs: CGFloat, _ us: CGFloat) -> Text {
        Text(value).font(.system(size: vs, weight: .bold)).foregroundColor(Color(hex: 0xF2F2F2))
            + Text(" " + unit).font(.system(size: us, weight: .bold)).foregroundColor(Color(hex: 0xF2F2F2))
    }

    private func arrowLine(_ arrow: String, _ color: Color, _ value: String) -> Text {
        Text(arrow + " ").font(.system(size: 13, weight: .bold)).foregroundColor(color)
            + Text(value).font(.system(size: 13, weight: .bold)).foregroundColor(Color(hex: 0xF2F2F2))
    }

    private func speedPanel(_ title: String, _ key: String, _ accent: Color, _ value: String, _ pts: [Double], _ p90: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(accent).frame(width: 8, height: 8)
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(PU.sub)
                Spacer()
                infoButton(key, size: 17)
            }
            bigNumber(value, "Mbps", 34, 14).padding(.top, 8)
            SpeedChart(pts: pts, p90: p90, color: accent)
                .frame(height: 86)
                .padding(.top, 10)
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.top, 12).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(panelStroke, lineWidth: 1))
    }

    private func metricTile(_ title: String, _ key: String, _ value: String, _ unit: String, _ a: String?, _ b: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(PU.sub).lineLimit(1)
                infoButton(key, size: 14)
            }
            bigNumber(value, unit, 24, 12).padding(.top, 6)
            if let a = a { arrowLine("↓", SpeedModel.downColor, a).padding(.top, 6) }
            if let b = b { arrowLine("↑", SpeedModel.upColor, b).padding(.top, 1) }
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.top, 10).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(panelStroke, lineWidth: 1))
    }

    private func roundButton(_ icon: VectorIcon, _ size: CGFloat, _ main: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VectorIconView(icon: icon, color: main ? PU.blueLight : .white)
                .padding(main ? 24 : 13)
                .frame(width: size, height: size)
                .background(Circle().fill(main ? Color(hex: 0x122036) : panel))
                .overlay(Circle().stroke(main ? PU.blueLight : border, lineWidth: main ? 2 : 1))
        }
        .buttonStyle(PressableStyle())
    }

    private func labelled(_ v: some View, _ caption: String) -> some View {
        VStack(spacing: 6) {
            v
            Text(caption).font(.system(size: 11)).foregroundStyle(PU.sub)
        }
    }

    private func qualityTile(_ emoji: String, _ name: String, _ n: Int) -> some View {
        VStack(spacing: 4) {
            Text(emoji).font(.system(size: 22))
            Text(name).font(.system(size: 13, weight: .bold)).foregroundStyle(PU.text)
            HStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { i in
                    Text("★").font(.system(size: 16))
                        .foregroundStyle(i < n ? Color(hex: 0xFF8A1F) : Color(hex: 0x3A3A3C))
                }
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(panelStroke, lineWidth: 1))
    }

    private var compareBox: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let c = m.compareRows() {
                Text(c.header).font(.system(size: 13)).foregroundStyle(PU.sub).padding(.bottom, 6)
                ForEach(0..<c.rows.count, id: \.self) { i in
                    HStack {
                        Text(c.rows[i].0).font(.system(size: 14)).foregroundStyle(PU.sub)
                        Spacer()
                        Text(c.rows[i].1).font(.system(size: 14, weight: .bold)).foregroundStyle(c.rows[i].2 ?? PU.text)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Text("Run the test twice to compare this result with the one before.")
                    .font(.system(size: 13)).foregroundStyle(PU.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - the page

struct NetworkView: View {
    @EnvironmentObject var network: NetworkStore
    @StateObject private var model = NetModel()
    @StateObject private var speed = SpeedModel()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 820
            ZStack(alignment: .bottom) {
                PU.bg.ignoresSafeArea()
                ScrollView {
                    Group {
                        if wide {
                            // landscape: the dials and the details on the left, the speed test beside them on the right
                            HStack(alignment: .top, spacing: 12) {
                                VStack(spacing: 12) {
                                    gaugeCard.staggerIn(0)
                                    historyCard.staggerIn(2)
                                    CombineCard().staggerIn(2)
                                    infoCard("Connection", nil, model.connection).staggerIn(3)
                                    if model.showWifi { infoCard("Wi-Fi", nil, model.wifiRows).staggerIn(4) }
                                    if model.showMobile { infoCard("Mobile network", nil, model.mobileRows).staggerIn(5) }
                                }
                                .frame(maxWidth: .infinity)
                                VStack(spacing: 12) {
                                    SpeedCard(m: speed).staggerIn(1)
                                    usageCard.staggerIn(6)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .frame(maxWidth: 1240)
                        } else {
                            VStack(spacing: 12) {
                                gaugeCard.staggerIn(0)
                                SpeedCard(m: speed).staggerIn(1)
                                historyCard.staggerIn(2)
                                CombineCard().staggerIn(2)
                                infoCard("Connection", nil, model.connection).staggerIn(3)
                                if model.showWifi { infoCard("Wi-Fi", nil, model.wifiRows).staggerIn(4) }
                                if model.showMobile { infoCard("Mobile network", nil, model.mobileRows).staggerIn(5) }
                                usageCard.staggerIn(6)
                            }
                            .frame(maxWidth: 720)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                }
                if let t = speed.toast {
                    ToastBubble(text: t).padding(.bottom, 30).transition(.opacity).allowsHitTesting(false)
                }
            }
        }
        .navigationTitle("Network")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(timer) { _ in model.tick(network) }
        .onAppear { model.tick(network) }
    }

    /// The three dials in one row, in a dark rounded panel (they used to fill the whole screen).
    private var gaugeCard: some View {
        HStack(spacing: 2) {
            TickGauge(fraction: model.dlFrac, label: "Download", value: model.dlText, unit: "Mbps")
                .animation(.easeOut(duration: 0.7), value: model.dlFrac)
            TickGauge(fraction: model.upFrac, label: "Upload", value: model.upText, unit: "Mbps")
                .animation(.easeOut(duration: 0.7), value: model.upFrac)
            TickGauge(fraction: model.sigFrac, label: "Signal", value: model.sigText, unit: model.sigUnit)
                .animation(.easeOut(duration: 0.7), value: model.sigFrac)
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        .background(Color(hex: 0x0A0A0A), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color(hex: 0x1C1C1E), lineWidth: 1))
    }

    private var historyCard: some View {
        PUCard {
            Text("Speed history").font(.system(size: 16, weight: .bold)).foregroundStyle(PU.text)
            Text("Download over the last minute.").font(.system(size: 12)).foregroundStyle(PU.sub).padding(.vertical, 4)
            SparkChart(pts: model.spark).frame(height: 80).padding(.top, 10).padding(.bottom, 6)
            NetRows(rows: [("Peak download (this visit)", model.peakText ?? "--"),
                           ("Since reboot, all networks", model.sessionText),
                           ("Since reboot, mobile data", model.sessionMobileText)])
        }
    }

    private func infoCard(_ title: String, _ sub: String?, _ rows: [(String, String?)]) -> some View {
        PUCard {
            Text(title).font(.system(size: 16, weight: .bold)).foregroundStyle(PU.text)
            if let s = sub { Text(s).font(.system(size: 12)).foregroundStyle(PU.sub).padding(.vertical, 4) }
            NetRows(rows: rows)
        }
    }

    private var usageCard: some View {
        PUCard {
            Text("Data usage").font(.system(size: 16, weight: .bold)).foregroundStyle(PU.text)
            Text("Wi-Fi and mobile data used on this iPad while Probably Useless is used, from the iPadOS network counters.")
                .font(.system(size: 12)).foregroundStyle(PU.sub).padding(.vertical, 4)
            NetRows(rows: model.usage.map { ($0.0, Optional($0.1)) })
        }
    }
}

struct NetRows: View {
    let rows: [(String, String?)]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows.count, id: \.self) { i in
                if let v = rows[i].1 {
                    HStack(alignment: .top, spacing: 12) {
                        Text(rows[i].0).font(.system(size: 13)).foregroundStyle(PU.sub)
                        Spacer(minLength: 0)
                        Text(v).font(.system(size: 14, weight: .bold)).foregroundStyle(PU.text)
                            .multilineTextAlignment(.trailing)
                    }
                    .padding(.vertical, 5)
                }
            }
        }
    }
}
