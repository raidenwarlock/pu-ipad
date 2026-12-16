import SwiftUI
import AVFoundation

// MARK: - subtitle files (SRT, VTT, ASS/SSA)

struct SubCue {
    let start: Int64
    let end: Int64
    let text: String
}

/// A subtitle file the viewer opened, already parsed.
final class ExtSub: @unchecked Sendable {
    let uri: String
    let name: String
    let cues: [SubCue]
    init(uri: String, name: String, cues: [SubCue]) {
        self.uri = uri
        self.name = name
        self.cues = cues
    }
}

enum SubParser {
    static func decode(_ bytes: Data) -> String {
        let b: [UInt8] = [UInt8](bytes.prefix(2))
        if b.count >= 2 && b[0] == 0xFF && b[1] == 0xFE {
            return String(data: bytes.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
        }
        if b.count >= 2 && b[0] == 0xFE && b[1] == 0xFF {
            return String(data: bytes.dropFirst(2), encoding: .utf16BigEndian) ?? ""
        }
        if let s = String(data: bytes, encoding: .utf8) { return s }
        // old Latin-1 style subtitle files
        if let s = String(data: bytes, encoding: .windowsCP1252) { return s }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func parse(_ raw: String) -> [SubCue] {
        var t: String = raw
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let isAss: Bool = t.range(of: "[Script Info]", options: .caseInsensitive) != nil || t.contains("\nDialogue:")
        let cues: [SubCue] = isAss ? ass(t) : srtVtt(t)
        let good: [SubCue] = cues.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.end > $0.start }
        return good.sorted { $0.start < $1.start }
    }

    private static let timeRegex: NSRegularExpression? =
        try? NSRegularExpression(pattern: "^(?:(\\d+):)?(\\d{1,2}):(\\d{1,2})[.,](\\d{1,3})$")

    /// "01:02:03,500", "02:03.5", "0:01:02.50" -> milliseconds, or -1.
    static func time(_ raw: String) -> Int64 {
        let s: String = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns: NSString = s as NSString
        guard let rx = timeRegex,
              let m = rx.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) else { return -1 }
        func g(_ i: Int) -> String {
            let r: NSRange = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
        let h: Int64 = Int64(g(1)) ?? 0
        let mi: Int64 = Int64(g(2)) ?? 0
        let se: Int64 = Int64(g(3)) ?? 0
        var fr: String = g(4)
        while fr.count < 3 { fr += "0" }
        let ms: Int64 = Int64(fr) ?? 0
        return (h * 3600 + mi * 60 + se) * 1000 + ms
    }

    private static func clean(_ s: String) -> String {
        var t: String = s.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "&nbsp;", with: " ")
        t = t.replacingOccurrences(of: "&amp;", with: "&")
        t = t.replacingOccurrences(of: "&lt;", with: "<")
        t = t.replacingOccurrences(of: "&gt;", with: ">")
        let lines: [String] = t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func srtVtt(_ t: String) -> [SubCue] {
        var blocks: [[String]] = []
        var cur: [String] = []
        for line in t.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !cur.isEmpty { blocks.append(cur); cur = [] }
            } else {
                cur.append(line)
            }
        }
        if !cur.isEmpty { blocks.append(cur) }

