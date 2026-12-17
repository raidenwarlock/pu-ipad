import SwiftUI
import AVFoundation
import UIKit

// MARK: - "Watch Next": suggestions for the player, taken from the linked / added folders only
//
// - Playing a movie        → only other movies.
// - Playing a series ep.   → only the other episodes of that series, in order (next ones first).
// - Short videos never show: under 18 min is never suggested; 18–30 min is accepted only when it is
//   clearly an episode (episode marker in its name, or it sits with sibling files of a similar length).
// - The file name is only ONE clue. Folder layout, shared name stems and duration clustering are used too,
//   so messed-up names still end up in the right series.

struct VideoSuggestion: Identifiable, Hashable {
    let video: Video
    let label: String            // "S01E03", "Episode 3" or ""
    let progress: Double         // 0..1 when partly watched
    let leftMs: Int64            // time left when partly watched
    var id: String { video.rel }
}

struct VideoSuggestResult {
    var items: [VideoSuggestion] = []
    var isSeries = false
    var heading = "Watch Next"
    /// Library order used when one of the suggestions is picked from a series (so prev / next follow the episodes).
    var playlist: [Video] = []
}

enum VideoSuggest {
    /// Never suggested, whatever the file looks like.
    static let hardFloorMs: Int64 = 18 * 60_000
    /// A movie (or anything not clearly an episode) must be at least this long.
    static let movieMinMs: Int64 = 30 * 60_000
    /// Episodes can be as short as the hard floor, but only when corroborated.
    static let maxResults = 20

    // MARK: file-name clues

    private struct Marker { var show: String?; var season: Int?; var episode: Int }

    private static func rx(_ p: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let epRx = rx("(?:^|[^a-z0-9])(?:ep(?:isode)?|e)[\\s._\\-]*(\\d{1,3})(?![0-9a-z])")
    private static let seasonFolderRx = rx("^(?:season|series|saison|temporada|staffel|s)[\\s._\\-]*(\\d{1,2})$")
    private static let seasonInNameRx = rx("(?:season|series|saison)[\\s._\\-]*(\\d{1,2})")
    private static let personalRxs: [NSRegularExpression] = [
        "^(img|vid|pxl|mvi|dsc|mov|gopr|gh\\d|dji|trim|screen[\\s._\\-]?recording|screenrecording|recording|whatsapp|wa\\d|snapchat|signal|telegram|video[\\s._\\-]?\\d|clip[\\s._\\-]?\\d|capture|reel|story|insta)",
        "^\\d{4}[\\-._ ]\\d{2}[\\-._ ]\\d{2}",
        "^\\d{8}[_\\- ]\\d{4,}",
        "^(?:20|19)\\d{6}",
        "^[a-f0-9\\-]{24,}$",
    ].compactMap { rx($0) }

    private static func first(_ re: NSRegularExpression?, _ s: String) -> [String]? {
        guard let re else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { let r = m.range(at: $0); return r.location == NSNotFound ? "" : ns.substring(with: r) }
    }

    private static func looksPersonal(_ v: Video) -> Bool {
        let base = v.displayTitle
        return personalRxs.contains { first($0, base) != nil }
    }

    private static func seasonFromFolders(_ v: Video) -> Int? {
        for part in v.folder.split(separator: "/").reversed() {
            if let g = first(seasonFolderRx, String(part).trimmingCharacters(in: .whitespaces)), let n = Int(g[1]) { return n }
            if let g = first(seasonInNameRx, String(part)), let n = Int(g[1]) { return n }
        }
        return nil
    }

    private static func marker(_ v: Video) -> Marker? {
        if let e = VideoNaming.episode(v.title) {
            return Marker(show: e.show, season: e.season, episode: e.episode)
        }
        let base = v.displayTitle
        if let g = first(epRx, base), let n = Int(g[1]) {
            let s = first(seasonInNameRx, base).flatMap { Int($0[1]) } ?? seasonFromFolders(v)
            return Marker(show: nil, season: s, episode: n)
        }
        return nil
    }

    /// File name with numbers, quality tags and punctuation removed: "Show 01 1080p" and "Show 02 720p" share a stem.
    private static func stem(_ v: Video) -> String {
        var t = v.displayTitle.lowercased()
        let junk = ["2160p", "1080p", "720p", "576p", "480p", "4k", "x264", "x265", "h264", "h265", "hevc", "bluray", "brrip", "webrip", "web-dl", "hdrip", "dvdrip", "aac", "ac3", "10bit"]
        for j in junk { t = t.replacingOccurrences(of: j, with: " ") }
        let keep = t.unicodeScalars.map { CharacterSet.letters.contains($0) ? Character($0) : " " }
        return String(keep).split(separator: " ").joined(separator: " ")
    }

    private static func showKey(_ v: Video) -> String? { marker(v)?.show.flatMap { $0.isEmpty ? nil : $0 } }

    private static func sameShow(_ a: String, _ b: String) -> Bool {
        let x = a.replacingOccurrences(of: " ", with: ""), y = b.replacingOccurrences(of: " ", with: "")
        return x == y || x.hasPrefix(y) || y.hasPrefix(x)
    }

    /// Letters and digits only, so "The.Boys", "the boys" and "The Boys" are one show.
    private static func showNorm(_ s: String) -> String {
        return String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map { Character($0) })
    }

