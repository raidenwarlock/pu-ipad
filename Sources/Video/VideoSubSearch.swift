import SwiftUI
import Foundation

// MARK: - online subtitle search (SubDL)

struct SubResult: Identifiable {
    let id = UUID()
    let release: String
    let url: String
    let lang: String
    let hi: Bool
    let season: Int?
    let episode: Int?
}

private struct SubDLReply: Decodable {
    let status: Bool?
    let error: String?
    let subtitles: [SubDLSub]?
}

private struct SubDLSub: Decodable {
    let release: String
    let url: String
    let lang: String
    let hi: Bool
    let season: Int?
    let episode: Int?

    private enum K: String, CodingKey { case release_name, name, url, season, episode, hi, lang, language }

    private static func int(_ c: KeyedDecodingContainer<K>, _ k: K) -> Int? {
        if let v = try? c.decodeIfPresent(Int.self, forKey: k) { return v }
        if let s = try? c.decodeIfPresent(String.self, forKey: k) { return Int(s) }
        return nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        let rn: String? = try? c.decodeIfPresent(String.self, forKey: .release_name)
        let nm: String? = try? c.decodeIfPresent(String.self, forKey: .name)
        release = rn ?? nm ?? "Subtitle"
        url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? ""
        let l1: String? = try? c.decodeIfPresent(String.self, forKey: .lang)
        let l2: String? = try? c.decodeIfPresent(String.self, forKey: .language)
        lang = l1 ?? l2 ?? ""
        hi = (try? c.decodeIfPresent(Bool.self, forKey: .hi)) ?? false
        let s: Int? = SubDLSub.int(c, .season)
        let e: Int? = SubDLSub.int(c, .episode)
        season = (s ?? 0) > 0 ? s : nil
        episode = (e ?? 0) > 0 ? e : nil
    }
}

@MainActor
final class SubSearchModel: ObservableObject {
    static let languages: [(code: String, name: String)] = [
        ("EN", "English"), ("ES", "Spanish"), ("FR", "French"), ("DE", "German"), ("IT", "Italian"),
        ("PT", "Portuguese"), ("BR_PT", "Portuguese (Brazil)"), ("RU", "Russian"), ("TR", "Turkish"),
        ("AR", "Arabic"), ("HI", "Hindi"), ("TA", "Tamil"), ("TE", "Telugu"), ("ML", "Malayalam"),
        ("KN", "Kannada"), ("BN", "Bengali"), ("ID", "Indonesian"), ("ZH", "Chinese"),
        ("JA", "Japanese"), ("KO", "Korean"), ("NL", "Dutch"), ("PL", "Polish"), ("VI", "Vietnamese"),
    ]
    private static let keyName = "subdl_api_key"
    private static let langName = "subdl_lang"

    @Published var query: String
    @Published var lang: String
    @Published var apiKey: String
    @Published var keyDraft = ""
    @Published var results: [SubResult] = []
    @Published var busy = false
    @Published var message: String? = nil
    @Published var workingOn: UUID? = nil
    let season: Int?
    let episode: Int?

    init(title: String) {
        query = VideoNaming.searchName(title)
        let ep = VideoNaming.episode(title)
        season = ep?.season
        episode = (ep?.episode ?? 0) > 0 ? ep?.episode : nil
        lang = UserDefaults.standard.string(forKey: SubSearchModel.langName) ?? "EN"
        apiKey = UserDefaults.standard.string(forKey: SubSearchModel.keyName) ?? ""
    }

    func saveKey() {
        let k: String = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { return }
        UserDefaults.standard.set(k, forKey: SubSearchModel.keyName)
        apiKey = k
        keyDraft = ""
        message = nil
    }

    func forgetKey() {
        UserDefaults.standard.removeObject(forKey: SubSearchModel.keyName)
        apiKey = ""
        results = []
    }

    func setLang(_ c: String) {
        lang = c
        UserDefaults.standard.set(c, forKey: SubSearchModel.langName)
    }

