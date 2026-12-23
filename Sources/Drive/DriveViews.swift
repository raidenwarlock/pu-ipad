import SwiftUI

private func kindIcon(_ f: DFile) -> String {
    if f.isFolder { return "folder.fill" }
    switch f.kind {
    case 1: return "photo"
    case 2: return "film"
    case 3: return "music.note"
    case 5: return "doc.zipper"
    case 6: return "doc.text"
    default: return "doc"
    }
}

private let driveDate: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; return f }()

// MARK: - root

struct DriveRootView: View {
    let close: () -> Void
    @ObservedObject private var auth = DriveAuth.shared
    @ObservedObject private var m = DriveModel.shared
    @State private var tab = 0
    @State private var setup = false
    @State private var query = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                StorageCard(addAccount: add)
                Picker("", selection: $tab) {
                    Text("Files").tag(0); Text("Duplicates").tag(1); Text("Backup").tag(2)
                }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 8)
                Group {
                    switch tab {
                    case 0: DriveFilesTab(query: query)
                    case 1: DriveDupTab()
                    default: DriveBackupTab()
                    }
                }
            }
            .background(FC.bg.ignoresSafeArea())
            .navigationTitle("Drive").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { close() } label: { Image(systemName: "xmark") } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { setup = true } label: { Image(systemName: "gearshape") }
                    Button { Task { await m.reload() } } label: { Image(systemName: "arrow.clockwise") }.disabled(m.loading)
                    Button { add() } label: { Image(systemName: "person.crop.circle.badge.plus") }
                }
            }
            .overlay { if let b = m.busy ?? (m.loading ? "Loading…" : nil) { BusyBadge(text: b) } }
            .alert("Drive", isPresented: Binding(get: { m.message != nil }, set: { if !$0 { m.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(m.message ?? "") }
            .sheet(isPresented: $setup) { DriveSetupSheet() }
            .task { if m.files.isEmpty && !auth.accounts.isEmpty { await m.reload() } }
        }
        .preferredColorScheme(.dark)
    }

    private func add() {
        if !auth.ready { setup = true; return }
        Task {
            do { let e = try await auth.addAccount(); await m.reload([e]) }
            catch DriveError.cancelled {}
            catch { m.message = error.localizedDescription }
        }
    }
}

struct BusyBadge: View {
    let text: String
    var body: some View {
        VStack { Spacer()
            HStack(spacing: 10) { ProgressView(); Text(text).font(.footnote) }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, 24)
        }
    }
}

// MARK: - storage

private struct StorageCard: View {
    let addAccount: () -> Void
    @ObservedObject private var auth = DriveAuth.shared
    @ObservedObject private var m = DriveModel.shared
    @State private var removing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if auth.accounts.isEmpty {
                Button(action: addAccount) { Label("Add a Google account", systemImage: "plus.circle.fill") }.foregroundStyle(FC.blue)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(driveSize(m.limitedUsed)).font(.system(size: 22, weight: .bold))
                    Text(m.totalLimit > 0 ? "of " + driveSize(m.totalLimit) : "").foregroundStyle(FC.sub)
                    Spacer()
                    Text("\(auth.accounts.count) account\(auth.accounts.count == 1 ? "" : "s") · \(m.all.count) files").font(.caption).foregroundStyle(FC.sub)
                }
                if m.totalLimit > 0 { Bar(fraction: Double(m.limitedUsed) / Double(m.totalLimit)) }
                ForEach(auth.accounts, id: \.self) { e in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(e).font(.footnote).lineLimit(1)
                            Spacer()
                            if let q = m.quotas[e] { Text(q.limit > 0 ? "\(driveSize(q.usage)) / \(driveSize(q.limit))" : driveSize(q.usage)).font(.caption).foregroundStyle(FC.sub) }
                            Button { removing = e } label: { Image(systemName: "xmark.circle").foregroundStyle(FC.sub) }.buttonStyle(.plain)
                        }
                        if let q = m.quotas[e], q.limit > 0 { Bar(fraction: Double(q.usage) / Double(q.limit)).frame(height: 4) }
                        if let q = m.quotas[e] {
                            Text("Drive \(driveSize(q.inDrive - q.trash)) · Trash \(driveSize(q.trash)) · Photos, Gmail and other \(driveSize(max(0, q.usage - q.inDrive)))")
                                .font(.caption2).foregroundStyle(FC.sub)
                        }
                        if let err = m.errors[e] {
                            HStack {
                                Text(err).font(.caption).foregroundStyle(FC.red)
                                Spacer()
                                Button("Sign in") { addAccount() }.font(.caption)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(FC.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(FC.stroke, lineWidth: 1))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .confirmationDialog("Remove \(removing ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove from this app", role: .destructive) { if let e = removing { m.forget(e) }; removing = nil }
        } message: { Text("Nothing is deleted from the drive.") }
    }
}

