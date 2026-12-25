import Foundation

/// Runs the cloud drive code against Tools/mockdrives.py. Only used by the automated checks.
@MainActor enum DriveTest {
    static func run(port: Int, password: String, share: String, check: @escaping (Bool, String) -> Void) async {
        Cloud.reroute = { r in
            guard let u = r.url, let h = u.host, !["127.0.0.1", "localhost"].contains(h) else { return r }; var r = r
            r.url = URL(string: "http://127.0.0.1:\(port)/\(h)" + u.absoluteString.dropFirst((u.scheme?.count ?? 0) + 3 + h.count)); return r
        }
        defer { Cloud.reroute = nil }
        func ask(_ p: String) async -> [String: Any] { guard let (d, _) = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/mock/\(p)")!) else { return [:] }; return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }
        func server(_ k: Server.Kind, _ c: String = "client.id", user: String = "", address: String = "") -> Server { Server(kind: k, name: k.rawValue, address: address, user: user, clientID: c) }
        let local = Paths.documents.appendingPathComponent("雾港三重奏/板面图形"), names = (try? FileManager.default.contentsOfDirectory(atPath: local.path))?.filter { $0.hasSuffix(".flac") }.sorted() ?? []

        // the browser round trip, minus the browser
        for k in [Server.Kind.gdrive, .dropbox, .onedrive] {
            let q = SignIn(k, client: k == .gdrive ? "123-abc.apps.googleusercontent.com" : "appkey"), c = URLComponents(url: q.page!, resolvingAgainstBaseURL: false)!, i = Dictionary(c.queryItems!.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            check(i["code_challenge_method"] == "S256" && i["redirect_uri"] == q.redirect && q.redirect.hasPrefix(q.scheme + ":"), "\(k) sign-in page: \(q.redirect)")
            do {
                let p = try await q.finish(URL(string: q.redirect + "?state=\(i["state"]!)&code=CODE-\(i["code_challenge"]!)")!); check(!p.access.isEmpty && !p.refresh.isEmpty, "\(k) code traded for keys")
                do { _ = try await q.finish(URL(string: q.redirect + "?state=forged&code=x")!); check(false, "\(k) forged answer refused") } catch { check(true, "\(k) forged answer refused") }
                let s = server(k); await CloudKeys.shared.keep(p, for: s); await drive(s, local, names, check)
            } catch { check(false, "\(k): \(error.localizedDescription)") }
        }
        do {
            let c = try await SignIn.code(client: "k"); check(c.user == "abcd1234", "baidu code \(c.user)"); let p = try await SignIn.wait(c, client: "k", secret: "baidu-secret"), s = server(.baidu); await CloudKeys.shared.keep(p, for: s); await drive(s, local, names, check)
        } catch { check(false, "baidu: \(error.localizedDescription)") }
        // MEGA: account, two-step code, shared folder, session ending, public link
        do {
            let s = server(.mega, user: "Me@Example.com"); do { try await Mega.shared(s).signIn(password: "wrong", code: nil); check(false, "mega refuses a wrong password") } catch { check(error.localizedDescription == L("err_login"), "mega refuses a wrong password: \(error.localizedDescription)") }
            _ = await ask("mfa?on=1"); do { try await Mega.shared(s).signIn(password: password, code: nil); check(false, "mega asks for the code") } catch { check((error as? Mega.Failure)?.needsCode == true, "mega asks for the code: \(error.localizedDescription)") }
            do { try await Mega.shared(s).signIn(password: password, code: "000000"); check(false, "mega wrong code") } catch { check((error as? Mega.Failure)?.needsCode == true, "mega wrong code: \(error.localizedDescription)") }
            try await Mega.shared(s).signIn(password: password, code: "123456"); _ = await ask("mfa?on=0"); Keychain.set(password, for: s.id.uuidString); await drive(s, local, names, check)
            let top = try await Remote(s).list(""), shared = try await Remote(s).list("shared"); check(top.first?.id == "shared" && shared.contains { $0.name == "朋友的歌" }, "mega folder shared by a friend: \(shared.map(\.name))")
            let l = server(.mega, address: "https://mega.nz/folder/PUBLIC12#\(share)"); check(Mega.link(l.address) != nil, "mega link read"); await drive(l, local, names, check)
        } catch { check(false, "mega: \(error.localizedDescription)") }
        // WebDAV as two different servers speak it, and Subsonic
        for (n, a) in [("nextcloud", "http://dav.example.com/remote.php/dav/files/me/"), ("openlist", "openlist.example.com/dav")] {
            let s = Server(kind: .webdav, name: n, address: a, user: "me"); do { try await Remote(s, password: "no").check(); check(false, "\(n) refuses a wrong password") } catch { check(error.localizedDescription == L("err_login"), "\(n) refuses a wrong password") }
            Keychain.set("pä:ss", for: s.id.uuidString); await drive(s, local, names, check)
        }
        do {
            let s = Server(kind: .subsonic, name: "navidrome", address: "music.example.com", user: "me"); Keychain.set("sub sonic", for: s.id.uuidString); let r = Remote(s); try await r.check()
            let all = try await r.list("az"), one = try await r.list(all.first { $0.name == "板面图形" }?.id ?? ""), by = try await r.list(try await r.list("artists")[0].id); check(all.count > 5 && one.count == 7 && by.contains { $0.name == "板面图形" }, "subsonic albums \(all.count), songs \(one.count), by artist \(by.count)")
            if let t = one.dropFirst().first?.track, case .remote(_, let p) = t.location { let f = try await r.feed(p); check(t.title == "七分之一处" && t.trackNo == 2 && t.spec == "FLAC 16/44.1", "subsonic song \(t.title) \(t.spec)"); let n = await Task.detached { let b = ByteStream(f); defer { b.cancel() }; return b.open() ? b.length : -1 }.value; check(n == t.size, "subsonic stream \(n)") }
        } catch { check(false, "subsonic: \(error.localizedDescription)") }
        do {
            let s = Server(kind: .jellyfin, name: "jellyfin", address: "jelly.example.com/base/", user: "me"); do { try await Remote(s, password: "no").check(); check(false, "jellyfin refuses a wrong password") } catch { check(error.localizedDescription == L("err_login"), "jellyfin refuses a wrong password") }
            Keychain.set("jelly pw", for: s.id.uuidString); let r = Remote(s); try await r.check(); let all = try await r.list("az"), id = all.first { $0.name == "板面图形" }?.id ?? "", one = try await r.list(id), by = try await r.list(try await r.list("artists")[0].id), pl = try await r.list(try await r.list("playlists")[0].id)
            check(all.count > 5 && one.count == 7 && by.contains { $0.name == "板面图形" } && by.count < all.count && pl.first?.track?.trackNo == 7, "jellyfin albums \(all.count), songs \(one.count), by artist \(by.count), playlist \(pl.count)")
            for _ in 0..<12 { _ = try await r.list(id) }; check(true, "jellyfin signs in again when the key runs out")
            try await r.renew(); if let t = one.dropFirst().first?.track, case .remote(_, let p) = t.location { let f = try await r.feed(p); check(t.title == "七分之一处" && t.trackNo == 2 && t.spec == "FLAC 16/44.1" && t.trackGain == -3.5 && !(t.remoteCover ?? "").isEmpty, "jellyfin song \(t.title) \(t.spec)"); let n = await Task.detached { let b = ByteStream(f); defer { b.cancel() }; return b.open() ? b.length : -1 }.value; check(n == t.size, "jellyfin stream \(n)") }
            let d = Downloader.shared; d.take(one, from: s, folder: "板面图形"); for _ in 0..<400 where d.busy { try? await Task.sleep(for: .milliseconds(50)) }; check(d.failed == 0 && d.done == 7, "jellyfin album downloaded: \(d.done), \(d.failed) failed"); try? FileManager.default.removeItem(at: Paths.documents.appendingPathComponent(s.name))
        } catch { check(false, "jellyfin: \(error.localizedDescription)") }
        await shares(local, names, check) { _ = await ask("cut") }
        // many requests at once renew a key only once
        do {
            let s = server(.onedrive), q = SignIn(.onedrive, client: "appkey"), p = try await q.finish(URL(string: q.redirect + "?state=\(q.state)&code=CODE-\(SignIn.fingerprint(q.verifier))")!); await CloudKeys.shared.keep(.init(access: "", refresh: p.refresh), for: s)
            let a = (await ask("state"))["renewals"] as? Int ?? 0; let got = await withTaskGroup(of: String?.self) { g in for _ in 0..<12 { g.addTask { try? await CloudKeys.shared.access(s) } }; var r: Set<String> = []; for await x in g { r.insert(x ?? "failed") }; return r }
            let b = (await ask("state"))["renewals"] as? Int ?? 0; check(got.count == 1 && b == a + 1, "one renewal for twelve requests: \(b - a), \(got.count) keys")
        } catch { check(false, "renewal: \(error.localizedDescription)") }
        let st = await ask("state"); check(st["cross"] as? Int == 0, "keys never follow a redirect to another host: \(st["cross"] ?? "-")")
    }

    /// Real SMB and SSH servers, when the script that runs the checks has started some: "-smb host:port|user|password|base" and "-sftp host:port|user|password|base|key file"
    private static func shares(_ local: URL, _ names: [String], _ check: (Bool, String) -> Void, cut: () async -> Void) async {
        let a = ProcessInfo.processInfo.arguments; func arg(_ k: String) -> [String]? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1].components(separatedBy: "|") : nil } }
        for k in [Server.Kind.smb, .sftp] {
            guard let v = arg("-" + k.rawValue), v.count > 3 else { continue }
            var s = Server(kind: k, name: k.rawValue, address: "\(k.rawValue)://" + v[0] + (v[3].isEmpty ? "" : "/" + v[3]), user: v[1]); let key = v.count > 4 ? (try? String(contentsOfFile: v[4], encoding: .utf8)) ?? "" : ""
            do {
                let q = s, share = k == .smb ? Net.split(q, Net.address(q)?.base ?? "", "").share : ""
                do { _ = try await Net.away { try Net.open(q, share: share, password: "nope", key: "", pin: "") }; check(false, "\(k) refuses a wrong password") } catch { check(error.localizedDescription == L("err_login"), "\(k) refuses a wrong password: \(error.localizedDescription)") }
                let (_, print) = try await Net.away { try Net.open(q, share: share, password: v[2], key: key, pin: "") }
                Keychain.set(v[2], for: s.id.uuidString); Keychain.set(key, for: s.id.uuidString + ".key")
                if k == .sftp { s.pin = "AAAA"; do { _ = try await Remote(s).list(""); check(false, "sftp stops at another host key") } catch { check(error is Net.Changed, "sftp stops at another host key: \(error.localizedDescription)") }; s.pin = print; check(print.count == 43, "sftp host key \(print)") }
                await drive(s, local, names, check)
                // the connection breaks between two reads, and while one is waiting in the pool
                let top = try await Remote(s).list(""), t = try await Remote(s).list("雾港三重奏/板面图形").first { $0.kind == .track }!; await cut(); let again = try await Remote(s).list(""); check(again.count == top.count, "\(k) lists again after the connection was cut")
                let f = NetFile(server: s, path: t.id), want = try Data(contentsOf: local.appendingPathComponent(names[0])); let r = try await Net.away { try Net.Reader(f) }, x = await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: r.read(0, 5000)) } }; await cut()
                let y = await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: r.read(200_000, 5000)) } }; check(x == want.prefix(5000) && y == want[200_000..<205_000], "\(k) reads on after the connection was cut")
                if k == .smb { var h = s; h.address = "\\\\" + v[0]; Keychain.set(v[2], for: h.id.uuidString); let all = try await Remote(h).list(""); check(all.contains { $0.name == v[3] && $0.kind == .folder }, "smb lists the shares: \(all.map(\.name))") }
            } catch { check(false, "\(k): \(error.localizedDescription)") }
        }
        let gone = Server(kind: .sftp, name: "x", address: "127.0.0.1:9", user: "me"); do { _ = try await Remote(gone).list(""); check(false, "nobody there") } catch { check(error.localizedDescription.hasPrefix(L("err_unreachable", "").prefix(4)), "nobody there: \(error.localizedDescription)") }
    }

    private static func drive(_ s: Server, _ local: URL, _ names: [String], _ check: (Bool, String) -> Void) async {
        let k = s.kind == .mega && !s.address.isEmpty ? "mega link" : s.name
        do {
            let r = Remote(s); var top = try await r.list(""); check(top.contains { $0.name == "雾港三重奏" && $0.kind == .folder } && top.contains { $0.name == "gbk.mp3" && $0.track != nil }, "\(k) top level: \(top.count) entries")
            check(zip(top, top.dropFirst()).allSatisfy { a, b in !(a.kind != .folder && b.kind == .folder) }, "\(k) folders first"); top = top.filter { $0.name == "雾港三重奏" }
            let artist = try await r.list(top[0].id), album = try await r.list(artist.first { $0.name == "板面图形" }?.id ?? ""), songs = album.filter { $0.kind == .track }
            check(songs.map(\.name) == names && names.count == 7, "\(k) album in order: \(songs.count) songs"); check(album.contains { $0.kind == .beside && $0.name.hasSuffix(".lrc") }, "\(k) keeps the lyrics file in sight")
            guard let t = songs.dropFirst().first?.track, case .remote(_, let p) = t.location else { return }; check(t.location.ext == "flac" && t.displayTitle == "02 七分之一处", "\(k) song named \(t.displayTitle)")
            // streaming, at any position
            let want = try Data(contentsOf: local.appendingPathComponent(names[1])); if s.kind.isCloud, s.kind != .mega { _ = try await CloudKeys.shared.access(s, renew: true) }; let f = try await r.feed(p)
            let bad = await Task.detached { () -> String? in
                let b = ByteStream(f); defer { b.cancel() }; guard b.open() else { return "open: \(b.failure ?? "-")" }; guard b.length == Int64(want.count), !b.isLive else { return "length \(b.length)" }
                var buf = [UInt8](repeating: 0, count: 70000); let io = b.pointer.pointee
                for at in [0, want.count - 5000, 1, 524_287, 524_288, 300_001, 0] where at < want.count { let n = Int(io.read(io.ctx, Int64(at), &buf, Int32(buf.count))); guard n > 0, buf[0..<n].elementsEqual(want[at..<(at + n)]) else { return "bytes at \(at): \(n)" } }
                guard let raw = try? TagReader.probe(path: nil, io: b, ext: "flac") else { return "tags" }; var x = t; TagReader.apply(raw, to: &x); return x.title == "七分之一处" && x.album == "板面图形" && x.sampleRate == 44100 ? nil : "tags: \(x.title) \(x.album)"
            }.value; check(bad == nil, "\(k) streams exactly the same bytes and tags\(bad.map { ": " + $0 } ?? "")")
            // whole folder into the app
            let d = Downloader.shared; d.take(album, from: s, folder: "板面图形"); for _ in 0..<400 where d.busy { try? await Task.sleep(for: .milliseconds(50)) }
            let put = Paths.documents.appendingPathComponent("\(s.name)/板面图形"); check(names.allSatisfy { FileManager.default.contentsEqual(atPath: put.appendingPathComponent($0).path, andPath: local.appendingPathComponent($0).path) } && FileManager.default.fileExists(atPath: put.appendingPathComponent("02 七分之一处.lrc").path), "\(k) folder downloaded without a difference: \(d.done) files, \(d.failed) failed")
            try? FileManager.default.removeItem(at: Paths.documents.appendingPathComponent(s.name))
            do { _ = try await r.list(s.kind == .baidu ? "/nowhere" : s.kind == .dropbox ? "/nowhere" : "zzz"); check([.mega, .gdrive, .onedrive].contains(s.kind), "\(k) missing folder is reported") } catch { check(error.localizedDescription == L("err_missing"), "\(k) missing folder is reported: \(error.localizedDescription)") }
        } catch { check(false, "\(k): \(error.localizedDescription)") }
    }
}
