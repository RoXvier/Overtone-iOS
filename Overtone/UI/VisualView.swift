import SwiftUI
import Accelerate

/// What the player can draw while it plays.
enum Visual: String, CaseIterable, Identifiable {
    case bars, waterfall, scope, meters
    var id: String { rawValue }
    var icon: String { switch self { case .bars: return "chart.bar.fill"; case .waterfall: return "square.stack.3d.down.right.fill"; case .scope: return "waveform.path"; case .meters: return "gauge.with.needle.fill" } }
}

struct VisualView: View {
    let ink: Color, light: Bool; @AppStorage("visual") private var kind = Visual.bars
    var body: some View {
        VStack(spacing: 12) {
            Group { switch kind { case .bars: SpectrumView(ink: ink); case .waterfall: WaterfallView(ink: ink, light: light); case .scope: ScopeView(ink: ink); case .meters: MetersView(ink: ink) } }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 2) {
                ForEach(Visual.allCases) { v in
                    Button { withAnimation(.smooth(duration: 0.25)) { kind = v } } label: { Image(systemName: v.icon).font(.subheadline.weight(.semibold)).frame(width: 52, height: 36).background { if v == kind { Capsule().fill(ink.opacity(0.18)) } }.opacity(v == kind ? 1 : 0.62).contentShape(Rectangle()) }
                        .buttonStyle(.plain).frame(minHeight: 44).accessibilityLabel(L("visual_" + v.rawValue)).accessibilityAddTraits(v == kind ? .isSelected : [])
                }
            }.dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
    }
}

/// Turns the newest samples into levels per frequency.
final class Fourier {
    let n = 4096; private let setup = vDSP_DFT_zop_CreateSetup(nil, 4096, .FORWARD)!; private var win = [Float](repeating: 0, count: 4096), zero = [Float](repeating: 0, count: 4096), x = [Float](repeating: 0, count: 4096)
    private(set) var l = [Float](repeating: 0, count: 4096), r = [Float](repeating: 0, count: 4096); private var re = [Float](repeating: 0, count: 4096), im = [Float](repeating: 0, count: 4096)
    init() { vDSP_hann_window(&win, 4096, Int32(vDSP_HANN_NORM)) }
    deinit { vDSP_DFT_DestroySetup(setup) }
    /// Decibels in `rows` bands from 30 Hz up to 20 kHz, spaced the way we hear.
    func levels(_ p: OpaquePointer, rows: Int) -> [Float] {
        let rate = Float(ot_player_tap(p, &l, &r, Int32(n))); guard rate > 0 else { return [Float](repeating: -120, count: rows) }
        for i in 0..<n { x[i] = (l[i] + r[i]) * 0.5 * win[i] }; vDSP_DFT_Execute(setup, x, zero, &re, &im)
        let lo: Float = 30, hi = min(20000, rate * 0.49), k = Float(n) / rate
        return (0..<rows).map { b in
            let a = lo * powf(hi / lo, Float(b) / Float(rows)) * k, z = lo * powf(hi / lo, Float(b + 1) / Float(rows)) * k; var m: Float = 0
            if z - a < 1 { let i = min(n / 2 - 2, Int(a)), t = a - Float(i); func p(_ j: Int) -> Float { re[j] * re[j] + im[j] * im[j] }; m = p(i) * (1 - t) + p(i + 1) * t } else { for i in Int(a)...min(n / 2 - 1, Int(z)) { m = max(m, re[i] * re[i] + im[i] * im[i]) } }
            return 10 * log10f(max(1e-12, m / Float(n * n) * 4))
        }
    }
}

