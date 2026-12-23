import Foundation

struct DFile: Identifiable, Hashable {
    var fid: String
    var name: String
    var mime: String
    var size: Int64
    var md5: String
    var modified: Date?
    var parents: [String]
    var link: String
    var email: String

    var id: String { email + "/" + fid }
    var isFolder: Bool { mime == "application/vnd.google-apps.folder" }
    var isNative: Bool { mime.hasPrefix("application/vnd.google-apps.") && !isFolder }
    /// 0 other, 1 image, 2 video, 3 audio, 5 archive, 6 document
    var kind: Int {
        if isNative { return 6 }
        let k = FsRules.kind(name)
        if k != 0 { return k }
        if mime.hasPrefix("audio/") { return 3 }
        if mime.hasPrefix("video/") { return 2 }
        if mime.hasPrefix("image/") { return 1 }
        if mime.contains("zip") || mime.contains("compressed") { return 5 }
        if mime.hasPrefix("text/") || mime.contains("pdf") || mime.contains("officedocument") { return 6 }
        return 0
    }
    var editableText: Bool {
        ["txt", "md", "json", "csv", "xml", "log", "html", "css", "js", "yaml", "yml", "ini", "swift", "py", "srt", "lrc"].contains((name as NSString).pathExtension.lowercased())
    }
}

struct DQuota {
    var limit: Int64      // 0: no limit
    var usage: Int64
    var inDrive: Int64
    var trash: Int64
}

enum DriveAPI {
    private static let files = "https://www.googleapis.com/drive/v3/files"
    private static let fields = "id,name,mimeType,size,md5Checksum,modifiedTime,parents,webViewLink"

    static func url(_ s: String, _ q: [String: String] = [:]) -> URL {
        var c = URLComponents(string: s)!
        if !q.isEmpty { c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return c.url!
    }

    static func data(_ email: String, _ u: URL, method: String = "GET", body: Data? = nil, retry: Bool = true) async throws -> Data {
        let tok = try await DriveAuth.shared.token(email)
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && retry { await DriveAuth.shared.forget(email); return try await data(email, u, method: method, body: body, retry: false) }
        guard (200..<300).contains(code) else { throw httpError(code, d) }
        return d
    }

    private static func httpError(_ code: Int, _ d: Data) -> DriveError {
        let m = ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? ""
        return .http(code, m)
    }

    private static func json(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:] }
    private static func body(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }

    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()

    static func parse(_ o: [String: Any], _ email: String) -> DFile {
        DFile(fid: o["id"] as? String ?? "", name: o["name"] as? String ?? "", mime: o["mimeType"] as? String ?? "",
              size: Int64(o["size"] as? String ?? "") ?? 0, md5: o["md5Checksum"] as? String ?? "",
              modified: (o["modifiedTime"] as? String).flatMap { iso.date(from: $0) }, parents: o["parents"] as? [String] ?? [],
              link: o["webViewLink"] as? String ?? "", email: email)
    }

    /// Everything you own that is not in the Trash, folders included.
    static func list(_ email: String) async throws -> [DFile] {
        var all: [DFile] = []
        var page = ""
        repeat {
            var q = ["q": "trashed=false and 'me' in owners", "fields": "nextPageToken,files(\(fields))", "pageSize": "1000"]
            if !page.isEmpty { q["pageToken"] = page }
            let j = json(try await data(email, url(files, q)))
            for o in (j["files"] as? [[String: Any]]) ?? [] { all.append(parse(o, email)) }
            page = j["nextPageToken"] as? String ?? ""
        } while !page.isEmpty
        return all
    }

    static func rootID(_ email: String) async throws -> String {
        json(try await data(email, url(files + "/root", ["fields": "id"])))["id"] as? String ?? "root"
    }

    static func about(_ email: String) async throws -> DQuota {
        let j = json(try await data(email, url("https://www.googleapis.com/drive/v3/about", ["fields": "storageQuota"])))
        let s = j["storageQuota"] as? [String: Any] ?? [:]
        func n(_ k: String) -> Int64 { Int64(s[k] as? String ?? "") ?? 0 }
        return DQuota(limit: n("limit"), usage: n("usage"), inDrive: n("usageInDrive"), trash: n("usageInDriveTrash"))
    }

    static func current(_ f: DFile) async throws -> (trashed: Bool, md5: String) {
        let j = json(try await data(f.email, url(files + "/" + f.fid, ["fields": "trashed,md5Checksum"])))
        return (j["trashed"] as? Bool ?? false, j["md5Checksum"] as? String ?? "")
    }

    static func trash(_ f: DFile) async throws { _ = try await data(f.email, url(files + "/" + f.fid, ["fields": "id"]), method: "PATCH", body: body(["trashed": true])) }

    static func rename(_ f: DFile, _ name: String) async throws { _ = try await data(f.email, url(files + "/" + f.fid, ["fields": "id"]), method: "PATCH", body: body(["name": name])) }