private struct Bar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(FC.stroke)
                Capsule().fill(fraction > 0.9 ? FC.red : FC.blue).frame(width: max(4, g.size.width * min(1, max(0, fraction))))
            }
        }.frame(height: 6)
    }
}

// MARK: - setup

struct DriveSetupSheet: View {
    @ObservedObject private var auth = DriveAuth.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Client ID") {
                    TextField("…apps.googleusercontent.com", text: $auth.clientID).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote)
                }
                Section("Create it once (free)") {
                    Text("1. console.cloud.google.com: new project, turn on Google Drive API.\n2. Google Auth Platform: External; add your mail ids as test users, then set the status to In production so sign-in lasts.\n3. Clients: Create client, type iOS, bundle ID:\n\(Bundle.main.bundleIdentifier ?? "")\n4. Paste the client ID above.")
                        .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .navigationTitle("Google setup").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

// MARK: - files tab

private struct DriveFilesTab: View {
    let query: String
    @ObservedObject private var auth = DriveAuth.shared
    @ObservedObject private var m = DriveModel.shared
    @State private var kind = -1
    @State private var mail: String?
    @State private var sort = 0

    private let chips: [(String, Int)] = [("All", -1), ("Audio", 3), ("Video", 2), ("Documents", 6), ("Zips", 5), ("Images", 1), ("Other", 0), ("Folders", -2)]

    private var items: [DFile] {
        var a = m.all
        if kind >= 0 { a = a.filter { $0.kind == kind } }
        if let mail { a = a.filter { $0.email == mail } }
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { a = a.filter { $0.name.localizedCaseInsensitiveContains(q) } }
        switch sort {
        case 1: return a.sorted { $0.size > $1.size }
        case 2: return a.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        default: return a.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chips, id: \.1) { c in
                        Button { kind = c.1 } label: {
                            Text(c.0).font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 6)
                                .background(kind == c.1 ? FC.blue : FC.card, in: Capsule())
                                .foregroundStyle(kind == c.1 ? Color.black : Color.white)
                        }.buttonStyle(.plain)
                    }
                    Menu {
                        Picker("Account", selection: $mail) { Text("All accounts").tag(String?.none); ForEach(auth.accounts, id: \.self) { Text($0).tag(Optional($0)) } }
                        Picker("Sort", selection: $sort) { Text("Name").tag(0); Text("Size").tag(1); Text("Date").tag(2) }
                    } label: { Image(systemName: "line.3.horizontal.decrease.circle").font(.title3) }
                }.padding(.horizontal, 16).padding(.bottom, 6)
            }
            if kind == -2 {
                List(auth.accounts, id: \.self) { e in
                    NavigationLink { DriveFolderView(email: e, folder: m.roots[e] ?? "root", title: e) } label: { Label(e, systemImage: "externaldrive") }
                }.listStyle(.plain)
            } else if items.isEmpty {
                Spacer()
                Text(auth.accounts.isEmpty ? "No accounts yet" : (m.loading ? "" : "Nothing here")).foregroundStyle(FC.sub)
                Spacer()
            } else {
                DriveList(items: items, showMail: mail == nil && auth.accounts.count > 1)
            }
        }
    }
}

