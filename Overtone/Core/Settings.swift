import Foundation
import Observation

struct EQBand: Codable, Hashable, Identifiable { var id = UUID(); var type: Int32 = 0; var on = true; var freq: Float = 1000; var gain: Float = 0; var q: Float = 1 }
struct SoundPreset: Codable, Hashable, Identifiable {
    var id = UUID(); var name: String; var preamp: Float = 0; var bands: [EQBand] = []
    var builtIn: String? = nil
    var title: String { builtIn.map { L($0) } ?? name }
}
struct SoundSettings: Codable, Equatable {
    var enabled = false
    var autoPreamp = true
    var preamp: Float = 0
    var bands: [EQBand] = SoundSettings.flat
    var presetID: UUID? = nil
    var crossfeed = false, crossfeedHz: Float = 700, crossfeedDB: Float = 6
    var balance: Float = 0, width: Float = 1
    var limiter = true
    var impulse: String? = nil          // file name inside Impulses
    static let flat: [EQBand] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].map { EQBand(freq: $0, q: 1.41) }

    var maxBoost: Float {
        let b = cBands; guard !b.isEmpty else { return 0 }
        var top: Float = 0, f: Float = 20; while f < 20000 { top = max(top, ot_eq_response_db(b, Int32(b.count), f, 48000)); f *= 1.06 }; return top
    }
    var cBands: [OTBand] { bands.prefix(Int(OT_MAX_BANDS)).map { OTBand(type: $0.type, on: $0.on, freq: $0.freq, gain: $0.gain, q: $0.q) } }
    var effectivePreamp: Float { autoPreamp ? -max(0, maxBoost) + preamp : preamp }
    var touchesSignal: Bool { enabled && (crossfeed || balance != 0 || width != 1 || impulse != nil || effectivePreamp != 0 || bands.contains { $0.on && $0.gain != 0 }) }
    var params: OTDSPParams {
        var p = OTDSPParams(); p.enabled = enabled; p.preamp_db = effectivePreamp; let b = cBands; p.band_count = Int32(b.count)
        withUnsafeMutableBytes(of: &p.bands) { raw in let d = raw.bindMemory(to: OTBand.self); for (i, x) in b.enumerated() { d[i] = x } }
        p.crossfeed = crossfeed; p.crossfeed_hz = crossfeedHz; p.crossfeed_db = crossfeedDB; p.balance = balance; p.width = width; p.limiter = limiter; p.convolver = impulse != nil
        return p
    }
}

enum LoudnessMode: String, Codable, CaseIterable { case off, track, album, auto }