    /// Stricter than sameShow: used to pull episodes in from OTHER folders, so only the same show name (or a long shared start) counts.
    private static func sameShowStrict(_ a: String, _ b: String) -> Bool {
        let x = showNorm(a), y = showNorm(b)
        if x.isEmpty || y.isEmpty { return false }
        if x == y { return true }
        let short: String = x.count <= y.count ? x : y
        let long: String = x.count <= y.count ? y : x
        return short.count >= 8 && long.hasPrefix(short)
    }

    private static func median(_ a: [Int64]) -> Int64 {
        guard !a.isEmpty else { return 0 }
        let s = a.sorted()
        return s[s.count / 2]
    }

    // MARK: duration (cache first, then read the file, only for the few candidates that need it)

    private static func readDuration(_ i: Int, _ url: URL) async -> (Int, Int64) {
        if MKVProbe.handles(url) {
            let ms = await Task.detached { MKVProbe.durationMs(url: url) }.value
            return (i, ms)
        }
        let d = (try? await AVURLAsset(url: url).load(.duration)) ?? .zero
        return (i, d.isNumeric && d.seconds.isFinite ? Int64(d.seconds * 1000) : 0)
    }

    private static func fillDurations(_ list: [Video]) async -> [Video] {
        var out = list
        let cache = DurationCache.load()
        for i in out.indices where out[i].durationMs == 0 {
            if let c = cache[out[i].rel], c.size == out[i].size, c.ms > 0 { out[i].durationMs = c.ms }
        }
        let todo = out.indices.filter { out[$0].durationMs == 0 }
        guard !todo.isEmpty else { return out }
        var found: [Int: Int64] = [:]
        let jobs: [(Int, URL)] = todo.map { ($0, out[$0].url) }
        await withTaskGroup(of: (Int, Int64).self) { group in
            var next = 0
            while next < min(4, jobs.count) {
                let (i, u) = jobs[next]; next += 1
                group.addTask { await readDuration(i, u) }
            }
            while let (i, ms) = await group.next() {
                if ms > 0 { found[i] = ms }
                if next < jobs.count {
                    let (j, u) = jobs[next]; next += 1
                    group.addTask { await readDuration(j, u) }
                }
            }
        }
        if !found.isEmpty {
            var c = DurationCache.load()
            for (i, ms) in found { out[i].durationMs = ms; c[out[i].rel] = DurationCache.Entry(size: out[i].size, ms: ms) }
            DurationCache.save(c)
        }
        return out
    }

    // MARK: is this video part of a series?

    /// Videos of the same folder that look like episodes of one thing (nothing but the folder / stem / length is used).
    private static func folderSeries(for v: Video, in siblings: [Video]) -> [Video] {
        let known = siblings.filter { $0.durationMs >= hardFloorMs && !looksPersonal($0) }
        // 1) the same name stem ("Episode 01", "Show - 02 - Title" → "episode" / "show title" ...): at least 3 files
        let st = stem(v)
        if st.count >= 3 {
            let same = known.filter { stem($0) == st }
            if same.count >= 3 { return same }
        }
        // 2) a folder of similar-length files that are TV length, not film length (≥ 4 files)
        let durs = known.map { $0.durationMs }
        let med = median(durs)
        if known.count >= 4, med >= hardFloorMs, med <= 75 * 60_000 {
            let close = known.filter { Double($0.durationMs) >= Double(med) * 0.7 && Double($0.durationMs) <= Double(med) * 1.35 }
            if close.count >= 4, close.contains(where: { $0.rel == v.rel }) || Double(v.durationMs) >= Double(med) * 0.7 && Double(v.durationMs) <= Double(med) * 1.35 {
                return close
            }
        }
        return []
    }

