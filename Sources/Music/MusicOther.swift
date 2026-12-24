import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - queue

struct QueueScreen: View {
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var online: OnlinePlayer

    var body: some View {
        VStack(spacing: 0) {
            if online.active { onlineQueue } else { offlineQueue }
            MiniPlayer()
        }
    }

    private var onlineQueue: some View {
        VStack(spacing: 0) {
            MusicTopBar("Queue · \(online.queue.count)")
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(online.queue.enumerated()), id: \.offset) { i, s in
                            HStack(spacing: 12) {
                                OnlineThumb(url: s.artwork, size: 48)
                                RowText(title: s.title, sub: s.artist.isEmpty ? s.source : s.artist, hot: i == online.index)
                                Spacer()
                                Button { online.removeAt(i) } label: {
                                    Image(systemName: "xmark").foregroundStyle(Color.ink.opacity(0.6)).frame(width: 44, height: 44)
                                }
                            }
                            .padding(.leading, 12).padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture { online.playAt(i) }
                            .id(i)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .onAppear { proxy.scrollTo(max(online.index - 2, 0), anchor: .top) }
            }
        }
    }

    private var offlineQueue: some View {
        VStack(spacing: 0) {
            MusicTopBar("Queue · \(player.queue.count)")
            if player.queue.isEmpty { EmptyNote("The queue is empty. Play a song first.") }
            else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(player.queue.enumerated()), id: \.offset) { i, s in
                                HStack(spacing: 12) {
                                    Thumb(song: s, size: 48, px: 128)
                                    RowText(title: s.title, sub: s.artist, hot: i == player.index)
                                    Spacer()
                                    SongMenu(song: s)
                                    Button { player.removeAt(i) } label: {
                                        Image(systemName: "xmark").foregroundStyle(Color.ink.opacity(0.6)).frame(width: 44, height: 44)
                                    }
                                }
                                .padding(.leading, 12).padding(.vertical, 6)
                                .contentShape(Rectangle())
                                .onTapGesture { player.playAt(i) }
                                .id(i)
                            }
                        }
                        .padding(.bottom, 16)
                    }
                    .onAppear { proxy.scrollTo(max(player.index - 2, 0), anchor: .top) }
                }
            }
        }
    }
}

// MARK: - search

struct SearchScreen: View {
    let songs: [Song]
    @State private var q = ""
    @FocusState private var focused: Bool
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI

    var body: some View {
        let t = q.trimmingCharacters(in: .whitespaces)
        let hits = t.isEmpty ? [] : songs.filter { $0.title.localizedCaseInsensitiveContains(t) || $0.artist.localizedCaseInsensitiveContains(t) || $0.album.localizedCaseInsensitiveContains(t) }
        VStack(spacing: 0) {
            MusicTopBar("Search")
            TextField("Songs, artists, albums", text: $q)
                .focused($focused).padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.ink.opacity(0.08)))
                .padding(.horizontal, 16)
            if q.isEmpty || t.isEmpty { EmptyNote("Type to search your music.") }
            else if hits.isEmpty { EmptyNote("No matches.") }
            else { SongList(list: hits, queue: songs) }
            MiniPlayer()
        }
        .onAppear { focused = true }
        // Orbit: go back to Songs so the wheel turns to the picked song
        .onChange(of: player.current?.id) { _, _ in if st.songsOrbit { ui.mainPage = 1; ui.pop() } }
    }
}

// MARK: - equalizer

struct VSlider: View {
    let value: Float
    let min: Float
    let max: Float
    let color: Color
    let onChange: (Float) -> Void

    var body: some View {
        GeometryReader { geo in
            let r: CGFloat = 14
            let f = CGFloat((value - min) / (max - min))
            let ty = r + (1 - Swift.min(Swift.max(f, 0), 1)) * (geo.size.height - 2 * r)
            ZStack {
                Capsule().fill(Color.ink.opacity(0.16)).frame(width: 6, height: geo.size.height - 2 * r)
                Capsule().fill(color).frame(width: 6, height: Swift.max(geo.size.height - r - ty, 0))
                    .position(x: geo.size.width / 2, y: ty + (geo.size.height - r - ty) / 2)
                Circle().fill(color).frame(width: r * 2, height: r * 2).position(x: geo.size.width / 2, y: ty)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let p = 1 - Swift.min(Swift.max((v.location.y - r) / (geo.size.height - 2 * r), 0), 1)
                onChange(min + Float(p) * (max - min))
            })
        }
        .frame(width: 56)
    }
}

