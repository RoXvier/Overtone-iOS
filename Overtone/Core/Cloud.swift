import Foundation

/// What the streaming code needs to read one file.
struct Feed: Sendable { var request: URLRequest; var size: Int64 = -1; var rangeInPath = false; var key: [UInt8] = []; var nonce: [UInt8] = []; var net: NetFile? = nil }

/// Google Drive, Dropbox, OneDrive, Baidu Netdisk and MEGA behind one face: list a folder, get a file.
struct Cloud: Sendable {
    let server: Server
    init(_ s: Server) { server = s }
    typealias Failure = Remote.Failure

    static let session: URLSession = { let c = URLSessionConfiguration.default; c.timeoutIntervalForRequest = 30; c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.httpCookieStorage = nil; return URLSession(configuration: c) }()
    /// Lets the automated checks stand in for the real services.
    nonisolated(unsafe) static var reroute: (@Sendable (URLRequest) -> URLRequest)? = nil
    static func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do { let (d, h) = try await session.data(for: reroute?(r) ?? r); guard let h = h as? HTTPURLResponse else { throw Failure(text: L("err_network")) }; return (d, h) }
        catch let e as Failure { throw e } catch is CancellationError { throw CancellationError() } catch { if (error as? URLError)?.code == .cancelled { throw CancellationError() }; throw Failure(text: error.localizedDescription) }
    }

    /// JSON in, JSON out, with one fresh key when the old one has just run out.
    private func json(_ url: String, _ q: [(String, String)] = [], body: [String: Any]? = nil, agent: String? = nil, keyInAddress: Bool = false) async throws -> [String: Any] {
        var renewed = false
        for round in 0..<5 {
            let key = try await CloudKeys.shared.access(server)
            guard var c = URLComponents(string: url) else { throw Failure(text: L("err_address")) }
            let all = q + (keyInAddress ? [("access_token", key)] : []); if !all.isEmpty { c.percentEncodedQuery = Self.form(all) }
            var r = URLRequest(url: c.url!); r.timeoutInterval = 30; if !keyInAddress { r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }; if let a = agent { r.setValue(a, forHTTPHeaderField: "User-Agent") }
            if let b = body { r.httpMethod = "POST"; r.httpBody = try JSONSerialization.data(withJSONObject: b); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let (d, h) = try await Self.send(r); let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
            let baidu = (j["errno"] as? NSNumber)?.intValue ?? 0
            if h.statusCode == 401 || [-6, 110, 111].contains(baidu) { if renewed { throw Failure(text: L("err_signin_again")) }; renewed = true; _ = try await CloudKeys.shared.access(server, renew: true); continue }
            if h.statusCode == 429 || h.statusCode >= 500 || baidu == 31034, round < 4 { try await Task.sleep(for: .seconds(min(20, Double(h.value(forHTTPHeaderField: "Retry-After") ?? "") ?? Double(round + 1) * 1.5))); continue }
            if !(200..<300).contains(h.statusCode) { throw Failure(text: h.statusCode == 404 || h.statusCode == 409 ? L("err_missing") : h.statusCode == 403 ? L("err_no_access") : L("err_http", h.statusCode)) }
            if baidu != 0 { throw Failure(text: [-9, 31066].contains(baidu) ? L("err_missing") : L("err_http", baidu)) }
            return j
        }
        throw Failure(text: L("err_timeout"))
    }
    static func form(_ q: [(String, String)]) -> String {
        let ok = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return q.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }.joined(separator: "&")
    }

    // MARK: folders
    private func entry(_ id: String, _ name: String, folder: Bool, size: Int64 = 0) -> RemoteEntry? {
        let n = name.replacingOccurrences(of: "/", with: "∕"); if folder { return RemoteEntry(id: id, name: name, kind: .folder) }
        let x = (n as NSString).pathExtension.lowercased(), path = id + "/" + n
        if Library.audioExtensions.contains(x) { var t = Track(location: .remote(server.id, path)); t.size = size; return RemoteEntry(id: path, name: name, kind: .track, size: size, track: t) }
        return RemoteEntry.beside.contains(x) ? RemoteEntry(id: path, name: name, kind: .beside, size: size) : nil
    }
    private func number(_ v: Any?) -> Int64 { (v as? NSNumber)?.int64Value ?? Int64(v as? String ?? "") ?? 0 }

    func list(_ path: String, fresh: Bool = false) async throws -> [RemoteEntry] {
        var out: [RemoteEntry?] = []
        switch server.kind {
        case .gdrive:
            let ask = path == "shared" ? "sharedWithMe=true and trashed=false" : "'\((path.isEmpty ? "root" : path).replacingOccurrences(of: "'", with: ""))' in parents and trashed=false"; var next: String? = nil
            repeat {
                let j = try await json("https://www.googleapis.com/drive/v3/files", [("q", ask), ("fields", "nextPageToken,files(id,name,mimeType,size,shortcutDetails)"), ("pageSize", "1000"), ("supportsAllDrives", "true"), ("includeItemsFromAllDrives", "true")] + (next.map { [("pageToken", $0)] } ?? []))
                for f in j["files"] as? [[String: Any]] ?? [] {
                    let s = f["shortcutDetails"] as? [String: Any], m = s?["targetMimeType"] as? String ?? f["mimeType"] as? String ?? ""
                    if let id = s?["targetId"] as? String ?? f["id"] as? String, let n = f["name"] as? String { out.append(entry(id, n, folder: m == "application/vnd.google-apps.folder", size: number(f["size"]))) }
                }
                next = j["nextPageToken"] as? String
            } while next != nil && out.count < 50000
        case .dropbox:
            var j = try await json("https://api.dropboxapi.com/2/files/list_folder", body: ["path": path, "limit": 2000])
            while true {
                for f in j["entries"] as? [[String: Any]] ?? [] {
                    guard let n = f["name"] as? String, let id = f["id"] as? String else { continue }; let dir = f[".tag"] as? String == "folder"
                    if f[".tag"] as? String != "deleted" { out.append(entry(dir ? f["path_lower"] as? String ?? id : id, n, folder: dir, size: number(f["size"]))) }
                }
                guard j["has_more"] as? Bool == true, let c = j["cursor"] as? String else { break }; j = try await json("https://api.dropboxapi.com/2/files/list_folder/continue", body: ["cursor": c])
            }
        case .onedrive:
            // "drive~item"; shared folders live in somebody else's drive
            let at = path.split(separator: "~").map(String.init), base = path.isEmpty ? "me/drive/root" : at.count == 2 ? "drives/\(at[0])/items/\(at[1])" : "me/drive/items/\(path)"
            var next: String? = "https://graph.microsoft.com/v1.0/\(base)/children?$select=id,name,size,folder,file,remoteItem,parentReference&$top=999"
            while let u = next {
                let c = URLComponents(string: u), q = (c?.queryItems ?? []).map { ($0.name, $0.value ?? "") }; let j = try await json(u.components(separatedBy: "?")[0], q)
                for f in j["value"] as? [[String: Any]] ?? [] {
                    let r = f["remoteItem"] as? [String: Any], x = r ?? f; guard let id = x["id"] as? String, let n = f["name"] as? String else { continue }
                    let d = (x["parentReference"] as? [String: Any])?["driveId"] as? String; out.append(entry((d.map { $0 + "~" } ?? "") + id, n, folder: x["folder"] != nil, size: number(x["size"])))
                }
                next = j["@odata.nextLink"] as? String
            }
        case .baidu:
            var at = 0
            while true {
                let j = try await json("https://pan.baidu.com/rest/2.0/xpan/file", [("method", "list"), ("dir", path.isEmpty ? "/" : path), ("order", "name"), ("start", String(at)), ("limit", "1000"), ("web", "0")], agent: "pan.baidu.com", keyInAddress: true), l = j["list"] as? [[String: Any]] ?? []
                for f in l { if let n = f["server_filename"] as? String { let dir = number(f["isdir"]) == 1; out.append(entry(dir ? f["path"] as? String ?? "" : String(number(f["fs_id"])), n, folder: dir, size: number(f["size"]))) } }
                at += l.count; if l.count < 1000 || at > 50000 { break }
            }
        case .mega:
            let r = try await Mega.shared(server).list(path, fresh: fresh); out = r.nodes.map { entry($0.id, $0.name, folder: $0.type == 1, size: $0.size) }
            if r.shared { out.append(RemoteEntry(id: "shared", name: L("shared_with_me"), kind: .folder, first: true)) }
        default: break
        }
        if server.kind == .gdrive, path.isEmpty { out.append(RemoteEntry(id: "shared", name: L("shared_with_me"), kind: .folder, first: true)) }
        return out.compactMap { $0 }.sorted { a, b in a.first != b.first ? a.first : (a.kind == .folder) != (b.kind == .folder) ? a.kind == .folder : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }

    // MARK: files
    func feed(_ path: String) async throws -> Feed {
        let id = path.components(separatedBy: "/")[0]
        func signed(_ u: String) async throws -> URLRequest { guard let x = URL(string: u) else { throw Failure(text: L("err_address")) }; var r = URLRequest(url: x); r.setValue("Bearer " + (try await CloudKeys.shared.access(server)), forHTTPHeaderField: "Authorization"); return r }
        switch server.kind {
        case .gdrive: return Feed(request: try await signed("https://www.googleapis.com/drive/v3/files/\(id)?alt=media&supportsAllDrives=true"))
        case .dropbox: var r = try await signed("https://content.dropboxapi.com/2/files/download"); r.setValue("{\"path\":\"\(id)\"}", forHTTPHeaderField: "Dropbox-API-Arg"); return Feed(request: r)
        case .onedrive: let at = id.split(separator: "~").map(String.init); return Feed(request: try await signed("https://graph.microsoft.com/v1.0/" + (at.count == 2 ? "drives/\(at[0])/items/\(at[1])" : "me/drive/items/\(id)") + "/content"))
        case .baidu:
            let j = try await json("https://pan.baidu.com/rest/2.0/xpan/multimedia", [("method", "filemetas"), ("fsids", "[\(id)]"), ("dlink", "1")], agent: "pan.baidu.com", keyInAddress: true)
            guard let l = (j["list"] as? [[String: Any]])?.first?["dlink"] as? String, let u = URL(string: l + "&access_token=" + (try await CloudKeys.shared.access(server))) else { throw Failure(text: L("err_missing")) }
            var r = URLRequest(url: u); r.setValue("pan.baidu.com", forHTTPHeaderField: "User-Agent"); return Feed(request: r)
        case .mega: return try await Mega.shared(server).feed(id)
        default: throw Failure(text: L("err_server_gone"))
        }
    }
    func check() async throws { _ = try await list("", fresh: true) }
}