    /// The folder a series lives in ("Show/Season 2/x.mp4" → "Show"); the top folder is never a whole-library series.
    private static func seriesRoot(_ v: Video) -> String {
        var parts = v.folder.split(separator: "/").map(String.init)
        if let last = parts.last, first(seasonFolderRx, last) != nil || first(seasonInNameRx, last) != nil, parts.count > 1 { parts.removeLast() }
        return parts.joined(separator: "/")
    }

    // MARK: main entry

    static func compute(current: Video, library: [Video]) async -> VideoSuggestResult {
        let pool = library.filter { $0.rel != current.rel }

        // the current video's own length
        var me = current
        if me.durationMs == 0 { me = await fillDurations([current]).first ?? current }

        // ---- is the current video an episode? (marker in the name, or folder-based clues)
        let curMarker = marker(me)
        let inFolder = pool.filter { $0.folder == me.folder }
        let folderBare = await fillDurations(inFolder.filter { $0.durationMs == 0 }.prefix(60).map { $0 })
        var folderAll = inFolder.map { v in folderBare.first(where: { $0.rel == v.rel }) ?? v } + [me]
        folderAll = folderAll.filter { $0.durationMs > 0 || $0.rel == me.rel }
        let cluster = curMarker == nil ? folderSeries(for: me, in: folderAll) : []
        let episodic = curMarker != nil || !cluster.isEmpty

        if episodic { return await seriesResult(current: me, marker: curMarker, cluster: cluster, library: pool) }
        return await movieResult(current: me, library: pool)
    }

    // MARK: series

    private static func seriesResult(current: Video, marker curMarker: Marker?, cluster: [Video], library: [Video]) async -> VideoSuggestResult {
        let root = seriesRoot(current)
        var cand: [Video]
        if !cluster.isEmpty {
            cand = cluster.filter { $0.rel != current.rel }
        } else {
            // same series folder (and its season sub-folders); a file in the top folder only matches its own folder
            cand = library.filter { v in
                if root.isEmpty { return v.folder.isEmpty }
                return v.folder == root || v.folder.hasPrefix(root + "/")
            }
            // drop files that clearly belong to a different show; files with messy names stay
            if let key = curMarker?.show, !key.isEmpty {
                cand = cand.filter { v in
                    guard let k = showKey(v) else { return true }
                    return sameShow(k, key)
                }
            }
            cand = cand.filter { !looksPersonal($0) }

            // episodes of the same show that sit in OTHER folders (another season folder, a different download folder,
            // another linked folder): found by the show name + a real season/episode number in their file name
            if let key = curMarker?.show, key.count >= 2 {
                let have = Set(cand.map { $0.rel })
                var others: [Video] = []
                for v in library where !have.contains(v.rel) {
                    guard let e = VideoNaming.episode(v.title), !e.show.isEmpty, sameShowStrict(e.show, key), !looksPersonal(v) else { continue }
                    others.append(v)
                    if others.count >= 250 { break }
                }
                cand += others
            }
        }
        cand = await fillDurations(Array(cand.prefix(450)))
        cand = cand.filter { $0.durationMs >= hardFloorMs }

        let curDur = current.durationMs
        let refMs = median(cand.map { $0.durationMs } + (curDur > 0 ? [curDur] : []))
        let hasEpMarkers = cand.contains { marker($0) != nil }

        // a short video joins only when corroborated: it has an episode marker (and the series has others like it)
        // or it is about as long as the rest of the series
        let candCount = cand.count
        cand = cand.filter { v in
            if v.durationMs >= movieMinMs { return true }
            let sizeOK = refMs > 0 && Double(v.durationMs) >= Double(refMs) * 0.6 && Double(v.durationMs) <= Double(refMs) * 1.5
            return sizeOK && (marker(v) != nil || hasEpMarkers || !cluster.isEmpty || candCount >= 3)
        }

        // the current video itself must be believable as an episode; a lone short clip gets no suggestions
        if curDur > 0 && curDur < hardFloorMs { return VideoSuggestResult() }
        if curDur > 0 && curDur < movieMinMs && !(curMarker != nil || !cluster.isEmpty) { return VideoSuggestResult() }

        var all = cand + [current]
        all.sort { order($0, $1) }
        let hist = Dictionary(VideoHistory.load().map { ($0.uri, $0) }, uniquingKeysWith: { a, _ in a })
        let idx = all.firstIndex(where: { $0.rel == current.rel }) ?? 0
        let ordered = Array(all[(idx + 1)...]) + Array(all[..<idx])      // what comes next, then what came before

        let items = ordered.prefix(maxResults).map { v in
            suggestion(v, label: episodeLabel(v), hist: hist["lib:" + v.rel])
        }
        let showName = (curMarker?.show).flatMap { $0.isEmpty ? nil : $0.capitalized }
        return VideoSuggestResult(items: Array(items), isSeries: true,
                                  heading: showName.map { "Next episodes · " + $0 } ?? "Next episodes",
                                  playlist: all)
    }

