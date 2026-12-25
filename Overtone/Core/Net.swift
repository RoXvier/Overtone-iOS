import Foundation

/// A file on a Windows share or SSH server.
struct NetFile: Sendable { var server: Server; var path: String }

/// SMB shares and SFTP servers: connections are kept for a moment and reused, because opening one takes several round trips.
enum Net {
    struct Changed: LocalizedError { let print: String; var errorDescription: String? { L("err_hostkey", print) } }

    struct Address { var host = "", port: Int32 = 0, base = "" }
    /// "nas", "192.168.1.5:445", "smb://nas/Music/Jazz", "sftp://[fe80::1]:2222/srv/music"
    static func address(_ s: Server) -> Address? {
        var a = s.address.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/"); if let r = a.range(of: "://") { a = String(a[r.upperBound...]) }
        a = String(a.drop { $0 == "/" }); if let at = a.prefix(while: { $0 != "/" }).lastIndex(of: "@") { a = String(a[a.index(after: at)...]) }
        var o = Address(); let cut = a.firstIndex(of: "/") ?? a.endIndex; var h = String(a[..<cut]); let p = String(a[cut...])
        if h.hasPrefix("["), let e = h.firstIndex(of: "]") { let rest = h[h.index(after: e)...]; o.port = Int32(rest.dropFirst()) ?? 0; h = String(h[h.index(after: h.startIndex)..<e]) }
        else if h.filter({ $0 == ":" }).count == 1, let c = h.firstIndex(of: ":") { o.port = Int32(h[h.index(after: c)...]) ?? 0; h = String(h[..<c]) }
        guard !h.isEmpty else { return nil }; o.host = h
        let parts = (p.removingPercentEncoding ?? p).split(separator: "/").joined(separator: "/"); o.base = s.kind == .sftp && !parts.isEmpty ? "/" + parts : parts; return o
    }
    /// The share a path lies in, and the rest of it. SFTP has no shares.
    static func split(_ s: Server, _ base: String, _ path: String) -> (share: String, rest: String) {
        let full = [base, path].filter { !$0.isEmpty }.joined(separator: "/"); guard s.kind == .smb else { return ("", full) }
        let i = full.firstIndex(of: "/") ?? full.endIndex; return (String(full[..<i]), String(full[i...].dropFirst()))
    }

    final class Link: @unchecked Sendable { let p: OpaquePointer, key: String; init(_ p: OpaquePointer, _ k: String) { self.p = p; key = k }; deinit { ot_net_close(p) } }
    private static let gate = NSLock(); nonisolated(unsafe) private static var idle: [(link: Link, since: Date)] = []
    static func text(_ code: Int32, _ err: [CChar]) -> Remote.Failure {
        let t = String(cString: err)
        switch Int(code) { case OT_NET_UNREACHABLE: return .init(text: L("err_unreachable", t)); case OT_NET_LOGIN: return .init(text: L("err_login")); case OT_NET_MISSING: return .init(text: L("err_missing")); case OT_NET_DENIED: return .init(text: L("err_no_access")); default: return .init(text: t.isEmpty || t == "?" ? L("err_network") : t) }
    }
    static func keyText(_ id: UUID) -> String { Keychain.get(id.uuidString + ".key") }

