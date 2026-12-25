import Foundation

/// Jellyfin music libraries. A session key is fetched with the password when needed and renewed when the server forgets it.
actor Jelly {
    static let shared = Jelly()
    struct Key: Sendable { var token: String, user: String }
    private var known: [UUID: Key] = [:]
    static var device: String { let d = UserDefaults.standard; if let v = d.string(forKey: "deviceID") { return v }; let v = UUID().uuidString; d.set(v, forKey: "deviceID"); return v }
    static func header(_ token: String? = nil) -> String { "MediaBrowser Client=\"Overtone\", Device=\"iOS\", DeviceId=\"\(device)\", Version=\"1.1\"" + (token.map { ", Token=\"\($0)\"" } ?? "") }

    func key(_ s: Server, base: URL, password: String, renew: Bool = false) async throws -> Key {
        if !renew, let k = known[s.id] { return k }
        var r = URLRequest(url: base.appendingPathComponent("Users/AuthenticateByName")); r.httpMethod = "POST"; r.timeoutInterval = 20
        r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.setValue(Self.header(), forHTTPHeaderField: "Authorization"); r.httpBody = try JSONSerialization.data(withJSONObject: ["Username": s.user, "Pw": password])
        let (d, h) = try await Cloud.send(r); guard (200..<300).contains(h.statusCode) else { throw Remote.Failure(text: h.statusCode == 401 || h.statusCode == 403 ? L("err_login") : h.statusCode == 404 ? L("err_not_jellyfin") : L("err_http", h.statusCode)) }
        guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let t = j["AccessToken"] as? String, let u = (j["User"] as? [String: Any])?["Id"] as? String else { throw Remote.Failure(text: L("err_not_jellyfin")) }
        let k = Key(token: t, user: u); known[s.id] = k; return k
    }
    func forget(_ id: UUID) { known[id] = nil }
}