    private static func episodeNumberFromName(_ v: Video) -> Int? {
        // no marker: use the last number in the name that isn't a quality tag / year
        var t = v.displayTitle.lowercased()
        for j in ["2160p", "1080p", "720p", "576p", "480p", "x264", "x265", "h264", "h265", "10bit", "5.1", "7.1"] { t = t.replacingOccurrences(of: j, with: " ") }
        guard let re = try? NSRegularExpression(pattern: "(?<![0-9])(\\d{1,3})(?![0-9])") else { return nil }
        let ns = t as NSString
        let ms = re.matches(in: t, options: [], range: NSRange(location: 0, length: ns.length))
        return ms.last.flatMap { Int(ns.substring(with: $0.range(at: 1))) }
    }

    private static func sortKey(_ v: Video) -> (Int, Int) {
        if let m = marker(v) { return (m.season ?? seasonFromFolders(v) ?? 1, m.episode) }
        return (seasonFromFolders(v) ?? 1, episodeNumberFromName(v) ?? Int.max)
    }

    private static func order(_ a: Video, _ b: Video) -> Bool {
        let ka = sortKey(a), kb = sortKey(b)
        if ka.0 != kb.0 { return ka.0 < kb.0 }
        if ka.1 != kb.1 { return ka.1 < kb.1 }
        return a.rel.localizedStandardCompare(b.rel) == .orderedAscending
    }

    private static func episodeLabel(_ v: Video) -> String {
        guard let m = marker(v) else { return "" }
        if let s = m.season ?? seasonFromFolders(v) { return String(format: "S%02dE%02d", s, m.episode) }
        return "Episode \(m.episode)"
    }

    // MARK: movies

    private static func movieResult(current: Video, library: [Video]) async -> VideoSuggestResult {
        // a short personal-looking clip gets no suggestions at all
        if current.durationMs > 0 && current.durationMs < hardFloorMs { return VideoSuggestResult() }
        if current.durationMs > 0 && current.durationMs < movieMinMs && looksPersonal(current) { return VideoSuggestResult() }

        var cand = library.filter { !looksPersonal($0) && marker($0) == nil }
        // same folder first, then the rest; lengths are read only for the files that are needed
        cand.sort { ($0.folder == current.folder ? 0 : 1, $0.title.lowercased()) < ($1.folder == current.folder ? 0 : 1, $1.title.lowercased()) }
        cand = await fillDurations(Array(cand.prefix(120)))
        cand = cand.filter { $0.durationMs >= movieMinMs }

        // drop everything that belongs to a series folder / name stem (files with messy names included)
        let byFolder = Dictionary(grouping: library, by: { $0.folder })
        var seriesRels = Set<String>()
        for (_, vids) in byFolder {
            let withDur = vids.map { v in cand.first(where: { $0.rel == v.rel }) ?? v }.filter { $0.durationMs > 0 }
            for v in withDur where folderSeries(for: v, in: withDur).contains(where: { $0.rel == v.rel }) { seriesRels.insert(v.rel) }
        }
        cand = cand.filter { !seriesRels.contains($0.rel) }

        let hist = Dictionary(VideoHistory.load().map { ($0.uri, $0) }, uniquingKeysWith: { a, _ in a })
        let items = cand.map { suggestion($0, label: "", hist: hist["lib:" + $0.rel]) }
        // unfinished first, then the same folder, then the rest (already in that folder / title order)
        let sorted = items.enumerated().sorted { a, b in
            let pa = a.element.progress > 0 ? 0 : 1, pb = b.element.progress > 0 ? 0 : 1
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map { $0.element }
        return VideoSuggestResult(items: Array(sorted.prefix(maxResults)), isSeries: false, heading: "Watch Next", playlist: [])
    }

    private static func suggestion(_ v: Video, label: String, hist: HistoryItem?) -> VideoSuggestion {
        let p = hist?.progress ?? 0
        let left = p > 0 ? Swift.max((hist?.durationMs ?? 0) - (hist?.positionMs ?? 0), 0) : 0
        return VideoSuggestion(video: v, label: label, progress: p, leftMs: left)
    }
}

// MARK: - the row shown over the player

struct PlayerWatchNext: View {
    @ObservedObject var model: PlayerModel
    let container: CGSize
    @State private var drag: CGFloat = 0

