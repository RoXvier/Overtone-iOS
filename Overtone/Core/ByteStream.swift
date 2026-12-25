import Foundation

/// Blocking random access over HTTP for the decoding thread, or a sequential feed when the server gives no length.
final class ByteStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let request: URLRequest, feed0: Feed
    private var io = OTIO()
    private(set) var pointer: UnsafePointer<OTIO>
    private let box: UnsafeMutablePointer<OTIO>
    private let lock = NSCondition()
    private var cancelled = false

    private(set) var length: Int64 = -1
    private(set) var isLive = false
    private(set) var failure: String? = nil
    private(set) var refused = false      // the server did not accept the key
    private(set) var contentType = ""

    // random access
    private static let block = 512 * 1024
    private var blocks: [Int64: Data] = [:], order: [Int64] = [], loading: Set<Int64> = [], failed: [Int64: Int] = [:]
    // live feed: keep a sliding window
    private var window = Data(), windowStart: Int64 = 0, ended = false
    private var session: URLSession!
    private var feed: URLSessionDataTask? = nil
    private var firstResponse = false
    // a file on a share: read in order on its own queue
    private var reader: Net.Reader? = nil; private let line = DispatchQueue(label: "overtone.net", qos: .userInitiated)

    init(_ f: Feed) {
        feed0 = f; request = Cloud.reroute?(f.request) ?? f.request; box = .allocate(capacity: 1); pointer = UnsafePointer(box)
        super.init()
        let c = URLSessionConfiguration.default; c.timeoutIntervalForRequest = 20; c.waitsForConnectivity = false; c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        box.initialize(to: OTIO(ctx: Unmanaged.passUnretained(self).toOpaque(),
            size: { Unmanaged<ByteStream>.fromOpaque($0!).takeUnretainedValue().length },
            read: { c, off, dst, n in Int32(Unmanaged<ByteStream>.fromOpaque(c!).takeUnretainedValue().read(off, dst!, Int(n))) },
            close: nil))
    }
    deinit { box.deinitialize(count: 1); box.deallocate() }

    /// Must run off the main thread. Finds out whether the server can serve ranges.
    func open() -> Bool {
        if let f = feed0.net {
            do { let r = try Net.Reader(f); lock.lock(); reader = r; length = r.size; lock.unlock() } catch { failure = error.localizedDescription; return false }
            lock.lock(); defer { lock.unlock() }; fetch(0); while blocks[0] == nil, length > 0, !cancelled { if failed[0] != nil { failure = L("err_network"); return false }; lock.wait() }; return !cancelled
        }
        if feed0.rangeInPath { // the size is known and every piece has its own address
            lock.lock(); defer { lock.unlock() }; length = feed0.size; let limit = Date().addingTimeInterval(30); fetch(0)
            while blocks[0] == nil, length > 0, !cancelled { if (failed[0] ?? 0) > 2 { failure = failure ?? L("err_network"); return false }; fetch(0); if !lock.wait(until: limit) { failure = L("err_timeout"); return false } }
            return !cancelled
        }
        var r = request; r.setValue("bytes=0-", forHTTPHeaderField: "Range"); r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        lock.lock(); defer { lock.unlock() }
        feed = session.dataTask(with: r); feed!.resume()
        let limit = Date().addingTimeInterval(25)
        while !firstResponse && !ended && !cancelled { if !lock.wait(until: limit) { failure = failure ?? L("err_timeout"); break } }
        if !firstResponse || failure != nil { return false }
        if length >= 0 { // ranges work: the probe download is not needed past its first block
            while window.count < min(Int(length), Self.block) && !ended && !cancelled { if !lock.wait(until: limit) { break } }
            if window.count >= min(Int(length), Self.block) { store(0, window.prefix(Self.block)) }
            window = Data(); feed?.cancel(); feed = nil
        }
        return true
    }

    func cancel() { lock.lock(); cancelled = true; lock.broadcast(); lock.unlock(); session.invalidateAndCancel(); line.async { self.lock.lock(); self.reader = nil; self.lock.unlock() } }

    private func store(_ i: Int64, _ d: Data) {
        blocks[i] = Data(d); order.removeAll { $0 == i }; order.append(i)
        while order.count > 40 { if let k = order.first(where: { $0 != 0 }) { blocks[k] = nil; order.removeAll { $0 == k } } else { break } }
    }
    private func fetch(_ i: Int64) { // locked
        guard blocks[i] == nil, !loading.contains(i), i * Int64(Self.block) < length, !cancelled else { return }
        loading.insert(i)
        if let n = reader { let at = i * Int64(Self.block), k = Int(min(length - at, Int64(Self.block)))
            line.async { [weak self] in guard let self else { return }; self.lock.lock(); let stop = self.cancelled; self.lock.unlock(); let d = stop ? nil : n.read(at, k)
                self.lock.lock(); self.loading.remove(i); if let d, d.count == k { self.store(i, d); self.failed[i] = nil } else { self.failed[i, default: 0] += 1 }; self.lock.broadcast(); self.lock.unlock() }
            return
        }
        var r = request; let a = i * Int64(Self.block), b = min(length, a + Int64(Self.block)) - 1
        let inPath = feed0.rangeInPath; if inPath { r.url = r.url.flatMap { URL(string: $0.absoluteString + "/\(a)-\(b)") } } else { r.setValue("bytes=\(a)-\(b)", forHTTPHeaderField: "Range") }; r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        session.dataTask(with: r) { [weak self] d, resp, e in
            guard let self else { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0; var whole = e == nil && (code == 206 || inPath && code == 200) && d?.count == Int(b - a + 1) ? d : nil
            if !feed0.key.isEmpty, whole != nil { let n = whole!.count, k = feed0.key, z = feed0.nonce; whole!.withUnsafeMutableBytes { _ = ot_aes_ctr(k, z, a, $0.bindMemory(to: UInt8.self).baseAddress!, n) } }
            lock.lock(); loading.remove(i); if code == 509 { failure = L("err_quota") }
            if let whole { store(i, whole); failed[i] = nil } else { failed[i, default: 0] += 1 }
            lock.broadcast(); lock.unlock()
        }.resume()
    }

    private func read(_ off: Int64, _ dst: UnsafeMutablePointer<UInt8>, _ n: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        if isLive { return readLive(off, dst, n) }
        guard off < length, n > 0 else { return 0 }
        let i = off / Int64(Self.block)
        fetch(i); fetch(i + 1); fetch(i + 2)
        while blocks[i] == nil {
            if cancelled { return -1 }
            if let f = failed[i], f > 3 { failed[i] = nil; return -1 }
            if !loading.contains(i) { _ = lock.wait(until: Date().addingTimeInterval(0.4)); fetch(i) }
            _ = lock.wait(until: Date().addingTimeInterval(1))
        }
        let d = blocks[i]!, at = Int(off - i * Int64(Self.block)), k = min(n, d.count - at)
        guard k > 0 else { return 0 }
        d.withUnsafeBytes { dst.update(from: $0.bindMemory(to: UInt8.self).baseAddress! + at, count: k) }
        order.removeAll { $0 == i }; order.append(i)
        return k
    }
    private func readLive(_ off: Int64, _ dst: UnsafeMutablePointer<UInt8>, _ n: Int) -> Int {
        while off >= windowStart + Int64(window.count) { if ended { return 0 }; if cancelled { return -1 }; if !lock.wait(until: Date().addingTimeInterval(20)) { return -1 } }
        guard off >= windowStart else { return -1 }
        let at = Int(off - windowStart), k = min(n, window.count - at)
        window.withUnsafeBytes { dst.update(from: $0.bindMemory(to: UInt8.self).baseAddress! + at, count: k) }
        if at > 6 << 20 { let cut = at - (2 << 20); window = Data(window.dropFirst(cut)); windowStart += Int64(cut) }
        return k
    }

    // MARK: probe / live delegate
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive resp: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock(); defer { lock.broadcast(); lock.unlock() }
        guard dataTask === feed, let h = resp as? HTTPURLResponse else { completionHandler(.allow); return }
        contentType = h.value(forHTTPHeaderField: "Content-Type") ?? ""
        guard (200..<300).contains(h.statusCode) else { refused = h.statusCode == 401 || h.statusCode == 403; failure = refused ? L(feed0.request.url?.host == request.url?.host && request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer") != true ? "err_login" : "err_no_access") : L("err_http", h.statusCode); ended = true; completionHandler(.cancel); return }
        if h.statusCode == 206, let cr = h.value(forHTTPHeaderField: "Content-Range"), let t = cr.split(separator: "/").last, let total = Int64(t) { length = total } else { isLive = true }
        firstResponse = true; completionHandler(.allow)
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) {
        lock.lock(); if dataTask === feed { window.append(d); if isLive, window.count > 24 << 20 { dataTask.suspend(); DispatchQueue.global().asyncAfter(deadline: .now() + 4) { dataTask.resume() } } }; lock.broadcast(); lock.unlock()
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        lock.lock(); if task === feed { ended = true; if !firstResponse { failure = failure ?? e?.localizedDescription ?? L("err_network") } }; lock.broadcast(); lock.unlock()
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var q = q; q.setValue(q.url?.host == request.url?.host ? request.value(forHTTPHeaderField: "Authorization") : nil, forHTTPHeaderField: "Authorization")   // the key stays with the host it was made for
        if let g = task.originalRequest?.value(forHTTPHeaderField: "Range") { q.setValue(g, forHTTPHeaderField: "Range") }
        completionHandler(q)
    }
}
