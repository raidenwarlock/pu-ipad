import SwiftUI
import UIKit

struct BatterySample: Codable {
    var t: Date
    var level: Int
    var plugged: Bool
}

struct ChargeSession: Identifiable {
    let id = UUID()
    let start: Date
    let end: Date
    let startLevel: Int
    let endLevel: Int
    let heldHigh: TimeInterval
    let ongoing: Bool
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

struct DayStat: Identifiable {
    let id = UUID()
    let dayStart: Date
    var drained = 0
    var charged = 0
    var onBattery: TimeInterval = 0
    var plugged: TimeInterval = 0
}

struct ChargePattern {
    let count: Int
    let usualHour: Int
    let avgStart: Int
    let avgEnd: Int
    let reached100Pct: Int
    let avgHeldHigh: TimeInterval
    let overnight: Int
    let ratePerHour: Double   // % per hour below 80%, 0 = unknown
}

/// Reads the iPad battery (iOS only exposes level, charging state, Low Power Mode and thermal state)
/// and remembers samples for two weeks. Samples are only taken while the app is open.
@MainActor
final class BatteryStore: ObservableObject {
    @Published var level = -1
    @Published var state: UIDevice.BatteryState = .unknown
    @Published var lowPower = false
    @Published var thermal: ProcessInfo.ThermalState = .nominal
    @Published private(set) var samples: [BatterySample] = []

    private let gap: TimeInterval = 3 * 3600
    private let keep: TimeInterval = 14 * 24 * 3600
    private var timer: Timer?
    private var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("battery_history.json")
    }

    var plugged: Bool { state == .charging || state == .full }

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        load()
        refresh()
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            UIDevice.batteryLevelDidChangeNotification,
            UIDevice.batteryStateDidChangeNotification,
            .NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
            UIApplication.didBecomeActiveNotification,
        ]
        for n in names {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        let l = UIDevice.current.batteryLevel
        level = l < 0 ? -1 : Int((l * 100).rounded())
        state = UIDevice.current.batteryState
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermal = ProcessInfo.processInfo.thermalState
        record()
        BatteryGuard.shared.check(level: level, charging: plugged)
    }

    var statusText: String {
        switch state {
        case .charging: return "Charging"
        case .full: return "Full"
        case .unplugged: return "On battery"
        default: return "Unknown"
        }
    }

    var thermalText: String {
        switch thermal {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    // MARK: history

    private func record() {
        guard level >= 0 else { return }
        let now = Date()
        let s = BatterySample(t: now, level: level, plugged: plugged)
        if let l = samples.last {
            let dt = now.timeIntervalSince(l.t)
            if dt < 20 { return }
            if l.level == s.level && l.plugged == s.plugged && dt < 600 { return }
        }
        samples.append(s)
        if samples.count % 100 == 0 { trim() }
        save()
    }

    private func trim() {
        let cutoff = Date().addingTimeInterval(-keep)
        samples = Array(samples.filter { $0.t >= cutoff }.suffix(8000))
    }

    private func load() {
        guard let data = try? Data(contentsOf: file),
              let s = try? JSONDecoder().decode([BatterySample].self, from: data) else { return }
        samples = s
        trim()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(samples) { try? data.write(to: file, options: .atomic) }
    }

    func clearHistory() {
        samples = []
        try? FileManager.default.removeItem(at: file)
        record()
    }

    // MARK: analysis

    var trackedSince: Date? { samples.first?.t }

    /// % per hour while unplugged, 0 = unknown.
    var drainPerHour: Double {
        var drop = 0.0, hours = 0.0
        for (a, b) in zip(samples, samples.dropFirst()) {
            let dt = b.t.timeIntervalSince(a.t)
            guard !a.plugged, !b.plugged, dt > 0, dt < gap else { continue }
            hours += dt / 3600
            if b.level < a.level { drop += Double(a.level - b.level) }
        }
        return hours >= 0.25 && drop > 0 ? drop / hours : 0
    }

    /// Rough time left on battery from the recent drain rate.
    var timeLeft: TimeInterval? {
        guard !plugged, level > 0, drainPerHour > 0 else { return nil }
        return Double(level) / drainPerHour * 3600
    }

    var sessions: [ChargeSession] {
        var out: [ChargeSession] = []
        var cur: [BatterySample] = []
        func make(_ c: [BatterySample], ongoing: Bool) -> ChargeSession {
            var held: TimeInterval = 0
            for (a, b) in zip(c, c.dropFirst()) where a.level >= 95 { held += b.t.timeIntervalSince(a.t) }
            return ChargeSession(start: c[0].t, end: c[c.count - 1].t, startLevel: c[0].level,
                                 endLevel: c[c.count - 1].level, heldHigh: held, ongoing: ongoing)
        }
        for s in samples {
            if let l = cur.last, s.t.timeIntervalSince(l.t) > gap {
                out.append(make(cur, ongoing: false)); cur = []
            }
            if s.plugged {
                cur.append(s)
            } else if !cur.isEmpty {
                out.append(make(cur, ongoing: false)); cur = []
            }
        }
        if !cur.isEmpty {
            out.append(make(cur, ongoing: Date().timeIntervalSince(cur[cur.count - 1].t) < 1800))
        }
        return out
    }

    var pattern: ChargePattern? {
        let done = sessions.filter { !$0.ongoing && $0.duration >= 300 }
        guard !done.isEmpty else { return nil }
        let cal = Calendar.current
        var hours = [Int: Int]()
        var overnight = 0
        for s in done {
            let h = cal.component(.hour, from: s.start)
            hours[h, default: 0] += 1
            if (h >= 21 || h <= 3) && s.duration >= 4 * 3600 { overnight += 1 }
        }
        let usual = hours.max { $0.value < $1.value }?.key ?? 0
        var gain = 0.0, time = 0.0
        for (a, b) in zip(samples, samples.dropFirst()) {
            let dt = b.t.timeIntervalSince(a.t)
            if a.plugged, b.plugged, a.level < 80, b.level > a.level, dt > 0, dt < gap {
                gain += Double(b.level - a.level); time += dt / 3600
            }
        }
        return ChargePattern(
            count: done.count,
            usualHour: usual,
            avgStart: done.map(\.startLevel).reduce(0, +) / done.count,
            avgEnd: done.map(\.endLevel).reduce(0, +) / done.count,
            reached100Pct: done.filter { $0.endLevel >= 100 }.count * 100 / done.count,
            avgHeldHigh: done.map(\.heldHigh).reduce(0, +) / Double(done.count),
            overnight: overnight,
            ratePerHour: time >= 0.1 ? gain / time : 0)
    }

    /// Last 7 days, oldest first.
    var days: [DayStat] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var stats: [DayStat] = (0..<7).reversed().compactMap { i in
            cal.date(byAdding: .day, value: -i, to: today).map { DayStat(dayStart: $0) }
        }
        for (a, b) in zip(samples, samples.dropFirst()) {
            let dt = b.t.timeIntervalSince(a.t)
            guard dt > 0, dt < gap else { continue }
            let day = cal.startOfDay(for: a.t)
            guard let i = stats.firstIndex(where: { $0.dayStart == day }) else { continue }
            if a.plugged {
                stats[i].plugged += dt
                if b.level > a.level { stats[i].charged += b.level - a.level }
            } else {
                stats[i].onBattery += dt
                if b.level < a.level { stats[i].drained += a.level - b.level }
            }
        }
        return stats
    }
}