/// Sign-in keys: kept in the keychain, renewed once however many downloads ask at the same time.
actor CloudKeys {
    static let shared = CloudKeys()
    struct Pair: Codable, Sendable { var access = "", refresh = "", until = Date.distantPast, secret = "" }
    private var known: [UUID: Pair] = [:], working: [UUID: Task<Pair, Error>] = [:]

    static func read(_ s: Server) -> Pair { (try? JSONDecoder().decode(Pair.self, from: Data(Keychain.get(s.id.uuidString).utf8))) ?? Pair() }
    func keep(_ p: Pair, for s: Server) { known[s.id] = p; if let d = try? JSONEncoder().encode(p) { Keychain.set(String(decoding: d, as: UTF8.self), for: s.id.uuidString) } }
    func forget(_ id: UUID) { known[id] = nil; working[id]?.cancel(); working[id] = nil }

    func access(_ s: Server, renew: Bool = false) async throws -> String {
        if let t = working[s.id] { return try await t.value.access }
        let p = known[s.id] ?? Self.read(s); known[s.id] = p
        if !renew, !p.access.isEmpty, p.until.timeIntervalSinceNow > 60 { return p.access }
        guard !p.refresh.isEmpty else { throw Remote.Failure(text: L("err_signin_again")) }
        let t = Task { () -> Pair in
            var q = [("grant_type", "refresh_token"), ("refresh_token", p.refresh), ("client_id", s.clientID ?? "")]; if !p.secret.isEmpty { q.append(("client_secret", p.secret)) }; if s.kind == .onedrive { q.append(("scope", SignIn.scope(s.kind))) }
            var n = try await Self.trade(s.kind, q); if n.refresh.isEmpty { n.refresh = p.refresh }; n.secret = p.secret; return n
        }
        working[s.id] = t; defer { working[s.id] = nil }
        let n = try await t.value; keep(n, for: s); return n.access
    }

    static func trade(_ k: Server.Kind, _ q: [(String, String)]) async throws -> Pair {
        let u: String; switch k { case .gdrive: u = "https://oauth2.googleapis.com/token"; case .dropbox: u = "https://api.dropboxapi.com/oauth2/token"; case .onedrive: u = "https://login.microsoftonline.com/common/oauth2/v2.0/token"; default: u = "https://openapi.baidu.com/oauth/2.0/token" }
        var r = URLRequest(url: URL(string: k == .baidu ? u + "?" + Cloud.form(q) : u)!); r.setValue("pan.baidu.com", forHTTPHeaderField: "User-Agent")
        if k != .baidu { r.httpMethod = "POST"; r.httpBody = Data(Cloud.form(q).utf8); r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type"); r.setValue(nil, forHTTPHeaderField: "User-Agent") }
        let (d, h) = try await Cloud.send(r), j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        if let a = j["access_token"] as? String { return Pair(access: a, refresh: j["refresh_token"] as? String ?? "", until: Date().addingTimeInterval((j["expires_in"] as? NSNumber)?.doubleValue ?? 3600)) }
        let e = j["error"] as? String ?? ""
        if ["authorization_pending", "slow_down"].contains(e) { throw SignIn.Waiting() }
        throw Remote.Failure(text: e == "invalid_grant" || e == "expired_token" ? L("err_signin_again") : e.isEmpty ? L("err_http", h.statusCode) : L("err_signin", e))
    }
}

/// The browser part of signing in: a one-time secret goes out as a fingerprint and comes back in person (PKCE).
struct SignIn {
    struct Waiting: Error {}
    let kind: Server.Kind, client: String, verifier: String, state: String
    init(_ k: Server.Kind, client c: String) { kind = k; client = c.trimmingCharacters(in: .whitespacesAndNewlines); verifier = Self.random(64); state = Self.random(24) }
    private static func random(_ n: Int) -> String { let a = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"); var g = SystemRandomNumberGenerator(); return String((0..<n).map { _ in a.randomElement(using: &g)! }) }
    static func scope(_ k: Server.Kind) -> String { switch k { case .gdrive: return "https://www.googleapis.com/auth/drive.readonly"; case .dropbox: return "files.metadata.read files.content.read"; case .onedrive: return "Files.Read.All offline_access"; default: return "basic,netdisk" } }

    var scheme: String {
        switch kind { case .gdrive: return client.components(separatedBy: ".").reversed().joined(separator: "."); case .dropbox: return "db-" + client; default: return "overtone-auth" }
    }
    var redirect: String { switch kind { case .gdrive: return scheme + ":/oauth2redirect"; case .dropbox: return scheme + "://2/token"; default: return scheme + "://signin" } }
    var page: URL? {
        var q = [("client_id", client), ("response_type", "code"), ("redirect_uri", redirect), ("scope", Self.scope(kind)), ("state", state), ("code_challenge", Self.fingerprint(verifier)), ("code_challenge_method", "S256")]; let base: String
        switch kind { case .gdrive: base = "https://accounts.google.com/o/oauth2/v2/auth"; case .dropbox: base = "https://www.dropbox.com/oauth2/authorize"; q.append(("token_access_type", "offline")); default: base = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"; q.append(("prompt", "select_account")) }
        return URL(string: base + "?" + Cloud.form(q))
    }
    static func fingerprint(_ v: String) -> String { Mega.text(Array(digest(Data(v.utf8)))) }

    func finish(_ back: URL) async throws -> CloudKeys.Pair {
        let q = Dictionary((URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        if let e = q["error"] { throw Remote.Failure(text: e == "access_denied" ? L("err_signin_cancelled") : L("err_signin", e)) }
        guard q["state"] == state, let code = q["code"] else { throw Remote.Failure(text: L("err_signin", "state")) }
        let p = try await CloudKeys.trade(kind, [("grant_type", "authorization_code"), ("code", code), ("client_id", client), ("redirect_uri", redirect), ("code_verifier", verifier)] + (kind == .onedrive ? [("scope", Self.scope(kind))] : []))
        guard !p.refresh.isEmpty else { throw Remote.Failure(text: L("err_signin", "refresh_token")) }; return p
    }

    /// Baidu shows a short code to enter on its own page.
    struct Code: Sendable { var user: String, page: URL, device: String, pause: Double, until: Date }
    static func code(client: String) async throws -> Code {
        var r = URLRequest(url: URL(string: "https://openapi.baidu.com/oauth/2.0/device/code?" + Cloud.form([("response_type", "device_code"), ("client_id", client), ("scope", scope(.baidu))]))!); r.setValue("pan.baidu.com", forHTTPHeaderField: "User-Agent")
        let (d, h) = try await Cloud.send(r), j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard let u = j["user_code"] as? String, let v = j["device_code"] as? String, let p = (j["verification_url"] as? String).flatMap(URL.init(string:)) else { throw Remote.Failure(text: (j["error"] as? String).map { L("err_signin", $0) } ?? L("err_http", h.statusCode)) }
        return Code(user: u, page: p, device: v, pause: max(5, (j["interval"] as? NSNumber)?.doubleValue ?? 5), until: Date().addingTimeInterval((j["expires_in"] as? NSNumber)?.doubleValue ?? 300))
    }
    static func wait(_ c: Code, client: String, secret: String) async throws -> CloudKeys.Pair {
        while Date() < c.until {
            try await Task.sleep(for: .seconds(c.pause))
            do { var p = try await CloudKeys.trade(.baidu, [("grant_type", "device_token"), ("code", c.device), ("client_id", client), ("client_secret", secret)]); p.secret = secret; return p } catch is Waiting { continue }
        }
        throw Remote.Failure(text: L("err_timeout"))
    }
}