struct DriveFolderView: View {
    let email: String
    let folder: String
    let title: String
    @ObservedObject private var m = DriveModel.shared
    var body: some View {
        let kids = m.children(email, of: folder).sorted { a, b in
            a.isFolder != b.isFolder ? a.isFolder : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        DriveList(items: kids, showMail: false)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .background(FC.bg)
    }
}

// MARK: - list and actions

private enum DAction: Identifiable {
    case move(DFile), copy(DFile), share(DFile), edit(DFile)
    var id: String {
        switch self {
        case .move(let f): return "m" + f.id
        case .copy(let f): return "c" + f.id
        case .share(let f): return "s" + f.id
        case .edit(let f): return "e" + f.id
        }
    }
}

private struct DPreview: Identifiable { let url: URL; let video: Bool; var id: String { url.path } }

struct DriveList: View {
    let items: [DFile]
    let showMail: Bool
    @ObservedObject private var m = DriveModel.shared
    @State private var action: DAction?
    @State private var preview: DPreview?
    @State private var renaming: DFile?
    @State private var newName = ""
    @State private var trashing: DFile?

    var body: some View {
        List(items) { f in
            Group {
                if f.isFolder {
                    NavigationLink { DriveFolderView(email: f.email, folder: f.fid, title: f.name) } label: { row(f) }
                } else {
                    Button { open(f) } label: { row(f) }.buttonStyle(.plain)
                }
            }
            .contextMenu { menu(f) }
            .listRowBackground(FC.bg)
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .fullScreenCover(item: $preview, onDismiss: { try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("drive_preview")) }) { p in
            if p.video { FilesVideoScreen(url: p.url) } else { FilesQuickLook(url: p.url) }
        }
        .sheet(item: $action) { a in
            switch a {
            case .move(let f): DriveFolderPicker(file: f, move: true)
            case .copy(let f): DriveFolderPicker(file: f, move: false)
            case .share(let f): DriveShareSheet(file: f)
            case .edit(let f): DriveTextEditor(file: f)
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let f = renaming { let n = newName.trimmingCharacters(in: .whitespaces); if !n.isEmpty { Task { await m.rename(f, n) } } } }
        }
        .confirmationDialog("Move “\(trashing?.name ?? "")” to the Trash?", isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }), titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { if let f = trashing { Task { await m.trash(f) } } }
        }
    }

    private func row(_ f: DFile) -> some View {
        HStack(spacing: 12) {
            Image(systemName: kindIcon(f)).font(.title3).frame(width: 30).foregroundStyle(f.isFolder ? FC.folder : FC.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).lineLimit(1)
                Text([showMail ? f.email : nil, f.isFolder ? nil : driveSize(f.size), f.modified.map { driveDate.string(from: $0) }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(FC.sub).lineLimit(1)
            }
        }
    }

    @ViewBuilder private func menu(_ f: DFile) -> some View {
        if !f.isFolder { Button { open(f) } label: { Label("Preview", systemImage: "eye") } }
        if f.editableText { Button { action = .edit(f) } label: { Label("Edit", systemImage: "pencil.line") } }
        if let u = URL(string: f.link), !f.link.isEmpty { Button { UIApplication.shared.open(u) } label: { Label("Open in Google Drive", systemImage: "safari") } }
        Button { newName = f.name; renaming = f } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
        Button { action = .move(f) } label: { Label("Move…", systemImage: "folder") }
        if !f.isFolder { Button { action = .copy(f) } label: { Label("Copy…", systemImage: "doc.on.doc") } }
        Button { action = .share(f) } label: { Label("Share…", systemImage: "square.and.arrow.up") }
        Button(role: .destructive) { trashing = f } label: { Label("Move to Trash", systemImage: "trash") }
    }

    private func open(_ f: DFile) {
        Task {
            m.busy = "Opening…"
            defer { m.busy = nil }
            do {
                let tmp = try await DriveAPI.download(f)
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drive_preview/" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var name = f.name.replacingOccurrences(of: "/", with: "_")
                if f.isNative, let e = DriveAPI.exportInfo(f.mime, forBackup: false), !name.lowercased().hasSuffix("." + e.ext) { name += "." + e.ext }
                let dest = dir.appendingPathComponent(name)
                try FileManager.default.moveItem(at: tmp, to: dest)
                preview = DPreview(url: dest, video: f.kind == 2)
            } catch { m.message = error.localizedDescription }
        }
    }
}

