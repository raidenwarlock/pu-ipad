import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

/// Same dark palette as the Android app.
enum Theme {
    static let bg = Color(hex: 0x09090B)
    static let card = Color(hex: 0x131316)
    static let stroke = Color(hex: 0x27272A)
    static let text = Color(hex: 0xF4F4F5)
    static let sub = Color(hex: 0xA1A1AA)
    static let emerald = Color(hex: 0x34D399)
    static let blue = Color(hex: 0x4DA3FF)

    /// Red when low, green when full (same steps as the Android gauge).
    static func batteryColor(_ level: Int) -> Color {
        switch level {
        case ..<16: return Color(hex: 0xEF4444)
        case ..<31: return Color(hex: 0xFB923C)
        case ..<51: return Color(hex: 0xFACC15)
        case ..<71: return Color(hex: 0xA3E635)
        case ..<91: return Color(hex: 0x4ADE80)
        default: return Color(hex: 0x34D399)
        }
    }
}

struct CardBox<Content: View>: View {
    let title: String?
    let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title).font(.headline).foregroundStyle(Theme.text)
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }
}

struct KVRow: View {
    let key: String
    let value: String
    init(_ key: String, _ value: String) { self.key = key; self.value = value }
    var body: some View {
        HStack {
            Text(key).foregroundStyle(Theme.sub)
            Spacer()
            Text(value).fontWeight(.semibold).foregroundStyle(Theme.text)
        }
        .font(.callout)
    }
}

enum Fmt {
    static func dur(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        if m < 1 { return "<1m" }
        if m < 60 { return "\(m)m" }
        return "\(m / 60)h \(m % 60)m"
    }
    static func hour(_ h: Int) -> String {
        "\(h % 12 == 0 ? 12 : h % 12) \(h < 12 ? "AM" : "PM")"
    }
}