    static func move(_ f: DFile, to parent: String) async throws {
        _ = try await data(f.email, url(files + "/" + f.fid, ["addParents": parent, "removeParents": f.parents.joined(separator: ","), "fields": "id"]), method: "PATCH", body: Data("{}".utf8))
    }

    static func copy(_ f: DFile, to parent: String) async throws {
        _ = try await data(f.email, url(files + "/" + f.fid + "/copy", ["fields": "id"]), method: "POST", body: body(["name": f.name, "parents": [parent]]))
    }

    /// A link anyone can open (view only).
    static func publicLink(_ f: DFile) async throws -> URL {
        _ = try await data(f.email, url(files + "/" + f.fid + "/permissions"), method: "POST", body: body(["role": "reader", "type": "anyone"]))
        let j = json(try await data(f.email, url(files + "/" + f.fid, ["fields": "webViewLink"])))
        guard let s = j["webViewLink"] as? String, let u = URL(string: s) else { throw DriveError.other("No link.") }
        return u
    }

    static func shareWith(_ f: DFile, mail: String, editor: Bool) async throws {
        _ = try await data(f.email, url(files + "/" + f.fid + "/permissions", ["sendNotificationEmail": "true"]), method: "POST",
                           body: body(["role": editor ? "writer" : "reader", "type": "user", "emailAddress": mail]))
    }

    static func exportInfo(_ mime: String, forBackup: Bool) -> (mime: String, ext: String)? {
        switch mime {
        case "application/vnd.google-apps.document":
            return forBackup ? ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx") : ("application/pdf", "pdf")
        case "application/vnd.google-apps.spreadsheet":
            return forBackup ? ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx") : ("application/pdf", "pdf")
        case "application/vnd.google-apps.presentation":
            return forBackup ? ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx") : ("application/pdf", "pdf")
        case "application/vnd.google-apps.drawing": return ("image/png", "png")
        default: return nil
        }
    }

    /// Downloads a file (Google documents are exported) to a temporary file and returns it.
    static func download(_ f: DFile, forBackup: Bool = false, retry: Bool = true) async throws -> URL {
        let u: URL
        if f.isNative {
            guard let e = exportInfo(f.mime, forBackup: forBackup) else { throw DriveError.other("This kind of Google file can't be downloaded.") }
            u = url(files + "/" + f.fid + "/export", ["mimeType": e.mime])
        } else {
            u = url(files + "/" + f.fid, ["alt": "media"])
        }
        var r = URLRequest(url: u)
        r.setValue("Bearer " + (try await DriveAuth.shared.token(f.email)), forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 120
        let (tmp, resp) = try await URLSession.shared.download(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && retry { await DriveAuth.shared.forget(f.email); return try await download(f, forBackup: forBackup, retry: false) }
        guard (200..<300).contains(code) else {
            let d = (try? Data(contentsOf: tmp)) ?? Data()
            try? FileManager.default.removeItem(at: tmp)
            throw httpError(code, d)
        }
        return tmp
    }

    /// Uploads a local file into a folder of the account.
    static func upload(_ email: String, local: URL, name: String, mime: String, parent: String) async throws {
        let boundary = "pu" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let bodyURL = FileManager.default.temporaryDirectory.appendingPathComponent(boundary + ".part")
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        FileManager.default.createFile(atPath: bodyURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: bodyURL)
        let meta = String(data: body(["name": name, "parents": [parent]]), encoding: .utf8) ?? "{}"
        out.write(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n\(meta)\r\n--\(boundary)\r\nContent-Type: \(mime.isEmpty ? "application/octet-stream" : mime)\r\n\r\n".utf8))
        let src = try FileHandle(forReadingFrom: local)
        while true {
            let chunk = src.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            out.write(chunk)
        }
        try? src.close()
        out.write(Data("\r\n--\(boundary)--\r\n".utf8))
        try? out.close()
        var r = URLRequest(url: url("https://www.googleapis.com/upload/drive/v3/files", ["uploadType": "multipart", "fields": "id"]))
        r.httpMethod = "POST"
        r.setValue("Bearer " + (try await DriveAuth.shared.token(email)), forHTTPHeaderField: "Authorization")
        r.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 600
        let (d, resp) = try await URLSession.shared.upload(for: r, fromFile: bodyURL)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw httpError(code, d) }
    }

    /// Replaces the content of an existing file.
    static func replaceContent(_ f: DFile, with local: URL) async throws {
        var r = URLRequest(url: url("https://www.googleapis.com/upload/drive/v3/files/" + f.fid, ["uploadType": "media", "fields": "id"]))
        r.httpMethod = "PATCH"
        r.setValue("Bearer " + (try await DriveAuth.shared.token(f.email)), forHTTPHeaderField: "Authorization")
        r.setValue(f.mime.isEmpty ? "application/octet-stream" : f.mime, forHTTPHeaderField: "Content-Type")
        let (d, resp) = try await URLSession.shared.upload(for: r, fromFile: local)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw httpError(code, d) }
    }
}
