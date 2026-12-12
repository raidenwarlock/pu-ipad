import Foundation
import Network
import Security

struct SpeedResult {
    var time: Double            // seconds since 1970
    var down: Double
    var up: Double
    var latency: Double
    var jitter: Double
    var loss: Double
    /// latency / jitter while downloading (ldl, ldj) and while uploading (lul, luj)
    var ldl: Double
    var ldj: Double
    var lul: Double
    var luj: Double
    var dS: [Double]
    var uS: [Double]

    func ser() -> String {
        let head = [time, down, up, latency, jitter, loss, ldl, ldj, lul, luj].map { "\($0)" }.joined(separator: ";")
        let d = dS.map { String(format: "%.2f", $0) }.joined(separator: ",")
        let u = uS.map { String(format: "%.2f", $0) }.joined(separator: ",")
        return head + ";" + d + ";" + u
    }

    static func parse(_ s: String?) -> SpeedResult? {
        guard let s = s, !s.isEmpty else { return nil }
        let p = s.components(separatedBy: ";")
        if p.count < 12 { return nil }
        func f(_ i: Int) -> Double? { Double(p[i]) }
        func l(_ i: Int) -> [Double] { p[i].isEmpty ? [] : p[i].components(separatedBy: ",").compactMap { Double($0) } }
        guard let t = f(0), let d = f(1), let u = f(2), let la = f(3), let ji = f(4), let lo = f(5),
              let a = f(6), let b = f(7), let c = f(8), let e = f(9) else { return nil }
        return SpeedResult(time: t, down: d, up: u, latency: la, jitter: ji, loss: lo, ldl: a, ldj: b, lul: c, luj: e, dS: l(10), uS: l(11))
    }
}

struct SpeedCallbacks {
    var phase: (String) -> Void
    var latency: (Double, Double) -> Void
    var loss: (Double) -> Void
    var sample: (Bool, [Double], Double) -> Void
    var phaseDone: (Bool, Double, [Double]) -> Void
    var loaded: (Bool, Double, Double) -> Void
    var finished: (SpeedResult, Bool, String?) -> Void
}

private final class SpeedFlag {
    private let lock = NSLock()
    private var v = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set() { lock.lock(); v = true; lock.unlock() }
}

private final class LockedList {
    private let lock = NSLock()
    private var a: [Double] = []
    func add(_ x: Double) { lock.lock(); a.append(x); lock.unlock() }
    var all: [Double] { lock.lock(); defer { lock.unlock() }; return a }
}

private final class IDSet {
    private let lock = NSLock()
    private var s = Set<Int>()
    func add(_ x: Int) { lock.lock(); s.insert(x); lock.unlock() }
    func has(_ x: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return s.contains(x) }
}

private final class LossBox {
    private let lock = NSLock()
    private var v = Double.nan
    private var d = false
    var value: Double { lock.lock(); defer { lock.unlock() }; return v }
    var done: Bool { lock.lock(); defer { lock.unlock() }; return d }
    func finish(_ x: Double) { lock.lock(); v = x; d = true; lock.unlock() }
}

private let speedHost = "https://speed.cloudflare.com"

/// Runs `streams` parallel downloads or uploads and counts the bytes.
private final class SpeedTransfer: NSObject, URLSessionDataDelegate {
    private let down: Bool
    private let streams: Int
    private let lock = NSLock()
    private var total: Int64 = 0
    private var stopped = false
    private var session: URLSession!
    private let upBody: Data

    init(down: Bool, streams: Int) {
        self.down = down
        self.streams = streams
        var body = Data(count: 4_000_000)
        if !down {
            body.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress { _ = SecRandomCopyBytes(kSecRandomDefault, raw.count, base) }
            }
        }
        upBody = body
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.httpMaximumConnectionsPerHost = streams
        cfg.timeoutIntervalForRequest = 8
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    var bytes: Int64 { lock.lock(); defer { lock.unlock() }; return total }
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func add(_ n: Int64) { lock.lock(); total += n; lock.unlock() }

    func start() { for _ in 0..<streams { launch() } }

