import SwiftUI
import WidgetKit
import AppIntents

struct MusicEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot
    let art: UIImage?
    let config: MusicWidgetIntent
}

struct MusicProvider: AppIntentTimelineProvider {
    typealias Entry = MusicEntry
    typealias Intent = MusicWidgetIntent

    func placeholder(in context: Context) -> MusicEntry {
        MusicEntry(date: Date(), snap: WidgetSnapshot(), art: nil, config: MusicWidgetIntent())
    }
    func snapshot(for configuration: MusicWidgetIntent, in context: Context) async -> MusicEntry {
        await WidgetBridge.refresh()
        return MusicEntry(date: Date(), snap: WidgetBridge.load(), art: WidgetBridge.loadArt(), config: configuration)
    }
    func timeline(for configuration: MusicWidgetIntent, in context: Context) async -> Timeline<MusicEntry> {
        await WidgetBridge.refresh()
        let e = MusicEntry(date: Date(), snap: WidgetBridge.load(), art: WidgetBridge.loadArt(), config: configuration)
        return Timeline(entries: [e], policy: .after(Date().addingTimeInterval(10 * 60)))
    }
}

/// A record whose label is the album art; the tonearm rests on it while playing and lifts away when paused.
struct VinylView: View {
    let art: UIImage?
    let playing: Bool
    let accent: Color

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = s * 0.42
            // the tray: a dark plate the record sits on, with its rpm label
            let plate = CGRect(x: c.x - s * 0.5, y: c.y - s * 0.5, width: s, height: s)
            let plateP = Path(roundedRect: plate, cornerRadius: s * 0.16, style: .continuous)
            ctx.fill(plateP, with: .linearGradient(Gradient(colors: [wc(0x23262B), wc(0x121418)]),
                                                   startPoint: CGPoint(x: plate.minX, y: plate.minY), endPoint: CGPoint(x: plate.maxX, y: plate.maxY)))
            ctx.stroke(plateP, with: .color(Color.white.opacity(0.10)), lineWidth: 1)
            let rpm = ctx.resolve(Text("33\u{2153} RPM").font(.system(size: max(8, s * 0.07), weight: .bold)).foregroundColor(Color.white.opacity(0.45)))
            ctx.draw(rpm, at: CGPoint(x: plate.minX + s * 0.17, y: plate.maxY - s * 0.07), anchor: .center)
            let disc = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r + s * 0.02, y: c.y - r + s * 0.03, width: r * 2, height: r * 2)),
                     with: .color(Color.black.opacity(0.35)))
            ctx.fill(disc, with: .radialGradient(Gradient(colors: [wc(0x2A2A2E), wc(0x0C0C0E)]), center: c, startRadius: 0, endRadius: r))
            for k in 1...6 {
                let rr = r * (0.52 + 0.075 * CGFloat(k))
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)),
                           with: .color(Color.white.opacity(0.06)), lineWidth: 0.8)
            }
            // sheen
            var sheen = Path()
            sheen.move(to: c)
            sheen.addArc(center: c, radius: r, startAngle: .degrees(-70), endAngle: .degrees(-40), clockwise: false)
            sheen.closeSubpath()
            ctx.fill(sheen, with: .color(Color.white.opacity(0.07)))
            let lr = r * 0.40
            let label = CGRect(x: c.x - lr, y: c.y - lr, width: lr * 2, height: lr * 2)
            if let a = art {
                var l = ctx
                l.clip(to: Path(ellipseIn: label))
                l.draw(Image(uiImage: a), in: label)
            } else {
                ctx.fill(Path(ellipseIn: label), with: .color(accent))
                let note = ctx.resolve(Text("\u{266B}").font(.system(size: lr * 1.2, weight: .bold)).foregroundColor(Color.white.opacity(0.9)))
                ctx.draw(note, at: c, anchor: .center)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - s * 0.02, y: c.y - s * 0.02, width: s * 0.04, height: s * 0.04)), with: .color(wc(0x0C0C0E)))
            // tonearm
            let pivot = CGPoint(x: c.x + s * 0.5 - s * 0.10, y: c.y - s * 0.5 + s * 0.12)
            let ang = (playing ? 151.0 : 119.0) * Double.pi / 180
            let len = s * 0.60
            let tip = CGPoint(x: pivot.x + CGFloat(cos(ang)) * len, y: pivot.y + CGFloat(sin(ang)) * len)
            var arm = Path()
            arm.move(to: pivot)
            arm.addLine(to: tip)
            ctx.stroke(arm, with: .color(Color.white.opacity(0.85)), style: StrokeStyle(lineWidth: s * 0.022, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: pivot.x - s * 0.04, y: pivot.y - s * 0.04, width: s * 0.08, height: s * 0.08)),
                     with: .color(Color.white.opacity(0.9)))
            ctx.fill(Path(ellipseIn: CGRect(x: tip.x - s * 0.025, y: tip.y - s * 0.025, width: s * 0.05, height: s * 0.05)),
                     with: .color(accent))
        }
    }
}