        var out: [SubCue] = []
        for lines in blocks {
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts: [String] = lines[i].components(separatedBy: "-->")
            if parts.count < 2 { continue }
            let a: Int64 = time(parts[0])
            let endPart: String = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let endToken: String = endPart.components(separatedBy: " ").first ?? endPart
            let b: Int64 = time(endToken)
            if a < 0 || b < 0 { continue }
            let body: String = lines.dropFirst(i + 1).joined(separator: "\n")
            out.append(SubCue(start: a, end: b, text: clean(body)))
        }
        return out
    }

    private static func ass(_ t: String) -> [SubCue] {
        var iStart = 1
        var iEnd = 2
        var iText = 9
        var n = 10
        var out: [SubCue] = []
        for line in t.components(separatedBy: "\n") {
            let l: String = line.trimmingCharacters(in: .whitespaces)
            let lower: String = l.lowercased()
            if lower.hasPrefix("format:") && l.contains("Text") {
                let rest: String = String(l[l.index(after: l.firstIndex(of: ":")!)...])
                let f: [String] = rest.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                iStart = f.firstIndex(of: "start") ?? -1
                iEnd = f.firstIndex(of: "end") ?? -1
                iText = f.firstIndex(of: "text") ?? -1
                n = f.count
            } else if lower.hasPrefix("dialogue:") {
                var rest: String = String(l[l.index(after: l.firstIndex(of: ":")!)...])
                while rest.hasPrefix(" ") { rest.removeFirst() }
                let f: [String] = rest.split(separator: ",", maxSplits: max(n - 1, 0), omittingEmptySubsequences: false).map { String($0) }
                if f.count < n || iStart < 0 || iEnd < 0 || iText < 0 { continue }
                let a: Int64 = time(f[iStart])
                let b: Int64 = time(f[iEnd])
                if a < 0 || b < 0 { continue }
                var txt: String = f[iText].replacingOccurrences(of: "\\N", with: "\n")
                txt = txt.replacingOccurrences(of: "\\n", with: "\n")
                out.append(SubCue(start: a, end: b, text: clean(txt)))
            }
        }
        return out
    }
}

/// What the subtitle panel edits: the opened file and its manual sync.
@MainActor
final class SubState: ObservableObject {
    @Published var ext: ExtSub? = nil
    /// True while the opened file (not an embedded track) is the one being shown.
    @Published var extOn: Bool = false
    /// Positive = subtitles appear later.
    @Published var offsetMs: Int64 = 0
    /// Subtitle timeline speed (1.0 = same as the video); fixes 23.976 vs 25 fps drift.
    @Published var speed: Double = 1
    /// Delay for the video's own (embedded) subtitles; they can only be shown later, not earlier.
    @Published var embOffsetMs: Int64 = 0
    /// We switched the file's own text track off so it doesn't draw on top of the opened file.
    var disabledByExt: Bool = false

