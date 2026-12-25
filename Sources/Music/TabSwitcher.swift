import SwiftUI

// Page switcher: miniature glimpses of every tab, tap one to open it.

struct SwitcherGlyph: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.ink.opacity(0.35)).frame(width: 16, height: 11).offset(y: -6)
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.ink.opacity(0.6)).frame(width: 20, height: 11).offset(y: -1)
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.ink).frame(width: 24, height: 11).offset(y: 5)
        }.frame(width: 48, height: 48)
    }
}

struct TabSwitcherButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            SwitcherGlyph().background(Circle().fill(Color.ink.opacity(0.12)).frame(width: 40, height: 40))
        }.buttonStyle(.plain)
    }
}

struct TabSwitcherView: View {
    let pages: [Int]
    let titles: [String]
    let current: Int
    let songs: [Song]
    /// A live, non-interactive copy of a page (nil: draw a simple glimpse instead).
    let preview: (Int) -> AnyView?
    let select: (Int) -> Void
    let dismiss: () -> Void
    @Namespace private var ns
    @Environment(\.colorScheme) private var scheme
    @State private var opened: Int? = nil
    @State private var shown = false

    var body: some View {
        GeometryReader { geo in
            let full = geo.size
            let top = geo.safeAreaInsets.top
            let th = full.height * 0.64
            let tw = th * full.width / max(full.height, 1)
            ZStack {
                (scheme == .dark ? Color(white: 0.07) : Color(white: 0.93)).ignoresSafeArea()
                if let o = opened {
                    card(o, size: full, canvas: full, top: top, corner: 0)
                        .matchedGeometryEffect(id: o, in: ns)
                        .ignoresSafeArea()
                } else {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Pages").font(.system(size: 28, weight: .bold)).foregroundStyle(Color.ink)
                            Spacer()
                            Button { dismiss() } label: {
                                Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).foregroundStyle(Color.ink)
                                    .frame(width: 40, height: 40).background(Circle().fill(Color.ink.opacity(0.12)))
                            }.buttonStyle(SquishStyle())
                        }.padding(.horizontal, 24).padding(.top, top + 12)
                        Spacer(minLength: 0)
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 28) {
                                    ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                                        VStack(spacing: 14) {
                                            card(p, size: CGSize(width: tw, height: th), canvas: full, top: top, corner: 28)
                                                .matchedGeometryEffect(id: p, in: ns)
                                                .onTapGesture { open(p) }
                                            HStack(spacing: 6) {
                                                if p == current { Circle().fill(Color.green).frame(width: 8, height: 8) }
                                                Text(titles[p].capitalized).font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.ink)
                                            }
                                        }
                                        .scaleEffect(shown ? 1 : 0.8).opacity(shown ? 1 : 0)
                                        .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(Double(i) * 0.05), value: shown)
                                        .id(p)
                                    }
                                }
                                .padding(.horizontal, max(24, (full.width - tw) / 2))
                            }
                            .onAppear { proxy.scrollTo(current, anchor: .center) }
                        }
                        Spacer(minLength: 0)
                    }
                    .transition(.opacity)
                }
            }
        }
        .onAppear { shown = true }
    }

    private func open(_ p: Int) {
        withAnimation(.spring(response: 0.55, dampingFraction: 0.86)) { opened = p }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { select(p) }
    }

    /// One page as a card: the whole page is drawn at screen size and scaled to the card.
    private func card(_ p: Int, size: CGSize, canvas: CGSize, top: CGFloat, corner: CGFloat) -> some View {
        GeometryReader { g in
            let k = g.size.width / max(canvas.width, 1)
            let cr = max(0, min(28, (canvas.width - g.size.width) * 0.2))
            ZStack(alignment: .topLeading) {
                ThemeBackdrop().frame(width: canvas.width, height: canvas.height)
                canvasContent(p, canvas: canvas, top: top)
                    .frame(width: canvas.width, height: canvas.height, alignment: .top)
            }
            .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
            .scaleEffect(k, anchor: .topLeading)
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: cr, style: .continuous))
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: .black.opacity(corner > 0 ? 0.25 : 0), radius: 16, y: 8)
        .contentShape(Rectangle())
    }

    private func canvasContent(_ p: Int, canvas: CGSize, top: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(titles[p].capitalized).font(.system(size: 32, weight: .bold)).foregroundStyle(Color.ink)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 20).padding(.top, top + 8).frame(height: top + 56, alignment: .topLeading)
            if let v = preview(p) { v.frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false) }
            else { glimpse(p).frame(maxWidth: .infinity, maxHeight: .infinity) }
            Color.clear.frame(height: 76)
        }
    }

    @ViewBuilder private func glimpse(_ p: Int) -> some View {
        ZStack {
            ForEach(0..<4, id: \.self) { i in
                Circle().stroke(Color.ink.opacity(0.28 - Double(i) * 0.05), lineWidth: 3).frame(width: CGFloat(120 + i * 110), height: CGFloat(120 + i * 110))
            }
        }
    }
}
