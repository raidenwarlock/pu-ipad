import SwiftUI

// Small shared motion pieces: press squish, bar icons, shuffle button, heart pop, skeletons, swipe-to-act.

struct SquishStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

/// Soft filled bottom-bar button: no outline, bounces its icon when tapped.
struct BarIcon: View {
    let icon: String
    let action: () -> Void
    @State private var bump = 0
    var body: some View {
        Button { bump += 1; action() } label: {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Color.ink)
                .symbolEffect(.bounce, value: bump)
                .frame(width: 52, height: 44)
                .background(Capsule().fill(Color.ink.opacity(0.1)))
        }
        .buttonStyle(SquishStyle())
    }
}

/// Floating shuffle button: dips when pressed, the icon spins once.
struct ShuffleFab: View {
    let action: () -> Void
    @State private var spin = 0
    var body: some View {
        Button { spin += 1; action() } label: {
            Image(systemName: "shuffle").font(.system(size: 22)).foregroundStyle(Color.ink)
                .rotationEffect(.degrees(Double(spin) * 360))
                .animation(.spring(response: 0.6, dampingFraction: 0.7), value: spin)
                .frame(width: 56, height: 56).background(Circle().fill(Color.ink.opacity(0.18)))
        }
        .buttonStyle(SquishStyle())
    }
}

/// Heart with a pop and a few sparks when it turns on.
struct HeartPop: View {
    let on: Bool
    let tint: Color
    let off: Color
    let action: () -> Void
    @State private var pop = false
    @State private var t: CGFloat = 0
    var body: some View {
        Button {
            if !on {
                pop = true; t = 0.001
                withAnimation(.easeOut(duration: 0.55)) { t = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { pop = false } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { t = 0 }
            }
            action()
        } label: {
            ZStack {
                if t > 0 {
                    ForEach(0..<7, id: \.self) { i in
                        let a = Double(i) / 7 * 2 * Double.pi
                        Circle().fill(tint).frame(width: 5, height: 5)
                            .offset(x: CGFloat(cos(a)) * (10 + 16 * t), y: CGFloat(sin(a)) * (10 + 16 * t))
                            .opacity(Double(1 - t)).scaleEffect(1 - t * 0.5)
                    }
                }
                Image(systemName: on ? "heart.fill" : "heart").font(.system(size: 20)).foregroundStyle(on ? tint : off)
                    .scaleEffect(pop ? 1.4 : 1)
                    .animation(.spring(response: 0.3, dampingFraction: 0.5), value: pop)
            }
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
    }
}

/// Grey placeholder rows that breathe while results load.
struct SkeletonRows: View {
    var count = 6
    @State private var dim = false
    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<count, id: \.self) { i in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.ink.opacity(0.14)).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 8) {
                        Capsule().fill(Color.ink.opacity(0.14)).frame(width: CGFloat(150 + (i % 3) * 40), height: 11)
                        Capsule().fill(Color.ink.opacity(0.1)).frame(width: CGFloat(90 + (i % 2) * 30), height: 9)
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .opacity(dim ? 0.45 : 1)
        .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true } }
    }
}

/// Springs in and then floats gently: empty states.
struct Floaty: ViewModifier {
    @State private var up = false
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(shown ? 1 : 0.5).opacity(shown ? 1 : 0)
            .offset(y: up ? -6 : 6)
            .onAppear {
                withAnimation(.spring(response: 0.6, dampingFraction: 0.55)) { shown = true }
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { up = true }
            }
    }
}

/// A field that unrolls from its right edge.
struct Unroll: ViewModifier {
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(x: on ? 1 : 0.15, y: 1, anchor: .trailing)
            .opacity(on ? 1 : 0)
            .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { on = true } }
    }
}

/// Swipe a row left to act on it.
struct SwipeReveal: ViewModifier {
    let icon: String
    let tint: Color
    let action: () -> Void
    @State private var dx: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .offset(x: dx)
            .background(alignment: .trailing) {
                ZStack { Rectangle().fill(tint); Image(systemName: icon).foregroundStyle(.white).scaleEffect(dx < -90 ? 1.2 : 0.9) }
                    .frame(width: max(0, -dx)).clipped().opacity(dx < -6 ? 1 : 0)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { v in
                        if v.translation.width < 0 && abs(v.translation.width) > abs(v.translation.height) * 1.5 { dx = max(v.translation.width, -140) }
                    }
                    .onEnded { _ in
                        let fire = dx < -90
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { dx = 0 }
                        if fire { action() }
                    }
            )
    }
}

extension View {
    func swipeAct(_ icon: String, tint: Color = .red, _ action: @escaping () -> Void) -> some View { modifier(SwipeReveal(icon: icon, tint: tint, action: action)) }
}

/// Switch with a knob that squashes while pressed and springs when it flips.
struct SquishToggleStyle: ToggleStyle {
    var tint: Color = .green
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 8)
            Button { configuration.isOn.toggle() } label: {
                Color.clear.frame(width: 54, height: 32)
            }
            .buttonStyle(SquishKnobStyle(on: configuration.isOn, tint: tint))
        }
    }
}

private struct SquishKnobStyle: ButtonStyle {
    let on: Bool
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        let p = configuration.isPressed
        return ZStack(alignment: on ? .trailing : .leading) {
            Capsule().fill(on ? tint : Color.gray.opacity(0.4)).frame(width: 54, height: 32)
            Capsule().fill(Color.white).frame(width: p ? 34 : 26, height: p ? 24 : 26).padding(.horizontal, 3)
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
        }
        .frame(width: 54, height: 32)
        .animation(.spring(response: 0.3, dampingFraction: 0.55), value: p)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: on)
    }
}

/// A button that melts into a progress ring while it works, then ticks.
struct RingButton: View {
    let title: String
    var busy: Bool? = nil
    let action: () -> Void
    @State private var fake = false
    @State private var tick = false
    private var working: Bool { busy ?? fake }
    var body: some View {
        Button {
            action()
            if busy == nil {
                fake = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { fake = false; tick = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { tick = false } }
            }
        } label: {
            ZStack {
                if working { ProgressView().progressViewStyle(.circular).tint(Color.ink) }
                else if tick { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.ink).transition(.scale) }
                else { Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1).fixedSize().transition(.opacity) }
            }
            .frame(minWidth: working || tick ? 40 : nil, minHeight: 40)
            .padding(.horizontal, working || tick ? 0 : 16)
            .background(Capsule().fill(Color.ink.opacity(0.14)))
        }
        .buttonStyle(SquishStyle())
        .disabled(working)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: working)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: tick)
    }
}
