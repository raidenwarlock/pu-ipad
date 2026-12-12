import SwiftUI
import UIKit

/// The Android app's real colours (Ui.kt). The rest of the iPad app uses `Theme`; the ported Home, Hub and Network pages use these.
enum PU {
    static let bg = Color(hex: 0x000000)
    static let card = Color(hex: 0x0A101F)
    static let stroke = Color(hex: 0x16294D)
    static let blue = Color(hex: 0x2F80FF)
    static let blueLight = Color(hex: 0x4DA3FF)
    static let cyan = Color(hex: 0x00D4FF)
    static let text = Color.white
    static let sub = Color(hex: 0x8FA3C4)

    static let uiBlueLight = UIColor(hex: 0x4DA3FF)
    static let uiBg = UIColor(hex: 0x000000)
    static let uiSub = UIColor(hex: 0x8FA3C4)
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }

    /// Android style 0xAARRGGBB.
    convenience init(argb: UInt32) {
        self.init(red: CGFloat((argb >> 16) & 0xFF) / 255,
                  green: CGFloat((argb >> 8) & 0xFF) / 255,
                  blue: CGFloat(argb & 0xFF) / 255,
                  alpha: CGFloat((argb >> 24) & 0xFF) / 255)
    }
}

/// Android's `Ui.pressable`: shrinks to 96% while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.09 : 0.16), value: configuration.isPressed)
    }
}

/// Android's `Ui.card`.
struct PUCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PU.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(PU.stroke, lineWidth: 1))
    }
}

/// Android's `Ui.stagger`: children fade and slide in one after another (55 ms apart, 380 ms each).
struct StaggerIn: ViewModifier {
    let index: Int
    let trigger: Int
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 16)
            .onAppear { play() }
            .onChange(of: trigger) { _, _ in play() }
    }

    private func play() {
        shown = false
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.38).delay(Double(index) * 0.055)) { shown = true }
        }
    }
}

extension View {
    func staggerIn(_ index: Int, trigger: Int = 0) -> some View { modifier(StaggerIn(index: index, trigger: trigger)) }
}

/// Small bottom toast (Android's Toast).
struct ToastBubble: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Color(white: 0.16), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
    }
}
