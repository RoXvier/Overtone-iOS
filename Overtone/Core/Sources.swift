import Foundation
import Observation
import CryptoKit
import Security

struct LinkedFolder: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var bookmark: Data }
struct Server: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable { case webdav, subsonic, gdrive, dropbox, onedrive, baidu, mega, jellyfin, smb, sftp
        var isCloud: Bool { [.gdrive, .dropbox, .onedrive, .baidu, .mega].contains(self) }
        var isLibrary: Bool { self == .subsonic || self == .jellyfin }   // knows albums and songs, not just files
        var label: String { switch self { case .webdav: return "WebDAV"; case .subsonic: return "Subsonic"; case .gdrive: return "Google Drive"; case .dropbox: return "Dropbox"; case .onedrive: return "OneDrive"; case .baidu: return L("baidu"); case .mega: return "MEGA"; case .jellyfin: return "Jellyfin"; case .smb: return "SMB"; case .sftp: return "SFTP" } }
    }
    var id = UUID(); var kind: Kind; var name: String; var address: String; var user: String
    var clientID: String? = nil          // the app registration a cloud drive wants to see
    var pin: String? = nil               // the host key an SSH server showed the first time
}
struct RadioStation: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var url: String }

/// Something the decoder can open right now.
enum Playable: Sendable { case path(String), feed(Feed), cloud(Server, String), missing(String) }

struct RemoteEntry: Identifiable, Hashable {
    enum Kind: Hashable { case folder, album, artist, track, beside }   // beside: lyrics, cue sheets and covers that belong to the music
    static let beside: Set<String> = ["cue", "lrc", "ttml", "jpg", "jpeg", "png", "m3u", "m3u8"]
    var id: String; var name: String; var kind: Kind; var detail = ""; var size: Int64 = 0; var track: Track? = nil; var cover: String? = nil; var first = false
}

@MainActor @Observable final class Sources {
    static let shared = Sources()
    var folders: [LinkedFolder] = [] { didSet { save() } }
    var servers: [Server] = [] { didSet { save() } }
    var stations: [RadioStation] = [] { didSet { save() } }
    private(set) var open: [UUID: URL] = [:]
    private(set) var unreachable: Set<UUID> = []
    @ObservationIgnored private var ready = false

    private struct Stored: Codable { var folders: [LinkedFolder] = []; var servers: [Server] = []; var stations: [RadioStation]? = nil }
    private static var file: URL { Paths.support.appendingPathComponent("sources.json") }

    init() {
        if let d = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Stored.self, from: d) { folders = s.folders; servers = s.servers; stations = s.stations ?? [] }
        ready = true; for f in folders { attach(f) }
    }
    private func save() { guard ready else { return }; if let d = try? JSONEncoder().encode(Stored(folders: folders, servers: servers, stations: stations)) { try? d.write(to: Self.file, options: .atomic) } }

    private func attach(_ f: LinkedFolder) {
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: f.bookmark, bookmarkDataIsStale: &stale) else { unreachable.insert(f.id); return }
        _ = u.startAccessingSecurityScopedResource(); open[f.id] = u; unreachable.remove(f.id)
        if stale, let b = try? u.bookmarkData(), let i = folders.firstIndex(where: { $0.id == f.id }) { folders[i].bookmark = b }
    }
    /// Returns false when the folder is already linked or cannot be remembered.
    func link(_ url: URL) -> LinkedFolder? {
        let ok = url.startAccessingSecurityScopedResource(); defer { if ok { url.stopAccessingSecurityScopedResource() } }
        if let e = open.first(where: { $0.value.standardizedFileURL == url.standardizedFileURL }) { return folders.first { $0.id == e.key } }
        guard let b = try? url.bookmarkData() else { return nil }
        let f = LinkedFolder(name: url.lastPathComponent, bookmark: b); folders.append(f); attach(f); return f
    }
    func unlink(_ f: LinkedFolder) { open[f.id]?.stopAccessingSecurityScopedResource(); open[f.id] = nil; folders.removeAll { $0.id == f.id } }

    func fileURL(_ l: Location) -> URL? {
        switch l {
        case .local(let p): return Paths.documents.appendingPathComponent(p)
        case .folder(let id, let p): return open[id]?.appendingPathComponent(p)
        default: return nil
        }
    }
    func playable(_ l: Location) -> Playable {
        switch l {
        case .local, .folder:
            guard let u = fileURL(l) else { return .missing(L("err_folder")) }
            return .path(u.path)
        case .remote(let id, let p):
            guard let s = servers.first(where: { $0.id == id }) else { return .missing(L("err_server_gone")) }
            if s.kind != .webdav && s.kind != .subsonic { return .cloud(s, p) }
            guard let r = Remote(s).request(for: p) else { return .missing(L("err_server_gone")) }; return .feed(Feed(request: r))
        case .url(let u):
            guard let x = URL(string: u) else { return .missing(L("err_address")) }
            var r = URLRequest(url: x); r.setValue("Overtone/1.0", forHTTPHeaderField: "User-Agent"); return .feed(Feed(request: r))
        }
    }
    func rootName(_ l: Location) -> String {
        switch l {
        case .local: return L("on_device")
        case .folder(let id, _): return folders.first { $0.id == id }?.name ?? "?"
        case .remote(let id, _): return servers.first { $0.id == id }?.name ?? "?"
        case .url: return L("web")
        }
    }
}

