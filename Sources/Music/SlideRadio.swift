/*
 * From Uiverse.io by LilaRest - https://uiverse.io/LilaRest/soft-baboon-75
 * MIT License, Copyright (c) LilaRest (Lila Rest)
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
 * documentation files (the "Software"), to deal in the Software without restriction, including without limitation
 * the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and
 * to permit persons to whom the Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all copies or substantial portions
 * of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
 * THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF
 * CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
 * DEALINGS IN THE SOFTWARE.
 * Adapted to SwiftUI.
 */
/** A single choice: the ball rolls out of the glass to the picked row. [selected] may be -1 (nothing picked). */
@Composable
fun SlideRadio(labels: List<String>, selected: Int, dots: List<Color>? = null, scroll: Boolean = true, onPick: (Int) -> Unit) {
    // the ball moves first and the choice is applied when it arrives, as many sheets close on picking
    var pending by remember { mutableStateOf<Int?>(null) }
    val pick by rememberUpdatedState(onPick)
    val now by rememberUpdatedState(selected)
    LaunchedEffect(pending) {
        val p = pending ?: return@LaunchedEffect
        if (p != now) delay(700)
        pick(p)
        pending = null
    }
    val shown = pending ?: selected
    val places = labels.indices.map { i -> animateFloatAsState(if (i == shown) 1f else 0f, tween(800, easing = Roll), label = "ball") }
    // (scroll = false inside something that already scrolls)
    Box(Modifier.fillMaxWidth().then(if (scroll) Modifier.verticalScroll(rememberScrollState()) else Modifier).clip(RoundedCornerShape(24.dp)).background(Surface).padding(vertical = 10.dp)) {
        Canvas(Modifier.width(186.dp).height((ROW * labels.size + 20).dp)) {
            val u = 1.dp.toPx()
            val glass = Offset(10 * u, 0f)
            val body = Size(95 * u, size.height)
            val round = CornerRadius(35 * u)
            // the glass's shadow and body
            for (k in 1..5) drawRoundRect(Color(0x0A32325D), glass + Offset(-k * u, k * 2 * u), Size(body.width + 2 * k * u, body.height), round)
            drawRoundRect(Color(0x80BEBDBD), glass, body, round)
            fun y(i: Int) = (10 + ROW * i + ROW / 2) * u
            // the empty rings
            labels.indices.forEach { i ->
                drawCircle(Color(0x14808080), 21.5f * u, Offset(150.5f * u, y(i)))
                drawCircle(Rim, 16f * u, Offset(150.5f * u, y(i)), style = Stroke(9 * u))
            }
            // the balls: blurred while inside the glass, solid once outside
            places.forEachIndexed { i, p -> ball(Offset((57.5f + 93f * p.value) * u, y(i)), ((p.value - 0.15f) / 0.5f).coerceIn(0f, 1f), u) }
            // the front of the glass
            drawRoundRect(Color(0x33D0CFCF), glass, body, round)
            drawRoundRect(Color(0x2A0A2540), glass, body, round, style = Stroke(1.5f * u))
            drawRoundRect(Rim, glass + Offset(12.5f * u, 12.5f * u), Size(body.width - 25 * u, body.height - 25 * u), CornerRadius(26 * u), style = Stroke(9 * u))
        }
        Column(Modifier.fillMaxWidth()) {
            labels.forEachIndexed { i, label ->
                Row(
                    Modifier.fillMaxWidth().height(ROW.dp).selectable(i == shown, remember { MutableInteractionSource() }, null, role = Role.RadioButton) { pending = i },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Start,
                ) {
                    Spacer(Modifier.width(186.dp))
                    dots?.getOrNull(i)?.let { Box(Modifier.size(16.dp).clip(CircleShape).background(it)); Spacer(Modifier.width(8.dp)) }
                    Text(label, Modifier.padding(end = 10.dp), color = Words, fontSize = 17.sp, fontWeight = FontWeight.Black, fontFamily = FontFamily.Monospace)
                }
            }
        }
    }
}

private fun DrawScope.ball(c: Offset, solid: Float, u: Float) {
    val r = 20.5f * u
    if (solid < 1f) drawCircle(Brush.radialGradient(listOf(Color(0xFF8E8E8E).copy(alpha = 0.6f * (1 - solid)), Color.Transparent), c, r * 1.6f), r * 1.6f, c)
    if (solid <= 0f) return
    for (k in 1..5) drawCircle(Color.Black.copy(alpha = 0.035f * solid), r, c + Offset(0f, k * 3 * u))
    drawCircle(Brush.verticalGradient(0f to Color(0xFFDADADA), 0.45f to Color(0xFFC4C4C4), 1f to Color(0xFF909090), startY = c.y - r, endY = c.y + r), r, c, alpha = solid)
}
import SwiftUI

