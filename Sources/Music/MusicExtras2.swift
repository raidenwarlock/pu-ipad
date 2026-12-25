import SwiftUI
import MediaPlayer

// From Uiverse.io by Codecite - https://uiverse.io/Codecite/mean-puma-17
// MIT License, Copyright (c) Codecite ( Codecite)
struct PumaLoader: View {
    var size: CGFloat = 150
    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 5) / 5
            let turn = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.17, y: 0.49), endControlPoint: UnitPoint(x: 0.96, y: 0.79)).value(at: t) * 360
            ZStack {
                ForEach(1...6, id: \.self) { k in
                    Circle().inset(by: 2.5).trim(from: 0.625, to: 0.875).stroke(Color.ink, lineWidth: max(5, 225 / size))     // small ones stay visible
                        .frame(width: 150 - CGFloat(k) * 9.9 - CGFloat(k - 1) * 10)
                        .rotationEffect(.degrees(turn * Double(k)))
                }
            }
            .frame(width: 150, height: 150).scaleEffect(size / 150).frame(width: size, height: size)
        }
        .accessibilityLabel("Loading")
    }
}

struct WavyCircle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in 0...180 {
            let a = Double(i) / 180 * 2 * .pi
            let rad = Double(min(r.width, r.height)) / 2 * (0.94 + 0.06 * cos(a * 8))
            let pt = CGPoint(x: r.midX + CGFloat(rad * cos(a)), y: r.midY + CGFloat(rad * sin(a)))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// The top edge fades only once the list has been scrolled.
struct ScrolledFade: ViewModifier {
    @State private var scrolled = false
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y + $0.contentInsets.top > 4 }) { _, v in scrolled = v }
                .mask(LinearGradient(stops: [.init(color: scrolled ? .clear : .black, location: 0), .init(color: .black, location: 0.07)], startPoint: .top, endPoint: .bottom))
        } else { content }
    }
}

/// Swipe up or down on the right edge. iOS only lets an app move the volume through the system slider.
struct VolumeStrip: View {
    @State private var box = VolumeBox()
    @State private var from: Float?
    var body: some View {
        Color.clear.frame(width: 36).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 8)
                .onChanged { v in
                    if from == nil { from = box.slider?.value }
                    if let f = from { box.slider?.value = min(1, max(0, f - Float(v.translation.height / 400))) }
                }
                .onEnded { _ in from = nil })
            .background(VolumeHost(box: box).frame(width: 1, height: 1).clipped().opacity(0.01).allowsHitTesting(false))
    }
}
private final class VolumeBox {
    let view = MPVolumeView()
    var slider: UISlider? { view.subviews.compactMap { $0 as? UISlider }.first }
}
private struct VolumeHost: UIViewRepresentable {
    let box: VolumeBox
    func makeUIView(context: Context) -> MPVolumeView { box.view }
    func updateUIView(_ v: MPVolumeView, context: Context) {}
}

/// Looks a song up on Deezer and returns "Song - Artist" only when the found title is already in the name.
enum OnlineNames {
    private struct Reply: Decodable {
        struct Hit: Decodable { struct Who: Decodable { let name: String }; let title_short: String; let artist: Who }
        let data: [Hit]
    }
    static func find(_ name: String, artist: String) async -> String? {
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var c = URLComponents(string: "https://api.deezer.com/search")!
        let who = artist.lowercased().contains("unknown") ? "" : artist
        c.queryItems = [URLQueryItem(name: "q", value: name + " " + who), URLQueryItem(name: "limit", value: "5")]
        guard let u = c.url, let (d, _) = try? await URLSession.shared.data(from: u),
              let r = try? JSONDecoder().decode(Reply.self, from: d) else { return nil }
        let have = norm(name + who)
        guard let h = r.data.first(where: { norm($0.title_short).count > 2 && have.contains(norm($0.title_short)) && have.contains(norm($0.artist.name)) }) else { return nil }
        return "\(h.title_short) - \(h.artist.name)"
    }
}

/// Text and icon colour: white normally, near black on the White background.
extension Color {
    static let ink = Color(UIColor { $0.userInterfaceStyle == .light ? UIColor(white: 0.08, alpha: 1) : .white })
}

/// One line that glides sideways and back when it does not fit.
struct MarqueeText: View {
    let text: String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text).fixedSize()
            GeometryReader { g in
                TimelineView(.animation) { tl in
                    let w = (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 19, weight: .semibold)]).width
                    let over = max(0, w - g.size.width)
                    let cycle = Double(over) / 30 + 3
                    let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle * 2)
                    let go = min(max((t < cycle ? t : cycle * 2 - t) - 1.5, 0) * 30, Double(over))
                    Text(text).fixedSize().offset(x: -CGFloat(go))
                }
                .frame(width: g.size.width, alignment: .leading).clipped()
            }
            .frame(height: 24)
        }
    }
}

/// Websites that showed no mixes are left alone for two minutes.
@MainActor enum EmptyMixes {
    static var seen: [String: Date] = [:]
}
