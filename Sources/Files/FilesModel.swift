import SwiftUI
import UIKit

struct FilesClip { var paths: [String]; var cut: Bool }

struct FilesUndo: Identifiable {
    let id = UUID()
    var kind: String                       // "Deleted" | "Moved"
    var trash: [UndoTrash.Item] = []
    var moved: [FilesMove] = []
}
struct FilesMove: Hashable { var from: String; var to: String }

/// All state of the Files window (FilesTab.kt + FilesBrowse.kt + FilesActions.kt).
@MainActor
final class FilesModel: ObservableObject {
    // tabs: 0 Storage, 1 Recent, 2 Browse
    @Published var tab = 1
    /// "" = the list of places (locations) you can browse
    @Published var cwd = ""
    @Published var items: [FsItem] = []
    @Published var error: String?
    @Published var loading = false
    @Published var selection = Set<String>()
    @Published var clip: FilesClip?
    @Published var toastText: String?
    @Published var undo: FilesUndo?
    @Published var donePill = false
    @Published var lastRefresh = Date()

    @Published var recent: [FsItem] = []
    @Published var big: [FsItem] = []
    @Published var recentDone = false
    @Published var bigDone = false
    @Published var space: (used: Int64, total: Int64) = (0, 0)

    @Published var cat: FsCat?
    @Published var catItems: [FsItem] = []
    @Published var catLoading = false
    @Published var showBig = false

    @Published var searching = false
    @Published var query = ""
    @Published var results: [FsItem] = []
    @Published var searchBusy = false

    @Published var favs: Set<String>
    @Published var showHidden: Bool { didSet { UserDefaults.standard.set(showHidden, forKey: "fs_hidden"); resort() } }
    @Published var sortKey: Int { didSet { UserDefaults.standard.set(sortKey, forKey: "fs_sort"); resort() } }
    @Published var asc: Bool { didSet { UserDefaults.standard.set(asc, forKey: "fs_asc"); resort() } }
    @Published var locations: [FsLocation] = []

