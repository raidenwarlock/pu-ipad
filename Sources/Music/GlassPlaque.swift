/*
 * From Uiverse.io by dexter-st - https://uiverse.io/dexter-st/terrible-mule-36
 * MIT License, Copyright (c) dexter-st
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
/** A glass name plate. A tap folds it shut and open again, shows [address] and copies it. */
@Composable
internal fun GlassPlaque(title: String, address: String, modifier: Modifier = Modifier) {
    val scope = rememberCoroutineScope()
    val clip = LocalClipboardManager.current
    val gap = remember { Animatable(0.5f) }          // how far each side is pulled in (0 open, 0.5 shut)
    val note = remember { Animatable(0f) }           // the "Address copied" message
    var shown by remember { mutableStateOf(false) }
    var taps by remember { mutableIntStateOf(0) }
    val touch = remember { MutableInteractionSource() }
    val pressed by touch.collectIsPressedAsState()

    LaunchedEffect(Unit) { gap.animateTo(0f, tween(500, easing = FastOutSlowInEasing)) }
    LaunchedEffect(taps) {
        if (taps == 0) return@LaunchedEffect
        launch { note.snapTo(0f); note.animateTo(1f, tween(1500, easing = LinearEasing)) }
        if (!shown) {
            gap.animateTo(0.5f, tween(500, easing = FastOutSlowInEasing))
            shown = true
            gap.animateTo(0f, tween(500, easing = FastOutSlowInEasing))
        }
        delay(4000)
        shown = false
        gap.snapTo(0.5f); gap.animateTo(0f, tween(500, easing = FastOutSlowInEasing))
    }

    Column(
        modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(Modifier.fillMaxWidth().height(56.dp).clickable(touch, null) { clip.setText(AnnotatedString(address)); taps++ }, contentAlignment = Alignment.Center) {
            Canvas(Modifier.matchParentSize()) {
                val u = 1.dp.toPx()
                val left = size.width * gap.value
                val w = size.width - 2 * left
                val at = Offset(left, 0f)
                val glass = Size(w, size.height)
                for (k in 1..16) {
                    val spread = k * 0.6f * u
                    drawRoundRect(Color(0x04000000), at + Offset(-spread, 5 * u - spread), Size(w + 2 * spread, size.height + 2 * spread), CornerRadius(spread + 2 * u))
                }
                drawRect(Color(0x31B5FAFF), at, glass)
                drawRect(Brush.verticalGradient(0f to Color(0x55FFFFFF), 0.18f to Color.Transparent, 1f to Color(0x22283A3B)), at, glass)
                drawRect(Color(0x15000000), at, glass, style = Stroke(u))
                // the sheen: diagonal bands, stretched wider while the address shows
                val span = size.width * (if (shown) 1.4f else 0.9f)
                clipRect(left, 0f, left + w, size.height) {
                    drawRect(Brush.linearGradient(listOf(Color(0xFF3F87A6), Color(0xFFEBF8E1), Color.White), Offset.Zero, Offset(span, span * 0.6f)), at, glass, alpha = 0.16f)
                }
                // the four corner pins
                val pin = 8 * u
                for (x in listOf(left, left + w)) for (y in listOf(0f, size.height)) {
                    val o = Offset(x - pin / 2, y - pin / 2)
                    drawRoundRect(Color(0x40000000), o + Offset(0f, 3 * u), Size(pin, pin), CornerRadius(2 * u))
                    drawRoundRect(Brush.verticalGradient(listOf(Color.White, Color(0xFFC4C4C4)), o.y, o.y + pin), o, Size(pin, pin), CornerRadius(2 * u))
                    drawRoundRect(Color(0x15000000), o, Size(pin, pin), CornerRadius(2 * u), style = Stroke(u))
                }
            }
            // the words are cut off by the closing glass
            Box(
                Modifier.matchParentSize().drawWithContent { val cut = size.width * gap.value; clipRect(cut, 0f, size.width - cut, size.height) { this@drawWithContent.drawContent() } }
                    .graphicsLayer { if (pressed) alpha = 0.7f },
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    if (shown) address else title, Modifier.padding(horizontal = 16.dp), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = TextStyle(color = if (Ink == Color.White) Color(0xFFE3F1F1) else Words, fontSize = if (shown) 14.sp else 20.sp, fontWeight = FontWeight.Medium, shadow = Shadow(Color(0x30000000), Offset(0f, 8f), 8f)),
                )
            }
            Text("Address copied", Modifier.graphicsLayer {
                val t = note.value
                alpha = if (t <= 0f || t >= 1f) 0f else if (t < 0.7f) 0.75f * (t / 0.7f) else 0.75f * (1f - t) / 0.3f
                translationY = -24.dp.toPx() * t
            }, color = Ink.copy(alpha = 0.7f), fontSize = 14.sp)
        }
        Text(if (shown) "Tap to copy again" else "Tap to reveal and copy address", Modifier.padding(top = 10.dp), color = Ink.copy(alpha = 0.45f), fontSize = 12.sp, fontStyle = FontStyle.Italic)
    }
}
import SwiftUI

