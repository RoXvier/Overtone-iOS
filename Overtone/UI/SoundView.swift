import SwiftUI
import UniformTypeIdentifiers

struct SoundView: View {
    var sheet = false
    @Environment(Settings.self) private var settings; @Environment(Player.self) private var player; @Environment(Router.self) private var router; @Environment(\.dismiss) private var dismiss
    @State private var pick: Int? = nil; @State private var importing: Import? = nil; @State private var saving = false; @State private var name = ""
    private enum Import { case eq, impulse }
    var body: some View {
        @Bindable var s = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Button { router.sheet = .output } label: { PathStrip().padding(18) }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .rect(cornerRadius: 28))
                card { Toggle(isOn: $s.bitPerfect) { title(L("bypass"), L("bypass_short")) }.tint(Color.signal) }
                VStack(alignment: .leading, spacing: 14) {
                    HStack { Text(L("equalizer")).font(.title2.weight(.semibold)); Spacer(); Toggle(L("equalizer"), isOn: $s.sound.enabled).labelsHidden().fixedSize().tint(Color.signal).padding(.trailing, 4) }
                    EQGraph(bands: $s.sound.bands, pick: $pick, on: settings.sound.enabled).frame(height: 210)
                    HStack { Text(L("preamp_db", settings.sound.effectivePreamp)).font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(Color.quiet); Spacer(); if let i = pick, settings.sound.bands.indices.contains(i) { let b = settings.sound.bands[i]; Text("\(hz(b.freq)) · \(String(format: "%+.1f dB", b.gain)) · Q \(String(format: "%.2f", b.q))").font(.footnote.weight(.semibold).monospacedDigit()) } }
                    if let i = pick, settings.sound.bands.indices.contains(i) { BandEditor(band: $s.sound.bands[i]) { settings.sound.bands.remove(at: i); pick = nil } }
                    presets
                }.padding(18).panel().opacity(settings.bitPerfect ? 0.45 : 1).disabled(settings.bitPerfect)
                VStack(spacing: 0) {
                    line { Toggle(isOn: $s.sound.crossfeed) { title(L("crossfeed"), L("crossfeed_text")) } }
                    if settings.sound.crossfeed { slider(L("amount"), Binding(get: { 13 - settings.sound.crossfeedDB }, set: { settings.sound.crossfeedDB = 13 - $0 }), 1...12, "") }
                    line { HStack { title(L("impulse"), settings.sound.impulse ?? L("impulse_text")); Spacer(); if settings.sound.impulse != nil { Button(L("remove")) { settings.sound.impulse = nil } } else { Button(L("choose")) { importing = .impulse } } } }
                    slider(L("balance"), $s.sound.balance, -1...1, settings.sound.balance == 0 ? L("centre") : String(format: "%@ %.0f%%", settings.sound.balance < 0 ? L("left") : L("right"), abs(settings.sound.balance) * 100))
                    slider(L("stereo_width"), $s.sound.width, 0...2, String(format: "%.0f%%", settings.sound.width * 100))
                    line { Toggle(isOn: $s.sound.limiter) { title(L("limiter"), L("limiter_text")) } }
                    line { Toggle(isOn: $s.usePerDevice) { title(L("per_device"), player.output.route.name) } }
                }.padding(.horizontal, 18).padding(.vertical, 6).panel().opacity(settings.bitPerfect ? 0.45 : 1).disabled(settings.bitPerfect)
                VStack(spacing: 0) {
                    line { HStack { title(L("loudness"), L("loudness_text")); Spacer(minLength: 8); Picker(L("loudness"), selection: $s.loudness) { ForEach(LoudnessMode.allCases, id: \.self) { Text(L("loudness_" + $0.rawValue)).tag($0) } }.labelsHidden().fixedSize().tint(.primary) } }
                    line { VStack(alignment: .leading, spacing: 6) { HStack { Text(L("crossfade")); Spacer(); Text(settings.crossfade == 0 ? L("gapless") : String(format: "%.0f s", settings.crossfade)).foregroundStyle(Color.quiet).monospacedDigit() }; Slider(value: $s.crossfade, in: 0...12, step: 1).tint(.primary).accessibilityLabel(L("crossfade")) } }
                    line { HStack { Text(L("speed")); Spacer(); Menu(times(settings.speed)) { SpeedPicker() }.tint(.primary) } }
                }.font(.body.weight(.medium)).padding(.horizontal, 18).padding(.vertical, 6).panel().opacity(settings.bitPerfect ? 0.45 : 1).disabled(settings.bitPerfect)
            }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background { Ambience() }.navigationTitle(L("sound")).toolbarTitleDisplayMode(sheet ? .inline : .inlineLarge)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Menu(L("more"), systemImage: "ellipsis") {
                Button(L("import_eq"), systemImage: "square.and.arrow.down") { importing = .eq }
                Button(L("save_preset"), systemImage: "plus") { name = ""; saving = true }
                Button(L("add_band"), systemImage: "plus.circle") { settings.sound.bands.append(EQBand(freq: 1000, q: 1)); pick = settings.sound.bands.count - 1 }.disabled(settings.sound.bands.count >= Int(OT_MAX_BANDS))
                Toggle(L("auto_preamp"), isOn: $s.sound.autoPreamp)
                Button(L("reset"), systemImage: "arrow.counterclockwise", role: .destructive) { settings.sound = SoundSettings(); pick = nil }
            } }
            if sheet { ToolbarItem(placement: .confirmationAction) { Button(L("done"), systemImage: "checkmark") { dismiss() } } }
        }
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { DispatchQueue.main.async { importing = nil } } }), allowedContentTypes: importing == .impulse ? [.audio] : [.text, .plainText, .item]) { r in
            let kind = importing; guard case .success(let u) = r else { return }; let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
            if kind == .impulse { let d = Paths.impulses.appendingPathComponent(u.lastPathComponent); try? FileManager.default.removeItem(at: d); do { try FileManager.default.copyItem(at: u, to: d); settings.sound.impulse = u.lastPathComponent; settings.sound.enabled = true } catch { player.message = error.localizedDescription } }
            else if let d = try? Data(contentsOf: u), let p = Settings.parseEQ(CueSheet.decode(d), name: u.deletingPathExtension().lastPathComponent) { settings.presets.append(p); apply(p) } else { player.message = L("err_eq") }
        }
        .alert(L("save_preset"), isPresented: $saving) { TextField(L("name"), text: $name); Button(L("save")) { settings.presets.append(SoundPreset(name: name.isEmpty ? L("my_preset") : name, preamp: settings.sound.preamp, bands: settings.sound.bands)); settings.sound.presetID = settings.presets.last?.id }; Button(L("cancel"), role: .cancel) {} }
    }
    private func apply(_ p: SoundPreset) { var x = settings.sound; x.bands = p.bands; x.autoPreamp = p.builtIn != nil || p.preamp == 0; x.preamp = p.builtIn != nil ? 0 : p.preamp; x.presetID = p.id; x.enabled = true; settings.sound = x; pick = nil }
    private var presets: some View {
        ScrollView(.horizontal) { HStack(spacing: 8) { ForEach(Settings.builtIn + settings.presets) { p in
            let on = settings.sound.bands.map { [$0.freq, $0.gain, $0.q] } == p.bands.map { [$0.freq, $0.gain, $0.q] } && settings.sound.enabled
            Button { apply(p) } label: { Text(p.title).font(.subheadline.weight(.semibold)).padding(.horizontal, 18).frame(height: 44).background(on ? Color.primary : Color.primary.opacity(0.08), in: Capsule()).foregroundStyle(on ? Color.ground : Color.primary) }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                .contextMenu { if p.builtIn == nil { Button(L("delete"), systemImage: "trash", role: .destructive) { settings.presets.removeAll { $0.id == p.id } } } }
        } } }.scrollIndicators(.hidden).clipShape(Capsule())
    }
    private func title(_ a: String, _ b: String) -> some View { VStack(alignment: .leading, spacing: 2) { Text(a).font(.body.weight(.medium)); if !b.isEmpty { Text(b).font(.footnote).foregroundStyle(Color.quiet) } } }
    private func card<V: View>(@ViewBuilder _ v: () -> V) -> some View { v().padding(.horizontal, 18).padding(.vertical, 13).panel() }
    private func line<V: View>(@ViewBuilder _ v: () -> V) -> some View { v().tint(Color.signal).padding(.vertical, 12).frame(minHeight: 54) }
    private func slider(_ t: String, _ v: Binding<Float>, _ r: ClosedRange<Float>, _ x: String) -> some View { line { VStack(alignment: .leading, spacing: 6) { HStack { Text(t).font(.body.weight(.medium)); Spacer(); Text(x).foregroundStyle(Color.quiet).monospacedDigit() }; Slider(value: v, in: r).tint(.primary).accessibilityLabel(t).accessibilityValue(x) } } }
}
func hz(_ f: Float) -> String { f >= 1000 ? String(format: f >= 10000 ? "%.0f kHz" : "%.4g kHz", (f / 1000 * 100).rounded() / 100) : String(format: "%.0f Hz", f) }

