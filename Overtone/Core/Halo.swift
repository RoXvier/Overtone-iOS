import Foundation

/// What surrounds a cover in the immersive style: the cover itself, out of focus, over the whole screen and behind the controls too.
/// Right at the edge the colours equal the cover, so there is no line where it ends. Farther out they turn into a wide blur of the whole picture,
/// and wherever there may be text they are brought to a brightness on which the ink can be read. The colour stays, only its brightness gives way.
struct Halo {
    /// The cover, four bytes each, `cw` × `ch`.
    var cover: [UInt8], cw: Int, ch: Int
    /// The picture to make, and where the cover lies in it.
    var width: Int, height: Int, x: Float, y: Float, w: Float, h: Float
    /// How far from the cover the colours are ready for text: on the side of the controls, and on the others.
    var near: Float, wide: Float, across: Bool
    var light: Bool       // dark ink on a light ground
    var alone = false     // without the cover, when lyrics or the spectrum take its place

    private static let softness: [Float] = [0, 0.8, 2, 4, 7, 12, 18, 26]
    private static let linear: [Float] = (0...255).map { let v = Float($0) / 255; return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
    private static func ease(_ u: Float) -> Float { let t = min(1, max(0, u)); return t * t * (3 - 2 * t) }

    func render() -> [UInt8] {
        guard cw > 1, ch > 1, width > 0, height > 0, w > 1, h > 1, cover.count >= cw * ch * 4 else { return [] }
        var px = [UInt8](repeating: 255, count: width * height * 4)
        func strip(_ count: Int, _ at: (Int) -> Int) -> [[Float]] {
            var s = [Float](repeating: 0, count: count * 3)
            for i in 0..<count { let o = at(i) * 4; for c in 0..<3 { s[i * 3 + c] = Float(cover[o + c]) } }
            return Self.softness.map { Self.soften(s, count, $0) }
        }
        let left = strip(ch) { $0 * cw }, right = strip(ch) { $0 * cw + cw - 1 }, top = strip(cw) { $0 }, bottom = strip(cw) { (ch - 1) * cw + $0 }
        let m = Self.blur, room = blurred(), side = Float(max(width, height)), ox = (side - Float(width)) / 2, oy = (side - Float(height)) / 2
        let reach = max(w, h), last = Self.softness.last!; var seed: UInt32 = 1
        for j in 0..<height {
            let py = Float(j) + 0.5, v = (py - y) / h * Float(ch), dy = max(y - py, py - y - h, 0), ry = min(Float(ch - 1), max(0, v - 0.5)), iy = min(ch - 2, Int(ry)), fy = ry - Float(iy)
            let ay = min(Float(m - 1), max(0, (py + oy) / side * Float(m) - 0.5)), my = min(m - 2, Int(ay)), ty = ay - Float(my)
            for i in 0..<width {
                let qx = Float(i) + 0.5, u = (qx - x) / w * Float(cw), dx = max(x - qx, qx - x - w, 0), at = (j * width + i) * 4
                if !alone, dx == 0, dy == 0 { let o = (min(ch - 1, Int(v)) * cw + min(cw - 1, Int(u))) * 4; for c in 0..<3 { px[at + c] = cover[o + c] }; continue }
                let ax = min(Float(m - 1), max(0, (qx + ox) / side * Float(m) - 0.5)), mx = min(m - 2, Int(ax)), tx = ax - Float(mx), b = (my * m + mx) * 3, d = m * 3
                var r: Float = 0, g: Float = 0, e: Float = 0
                @inline(__always) func wide3(_ c: Int) -> Float { (room[b + c] * (1 - tx) + room[b + 3 + c] * tx) * (1 - ty) + (room[b + d + c] * (1 - tx) + room[b + d + 3 + c] * tx) * ty }
                r = wide3(0); g = wide3(1); e = wide3(2)
                var ready: Float = 1
                if !alone {
                    let far = (dx * dx + dy * dy).squareRoot(), want = min(far / reach * 256 * 0.7, last), rx = min(Float(cw - 1), max(0, u - 0.5)), ix = min(cw - 2, Int(rx)), fx = rx - Float(ix)
                    var k = 0; while k < Self.softness.count - 2, want > Self.softness[k + 1] { k += 1 }
                    let t = (want - Self.softness[k]) / (Self.softness[k + 1] - Self.softness[k]), share = dx / (dx + dy), away = Self.ease(far / reach)
                    let p = qx < x ? left : right, q = py < y ? top : bottom
                    @inline(__always) func rim(_ c: Int) -> Float {
                        var a: Float = 0, z: Float = 0
                        if share > 0 { a = (p[k][iy * 3 + c] * (1 - fy) + p[k][iy * 3 + 3 + c] * fy) * (1 - t) + (p[k + 1][iy * 3 + c] * (1 - fy) + p[k + 1][iy * 3 + 3 + c] * fy) * t }
                        if share < 1 { z = (q[k][ix * 3 + c] * (1 - fx) + q[k][ix * 3 + 3 + c] * fx) * (1 - t) + (q[k + 1][ix * 3 + c] * (1 - fx) + q[k + 1][ix * 3 + 3 + c] * fx) * t }
                        return a * share + z * (1 - share)
                    }
                    r = rim(0) * (1 - away) + r * away; g = rim(1) * (1 - away) + g * away; e = rim(2) * (1 - away) + e * away
                    let sx = dx / (across && qx > x ? near : wide), sy = dy / (!across && py > y ? near : wide); ready = Self.ease((sx * sx + sy * sy).squareRoot())
                }
                if ready > 0 {
                    let l = 0.2126 * Self.linear[Int(min(255, r))] + 0.7152 * Self.linear[Int(min(255, g))] + 0.0722 * Self.linear[Int(min(255, e))]
                    if light {
                        if l < 0.32 { let a = powf(l, 1 / 2.2), t = (0.596 - a) / (1 - a) * ready; r += (255 - r) * t; g += (255 - g) * t; e += (255 - e) * t }
                    } else if l > 0.125 {
                        let t = 1 - (1 - powf(0.125 / l, 1 / 2.2)) * ready, grey = (0.3 * r + 0.59 * g + 0.11 * e) * t, rich = 1 + min(0.18, 0.6 * (1 - t))
                        r = grey + (r * t - grey) * rich; g = grey + (g * t - grey) * rich; e = grey + (e * t - grey) * rich
                    }
                }
                seed = seed &* 1664525 &+ 1013904223; let grain = Float(seed >> 16) / 65536   // rounds up or down by chance, against bands of colour
                px[at] = UInt8(min(255, max(0, r + grain))); px[at + 1] = UInt8(min(255, max(0, g + grain))); px[at + 2] = UInt8(min(255, max(0, e + grain)))
            }
        }
        return px
    }

    private static let blur = 32
    /// The whole cover, 32 × 32 and so soft that no shape or letter is left.
    private func blurred() -> [Float] {
        let m = Self.blur; var s = [Float](repeating: 0, count: m * m * 3)
        for j in 0..<m { for i in 0..<m {
            let x0 = i * cw / m, x1 = max(x0 + 1, (i + 1) * cw / m), y0 = j * ch / m, y1 = max(y0 + 1, (j + 1) * ch / m); var t: (Float, Float, Float) = (0, 0, 0)
            for b in y0..<y1 { for a in x0..<x1 { let o = (b * cw + a) * 4; t.0 += Float(cover[o]); t.1 += Float(cover[o + 1]); t.2 += Float(cover[o + 2]) } }
            let n = Float((x1 - x0) * (y1 - y0)), o = (j * m + i) * 3; s[o] = t.0 / n; s[o + 1] = t.1 / n; s[o + 2] = t.2 / n
        } }
        for _ in 0..<2 {   // along the rows, then turned over and once more
            var o = s
            for j in 0..<m { let row = Self.soften(Array(s[j * m * 3 ..< (j + 1) * m * 3]), m, 3.6); for i in 0..<m { for c in 0..<3 { o[(i * m + j) * 3 + c] = row[i * 3 + c] } } }
            s = o
        }
        return s
    }
    private static func soften(_ s: [Float], _ count: Int, _ sigma: Float) -> [Float] {
        if sigma == 0 { return s }
        let r = Int((sigma * 3).rounded(.up)); var k = (0...2 * r).map { expf(-Float(($0 - r) * ($0 - r)) / (2 * sigma * sigma)) }; let sum = k.reduce(0, +); k = k.map { $0 / sum }
        var o = [Float](repeating: 0, count: s.count)
        for i in 0..<count { for j in -r...r { let m = min(max(i + j, 0), count - 1) * 3, f = k[j + r]; for c in 0..<3 { o[i * 3 + c] += s[m + c] * f } } }
        return o
    }
}