enum Keychain {
    /// Stands in for this run only when the system refuses the keychain (a badly signed copy, or the simulator).
    nonisolated(unsafe) private static var spare: [String: String] = [:]; private static let gate = NSLock()
    static func set(_ v: String, for k: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "overtone.server", kSecAttrAccount as String: k]
        SecItemDelete(q as CFDictionary)
        var a = q; a[kSecValueData as String] = Data(v.utf8); a[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let ok = SecItemAdd(a as CFDictionary, nil) == errSecSuccess; gate.lock(); spare[k] = ok ? nil : v; gate.unlock()
    }
    static func get(_ k: String) -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "overtone.server", kSecAttrAccount as String: k, kSecReturnData as String: true]
        var r: CFTypeRef?; return SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess ? String(decoding: r as? Data ?? Data(), as: UTF8.self) : { gate.lock(); defer { gate.unlock() }; return spare[k] ?? "" }()
    }
    static func remove(_ k: String) { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "overtone.server", kSecAttrAccount as String: k] as CFDictionary); gate.lock(); spare[k] = nil; gate.unlock() }
}

/// WebDAV and Subsonic (Navidrome, Airsonic, …) browsing.
struct Remote: Sendable {
    let server: Server; let password: String
    init(_ s: Server) { server = s; password = Keychain.get(s.id.uuidString) }
    init(_ s: Server, password: String) { server = s; self.password = password }
    struct Failure: LocalizedError { let text: String; var errorDescription: String? { text } }