    /// folders whose rows have already played their entrance animation
    var popped = Set<String>()
    private var raw: [FsItem] = []
    private var loadTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var undoTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        favs = Set(d.stringArray(forKey: "fs_favs") ?? [])
        showHidden = d.object(forKey: "fs_hidden") as? Bool ?? true
        sortKey = d.integer(forKey: "fs_sort")
        asc = d.object(forKey: "fs_asc") as? Bool ?? true
        FsAccess.startAll()
        locations = FsAccess.all
        UndoTrash.purgeLeftovers()
        refreshAll()
    }

    // MARK: places

    var roots: [String] { locations.map { $0.path } }

    func addLocation(_ url: URL) {
        if let loc = FsAccess.add(url) {
            let had = locations.contains { $0.id == loc.id }
            locations = FsAccess.all; refreshAll()
            open(loc.path)      // show what is inside right away
            if had {
                toast(loc.removable ? "\(loc.name) was already added" : "That is this app's own folder. iPadOS only shares the folder you pick, not the ones beside it: add Chrome, Brave... one by one.")
                return
            }
            toast("Added \(loc.name)")
            if PickedName.isGeneric(loc.name) {
                PickedName.ask(current: loc.name) { [weak self] n in FsAccess.rename(loc.id, to: n); self?.locations = FsAccess.all }
            }
        } else { toast("Could not add that folder") }
    }
    func removeLocation(_ id: String) {
        FsAccess.remove(id); locations = FsAccess.all
        if !cwd.isEmpty, FsAccess.location(of: cwd) == nil { cwd = "" }
        refreshAll()
    }

    // MARK: browsing

    func open(_ p: String) {
        selection.removeAll(); cwd = p; tab = 2; reload()
    }

    /// false = nothing to go up to (the window can close)
    func up() -> Bool {
        if !selection.isEmpty { selection.removeAll(); return true }
        if cat != nil { cat = nil; return true }
        if showBig { showBig = false; return true }
        if searching { endSearch(); return true }
        if tab == 2, !cwd.isEmpty {
            if let l = FsAccess.location(of: cwd), l.path == cwd { cwd = "" } else { cwd = Fs.parent(cwd) ?? "" }
            reload(); return true
        }
        return false
    }

    var crumbs: [(name: String, path: String)] {
        guard !cwd.isEmpty, let l = FsAccess.location(of: cwd) else { return [] }
        var out = [(name: l.name, path: l.path)]
        var acc = l.path
        let rest = cwd.dropFirst(l.path.count).split(separator: "/")
        for c in rest { acc += "/" + String(c); out.append((name: String(c), path: acc)) }
        return out
    }

    func reload() {
        guard !cwd.isEmpty else { raw = []; items = []; error = nil; loading = false; return }
        let p = cwd
        loadTask?.cancel()
        loading = raw.isEmpty
        loadTask = Task { [self] in
            let l = await Task.detached(priority: .userInitiated) { Fs.list(p) }.value
            if Task.isCancelled || p != cwd { return }
            raw = l.items; error = l.error; loading = false
            resort(); lastRefresh = Date()
        }
    }

    private func resort() { items = FsRules.sorted(raw, key: sortKey, asc: asc, hidden: showHidden) }

    func refreshAll() {
        Fs.clearCounts()
        space = Fs.space()
        reload()
        let r = roots
        recentDone = false; bigDone = false
        Task { [self] in
            let rec = await Task.detached(priority: .utility) { FsScan.recent(roots: r, cat: nil, limit: 120) }.value
            recent = rec; recentDone = true
            let bg = await Task.detached(priority: .utility) { FsScan.big(roots: r) }.value
            big = bg; bigDone = true
        }
        if let c = cat { openCat(c) }
        lastRefresh = Date()
    }

    func openCat(_ c: FsCat) {
        cat = c; catLoading = true; catItems = []
        let r = roots
        Task { [self] in
            let l = await Task.detached(priority: .utility) { FsScan.recent(roots: r, cat: c, limit: 500) }.value
            if cat == c { catItems = l; catLoading = false }
        }
    }

    // MARK: search

    func beginSearch() { searching = true; query = ""; results = [] }
    func endSearch() { searching = false; query = ""; results = []; searchTask?.cancel() }
    func queryChanged() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.count < 2 { results = []; searchBusy = false; return }
        let scope = tab == 2 && !cwd.isEmpty ? [cwd] : roots
        let hidden = showHidden
        searchBusy = true
        searchTask = Task { [self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let r = await Task.detached(priority: .userInitiated) { () -> [FsItem] in
                var out: [FsItem] = []
                for s in scope { out += FsScan.find(in: s, query: q, hidden: hidden, limit: 300 - out.count); if out.count >= 300 { break } }
                return out
            }.value
            if Task.isCancelled { return }
            results = r; searchBusy = false
        }
    }

    // MARK: selection

    func toggle(_ p: String) { if selection.contains(p) { selection.remove(p) } else { selection.insert(p) } }
    func selectAll(_ list: [FsItem]) {
        let all = Set(list.map { $0.path })
        selection = selection.isSuperset(of: all) ? [] : all
    }

    // MARK: actions

    func toast(_ t: String) {
        toastText = t
        toastTask?.cancel()
        toastTask = Task { [self] in try? await Task.sleep(nanoseconds: 2_300_000_000); if !Task.isCancelled { toastText = nil } }
    }

    func newFolder(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !n.contains("/"), !cwd.isEmpty else { toast("Enter a valid name"); return }
        if Fs.mkdir(cwd + "/" + n) { reload(); toast("Created \(n)") } else { toast("Could not create the folder") }
    }

    func rename(_ p: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !n.contains("/") else { toast("Enter a valid name"); return }
        if Fs.rename(p, n) { if favs.remove(p) != nil { favs.insert((Fs.parent(p) ?? "") + "/" + n); saveFavs() }; selection.removeAll(); reload(); refreshRecentSoon(); toast("Renamed") }
        else { toast("That name is taken or can't be used") }
    }

    func delete(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        selection.removeAll()
        Task { [self] in
            let st = await Task.detached { UndoTrash.stash(paths) }.value
            if st.isEmpty { toast("Could not delete"); return }
            let gone = Set(st.map { $0.orig })
            raw.removeAll { gone.contains($0.path) }; resort()
            recent.removeAll { gone.contains($0.path) }; big.removeAll { gone.contains($0.path) }
            catItems.removeAll { gone.contains($0.path) }; results.removeAll { gone.contains($0.path) }
            for g in gone where favs.contains(g) { favs.remove(g) }
            saveFavs(); Fs.clearCounts()
            postUndo(FilesUndo(kind: "Deleted", trash: st))
        }
    }

    func copyOrCut(_ paths: [String], cut: Bool) {
        clip = FilesClip(paths: paths, cut: cut); selection.removeAll()
        toast(cut ? "Open the destination folder, then tap Paste here" : "Copied. Open the destination folder, then tap Paste here")
    }

    func paste() {
        guard let c = clip else { return }
        guard !cwd.isEmpty else { toast("Open a folder first"); return }
        let dir = cwd
        clip = nil
        Task { [self] in
            let res = await Task.detached(priority: .userInitiated) { () -> (Int, [FilesMove]) in
                var ok = 0
                var pairs: [FilesMove] = []
                for p in c.paths {
                    let name = (p as NSString).lastPathComponent
                    if c.cut {
                        if Fs.parent(p) == dir { ok += 1; continue }
                        if Fs.isDir(p), dir == p || dir.hasPrefix(p + "/") { continue }
                        let dst = Fs.unique(dir, name)
                        if Fs.move(url: URL(fileURLWithPath: p), to: URL(fileURLWithPath: dst)) { ok += 1; pairs.append(FilesMove(from: p, to: dst)) }
                    } else if Fs.copy(p, dir) { ok += 1 }
                }
                return (ok, pairs)
            }.value
            reload(); refreshRecentSoon(); Fs.clearCounts()
            if res.0 == 0 { toast("Could not paste here") }
            else if c.cut, !res.1.isEmpty { postUndo(FilesUndo(kind: "Moved", moved: res.1)) }
            else { toast(c.cut ? "Moved" : "Pasted \(res.0) item(s)") }
        }
    }

    func compress(_ paths: [String]) {
        guard let first = paths.first else { return }
        let dir = Fs.parent(first) ?? cwd
        let name = paths.count == 1 ? ((first as NSString).lastPathComponent as NSString).deletingPathExtension + ".zip" : "Archive.zip"
        selection.removeAll()
        toast("Compressing…")
        Task { [self] in
            let out = await Task.detached(priority: .userInitiated) { FsZip.zip(paths, into: dir, name: name) }.value
            reload(); refreshRecentSoon()
            if let out { toast("Created \((out as NSString).lastPathComponent)") } else { toast("Could not compress (files over 4 GB are not supported)") }
        }
    }

    func extract(_ zip: String) {
        let dir = Fs.parent(zip) ?? cwd
        let stem = ((zip as NSString).lastPathComponent as NSString).deletingPathExtension
        let out = Fs.unique(dir, stem.isEmpty ? "Extracted" : stem)
        selection.removeAll()
        toast("Extracting…")
        Task { [self] in
            let r = await Task.detached(priority: .userInitiated) { () -> Bool in
                do { _ = try FsZip.unzip(zip, into: out); return true } catch { try? FileManager.default.removeItem(atPath: out); return false }
            }.value
            reload(); refreshRecentSoon()
            toast(r ? "Extracted" : "Could not extract this file")
        }
    }

    func toggleFav(_ p: String) { if favs.contains(p) { favs.remove(p) } else { favs.insert(p) }; saveFavs() }
    private func saveFavs() { UserDefaults.standard.set(Array(favs), forKey: "fs_favs") }

    private var recentTask: Task<Void, Never>?
    func refreshRecentSoon() {
        recentTask?.cancel()
        let r = roots
        recentTask = Task { [self] in
            let rec = await Task.detached(priority: .utility) { FsScan.recent(roots: r, cat: nil, limit: 120) }.value
            if !Task.isCancelled { recent = rec }
        }
    }

    // MARK: undo pill (UndoBus)

    func postUndo(_ u: FilesUndo) {
        commitUndo()
        undo = u
        undoTask = Task { [self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { commitUndo(); flashDone() }
        }
    }

    func commitUndo() {
        undoTask?.cancel()
        if let u = undo, !u.trash.isEmpty { let t = u.trash; Task.detached { UndoTrash.commit(t) } }
        undo = nil
    }

    private func flashDone() {
        donePill = true
        Task { [self] in try? await Task.sleep(nanoseconds: 1_300_000_000); donePill = false }
    }

    func doUndo() {
        guard let u = undo else { return }
        undoTask?.cancel(); undo = nil
        Task { [self] in
            await Task.detached {
                if !u.trash.isEmpty { UndoTrash.restore(u.trash) }
                for m in u.moved { _ = Fs.move(url: URL(fileURLWithPath: m.to), to: URL(fileURLWithPath: Fs.exists(m.from) ? Fs.unique(Fs.parent(m.from) ?? "/", (m.from as NSString).lastPathComponent) : m.from)) }
            }.value
            Fs.clearCounts(); reload(); refreshRecentSoon()
            if cat != nil { openCat(cat!) }
        }
    }
}