struct EqualizerScreen: View {
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var st: MusicSettings

    var body: some View {
        VStack(spacing: 0) {
            MusicTopBar("Equalizer")
            Menu {
                ForEach(Array(MusicPlayer.presets.enumerated()), id: \.offset) { i, p in Button(p.0) { player.setPreset(i) } }
            } label: {
                Text(MusicPlayer.presets.indices.contains(player.eqPreset) ? MusicPlayer.presets[player.eqPreset].0 : "Custom")
                    .font(.system(size: 20)).foregroundStyle(Color.ink).frame(maxWidth: .infinity).frame(height: 56)
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(Color(hex: 0x5A6070), lineWidth: 1))
            }
            .padding(.horizontal, 24).padding(.vertical, 12)

            HStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { b in
                    VStack {
                        Text(String(format: "%.1f", player.eqLevels[b])).font(.system(size: 14)).foregroundStyle(Color.ink.opacity(0.65))
                        VSlider(value: player.eqLevels[b], min: -12, max: 12, color: st.accentColor) { player.setBand(b, $0) }
                            .padding(.vertical, 8)
                        Text(MusicPlayer.eqLabels[b]).font(.system(size: 14)).foregroundStyle(Color.ink.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 8)
            Divider().overlay(Color.ink.opacity(0.15)).padding(.top, 12)
            effect("Bass", value: player.bass) { player.setBass($0) }
            effect("3D", value: player.virt) { player.setVirt($0) }
            Spacer().frame(height: 8)
        }
    }

    private func effect(_ label: String, value: Int, _ set: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 15)).foregroundStyle(Color.ink)
                .padding(.horizontal, 14).padding(.vertical, 5)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(hex: 0x5A6070), lineWidth: 1))
            HStack {
                Slider(value: Binding(get: { Double(value) }, set: { set(Int($0)) }), in: 0...100)
                Text("\(value)").font(.system(size: 15)).foregroundStyle(Color.ink.opacity(0.65)).frame(width: 36)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 4)
    }
}

// MARK: - settings

struct SettingsScreen: View {
    let songs: [Song]
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var lib: MusicLibrary
    @EnvironmentObject var ui: MusicUI
    @State private var sheet: SettingSheet?
    @State private var pickFolder = false
    @State private var newSource = ""
    @AppStorage("music_volume_swipe") private var volumeSwipe = true
    @State private var photo: PhotosPickerItem?

    enum SettingSheet: String, Identifiable { case folders, about, lyrics; var id: String { rawValue } }

