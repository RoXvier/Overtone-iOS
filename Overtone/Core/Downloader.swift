import Foundation
import Observation

/// Copies songs and whole folders from a server or cloud drive into the app, and reads the tags of songs that stay where they are.
@MainActor @Observable final class Downloader {
    static let shared = Downloader()
    private(set) var total = 0
    private(set) var done = 0
    private(set) var failed = 0
    private(set) var current = ""
    private(set) var part = 0.0
    var busy: Bool { task != nil }
    @ObservationIgnored private var task: Task<Void, Never>? = nil
    @ObservationIgnored private var waiting: [(Server, [RemoteEntry], String)] = []
    @ObservationIgnored private var problem: String? = nil

    struct File: Sendable { var server: Server, path: String, folder: String, size: Int64 }
    nonisolated static func safe(_ s: String) -> String { let t = String(s.map { "/\\:\n\r\0".contains($0) ? "_" : $0 }.prefix(100)).trimmingCharacters(in: CharacterSet(charactersIn: ". ")); return t.isEmpty ? "_" : t }

    /// `folder` is where the entries sit, so albums keep their own folders here too.
    func take(_ entries: [RemoteEntry], from s: Server, folder: String) {
        waiting.append((s, entries, Self.safe(s.name) + (folder.isEmpty ? "" : "/" + folder))); guard task == nil else { return }
        total = 0; done = 0; failed = 0; problem = nil; current = ""; part = 0
        task = Task { while !waiting.isEmpty, !Task.isCancelled { let (s, e, f) = waiting.removeFirst(); await walk(e, s, f, 0) }; finish() }
    }
    func cancel() { waiting = []; task?.cancel() }
    private func finish() {
        let ok = done - failed; task = nil; part = 0; current = ""; if ok > 0 { Library.shared.rescan() }
        Player.shared.message = failed > 0 ? L("downloaded_some", ok, failed) + (problem.map { "\n" + $0 } ?? "") : ok > 0 ? L("downloaded_n", ok) : problem ?? L("nothing_here")
    }
    private func walk(_ list: [RemoteEntry], _ s: Server, _ folder: String, _ depth: Int) async {
        let files = list.filter { $0.kind == .track || $0.kind == .beside }; total += files.count
        for f in files where !Task.isCancelled {
            current = f.name; part = 0; let path: String; if f.kind == .track, case .remote(_, let p)? = f.track?.location { path = p } else { path = f.id }
            do { try await Self.fetch(File(server: s, path: path, folder: folder, size: f.size), name: f.kind == .track && s.kind.isLibrary ? "\(f.name).\(f.track?.location.ext ?? "")" : f.name) { v in Task { @MainActor in Downloader.shared.part = v } } }
            catch is CancellationError { done += 1; failed += 1; return } catch { failed += 1; problem = "\(f.name): \(error.localizedDescription)" }
            done += 1
        }
        guard depth < 12 else { return }
        for d in list where [.folder, .album, .artist].contains(d.kind) && !Task.isCancelled {
            do { await walk(try await Remote(s).list(d.id), s, folder + "/" + Self.safe(d.name), depth + 1) } catch { problem = "\(d.name): \(error.localizedDescription)" }
        }
    }

