import SwiftUI
import Network
import Darwin

// MARK: - combine connections (Wi-Fi + mobile data + Ethernet) for this app's own downloads

/// One internet connection the iPad can use right now.
struct NetLink: Identifiable, Equatable {
    let type: NWInterface.InterfaceType
    var ifName: String
    var usable: Bool
    var latencyMs: Int? = nil
    var id: String { String(describing: type) }

    var title: String {
        switch type {
        case .wifi: return "Wi-Fi"
        case .cellular: return "Mobile data"
        case .wiredEthernet: return "Ethernet"
        default: return "Other"
        }
    }
    var symbol: String {
        switch type {
        case .wifi: return "wifi"
        case .cellular: return "antenna.radiowaves.left.and.right"
        case .wiredEthernet: return "cable.connector"
        default: return "network"
        }
    }
}

/// Bytes counted by iPadOS for each network interface.
enum IfCounters {
    static func read() -> [String: (rx: UInt32, tx: UInt32)] {
        var out: [String: (rx: UInt32, tx: UInt32)] = [:]
        var head: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&head) == 0, let first = head else { return out }
        defer { freeifaddrs(head) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cur {
            let a: ifaddrs = p.pointee
            if let sa = a.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK), let data = a.ifa_data {
                let d: if_data = data.assumingMemoryBound(to: if_data.self).pointee
                out[String(cString: a.ifa_name)] = (rx: d.ifi_ibytes, tx: d.ifi_obytes)
            }
            cur = a.ifa_next
        }
        return out
    }
}

@MainActor
final class NetCombine: ObservableObject {
    static let shared = NetCombine()
    private static let enabledKey = "net_combine"
    private static let activeKey = "net_combine_active"

    /// The interface names the torrent engine should use, "" when combining is off or only one link exists.
    /// Safe to call from any thread.
    nonisolated static func torrentInterfaces() -> String {
        guard UserDefaults.standard.bool(forKey: enabledKey) else { return "" }
        return UserDefaults.standard.string(forKey: activeKey) ?? ""
    }

    @Published private(set) var enabled: Bool
    @Published private(set) var links: [NetLink] = []
    @Published private(set) var probing = false
    /// Bytes moved through each interface since this page was opened (or since combining was switched on).
    @Published private(set) var moved: [String: (rx: UInt64, tx: UInt64)] = [:]

    private var monitors: [NWPathMonitor] = []
    private var keepers: [String: NWConnection] = [:]
    private var last: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var counterTask: Task<Void, Never>?
    private var started = false

    private init() {
        enabled = UserDefaults.standard.bool(forKey: NetCombine.enabledKey)
    }

    var usableLinks: [NetLink] { links.filter { $0.usable } }

    func start() {
        guard !started else { return }
        started = true
        let types: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet]
        links = types.map { NetLink(type: $0, ifName: "", usable: false) }
        for t in types {
            let m = NWPathMonitor(requiredInterfaceType: t)
            m.pathUpdateHandler = { [weak self] path in
                let name: String = path.availableInterfaces.first(where: { $0.type == t })?.name ?? ""
                let ok: Bool = path.status == .satisfied && !name.isEmpty
                Task { @MainActor in self?.update(t, name: name, usable: ok) }
            }
            m.start(queue: DispatchQueue(label: "pu.combine.\(t)"))
            monitors.append(m)
        }
        counterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.pollCounters()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: NetCombine.enabledKey)
        moved = [:]
        refreshActive()
    }

    private func update(_ t: NWInterface.InterfaceType, name: String, usable: Bool) {
        guard let i = links.firstIndex(where: { $0.type == t }) else { return }
        if links[i].ifName == name && links[i].usable == usable { return }
        links[i].ifName = name
        links[i].usable = usable
        if !usable { links[i].latencyMs = nil }
        refreshActive()
    }

    /// Keeps the list the torrent engine uses up to date, and a small idle connection open on each extra link
    /// so iPadOS keeps that radio or adapter up while Wi-Fi is the main connection.
    private func refreshActive() {
        let names: [String] = usableLinks.map { $0.ifName }
        let value: String = (enabled && names.count >= 2) ? names.joined(separator: ",") : ""
        let old: String = UserDefaults.standard.string(forKey: NetCombine.activeKey) ?? ""
        UserDefaults.standard.set(value, forKey: NetCombine.activeKey)

        var wanted = Set<String>()
        if enabled { for l in usableLinks { wanted.insert(l.id) } }
        for (k, c) in keepers where !wanted.contains(k) { c.cancel(); keepers[k] = nil }
        if enabled {
            for l in usableLinks where keepers[l.id] == nil { openKeeper(l) }
        }
        if old != value { TorrentEngine.shared.applySettings() }
    }

    private func openKeeper(_ l: NetLink) {
        let params = NWParameters.tcp
        params.requiredInterfaceType = l.type
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 30
        }
        let c = NWConnection(host: "1.1.1.1", port: 443, using: params)
        let key: String = l.id
        c.stateUpdateHandler = { [weak self] st in
            switch st {
            case .failed, .cancelled:
                Task { @MainActor in
                    guard let self else { return }
                    if self.keepers[key] === c { self.keepers[key] = nil }
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    if self.enabled, let again = self.links.first(where: { $0.id == key && $0.usable }), self.keepers[key] == nil {
                        self.openKeeper(again)
                    }
                }
            default: break
            }
        }
        keepers[key] = c
        c.start(queue: DispatchQueue(label: "pu.combine.keep.\(key)"))
    }

    private func pollCounters() {
        let now = IfCounters.read()
        defer { last = now }
        guard enabled, !last.isEmpty else { return }
        for l in usableLinks {
            guard let a = last[l.ifName], let b = now[l.ifName] else { continue }
            var cur = moved[l.ifName] ?? (rx: 0, tx: 0)
            cur.rx += UInt64(b.rx &- a.rx)
            cur.tx += UInt64(b.tx &- a.tx)
            moved[l.ifName] = cur
        }
    }

    // MARK: latency of each link

    func test() {
        guard !probing else { return }
        probing = true
        let current = usableLinks
        Task { @MainActor in
            for l in current {
                let ms: Int? = await NetCombine.probe(l.type)
                if let i = links.firstIndex(where: { $0.id == l.id }) { links[i].latencyMs = ms }
            }
            probing = false
        }
    }

    /// Time for a TCP connection to open over exactly this kind of link (best of 3), in ms.
    nonisolated private static func probe(_ type: NWInterface.InterfaceType) async -> Int? {
        var best: Int? = nil
        for _ in 0..<3 {
            let ms: Int? = await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
                let params = NWParameters.tcp
                params.requiredInterfaceType = type
                let c = NWConnection(host: "1.1.1.1", port: 443, using: params)
                let t0 = DispatchTime.now()
                let gate = NSLock()
                var done = false
                func finish(_ v: Int?) {
                    gate.lock(); defer { gate.unlock() }
                    if done { return }
                    done = true
                    c.cancel()
                    cont.resume(returning: v)
                }
                c.stateUpdateHandler = { st in
                    switch st {
                    case .ready:
                        finish(Int(Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000))
                    case .failed, .cancelled:
                        finish(nil)
                    default: break
                    }
                }
                c.start(queue: DispatchQueue(label: "pu.combine.probe"))
                DispatchQueue.global().asyncAfter(deadline: .now() + 4) { finish(nil) }
            }
            if let v = ms { best = min(best ?? v, v) }
        }
        return best
    }
}