    func search() async {
        let q: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty || apiKey.isEmpty { return }
        busy = true
        message = nil
        results = []
        defer { busy = false }
        var comps = URLComponents(string: "https://api.subdl.com/api/v1/subtitles")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "film_name", value: q),
            URLQueryItem(name: "languages", value: lang),
            URLQueryItem(name: "subs_per_page", value: "30"),
        ]
        if let s = season {
            items.append(URLQueryItem(name: "type", value: "tv"))
            items.append(URLQueryItem(name: "season_number", value: String(s)))
            if let e = episode { items.append(URLQueryItem(name: "episode_number", value: String(e))) }
        } else {
            items.append(URLQueryItem(name: "type", value: "movie"))
        }
        comps?.queryItems = items
        guard let url = comps?.url else { message = "Couldn't build that search."; return }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 25
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code: Int = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let reply: SubDLReply? = try? JSONDecoder().decode(SubDLReply.self, from: data)
            if code == 401 || code == 403 {
                message = "SubDL didn't accept the API key. Check it and try again."
                return
            }
            guard let r = reply else {
                message = "Couldn't read the answer from SubDL (code \(code))."
                return
            }
            if r.status == false {
                message = r.error ?? "SubDL found nothing for that name."
                return
            }
            var out: [SubResult] = []
            for s in r.subtitles ?? [] where !s.url.isEmpty {
                out.append(SubResult(release: s.release, url: s.url, lang: s.lang, hi: s.hi, season: s.season, episode: s.episode))
            }
            if let e = episode {
                // exact episode first
                out.sort { (a, b) in (a.episode == e ? 0 : 1) < (b.episode == e ? 0 : 1) }
            }
            results = out
            if out.isEmpty { message = "No subtitles found. Try a shorter name or another language." }
        } catch {
            message = "No connection to SubDL: \(error.localizedDescription)"
        }
    }

    /// Downloads one result, unpacks it and returns the subtitle file inside the app's own folder.
    func fetch(_ r: SubResult) async -> URL? {
        workingOn = r.id
        message = nil
        defer { workingOn = nil }
        let path: String = r.url.hasPrefix("/") ? r.url : "/" + r.url
        guard let url = URL(string: "https://dl.subdl.com" + path) else { message = "Bad download link."; return nil }
        let want: Int? = episode
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 40
            let (data, _) = try await URLSession.shared.data(for: req)
            if data.count > 20_000_000 { message = "That file is too big."; return nil }
            let saved: URL? = await Task.detached { () -> URL? in
                SubSearchModel.unpack(data, wantEpisode: want, fallbackName: r.release)
            }.value
            if saved == nil { message = "No subtitle file was inside that download." }
            return saved
        } catch {
            message = "Download failed: \(error.localizedDescription)"
            return nil
        }
    }

    nonisolated private static func unpack(_ data: Data, wantEpisode: Int?, fallbackName: String) -> URL? {
        let fm = FileManager.default
        let work: URL = fm.temporaryDirectory.appendingPathComponent("subdl-" + UUID().uuidString)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let exts: Set<String> = ["srt", "ass", "ssa", "vtt"]
        var picked: URL? = nil

        let isZip: Bool = data.count > 4 && data[0] == 0x50 && data[1] == 0x4B
        if isZip {
            let zip: URL = work.appendingPathComponent("s.zip")
            let out: URL = work.appendingPathComponent("out")
            try? fm.createDirectory(at: out, withIntermediateDirectories: true)
            guard (try? data.write(to: zip)) != nil else { return nil }
            guard (try? FsZip.unzip(zip.path, into: out.path)) != nil else { return nil }
            var found: [URL] = []
            if let en = fm.enumerator(at: out, includingPropertiesForKeys: nil) {
                for case let u as URL in en where exts.contains(u.pathExtension.lowercased()) { found.append(u) }
            }
            if let e = wantEpisode {
                let pats: [String] = ["e" + String(format: "%02d", e), "e" + String(e), "x" + String(format: "%02d", e), "episode " + String(e), "ep" + String(e)]
                if let m = found.first(where: { u in
                    let n: String = u.lastPathComponent.lowercased()
                    return pats.contains(where: { n.contains($0) })
                }) { picked = m }
            }
            if picked == nil {
                picked = found.max(by: { a, b in
                    let x: Int = (try? fm.attributesOfItem(atPath: a.path)[.size] as? Int) ?? 0
                    let y: Int = (try? fm.attributesOfItem(atPath: b.path)[.size] as? Int) ?? 0
                    return x < y
                })
            }
        } else {
            let raw: URL = work.appendingPathComponent("raw.srt")
            if (try? data.write(to: raw)) != nil { picked = raw }
        }
        guard let src = picked, let bytes = try? Data(contentsOf: src), !SubParser.parse(SubParser.decode(bytes)).isEmpty else { return nil }

        let base: URL = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("Subtitles", isDirectory: true)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        var name: String = src.lastPathComponent
        if name == "raw.srt" { name = fallbackName + ".srt" }
        let bad: CharacterSet = CharacterSet(charactersIn: "/\\:?*\"<>|")
        name = name.components(separatedBy: bad).joined(separator: " ")
        let dest: URL = base.appendingPathComponent(UUID().uuidString.prefix(6) + "-" + name)
        guard (try? bytes.write(to: dest)) != nil else { return nil }
        return dest
    }
}