    /// Blocks. Reports the host key of an SSH server, and refuses one that is not the key seen the first time.
    static func open(_ s: Server, share: String, password: String, key: String, pin: String) throws -> (Link, String) {
        guard let a = address(s) else { throw Remote.Failure(text: L("err_address")) }
        var print = [CChar](repeating: 0, count: 64), err = [CChar](repeating: 0, count: 256), code: Int32 = 0; let cap = Int32(print.count), errCap = Int32(err.count)
        let p = a.host.withCString { h in share.withCString { sh in s.user.withCString { u in password.withCString { w in key.withCString { k in pin.withCString { f in
            var l = OTNetLogin(kind: Int32(s.kind == .smb ? OT_NET_SMB : OT_NET_SFTP), port: a.port, host: h, share: sh, user: u, password: w, key: k, fingerprint: f); return ot_net_open(&l, &print, cap, &code, &err, errCap)
        } } } } } }
        if let p { return (Link(p, name(s, share, password)), String(cString: print)) }
        if Int(code) == OT_NET_HOSTKEY { throw Changed(print: String(cString: print)) }; throw text(code, err)
    }
    private static func name(_ s: Server, _ share: String, _ password: String) -> String { "\(s.id)|\(s.address)|\(s.user)|\(share)|\(password.hashValue)" }
    static func take(_ s: Server, share: String) throws -> Link {
        let w = Keychain.get(s.id.uuidString), k = name(s, share, w); sweep()
        gate.lock(); if let i = idle.lastIndex(where: { $0.link.key == k }) { let l = idle.remove(at: i).link; gate.unlock(); return l }; gate.unlock()
        return try open(s, share: share, password: w, key: s.kind == .sftp ? keyText(s.id) : "", pin: s.pin ?? "").0
    }
    static func give(_ l: Link) { gate.lock(); idle.append((l, Date())); gate.unlock(); DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 31) { sweep() } }
    static func sweep(all: Bool = false) { gate.lock(); let old = idle.filter { all || $0.since.timeIntervalSinceNow < -30 }; idle.removeAll { all || $0.since.timeIntervalSinceNow < -30 }; gate.unlock(); _ = old }

    /// Runs blocking work away from Swift's own small pool of threads.
    static func away<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T { try await withCheckedThrowingContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result(catching: f)) } } }

    static func list(_ s: Server, _ path: String) async throws -> [RemoteEntry] {
        try await away {
            guard let a = address(s) else { throw Remote.Failure(text: L("err_address")) }; let at = split(s, a.base, path)
            do { return try list(s, path, at, try take(s, share: at.share)) } catch let e as Stale { sweep(all: true); do { return try list(s, path, at, try take(s, share: at.share)) } catch is Stale { throw Remote.Failure(text: e.text) } }
        }
    }
    private struct Stale: Error { let text: String }     // the server hung up on a connection we had kept
    private static func list(_ s: Server, _ path: String, _ at: (share: String, rest: String), _ l: Link) throws -> [RemoteEntry] {
        final class Box { var all: [RemoteEntry] = []; let s: Server, path: String; init(_ s: Server, _ p: String) { self.s = s; path = p } }
        let b = Box(s, path); var err = [CChar](repeating: 0, count: 256); let cap = Int32(err.count)
        let code = ot_net_list(l.p, at.rest, Unmanaged.passUnretained(b).toOpaque(), { c, n, dir, size, time in
            let b = Unmanaged<Box>.fromOpaque(c!).takeUnretainedValue(), name = String(cString: n!); guard !name.hasPrefix("."), !["@eaDir", "#recycle", "$RECYCLE.BIN", "System Volume Information"].contains(name) else { return }
            let id = b.path.isEmpty ? name : b.path + "/" + name; if dir { b.all.append(RemoteEntry(id: id, name: name, kind: .folder)); return }
            let x = (name as NSString).pathExtension.lowercased()
            if Library.audioExtensions.contains(x) { var t = Track(location: .remote(b.s.id, id)); t.size = size; if time > 0 { t.modified = Date(timeIntervalSince1970: Double(time)) }; b.all.append(RemoteEntry(id: id, name: name, kind: .track, size: size, track: t)) }
            else if RemoteEntry.beside.contains(x) { b.all.append(RemoteEntry(id: id, name: name, kind: .beside, size: size)) }
        }, &err, cap)
        if Int(code) == OT_NET_OK { give(l) } else if Int(code) == OT_NET_BROKEN { throw Stale(text: text(code, err).text) } else { give(l); throw text(code, err) }
        return b.all.sorted { a, b in (a.kind == .folder) != (b.kind == .folder) ? a.kind == .folder : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }

    /// One open file. Not thread safe: whoever holds it reads in order.
    final class Reader: @unchecked Sendable {
        let file: NetFile; private(set) var size: Int64 = 0; private var link: Link? = nil, h: OpaquePointer? = nil
        init(_ f: NetFile) throws { file = f; try open() }
        deinit { close() }
        private func open() throws {
            guard let a = Net.address(file.server) else { throw Remote.Failure(text: L("err_address")) }; let at = Net.split(file.server, a.base, file.path); var last = Remote.Failure(text: L("err_network"))
            for _ in 0..<2 {
                let l = try Net.take(file.server, share: at.share); var err = [CChar](repeating: 0, count: 256), code: Int32 = 0; let cap = Int32(err.count)
                if let f = ot_net_file(l.p, at.rest, &size, &code, &err, cap) { link = l; h = f; return }
                last = Net.text(code, err); if Int(code) != OT_NET_BROKEN { Net.give(l); throw last }; Net.sweep(all: true)
            }
            throw last
        }
        private func close(broken: Bool = false) { if let h { ot_net_file_close(h) }; h = nil; if let l = link, !broken { Net.give(l) }; link = nil }
        /// Tries once more over a new connection: phones change networks, and servers drop idle guests.
        func read(_ off: Int64, _ n: Int) -> Data? {
            for round in 0..<2 {
                if h == nil { do { try open() } catch { return nil } }
                var d = Data(count: n); let r = d.withUnsafeMutableBytes { ot_net_read(h, off, $0.bindMemory(to: UInt8.self).baseAddress!, Int32(n)) }
                if r == n || r >= 0 && off + Int64(r) >= size { return r == n ? d : Data(d.prefix(Int(r))) }
                close(broken: true); if round == 1 { return nil }
            }
            return nil
        }
    }
}
