import SwiftUI
import Network
import CoreTelephony
import CFNetwork
import Darwin

// MARK: - formatting

enum NetFmt {
    static func bytes(_ b: Double) -> String {
        if b < 1024 { return String(format: "%.0f B", b) }
        if b < 1024 * 1024 { return String(format: "%.1f KB", b / 1024) }
        if b < 1024 * 1024 * 1024 { return String(format: "%.1f MB", b / 1048576) }
        return String(format: "%.2f GB", b / 1073741824)
    }

    /// Speeds span a huge range, so the dial is logarithmic: 0 ... 1000 Mbps.
    static func speedFraction(_ mbps: Double) -> Double {
        min(max(log(1 + max(mbps, 0)) / log(1001), 0), 1)
    }

    static func speedText(_ mbps: Double) -> String {
        if mbps >= 100 { return String(format: "%.0f", mbps) }
        if mbps >= 1 { return String(format: "%.1f", mbps) }
        if mbps > 0.005 { return String(format: "%.2f", mbps) }
        return "0"
    }

    static func rate(_ bps: Double) -> String {
        let mbps = bps * 8 / 1_000_000
        if bps >= 1024 * 1024 { return String(format: "%.2f MB/s  (%.0f Mbps)", bps / 1048576, mbps) }
        return String(format: "%.0f KB/s", bps / 1024)
    }
}

// MARK: - interface counters (iPadOS has no per-app numbers, but the interface byte counters work for the whole iPad)

enum NetCounters {
    /// 32-bit counters per interface that matter: Wi-Fi / Ethernet (en*) and mobile data (pdp_ip*).
    static func read() -> [String: (rx: UInt32, tx: UInt32)] {
        var out: [String: (rx: UInt32, tx: UInt32)] = [:]
        var ifap: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cur {
            let ifa = p.pointee
            cur = ifa.ifa_next
            guard let addr = ifa.ifa_addr, Int32(addr.pointee.sa_family) == AF_LINK, let data = ifa.ifa_data else { continue }
            let name = String(cString: ifa.ifa_name)
            if !(name.hasPrefix("en") || name.hasPrefix("pdp_ip")) { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            out[name] = (rx: d.ifi_ibytes, tx: d.ifi_obytes)
        }
        return out
    }

    static func mtu(of name: String) -> Int? {
        var ifap: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&ifap) == 0, let first = ifap else { return nil }
        defer { freeifaddrs(ifap) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cur {
            let ifa = p.pointee
            cur = ifa.ifa_next
            guard let addr = ifa.ifa_addr, Int32(addr.pointee.sa_family) == AF_LINK, let data = ifa.ifa_data else { continue }
            if String(cString: ifa.ifa_name) == name {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                return Int(d.ifi_mtu)
            }
        }
        return nil
    }

    /// (ipv4 addresses, ipv6 addresses without link-local) of one interface.
    static func addresses(of name: String) -> (v4: [String], v6: [String]) {
        var v4: [String] = []
        var v6: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&ifap) == 0, let first = ifap else { return (v4, v6) }
        defer { freeifaddrs(ifap) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cur {
            let ifa = p.pointee
            cur = ifa.ifa_next
            guard let addr = ifa.ifa_addr else { continue }
            if String(cString: ifa.ifa_name) != name { continue }
            let fam = Int32(addr.pointee.sa_family)
            if fam != AF_INET && fam != AF_INET6 { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(addr.pointee.sa_len)
            if getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                var ip = String(cString: host)
                if let pct = ip.firstIndex(of: "%") { ip = String(ip[ip.startIndex..<pct]) }
                if fam == AF_INET { v4.append(ip) } else if !ip.lowercased().hasPrefix("fe80") { v6.append(ip) }
            }
        }
        return (v4, v6)
    }

    static func bootTime() -> Double {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        if sysctl(&mib, 2, &tv, &size, nil, 0) == 0 { return Double(tv.tv_sec) }
        return 0
    }

    static func vpnActive() -> Bool {
        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = raw["__SCOPED__"] as? [String: Any] else { return false }
        for k in scoped.keys {
            if k.contains("tap") || k.contains("tun") || k.contains("ppp") || k.contains("ipsec") { return true }
        }
        return false
    }

    static func radioName() -> String? {
        let info = CTTelephonyNetworkInfo()
        guard let dict = info.serviceCurrentRadioAccessTechnology, let t = dict.values.first else { return nil }
        switch t {
        case "CTRadioAccessTechnologyNR", "CTRadioAccessTechnologyNRNSA": return "5G"
        case "CTRadioAccessTechnologyLTE": return "4G LTE"
        case "CTRadioAccessTechnologyWCDMA", "CTRadioAccessTechnologyHSDPA", "CTRadioAccessTechnologyHSUPA",
             "CTRadioAccessTechnologyeHRPD", "CTRadioAccessTechnologyCDMAEVDORev0",
             "CTRadioAccessTechnologyCDMAEVDORevA", "CTRadioAccessTechnologyCDMAEVDORevB": return "3G"
        case "CTRadioAccessTechnologyEdge", "CTRadioAccessTechnologyGPRS", "CTRadioAccessTechnologyCDMA1x": return "2G"
        default: return "Other"
        }
    }
}

// MARK: - the path monitor (kept as the app-wide NetworkStore)

final class NetworkStore: ObservableObject {
    @Published var online = true
    @Published var kind = "Unknown"
    @Published var expensive = false
    @Published var constrained = false
    @Published var status: NWPath.Status = .requiresConnection
    @Published var interfaceName: String? = nil
    @Published var interfaceNames: [String] = []
    @Published var gateways: [String] = []
    @Published var isWifi = false
    @Published var isCellular = false
    @Published var isWired = false

    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] p in
            DispatchQueue.main.async { self?.apply(p) }
        }
        monitor.start(queue: DispatchQueue(label: "pu.net.monitor"))
    }

    deinit { monitor.cancel() }

    private func apply(_ p: NWPath) {
        status = p.status
        online = p.status == .satisfied
        expensive = p.isExpensive
        constrained = p.isConstrained
        isWifi = p.usesInterfaceType(.wifi)
        isCellular = p.usesInterfaceType(.cellular)
        isWired = p.usesInterfaceType(.wiredEthernet)
        if !online { kind = "Offline" }
        else if isWifi { kind = "Wi-Fi" }
        else if isCellular { kind = "Mobile data" }
        else if isWired { kind = "Ethernet" }
        else { kind = "Other" }
        interfaceNames = p.availableInterfaces.map { $0.name }
        interfaceName = p.availableInterfaces.first?.name
        var gws: [String] = []
        for g in p.gateways {
            if case let .hostPort(host, _) = g {
                var s = "\(host)"
                if let pct = s.firstIndex(of: "%") { s = String(s[s.startIndex..<pct]) }
                if !gws.contains(s) { gws.append(s) }
            }
        }
        gateways = gws
    }
}