extension Remote {
    func jellyKey(renew: Bool = false) async throws -> Jelly.Key { guard let b = base else { throw Failure(text: L("err_address")) }; return try await Jelly.shared.key(server, base: b, password: password, renew: renew) }
    func jellyFeed(_ path: String) async throws -> Feed {
        guard let b = base, var c = URLComponents(url: b.appendingPathComponent("Audio/\((path as NSString).deletingPathExtension)/stream"), resolvingAgainstBaseURL: false) else { throw Failure(text: L("err_address")) }
        c.queryItems = [URLQueryItem(name: "static", value: "true")]; var r = URLRequest(url: c.url!); r.setValue(Jelly.header(try await jellyKey().token), forHTTPHeaderField: "Authorization"); return Feed(request: r)
    }
    private func ask(_ path: String, _ q: [(String, String)]) async throws -> [String: Any] {
        guard let b = base, var c = URLComponents(url: b.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { throw Failure(text: L("err_address")) }
        for round in 0..<2 {
            let k = try await jellyKey(renew: round > 0); c.percentEncodedQuery = Cloud.form(q + [("userId", k.user)]); var r = URLRequest(url: c.url!); r.timeoutInterval = 30; r.setValue(Jelly.header(k.token), forHTTPHeaderField: "Authorization")
            let (d, h) = try await Cloud.send(r); if h.statusCode == 401, round == 0 { continue }
            guard (200..<300).contains(h.statusCode) else { throw Failure(text: h.statusCode == 401 || h.statusCode == 403 ? L("err_no_access") : h.statusCode == 404 ? L("err_missing") : L("err_http", h.statusCode)) }
            guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { throw Failure(text: L("err_not_jellyfin")) }; return j
        }
        throw Failure(text: L("err_login"))
    }
    private func pages(_ path: String, _ q: [(String, String)], most: Int = 50000) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []; while out.count < most { let n = min(500, most - out.count), l = try await ask(path, q + [("startIndex", String(out.count)), ("limit", String(n))])["Items"] as? [[String: Any]] ?? []; out += l; if l.count < n { break } }; return out
    }
    /// Paths: "" → menu, "new", "az", "artists", "playlists", "ar/<id>", "al/<id>", "pl/<id>"
    func jellyList(_ path: String) async throws -> [RemoteEntry] {
        func s(_ v: Any?) -> String { (v as? String) ?? (v as? NSNumber)?.stringValue ?? "" }
        func n(_ v: Any?) -> Int64 { (v as? NSNumber)?.int64Value ?? 0 }
        func albums(_ l: [[String: Any]]) -> [RemoteEntry] { l.map { RemoteEntry(id: "al/" + s($0["Id"]), name: s($0["Name"]), kind: .album, detail: [s($0["AlbumArtist"]), s($0["ProductionYear"])].filter { !$0.isEmpty }.joined(separator: " · "), cover: s($0["Id"])) } }
        let album = [("includeItemTypes", "MusicAlbum"), ("recursive", "true")], fields = [("fields", "MediaSources,Genres")]; let id = path.split(separator: "/").last.map(String.init) ?? ""
        switch path {
        case "": return [("new", "recently_added"), ("artists", "artists"), ("az", "albums"), ("playlists", "playlists")].map { RemoteEntry(id: $0.0, name: L($0.1), kind: .folder) }
        case "new": return albums(try await pages("Items", album + [("sortBy", "DateCreated"), ("sortOrder", "Descending")], most: 100))
        case "az": return albums(try await pages("Items", album + [("sortBy", "SortName")]))
        case "artists": return try await pages("Artists/AlbumArtists", [("sortBy", "SortName")]).map { RemoteEntry(id: "ar/" + s($0["Id"]), name: s($0["Name"]), kind: .artist) }
        case "playlists": return try await pages("Items", [("includeItemTypes", "Playlist"), ("recursive", "true"), ("sortBy", "SortName")]).map { RemoteEntry(id: "pl/" + s($0["Id"]), name: s($0["Name"]), kind: .folder) }
        case _ where path.hasPrefix("ar/"): return albums(try await pages("Items", album + [("albumArtistIds", id), ("sortBy", "ProductionYear,SortName"), ("sortOrder", "Descending")]))
        default:
            let l = path.hasPrefix("pl/") ? try await pages("Playlists/\(id)/Items", fields) : try await pages("Items", fields + [("parentId", id), ("includeItemTypes", "Audio"), ("recursive", "true"), ("sortBy", "ParentIndexNumber,IndexNumber,SortName")])
            return l.filter { s($0["Type"]).isEmpty || s($0["Type"]) == "Audio" }.map { x in
                let m = (x["MediaSources"] as? [[String: Any]])?.first ?? [:], a = (m["MediaStreams"] as? [[String: Any]])?.first { s($0["Type"]) == "Audio" } ?? [:], box = s(m["Container"]).lowercased().components(separatedBy: ",")
                let ext = box.contains("m4a") || box.contains("mp4") ? "m4a" : box[0]; var t = Track(location: .remote(server.id, s(x["Id"]) + "." + ext))
                t.title = s(x["Name"]); t.artist = (x["Artists"] as? [String] ?? []).joined(separator: "; "); t.album = s(x["Album"]); t.albumArtist = s(x["AlbumArtist"]); t.genre = (x["Genres"] as? [String] ?? []).joined(separator: "; "); t.date = s(x["ProductionYear"]); t.trackNo = Int(n(x["IndexNumber"])); t.discNo = Int(n(x["ParentIndexNumber"]))
                t.duration = Double(n(x["RunTimeTicks"])) / 1e7; t.size = n(m["Size"]); t.bitRate = n(m["Bitrate"]); t.codec = s(a["Codec"]).isEmpty ? ext : s(a["Codec"]); t.sampleRate = Int(n(a["SampleRate"])); t.bits = Int(n(a["BitDepth"])); t.channels = Int(n(a["Channels"])); t.backend = "FFmpeg"
                t.lossless = ["flac", "alac", "ape", "wavpack", "tta", "truehd", "mlp"].contains(t.codec) || t.codec.hasPrefix("pcm_") || t.codec.hasPrefix("dsd_"); if t.codec.hasPrefix("dsd_") { t.dsdRate = t.sampleRate * 8 }
                t.trackGain = (x["NormalizationGain"] as? NSNumber)?.doubleValue; t.remoteCover = x["AlbumPrimaryImageTag"] != nil ? s(x["AlbumId"]) : (x["ImageTags"] as? [String: Any])?["Primary"] != nil ? s(x["Id"]) : ""
                return RemoteEntry(id: s(x["Id"]), name: t.title, kind: .track, detail: t.artist, size: t.size, track: t)
            }
        }
    }
}
