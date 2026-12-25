import Foundation

/// MEGA keeps names and files encrypted; this signs in (or opens a public folder link), reads the tree and hands out what is needed to stream a file.
actor Mega {
    struct Failure: LocalizedError { let text: String; var needsCode = false; var errorDescription: String? { text } }
    struct Node { var id: String, parent: String, name: String, type: Int, size: Int64, key: [UInt8], nonce: [UInt8] }

    private static var open: [UUID: Mega] = [:]
    private static let gate = NSLock()
    static func shared(_ s: Server) -> Mega { gate.lock(); defer { gate.unlock() }; if let m = open[s.id], m.address == s.address, m.user == s.user.lowercased() { return m }; let m = Mega(s); open[s.id] = m; return m }
    static func forget(_ id: UUID) { gate.lock(); open[id] = nil; gate.unlock(); Keychain.remove(id.uuidString + ".session") }

    private nonisolated let id: UUID, address: String, user: String
    private var sequence = Int.random(in: 1...999_999_999), master: [UInt8] = [], session = "", nodes: [String: Node] = [:], children: [String: [String]] = [:], root = "", loaded: Date? = nil
    private var folder: (id: String, key: [UInt8])? = nil
    private init(_ s: Server) { id = s.id; address = s.address; user = s.user.lowercased(); folder = Self.link(s.address)
        // the session outlives the app, so accounts with two-step verification are asked for a code only once
        let k = Keychain.get(s.id.uuidString + ".session").split(separator: "|").map(String.init); if folder == nil, k.count == 2, let m = Self.bytes(k[1]), m.count == 16 { session = k[0]; master = m }
    }

    /// https://mega.nz/folder/ID#KEY and the older https://mega.nz/#F!ID!KEY
    static func link(_ s: String) -> (id: String, key: [UInt8])? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines); var p: [String] = []
        if let r = t.range(of: "/folder/") { p = t[r.upperBound...].split(separator: "#", maxSplits: 1).map(String.init) } else if let r = t.range(of: "#F!") { p = t[r.upperBound...].split(separator: "!").map(String.init) }
        guard p.count >= 2, let k = bytes(String(p[1].prefix(22))), k.count == 16 else { return nil }
        return (String(p[0].prefix { $0 != "/" && $0 != "?" }), k)
    }

    // MARK: encodings and keys
    static func bytes(_ s: String) -> [UInt8]? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: ",", with: ""); while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t).map { [UInt8]($0) }
    }
    static func text(_ b: [UInt8]) -> String { Data(b).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    static func ecb(_ key: [UInt8], _ d: [UInt8], encrypt: Bool = false) -> [UInt8]? { guard key.count == 16, d.count % 16 == 0 else { return nil }; var b = d; let n = b.count; return ot_aes_ecb(key, encrypt, &b, n) ? b : nil }

    /// Names live in {"n":"…"} behind the word MEGA, encrypted with the file's own key.
    static func name(_ attributes: String, key: [UInt8]) -> String? {
        guard var b = bytes(attributes), !b.isEmpty, b.count % 16 == 0, key.count == 16 else { return nil }; let n = b.count
        guard ot_aes_cbc_decrypt(key, &b, n), b.starts(with: Array("MEGA{".utf8)) else { return nil }
        let j = Data(b.dropFirst(4).prefix { $0 != 0 }); return (try? JSONSerialization.jsonObject(with: j) as? [String: Any])?["n"] as? String
    }

    // MARK: talking to the service
    private func call(_ command: [String: Any], signIn: Bool = false) async throws -> Any {
        var wait = 0.4
        for attempt in 0..<7 {
            sequence += 1; var u = "https://g.api.mega.co.nz/cs?id=\(sequence)"; if let f = folder { u += "&n=\(f.id)" } else if !session.isEmpty && !signIn { u += "&sid=\(session)" }
            var r = URLRequest(url: URL(string: u)!); r.httpMethod = "POST"; r.httpBody = try JSONSerialization.data(withJSONObject: [command]); r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.timeoutInterval = 30
            var (d, h) = try await Cloud.send(r)
            if h.statusCode == 402, let c = h.value(forHTTPHeaderField: "X-Hashcash"), let answer = await Self.solve(c) { r.setValue(answer, forHTTPHeaderField: "X-Hashcash"); (d, h) = try await Cloud.send(r) }
            var j = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed); if let a = j as? [Any], let f = a.first { j = f }
            if let e = (j as? NSNumber)?.intValue, !(j is [String: Any]), e < 0 {
                if [-3, -4, -6, -18].contains(e), attempt < 6 { try await Task.sleep(for: .seconds(wait)); wait *= 2; continue }   // busy: ask again
                if e == -15, !signIn, folder == nil, attempt < 2 { session = ""; try await enter(code: nil); continue }              // session ended
                throw Self.problem(e)
            }
            guard (200..<300).contains(h.statusCode), let j else { if h.statusCode >= 500, attempt < 6 { try await Task.sleep(for: .seconds(wait)); wait *= 2; continue }; throw Failure(text: L("err_http", h.statusCode)) }
            return j
        }
        throw Failure(text: L("err_timeout"))
    }
    private static func problem(_ e: Int) -> Failure {
        switch e { case -9: return Failure(text: L("err_missing")); case -26: return Failure(text: L("err_code"), needsCode: true); case -5: return Failure(text: L("err_code_wrong"), needsCode: true); case -17, -24: return Failure(text: L("err_quota")); case -16, -13: return Failure(text: L("err_blocked")); default: return Failure(text: L("err_mega", e)) }
    }
    /// The service sometimes asks for a little arithmetic before a sign-in.
    static func solve(_ header: String) async -> String? {
        let p = header.split(separator: ":", omittingEmptySubsequences: false).map(String.init); guard p.count == 4, p[0] == "1", let e = UInt32(p[1]), e < 256, let t = bytes(p[3]), t.count == 48 else { return nil }
        let limit = UInt32(truncatingIfNeeded: UInt64(((e & 63) << 1) + 1) << UInt64((e >> 6) * 7 + 3))
        return await Task.detached(priority: .userInitiated) { var o = [UInt8](repeating: 0, count: 4); return ot_hashcash(t, limit, nil, &o) ? "1:\(p[3]):\(text(o))" : nil }.value
    }

    // MARK: signing in
    func signIn(password: String, code: String?) async throws { session = ""; try await enter(password: password, code: code) }
    private func enter(password: String? = nil, code: String?) async throws {
        let pass = password ?? Keychain.get(id.uuidString), me = user
        guard let pre = try await call(["a": "us0", "user": me], signIn: true) as? [String: Any] else { throw Failure(text: L("err_login")) }
        let version = (pre["v"] as? NSNumber)?.intValue ?? 1; var q: [String: Any] = ["a": "us", "user": me], key: [UInt8]
        if version == 2 {
            guard let salt = (pre["s"] as? String).flatMap(Self.bytes) else { throw Failure(text: L("err_login")) }
            let d = await Task.detached { () -> [UInt8] in var o = [UInt8](repeating: 0, count: 32); _ = ot_pbkdf2_sha512(pass, pass.utf8.count, salt, salt.count, 100_000, &o, 32); return o }.value
            key = Array(d[0..<16]); q["uh"] = Self.text(Array(d[16...])); q["sek"] = Self.text((0..<16).map { _ in UInt8.random(in: 0...255) })
        } else {
            let p = Array(pass.utf8); key = await Task.detached { () -> [UInt8] in var o = [UInt8](repeating: 0, count: 16); ot_mega_legacy_key(p, p.count, &o); return o }.value
            q["uh"] = Self.legacyHash(me, key)
        }
        if let c = code, !c.isEmpty { q["mfa"] = c }
        let r: [String: Any]
        do { guard let x = try await call(q, signIn: true) as? [String: Any] else { throw Failure(text: L("err_login")) }; r = x } catch let e as Failure where e.text == L("err_missing") { throw Failure(text: L("err_login")) }
        guard let k = (r["k"] as? String).flatMap(Self.bytes), let m = Self.ecb(key, k), m.count == 16, let sealed = (r["privk"] as? String).flatMap(Self.bytes), let priv = Self.ecb(m, Array(sealed.prefix(sealed.count / 16 * 16))), let c = (r["csid"] as? String).flatMap(Self.bytes), let s = Self.sessionID(priv, c) else { throw Failure(text: L("err_login")) }
        master = m; session = s; loaded = nil; Keychain.set(s + "|" + Self.text(m), for: id.uuidString + ".session")
    }
    static func legacyHash(_ s: String, _ key: [UInt8]) -> String {
        var h = [UInt8](repeating: 0, count: 16); for (i, b) in s.utf8.enumerated() { h[i % 16] ^= b }
        for _ in 0..<16384 { h = ecb(key, h, encrypt: true) ?? h }
        return text(Array(h[0..<4]) + Array(h[8..<12]))
    }
    /// The session arrives locked with the account's RSA key.
    static func sessionID(_ priv: [UInt8], _ sealed: [UInt8]) -> String? {
        func take(_ b: ArraySlice<UInt8>) -> (ArraySlice<UInt8>, ArraySlice<UInt8>)? { guard b.count >= 2 else { return nil }; let bits = Int(b[b.startIndex]) << 8 | Int(b[b.startIndex + 1]), n = (bits + 7) / 8; guard b.count >= 2 + n else { return nil }; return (b.dropFirst(2).prefix(n), b.dropFirst(2 + n)) }
        guard let (p, a) = take(priv[...]), let (q, b) = take(a), let (d, _) = take(b), let (m, _) = take(sealed[...]), !p.isEmpty, !q.isEmpty else { return nil }
        var n = [UInt8](repeating: 0, count: p.count + q.count); let nn = n.count; guard ot_bigmul(Array(p), p.count, Array(q), q.count, &n, nn) else { return nil }
        var o = [UInt8](repeating: 0, count: nn); guard ot_modexp(Array(m), m.count, Array(d), d.count, n, nn, &o) else { return nil }
        let r = Array(o.drop { $0 == 0 }); return r.count >= 43 ? text(Array(r.prefix(43))) : nil
    }

    // MARK: the tree
    private func load(fresh: Bool = false) async throws {
        if let l = loaded, !fresh, Date().timeIntervalSince(l) < 600 { return }
        if folder == nil && session.isEmpty { try await enter(code: nil) }
        guard let r = try await call(folder == nil ? ["a": "f", "c": 1] : ["a": "f", "c": 1, "r": 1, "ca": 1]) as? [String: Any], let f = r["f"] as? [[String: Any]] else { throw Failure(text: L("err_http", 0)) }
        var shares: [String: [UInt8]] = [:]
        for s in (r["ok"] as? [[String: Any]]) ?? [] { if let h = s["h"] as? String, let k = (s["k"] as? String).flatMap(Self.bytes), let d = Self.ecb(master, k) { shares[h] = d } }
        for n in f { if let h = n["h"] as? String, let k = (n["sk"] as? String).flatMap(Self.bytes), k.count == 16, let d = Self.ecb(master, k) { shares[h] = d } }
        nodes = [:]; children = [:]; root = ""
        for n in f {
            guard let h = n["h"] as? String, let t = (n["t"] as? NSNumber)?.intValue else { continue }; let p = n["p"] as? String ?? ""
            if t == 2 { root = h; nodes[h] = Node(id: h, parent: "", name: "", type: 2, size: 0, key: [], nonce: []); continue }
            guard t < 2, let ks = n["k"] as? String else { continue }
            var got: Node? = nil
            for part in ks.split(separator: "/") { // "owner:key", once per share it belongs to
                let c = part.split(separator: ":", maxSplits: 1).map(String.init); guard c.count == 2, let sealed = Self.bytes(c[1]), sealed.count == 16 || sealed.count == 32 else { continue }
                let owner = n["u"] as? String ?? "", with: [UInt8]? = folder?.key ?? (c[0] == owner && shares[c[0]] == nil ? master : shares[c[0]] ?? shares[h])
                guard let w = with, let k = Self.ecb(w, sealed) else { continue }
                let key = k.count == 32 ? (0..<16).map { k[$0] ^ k[$0 + 16] } : k
                if let name = Self.name(n["a"] as? String ?? "", key: key) { got = Node(id: h, parent: p, name: name, type: t, size: (n["s"] as? NSNumber)?.int64Value ?? 0, key: key, nonce: k.count == 32 ? Array(k[16..<24]) : []); break }
            }
            if let g = got { nodes[h] = g }
        }
        for n in nodes.values where n.type < 2 { children[nodes[n.parent] == nil ? "shared" : n.parent, default: []].append(n.id) }
        if folder != nil, let top = children["shared"]?.first(where: { nodes[$0]?.type == 1 }), children["shared"]?.count == 1 { root = top; children["shared"] = nil }   // the shared folder itself
        loaded = Date()
    }
    func list(_ path: String, fresh: Bool) async throws -> (nodes: [Node], shared: Bool) {
        try await load(fresh: fresh); let at = path.isEmpty ? root : path
        return ((children[at] ?? []).compactMap { nodes[$0] }, path.isEmpty && !(children["shared"] ?? []).isEmpty)
    }
    /// An address that serves the encrypted bytes, with the key that opens them.
    func feed(_ id: String) async throws -> Feed {
        if nodes[id] == nil { try await load() }; guard let n = nodes[id], n.type == 0 else { throw Failure(text: L("err_missing")) }
        guard let r = try await call(["a": "g", "g": 1, "ssl": 2, "n": id]) as? [String: Any] else { throw Failure(text: L("err_http", 0)) }
        if let e = (r["e"] as? NSNumber)?.intValue, e < 0 { throw Self.problem(e) }
        guard let g = r["g"] as? String, let u = URL(string: g.replacingOccurrences(of: "http://", with: "https://")) else { throw Failure(text: L("err_missing")) }
        return Feed(request: URLRequest(url: u), size: (r["s"] as? NSNumber)?.int64Value ?? n.size, rangeInPath: true, key: n.key, nonce: n.nonce)
    }
}