    private func launch() {
        if isStopped { return }
        if down {
            guard let url = URL(string: speedHost + "/__down?bytes=25000000") else { return }
            var r = URLRequest(url: url)
            r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            session.dataTask(with: r).resume()
        } else {
            guard let url = URL(string: speedHost + "/__up") else { return }
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            session.uploadTask(with: r, from: upBody).resume()
        }
    }

    func stop() {
        lock.lock(); stopped = true; lock.unlock()
        session.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if down { add(Int64(data.count)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if !down { add(bytesSent) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if isStopped { return }
        if error != nil {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.launch() }
        } else {
            launch()
        }
    }
}

final class SpeedEngine {
    private let cb: SpeedCallbacks
    private let flag = SpeedFlag()
    private var task: Task<Void, Never>? = nil

    private let durationSec = 8.0
    private let intervalMs: UInt64 = 400
    private let downCap: Int64 = 120_000_000
    private let upCap: Int64 = 60_000_000
    private let streams = 4

    private let probeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.httpMaximumConnectionsPerHost = 1
        cfg.timeoutIntervalForRequest = 3
        return URLSession(configuration: cfg)
    }()

    init(_ cb: SpeedCallbacks) { self.cb = cb }

    func cancel() { flag.set() }

    func start() {
        task = Task.detached { [self] in await self.run() }
    }

    private func sleepMs(_ ms: UInt64) async {
        try? await Task.sleep(nanoseconds: ms * 1_000_000)
    }

    private func median(_ v: [Double]) -> Double {
        if v.isEmpty { return .nan }
        let s = v.sorted()
        let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    private func jitterOf(_ v: [Double]) -> Double {
        if v.count < 2 { return .nan }
        var sum = 0.0
        for i in 1..<v.count { sum += abs(v[i] - v[i - 1]) }
        return sum / Double(v.count - 1)
    }

    private func p90(_ v: [Double]) -> Double {
        if v.isEmpty { return .nan }
        let s = v.sorted()
        let idx = min(max(Int(ceil(0.9 * Double(s.count))) - 1, 0), s.count - 1)
        return s[idx]
    }

    /// One small request on a kept-alive connection; time in ms including the reply, or -1.
    private func probe() async -> Double {
        guard let url = URL(string: speedHost + "/__down?bytes=0") else { return -1 }
        let t0 = DispatchTime.now().uptimeNanoseconds
        var r = URLRequest(url: url)
        r.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        r.timeoutInterval = 3
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            _ = try await probeSession.data(for: r)
            return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        } catch {
            return -1
        }
    }

    private func dnsQuery(_ id: Int) -> Data {
        var d = Data()
        d.append(UInt8((id >> 8) & 255)); d.append(UInt8(id & 255))
        d.append(1); d.append(0)
        d.append(0); d.append(1)
        for _ in 0..<6 { d.append(0) }
        for label in ["cloudflare", "com"] {
            d.append(UInt8(label.utf8.count))
            d.append(contentsOf: Array(label.utf8))
        }
        d.append(0); d.append(0); d.append(1); d.append(0); d.append(1)
        return d
    }

    /// Packet loss: small UDP packets (DNS queries to 1.1.1.1) that never get an answer. NaN if UDP seems blocked.
    private func udpLoss() async -> Double {
        let total = 40
        guard let port = NWEndpoint.Port(rawValue: 53) else { return .nan }
        let conn = NWConnection(host: NWEndpoint.Host("1.1.1.1"), port: port, using: .udp)
        let ids = IDSet()
        let ready = IDSet()
        conn.stateUpdateHandler = { st in
            if case .ready = st { ready.add(1) }
            if case .failed = st { ready.add(2) }
        }
        conn.start(queue: DispatchQueue(label: "pu.speed.udp"))
        func loop() {
            conn.receiveMessage { data, _, _, err in
                if let d = data, d.count >= 2 { ids.add((Int(d[0]) << 8) | Int(d[1])) }
                if err == nil { loop() }
            }
        }
        var waited = 0
        while !ready.has(1) && !ready.has(2) && waited < 30 {
            await sleepMs(100)
            waited += 1
        }
        if !ready.has(1) { conn.cancel(); return .nan }
        loop()
        var lost = 0
        for i in 0..<total {
            if flag.isSet || Task.isCancelled { conn.cancel(); return .nan }
            conn.send(content: dnsQuery(i), completion: .contentProcessed({ _ in }))
            var got = false
            var elapsed = 0
            while elapsed < 800 {
                if ids.has(i) { got = true; break }
                await sleepMs(10)
                elapsed += 10
            }
            if !got { lost += 1 }
            await sleepMs(40)
        }
        conn.cancel()
        return lost == total ? .nan : Double(lost) * 100 / Double(total)
    }

    private struct Phase {
        var value: Double
        var samples: [Double]
        var lat: Double
        var jit: Double
    }

    /// Runs the transfer for a few seconds while sampling the speed and, on the side, the latency under load.
    private func transfer(down: Bool) async -> Phase {
        let t = SpeedTransfer(down: down, streams: streams)
        let lats = LockedList()
        t.start()
        let prober = Task.detached { [self] in
            while !t.isStopped && !self.flag.isSet {
                let p = await self.probe()
                if p >= 0 { lats.add(p) }
                await self.sleepMs(120)
            }
        }
        let cap = down ? downCap : upCap
        let t0 = DispatchTime.now().uptimeNanoseconds
        var lastB: Int64 = 0
        var lastT = t0
        var samples: [Double] = []
        while !flag.isSet {
            await sleepMs(intervalMs)
            let now = DispatchTime.now().uptimeNanoseconds
            let b = t.bytes
            let secs = Double(now - lastT) / 1e9
            let mbps = Double(b - lastB) * 8 / 1e6 / max(secs, 0.001)
            lastB = b
            lastT = now
            if samples.isEmpty && b == 0 {
                if Double(now - t0) / 1e9 > 6 { break } else { continue }
            }
            samples.append(mbps)
            let recent = samples.suffix(3)
            let cur = recent.reduce(0, +) / Double(recent.count)
            cb.sample(down, samples, cur)
            if Double(now - t0) / 1e9 >= durationSec || b >= cap { break }
        }
        t.stop()
        prober.cancel()
        let l = lats.all
        return Phase(value: p90(samples), samples: samples, lat: median(l), jit: jitterOf(l))
    }

    private func run() async {
        var lat = Double.nan
        var jit = Double.nan
        var down = Phase(value: .nan, samples: [], lat: .nan, jit: .nan)
        var up = Phase(value: .nan, samples: [], lat: .nan, jit: .nan)
        var error: String? = nil
        let lossBox = LossBox()
        cb.phase("Measuring latency…")
        let lossTask = Task.detached { [self] in
            let v = await self.udpLoss()
            lossBox.finish(v)
            self.cb.loss(v)
        }
        _ = await probe()
        var s: [Double] = []
        for _ in 0..<20 {
            if flag.isSet { break }
            let p = await probe()
            if p >= 0 { s.append(p) }
            await sleepMs(80)
        }
        if s.isEmpty && !flag.isSet {
            error = "Can't reach speed.cloudflare.com. Check your connection."
        } else if !s.isEmpty {
            lat = median(s)
            jit = jitterOf(s)
            cb.latency(lat, jit)
        }
        var w = 0
        while !lossBox.done && w < 60 && !flag.isSet {
            await sleepMs(100)
            w += 1
        }
        if error == nil && !flag.isSet {
            cb.phase("Testing download…")
            down = await transfer(down: true)
            cb.phaseDone(true, down.value, down.samples)
            cb.loaded(true, down.lat, down.jit)
            if down.samples.isEmpty && !flag.isSet { error = "Download test failed." }
        }
        if error == nil && !flag.isSet {
            cb.phase("Testing upload…")
            up = await transfer(down: false)
            cb.phaseDone(false, up.value, up.samples)
            cb.loaded(false, up.lat, up.jit)
            if up.samples.isEmpty && !flag.isSet { error = "Upload test failed." }
        }
        lossTask.cancel()
        let res = SpeedResult(time: Date().timeIntervalSince1970, down: down.value, up: up.value, latency: lat, jitter: jit,
                              loss: lossBox.value, ldl: down.lat, ldj: down.jit, lul: up.lat, luj: up.jit,
                              dS: down.samples, uS: up.samples)
        cb.finished(res, !flag.isSet && error == nil, error)
    }
}
