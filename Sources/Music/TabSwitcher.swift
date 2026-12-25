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
    let select: (Int) -> Void
    let dismiss: () -> Void
    @State private var shown = false

    var body: some View {
        GeometryReader { geo in
            let land = geo.size.width > geo.size.height
            let cardW = min(geo.size.width - 48, land ? 640 : 560)
            let cardH: CGFloat = land ? 150 : 190
            ZStack {
                Color.black.opacity(shown ? 0.6 : 0).ignoresSafeArea().onTapGesture { dismiss() }
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                            card(p, w: cardW, h: cardH)
                                .scaleEffect(shown ? 1 : 0.86)
                                .opacity(shown ? 1 : 0)
                                .offset(y: shown ? 0 : CGFloat(40 + i * 24))
                                .animation(.spring(response: 0.45, dampingFraction: 0.82).delay(Double(i) * 0.04), value: shown)
                                .onTapGesture { select(p) }
                        }
                    }.padding(.vertical, 40).frame(maxWidth: .infinity)
                }
            }
        }
        .onAppear { shown = true }
    }

    private func card(_ p: Int, w: CGFloat, h: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(titles[p].capitalized).font(.system(size: 20, weight: .bold)).foregroundStyle(Color.ink)
                Spacer()
                if p == current { Circle().fill(Color.green).frame(width: 8, height: 8) }
            }
            glimpse(p).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        }
        .padding(16)
        .frame(width: w, height: h)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.ink.opacity(p == current ? 0.2 : 0.11)).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous)))
        .contentShape(Rectangle())
    }

    private func bar(_ w: CGFloat) -> some View {
        Capsule().fill(Color.ink.opacity(0.22)).frame(width: w, height: 7)
    }

    @ViewBuilder private func glimpse(_ p: Int) -> some View {
        switch p {
        case 1:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(songs.prefix(3).enumerated()), id: \.offset) { _, s in
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.ink.opacity(0.2)).frame(width: 26, height: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                            Text(s.artist).font(.system(size: 11)).foregroundStyle(Color.ink.opacity(0.55)).lineLimit(1)
                        }
                    }
                }
                if songs.isEmpty { bar(160); bar(110) }
            }
        case 0:
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.ink.opacity(0.18)).aspectRatio(1, contentMode: .fit)
                }
            }
        case 2:
            HStack(spacing: 14) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(spacing: 6) { Circle().fill(Color.ink.opacity(0.2)).frame(width: 44, height: 44); bar(36) }
                }
            }
        case 3:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 10) { Image(systemName: "folder.fill").foregroundStyle(Color.ink.opacity(0.4)); bar(CGFloat(120 - i * 22)) }
                }
            }
        case 5:
            HStack(spacing: 10) {
                ForEach(0..<5, id: \.self) { i in Circle().fill(Color.ink.opacity(0.14 + Double(i % 3) * 0.05)).frame(width: CGFloat(34 + (i % 3) * 14), height: CGFloat(34 + (i % 3) * 14)) }
            }
        default:
            ZStack {
                ForEach(0..<3, id: \.self) { i in Circle().stroke(Color.ink.opacity(0.25 - Double(i) * 0.06), lineWidth: 2).frame(width: CGFloat(30 + i * 24), height: CGFloat(30 + i * 24)) }
            }.frame(maxWidth: .infinity)
        }
    }
}