struct PathStrip: View {
    @Environment(Player.self) private var player
    var body: some View {
        let p = player.path, c = p.direct ? Color.signal : Color.primary
        VStack(spacing: 10) {
            HStack(spacing: 8) { dot(.signal); c.opacity(0.4).frame(height: 2); dot(p.direct ? Color.quiet : .primary); c.opacity(0.4).frame(height: 2); dot(.signal) }.accessibilityHidden(true)
            HStack(alignment: .top) {
                item(p.source.isEmpty ? "–" : p.source, L("path_source"), .leading); Spacer(); item(p.process.isEmpty ? "–" : p.short, L("path_process"), .center); Spacer(); item(p.output.isEmpty ? "–" : p.output, p.device.isEmpty ? L("output") : p.device, .trailing)
            }
        }.contentShape(Rectangle()).accessibilityElement(children: .combine).accessibilityHint(L("output"))
    }
    private func dot(_ c: Color) -> some View { Circle().fill(c).frame(width: 12, height: 12) }
    private func item(_ a: String, _ b: String, _ h: HorizontalAlignment) -> some View { VStack(alignment: h, spacing: 2) { Text(a).font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7); Text(b).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1) }.frame(maxWidth: .infinity, alignment: h == .leading ? .leading : h == .center ? .center : .trailing) }
}