    var body: some View {
        let landscape = container.width > container.height
        let cardW: CGFloat = landscape ? 220 : 180
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                Capsule().fill(Color.white.opacity(0.35)).frame(width: 40, height: 4)
                    .frame(maxWidth: .infinity)
                HStack {
                    Text(model.trayHeading).font(.system(size: 18, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    Button { model.dismissNext() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(Circle().fill(Color.white.opacity(0.18)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(model.trayItems) { s in
                            Button { model.tapSuggestion(s) } label: {
                                WatchNextCard(s: s, width: cardW, filling: model.autoNextId == s.id)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.top, 16).padding(.bottom, 22)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.92)], startPoint: .top, endPoint: .center))
            .contentShape(Rectangle())
            .onTapGesture { }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { v in
                        if v.translation.height > 0 && v.translation.height > abs(v.translation.width) { drag = v.translation.height }
                        else { drag = 0 }
                    }
                    .onEnded { v in
                        if v.translation.height > 70 || v.predictedEndTranslation.height > 180 { model.dismissNext() }
                        else { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { drag = 0 } }
                    }
            )
        }
        .offset(y: drag)
    }
}

/// A sliver of the Watch Next tray at the bottom of the screen while the controls are showing.
struct PlayerWatchNextPeek: View {
    @ObservedObject var model: PlayerModel
    let container: CGSize
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.white.opacity(0.35)).frame(width: 36, height: 4).padding(.top, 2)
            HStack(spacing: 8) {
                Image(systemName: "safari").font(.system(size: 15))
                Text("Watch Next").font(.system(size: 15, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.up").font(.system(size: 13, weight: .bold)).opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.top, 6)
        }
        .frame(height: 40, alignment: .top)
        .contentShape(Rectangle())
        .offset(y: drag)
        .onTapGesture { model.showNext = true; model.hudBump += 1 }
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { v in drag = min(0, max(v.translation.height, -40)) }
                .onEnded { v in
                    if v.translation.height < -24 || v.predictedEndTranslation.height < -120 {
                        model.showNext = true
                        model.hudBump += 1
                    }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { drag = 0 }
                }
        )
    }
}

/// The circle that fills up over the next video; when it is full that video starts. Tapping the card cancels it.
private struct AutoFillRing: View {
    @State private var f: CGFloat = 0
    var body: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.55))
            Circle().stroke(Color.white.opacity(0.25), lineWidth: 4)
            Circle().trim(from: 0, to: f)
                .stroke(VP.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 48, height: 48)
        .onAppear { withAnimation(.linear(duration: kAutoNextSeconds)) { f = 1 } }
    }
}

private struct WatchNextCard: View {
    let s: VideoSuggestion
    let width: CGFloat
    var filling: Bool = false
    @State private var img: UIImage? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                Color(hex: 0x1C1C20)
                if let img { Image(uiImage: img).resizable().scaledToFill() }
                Image(systemName: "play.fill").font(.system(size: 14)).foregroundStyle(.white).padding(8)
                if filling {
                    AutoFillRing().frame(maxWidth: .infinity, maxHeight: .infinity).transition(.opacity)
                }
                if s.progress > 0 {
                    GeometryReader { g in
                        VStack { Spacer(); ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.3))
                            Rectangle().fill(VP.accent).frame(width: g.size.width * s.progress)
                        }.frame(height: 3) }
                    }
                }
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(s.video.displayTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                .frame(width: width, alignment: .leading)
            Text(filling ? "Starting… tap to cancel" : subtitle).font(.system(size: 12)).foregroundStyle(Color.white.opacity(filling ? 0.9 : 0.65)).lineLimit(1)
                .frame(width: width, alignment: .leading)
        }
        .task(id: s.id) {
            let key = "lib:" + s.video.rel
            img = VideoThumbs.peek(key)
            if img == nil { img = await VideoThumbs.load(key: key, url: s.video.url) }
        }
    }

    private var subtitle: String {
        if s.progress > 0 {
            let m = Int(s.leftMs / 60_000)
            let left = m >= 60 ? "\(m / 60)h \(m % 60)m left" : "\(max(m, 1))m left"
            return (s.label.isEmpty ? "" : s.label + " · ") + "Continue · " + left
        }
        let m = Int(s.video.durationMs / 60_000)
        let len = m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
        return (s.label.isEmpty ? "" : s.label + " · ") + len
    }
}