/// A single choice: the ball rolls out of the glass to the picked row. `selected` may be -1 (nothing picked).
/// The choice is applied when the ball arrives, as many sheets close on picking.
struct SlideRadio: View {
    let labels: [String]
    let selected: Int
    var dots: [Color]? = nil
    let pick: (Int) -> Void
    @State private var pending: Int? = nil

    private let row: CGFloat = 61
    private var shown: Int { pending ?? selected }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // the glass, and the empty rings beside it
            RoundedRectangle(cornerRadius: 35, style: .continuous).fill(Color(white: 0.745).opacity(0.5))
                .frame(width: 95, height: height)
                .shadow(color: Color(red: 0.2, green: 0.2, blue: 0.36).opacity(0.18), radius: 6, y: 6)
                .offset(x: 10)
            ForEach(labels.indices, id: \.self) { i in
                Circle().fill(Color.gray.opacity(0.08)).frame(width: 43, height: 43).position(x: 150.5, y: y(i))
                Circle().stroke(Color(white: 0.96).opacity(0.45), lineWidth: 9).frame(width: 32, height: 32).position(x: 150.5, y: y(i))
            }
            // the balls: blurred while inside the glass, solid once outside
            ForEach(labels.indices, id: \.self) { i in
                let on = i == shown
                Circle().fill(LinearGradient(stops: [.init(color: Color(white: 0.855), location: 0), .init(color: Color(white: 0.77), location: 0.45),
                                                     .init(color: Color(white: 0.565), location: 1)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 41, height: 41)
                    .shadow(color: .black.opacity(on ? 0.2 : 0), radius: 6, y: 8)
                    .blur(radius: on ? 0 : 6)
                    .opacity(on ? 1 : 0.6)
                    .position(x: on ? 150.5 : 57.5, y: y(i))
                    .animation(.timingCurve(1, -0.4, 0, 1.4, duration: 0.8), value: on)
            }
            // the front of the glass
            RoundedRectangle(cornerRadius: 35, style: .continuous).fill(Color(white: 0.81).opacity(0.2))
                .overlay(RoundedRectangle(cornerRadius: 35, style: .continuous).stroke(Color(red: 0.04, green: 0.15, blue: 0.25).opacity(0.16), lineWidth: 1.5))
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).inset(by: 0).stroke(Color(white: 0.96).opacity(0.45), lineWidth: 9).padding(12.5))
                .frame(width: 95, height: height)
                .offset(x: 10)
            VStack(spacing: 0) {
                Color.clear.frame(height: 10)
                ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                    Button { choose(i) } label: {
                        HStack(spacing: 8) {
                            Color.clear.frame(width: 178)
                            if let dots, i < dots.count { Circle().fill(dots[i]).frame(width: 16, height: 16) }
                            Text(label).font(.system(size: 17, weight: .black, design: .monospaced))
                                .foregroundStyle(Color(red: 0.69, green: 0.69, blue: 0.69))
                            Spacer()
                        }
                        .frame(height: row).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(height: height, alignment: .topLeading)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(white: 0.91)))
    }

    private var height: CGFloat { row * CGFloat(labels.count) + 20 }
    private func y(_ i: Int) -> CGFloat { 10 + row * CGFloat(i) + row / 2 }
    private func choose(_ i: Int) {
        pending = i
        let now = selected
        DispatchQueue.main.asyncAfter(deadline: .now() + (i == now ? 0 : 0.7)) {
            guard pending == i else { return }
            pick(i)
            pending = nil
        }
    }
}

/// A setting row that opens its choices on the sliding ball.
struct ChoiceRow: View {
    let title: String
    let labels: [String]
    let selected: Int
    var dots: [Color]? = nil
    let pick: (Int) -> Void
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 6) {
                Text(labels.indices.contains(selected) ? labels[selected] : "")
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11))
            }
        }
        .sheet(isPresented: $open) {
            ChoiceSheet(title: title) { SlideRadio(labels: labels, selected: selected, dots: dots) { pick($0); open = false } }
        }
    }
}

struct ChoiceSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { content().padding(16) }
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}
