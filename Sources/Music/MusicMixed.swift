import SwiftUI
import UIKit

// MARK: - mixed playlists (songs from this iPad and songs from online, in one list)

/// One entry of a mixed playlist: a song on this iPad (by its id) or an online song.
struct MixedItem: Codable, Hashable, Identifiable {
    var localId: Int64?
    var online: OnlineSong?
    var id: String { localId.map { "l\($0)" } ?? "o" + (online?.id ?? "") }
    init(local id: Int64) { localId = id; online = nil }
    init(online s: OnlineSong) { localId = nil; online = s }
}

@MainActor
final class MixedStore: ObservableObject {
    static let shared = MixedStore()
    private static let key = "music_mixed_playlists"
    @Published var lists: [String: [MixedItem]] = [:] { didSet { save() } }

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.key), let v = try? JSONDecoder().decode([String: [MixedItem]].self, from: d) { lists = v }
    }
    private func save() {
        if let d = try? JSONEncoder().encode(lists) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    var names: [String] { lists.keys.sorted { $0.lowercased() < $1.lowercased() } }

    /// Makes the playlist (or finds the one with that name).
    @discardableResult func create(_ raw: String) -> String? {
        let n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        if lists[n] == nil { lists[n] = [] }
        return n
    }
    func add(_ name: String, _ items: [MixedItem]) {
        var cur = lists[name] ?? []
        let have = Set(cur.map(\.id))
        for i in items where !have.contains(i.id) && !cur.contains(where: { $0.id == i.id }) { cur.append(i) }
        lists[name] = cur
    }
    func remove(_ name: String, _ id: String) { lists[name] = (lists[name] ?? []).filter { $0.id != id } }
    func delete(_ name: String) { lists[name] = nil }
}

extension OnlineSong {
    /// A song on this iPad dressed as an online song, so one player can play a mixed list. Its "stream" is the file's address.
    static func standIn(for s: Song) -> OnlineSong {
        OnlineSong(id: "local:\(s.id)", title: s.title, artist: s.artist, artwork: nil, stream: s.url.absoluteString, source: "This iPad", duration: s.duration)
    }
}

// MARK: - pick several songs (hold a song to start)

@MainActor
final class SelectionState: ObservableObject {
    static let shared = SelectionState()
    @Published var on = false
    @Published var local: [Song] = []
    @Published var online: [OnlineSong] = []

    var count: Int { local.count + online.count }
    var items: [MixedItem] { local.map { MixedItem(local: $0.id) } + online.map { MixedItem(online: $0) } }

    func begin(_ s: Song) { buzz(); on = true; if !local.contains(s) { local.append(s) } }
    func begin(_ s: OnlineSong) { buzz(); on = true; if !online.contains(s) { online.append(s) } }
    func toggle(_ s: Song) {
        if let i = local.firstIndex(of: s) { local.remove(at: i) } else { local.append(s) }
        if count == 0 { on = false }
    }
    func toggle(_ s: OnlineSong) {
        if let i = online.firstIndex(of: s) { online.remove(at: i) } else { online.append(s) }
        if count == 0 { on = false }
    }
    func has(_ s: Song) -> Bool { on && local.contains(s) }
    func has(_ s: OnlineSong) -> Bool { on && online.contains(s) }
    func clear() { on = false; local = []; online = [] }
    private func buzz() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
}

/// The round tick at the left of a row while songs are being picked.
struct SelectDot: View {
    let picked: Bool
    @EnvironmentObject var st: MusicSettings
    var body: some View {
        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22))
            .foregroundStyle(picked ? st.accentColor : Color.white.opacity(0.45))
            .frame(width: 28)
    }
}

/// The bar at the bottom while songs are picked.
struct SelectionBarHost: View {
    @ObservedObject private var sel = SelectionState.shared
    @EnvironmentObject var st: MusicSettings
    @State private var showAdd = false

    var body: some View {
        VStack {
            Spacer()
            if sel.on {
                HStack(spacing: 14) {
                    Button { sel.clear() } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).frame(width: 36, height: 36) }
                    Text("\(sel.count) selected").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Button { showAdd = true } label: {
                        Label("Add to playlist", systemImage: "text.badge.plus").font(.system(size: 15, weight: .semibold))
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Capsule().fill(st.accentColor)).foregroundStyle(.black)
                    }
                }
                .foregroundStyle(.white)
                .padding(.leading, 10).padding(.trailing, 10).padding(.vertical, 6)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                .padding(.horizontal, 16).padding(.bottom, 74)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: sel.on)
        .sheet(isPresented: $showAdd) { AddSelectedSheet() }
    }
}

/// Adds the picked songs to an offline, online or mixed playlist.
struct AddSelectedSheet: View {
    @ObservedObject private var sel = SelectionState.shared
    @ObservedObject private var mixed = MixedStore.shared
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @Environment(\.dismiss) private var dismiss
    @State private var newKind: Int?            // 0 offline, 1 online
    @State private var text = ""

    private var allLocal: Bool { sel.online.isEmpty }
    private var allOnline: Bool { sel.local.isEmpty }

    private func finish(_ n: String) {
        ui.toast("Added \(sel.count) song\(sel.count == 1 ? "" : "s") to \(n)")
        sel.clear()
        dismiss()
    }