// MARK: - the card

struct CombineCard: View {
    @ObservedObject private var combine = NetCombine.shared

    private func bytes(_ n: UInt64) -> String {
        let u = ["B", "KB", "MB", "GB"]
        var v = Double(n), i = 0
        while v >= 1000, i < u.count - 1 { v /= 1000; i += 1 }
        return i == 0 ? "\(n) B" : String(format: "%.1f %@", v, u[i])
    }

    var body: some View {
        let usable: Int = combine.usableLinks.count
        PUCard {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Combine connections").font(.system(size: 16, weight: .bold)).foregroundStyle(PU.text)
                    Text("Use Wi-Fi, mobile data and Ethernet together for torrents in this app.")
                        .font(.system(size: 12)).foregroundStyle(PU.sub)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { combine.enabled }, set: { combine.setEnabled($0) }))
                    .labelsHidden().tint(PU.blue)
            }

            VStack(spacing: 0) {
                ForEach(combine.links) { l in
                    HStack(spacing: 12) {
                        Image(systemName: l.symbol).font(.system(size: 15)).foregroundStyle(l.usable ? PU.blueLight : PU.sub.opacity(0.5))
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(l.usable ? PU.text : PU.sub)
                            Text(l.usable ? (combine.enabled ? "In use" : "Ready") : "Not connected")
                                .font(.system(size: 11)).foregroundStyle(PU.sub)
                        }
                        Spacer(minLength: 8)
                        if combine.enabled, l.usable, let m = combine.moved[l.ifName] {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("↓ \(bytes(m.rx))").font(.system(size: 12, weight: .semibold)).foregroundStyle(PU.text)
                                Text("↑ \(bytes(m.tx))").font(.system(size: 11)).foregroundStyle(PU.sub)
                            }
                        }
                        Text(l.latencyMs.map { "\($0) ms" } ?? "--")
                            .font(.system(size: 13, weight: .bold)).foregroundStyle(PU.text)
                            .frame(minWidth: 52, alignment: .trailing)
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(.top, 10)

            HStack {
                Button { combine.test() } label: {
                    HStack(spacing: 6) {
                        if combine.probing { ProgressView().scaleEffect(0.7).tint(.white) }
                        Text(combine.probing ? "Testing…" : "Test connections").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 34)
                    .background(PU.blue.opacity(0.85), in: Capsule())
                }
                .buttonStyle(.plain).disabled(combine.probing)
                Spacer()
            }
            .padding(.top, 6)

            Group {
                if combine.enabled && usable < 2 {
                    Text("Only one connection is available right now, so there is nothing to combine yet. Turn on mobile data for this app, or plug in a USB-C Ethernet adapter.")
                } else if combine.enabled {
                    Text("Torrents now connect to peers through every connection above. The totals show what each one carried.")
                } else {
                    Text("Switch this on to spread torrent traffic over every connection.")
                }
            }
            .font(.system(size: 12)).foregroundStyle(PU.sub).padding(.top, 10)

            Text("This only affects this app's own downloads. Other apps and games can't be combined, and it doesn't lower ping: iPadOS only lets a VPN app do that, and that needs a paid developer account and a server.")
                .font(.system(size: 11)).foregroundStyle(PU.sub.opacity(0.8)).padding(.top, 6)
        }
        .onAppear { combine.start(); combine.test() }
    }
}