struct MusicWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let e: MusicEntry

    private var st: WStyle { WStyle(theme: e.config.theme, opacity: e.config.opacity, accent: e.config.accent, corners: e.config.corners) }
    private var s: WidgetSnapshot { e.snap }
    private var label: String { "Music" }

    private func mmss(_ sec: Double) -> String {
        let t = max(0, Int(sec))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    // MARK: controls

    private func ctrl(_ symbol: String, _ size: CGFloat, intent: some AppIntent) -> some View {
        Button(intent: intent) {
            Image(systemName: symbol).font(.system(size: size, weight: .bold)).foregroundStyle(st.main)
                .frame(width: size * 1.8, height: size * 1.8)
        }
        .buttonStyle(.plain)
    }

    private func playButton(_ d: CGFloat) -> some View {
        Button(intent: WidgetMusicToggleIntent()) {
            Image(systemName: s.playing ? "pause.fill" : "play.fill")
                .font(.system(size: d * 0.42, weight: .bold))
                .foregroundStyle(onAccent)
                .frame(width: d, height: d)
                .background(Circle().fill(st.accent))
        }
        .buttonStyle(.plain)
    }

    private var onAccent: Color { wc(0x10151C) }

    private func controls(_ d: CGFloat) -> some View {
        HStack(spacing: d * 0.35) {
            ctrl("backward.fill", d * 0.32, intent: WidgetMusicPrevIntent())
            playButton(d)
            ctrl("forward.fill", d * 0.32, intent: WidgetMusicNextIntent())
        }
    }

    private func bars(_ h: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: h * 0.18) {
            ForEach(0..<4, id: \.self) { i in
                let f: [CGFloat] = [0.55, 1, 0.7, 0.9]
                Capsule().fill(s.playing ? st.accent : st.sub).frame(width: h * 0.16, height: h * f[i])
            }
        }
        .frame(height: h)
    }

    private func nowPlayingHeader(_ size: CGFloat) -> some View {
        HStack(spacing: 8) {
            bars(size * 1.15)
            Text("NOW PLAYING").font(.system(size: size, weight: .bold)).foregroundStyle(st.accent).tracking(1)
        }
    }

    private func progress(_ size: CGFloat) -> some View {
        VStack(spacing: 3) {
            if s.duration > 0 {
                if s.playing {
                    let start = Date(timeIntervalSince1970: s.positionAt - s.position)
                    let end = start.addingTimeInterval(s.duration)
                    ProgressView(timerInterval: start...max(end, start.addingTimeInterval(1)), countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    }
                    .progressViewStyle(.linear).tint(st.accent)
                    HStack {
                        Text(timerInterval: start...max(end, start.addingTimeInterval(1)), pauseTime: nil, countsDown: false, showsHours: false)
                            .monospacedDigit()
                        Spacer()
                        Text(mmss(s.duration))
                    }
                    .font(.system(size: size)).foregroundStyle(st.sub)
                } else {
                    ProgressView(value: min(max(s.position / s.duration, 0), 1)).progressViewStyle(.linear).tint(st.accent)
                    HStack {
                        Text(mmss(s.position))
                        Spacer()
                        Text(mmss(s.duration))
                    }
                    .font(.system(size: size)).foregroundStyle(st.sub)
                }
            }
        }
    }

    private func titles(_ t: CGFloat, _ a: CGFloat, center: Bool = false) -> some View {
        VStack(alignment: center ? .center : .leading, spacing: 2) {
            Text(s.title).font(.system(size: t, weight: .bold)).foregroundStyle(st.main).lineLimit(1).minimumScaleFactor(0.7)
            Text(s.artist).font(.system(size: a)).foregroundStyle(st.sub).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    // MARK: layouts

    @ViewBuilder private var iconTile: some View {
        let small = family == .systemSmall
        let iconOnly = false
        if iconOnly {
            VectorIconView(icon: Icons.note, color: st.accent).frame(width: small ? 78 : 90, height: small ? 78 : 90)
        } else if small {
            VStack(spacing: 8) {
                VectorIconView(icon: Icons.note, color: st.accent).frame(width: 54, height: 54)
                Text(label).font(.system(size: 17, weight: .bold)).foregroundStyle(st.main).lineLimit(1)
                if s.hasSong {
                    Text(s.title).font(.system(size: 12)).foregroundStyle(st.sub).lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
        } else {
            HStack(spacing: 18) {
                VectorIconView(icon: Icons.note, color: st.accent).frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.system(size: 26, weight: .bold)).foregroundStyle(st.main).lineLimit(1)
                    Text(s.hasSong ? "\(s.title) \u{2022} \(s.artist)" : "Nothing playing")
                        .font(.system(size: 15)).foregroundStyle(st.sub).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                if s.hasSong && family != .systemSmall { controls(44) }
            }
            .padding(.horizontal, 22)
        }
    }

    private var emptyPlayer: some View {
        VStack(spacing: 10) {
            VectorIconView(icon: Icons.note, color: st.accent).frame(width: 56, height: 56)
            Text(label).font(.system(size: 20, weight: .bold)).foregroundStyle(st.main)
            Text(s.time == 0 ? "Open the app once" : "Nothing playing")
                .font(.system(size: 14)).foregroundStyle(st.sub)
        }
    }

    @ViewBuilder private var player: some View {
        if !s.hasSong {
            emptyPlayer
        } else {
            switch family {
            case .systemSmall:
                VStack(spacing: 6) {
                    VinylView(art: e.art, playing: s.playing, accent: st.accent).frame(height: 84)
                    titles(14, 11, center: true)
                    playButton(34)
                }
                .padding(10)
            case .systemMedium:
                // 329 x 155: the record with the details and controls beside it
                HStack(spacing: 12) {
                    VinylView(art: e.art, playing: s.playing, accent: st.accent).frame(width: 128, height: 128)
                    VStack(alignment: .leading, spacing: 5) {
                        nowPlayingHeader(10)
                        titles(17, 13)
                        Spacer(minLength: 0)
                        progress(10)
                        HStack { Spacer(); controls(38); Spacer() }
                    }
                }
                .padding(14)
            case .systemExtraLarge:
                HStack(spacing: 28) {
                    VinylView(art: e.art, playing: s.playing, accent: st.accent).frame(width: 300, height: 300)
                    VStack(alignment: .leading, spacing: 12) {
                        nowPlayingHeader(16)
                        titles(36, 22)
                        Spacer(minLength: 0)
                        progress(15)
                        HStack { Spacer(); controls(64); Spacer() }
                    }
                }
                .padding(26)
            default:
                // 329 x 345: the tall card, controls under the record
                VStack(spacing: 8) {
                    VinylView(art: e.art, playing: s.playing, accent: st.accent).frame(height: 178)
                    nowPlayingHeader(11)
                    titles(21, 15, center: true)
                    Spacer(minLength: 0)
                    progress(11)
                    controls(50)
                }
                .padding(18)
            }
        }
    }

    var body: some View {
        Group {
            player
        }
        .puWidget(st, art: s.hasSong ? e.art : nil, url: WidgetBridge.url("music"))
    }
}

struct MusicWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PUNowPlaying", intent: MusicWidgetIntent.self, provider: MusicProvider()) { e in
            MusicWidgetView(e: e)
        }
        .configurationDisplayName("Now Playing")
        .description("What is playing, on a vinyl tray, with play, previous and next buttons. Tap it to open Music.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}