/// A glass name plate. A tap folds it shut and open again, shows `address` and copies it.
struct GlassPlaque: View {
    let title: String
    let address: String
    @State private var gap: CGFloat = 0.5          // how far each side is pulled in (0 open, 0.5 shut)
    @State private var shown = false
    @State private var note = false
    @State private var taps = 0

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                GeometryReader { g in
                    let w = g.size.width * (1 - 2 * gap)
                    ZStack {
                        Rectangle().fill(Color(red: 0.71, green: 0.98, blue: 1).opacity(0.19))
                        LinearGradient(stops: [.init(color: .white.opacity(0.33), location: 0), .init(color: .clear, location: 0.18),
                                               .init(color: Color(red: 0.16, green: 0.23, blue: 0.23).opacity(0.13), location: 1)], startPoint: .top, endPoint: .bottom)
                        LinearGradient(colors: [Color(red: 0.25, green: 0.53, blue: 0.65), Color(red: 0.92, green: 0.97, blue: 0.88), .white],
                                       startPoint: .topLeading, endPoint: shown ? .bottomTrailing : .center).opacity(0.16)
                    }
                    .border(Color.black.opacity(0.08), width: 1)
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 5)
                    .overlay { pins }
                    .frame(width: max(w, 0), height: g.size.height)
                    .position(x: g.size.width / 2, y: g.size.height / 2)
                }
                Text(shown ? address : title)
                    .font(.system(size: shown ? 14 : 20, weight: .medium)).lineLimit(1)
                    .foregroundStyle(Color.ink)
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 3)
                    .padding(.horizontal, 16)
                    // the words are cut off by the closing glass
                    .frame(maxWidth: .infinity)
                    .mask { Rectangle().scaleEffect(x: 1 - 2 * gap) }
                Text("Address copied").font(.system(size: 14)).foregroundStyle(Color.ink.opacity(0.7))
                    .offset(y: note ? -34 : -12).opacity(note ? 0.75 : 0)
            }
            .frame(height: 56)
            .contentShape(Rectangle())
            .onTapGesture { UIPasteboard.general.string = address; taps += 1 }
            Text(shown ? "Tap to copy again" : "Tap to reveal and copy address").font(.system(size: 12)).italic().foregroundStyle(Color.ink.opacity(0.45))
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .onAppear { withAnimation(.easeInOut(duration: 0.5)) { gap = 0 } }
        .task(id: taps) {
            guard taps > 0 else { return }
            withAnimation(.easeOut(duration: 0.6)) { note = true }
            Task { @MainActor in try? await Task.sleep(nanoseconds: 1_200_000_000); withAnimation { note = false } }
            if !shown {
                withAnimation(.easeInOut(duration: 0.5)) { gap = 0.5 }
                try? await Task.sleep(nanoseconds: 500_000_000)
                shown = true
                withAnimation(.easeInOut(duration: 0.5)) { gap = 0 }
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
            shown = false
            gap = 0.5
            withAnimation(.easeInOut(duration: 0.5)) { gap = 0 }
        }
    }

    private var pins: some View {
        GeometryReader { g in
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2).fill(LinearGradient(colors: [.white, Color(white: 0.77)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 8, height: 8).shadow(color: .black.opacity(0.25), radius: 1, y: 3)
                    .position(x: i % 2 == 0 ? 0 : g.size.width, y: i < 2 ? 0 : g.size.height)
            }
        }
    }
}
