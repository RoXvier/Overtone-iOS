import Foundation

/// What surrounds a cover in the immersive style. The colours of its outermost rim are carried straight outwards: right at the edge they equal the cover,
/// and the farther out, the softer they get along the edge. So there is no line where the cover ends, and nothing on it shows up a second time.
enum Halo {
    private static let softness: [Float] = [0, 0.8, 2, 4, 7, 12, 18, 26]
    /// `px` is an n × n picture, four bytes each, with the cover at x0 ..< x1, y0 ..< y1. Everything around it gets filled.
    static func spread(_ px: inout [UInt8], n: Int, x0: Int, y0: Int, x1: Int, y1: Int) {
        guard x0 >= 0, y0 >= 0, x1 <= n, y1 <= n, x1 - x0 > 1, y1 - y0 > 1, px.count >= n * n * 4 else { return }
        let w = x1 - x0, h = y1 - y0
        func strip(_ count: Int, _ at: (Int) -> Int) -> [[Float]] {
            var s = [Float](repeating: 0, count: count * 3)
            for i in 0..<count { let o = at(i) * 4; for c in 0..<3 { s[i * 3 + c] = Float(px[o + c]) } }
            return softness.map { soften(s, count, $0) }
        }
        let left = strip(h) { (y0 + $0) * n + x0 }, right = strip(h) { (y0 + $0) * n + x1 - 1 }, top = strip(w) { y0 * n + x0 + $0 }, bottom = strip(w) { (y1 - 1) * n + x0 + $0 }
        var seed: UInt32 = 1
        for y in 0..<n {
            let dy = max(y0 - y, y - (y1 - 1), 0), cy = min(max(y - y0, 0), h - 1)
            for x in 0..<n {
                let dx = max(x0 - x, x - (x1 - 1), 0); if dx == 0, dy == 0 { continue }
                let cx = min(max(x - x0, 0), w - 1), a = x < x0 ? left : right, b = y < y0 ? top : bottom
                let want = min(Float(dx * dx + dy * dy).squareRoot() * 0.55, softness.last!)
                var k = 0; while k < softness.count - 2, want > softness[k + 1] { k += 1 }
                let t = (want - softness[k]) / (softness[k + 1] - softness[k]), side = Float(dx) / Float(dx + dy)
                seed = seed &* 1664525 &+ 1013904223; let grain = Float(seed >> 16) / 65536   // rounds up or down by chance, against bands of colour
                for c in 0..<3 {
                    let p = a[k][cy * 3 + c] * (1 - t) + a[k + 1][cy * 3 + c] * t, q = b[k][cx * 3 + c] * (1 - t) + b[k + 1][cx * 3 + c] * t
                    px[(y * n + x) * 4 + c] = UInt8(min(255, max(0, p * side + q * (1 - side) + grain)))
                }
                px[(y * n + x) * 4 + 3] = 255
            }
        }
    }
    private static func soften(_ s: [Float], _ count: Int, _ sigma: Float) -> [Float] {
        if sigma == 0 { return s }
        let r = Int((sigma * 3).rounded(.up)); var k = (0...2 * r).map { expf(-Float(($0 - r) * ($0 - r)) / (2 * sigma * sigma)) }; let sum = k.reduce(0, +); k = k.map { $0 / sum }
        var o = [Float](repeating: 0, count: s.count)
        for i in 0..<count { for j in -r...r { let m = min(max(i + j, 0), count - 1) * 3, f = k[j + r]; for c in 0..<3 { o[i * 3 + c] += s[m + c] * f } } }
        return o
    }
}
