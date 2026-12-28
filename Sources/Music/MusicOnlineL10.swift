import SwiftUI

// Ported with the Android l10 changes: search history, website history cleanup, display switches,
// website playlists on the Playlists page and the "Playback problem" tray.

typealias PartialResults = @MainActor @Sendable ([OnlineSong]) -> Void

final class EarlyResults { var songs: [OnlineSong] = [] }

extension OnlinePrefs {
    /// A website switched off is skipped by search.
    static func siteOn(_ id: String) -> Bool { UserDefaults.standard.object(forKey: "music_site_on_" + id) as? Bool ?? true }
    static func setSiteOn(_ id: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: "music_site_on_" + id) }
}

/// Settings → Search history.
struct SearchHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var list = RecentSearches.list

    var body: some View {
        NavigationStack {
            List {
                if list.isEmpty { Text("No searches yet") }
                ForEach(list, id: \.self) { q in Text(q) }
                    .onDelete { at in at.map { list[$0] }.forEach(RecentSearches.remove); list = RecentSearches.list }
            }
            .navigationTitle("Search history")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) { Button("Clear all") { RecentSearches.clear(); list = [] }.disabled(list.isEmpty) }
            }
        }
    }
}

struct OnlineDisplaySheet: View {
    @AppStorage("music_show_playlists") private var playlists = true
    @AppStorage("music_show_recommended") private var recommended = true
    @AppStorage("music_web_playlists") private var onPlaylists = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Toggle("Playlists on Online", isOn: $playlists)
                Toggle("Recommended on Online", isOn: $recommended)
                Toggle("Website playlists on Playlists page", isOn: $onPlaylists)
            }
            .navigationTitle("Online display")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The playlists of the signed-in websites, under the app's own on the Playlists page.
struct WebsitePlaylists: View {
    let open: (OnlineCollection) -> Void
    @AppStorage("music_web_playlists") private var shown = true
    @State private var lists: [OnlineCollection] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if shown && !lists.isEmpty {
                Text("From your website").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink.opacity(0.6))
                ForEach(lists) { c in
                    Button { open(c) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "music.note.list").frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).lineLimit(1)
                                Text(c.subtitle).font(.caption).opacity(0.6)
                            }
                            Spacer()
                        }
                        .foregroundStyle(Color.ink).padding(.vertical, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .task(id: shown) {
            guard shown else { return }
            var all: [OnlineCollection] = []
            for s in OnlinePrefs.webSites where OnlinePrefs.siteOn(s.id) {
                let found = await WebEngine.library(s)
                all += found
                if !found.isEmpty { lists = all }
            }
        }
    }
}

struct PlaybackProblemSheet: View {
    let report: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView { Text(report).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                .navigationTitle("Playback problem")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button(copied ? "Copied" : "Copy") { UIPasteboard.general.string = report; copied = true } }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Songs picked from the last searches and the artists most present on the iPad. Website history added by these searches is removed again.
struct RecommendedRow: View {
    let pull: Int                              // bumps on pull-to-refresh, which mixes it up
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var online: OnlinePlayer
    @EnvironmentObject var lib: MusicLibrary
    @State private var songs: [OnlineSong] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !songs.isEmpty {
                Text("RECOMMENDED").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor).padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                            VStack(alignment: .leading, spacing: 4) {
                                OnlineThumb(url: s.artwork, size: 112, corner: 12)
                                Text(s.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(s.artist.isEmpty ? s.source : s.artist).font(.system(size: 11)).opacity(0.65).lineLimit(1)
                            }
                            .foregroundStyle(Color.ink).frame(width: 112, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { online.play(songs, start: i) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 160)
            }
        }
        .padding(.top, 8)
        .task(id: pull) { await load() }
    }

    private func load() async {
        let chosen = OnlineSource.all(st.onlineSources)
        if chosen.isEmpty { songs = []; return }
        var count: [String: Int] = [:]
        for s in lib.songs where !s.artist.isEmpty && !s.artist.lowercased().contains("unknown") { count[s.artist, default: 0] += 1 }
        let artists = count.sorted { $0.value > $1.value }.prefix(6).map { $0.key }
        let searches = RecentSearches.list
        var seeds = pull > 0 ? Array(searches.shuffled().prefix(2)) + Array(artists.shuffled().prefix(2))
                             : Array(searches.prefix(2)) + Array(artists.prefix(2))
        seeds = seeds.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if seeds.isEmpty { return }
        func plain(_ t: String) -> String {
            t.lowercased().replacingOccurrences(of: #"\(.*?\)|\[.*?\]|\.(mp3|m4a|flac|wav|ogg)$"#, with: " ", options: .regularExpression)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        }
        let owned = lib.songs.map { plain($0.title) }.filter { !$0.isEmpty }
        let exact = Set(owned)
        func onDevice(_ t: String) -> Bool {
            let p = " " + plain(t) + " "
            return exact.contains(plain(t)) || owned.contains { $0.count >= 6 && p.contains(" \($0) ") }
        }
        let played = Set(st.onlineRecent.map { $0.id })
        // note what is already in each website's search history, so only what these searches add is removed
        let sites = OnlinePrefs.webSites.filter { !$0.isT2 && OnlinePrefs.siteOn($0.id) }
        var before: [(WebSite, Set<String>)] = []
        for w in sites { if let had = await WebEngine.history(w, seeds, remove: false) { before.append((w, had)) } }
        var found: [[OnlineSong]] = []
        for seed in seeds {
            if Task.isCancelled { break }
            let r = await OnlineSearch.merged(chosen, seed).songs
            found.append(Array(r.filter { !played.contains($0.id) && !onDevice($0.title) }.prefix(6)))
        }
        let terms = seeds
        // on its own task: it still runs when this one is cancelled
        Task { @MainActor in
            for (w, had) in before {
                let mine = terms.filter { !had.contains($0) }
                if !mine.isEmpty { _ = await WebEngine.history(w, mine, remove: true) }
            }
        }
        if Task.isCancelled { return }
        var out: [OnlineSong] = [], seen = Set<String>()
        for i in 0..<6 { for l in found where i < l.count && seen.insert(l[i].id).inserted { out.append(l[i]) } }
        songs = Array(out.prefix(16))
    }
}

struct PlayProblem: Identifiable { let id = UUID(); let text: String }