// MARK: - move / copy

private struct DriveFolderPicker: View {
    let file: DFile
    let move: Bool
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = DriveAuth.shared
    @ObservedObject private var m = DriveModel.shared
    var body: some View {
        NavigationStack {
            List(auth.accounts, id: \.self) { e in
                NavigationLink { PickFolder(file: file, move: move, email: e, folder: m.roots[e] ?? "root", title: e, done: { dismiss() }) } label: {
                    Label(e, systemImage: "externaldrive")
                }
            }
            .navigationTitle(move ? "Move to…" : "Copy to…").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct PickFolder: View {
    let file: DFile
    let move: Bool
    let email: String
    let folder: String
    let title: String
    let done: () -> Void
    @ObservedObject private var m = DriveModel.shared
    var body: some View {
        let subs = m.children(email, of: folder).filter { $0.isFolder && $0.id != file.id }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        List(subs) { s in
            NavigationLink { PickFolder(file: file, move: move, email: email, folder: s.fid, title: s.name, done: done) } label: { Label(s.name, systemImage: "folder.fill") }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                done()
                Task { await m.transfer(file, move: move, toEmail: email, parent: folder) }
            } label: {
                Text((move ? "Move" : "Copy") + " here" + (email != file.email ? " (to another account)" : "")).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
            }.buttonStyle(.borderedProminent).padding()
        }
    }
}

// MARK: - share

private struct DriveShareSheet: View {
    let file: DFile
    @Environment(\.dismiss) private var dismiss
    @State private var link: URL?
    @State private var mail = ""
    @State private var editor = false
    @State private var working = false
    @State private var note: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Anyone with the link") {
                    if let link {
                        ShareLink(item: link) { Label("Share the link", systemImage: "square.and.arrow.up") }
                        Button("Copy") { UIPasteboard.general.url = link }
                    } else {
                        Button(working ? "Please wait…" : "Create link") {
                            working = true
                            Task {
                                do { link = try await DriveAPI.publicLink(file) } catch { note = error.localizedDescription }
                                working = false
                            }
                        }.disabled(working)
                    }
                }
                Section("A person") {
                    TextField("Mail id", text: $mail).textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                    Picker("Can", selection: $editor) { Text("View").tag(false); Text("Edit").tag(true) }.pickerStyle(.segmented)
                    Button("Share") {
                        working = true
                        Task {
                            do { try await DriveAPI.shareWith(file, mail: mail.trimmingCharacters(in: .whitespaces), editor: editor); note = "Shared with \(mail)." }
                            catch { note = error.localizedDescription }
                            working = false
                        }
                    }.disabled(working || !mail.contains("@"))
                }
                if let note { Section { Text(note).font(.footnote) } }
            }
            .navigationTitle(file.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

// MARK: - edit text

private struct DriveTextEditor: View {
    let file: DFile
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Group {
                if loaded { TextEditor(text: $text).font(.system(.body, design: .monospaced)).padding(8) }
                else if let error { Text(error).foregroundStyle(FC.red).padding() }
                else { ProgressView() }
            }
            .navigationTitle(file.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(saving ? "Saving…" : "Save") { save() }.disabled(!loaded || saving) }
            }
            .task { await load() }
        }
    }
    private func load() async {
        if file.size > 2_000_000 { error = "Too big to edit here."; return }
        do {
            let tmp = try await DriveAPI.download(file)
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard let s = try? String(contentsOf: tmp, encoding: .utf8) else { error = "Not a text file."; return }
            text = s; loaded = true
        } catch { self.error = error.localizedDescription }
    }
    private func save() {
        saving = true
        Task {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: tmp) }
            do {
                try Data(text.utf8).write(to: tmp)
                try await DriveAPI.replaceContent(file, with: tmp)
                await DriveModel.shared.reload([file.email])
                dismiss()
            } catch { self.error = error.localizedDescription; loaded = false }
            saving = false
        }
    }
}

// MARK: - duplicates

private struct DriveDupTab: View {
    @ObservedObject private var m = DriveModel.shared
    @State private var groups: [DupGroup] = []
    @State private var keep: [String: String] = [:]
    @State private var scanned = false
    @State private var confirm: [(DupGroup, String)]?

