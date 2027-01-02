import SwiftUI
import UIKit
import CryptoKit

/// Colours a screen takes from its cover: a solid ground and text that stays readable on it.
struct Tone: Equatable, Sendable {
    var r = 0.09, g = 0.1, b = 0.12
    var light: Bool { luminance > 0.36 }
    var luminance: Double { func f(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }; return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
    var ink: Color { light ? Color(.sRGB, red: 0.05, green: 0.06, blue: 0.07) : .white }
    var scheme: ColorScheme { light ? .light : .dark }
    static let plain = Tone()

    /// Moves the colour until ink on it reaches 4.8 : 1.
    func readable() -> Tone {
        var t = self
        for _ in 0..<60 { let l = t.luminance, c = t.light ? (l + 0.05) / (0.0047 + 0.05) : 1.05 / (l + 0.05); if c >= 4.8 { break }; if t.light { t.r += (1 - t.r) * 0.06; t.g += (1 - t.g) * 0.06; t.b += (1 - t.b) * 0.06 } else { t.r *= 0.95; t.g *= 0.95; t.b *= 0.95 } }
        return t
    }
}

struct Cover: @unchecked Sendable { var image: UIImage; var tone: Tone; var generated: Bool }

/// Standing-wave figures for music without a cover. The same name always gives the same figure.
enum Chladni {
    private struct RNG { var s: UInt64; mutating func next() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s % 1_000_003) / 1_000_003 }; mutating func pick<T>(_ a: [T]) -> T { a[min(a.count - 1, Int(next() * Double(a.count)))] } }
    private typealias RGB = (Double, Double, Double)
    private static func hex(_ v: Int) -> RGB { (Double(v >> 16 & 255) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255) }
    private static let pairs: [[Int]] = [[0xE6E9EE, 0xCB3210], [0xEDEFF2, 0x1D2FD0], [0xF2B8C6, 0x23242A], [0xD9C36A, 0x0F2A22], [0xDCE3E8, 0x0B4A45], [0xF1E9D6, 0x7A1430], [0xBFD0E8, 0x1A1F3D], [0xE8E4DA, 0x16181C], [0xF3C14B, 0x2A1740], [0xCFE3D4, 0xA2342A]]
    private static let ramps: [[Int]] = [[0xEEF0F3, 0xD9DDE3, 0xBFC5CE, 0x9FA7B3, 0x7C8593, 0x5B6370, 0x3E444F, 0x23272F], [0xF3D59B, 0xEBA65A, 0xD5703F, 0xA8403A, 0x6E2432, 0x3A1A22, 0x140F12], [0xDDF0EE, 0xA9D6D4, 0x6FB3B8, 0x3E8794, 0x215E70, 0x123B4E, 0x0A2030], [0xF6DDE6, 0xE8AFC4, 0xD17C9F, 0xA94C78, 0x742A55, 0x431637, 0x1E0A1C]]

    static func seed(_ s: String) -> UInt64 { SHA256.hash(data: Data(s.utf8)).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } | 1 }

    /// `flow` lets the figure run out into its ground colour towards the bottom, for full-screen use.
    static func render(_ key: String, width w: Int, height h: Int, flow: Bool) -> Cover {
        var r = RNG(s: seed(key)); for _ in 0..<4 { _ = r.next() }
        let modes: [[(Int, Int, Double)]] = [[(2, 5, 1), (1, 3, 0.55)], [(1, 4, 1), (3, 5, 0.3)], [(3, 7, 1), (2, 5, 0.25)], [(2, 4, 1), (1, 5, 0.4)], [(1, 2, 1), (3, 4, 0.35)], [(2, 3, 1), (1, 6, 0.3)], [(3, 5, 1), (1, 2, 0.6)]]
        let style = Int(r.next() * 5), m = r.pick(modes), scale = 0.95 + r.next() * 0.5, cx = r.next() * 0.5, cy = r.next() * 0.4
        let ramp = style == 3 || style == 4, pal = ramp ? r.pick(ramps).map(hex) : r.pick(pairs).map(hex), ground = pal[pal.count - 1]
        let unit = Double(w)
        // cos tables: the figure is a sum of products of one-dimensional waves
        let ns = Set(m.flatMap { [$0.0, $0.1] }); var tx: [Int: [Double]] = [:], ty: [Int: [Double]] = [:]
        for n in ns { tx[n] = (0...w).map { cos(Double(n) * .pi * (Double($0) / unit * scale + cx)) }; ty[n] = (0...h).map { cos(Double(n) * .pi * (Double($0) / unit * scale + cy)) } }
        func row(_ y: Int) -> [Double] {
            var f = [Double](repeating: 0, count: w + 1)
            for (a, b, k) in m { let xa = tx[a]!, xb = tx[b]!, ya = ty[a]![y], yb = ty[b]![y]; for x in 0...w { f[x] += k * (xa[x] * yb - xb[x] * ya) } }
            if flow { let t = max(0, (Double(y) / Double(h) - 0.29) / 0.24), add = pow(min(t, 1.6), 1.6) * 4.2; if add > 0 { for x in 0...w { f[x] += add } } }
            return f
        }
        var px = [UInt8](repeating: 255, count: w * h * 4); let steps = Double(pal.count); let span = m.reduce(0) { $0 + $1.2 } * 1.7
        var cur = row(0)
        for y in 0..<h {
            let nxt = row(y + 1)
            for x in 0..<w {
                let f = cur[x], g = max(1e-4, (abs(cur[x + 1] - f) + abs(nxt[x] - f)) * 0.8); var c: RGB
                if ramp {
                    let v = min(0.9999, max(0, (f + span) / (2 * span))) * steps, i = Int(v), gs = g * steps / (2 * span), t = min(1, max(0, (v - Double(i)) / gs)); let a = pal[max(0, i - 1)], b = pal[i]
                    c = (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
                } else if style == 2 { // contour lines, fading out where the figure dissolves
                    let v = f * 5, d = abs(v - v.rounded()), line = max(0, 1 - max(0, d / (g * 5) - 0.9)), keep = flow ? max(0, 1 - max(0, Double(y) / Double(h) - 0.38) / 0.1) : 1, t = line * keep; let a = ground, b = pal[0]
                    c = (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
                } else { let t = min(1, max(0, f / g + 0.5)); let a = pal[0], b = ground; c = (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t) }
                let i = (y * w + x) * 4; px[i] = UInt8(c.0 * 255 + 0.5); px[i + 1] = UInt8(c.1 * 255 + 0.5); px[i + 2] = UInt8(c.2 * 255 + 0.5)
            }
            cur = nxt
        }
        let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        return Cover(image: UIImage(cgImage: img), tone: Tone(r: ground.0, g: ground.1, b: ground.2).readable(), generated: true)
    }
}

actor ArtworkStore {
    static let shared = ArtworkStore()
    private var memory = NSCache<NSString, Box>(); private var running: [String: Task<Cover, Never>] = [:]
    final class Box { let c: Cover; init(_ c: Cover) { self.c = c } }
    init() { memory.totalCostLimit = 90 << 20 }

    /// Everything needed to find a cover, collected on the main actor.
    struct Request: Sendable, Equatable {
        var key: String, seed: String, file: String?, ext: String, subsong: Int, remote: URL?, size: Int
        static func == (a: Request, b: Request) -> Bool { a.key == b.key && a.size == b.size }
    }

    func cover(_ r: Request) async -> Cover {
        let k = "\(r.key)@\(r.size)"
        if let b = memory.object(forKey: k as NSString) { return b.c }
        if let t = running[k] { return await t.value }
        let t = Task.detached(priority: .userInitiated) { await Self.load(r) }
        running[k] = t; let c = await t.value; running[k] = nil
        memory.setObject(Box(c), forKey: k as NSString, cost: Int(c.image.size.width * c.image.scale * c.image.size.height * c.image.scale * 4)); return c
    }
    func forget(_ key: String) { memory.removeAllObjects(); let n = Self.name(key); for f in (try? FileManager.default.contentsOfDirectory(atPath: Paths.caches.path)) ?? [] where f.hasPrefix(n) { try? FileManager.default.removeItem(at: Paths.caches.appendingPathComponent(f)) } }
    func clear() { memory.removeAllObjects(); for f in (try? FileManager.default.contentsOfDirectory(at: Paths.caches, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) } }

    /// Covers of songs that stay on a server: read once with their tags, then kept, since fetching them again would cost a download.
    private static let kept: URL = { let u = Paths.support.appendingPathComponent("RemoteCovers", isDirectory: true); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    func keep(_ d: Data, for key: String) { let f = Self.kept.appendingPathComponent(Self.name(key)); if FileManager.default.fileExists(atPath: f.path) { return }; guard let i = Self.shrink(d, 1200), let j = i.jpegData(compressionQuality: 0.88) else { return }; try? j.write(to: f); forget(key) }
    private static func name(_ k: String) -> String { SHA256.hash(data: Data(k.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }

    private static func load(_ r: Request) async -> Cover {
        let n = name(r.key), file = Paths.caches.appendingPathComponent("\(n)-\(r.size).jpg"), none = Paths.caches.appendingPathComponent("\(n).none")
        if let d = try? Data(contentsOf: file), let i = UIImage(data: d) { return Cover(image: i, tone: dominant(i), generated: false) }
        if !FileManager.default.fileExists(atPath: none.path) {
            var data = r.file.flatMap { embedded($0, r) }
            if data == nil { data = try? Data(contentsOf: kept.appendingPathComponent(n)) }
            if data == nil, let u = r.remote { data = try? await URLSession.shared.data(from: u).0 }
            if let d = data, let i = shrink(d, r.size) { try? i.jpegData(compressionQuality: 0.88)?.write(to: file); return Cover(image: i, tone: dominant(i), generated: false) }
            if r.remote == nil { FileManager.default.createFile(atPath: none.path, contents: nil) }
        }
        #if DEBUG
        if let c = Demo.cover(r.seed, r.size) { return c }
        #endif
        return Chladni.render(r.seed, width: r.size, height: r.size, flow: false)
    }
    private static func embedded(_ path: String, _ r: Request) -> Data? {
        if let t = try? TagReader.probe(path: path, ext: r.ext, subsong: r.subsong), let c = t.cover, c.count > 64 { return c }
        let dir = (path as NSString).deletingLastPathComponent; guard let all = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        let pics = all.filter { ["jpg", "jpeg", "png", "webp", "heic", "gif", "bmp"].contains(($0 as NSString).pathExtension.lowercased()) }
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        for want in [stem, "cover", "folder", "front", "album", "albumart", "artwork", "封面"] { if let p = pics.first(where: { ($0 as NSString).deletingPathExtension.lowercased() == want }) { return try? Data(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(p)) } }
        if let p = pics.first(where: { let l = $0.lowercased(); return l.contains("cover") || l.contains("front") || l.contains("folder") }) ?? (pics.count == 1 ? pics[0] : nil) { return try? Data(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(p)) }
        return nil
    }
    static func shrink(_ d: Data, _ size: Int) -> UIImage? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        return UIImage(cgImage: i)
    }

    /// The colour the cover ends in, weighted towards what stands out along its lower half.
    static func dominant(_ image: UIImage) -> Tone {
        guard let cg = image.cgImage else { return .plain }
        let n = 40; var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let c = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return .plain }
        c.interpolationQuality = .medium; c.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var bins: [Int: (Double, Double, Double, Double)] = [:]
        for y in 0..<n { for x in 0..<n {
            let i = (y * n + x) * 4, r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255, hi = max(r, g, b), lo = min(r, g, b), sat = hi > 0 ? (hi - lo) / hi : 0
            let w = (0.35 + sat * 1.1) * (y > n / 2 ? 1.5 : 1) * (hi < 0.06 || lo > 0.96 ? 0.35 : 1)
            let k = Int(r * 7.99) << 6 | Int(g * 7.99) << 3 | Int(b * 7.99); let v = bins[k] ?? (0, 0, 0, 0); bins[k] = (v.0 + r * w, v.1 + g * w, v.2 + b * w, v.3 + w)
        } }
        guard let m = bins.values.max(by: { $0.3 < $1.3 }), m.3 > 0 else { return .plain }
        return Tone(r: m.0 / m.3, g: m.1 / m.3, b: m.2 / m.3).readable()
    }
}

extension Track {
    @MainActor func art(_ size: Int) -> ArtworkStore.Request {
        let u = Sources.shared.fileURL(location); var remote: URL? = nil
        if case .remote(let id, _) = location, let c = remoteCover, !c.isEmpty, let s = Sources.shared.servers.first(where: { $0.id == id }) { remote = Remote(s).coverURL(c) }
        // covers belong to albums; loose files keep their own
        let k = album.isEmpty ? location.key : albumKey + "|" + (location.isRemote ? remoteCover ?? "" : "")
        return .init(key: k, seed: album.isEmpty ? displayTitle : album, file: u?.path, ext: location.ext, subsong: subsong, remote: remote, size: size)
    }
}