@MainActor @Observable final class Settings {
    static let shared = Settings()
    private struct Stored: Codable {
        var sound = SoundSettings(), presets: [SoundPreset] = [], perDevice: [String: SoundSettings] = [:], usePerDevice = true
        var bitPerfect = false, dop = false, dsdRate = 176400, pcmDSD = 0, activity = true
        var rev = 0, loudness = LoudnessMode.off, loudnessTarget = -18.0, crossfade = 0.0, speed = 1.0
        var resumeLong = true, keepAwake = false, subtitleFormat = "", sid8580 = false, theme = 0, haptics = true
        init() {}
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = Stored()
            func g<T: Decodable>(_ k: CodingKeys, _ v: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil ?? v }
            sound = g(.sound, z.sound); presets = g(.presets, z.presets); perDevice = g(.perDevice, z.perDevice); usePerDevice = g(.usePerDevice, z.usePerDevice)
            bitPerfect = g(.bitPerfect, z.bitPerfect); dop = g(.dop, z.dop); dsdRate = g(.dsdRate, z.dsdRate); pcmDSD = g(.pcmDSD, z.pcmDSD); activity = g(.activity, z.activity)
            rev = g(.rev, 0); loudness = g(.loudness, z.loudness); if rev < 1, loudness == .auto { loudness = .off }   // on by default up to 1.1.0, which kept files with gain tags from playing untouched
            rev = 1; loudnessTarget = g(.loudnessTarget, z.loudnessTarget); crossfade = g(.crossfade, z.crossfade); speed = g(.speed, z.speed)
            resumeLong = g(.resumeLong, z.resumeLong); keepAwake = g(.keepAwake, z.keepAwake); subtitleFormat = g(.subtitleFormat, z.subtitleFormat); sid8580 = g(.sid8580, z.sid8580); theme = g(.theme, z.theme); haptics = g(.haptics, z.haptics)
        }
    }
    @ObservationIgnored private var s = Stored()
    @ObservationIgnored private var saveTask: Task<Void, Never>? = nil
    @ObservationIgnored private var loading = true

    var sound = SoundSettings() { didSet { if sound != oldValue { changed(); onSound?() } } }
    var presets: [SoundPreset] = [] { didSet { changed() } }
    var usePerDevice = true { didSet { changed() } }
    /// Passes over every effect. Without any effect the samples are untouched anyway.
    var bitPerfect = false { didSet { if bitPerfect != oldValue { changed(); onOutput?() } } }
    var dop = false { didSet { if dop != oldValue { changed(); onOutput?() } } }
    var pcmDSD = 0 { didSet { if pcmDSD != oldValue { changed(); onOutput?() } } }   // 0, or the DSD rate music is converted to: 64, 128
    var activity = true { didSet { if activity != oldValue { changed(); onActivity?() } } }
    var dsdRate = 176400 { didSet { if dsdRate != oldValue { changed(); onOutput?() } } }
    var loudness = LoudnessMode.off { didSet { if loudness != oldValue { changed(); onOutput?() } } }
    var loudnessTarget = -18.0 { didSet { changed() } }
    var crossfade = 0.0 { didSet { changed(); onSound?() } }
    var speed = 1.0 { didSet { if speed != oldValue { changed(); onSpeed?() } } }
    var resumeLong = true { didSet { changed() } }
    var keepAwake = false { didSet { changed() } }
    var subtitleFormat = "" { didSet { changed() } }
    var sid8580 = false { didSet { changed(); ot_set_sid_model(sid8580 ? 1 : 0) } }
    var theme = 0 { didSet { changed() } }
    var haptics = true { didSet { changed() } }
    @ObservationIgnored var device = ""
    @ObservationIgnored var onSound: (() -> Void)?
    @ObservationIgnored var onOutput: (() -> Void)?
    @ObservationIgnored var onActivity: (() -> Void)?
    @ObservationIgnored var onSpeed: (() -> Void)?

    private static var file: URL { Paths.support.appendingPathComponent("settings.json") }
    init() {
        if let d = try? Data(contentsOf: Self.file), let v = try? JSONDecoder().decode(Stored.self, from: d) { s = v }
        sound = s.sound; presets = s.presets; usePerDevice = s.usePerDevice; bitPerfect = s.bitPerfect; dop = s.dop; dsdRate = s.dsdRate; pcmDSD = s.pcmDSD; activity = s.activity
        loudness = s.loudness; loudnessTarget = s.loudnessTarget; crossfade = s.crossfade; speed = s.speed; resumeLong = s.resumeLong; keepAwake = s.keepAwake; subtitleFormat = s.subtitleFormat; sid8580 = s.sid8580; theme = s.theme; haptics = s.haptics
        loading = false; ot_set_sid_model(sid8580 ? 1 : 0)
    }
    private func changed() {
        guard !loading else { return }
        saveTask?.cancel(); saveTask = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { save() } }
    }
    func save() {
        s.sound = sound; s.presets = presets; s.usePerDevice = usePerDevice; s.rev = 1; s.bitPerfect = bitPerfect; s.dop = dop; s.dsdRate = dsdRate; s.pcmDSD = pcmDSD; s.activity = activity; s.loudness = loudness; s.loudnessTarget = loudnessTarget
        s.crossfade = crossfade; s.speed = speed; s.resumeLong = resumeLong; s.keepAwake = keepAwake; s.subtitleFormat = subtitleFormat; s.sid8580 = sid8580; s.theme = theme; s.haptics = haptics
        if usePerDevice, !device.isEmpty { s.perDevice[device] = sound }
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: Self.file, options: .atomic) }
    }
    /// Each output keeps its own sound: headphones, car, speaker.
    func switchDevice(_ id: String) {
        guard usePerDevice, id != device, !id.isEmpty else { return }
        if !device.isEmpty { s.perDevice[device] = sound }
        device = id
        if let v = s.perDevice[id], v != sound { sound = v }
    }

    static let builtIn: [SoundPreset] = {
        func p(_ k: String, _ g: [Float]) -> SoundPreset { SoundPreset(name: k, bands: zip(SoundSettings.flat, g).map { var b = $0; b.gain = $1; return b }, builtIn: k) }
        return [p("preset_flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), p("preset_bass", [5, 4.5, 3, 1, 0, 0, 0, 0, 0.5, 1]), p("preset_vocal", [-4, -3, -1.5, 0, 1.5, 3, 3.5, 2.5, 1, 0]),
                p("preset_night", [-7, -5, -2, 0, 1, 1.5, 1, 0, -2, -4]), p("preset_treble", [0, 0, 0, 0, 0, 0.5, 1.5, 3, 4, 4.5]), p("preset_classical", [0, 0, 0, 0, 0, 0, -1, -1.5, -1.5, -2.5]),
                p("preset_rock", [4, 3, 1.5, -0.5, -1.5, -1, 0.5, 2, 3, 3.5]), p("preset_electronic", [5, 4, 1.5, 0, -1.5, 1, 0.5, 1.5, 3, 4])]
    }()

    /// AutoEq / Equalizer APO text: "Preamp: -6.2 dB", "Filter 1: ON PK Fc 105 Hz Gain 5.5 dB Q 0.70"
    static func parseEQ(_ text: String, name: String) -> SoundPreset? {
        var p = SoundPreset(name: name), bands: [EQBand] = []
        for l in text.split(whereSeparator: \.isNewline) {
            let w = l.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == ":" }).map(String.init), u = w.map { $0.uppercased() }
            func after(_ k: String) -> Float? { u.firstIndex(of: k).flatMap { $0 + 1 < w.count ? Float(w[$0 + 1].replacingOccurrences(of: ",", with: ".")) : nil } }
            if u.first == "PREAMP" { p.preamp = w.count > 1 ? Float(w[1]) ?? 0 : 0 }
            else if u.first == "FILTER", let f = after("FC") {
                var b = EQBand(freq: f, gain: after("GAIN") ?? 0, q: after("Q") ?? 0.707); b.on = !u.contains("OFF")
                if u.contains("LSC") || u.contains("LS") || u.contains("LSQ") { b.type = 1 } else if u.contains("HSC") || u.contains("HS") || u.contains("HSQ") { b.type = 2 } else if u.contains("LP") || u.contains("LPQ") { b.type = 3 } else if u.contains("HP") || u.contains("HPQ") { b.type = 4 } else if u.contains("NO") { b.type = 5 } else if !u.contains("PK") && !u.contains("PEQ") { continue }
                bands.append(b)
            } else if u.first == "GRAPHICEQ" {
                let pts = l.drop { $0 != ":" }.dropFirst().split(separator: ";").compactMap { s -> (Float, Float)? in let q = s.split(separator: " ").compactMap { Float($0) }; return q.count == 2 ? (q[0], q[1]) : nil }
                guard pts.count > 1 else { return nil }
                bands = SoundSettings.flat.map { b in var b = b; let k = pts.firstIndex { $0.0 >= b.freq } ?? pts.count - 1; b.gain = pts[k].1; return b }
            }
        }
        guard !bands.isEmpty else { return nil }
        p.bands = Array(bands.prefix(Int(OT_MAX_BANDS))); return p
    }
}

enum Paths {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let support: URL = { let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Overtone", isDirectory: true); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    static let caches: URL = { let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Covers", isDirectory: true); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    static let impulses: URL = { let u = support.appendingPathComponent("Impulses", isDirectory: true); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    static let soundfonts: URL = { let u = support.appendingPathComponent("SoundFonts", isDirectory: true); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
}
