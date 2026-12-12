import SwiftUI
import UIKit

// The Torrent page palette and building blocks, copied from the Android TorrentTheme ("TT").
// The page follows the system light/dark setting, like the Android one.

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

enum TT {
    static func dyn(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
    }
    static let bg = dyn(0x0F0F10, 0xFBFBFA)
    static let surface = dyn(0x1A1A1D, 0xF2F2F0)
    static let surfaceHi = dyn(0x232327, 0xFFFFFF)
    static let line = dyn(0x29292D, 0xE8E8E5)
    static let track = dyn(0x2C2C31, 0xE4E4E0)
    static let text = dyn(0xEDEDEE, 0x161616)
    static let sub = dyn(0x9B9BA3, 0x6A6A66)
    static let faint = dyn(0x5E5E66, 0xA8A8A3)
    static let accent = dyn(0x8AA9FF, 0x2B59E6)
    static let accentSoft = dyn(0x1F2740, 0xE4EBFD)
    static let onAccent = dyn(0x0C1226, 0xFFFFFF)
    static let danger = dyn(0xFF6B63, 0xD6362B)
    static let green = Color(red: 0x2E / 255, green: 0xCC / 255, blue: 0x71 / 255)

    /// The scheme the phone is really set to (the rest of the app forces dark).
    @MainActor static var systemScheme: ColorScheme {
        UIScreen.main.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    // ----- formatting -----
    static func size(_ b: Int64) -> String {
        if b < 0 { return "0 B" }
        let u = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(b); var i = 0
        while v >= 1024 && i < u.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(b) B" : String(format: "%.1f %@", v, u[i])
    }
    static func speed(_ bps: Int64) -> String { size(bps) + "/s" }
    static func eta(_ s: Int64) -> String {
        if s < 0 { return "\u{221E}" }
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60, sec = s % 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(sec)s" }
        return "\(sec)s"
    }
    static func duration(_ s: Int64) -> String {
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return "\(h)h \(m)m \(sec)s" }
        if m > 0 { return "\(m)m \(sec)s" }
        return "\(sec)s"
    }
    static func pct(_ f: Float) -> String { String(format: "%.1f%%", Double(f) * 100) }
    private static let df: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMM d, yyyy h:mm:ss a"; return f
    }()
    static func date(_ ms: Int64) -> String { ms <= 0 ? "-" : df.string(from: Date(timeIntervalSince1970: Double(ms) / 1000)) }
}

// ----- building blocks -----

/// A thin rounded progress line (value 0...1).
struct TMeter: View {
    var value: Double
    var fill: Color = TT.accent
    var height: CGFloat = 4
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(TT.track)
                Capsule().fill(fill).frame(width: max(0, min(1, value)) * g.size.width)
            }
        }
        .frame(height: height)
        .padding(.vertical, 6)
    }
}

struct TDivider: View {
    var body: some View { Rectangle().fill(TT.line).frame(height: 1) }
}

struct TCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TT.surface, in: RoundedRectangle(cornerRadius: 16))
            .padding(.bottom, 12)
    }
}

struct TChip: View {
    let text: String
    let selected: Bool
    var bg: Color = .clear
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(selected ? TT.accent : TT.sub)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(selected ? TT.accentSoft : bg, in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain)
    }
}

struct TFilledButton: View {
    let text: String
    var tonal = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 15, weight: .medium))
                .foregroundStyle(tonal ? TT.accent : TT.onAccent)
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(tonal ? TT.accentSoft : TT.accent, in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain)
    }
}

/// The Android switch: thumb ON_ACCENT / FAINT, track ACCENT / TRACK.
struct TToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? TT.accent : TT.track).frame(width: 50, height: 30)
                Circle().fill(configuration.isOn ? TT.onAccent : TT.faint).frame(width: 22, height: 22).padding(4)
            }
            .animation(.easeOut(duration: 0.15), value: configuration.isOn)
        }.buttonStyle(.plain)
    }
}

struct TToggle: View {
    @Binding var isOn: Bool
    var body: some View { Toggle("", isOn: $isOn).labelsHidden().toggleStyle(TToggleStyle()) }
}

struct TIconButton: View {
    let system: String
    var tint: Color = TT.text
    var size: CGFloat = 20
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: size, weight: .regular)).foregroundStyle(tint)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct TTitle: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 30, weight: .light)).foregroundStyle(TT.text) }
}
