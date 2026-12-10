import SwiftUI

struct Tile: Identifiable {
    let id: AppSection
    let subtitle: String
    let color: Color
}

/// Places one card on the rotating cylinder. Animatable, so the card follows the circle while it snaps
/// (animating only the final x/y would make it slide in a straight line).
struct CylinderLayout: ViewModifier, Animatable {
    var rot: Double
    let index: Int
    let count: Int
    let radius: CGFloat

    var animatableData: Double {
        get { rot }
        set { rot = newValue }
    }

    static func normalized(_ a: Double) -> Double {
        ((a + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180
    }

    func body(content: Content) -> some View {
        let a = Double(index) * 360 / Double(count) + rot
        let n = CylinderLayout.normalized(a)
        let rad = a * .pi / 180
        let z = cos(rad)                                   // 1 = front, -1 = back
        let face = n > 90 ? 180 - n : (n < -90 ? -180 - n : n)
        let depth = (z + 1) / 2
        return content
            .rotation3DEffect(.degrees(face * 0.8), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
            .scaleEffect(0.62 + 0.38 * depth)
            .brightness(-0.45 * (1 - depth))
            .opacity(0.35 + 0.65 * depth)
            .offset(x: CGFloat(sin(rad)) * radius, y: CGFloat(-z) * -14)
            .zIndex(z)
    }
}

struct HomeView: View {
    @Binding var selection: AppSection?
    @EnvironmentObject var battery: BatteryStore

    private let tiles: [Tile] = [
        Tile(id: .battery, subtitle: "Health & charging", color: Color(hex: 0x34D399)),
        Tile(id: .network, subtitle: "Speed & data", color: Color(hex: 0x00D4FF)),
        Tile(id: .pets, subtitle: "Companions", color: Color(hex: 0xFB923C)),
        Tile(id: .music, subtitle: "Your library", color: Color(hex: 0xFF6B9D)),
        Tile(id: .video, subtitle: "Your videos", color: Color(hex: 0x38BDF8)),
        Tile(id: .settings, subtitle: "Options & about", color: Color(hex: 0x94A3B8)),
    ]

    @State private var rot: Double = 0
    @State private var dragBase: Double?
    @State private var resumeAt = Date.distantPast
    private let ticker = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()

    private var step: Double { 360 / Double(tiles.count) }

    var body: some View {
        GeometryReader { geo in
            let cardW = min(geo.size.width * 0.27, 260)
            let radius = min(geo.size.width * 0.36, 480)
            ZStack {
                ForEach(Array(tiles.enumerated()), id: \.element.id) { i, tile in
                    card(tile, size: cardW)
                        .modifier(CylinderLayout(rot: rot, index: i, count: tiles.count, radius: radius))
                        .onTapGesture { tap(i) }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(drag)
            .overlay(alignment: .top) { header.padding(.top, 20) }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("probably useless")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(ticker) { _ in
            guard dragBase == nil, Date() > resumeAt else { return }
            rot -= 14.0 / 60.0           // slow drift, 14° per second like the Android version
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: battery.plugged ? "bolt.fill" : "battery.75percent")
                .foregroundStyle(Theme.batteryColor(battery.level))
            Text(battery.level >= 0 ? "\(battery.level)% • \(battery.statusText)" : "Battery n/a")
                .foregroundStyle(Theme.sub)
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
    }

    private func card(_ tile: Tile, size: CGFloat) -> some View {
        VStack(spacing: 10) {
            Image(systemName: tile.id.icon)
                .font(.system(size: size * 0.32, weight: .semibold))
                .foregroundStyle(tile.color)
            Text(tile.id.rawValue)
                .font(.title3.weight(.bold))
                .foregroundStyle(Theme.text)
            Text(tile.subtitle)
                .font(.footnote)
                .foregroundStyle(Theme.sub)
        }
        .frame(width: size, height: size)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [tile.color.opacity(0.28), Theme.card],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(tile.color.opacity(0.5), lineWidth: 1))
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { v in
                if dragBase == nil { dragBase = rot }
                rot = (dragBase ?? rot) + Double(v.translation.width) * 0.25
            }
            .onEnded { v in
                let base = dragBase ?? rot
                let predicted = base + Double(v.predictedEndTranslation.width) * 0.25 * 0.6
                let target = (predicted / step).rounded() * step
                withAnimation(.spring(response: 0.7, dampingFraction: 0.82)) { rot = target }
                dragBase = nil
                resumeAt = Date().addingTimeInterval(2)
            }
    }

    private func tap(_ i: Int) {
        let n = CylinderLayout.normalized(Double(i) * step + rot)
        if abs(n) < step / 2 {
            selection = tiles[i].id                       // front tile: open it
        } else {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.82)) { rot -= n }   // others: rotate to front
            resumeAt = Date().addingTimeInterval(2)
        }
    }
}