/// The spectrum over time: low notes at the bottom, now at the right edge.
struct WaterfallView: View {
    let ink: Color, light: Bool; @Environment(Player.self) private var player; @State private var w = Store()
    final class Store {
        static let columns = 240, rows = 144; private let f = Fourier(); private var px = [UInt8](repeating: 0, count: 240 * 144 * 4); private(set) var image: CGImage? = nil; private var last = Date.distantPast
        func step(_ p: OpaquePointer, _ now: Date, active: Bool, light: Bool) {
            guard active || image == nil, now.timeIntervalSince(last) > 1 / 32 else { return }; last = now
            let c = Self.columns, h = Self.rows, v = active ? f.levels(p, rows: h) : [Float](repeating: -120, count: h), full: Float = light ? 13 : 255
            px.withUnsafeMutableBufferPointer { b in
                memmove(b.baseAddress!, b.baseAddress! + 4, b.count - 4)
                for y in 0..<h { let tilt = Float(y) / Float(h) * 14, a = min(1, max(0, (v[y] + 78 + tilt) / 66)), s = a * a * (3 - 2 * a), i = ((h - 1 - y) * c + c - 1) * 4, q = UInt8(full * s); b[i] = q; b[i + 1] = q; b[i + 2] = q; b[i + 3] = UInt8(255 * s) }
            }
            image = CGImage(width: c, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: c * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !player.isPlaying)) { t in
            Canvas { c, s in
                w.step(player.output.player, t.date, active: player.state == .playing, light: light); let left: CGFloat = 34
                if let i = w.image { c.draw(Image(decorative: i, scale: 1).interpolation(.medium), in: CGRect(x: left, y: 0, width: s.width - left, height: s.height)) }
                for (hz, name) in [(100.0, "100"), (1000, "1k"), (10000, "10k")] { let y = s.height * (1 - log(hz / 30) / log(20000 / 30)); c.draw(Text(name).font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(ink.opacity(0.7)), at: CGPoint(x: left - 8, y: y), anchor: .trailing) }
            }
        }.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).accessibilityLabel(L("visual_waterfall"))
    }
}

/// The waveform itself, held still by starting every picture where it crosses zero upwards. Left above, right below.
struct ScopeView: View {
    let ink: Color; @Environment(Player.self) private var player; @State private var m = Store()
    final class Store {
        var l = [Float](repeating: 0, count: 8192), r = [Float](repeating: 0, count: 8192), zoom: Float = 1, from = 0, span = 1024
        func step(_ p: OpaquePointer, active: Bool) {
            guard active else { return }; let rate = Int(ot_player_tap(p, &l, &r, 8192)); span = min(4096, max(256, rate * 22 / 1000)); from = 0; var best: Float = -1; let end = 8192 - span - 1
            // the strongest rising edge of a gently smoothed copy: the same spot of the wave each time
            var low: Float = 0; for i in 1..<end { let v = (l[i] + r[i]) * 0.5, was = low; low += (v - low) * 0.12; if was < 0, low >= 0 { let e = low - was; if e > best * 1.02 { best = e; from = i } } }
            var top: Float = 0.02; for i in from..<(from + span) { top = max(top, abs(l[i]), abs(r[i])) }; let want = min(8, 0.92 / top); zoom += (want - zoom) * (want < zoom ? 0.5 : 0.04)
        }
    }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !player.isPlaying)) { t in
            Canvas { c, s in
                _ = t.date; m.step(player.output.player, active: player.state == .playing)
                for (k, d) in [m.l, m.r].enumerated() {
                    let mid = s.height * (k == 0 ? 0.25 : 0.75), a = s.height * 0.235; var p = Path(); let n = min(m.span, max(2, Int(s.width * 2)))
                    for i in 0..<n { let v = d[m.from + i * m.span / n] * m.zoom, q = CGPoint(x: s.width * CGFloat(i) / CGFloat(n - 1), y: mid - CGFloat(max(-1, min(1, v))) * a); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } }
                    c.fill(Path(CGRect(x: 0, y: mid - 0.5, width: s.width, height: 1)), with: .color(ink.opacity(0.22)))
                    c.stroke(p, with: .color(ink.opacity(0.22)), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)); c.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
        }.accessibilityLabel(L("visual_scope"))
    }
}