struct SubSearchSheet: View {
    @ObservedObject var model: PlayerModel
    @StateObject private var s: SubSearchModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    init(model: PlayerModel) {
        self.model = model
        _s = StateObject(wrappedValue: SubSearchModel(title: model.title))
    }

    var body: some View {
        NavigationStack {
            List {
                if s.apiKey.isEmpty {
                    Section {
                        Text("Subtitles come from SubDL. It needs a free API key (2000 searches a day), which you only enter once.")
                            .font(.system(size: 15))
                        Button { if let u = URL(string: "https://subdl.com/panel/api") { openURL(u) } } label: {
                            Label("Get a free key at subdl.com", systemImage: "key")
                        }
                        TextField("Paste your API key", text: $s.keyDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save key") { s.saveKey() }
                            .disabled(s.keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    } header: { Text("One-time setup") }
                } else {
                    Section {
                        TextField("Movie or show name", text: $s.query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { Task { await s.search() } }
                        Picker("Language", selection: Binding(get: { s.lang }, set: { s.setLang($0) })) {
                            ForEach(SubSearchModel.languages, id: \.code) { l in Text(l.name).tag(l.code) }
                        }
                        if let sn = s.season {
                            Text("Looking for season \(sn)" + (s.episode != nil ? ", episode \(s.episode ?? 0)" : ""))
                                .font(.system(size: 14)).foregroundStyle(.secondary)
                        }
                        Button { Task { await s.search() } } label: {
                            HStack {
                                Text("Search")
                                Spacer()
                                if s.busy { ProgressView() }
                            }
                        }
                        .disabled(s.busy || s.query.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let m = s.message {
                        Section { Text(m).font(.system(size: 15)).foregroundStyle(.secondary) }
                    }
                    if !s.results.isEmpty {
                        Section {
                            ForEach(s.results) { r in
                                Button {
                                    Task {
                                        if let u = await s.fetch(r) {
                                            model.pickedSubtitle(.success([u]))
                                            dismiss()
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(r.release).font(.system(size: 16)).lineLimit(3).multilineTextAlignment(.leading)
                                            HStack(spacing: 8) {
                                                if !r.lang.isEmpty { Text(r.lang).font(.system(size: 12, weight: .semibold)) }
                                                if r.hi { Text("Hearing impaired").font(.system(size: 12)) }
                                                if let e = r.episode { Text("E\(e)").font(.system(size: 12)) }
                                            }
                                            .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if s.workingOn == r.id { ProgressView() }
                                        else { Image(systemName: "arrow.down.circle").font(.system(size: 20)) }
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(s.workingOn != nil)
                            }
                        } header: { Text("\(s.results.count) results") }
                    }
                    Section {
                        Button("Change API key", role: .destructive) { s.forgetKey() }
                    }
                }
            }
            .navigationTitle("Search subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } }
            }
            .task {
                if !s.apiKey.isEmpty && s.results.isEmpty { await s.search() }
            }
        }
        .preferredColorScheme(.dark)
    }
}
