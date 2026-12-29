import SwiftUI

/// A song of a playlist, by name only.
struct Wanted { let title: String; let artist: String }

/// Songs "Find on…" could not find for a playlist.
enum MissingStore {
    static func key(_ n: String) -> String { "music_missing_" + n }
    static func get(_ n: String) -> [String] { UserDefaults.standard.stringArray(forKey: key(n)) ?? [] }
    static func set(_ n: String, _ v: [String]) {
        if v.isEmpty { UserDefaults.standard.removeObject(forKey: key(n)) } else { UserDefaults.standard.set(v, forKey: key(n)) }
    }
}

enum PlaylistMatch {
    static let versions = ["slowed", "reverb", "sped up", "nightcore", "remix", "cover", "karaoke", "instrumental", "live", "8d", "mashup"]

    static func words(_ t: String) -> [String] { t.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty } }
    static func plain(_ t: String) -> String { words(t).joined(separator: " ") }

    /// (song name, first artist). "Artist - Title" names are split.
    static func split(_ w: Wanted) -> (title: String, artist: String) {
        var artist = (w.artist.components(separatedBy: CharacterSet(charactersIn: "|,&")).first ?? "").trimmingCharacters(in: .whitespaces)
        if artist.lowercased().contains("unknown") { artist = "" }
        var title = w.title.replacingOccurrences(of: #"\(.*?\)|\[.*?\]| - (from|remaster|radio edit|single version).*"#, with: " ",
                                                 options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        if let r = title.range(of: " - ") {
            artist = String(title[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            title = String(title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return (title, artist)
    }

    /// The closest result, or nil when none is clearly the same song.
    static func best(_ w: Wanted, _ found: [OnlineSong]) -> OnlineSong? {
        let s = split(w)
        let t = plain(s.title), a = plain(s.artist), original = " " + plain(w.title) + " "
        if t.isEmpty { return nil }
        var pick: (song: OnlineSong, score: Int)? = nil
        for (i, c) in found.enumerated() {
            let name = " " + plain(c.title) + " "
            if !name.contains(" " + t + " ") { continue }
            let byArtist = !a.isEmpty && (plain(c.artist).contains(a) || name.contains(a))
            let exact = plain(split(Wanted(title: c.title, artist: c.artist)).title) == t
            if !byArtist && !(exact && a.isEmpty) { continue }
            // a different version is not "the song"
            if versions.contains(where: { name.contains(" \($0) ") != original.contains(" \($0) ") }) { continue }
            let score = (exact ? 100 : 0) - i
            if pick == nil || score > pick!.score { pick = (c, score) }
        }
        return pick?.song
    }

    /// For a typed line: the result sharing most words; a version that was not asked for counts against it.
    static func closest(_ line: String, _ found: [OnlineSong]) -> OnlineSong? {
        let asked = words(line)
        if asked.isEmpty { return nil }
        let text = " " + asked.joined(separator: " ") + " "
        var pick: (song: OnlineSong, score: Double)? = nil
        for (i, s) in found.enumerated() {
            let title = words(s.title)
            let all = Set(title + words(s.artist))
            let share = Double(asked.filter { all.contains($0) }.count) / Double(asked.count)
            if share < 0.6 { continue }
            let name = " " + title.joined(separator: " ") + " "
            let unwanted = versions.filter { name.contains(" \($0) ") && !text.contains(" \($0) ") }.count
            let score = share * 10 - Double(unwanted * 3) - Double(i) * 0.05
            if pick == nil || score > pick!.score { pick = (s, score) }
        }
        return pick?.song
    }
}

/// Website history: note what is there before the app searches, and remove only what it added.
@MainActor
enum HistoryGuard {
    static func note(_ sites: [WebSite], _ terms: [String]) async -> [(WebSite, Set<String>)] {
        var out: [(WebSite, Set<String>)] = []
        for w in sites { if let had = await WebEngine.history(w, terms, remove: false) { out.append((w, had)) } }
        return out
    }
    /// On its own task, so it still runs when the caller is cancelled.
    static func clean(_ before: [(WebSite, Set<String>)], _ terms: [String]) {
        Task { @MainActor in
            for (w, had) in before {
                let mine = terms.filter { !had.contains($0) }
                if !mine.isEmpty { _ = await WebEngine.history(w, mine, remove: true) }
            }
        }
    }
}

// MARK: - a pasted list of song names

@MainActor
final class BulkSearch: ObservableObject {
    @Published var lines: [String] = []
    @Published var found: [OnlineSong?] = []
    private var job: Task<Void, Never>?
    var running: Bool { found.count < lines.count }

    func stop() { job?.cancel(); lines = []; found = [] }

    func start(_ sources: [OnlineSource], _ wanted: [String]) {
        if wanted == lines { return }
        stop()
        lines = wanted
        job = Task { @MainActor in
            let sites = OnlinePrefs.webSites.filter { w in sources.contains { $0.id == "web:" + w.id } }
            let before = await HistoryGuard.note(sites, wanted)
            defer { HistoryGuard.clean(before, wanted) }
            for line in wanted {
                let r = await OnlineSearch.merged(sources, line).songs
                if Task.isCancelled { return }
                found.append(PlaylistMatch.closest(line, r.filter { !AdFilter.isAd($0) }))
            }
        }
    }
}

struct BulkList: View {
    @ObservedObject var bulk: BulkSearch
    @EnvironmentObject var online: OnlinePlayer

    var body: some View {
        let songs = bulk.found.compactMap { $0 }
        LazyVStack(spacing: 0) {
            HStack {
                Text(bulk.running ? "Searching \(bulk.found.count + 1) of \(bulk.lines.count)…" : "Found \(songs.count) of \(bulk.lines.count)")
                    .font(.system(size: 14))
                Spacer()
                if !songs.isEmpty { Button("Play all") { online.play(songs, start: 0) } }
            }
            .foregroundStyle(Color.ink).padding(.horizontal, 16).padding(.vertical, 10)
            ForEach(Array(bulk.found.enumerated()), id: \.offset) { i, song in
                let line = i < bulk.lines.count ? bulk.lines[i] : ""
                HStack(spacing: 12) {
                    if let song { OnlineThumb(url: song.artwork, size: 52, corner: 10) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song?.title ?? "Not found").font(.system(size: 15)).lineLimit(1).opacity(song == nil ? 0.5 : 1)
                        Text(song.map { $0.artist.isEmpty ? "for “\(line)”" : "\($0.artist) · for “\(line)”" } ?? "for “\(line)”")
                            .font(.system(size: 12)).opacity(0.55).lineLimit(1)
                    }
                    Spacer()
                }
                .foregroundStyle(Color.ink).padding(.horizontal, 16).padding(.vertical, 8)
                .contentShape(Rectangle())
                .onTapGesture { if let song, let at = songs.firstIndex(where: { $0.id == song.id }) { online.play(songs, start: at) } }
            }
        }
        .padding(.bottom, 90)
    }
}

// MARK: - find a playlist's songs on another source

struct FindSheet: View {
    let name: String
    let songs: [Wanted]
    @EnvironmentObject var st: MusicSettings
    @Environment(\.dismiss) private var dismiss
    @State private var job: Task<Void, Never>? = nil
    @State private var status = ""
    @State private var lost: [String] = []

    var body: some View {
        NavigationStack {
            List {
                if job == nil {
                    let sources = OnlineSource.all(st.onlineSources)
                    if sources.isEmpty { Text("Add a source first, under Online sources.") }
                    ForEach(sources, id: \.id) { s in Button(s.name) { start(s) } }
                } else {
                    Text(status)
                    if !lost.isEmpty { Section("Not found") { ForEach(lost, id: \.self) { Text($0).textSelection(.enabled) } } }
                }
            }
            .navigationTitle(job == nil ? "Find these songs on…" : name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
        }
        .onDisappear { job?.cancel() }
    }

    private func start(_ source: OnlineSource) {
        status = "Getting ready…"
        job = Task { @MainActor in
            let mixed = MixedStore.shared
            var target = "\(name) (\(source.name))"
            var n = 2
            while mixed.lists[target] != nil { target = "\(name) (\(source.name)) \(n)"; n += 1 }
            let queries: [String] = songs.map { w in
                let s = PlaylistMatch.split(w)
                return "\(s.title) \(s.artist)".trimmingCharacters(in: .whitespaces)
            }
            let before = await HistoryGuard.note(OnlinePrefs.webSites.filter { source.id == "web:" + $0.id }, queries)
            defer { HistoryGuard.clean(before, queries) }
            var added = 0
            var missing: [String] = []
            for (i, w) in songs.enumerated() {
                status = "Searching \(i + 1) of \(songs.count) · \(added) found"
                let found = await OnlineSearch.merged([source], queries[i]).songs
                if Task.isCancelled { return }
                if let hit = PlaylistMatch.best(w, found) { mixed.create(target); mixed.add(target, [MixedItem(online: hit)]); added += 1 }
                else { missing.append(w.title) }
            }
            if !missing.isEmpty { mixed.create(target); MissingStore.set(target, missing) }
            status = added == 0 ? "No matching songs on \(source.name)." : "Added \(added) of \(songs.count) to “\(target)”."
            lost = missing
        }
    }
}

/// The names that were not found: each can be copied, renamed or deleted.
struct MissingSongs: View {
    let playlist: String
    @State private var names: [String] = []
    @State private var editing: Int? = nil
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !names.isEmpty {
                HStack {
                    Text("Not found (\(names.count))")
                    Spacer()
                    Button("Copy all") { UIPasteboard.general.string = names.joined(separator: "\n") }
                }
                ForEach(Array(names.enumerated()), id: \.offset) { i, song in
                    if editing == i {
                        TextField("Name", text: $text).textFieldStyle(.roundedBorder)
                        HStack {
                            Button("Save") {
                                if !text.trimmingCharacters(in: .whitespaces).isEmpty { names[i] = text.trimmingCharacters(in: .whitespaces); MissingStore.set(playlist, names) }
                                editing = nil
                            }
                            Button("Cancel") { editing = nil }
                        }
                    } else {
                        Text(song).textSelection(.enabled)
                        HStack(spacing: 20) {
                            Button("Copy") { UIPasteboard.general.string = song }
                            Button("Rename") { editing = i; text = song }
                            Button("Delete", role: .destructive) { names.remove(at: i); MissingStore.set(playlist, names); editing = nil }
                        }
                        .font(.system(size: 13))
                    }
                }
            }
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { names = MissingStore.get(playlist) }
    }
}

/// Puts several playlists into a new one. A song that appears twice is kept once; the originals stay.
struct MergeSheet: View {
    let songs: [Song]
    @EnvironmentObject var ui: MusicUI
    @Environment(\.dismiss) private var dismiss
    @State private var chosen = Set<String>()
    @State private var target = "Merged playlist"

    var body: some View {
        NavigationStack {
            List {
                TextField("Name", text: $target)
                ForEach(MixedStore.shared.names, id: \.self) { p in
                    Button {
                        if chosen.contains(p) { chosen.remove(p) } else { chosen.insert(p) }
                    } label: {
                        HStack { Image(systemName: chosen.contains(p) ? "checkmark.circle.fill" : "circle"); Text(p) }
                    }
                }
            }
            .navigationTitle("Merge playlists").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Merge") { merge() }.disabled(chosen.count < 2) }
            }
        }
    }

    private func merge() {
        let mixed = MixedStore.shared
        let n = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty || mixed.lists[n] != nil { ui.toast("Pick a new name"); return }
        let byId = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        var removed = 0
        var out: [MixedItem] = []
        for name in mixed.names where chosen.contains(name) {
            for it in mixed.lists[name] ?? [] {
                var w: Wanted? = nil
                if let id = it.localId, let s = byId[id] { w = Wanted(title: s.title, artist: s.artist) }
                else if let o = it.online { w = Wanted(title: o.title, artist: o.artist) }
                guard let w else { out.append(it); continue }
                let s = PlaylistMatch.split(w)
                let extra = PlaylistMatch.versions.filter { w.title.lowercased().contains($0) }.joined()
                if seen.insert("\(s.title.lowercased())|\(s.artist.lowercased())|\(extra)").inserted { out.append(it) } else { removed += 1 }
            }
        }
        mixed.create(n)
        mixed.add(n, out)
        MissingStore.set(n, Array(Set(chosen.flatMap { MissingStore.get($0) })).sorted())
        ui.toast("Merged into \(n), \(removed) duplicates removed")
        dismiss()
    }
}

/// The arc menu inside a playlist, on its top-right button.
struct PlaylistArc: ViewModifier {
    let name: String
    let songs: [Wanted]
    let play: () -> Void
    let shuffle: () -> Void
    @Binding var open: Bool
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @State private var finding = false
    @State private var notFound = false

    func body(content: Content) -> some View {
        content
            .overlay { if open { ArcMenu(tiles: tiles) { open = false } } }
            .sheet(isPresented: $finding) { FindSheet(name: name, songs: songs).environmentObject(st) }
            .sheet(isPresented: $notFound) { ChoiceSheet(title: name) { MissingSongs(playlist: name) } }
    }

    private var tiles: [ArcTile] {
        var t = [
            ArcTile(id: "Find on…", icon: "magnifyingglass") { finding = true },
            ArcTile(id: "Play", icon: "play.fill") { play() },
            ArcTile(id: "Shuffle", icon: "shuffle") { shuffle() },
            ArcTile(id: "Queue", icon: "list.bullet") { ui.push(.queue) },
            ArcTile(id: "Equalizer", icon: "slider.vertical.3") { ui.push(.eq) },
            ArcTile(id: "Settings", icon: "gearshape") { ui.push(.settings) },
        ]
        if !MissingStore.get(name).isEmpty { t.append(ArcTile(id: "Not found", icon: "questionmark") { notFound = true }) }
        return t
    }
}

struct ArcDots: View {
    let run: () -> Void
    var body: some View {
        Button(action: run) {
            Image(systemName: "ellipsis").font(.system(size: 22, weight: .bold)).foregroundStyle(Color.ink).frame(width: 48, height: 48)
        }
    }
}