/// Two needles with the slow swing of the real thing: 0 VU is -18 dBFS, 99 % of the way in 0.3 s.
struct MetersView: View {
    let ink: Color; @Environment(Player.self) private var player; @State private var m = Store(); @State private var rest = false
    final class Store {
        var l = [Float](repeating: 0, count: 8192), r = [Float](repeating: 0, count: 8192), needle = [0.0, 0.0], hot = [Date.distantPast, .distantPast], last = Date()
        func step(_ p: OpaquePointer, _ now: Date, active: Bool) {
            let dt = min(0.1, max(0, now.timeIntervalSince(last))); last = now; let rate = Double(ot_player_tap(p, &l, &r, 8192)), n = min(8192, max(64, Int(rate * max(dt, 1 / 60))))
            for k in 0..<2 { var ms: Float = 0, top: Float = 0; (k == 0 ? l : r).withUnsafeBufferPointer { b in vDSP_measqv(b.baseAddress! + 8192 - n, 1, &ms, vDSP_Length(n)); vDSP_maxmgv(b.baseAddress! + 8192 - n, 1, &top, vDSP_Length(n)) }
                let vu = active ? sqrt(Double(ms) * 2) * pow(10, 18.0 / 20) : 0; needle[k] += (vu - needle[k]) * (1 - exp(-dt / 0.065)); if active, top > 0.985 { hot[k] = now } }
        }
    }
    /// Where a level sits on the scale: 0 at the left stop, 1 at +3 VU.
    static func place(_ amplitude: Double) -> Double { min(1.06, amplitude / pow(10, 3.0 / 20)) }
    static let marks: [(Double, String)] = [(-20, "20"), (-10, "10"), (-7, "7"), (-5, "5"), (-3, "3"), (-2, ""), (-1, "1"), (0, "0"), (1, ""), (2, ""), (3, "+3")]
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: rest)) { t in
            Canvas { c, s in
                m.step(player.output.player, t.date, active: player.state == .playing); let gap: CGFloat = 14, side = min((s.width - gap) / 2, s.height / 0.52), stack = min(s.width, (s.height - gap) / 2 / 0.52), across = side > stack
                let box = CGSize(width: max(side, stack), height: max(side, stack) * 0.52)   // side by side or one above the other, whichever is larger
                for k in 0..<2 {
                    let o = across ? CGPoint(x: s.width / 2 + (k == 0 ? -box.width - gap / 2 : gap / 2), y: (s.height - box.height) / 2) : CGPoint(x: (s.width - box.width) / 2, y: s.height / 2 + (k == 0 ? -box.height - gap / 2 : gap / 2))
                    c.drawLayer { d in draw(&d, CGRect(origin: o, size: box), Self.place(m.needle[k]), k == 0 ? "L" : "R", t.date.timeIntervalSince(m.hot[k]) < 0.8) }
                }
            }
        }.accessibilityLabel(L("visual_meters")).task(id: player.isPlaying) { if !player.isPlaying { try? await Task.sleep(for: .seconds(1.2)); if !Task.isCancelled { rest = true } } else { rest = false } }
    }
    private func draw(_ c: inout GraphicsContext, _ b: CGRect, _ v: Double, _ name: String, _ hot: Bool) {
        let half = 47.0 * Double.pi / 180, size = max(9, min(17, b.width * 0.05)), out = 10 + size * 0.8   // the numbers sit this far outside the scale
        let r = (b.width / 2 - 10 - size * 0.9) / CGFloat(sin(half)) - out, pivot = CGPoint(x: b.midX, y: b.minY + 9 + size * 0.6 + out + r)   // below the lower edge, as in the real thing
        func at(_ p: Double, _ q: CGFloat) -> CGPoint { let a = (p * 2 - 1) * half; return CGPoint(x: pivot.x + q * CGFloat(sin(a)), y: pivot.y - q * CGFloat(cos(a))) }
        func arc(_ a: Double, _ z: Double) -> Path { Path { p in p.addArc(center: pivot, radius: r, startAngle: .radians((a * 2 - 1) * half - .pi / 2), endAngle: .radians((z * 2 - 1) * half - .pi / 2), clockwise: false) } }
        let zero = Self.place(1); c.fill(Path(roundedRect: b, cornerRadius: 22, style: .continuous), with: .color(ink.opacity(0.08)))
        c.clip(to: Path(roundedRect: b, cornerRadius: 22, style: .continuous))
        c.stroke(arc(0, zero), with: .color(ink), style: StrokeStyle(lineWidth: 2)); c.stroke(arc(zero, 1), with: .color(.signal), style: StrokeStyle(lineWidth: 6))
        let f = Font.system(size: size, weight: .semibold).monospacedDigit()
        for (db, text) in Self.marks { let p = Self.place(pow(10, db / 20)), red = db > 0; var l = Path(); l.move(to: at(p, r)); l.addLine(to: at(p, r + (text.isEmpty ? 5 : 9))); c.stroke(l, with: .color(red ? .signal : ink), lineWidth: 2); if !text.isEmpty { c.draw(Text(text).font(f).foregroundStyle(red ? Color.signal : ink), at: at(p, r + out)) } }
        let low = b.maxY - size - 5; c.draw(Text("VU").font(.system(size: size * 1.25, weight: .semibold).width(.expanded)).foregroundStyle(ink.opacity(0.75)), at: CGPoint(x: b.midX, y: (pivot.y - r * CGFloat(cos(half)) + b.maxY) / 2)); c.draw(Text(name).font(f).foregroundStyle(ink.opacity(0.75)), at: CGPoint(x: b.minX + 20, y: low))
        c.fill(Path(ellipseIn: CGRect(x: b.maxX - 25, y: low - 5, width: 10, height: 10)), with: .color(hot ? .signal : ink.opacity(0.2)))
        var n = Path(); n.move(to: at(v, 0)); n.addLine(to: at(v, r + 3)); c.stroke(n, with: .color(ink), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
    }
}
