import SwiftUI
import Network
import Charts
import Security

// MARK: - connection info

@MainActor
final class NetworkStore: ObservableObject {
    @Published var online = false
    @Published var kind = "None"
    @Published var expensive = false
    @Published var constrained = false
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let kind: String
            if path.usesInterfaceType(.wifi) { kind = "Wi-Fi" }
            else if path.usesInterfaceType(.cellular) { kind = "Cellular" }
            else if path.usesInterfaceType(.wiredEthernet) { kind = "Ethernet" }
            else if path.status == .satisfied { kind = "Other" }
            else { kind = "None" }
            let online = path.status == .satisfied
            let expensive = path.isExpensive
            let constrained = path.isConstrained
            Task { @MainActor in
                self?.online = online
                self?.kind = kind
                self?.expensive = expensive
                self?.constrained = constrained
            }
        }
        monitor.start(queue: DispatchQueue(label: "net-monitor"))
    }

    deinit { monitor.cancel() }
}

// MARK: - speed test (Cloudflare endpoints, same as the Android app)

final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n: Int64 = 0
    func add(_ k: Int64) { lock.lock(); n += k; lock.unlock() }
    var value: Int64 { lock.lock(); defer { lock.unlock() }; return n }
}

final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let host = "https://speed.cloudflare.com"
    let counter = ByteCounter()
    private let download: Bool
    private let lock = NSLock()
    private var active = false
    private var session: URLSession!
    private let payload: Data

    init(download: Bool) {
        self.download = download
        var d = Data(count: 1 << 20)   // random: can't be compressed away
        d.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress { _ = SecRandomCopyBytes(kSecRandomDefault, raw.count, base) }
        }
        payload = d
        super.init()
    }

    private var isActive: Bool { lock.lock(); defer { lock.unlock() }; return active }

    func start(streams: Int) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = streams
        cfg.timeoutIntervalForRequest = 8
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        lock.lock(); active = true; lock.unlock()
        for _ in 0..<streams { launch() }
    }

    func stop() {
        lock.lock(); active = false; session?.invalidateAndCancel(); lock.unlock()
    }

    private func launch() {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        if download {
            guard let url = URL(string: "\(Transfer.host)/__down?bytes=25000000") else { return }
            session.dataTask(with: URLRequest(url: url)).resume()
        } else {
            guard let url = URL(string: "\(Transfer.host)/__up") else { return }
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            session.uploadTask(with: r, from: payload).resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if download { counter.add(Int64(data.count)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if !download { counter.add(bytesSent) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard isActive else { return }
        if error != nil {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.launch() }
        } else {
            launch()
        }
    }
}

@MainActor
final class SpeedTester: ObservableObject {
    @Published var running = false
    @Published var phase = "Ready"
    @Published var live = 0.0
    @Published var series: [Double] = []
    @Published var down: Double?
    @Published var up: Double?
    @Published var latency: Double?
    @Published var jitter: Double?
    @Published var error: String?
    private var task: Task<Void, Never>?

    func start() {
        guard !running else { return }
        running = true; error = nil
        down = nil; up = nil; latency = nil; jitter = nil; live = 0; series = []
        task = Task { await run() }
    }

    func cancel() {
        task?.cancel()
        phase = "Cancelled"
        running = false
    }

    private func run() async {
        phase = "Latency"
        if let (lat, jit) = await measureLatency() {
            latency = lat; jitter = jit
        } else {
            if !Task.isCancelled {
                error = "Couldn't reach speed.cloudflare.com. Check your connection."
                phase = "Failed"; running = false
            }
            return
        }
        guard !Task.isCancelled else { return }
        phase = "Download"; series = []
        down = await measure(download: true)
        guard !Task.isCancelled else { return }
        phase = "Upload"; series = []
        up = await measure(download: false)
        guard !Task.isCancelled else { return }
        phase = "Done"; live = 0; running = false
    }

    private func measureLatency() async -> (Double, Double)? {
        guard let url = URL(string: "\(Transfer.host)/__down?bytes=0") else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: cfg)
        var times: [Double] = []
        for i in 0..<9 {
            let t0 = Date()
            do { _ = try await s.data(from: url) } catch { if i == 0 { return nil } else { continue } }
            if i > 0 { times.append(Date().timeIntervalSince(t0) * 1000) }   // first one pays for the TLS handshake
        }
        guard !times.isEmpty else { return nil }
        let sorted = times.sorted()
        let median = sorted[sorted.count / 2]
        let diffs = zip(times, times.dropFirst()).map { abs($0 - $1) }
        let jit = diffs.isEmpty ? 0 : diffs.reduce(0, +) / Double(diffs.count)
        return (median, jit)
    }

    /// Returns the 90th percentile of the sampled speeds, in Mbit/s.
    private func measure(download: Bool) async -> Double {
        let t = Transfer(download: download)
        t.start(streams: 4)
        var samples: [Double] = []
        var lastBytes: Int64 = 0
        var lastT = Date()
        let begin = lastT
        while Date().timeIntervalSince(begin) < 8 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let now = Date()
            let b = t.counter.value
            let dt = now.timeIntervalSince(lastT)
            guard dt > 0 else { continue }
            let mbps = Double(b - lastBytes) * 8 / dt / 1_000_000
            lastBytes = b; lastT = now
            live = mbps
            series.append(mbps)
            if now.timeIntervalSince(begin) > 1.5 { samples.append(mbps) }   // skip the ramp-up
        }
        t.stop()
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        return sorted[Int(Double(sorted.count - 1) * 0.9)]
    }
}

// MARK: - view

struct NetworkView: View {
    @EnvironmentObject var net: NetworkStore
    @StateObject private var test = SpeedTester()

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 16, alignment: .top)], spacing: 16) {
                CardBox("Connection") {
                    KVRow("Status", net.online ? "Online" : "Offline")
                    KVRow("Type", net.kind)
                    if net.expensive { KVRow("Metered", "Yes") }
                    if net.constrained { KVRow("Low Data Mode", "On") }
                }
                CardBox("Speed test") {
                    HStack(alignment: .firstTextBaseline) {
                        Text(String(format: "%.0f", test.live))
                            .font(.system(size: 56, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.text)
                        Text("Mbit/s").foregroundStyle(Theme.sub)
                        Spacer()
                        Text(test.phase).foregroundStyle(Theme.sub)
                    }
                    if !test.series.isEmpty {
                        Chart(Array(test.series.enumerated()), id: \.offset) { i, v in
                            LineMark(x: .value("t", i), y: .value("Mbit/s", v)).foregroundStyle(Theme.blue)
                        }
                        .chartXAxis(.hidden)
                        .frame(height: 140)
                    }
                    if let d = test.down { KVRow("Download", String(format: "%.1f Mbit/s", d)) }
                    if let u = test.up { KVRow("Upload", String(format: "%.1f Mbit/s", u)) }
                    if let l = test.latency { KVRow("Latency", String(format: "%.0f ms", l)) }
                    if let j = test.jitter { KVRow("Jitter", String(format: "%.1f ms", j)) }
                    if let e = test.error { Text(e).font(.footnote).foregroundStyle(.red) }
                    Button {
                        test.running ? test.cancel() : test.start()
                    } label: {
                        Text(test.running ? "Stop" : "Start test").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.blue)
                    Text("Traffic goes only to Cloudflare's speed-test servers, and only when you press Start.")
                        .font(.footnote).foregroundStyle(Theme.sub)
                }
            }
            .padding(20)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Network")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if test.running { test.cancel() } }
    }
}