    /// Text shown at video position [posMs] (overlapping lines are stacked).
    func at(_ posMs: Int64) -> String {
        guard let cues = ext?.cues, !cues.isEmpty else { return "" }
        let t: Int64 = Int64(Double(posMs - offsetMs) * speed)
        var lo = 0
        var hi = cues.count - 1
        var idx = -1
        while lo <= hi {
            let mid: Int = (lo + hi) / 2
            if cues[mid].start <= t { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        if idx < 0 { return "" }
        var lines: [String] = []
        var i = idx
        while i >= 0 && idx - i < 8 {
            if cues[i].end > t { lines.insert(cues[i].text, at: 0) }
            i -= 1
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - caption look (global, all videos)

struct CaptionStyle: Equatable {
    var scale: Double = 1
    var color: UInt32 = 0xFFFFFF
    var bgAlpha: Double = 0
    var edge: Int = 1            // 0 none, 1 outline, 2 shadow
    var bold: Bool = true
    var dx: Double = 0           // moved by dragging, as a fraction of the screen width / height
    var dy: Double = 0
}

enum CaptionPrefs {
    private static let d = UserDefaults.standard
    private static func dbl(_ k: String, _ def: Double) -> Double {
        d.object(forKey: "video_caption_" + k) == nil ? def : d.double(forKey: "video_caption_" + k)
    }
    static func load() -> CaptionStyle {
        let def = CaptionStyle()
        var s = CaptionStyle()
        s.scale = dbl("scale", def.scale)
        s.color = d.object(forKey: "video_caption_color") == nil ? def.color : UInt32(truncatingIfNeeded: d.integer(forKey: "video_caption_color"))
        s.bgAlpha = dbl("bg", def.bgAlpha)
        s.edge = d.object(forKey: "video_caption_edge") == nil ? def.edge : d.integer(forKey: "video_caption_edge")
        s.bold = d.object(forKey: "video_caption_bold") == nil ? def.bold : d.bool(forKey: "video_caption_bold")
        s.dx = dbl("dx", def.dx)
        s.dy = dbl("dy", def.dy)
        return s
    }
    static func save(_ s: CaptionStyle) {
        d.set(s.scale, forKey: "video_caption_scale")
        d.set(Int(s.color), forKey: "video_caption_color")
        d.set(s.bgAlpha, forKey: "video_caption_bg")
        d.set(s.edge, forKey: "video_caption_edge")
        d.set(s.bold, forKey: "video_caption_bold")
        d.set(s.dx, forKey: "video_caption_dx")
        d.set(s.dy, forKey: "video_caption_dy")
    }
}

struct CaptionText: View {
    let text: String
    let style: CaptionStyle

    private static let dirs: [CGSize] = [
        CGSize(width: -1, height: -1), CGSize(width: 0, height: -1), CGSize(width: 1, height: -1),
        CGSize(width: -1, height: 0), CGSize(width: 1, height: 0),
        CGSize(width: -1, height: 1), CGSize(width: 0, height: 1), CGSize(width: 1, height: 1),
    ]

    private func line(_ color: Color) -> some View {
        Text(text)
            .font(.system(size: CGFloat(20 * style.scale), weight: style.bold ? .bold : .regular))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
    }

    var body: some View {
        let w: CGFloat = CGFloat(1.6 * style.scale)
        ZStack {
            if style.edge == 1 {
                ForEach(0..<CaptionText.dirs.count, id: \.self) { i in
                    line(Color.black)
                        .offset(x: CaptionText.dirs[i].width * w, y: CaptionText.dirs[i].height * w)
                }
            }
            if style.edge == 2 {
                line(Color(hex: style.color)).shadow(color: .black, radius: 3, x: 2, y: 2)
            } else {
                line(Color(hex: style.color))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Color.black.opacity(style.bgAlpha))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - track panel (audio + subtitles)

struct TrackChoice: Identifiable {
    let id: Int
    let label: String
    var selected: Bool
}

private let panelDim = Color(hex: 0xB0B8C4)
private let panelAcc = Color(hex: 0xFF3B30)

private func fmtOffset(_ ms: Int64) -> String {
    let s: String = String(format: "%+.2fs", Double(ms) / 1000.0)
    return s.replacingOccurrences(of: "+0.00s", with: "0.00s").replacingOccurrences(of: "-0.00s", with: "0.00s")
}

/// Bottom-centre track sheet: Audio on the left, Subtitles on the right, each with a collapsible header.
struct TrackPanel: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var sub: SubState
    let container: CGSize
    @State private var audioOpen = true
    @State private var subOpen = true

    var body: some View {
        let landscape: Bool = container.width > container.height
        let w: CGFloat = min(container.width * (landscape ? 0.7 : 0.94), 880)
        let h: CGFloat = min(container.height * (landscape ? 0.84 : 0.66), 680)
        let stacked: Bool = w < 560
        Group {
            if stacked {
                VStack(spacing: 0) {
                    audioColumn
                    Rectangle().fill(Color.white.opacity(0.27)).frame(height: 1)
                    subtitleColumn
                }
            } else {
                HStack(spacing: 0) {
                    audioColumn
                    Rectangle().fill(Color.white.opacity(0.27)).frame(width: 1)
                    subtitleColumn
                }
            }
        }
        .frame(width: w, height: h)
        .background(Color(hex: 0x111114))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
        .contentShape(Rectangle())
        .onTapGesture { }          // taps inside the panel stay inside
    }

    private var audioColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TrackHeader(title: "Audio", open: audioOpen) { audioOpen.toggle() }
                if audioOpen {
                    ExtAudioActions(model: model)
                    if model.audioChoices.isEmpty {
                        NoTrackNote()
                    } else {
                        TrackItem(selected: model.audioOff && !model.ext.active, label: "Disable track") { model.ext.clear(); model.setAudioOff() }
                        ForEach(model.audioChoices) { c in
                            TrackItem(selected: !model.audioOff && !model.ext.active && c.selected, label: c.label) { model.selectAudio(c.id) }
                        }
                    }
                    ExtAudioEntry(model: model, ext: model.ext)
                }
            }
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var subtitleColumn: some View {
        let embeddedOn: Bool = !model.textOff && model.textChoices.contains(where: { $0.selected })
        let syncOn: Bool = sub.ext != nil && sub.extOn
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TrackHeader(title: "Subtitles", open: subOpen) { subOpen.toggle() }
                if subOpen {
                    VStack(alignment: .leading, spacing: 0) {
                        Button { model.showSubPicker = true } label: {
                            Text("Open subtitle file…").font(.system(size: 17)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button { model.showSubSearch = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold))
                                Text("Search subtitles online…").font(.system(size: 17))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)
                    if model.textChoices.isEmpty && sub.ext == nil {
                        NoTrackNote()
                    } else {
                        TrackItem(selected: !sub.extOn && !embeddedOn, label: "Disable track") {
                            sub.extOn = false
                            model.setTextOff()
                            PlayerModel.setSubPref(false)
                        }
                        if let e = sub.ext {
                            TrackItem(selected: sub.extOn, label: e.name) {
                                sub.extOn = true
                                sub.disabledByExt = true
                                model.setTextOff(remember: false)
                                PlayerModel.setSubPref(true)
                            }
                        }
                        ForEach(model.textChoices) { c in
                            TrackItem(selected: !sub.extOn && !model.textOff && c.selected, label: c.label) {
                                sub.extOn = false
                                model.selectText(c.id)
                                PlayerModel.setSubPref(true)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        if syncOn || embeddedOn {
                            Button {
                                model.showTracks = false
                                model.syncTarget = .subtitle
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .semibold))
                                    Text("Subtitle sync").font(.system(size: 17))
                                    Spacer(minLength: 8)
                                    Text(fmtOffset(syncOn ? sub.offsetMs : sub.embOffsetMs))
                                        .font(.system(size: 15).monospacedDigit()).foregroundStyle(panelDim)
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        Button { model.showCap = true } label: {
                            Text("Customize captions…").font(.system(size: 17)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                }
            }
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct TrackHeader: View {
    let title: String
    let open: Bool
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            HStack {
                Text(title).font(.system(size: 18)).foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .rotationEffect(.degrees(open ? 0 : 180))
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private func fmtClock(_ ms: Int64) -> String {
    let t: Int = Int(ms / 1000)
    return String(format: "%d:%02d", t / 60, t % 60)
}

private struct IntroPill: View {
    let label: String
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(Capsule().fill(Color.white.opacity(enabled ? 0.2 : 0.08)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }
}

private struct TrackItem: View {
    let selected: Bool
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                ZStack {
                    if selected { Text("✓").font(.system(size: 20, weight: .bold)).foregroundStyle(.white) }
                }
                .frame(width: 52)
                Text(label).font(.system(size: 17)).foregroundStyle(selected ? Color.white : panelDim)
                    .lineLimit(2).padding(.trailing, 12)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct NoTrackNote: View {
    var body: some View {
        Text("No track").font(.system(size: 16)).foregroundStyle(panelDim)
            .frame(maxWidth: .infinity).padding(.vertical, 22)
    }
}

/// Open an audio file or search for one (shown above the audio list).
private struct ExtAudioActions: View {
    @ObservedObject var model: PlayerModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { model.showAudioPicker = true } label: {
                Text("Open audio file…").font(.system(size: 17)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { model.showAudioSearch = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold))
                    Text("Search audio online…").font(.system(size: 17))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
    }
}

/// The added audio, with its remove and sync buttons (below the audio list).
private struct ExtAudioEntry: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var ext: ExtAudio
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let n = ext.name {
                TrackItem(selected: true, label: n) { }
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        model.showTracks = false
                        model.syncTarget = .audio
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .semibold))
                            Text("Audio sync").font(.system(size: 17))
                            Spacer(minLength: 8)
                            Text(fmtOffset(ext.offsetMs)).font(.system(size: 15).monospacedDigit()).foregroundStyle(panelDim)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button { ext.clear(deleteCopy: true) } label: {
                        Text("Remove added audio").font(.system(size: 15)).foregroundStyle(panelAcc)
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
            } else {
                Text("An added audio file plays instead of the video's own sound, and its sync can be adjusted.")
                    .font(.system(size: 12)).foregroundStyle(panelDim)
                    .padding(.horizontal, 20).padding(.top, 8)
            }
        }
    }
}

private struct StepRow: View {
    let label: String
    let value: String
    let bigLabel: String
    let smallLabel: String
    let minusBig: () -> Void
    let minus: () -> Void
    let plus: () -> Void
    let plusBig: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 16)).foregroundStyle(.white)
            HStack(spacing: 0) {
                StepPill(label: "−" + bigLabel, action: minusBig)
                StepPill(label: "−" + smallLabel, action: minus)
                Text(value).font(.system(size: 17)).foregroundStyle(.white).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(Color.white.opacity(0.13)).clipShape(RoundedRectangle(cornerRadius: 6))
                    .padding(.horizontal, 4)
                StepPill(label: "+" + smallLabel, action: plus)
                StepPill(label: "+" + bigLabel, action: plusBig)
            }
        }
        .padding(.top, 8)
    }
}

private struct StepPill: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 40)
                .background(Capsule().fill(Color.white.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 3)
    }
}

// MARK: - floating sync panel and skip-intro panel

enum SyncTarget { case audio, subtitle }

private struct FloatPill: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Capsule().fill(Color.white.opacity(0.2)))
        }
        .buttonStyle(.plain)
    }
}

/// Sync controls that float on the right edge, centred, so the picture stays visible while lining things up.
struct SyncFloat: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var sub: SubState
    @ObservedObject var ext: ExtAudio
    let target: SyncTarget
    let container: CGSize

    var body: some View {
        let isSub: Bool = target == .subtitle
        let extSub: Bool = sub.ext != nil && sub.extOn
        let value: Int64 = isSub ? (extSub ? sub.offsetMs : sub.embOffsetMs) : ext.offsetMs
        VStack(spacing: 10) {
            HStack {
                Text(isSub ? "Subtitle sync" : "Audio sync").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Button { model.syncTarget = nil; model.hudBump += 1 } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
            Text(fmtOffset(value)).font(.system(size: 22, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(Color.white.opacity(0.13)).clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) { FloatPill(label: "−1s") { step(-1000, isSub, extSub) }; FloatPill(label: "+1s") { step(1000, isSub, extSub) } }
            HStack(spacing: 8) { FloatPill(label: "−0.1") { step(-100, isSub, extSub) }; FloatPill(label: "+0.1") { step(100, isSub, extSub) } }
            HStack(spacing: 8) { FloatPill(label: "−0.01") { step(-10, isSub, extSub) }; FloatPill(label: "+0.01") { step(10, isSub, extSub) } }
            if value != 0 {
                Button { reset(isSub, extSub) } label: {
                    Text("Reset").font(.system(size: 14)).foregroundStyle(panelAcc).frame(minHeight: 36)
                }
                .buttonStyle(.plain)
            }
            if isSub && extSub {
                Text(String(format: "Speed %.1f%%", sub.speed * 100)).font(.system(size: 14)).foregroundStyle(panelDim).padding(.top, 2)
                HStack(spacing: 6) {
                    FloatPill(label: "−1%") { sub.speed = min(max(sub.speed - 0.01, 0.8), 1.25) }
                    FloatPill(label: "−0.1") { sub.speed = min(max(sub.speed - 0.001, 0.8), 1.25) }
                    FloatPill(label: "+0.1") { sub.speed = min(max(sub.speed + 0.001, 0.8), 1.25) }
                    FloatPill(label: "+1%") { sub.speed = min(max(sub.speed + 0.01, 0.8), 1.25) }
                }
            }
            if isSub && !extSub {
                Text("The video's own subtitles can only be delayed. Open a subtitle file to move them earlier.")
                    .font(.system(size: 11)).foregroundStyle(panelDim).multilineTextAlignment(.leading)
            }
            if !isSub {
                Text("Plus plays the added audio later, minus earlier.").font(.system(size: 11)).foregroundStyle(panelDim)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 4)
        .frame(width: 270)
        .background(Color(hex: 0x111114).opacity(0.94))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 18, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, 20)
    }

    private func step(_ d: Int64, _ isSub: Bool, _ extSub: Bool) {
        if !isSub { ext.offsetMs += d }
        else if extSub { sub.offsetMs += d }
        else { sub.embOffsetMs = max(sub.embOffsetMs + d, 0) }
    }

    private func reset(_ isSub: Bool, _ extSub: Bool) {
        if !isSub { ext.offsetMs = 0 }
        else if extSub { sub.offsetMs = 0 }
        else { sub.embOffsetMs = 0 }
    }
}

/// Skip-intro settings (opened from the button next to CC).
struct IntroPanel: View {
    @ObservedObject var model: PlayerModel
    let container: CGSize

    var body: some View {
        let w: CGFloat = min(container.width * 0.92, 460)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Skip intro & outro").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    Spacer()
                    Button { model.showIntro = false; model.hudBump += 1 } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                if let s = model.introStart, let e = model.introEnd {
                    Text("Button shows from \(fmtClock(s)) to \(fmtClock(e))").font(.system(size: 14)).foregroundStyle(panelDim)
                } else if let s = model.introStart {
                    Text("Starts at \(fmtClock(s)). Play to where it ends, then tap “Intro ends here”.").font(.system(size: 14)).foregroundStyle(panelDim)
                } else {
                    Text("Play to where the intro begins and tap “Intro starts here”. It’s remembered for every episode of the show.")
                        .font(.system(size: 14)).foregroundStyle(panelDim)
                }
                Toggle(isOn: Binding(get: { IntroOnline.enabled }, set: { IntroOnline.enabled = $0 })) {
                    Text("Find intros and outros online automatically").font(.system(size: 15)).foregroundStyle(.white)
                }
                .tint(panelAcc)
                HStack(spacing: 8) {
                    IntroPill(label: "Intro starts here", enabled: true) { model.markIntroStart() }
                    IntroPill(label: "Intro ends here", enabled: model.introStart != nil) { model.markIntroEnd() }
                    if model.introStart != nil {
                        IntroPill(label: "Clear", enabled: true) { model.clearIntro() }
                    }
                }
                Divider().overlay(Color.white.opacity(0.15)).padding(.vertical, 4)
                if let s = model.outroStart {
                    if let e = model.outroEnd {
                        Text("Outro button shows from \(fmtClock(s)) to \(fmtClock(e))").font(.system(size: 14)).foregroundStyle(panelDim)
                    } else {
                        Text("Outro button shows from \(fmtClock(s)) until the end").font(.system(size: 14)).foregroundStyle(panelDim)
                    }
                } else {
                    Text("Play to where the end credits begin and tap “Outro starts here”. It’s remembered for every episode of the show.")
                        .font(.system(size: 14)).foregroundStyle(panelDim)
                }
                HStack(spacing: 8) {
                    IntroPill(label: "Outro starts here", enabled: true) { model.markOutroStart() }
                    if model.outroStart != nil {
                        IntroPill(label: "Clear outro", enabled: true) { model.clearOutro() }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 18).padding(.top, 4)
        }
        .frame(width: w)
        .frame(maxHeight: min(container.height * 0.8, 420))
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(hex: 0x111114))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
        .contentShape(Rectangle())
        .onTapGesture { }
    }
}

// MARK: - caption style dialog

private let captionColors: [UInt32] = [0xFFFFFF, 0xFFEB3B, 0x4DD0E1, 0x69F0AE, 0xFFB74D, 0xFF80AB]

/// Caption look for every video: size, colour, background, edge, bold. Saved as you change it.
struct CaptionDialog: View {
    let style: CaptionStyle
    let onChange: (CaptionStyle) -> Void
    let onClose: () -> Void

    private func scaleBinding() -> Binding<Double> {
        Binding<Double>(get: { style.scale }, set: { v in var s = style; s.scale = v; onChange(s) })
    }
    private func bgBinding() -> Binding<Double> {
        Binding<Double>(get: { style.bgAlpha }, set: { v in var s = style; s.bgAlpha = v; onChange(s) })
    }
    private func boldBinding() -> Binding<Bool> {
        Binding<Bool>(get: { style.bold }, set: { v in var s = style; s.bold = v; onChange(s) })
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture { onClose() }
            VStack(alignment: .leading, spacing: 0) {
                Text("Caption style").font(.system(size: 22)).foregroundStyle(.white).padding(.bottom, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Spacer(); CaptionText(text: "Caption preview", style: style); Spacer() }.padding(.bottom, 10)
                        Text("Size  \(Int((style.scale * 100).rounded()))%").font(.system(size: 13)).foregroundStyle(panelDim)
                        Slider(value: scaleBinding(), in: 0.5...3)
                        Text("Text colour").font(.system(size: 13)).foregroundStyle(panelDim)
                        HStack(spacing: 10) {
                            ForEach(captionColors, id: \.self) { c in
                                Button { var s = style; s.color = c; onChange(s) } label: {
                                    ZStack {
                                        Circle().fill(Color(hex: c))
                                        if style.color == c {
                                            Circle().stroke(panelAcc, lineWidth: 2)
                                            Text("✓").font(.system(size: 16, weight: .bold)).foregroundStyle(.black)
                                        }
                                    }
                                    .frame(width: 34, height: 34)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 8)
                        Text("Background  \(Int((style.bgAlpha * 100).rounded()))%").font(.system(size: 13)).foregroundStyle(panelDim)
                        Slider(value: bgBinding(), in: 0...1)
                        Text("Edge").font(.system(size: 13)).foregroundStyle(panelDim)
                        HStack(spacing: 8) {
                            edgeChip(0, "None")
                            edgeChip(1, "Outline")
                            edgeChip(2, "Shadow")
                        }
                        .padding(.vertical, 8)
                        Toggle(isOn: boldBinding()) { Text("Bold").font(.system(size: 16)).foregroundStyle(.white) }
                            .padding(.vertical, 6)
                        Button { var s = style; s.dx = 0; s.dy = 0; onChange(s) } label: {
                            Text("Move position back to default").font(.system(size: 14)).foregroundStyle(panelAcc).padding(.vertical, 8)
                        }
                        .padding(.top, 6)
                    }
                }
                .frame(maxHeight: 420)
                HStack {
                    Spacer()
                    Button { onChange(CaptionStyle()) } label: {
                        Text("Reset all").font(.system(size: 15, weight: .medium)).foregroundStyle(panelDim).padding(10)
                    }
                    Button(action: onClose) {
                        Text("Done").font(.system(size: 15, weight: .medium)).foregroundStyle(panelAcc).padding(10)
                    }
                }
                .padding(.top, 8)
            }
            .padding(24)
            .frame(width: 380)
            .background(RoundedRectangle(cornerRadius: 28).fill(Color(hex: 0x1A1523)))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { }
        }
    }

    private func edgeChip(_ k: Int, _ name: String) -> some View {
        Button { var s = style; s.edge = k; onChange(s) } label: {
            Text(name).font(.system(size: 14)).foregroundStyle(style.edge == k ? Color.black : Color.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().fill(style.edge == k ? panelAcc : Color.white.opacity(0.2)))
        }
        .buttonStyle(.plain)
    }
}