    var body: some View {
        VStack(spacing: 0) {
            MusicTopBar("Settings")
            ScrollView {
                VStack(spacing: 0) {
                    section("Look")
                    row("Theme") {
                        HStack(spacing: 10) {
                            ForEach(Array(Accents.all.enumerated()), id: \.offset) { i, a in
                                Circle().fill(a.1).frame(width: 28, height: 28)
                                    .overlay(Circle().stroke(.white, lineWidth: st.accent == i ? 2.5 : 0))
                                    .onTapGesture { st.accent = i }
                            }
                        }
                    }
                    row("Background") {
                        Picker("", selection: $st.bgMode) { Text("Album art").tag(0); Text("Black").tag(1); Text("Picture").tag(2); Text("White").tag(3) }.labelsHidden()
                    }
                    if st.bgMode == 2 {
                        PhotosPicker("Choose picture", selection: $photo, matching: .images).padding(.vertical, 8)
                            .onChange(of: photo) { _, p in Task { if let d = try? await p?.loadTransferable(type: Data.self) { st.bgImage = UIImage(data: d)?.preparingThumbnail(of: CGSize(width: 2420, height: 2420))?.jpegData(compressionQuality: 0.85) } } }
                    }
                    row("Volume swipe, right edge") { Toggle("", isOn: $volumeSwipe).labelsHidden() }
                    row("Start screen") {
                        Picker("", selection: $st.startScreen) {
                            Text("Playlists").tag(0); Text("Songs").tag(1); Text("Artists").tag(2); Text("Folders").tag(3)
                            if st.infinity { Text("∞").tag(4) }
                            Text("Online").tag(5)
                        }.labelsHidden()
                    }
                    section("Library")
                    row("Hide short clips") {
                        Picker("", selection: $st.minSecs) {
                            Text("Off").tag(0); Text("15 s").tag(15); Text("30 s").tag(30); Text("60 s").tag(60); Text("120 s").tag(120)
                        }.labelsHidden()
                    }
                    tap("Choose folders") { sheet = .folders }
                    tap("Clean names") { ui.cleanDlg = true }
                    row("Fast-forward / rewind") {
                        Picker("", selection: $st.ffSecs) {
                            Text("5 s").tag(5); Text("10 s").tag(10); Text("15 s").tag(15); Text("30 s").tag(30)
                        }.labelsHidden()
                    }
                    tap("Lyrics sources") { sheet = .lyrics }
                    tap("Online sources") { ui.push(.onlineSources) }
                    section("Covers")
                    row("Use my photos for songs without art") { Toggle("", isOn: $st.useInfinityPhotos).labelsHidden() }
                    if st.useInfinityPhotos {
                        ForEach(Array(st.infinityFolders.enumerated()), id: \.offset) { i, d in
                            HStack {
                                Text(folderName(d)).foregroundStyle(Color.ink).lineLimit(1)
                                Spacer()
                                Button { st.infinityFolders.remove(at: i) } label: { Image(systemName: "xmark").foregroundStyle(Color.ink.opacity(0.6)) }
                            }.padding(.horizontal, 24).padding(.vertical, 8)
                        }
                        tap("Add photo folder") { pickFolder = true }
                    }
                    section("∞ gallery")
                    row("Show the ∞ tab") { Toggle("", isOn: $st.infinity).labelsHidden() }
                    if st.infinity {
                        row("Display names in ∞") {
                            Picker("", selection: $st.infinityNames) {
                                ForEach(0..<3, id: \.self) { Text(InfinityNames.labels[$0]).tag($0) }
                            }.labelsHidden()
                        }
                        row("Tiles at once: \(st.infinityDensity)") {
                            Slider(value: Binding(get: { Double(st.infinityDensity) }, set: { st.infinityDensity = Int($0) }), in: 8...36, step: 1).frame(width: 200)
                        }
                    }
                    section("About")
                    tap("About") { sheet = .about }
                }
            }
            MiniPlayer()
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .folders: FoldersSheet()
            case .about: AboutSheet()
            case .lyrics: LyricSourcesSheet()
            }
        }
        .fileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder]) { r in
            if case .success(let url) = r {
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                if let b = try? url.bookmarkData() { st.infinityFolders.append(b); ui.toast("Photo folder added") }
            }
        }
    }

    private func folderName(_ d: Data) -> String {
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: d, bookmarkDataIsStale: &stale) else { return "Folder" }
        return PickedName.of(u)
    }
    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 12, weight: .semibold)).foregroundStyle(st.accentColor)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 4)
    }
    private func row<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack { Text(title).font(.system(size: 17)).foregroundStyle(Color.ink); Spacer(); content() }
            .padding(.horizontal, 24).padding(.vertical, 10)
    }
    private func tap(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Text(title).font(.system(size: 17)).foregroundStyle(Color.ink); Spacer(); Image(systemName: "chevron.right").foregroundStyle(Color.ink.opacity(0.4)) }
                .padding(.horizontal, 24).padding(.vertical, 12)
        }
    }
}