    var body: some View {
        NavigationStack {
            List {
                if allLocal {
                    Section("Offline playlists") {
                        Button("New offline playlist…") { newKind = 0 }
                        ForEach([FAVOURITES] + st.playlists.keys.filter { $0 != FAVOURITES }.sorted(), id: \.self) { n in
                            Button { for s in sel.local { st.addToPlaylist(n, s.id) }; finish(n) } label: {
                                HStack { Image(systemName: n == FAVOURITES ? "heart" : "list.bullet"); Text(n) }
                            }
                        }
                    }
                }
                if allOnline {
                    Section("Online playlists") {
                        Button("New online playlist…") { newKind = 1 }
                        ForEach(st.onlinePlaylists.keys.sorted(), id: \.self) { n in
                            Button { for s in sel.online { st.addToOnlinePlaylist(n, s) }; finish(n) } label: {
                                HStack { Image(systemName: "globe"); Text(n) }
                            }
                        }
                    }
                }
                MixedAddSection(items: sel.items, done: { n in finish(n) })
            }
            .navigationTitle("Add \(sel.count) to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .alert(newKind == 0 ? "New offline playlist" : "New online playlist", isPresented: Binding(get: { newKind != nil }, set: { if !$0 { newKind = nil } })) {
                TextField("Name", text: $text)
                Button("Cancel", role: .cancel) { text = "" }
                Button("Create") {
                    if newKind == 0, let n = st.createPlaylist(text) { for s in sel.local { st.addToPlaylist(n, s.id) }; finish(n) }
                    else if newKind == 1, let n = st.createOnlinePlaylist(text) { for s in sel.online { st.addToOnlinePlaylist(n, s) }; finish(n) }
                    text = ""
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The "Mixed playlists" part of every add-to-playlist sheet.
struct MixedAddSection: View {
    let items: [MixedItem]
    let done: (String) -> Void
    @ObservedObject private var mixed = MixedStore.shared
    @State private var asking = false
    @State private var text = ""

    var body: some View {
        Section("Mixed playlists (this iPad + online)") {
            Button("New mixed playlist…") { asking = true }
                .alert("New mixed playlist", isPresented: $asking) {
                    TextField("Name", text: $text)
                    Button("Cancel", role: .cancel) { text = "" }
                    Button("Create") {
                        if let n = mixed.create(text) { mixed.add(n, items); done(n) }
                        text = ""
                    }
                }
            ForEach(mixed.names, id: \.self) { n in
                Button { mixed.add(n, items); done(n) } label: { HStack { Image(systemName: "square.stack"); Text(n) } }
            }
        }
    }
}

// MARK: - the screen of one mixed playlist

struct MixedDetailScreen: View {
    let name: String
    let songs: [Song]
    @ObservedObject private var mixed = MixedStore.shared
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var online: OnlinePlayer
    @EnvironmentObject var player: MusicPlayer

    /// The entries that can play now (a song deleted from this iPad is left out), each with what the player plays.
    private var rows: [(item: MixedItem, song: OnlineSong, local: Song?)] {
        let byId = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (mixed.lists[name] ?? []).compactMap { (it: MixedItem) -> (item: MixedItem, song: OnlineSong, local: Song?)? in
            if let id = it.localId {
                guard let s = byId[id] else { return nil }
                return (item: it, song: OnlineSong.standIn(for: s), local: s)
            }
            guard let o = it.online else { return nil }
            return (item: it, song: o, local: nil)
        }
    }

    var body: some View {
        let list = rows
        let queue = list.map(\.song)
        return VStack(spacing: 0) {
            MusicTopBar(name)
            HStack(spacing: 12) {
                Button("Play") { online.play(queue, start: 0) }.buttonStyle(.borderedProminent).disabled(queue.isEmpty)
                Button("Shuffle") { online.play(queue.shuffled(), start: 0) }.buttonStyle(.bordered).disabled(queue.isEmpty)
                Spacer()
                Text("\(list.count) song\(list.count == 1 ? "" : "s")").font(.system(size: 13)).foregroundStyle(Color(hex: 0xB4B9C4))
            }.padding(.horizontal, 16).padding(.vertical, 4)
            if list.isEmpty { EmptyNote("Nothing here yet.\nHold a song, pick some, and add them to this playlist.") }
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.item.id) { i, r in
                            let hot = online.active && online.current?.id == r.song.id
                            HStack(spacing: 12) {
                                if let s = r.local { Thumb(song: s, size: 56, px: 128) } else { OnlineThumb(url: r.song.artwork) }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.song.title).font(.system(size: 17)).foregroundStyle(hot ? st.accentColor : .white).lineLimit(1)
                                    Text(r.local != nil ? (r.song.artist.isEmpty ? "This iPad" : "\(r.song.artist) · This iPad") : (r.song.artist.isEmpty ? r.song.source : "\(r.song.artist) · \(r.song.source)"))
                                        .font(.system(size: 14)).foregroundStyle(Color(hex: 0xB4B9C4)).lineLimit(1)
                                }
                                Spacer()
                                if hot && online.loading { ProgressView().tint(.white) }
                                Image(systemName: r.local != nil ? "internaldrive" : "globe").font(.system(size: 12)).foregroundStyle(.white.opacity(0.35))
                                Menu {
                                    Button("Play next") { online.playNext(r.song) }
                                    Button("Add to queue") { online.addToQueue(r.song) }
                                    Button("Remove from playlist", role: .destructive) { mixed.remove(name, r.item.id) }
                                } label: {
                                    Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(.white.opacity(0.6)).frame(width: 48, height: 48)
                                }
                            }
                            .padding(.leading, 12).padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture { online.play(queue, start: i) }
                        }
                    }.padding(.bottom, 80)
                }
            }
            MiniPlayer()
        }
    }
}