// MARK: - data usage (counted from the interface counters while the app is used)

final class UsageTracker {
    private let d = UserDefaults.standard
    private let daysKey = "net.usage.days"
    private let lastKey = "net.usage.last"
    private let bootKey = "net.usage.boot"

    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let labelFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        return f
    }()

    func update() {
        let snap = NetCounters.read()
        let boot = NetCounters.bootTime()
        let storedBoot = d.double(forKey: bootKey)
        let last = (d.dictionary(forKey: lastKey) as? [String: [Double]]) ?? [:]
        let sameBoot = storedBoot > 0 && abs(storedBoot - boot) < 15
        var addWifi = 0.0
        var addCell = 0.0
        var newLast: [String: [Double]] = [:]
        for (name, v) in snap {
            newLast[name] = [Double(v.rx), Double(v.tx)]
            let cell = name.hasPrefix("pdp_ip")
            var delta = 0.0
            if storedBoot <= 0 {
                delta = 0                                   // first run: just take a baseline
            } else if sameBoot, let p = last[name], p.count == 2 {
                let drx = Double(v.rx &- UInt32(truncatingIfNeeded: Int64(p[0])))
                let dtx = Double(v.tx &- UInt32(truncatingIfNeeded: Int64(p[1])))
                delta = drx + dtx
            } else {
                delta = Double(v.rx) + Double(v.tx)         // counters restarted at the last reboot
            }
            if cell { addCell += delta } else { addWifi += delta }
        }
        d.set(newLast, forKey: lastKey)
        d.set(boot, forKey: bootKey)
        if addWifi > 0 || addCell > 0 {
            var days = (d.dictionary(forKey: daysKey) as? [String: [Double]]) ?? [:]
            let key = Self.dayFmt.string(from: Date())
            var cur = days[key] ?? [0, 0]
            if cur.count < 2 { cur = [0, 0] }
            cur[0] += addWifi
            cur[1] += addCell
            days[key] = cur
            if days.count > 45 {
                for k in days.keys.sorted().prefix(days.count - 45) { days.removeValue(forKey: k) }
            }
            d.set(days, forKey: daysKey)
        }
    }

    /// (label, "Wi-Fi X  ·  Mobile Y") lines: today, this month, yesterday and five earlier days.
    func lines() -> [(String, String)] {
        let days = (d.dictionary(forKey: daysKey) as? [String: [Double]]) ?? [:]
        func fmt(_ v: [Double]?) -> String {
            let w = v?.first ?? 0
            let m = (v != nil && v!.count > 1) ? v![1] : 0
            return "Wi-Fi \(NetFmt.bytes(w))  ·  Mobile \(NetFmt.bytes(m))"
        }
        var out: [(String, String)] = []
        let cal = Calendar.current
        let now = Date()
        out.append(("Today", fmt(days[Self.dayFmt.string(from: now)])))
        let monthPrefix = String(Self.dayFmt.string(from: now).prefix(7))
        var mw = 0.0, mm = 0.0
        for (k, v) in days where k.hasPrefix(monthPrefix) && v.count > 1 { mw += v[0]; mm += v[1] }
        out.append(("This month", fmt([mw, mm])))
        for i in 1...6 {
            guard let day = cal.date(byAdding: .day, value: -i, to: now) else { continue }
            let label = i == 1 ? "Yesterday" : Self.labelFmt.string(from: day)
            out.append((label, fmt(days[Self.dayFmt.string(from: day)])))
        }
        return out
    }
}
