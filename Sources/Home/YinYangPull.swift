import SwiftUI

/// The round yin-yang symbol (port of YinYangToggle.onDraw).
struct YinYangSymbol: View {
    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2
            let cy = size.height / 2
            let sw: CGFloat = 1.5
            let r = min(cx, cy) - sw / 2
            let light = PU.blueLight
            let dark = PU.bg
            func disc(_ x: CGFloat, _ y: CGFloat, _ rad: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x - rad, y: y - rad, width: rad * 2, height: rad * 2))
            }
            ctx.fill(disc(cx, cy, r), with: .color(dark))
            // bright right half
            var layer = ctx
            layer.clip(to: Path(CGRect(x: cx, y: 0, width: size.width - cx, height: size.height)))
            layer.fill(disc(cx, cy, r), with: .color(light))
            ctx.fill(disc(cx, cy - r / 2, r / 2), with: .color(light))
            ctx.fill(disc(cx, cy + r / 2, r / 2), with: .color(dark))
            ctx.fill(disc(cx, cy - r / 2, r / 6), with: .color(dark))
            ctx.fill(disc(cx, cy + r / 2, r / 6), with: .color(light))
            ctx.stroke(disc(cx, cy, r), with: .color(light), lineWidth: sw)
        }
    }
}

/// Spins half a turn on tap (450 ms, decelerating).
struct YinYangButton: View {
    @Binding var isOn: Bool
    var size: CGFloat = 48
    var onChange: (Bool) -> Void = { _ in }

    var body: some View {
        Button {
            isOn.toggle()
            onChange(isOn)
        } label: {
            YinYangSymbol()
                .frame(width: size, height: size)
                .rotationEffect(.degrees(isOn ? 180 : 0))
                .animation(.easeOut(duration: 0.45), value: isOn)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Switch between sin names and real names")
    }
}

/// The chevron whose ends and tip swap places (port of PullArrow.onDraw). flip: 0 = pointing down, 1 = pointing up.
struct ChevronShape: Shape {
    var flip: CGFloat
    var animatableData: CGFloat {
        get { flip }
        set { flip = newValue }
    }

    static let cw: CGFloat = 34
    static let ch: CGFloat = 9
    static let sw: CGFloat = 2.8
    static let top: CGFloat = 8

    func path(in rect: CGRect) -> Path {
        let cw = Self.cw, ch = Self.ch, sw = Self.sw, top = Self.top
        let left = (rect.width - cw) / 2
        let a = ch * flip
        let b = ch * (1 - flip)
        let low = flip < 0.5
        var p = Path()
        p.move(to: CGPoint(x: left + sw / 2, y: top + a + (low ? sw / 2 : -sw / 2)))
        p.addLine(to: CGPoint(x: left + cw / 2, y: top + b + (low ? -sw / 2 : sw / 2)))
        p.addLine(to: CGPoint(x: left + cw - sw / 2, y: top + a + (low ? sw / 2 : -sw / 2)))
        return p
    }
}

/// Small arrow at the top of the pond: pull down to show the tab bar, push up to hide it.
struct PullArrowView: View {
    let open: Bool
    var onToggle: (Bool) -> Void

    var body: some View {
        let sw = ChevronShape.sw
        let g1 = StrokeStyle(lineWidth: sw * 3.4, lineCap: .round, lineJoin: .round)
        let g2 = StrokeStyle(lineWidth: sw * 2.2, lineCap: .round, lineJoin: .round)
        let gb = StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round)
        let gs = StrokeStyle(lineWidth: sw * 0.3, lineCap: .round, lineJoin: .round)
        let shape = ChevronShape(flip: open ? 1 : 0)
        let grad = LinearGradient(colors: [Color.white, Color.white.opacity(0.6)],
                                  startPoint: UnitPoint(x: 0.5, y: ChevronShape.top / 40),
                                  endPoint: UnitPoint(x: 0.5, y: (ChevronShape.top + ChevronShape.ch) / 40))
        ZStack {
            shape.stroke(Color.white.opacity(0.05), style: g1)
            shape.stroke(Color.white.opacity(0.09), style: g2)
            shape.stroke(grad, style: gb)
            shape.stroke(Color.white.opacity(0.9), style: gs)
        }
        .animation(.easeOut(duration: 0.26), value: open)
        .frame(width: 160, height: 40)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onEnded { v in
                    let dy = v.translation.height
                    if dy > 10 {
                        if !open { onToggle(true) }
                    } else if dy < -10 {
                        if open { onToggle(false) }
                    } else {
                        onToggle(!open)
                    }
                }
        )
        .accessibilityLabel("Show or hide the tab bar")
    }
}