struct EQGraph: View {
    @Binding var bands: [EQBand]; @Binding var pick: Int?; let on: Bool
    private let lo: Float = 20, hi: Float = 20000, top: Float = 15
    @State private var grabbed: Int? = nil
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height - 20, mid = h / 2
            let c = SoundSettings(bands: bands).cBands
            let curve = Path { p in for i in 0...160 { let f = lo * powf(hi / lo, Float(i) / 160), v = CGFloat(ot_eq_response_db(c, Int32(c.count), f, 96000)), pt = CGPoint(x: w * CGFloat(i) / 160, y: min(h, max(0, mid - v / CGFloat(top) * mid))); if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) } } }
            ZStack(alignment: .topLeading) {
                Path { p in for d in [-10, -5, 5, 10] { let y = mid - CGFloat(d) / CGFloat(top) * mid; p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y)) } }.stroke(Color.hair)
                Path { p in p.move(to: CGPoint(x: 0, y: mid)); p.addLine(to: CGPoint(x: w, y: mid)) }.stroke(Color.quiet.opacity(0.6))
                Path { p in p.addPath(curve); p.addLine(to: CGPoint(x: w, y: mid)); p.addLine(to: CGPoint(x: 0, y: mid)); p.closeSubpath() }.fill(Color.signal.opacity(on ? 0.2 : 0.06))
                curve.stroke(on ? Color.signal : Color.quiet, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                ForEach(Array(bands.enumerated()), id: \.element.id) { i, b in Circle().fill(pick == i ? Color.primary : Color.ground).stroke(Color.primary, lineWidth: 2.5).frame(width: pick == i ? 18 : 14, height: pick == i ? 18 : 14).position(point(b, w, mid)).opacity(b.on ? 1 : 0.35) }
                ForEach([(Float(50), "50"), (200, "200"), (1000, "1k"), (5000, "5k"), (15000, "15k")], id: \.1) { f, s in Text(s).font(.caption.weight(.medium)).foregroundStyle(Color.quiet).position(x: x(f, w), y: h + 12) }
            }.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    if grabbed == nil { grabbed = bands.indices.min { d(point(bands[$0], w, mid), v.startLocation) < d(point(bands[$1], w, mid), v.startLocation) }; pick = grabbed }
                    guard let i = grabbed, bands.indices.contains(i), abs(v.translation.width) + abs(v.translation.height) > 3 else { return }
                    var b = bands[i]; b.gain = (min(top, max(-top, Float((mid - v.location.y) / mid) * top)) * 10).rounded() / 10; b.freq = min(hi, max(lo, lo * powf(hi / lo, Float(v.location.x / w)))).rounded(); if b.type == 3 || b.type == 4 || b.type == 5 { b.gain = 0 }; bands[i] = b
                }.onEnded { _ in grabbed = nil })
        }.accessibilityElement(children: .ignore).accessibilityLabel(L("eq_curve")).accessibilityValue(bands.filter { $0.gain != 0 }.map { "\(hz($0.freq)) \(String(format: "%+.1f", $0.gain))" }.joined(separator: ", "))
    }
    private func x(_ f: Float, _ w: CGFloat) -> CGFloat { w * CGFloat(log(f / lo) / log(hi / lo)) }
    private func point(_ b: EQBand, _ w: CGFloat, _ mid: CGFloat) -> CGPoint { CGPoint(x: x(b.freq, w), y: mid - CGFloat(b.gain / top) * mid) }
    private func d(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, (a.y - b.y) * 0.35) }
}
struct BandEditor: View {
    @Binding var band: EQBand; let remove: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            HStack { Picker(L("filter_type"), selection: $band.type) { ForEach(0..<6, id: \.self) { Text(L("filter_\($0)")).tag(Int32($0)) } }.labelsHidden().tint(.primary); Spacer(); Toggle(L("on"), isOn: $band.on).labelsHidden().tint(Color.signal); Button(L("delete"), systemImage: "trash", action: remove).labelStyle(.iconOnly).frame(width: 44, height: 44) }
            row(L("frequency"), Binding(get: { log10(band.freq) }, set: { band.freq = pow(10, $0).rounded() }), log10(20)...log10(20000), hz(band.freq))
            if band.type < 3 { row(L("gain"), $band.gain, -15...15, String(format: "%+.1f dB", band.gain)) }
            row("Q", Binding(get: { log10(band.q) }, set: { band.q = pow(10, $0) }), log10(0.1)...log10(12), String(format: "%.2f", band.q))
        }.padding(14).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
    private func row(_ t: String, _ v: Binding<Float>, _ r: ClosedRange<Float>, _ s: String) -> some View { HStack { Text(t).font(.subheadline).frame(width: 74, alignment: .leading); Slider(value: v, in: r).tint(.primary).accessibilityLabel(t).accessibilityValue(s); Text(s).font(.footnote.monospacedDigit()).foregroundStyle(Color.quiet).frame(width: 74, alignment: .trailing) } }
}