    nonisolated static func fetch(_ f: File, name: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        do { try await copy(f, name: name, progress: progress) }
        catch is Expired where Remote(f.server).canRenew { try await Remote(f.server).renew(); do { try await copy(f, name: name, progress: progress) } catch is Expired { throw Remote.Failure(text: L("err_no_access")) } }
        catch is Expired { throw Remote.Failure(text: L("err_login")) }
    }
    private struct Expired: Error {}
    nonisolated private static func copy(_ f: File, name: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default, dir = Paths.documents.appendingPathComponent(f.folder, isDirectory: true), dst = dir.appendingPathComponent(safe(name))
        if f.size > 0, let n = try? fm.attributesOfItem(atPath: dst.path)[.size] as? NSNumber, n.int64Value == f.size { return }     // already here
        let feed = try await Remote(f.server).feed(f.path); if let n = feed.net { try await share(n, to: dst, in: dir, progress); return }; var r = Cloud.reroute?(feed.request) ?? feed.request
        if feed.rangeInPath { r.url = r.url.flatMap { URL(string: $0.absoluteString + "/0-\(max(0, feed.size - 1))") } }
        r.timeoutInterval = 60; r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let expected = feed.size > 0 ? feed.size : f.size, w = Watch(expected, progress), s = URLSession(configuration: .default, delegate: w, delegateQueue: nil); defer { s.finishTasksAndInvalidate() }
        let tmp = try await w.run(s, r); defer { try? fm.removeItem(at: tmp) }
        if w.code == 401 || w.code == 403 { throw Expired() }
        guard (200..<300).contains(w.code) else { throw Remote.Failure(text: w.code == 404 ? L("err_missing") : w.code == 509 ? L("err_quota") : L("err_http", w.code)) }
        let got = (try? fm.attributesOfItem(atPath: tmp.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard expected <= 0 || got == expected else { throw Remote.Failure(text: L("err_network")) }
        if !feed.key.isEmpty { try unlock(tmp, feed) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true); if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }; try fm.moveItem(at: tmp, to: dst)
    }
    nonisolated private static func share(_ n: NetFile, to dst: URL, in dir: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        final class Stop: @unchecked Sendable { var now = false }; let stop = Stop()
        try await withTaskCancellationHandler {
            try await Net.away {
                let fm = FileManager.default, r = try Net.Reader(n), tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString); fm.createFile(atPath: tmp.path, contents: nil); defer { try? fm.removeItem(at: tmp) }
                let h = try FileHandle(forWritingTo: tmp); var at: Int64 = 0
                while at < r.size { if stop.now { throw CancellationError() }; guard let d = r.read(at, Int(min(1 << 20, r.size - at))), !d.isEmpty else { throw Remote.Failure(text: L("err_network")) }; try h.write(contentsOf: d); at += Int64(d.count); progress(Double(at) / Double(r.size)) }
                try h.close(); try fm.createDirectory(at: dir, withIntermediateDirectories: true); if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }; try fm.moveItem(at: tmp, to: dst)
            }
        } onCancel: { stop.now = true }
    }
    nonisolated private static func unlock(_ u: URL, _ f: Feed) throws {
        let h = try FileHandle(forUpdating: u); defer { try? h.close() }; var at: UInt64 = 0
        while true {
            try h.seek(toOffset: at); guard var d = try h.read(upToCount: 1 << 20), !d.isEmpty else { break }; let n = d.count, o = Int64(at)
            d.withUnsafeMutableBytes { _ = ot_aes_ctr(f.key, f.nonce, o, $0.bindMemory(to: UInt8.self).baseAddress!, n) }
            try h.seek(toOffset: at); try h.write(contentsOf: d); at += UInt64(n)
        }
    }

    /// Follows one download: progress, redirects that must not carry the key to another host, and the finished file.
    private final class Watch: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let size: Int64, tell: @Sendable (Double) -> Void; var code = 0; private var file: URL?, wait: CheckedContinuation<URL, Error>?, last = Date.distantPast, key: String?, host: String?
        init(_ n: Int64, _ t: @escaping @Sendable (Double) -> Void) { size = n; tell = t }
        func run(_ s: URLSession, _ r: URLRequest) async throws -> URL {
            key = r.value(forHTTPHeaderField: "Authorization"); host = r.url?.host; let t = s.downloadTask(with: r)
            return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { c in wait = c; t.resume() } } onCancel: { t.cancel() }
        }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite e: Int64) { let t = e > 0 ? e : size; if t > 0, Date().timeIntervalSince(last) > 0.15 { last = Date(); tell(min(1, Double(n) / Double(t))) } }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo u: URL) {
            code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); if (try? FileManager.default.moveItem(at: u, to: keep)) != nil { file = keep }
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
            let w = wait; wait = nil
            if let f = file, e == nil { w?.resume(returning: f) } else if (e as? URLError)?.code == .cancelled { w?.resume(throwing: CancellationError()) } else { w?.resume(throwing: e.map { Remote.Failure(text: $0.localizedDescription) } ?? Remote.Failure(text: L("err_network"))) }
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            var q = q; q.setValue(q.url?.host == host ? key : nil, forHTTPHeaderField: "Authorization"); completionHandler(q)
        }
    }

    // MARK: tags of songs that stay on the server
    @ObservationIgnored private var tagging: Task<Void, Never>? = nil
    @ObservationIgnored private var untagged: [Track] = []
    func readTags(of ts: [Track]) {
        untagged += ts.filter { $0.location.isRemote && $0.sampleRate == 0 }; guard tagging == nil, !untagged.isEmpty else { return }
        tagging = Task(priority: .utility) {
            while !untagged.isEmpty, !Task.isCancelled {
                let some = Array(untagged.prefix(3)); untagged.removeFirst(some.count); var out: [Track] = []
                var covers: [(String, Data)] = []
                await withTaskGroup(of: ([Track], Data?).self) { g in
                    for t in some { guard case .remote(let id, let p) = t.location, let s = Sources.shared.servers.first(where: { $0.id == id }) else { continue }
                        g.addTask(priority: .utility) { guard let f = try? await Remote(s).feed(p) else { return ([], nil) }; return await Task.detached(priority: .utility) { let b = ByteStream(f); defer { b.cancel() }; guard b.open(), !b.isLive else { return ([], nil) }; var x = (try? Scanner.expand(t.location, path: nil, io: b, size: b.length, date: t.modified)) ?? []; for i in x.indices { x[i].added = t.added }; return (x, x.isEmpty ? nil : (try? TagReader.probe(path: nil, io: b, ext: t.location.ext))?.cover) }.value }
                    }
                    for await (x, c) in g { out += x; if let c, let f = x.first { covers.append((f.art(180).key, c)) } }
                }
                for (k, c) in covers { await ArtworkStore.shared.keep(c, for: k) }
                let l = Library.shared, still = out.filter { t in some.contains { $0.location == t.location && l.tracks[$0.id] != nil } }; if !still.isEmpty { l.add(still); for t in still { Player.shared.refresh(t) } }
            }
            tagging = nil
        }
    }
}
