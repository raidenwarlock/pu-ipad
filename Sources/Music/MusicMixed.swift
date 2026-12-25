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

    /// There is one kind of playlist now: the offline and online playlists made before are joined into mixed ones (same name: joined into one).
    /// Favourites stays as it is.
    func absorbOld(_ st: MusicSettings) {
        for n in Array(st.playlists.keys) where n != FAVOURITES {
            create(n)
            add(n, (st.playlists[n] ?? []).map { MixedItem(local: $0) })
            st.deletePlaylist(n)
        }
        for n in Array(st.onlinePlaylists.keys) {
            create(n)
            add(n, (st.onlinePlaylists[n] ?? []).map { MixedItem(online: $0) })
            st.deleteOnlinePlaylist(n)
        }
    }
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
            .foregroundStyle(picked ? st.accentColor : Color.ink.opacity(0.45))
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
                    ZStack {
                        ForEach(Array(sel.local.suffix(3).enumerated()), id: \.element.id) { i, s in
                            Thumb(song: s, size: 30, px: 64, corner: 8).offset(x: CGFloat(i) * 12)
                                .transition(.scale.combined(with: .move(edge: .bottom)))
                        }
                        ForEach(Array(sel.online.suffix(max(0, 3 - sel.local.count)).enumerated()), id: \.element.id) { i, s in
                            OnlineThumb(url: s.artwork, size: 30, corner: 8).offset(x: CGFloat(min(sel.local.count, 3) + i) * 12)
                                .transition(.scale.combined(with: .move(edge: .bottom)))
                        }
                    }
                    .frame(width: 30 + 24, height: 30, alignment: .leading)
                    .animation(.spring(response: 0.35, dampingFraction: 0.65), value: sel.count)
                    Text("\(sel.count) selected").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Button { showAdd = true } label: {
                        Label("Add to playlist", systemImage: "text.badge.plus").font(.system(size: 15, weight: .semibold))
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Capsule().fill(st.accentColor)).foregroundStyle(.black)
                    }
                }
                .foregroundStyle(Color.ink)
                .padding(.leading, 10).padding(.trailing, 10).padding(.vertical, 6)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Color.ink.opacity(0.12), lineWidth: 1))
                .padding(.horizontal, 16).padding(.bottom, 74)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: sel.on)
        .sheet(isPresented: $showAdd) { AddSelectedSheet() }
    }
}

/// Adds the picked songs to a playlist.
struct AddSelectedSheet: View {
    @ObservedObject private var sel = SelectionState.shared
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @Environment(\.dismiss) private var dismiss

    private func finish(_ n: String) {
        ui.toast("Added \(sel.count) song\(sel.count == 1 ? "" : "s") to \(n)")
        sel.clear()
        dismiss()
    }

    var body: some View {
        NavigationStack {
            List {
                if !sel.local.isEmpty {
                    Button { for s in sel.local { st.addToPlaylist(FAVOURITES, s.id) }; finish(FAVOURITES) } label: {
                        HStack { Image(systemName: "heart"); Text(FAVOURITES) }
                    }
                }
                MixedAddSection(items: sel.items, done: { n in finish(n) })
            }
            .navigationTitle("Add \(sel.count) to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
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
        Section("Playlists") {
            Button("New playlist…") { asking = true }
                .alert("New playlist", isPresented: $asking) {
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

    /// With no connection, songs that are only online are left out (saved ones still play).
    private func playable(_ l: [(item: MixedItem, song: OnlineSong, local: Song?)]) -> [OnlineSong] {
        let off = !NetWatch.shared.connected
        return l.filter { !off || $0.local != nil || OnlineDownloads.shared.has($0.song.id) }.map(\.song)
    }

    var body: some View {
        let list = rows
        let queue = list.map(\.song)
        return ZStack(alignment: .bottomTrailing) { VStack(spacing: 0) {
            MusicTopBar(name) { ViewMenu(allowGrid: false) }
            HStack { Spacer(); Text("\(list.count) song\(list.count == 1 ? "" : "s")").font(.system(size: 13)).foregroundStyle(Color.ink.opacity(0.65)) }.padding(.horizontal, 16).padding(.vertical, 4)
            if list.isEmpty { EmptyNote("Nothing here yet.\nHold a song, pick some, and add them to this playlist.") }
            else if st.songsOrbit {
                OrbitCore(
                    items: list.map { r in
                        OrbitItem(key: r.song.id, title: r.song.title, artist: r.song.artist.isEmpty ? r.song.source : r.song.artist,
                                  art: { d in
                                    if let s = r.local { return AnyView(Thumb(song: s, size: d, px: 256, corner: d / 2)) }
                                    return AnyView(OnlineThumb(url: r.song.artwork, size: d, corner: d / 2))
                                  },
                                  menu: AnyView(Menu {
                                      Button("Play next") { online.playNext(r.song) }
                                      Button("Add to queue") { online.addToQueue(r.song) }
                                      Button("Remove from playlist", role: .destructive) { mixed.remove(name, r.item.id) }
                                  } label: { Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(Color.ink.opacity(0.6)).frame(width: 44, height: 44) }),
                                  picked: { false }, toggleSel: {}, beginSel: {})
                    },
                    currentKey: online.active ? online.current?.id : nil,
                    playing: online.playing,
                    onPlay: { k in
                        let q = playable(list)
                        if let j = q.firstIndex(where: { $0.id == list[k].song.id }) { online.play(q, start: j) }
                    },
                    onToggle: { online.toggle() },
                    deck: nil)
            }
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.item.id) { i, r in
                            let hot = online.active && online.current?.id == r.song.id
                            HStack(spacing: 12) {
                                if let s = r.local { Thumb(song: s, size: 56, px: 128) } else { OnlineThumb(url: r.song.artwork) }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.song.title).font(.system(size: 17)).foregroundStyle(hot ? st.accentColor : Color.ink).lineLimit(1)
                                    Text(r.local != nil ? (r.song.artist.isEmpty ? "This iPad" : "\(r.song.artist) · This iPad") : (r.song.artist.isEmpty ? r.song.source : "\(r.song.artist) · \(r.song.source)"))
                                        .font(.system(size: 14)).foregroundStyle(Color.ink.opacity(0.65)).lineLimit(1)
                                }
                                Spacer()
                                if hot && online.loading { PumaLoader(size: 22) }
                                Image(systemName: r.local != nil ? "internaldrive" : "globe").font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.35))
                                Menu {
                                    Button("Play next") { online.playNext(r.song) }
                                    Button("Add to queue") { online.addToQueue(r.song) }
                                    Button("Remove from playlist", role: .destructive) { mixed.remove(name, r.item.id) }
                                } label: {
                                    Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(Color.ink.opacity(0.6)).frame(width: 48, height: 48)
                                }
                            }
                            .padding(.leading, 12).padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture { let q = playable(list); if let k = q.firstIndex(where: { $0.id == r.song.id }) { online.play(q, start: k) } }
                            .swipeAct("trash") { mixed.remove(name, r.item.id) }
                        }
                    }.padding(.bottom, 80)
                }
            }
            MiniPlayer()
        }
            if !queue.isEmpty {
                ShuffleFab { online.play(playable(list).shuffled(), start: 0) }.padding(.trailing, 16).padding(.bottom, 90)
            }
        }
    }
}