    var base: URL? {
        var a = server.address.trimmingCharacters(in: .whitespacesAndNewlines); if !a.contains("://") { a = "http://" + a }
        while a.hasSuffix("/") { a.removeLast() }
        return URL(string: a) ?? a.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:))
    }

    func request(for path: String) -> URLRequest? {
        switch server.kind {
        case .webdav: return dav(path)
        case .subsonic: return api("stream", ["id": (path as NSString).deletingPathExtension, "format": "raw"]).map { URLRequest(url: $0) }
        default: return nil
        }
    }
    func coverURL(_ id: String, size: Int = 1000) -> URL? { server.kind == .subsonic ? api("getCoverArt", ["id": id, "size": String(size)]) : server.kind == .jellyfin ? base.flatMap { URL(string: $0.absoluteString + "/Items/\(id)/Images/Primary?maxWidth=\(size)&quality=92") } : nil }

    private func dav(_ path: String) -> URLRequest? {
        guard let b = base else { return nil }
        var u = b; for c in path.split(separator: "/") { u.appendPathComponent(String(c)) }
        var r = URLRequest(url: u)
        if !server.user.isEmpty { r.setValue("Basic " + Data("\(server.user):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization") }
        return r
    }
    private func api(_ m: String, _ q: [String: String]) -> URL? {
        guard let b = base, var c = URLComponents(url: b.appendingPathComponent("rest/\(m).view"), resolvingAgainstBaseURL: false) else { return nil }
        let salt = "ot" + String(UInt32.random(in: 0...UInt32.max), radix: 36), t = Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
        var all = q; all["u"] = server.user; all["t"] = t; all["s"] = salt; all["v"] = "1.16.1"; all["c"] = "Overtone"; all["f"] = "json"
        c.queryItems = all.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    func feed(_ path: String) async throws -> Feed {
        switch server.kind { case .smb, .sftp: return Feed(request: URLRequest(url: URL(string: "net:/")!), net: NetFile(server: server, path: path)); case .jellyfin: return try await jellyFeed(path); case _ where server.kind.isCloud: return try await Cloud(server).feed(path); default: break }
        guard let r = request(for: path) else { throw Failure(text: L("err_address")) }; return Feed(request: r)
    }
    /// The server no longer took the key: get a new one, where there is such a thing.
    var canRenew: Bool { server.clientID != nil || server.kind == .jellyfin }
    func renew() async throws { if server.kind == .jellyfin { _ = try await jellyKey(renew: true) } else { _ = try await CloudKeys.shared.access(server, renew: true) } }
    func check() async throws { if server.kind == .jellyfin { _ = try await jellyKey(renew: true) } else if server.kind.isCloud || server.kind == .smb || server.kind == .sftp { _ = try await list("", fresh: true) } else if server.kind == .webdav { _ = try await list("") } else { _ = try await call("ping", [:]) } }

    func list(_ path: String, fresh: Bool = false) async throws -> [RemoteEntry] {
        switch server.kind { case .webdav: return try await davList(path); case .subsonic: return try await subList(path); case .jellyfin: return try await jellyList(path); case .smb, .sftp: return try await Net.list(server, path); default: return try await Cloud(server).list(path, fresh: fresh) }
    }

    private func fetch(_ r: URLRequest, inside: Bool = false) async throws -> Data {
        var r = r; r.timeoutInterval = 20
        let (d, resp) = try await Cloud.send(r), c = resp.statusCode
        guard (200..<300).contains(c) else { throw Failure(text: c == 401 || c == 403 ? L("err_login") : c == 404 && inside ? L("err_missing") : L("err_http", c)) }
        return d
    }

    private func davList(_ path: String) async throws -> [RemoteEntry] {
        guard var r = dav(path), let b = base else { throw Failure(text: L("err_address")) }
        r.httpMethod = "PROPFIND"; r.setValue("1", forHTTPHeaderField: "Depth"); r.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("<?xml version=\"1.0\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/><d:getcontentlength/><d:displayname/></d:prop></d:propfind>".utf8)
        let x = XMLPick(try await fetch(r, inside: !path.isEmpty)); var out: [RemoteEntry] = [], href = "", dir = false, size: Int64 = 0
        let root = b.path.hasSuffix("/") ? String(b.path.dropLast()) : b.path, me = path.split(separator: "/").joined(separator: "/")
        func flush() {
            guard !href.isEmpty else { return }
            var p = (URL(string: href)?.path ?? href.removingPercentEncoding ?? href); if p.hasPrefix(root) { p = String(p.dropFirst(root.count)) }
            let rel = p.split(separator: "/").joined(separator: "/")
            if rel != me, !rel.isEmpty { out.append(RemoteEntry(id: rel, name: (rel as NSString).lastPathComponent, kind: dir ? .folder : .track, size: size)) }
            href = ""; dir = false; size = 0
        }
        for n in x.nodes { switch n.name { case "response": flush(); case "href": if href.isEmpty { href = n.text.trimmingCharacters(in: .whitespacesAndNewlines) }; case "collection": dir = true; case "getcontentlength": size = Int64(n.text.trimmingCharacters(in: .whitespaces)) ?? 0; default: break } }
        flush()
        let exts = Library.audioExtensions
        return out.filter { e in let x = (e.name as NSString).pathExtension.lowercased(); return e.kind == .folder || exts.contains(x) || RemoteEntry.beside.contains(x) }
            .map { e in var e = e; if e.kind == .track, !exts.contains((e.name as NSString).pathExtension.lowercased()) { e.kind = .beside }; if e.kind == .track { var t = Track(location: .remote(server.id, e.id)); t.size = e.size; e.track = t }; return e }
            .sorted { a, b in (a.kind == .folder) != (b.kind == .folder) ? a.kind == .folder : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }

    private func call(_ m: String, _ q: [String: String]) async throws -> [String: Any] {
        guard let u = api(m, q) else { throw Failure(text: L("err_address")) }
        guard let j = try JSONSerialization.jsonObject(with: try await fetch(URLRequest(url: u))) as? [String: Any], let r = j["subsonic-response"] as? [String: Any] else { throw Failure(text: L("err_not_subsonic")) }
        if r["status"] as? String != "ok" { throw Failure(text: (r["error"] as? [String: Any])?["message"] as? String ?? L("err_login")) }
        return r
    }
    /// Paths: "" → menu, "artists", "new", "ar/<id>", "al/<id>"
    private func subList(_ path: String) async throws -> [RemoteEntry] {
        func s(_ v: Any?) -> String { (v as? String) ?? (v as? NSNumber)?.stringValue ?? "" }
        func n(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? Int(v as? String ?? "") ?? 0 }
        func albums(_ a: Any?) -> [RemoteEntry] { (a as? [[String: Any]] ?? []).map { RemoteEntry(id: "al/" + s($0["id"]), name: s($0["name"] ?? $0["title"]), kind: .album, detail: [s($0["artist"]), s($0["year"])].filter { !$0.isEmpty }.joined(separator: " · "), cover: s($0["coverArt"])) } }
        if path.isEmpty { return [RemoteEntry(id: "new", name: L("recently_added"), kind: .folder), RemoteEntry(id: "artists", name: L("artists"), kind: .folder), RemoteEntry(id: "az", name: L("albums"), kind: .folder)] }
        if path == "new" || path == "az" {
            var out: [RemoteEntry] = [], off = 0
            repeat { let page = albums((try await call("getAlbumList2", ["type": path == "new" ? "newest" : "alphabeticalByName", "size": path == "new" ? "100" : "500", "offset": String(off)])["albumList2"] as? [String: Any] ?? [:])["album"]); out += page; off += page.count; if page.count < 500 || path == "new" { break } } while off < 20000
            return out
        }
        if path == "artists" { return (((try await call("getArtists", [:])["artists"] as? [String: Any])?["index"] as? [[String: Any]]) ?? []).flatMap { ($0["artist"] as? [[String: Any]]) ?? [] }.map { RemoteEntry(id: "ar/" + s($0["id"]), name: s($0["name"]), kind: .artist, detail: L("n_albums", n($0["albumCount"]))) } }
        if path.hasPrefix("ar/") { return albums((try await call("getArtist", ["id": String(path.dropFirst(3))])["artist"] as? [String: Any])?["album"]) }
        if path.hasPrefix("al/") {
            let al = try await call("getAlbum", ["id": String(path.dropFirst(3))])["album"] as? [String: Any] ?? [:]
            return (al["song"] as? [[String: Any]] ?? []).map { x in
                let suffix = s(x["suffix"]).lowercased(); var t = Track(location: .remote(server.id, s(x["id"]) + "." + suffix))
                t.title = s(x["title"]); t.artist = s(x["artist"]); t.album = s(x["album"]); t.albumArtist = s(al["artist"]); t.genre = s(x["genre"]); t.date = s(x["year"]); t.trackNo = n(x["track"]); t.discNo = n(x["discNumber"])
                t.duration = Double(n(x["duration"])); t.bitRate = Int64(n(x["bitRate"])) * 1000; t.size = Int64(n(x["size"])); t.codec = suffix == "m4a" ? "aac" : suffix; t.sampleRate = n(x["samplingRate"]); t.bits = n(x["bitDepth"]); t.lossless = ["flac", "alac", "wav", "ape", "wv", "aiff", "dsf", "tta"].contains(suffix); t.backend = "FFmpeg"; t.remoteCover = s(x["coverArt"])
                if let g = x["replayGain"] as? [String: Any] { t.trackGain = (g["trackGain"] as? NSNumber)?.doubleValue; t.albumGain = (g["albumGain"] as? NSNumber)?.doubleValue; t.trackPeak = (g["trackPeak"] as? NSNumber)?.doubleValue }
                return RemoteEntry(id: s(x["id"]), name: t.title, kind: .track, detail: t.artist, track: t)
            }
        }
        return []
    }
}
func digest(_ d: Data) -> [UInt8] { Array(SHA256.hash(data: d)) }