    private func scan() {
        groups = m.duplicates()
        for g in groups where keep[g.id] == nil || !g.files.contains(where: { $0.id == keep[g.id] }) { keep[g.id] = g.files[0].id }
        scanned = true
    }

    private func pending(_ list: [DupGroup]) -> [(DupGroup, String)] { list.map { ($0, keep[$0.id] ?? $0.files[0].id) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { scan() } label: { Label(scanned ? "Scan again" : "Find duplicates", systemImage: "magnifyingglass") }
                Spacer()
                if !groups.isEmpty {
                    Button("Clean all (\(driveSize(groups.reduce(0) { $0 + $1.extraBytes })))") { confirm = pending(groups) }.foregroundStyle(FC.red)
                }
            }.padding(.horizontal, 16).padding(.bottom, 8)
            if scanned && groups.isEmpty {
                Spacer(); Text("No duplicates across your accounts").foregroundStyle(FC.sub); Spacer()
            } else {
                List(groups) { g in
                    Section {
                        ForEach(g.files) { f in
                            Button { keep[g.id] = f.id } label: {
                                HStack {
                                    Image(systemName: keep[g.id] == f.id ? "checkmark.circle.fill" : "circle").foregroundStyle(keep[g.id] == f.id ? FC.green : FC.sub)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(f.name).lineLimit(1)
                                        Text(f.email + " · " + driveSize(f.size)).font(.caption).foregroundStyle(FC.sub)
                                    }
                                    Spacer()
                                    if keep[g.id] == f.id { Text("Keep").font(.caption.weight(.bold)).foregroundStyle(FC.green) }
                                }
                            }.buttonStyle(.plain)
                        }
                        Button("Trash the other \(g.files.count - 1)", role: .destructive) { confirm = pending([g]) }
                    }
                    .listRowBackground(FC.card)
                }.listStyle(.insetGrouped).scrollContentBackground(.hidden)
            }
        }
        .alert("Move copies to the Trash?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) {
                let c = confirm ?? []
                Task { await m.trashOthers(c); scan() }
            }
        } message: {
            let c = confirm ?? []
            Text("\(c.reduce(0) { $0 + $1.0.files.count - 1 }) file(s), \(driveSize(c.reduce(0) { $0 + $1.0.extraBytes })). The copy marked Keep stays. Trashed files stay in each drive's Trash for 30 days.")
        }
    }
}

// MARK: - backup

private struct DriveBackupTab: View {
    @ObservedObject private var auth = DriveAuth.shared
    @ObservedObject private var b = DriveBackup.shared
    @State private var chosen: Set<String> = []
    @State private var exportDocs = true
    @State private var keepAwake = true
    @State private var size: Int64 = 0

    var body: some View {
        Form {
            Section("Back up to this iPad") {
                ForEach(auth.accounts, id: \.self) { e in
                    Toggle(e, isOn: Binding(get: { chosen.contains(e) }, set: { if $0 { chosen.insert(e) } else { chosen.remove(e) } }))
                }
                Toggle("Google Docs, Sheets and Slides as Office files", isOn: $exportDocs)
                Toggle("Keep going when I leave the app", isOn: $keepAwake)
            }
            Section {
                if b.running {
                    ProgressView(value: Double(b.done), total: Double(max(b.total, 1)))
                    Text("\(b.done) of \(b.total) · \(b.current)").font(.footnote).lineLimit(1)
                    Button("Stop", role: .destructive) { b.cancel() }
                } else {
                    Button("Back up now") { b.start(auth.accounts.filter { chosen.contains($0) }, exportDocs: exportDocs, keepAwake: keepAwake) }
                        .disabled(chosen.isEmpty)
                    if !b.summary.isEmpty { Text(b.summary).font(.footnote).foregroundStyle(.secondary) }
                    if size > 0 { Text("On this iPad: \(driveSize(size)) in Drive Backup").font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .onAppear { if chosen.isEmpty { chosen = Set(auth.accounts) }; size = b.localSize() }
        .onChange(of: b.running) { _, r in if !r { size = b.localSize() } }
    }
}