struct FoldersSheet: View {
    @EnvironmentObject var lib: MusicLibrary
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let folders = Array(Set(lib.songs.map(\.folder))).sorted()
        NavigationStack {
            List {
                Text("Untick a folder to hide its songs.").font(.footnote).foregroundStyle(.secondary)
                ForEach(folders, id: \.self) { f in
                    Button { st.toggleFolder(f) } label: {
                        HStack {
                            Image(systemName: st.excluded.contains(f) ? "square" : "checkmark.square.fill")
                            Text(f.isEmpty ? "Music" : f)
                            Spacer()
                            Text("\(lib.songs.filter { $0.folder == f }.count)").foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Add a music folder or songs…") { dismiss(); ui.addMusic = true }
                let linked = LinkedMedia.all("music")
                if !linked.isEmpty {
                    Section("Linked (played where they are, not copied)") {
                        ForEach(linked) { l in
                            HStack {
                                Image(systemName: l.isDir ? "folder" : "music.note")
                                Text(l.name).lineLimit(1)
                                Spacer()
                                Button(role: .destructive) { lib.removeLinked(l.id) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Choose folders").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct LyricSourcesSheet: View {
    @EnvironmentObject var st: MusicSettings
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(st.lyricSources, id: \.self) { s in Text(s).font(.footnote) }
                    .onDelete { st.lyricSources.remove(atOffsets: $0) }
                HStack {
                    TextField("https://…?q={query}", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Add") { st.addLyricSource(url); url = "" }.disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("Lyrics sources").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                Text("A music player for the songs in this app's Music folder and any folders you add: queue, playlists (offline, online and mixed), hold a song to pick several, sleep timer, a 5-band equalizer, bass boost and 3D, synced lyrics, the turntable Now playing card, the ∞ gallery and your own photos as covers.\n\nThe Online tab searches free music sources and your own websites at once, with suggestions as you type, mixes, a video panel for songs that have a picture, ad blocking and secure streaming. The download button saves a song on this iPad, and a song whose link breaks is found again automatically. Manage the places it searches under Settings › Online sources, and choose Online as the start screen.\n\nOpen the Files app › On My iPad › probably useless › Music to add songs, or tap Add music.")
                    .padding(20)
            }
            .navigationTitle("About").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

// MARK: - dialogs

struct MusicDialogs: View {
    let songs: [Song]
    let sorted: [Song]
    @EnvironmentObject var ui: MusicUI
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var player: MusicPlayer
    @EnvironmentObject var lib: MusicLibrary
    @State private var text = ""

    var body: some View {
        Color.clear.allowsHitTesting(false)
            .confirmationDialog("Sort by", isPresented: $ui.sortDlg) {
                ForEach(Array(["Title A–Z", "Title Z–A", "Artist", "Recently added", "Longest"].enumerated()), id: \.offset) { i, n in
                    Button((st.sort == i ? "✓ " : "") + n) { st.sort = i }
                }
            }
            .sheet(isPresented: $ui.cleanDlg) { CleanNamesSheet() }
            .confirmationDialog("Sleep timer", isPresented: $ui.sleepDlg) {
                if let at = player.sleepAt { Button("Stops in \(max(Int(at.timeIntervalSinceNow / 60) + 1, 1)) min — turn off", role: .destructive) { player.setSleep(0) } }
                else { Button("Off") { player.setSleep(0) } }
                ForEach([5, 10, 15, 30, 45, 60, 90, 120], id: \.self) { m in
                    Button("\(m) minutes") { player.setSleep(m); ui.toast("Sleep timer: \(m) min") }
                }
            }
            .sheet(item: $ui.addTo) { song in AddToPlaylistSheet(song: song) }
            .alert("New playlist", isPresented: Binding(get: { ui.newPlaylistFor != nil }, set: { if !$0 { ui.newPlaylistFor = nil } })) {
                TextField("Name", text: $text)
                Button("Cancel", role: .cancel) { text = "" }
                Button("Create") {
                    if let n = st.createPlaylist(text), let s = ui.newPlaylistFor?.song { st.addToPlaylist(n, s.id); ui.toast("Added to \(n)") }
                    text = ""
                }
            }
            .sheet(item: $ui.addToOnline) { song in AddToOnlinePlaylistSheet(song: song) }
            .alert("New online playlist", isPresented: Binding(get: { ui.newOnlinePlaylistFor != nil }, set: { if !$0 { ui.newOnlinePlaylistFor = nil } })) {
                TextField("Name", text: $text)
                Button("Cancel", role: .cancel) { text = "" }
                Button("Create") {
                    if let n = st.createOnlinePlaylist(text), let s = ui.newOnlinePlaylistFor?.song { st.addToOnlinePlaylist(n, s); ui.toast("Added to \(n)") }
                    text = ""
                }
            }
            .alert("Delete this song?", isPresented: Binding(get: { ui.deleteAsk != nil }, set: { if !$0 { ui.deleteAsk = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { if let s = ui.deleteAsk { deleteWithUndo(s) } }
            } message: { Text("\(ui.deleteAsk?.title ?? "")\nThe file is removed from the iPad.") }
            .alert("Rename", isPresented: Binding(get: { ui.renameAsk != nil }, set: { if !$0 { ui.renameAsk = nil } })) {
                TextField("Name", text: $text)
                Button("Cancel", role: .cancel) { text = "" }
                Button("Save") {
                    if let s = ui.renameAsk { TitleCleaner.rename(s, to: text); lib.refreshNames() }
                    text = ""
                }
            } message: { Text("Only changes how the name is shown here. The file isn't touched.") }
            .onChange(of: ui.renameAsk) { _, s in if let s { text = s.title } }
            .onChange(of: ui.newPlaylistFor?.id) { _, _ in text = "" }
            .onChange(of: ui.newOnlinePlaylistFor?.id) { _, _ in text = "" }
    }

    /// The song leaves the lists now; the file goes when the 5 seconds are up.
    private func deleteWithUndo(_ s: Song) {
        lib.hidden.insert(s.id)
        if player.current?.id == s.id { player.next(); if player.current?.id == s.id { player.stopAll() } }
        ui.postUndo("Deleted", undo: { lib.hidden.remove(s.id) }, commit: {
            player.removeSong(id: s.id); st.forgetSong(s.id); lib.delete(s)
        })
    }
}

struct AddToPlaylistSheet: View {
    let song: Song
    @EnvironmentObject var st: MusicSettings
    @EnvironmentObject var ui: MusicUI
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button { st.addToPlaylist(FAVOURITES, song.id); ui.toast("Added to \(FAVOURITES)"); dismiss() } label: {
                    HStack { Image(systemName: "heart"); Text(FAVOURITES) }
                }
                MixedAddSection(items: [MixedItem(local: song.id)], done: { n in ui.toast("Added to \(n)"); dismiss() })
            }
            .navigationTitle("Add to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .presentationDetents([.medium])
    }
}

struct CleanNamesSheet: View {
    @EnvironmentObject var lib: MusicLibrary
    @EnvironmentObject var ui: MusicUI
    @Environment(\.dismiss) private var dismiss
    @State private var changes: [TitleCleaner.Change] = []
    @State private var looking = false
    @State private var skipped: Set<Int64> = []

    var body: some View {
        NavigationStack {
            List {
                if looking { HStack { Spacer(); PumaLoader(size: 60); Spacer() } }
                else { Button("Find real names online (Deezer)") { Task {
                    looking = true
                    for s in lib.songs {
                        let shown = TitleCleaner.displayTitle(s, clean: TitleCleaner.saved(), manual: TitleCleaner.savedManual())
                        if TitleCleaner.savedManual()[s.id] == nil, let to = await OnlineNames.find(shown, artist: s.artist), to != shown {
                            changes.removeAll { $0.id == s.id }
                            changes.append(TitleCleaner.Change(id: s.id, from: shown, to: to))
                        }
                    }
                    looking = false
                } } }
                if changes.isEmpty { Text("Nothing to clean.").foregroundStyle(.secondary) }
                ForEach(changes) { c in
                    Toggle(isOn: Binding(get: { !skipped.contains(c.id) }, set: { if $0 { skipped.remove(c.id) } else { skipped.insert(c.id) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.from).font(.footnote).strikethrough().foregroundStyle(.secondary)
                            Text(c.to)
                        }
                    }
                }
                if !changes.isEmpty {
                    Button("Clean ticked names") {
                        TitleCleaner.apply(changes.filter { !skipped.contains($0.id) }); lib.refreshNames(); ui.toast("Names cleaned"); dismiss()
                    }
                }
                if TitleCleaner.count > 0 {
                    Button("Restore originals (\(TitleCleaner.count))", role: .destructive) {
                        TitleCleaner.restoreAll(); lib.refreshNames(); ui.toast("Names restored"); dismiss()
                    }
                }
            }
            .navigationTitle("Clean names").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
            .onAppear { changes = TitleCleaner.plan(lib.songs) }
        }
    }
}
