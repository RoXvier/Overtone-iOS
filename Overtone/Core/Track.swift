import Foundation

/// Where a playable file lives.
enum Location: Codable, Hashable, Sendable {
    case local(String)                 // path relative to Documents
    case folder(UUID, String)          // linked folder + path inside it
    case remote(UUID, String)          // server + path or id
    case url(String)                   // plain web address or radio stream

    var ext: String {
        switch self {
        case .local(let p), .folder(_, let p): return (p as NSString).pathExtension.lowercased()
        case .remote(_, let p): return (p.components(separatedBy: "?").first.map { ($0 as NSString).pathExtension } ?? "").lowercased()
        case .url(let s): return (URL(string: s)?.pathExtension ?? "").lowercased()
        }
    }
    var fileName: String {
        switch self {
        case .local(let p), .folder(_, let p), .remote(_, let p): return (p as NSString).lastPathComponent
        case .url(let s): return URL(string: s)?.lastPathComponent ?? s
        }
    }
    var directory: String {
        switch self {
        case .local(let p): return (p as NSString).deletingLastPathComponent
        case .folder(_, let p), .remote(_, let p): return (p as NSString).deletingLastPathComponent
        case .url: return ""
        }
    }
    var isRemote: Bool { switch self { case .remote, .url: return true; default: return false } }
    var key: String {
        switch self {
        case .local(let p): return "l:" + p
        case .folder(let u, let p): return "f:\(u.uuidString):" + p
        case .remote(let u, let p): return "r:\(u.uuidString):" + p
        case .url(let s): return "u:" + s
        }
    }
}

struct Track: Codable, Identifiable, Hashable, Sendable {
    var location: Location
    var subsong = 0
    var start = 0.0, end = 0.0              // for tracks cut out of one long file
    var cue: String? = nil                  // set when the cut comes from a cue sheet or chapter list

    var title = "", artist = "", albumArtist = "", album = "", composer = "", genre = "", date = "", comment = ""
    var work = "", movement = ""
    var trackNo = 0, trackTotal = 0, discNo = 0, discTotal = 0
    var duration = 0.0

    var codec = "", container = "", backend = ""
    var sampleRate = 0, bits = 0, channels = 0, dsdRate = 0
    var bitRate: Int64 = 0
    var lossless = false, isFloat = false, dopCapable = false

    var trackGain: Double? = nil, albumGain: Double? = nil, trackPeak: Double? = nil
    var dynamicRange: Int? = nil
    var extra: [String: String] = [:]
    var remoteCover: String? = nil

    var added = Date(), modified = Date.distantPast
    var size: Int64 = 0
    var textEncoding: String? = nil          // the reader's choice when the stored bytes were not UTF-8

    var id: String { "\(location.key)#\(subsong)#\(Int(start * 1000))" }

    static func == (a: Track, b: Track) -> Bool { a.id == b.id && a.modified == b.modified && a.title == b.title && a.artist == b.artist && a.album == b.album && a.trackGain == b.trackGain }
    func hash(into h: inout Hasher) { h.combine(id) }

    var year: String { String(date.prefix(4)) }
    var displayTitle: String { title.isEmpty ? (location.fileName as NSString).deletingPathExtension : title }
    var displayArtist: String { artist.isEmpty ? (albumArtist.isEmpty ? L("unknown_artist") : albumArtist) : artist }
    var displayAlbum: String { album.isEmpty ? L("unknown_album") : album }
    var groupArtist: String { albumArtist.isEmpty ? (artist.isEmpty ? L("unknown_artist") : artist) : albumArtist }
    var albumKey: String {
        if album.isEmpty { return "∅|" + location.key.dropLast(location.fileName.count) }
        let who = albumArtist.isEmpty ? String(location.key.dropLast(location.fileName.count)) : albumArtist
        return album + "|" + who
    }
    var isDSD: Bool { dsdRate > 0 }
    var isHiRes: Bool { isDSD || (lossless && (bits > 16 || sampleRate > 48000)) }

    /// "FLAC 24/96", "DSD128", "MP3 320k"
    var spec: String {
        if isDSD { return "DSD\(dsdRate / 44100)" }
        let c = codecLabel
        if lossless, bits > 0 { return "\(c) \(isFloat ? "32f" : "\(bits)")/\(Self.khz(sampleRate))" }
        if ["libopenmpt", "Game_Music_Emu", "libsidplayfp", "TinySoundFont"].contains(backend) { return c }
        if bitRate > 0 { return "\(c) \(Int((Double(bitRate) / 1000).rounded()))k" }
        return c
    }
    static func khz(_ r: Int) -> String {
        let k = Double(r) / 1000
        return k == k.rounded() ? "\(Int(k))" : String(format: k * 10 == (k * 10).rounded() ? "%.1f" : "%.4g", k)
    }
    var codecLabel: String {
        let c = codec.split(separator: " ").first.map(String.init) ?? codec
        let names: [String: String] = ["aac": "AAC", "mp3": "MP3", "mp2": "MP2", "flac": "FLAC", "alac": "ALAC", "vorbis": "Vorbis", "opus": "Opus", "ape": "APE", "wavpack": "WavPack", "tta": "TTA", "tak": "TAK", "truehd": "TrueHD", "mlp": "MLP", "dts": "DTS", "ac3": "AC-3", "eac3": "E-AC-3", "musepack7": "Musepack", "musepack8": "Musepack", "shorten": "Shorten", "mp4als": "ALS", "wmalossless": "WMA Lossless", "wmav2": "WMA", "wmav1": "WMA", "wmapro": "WMA Pro", "speex": "Speex", "cook": "RealAudio", "ralf": "RealAudio Lossless", "dst": "DST", "xm": "XM", "it": "IT", "s3m": "S3M", "mod": "MOD", "mptm": "MPTM", "adpcm_adx": "ADX"]
        if let n = names[c.lowercased()] {
            if n == "DTS", codec.contains("MA") { return "DTS-HD MA" }
            if n == "AAC", codec.contains("HE") { return "HE-AAC" }
            return n
        }
        if c.hasPrefix("pcm_") { return ["aiff", "aif"].contains(location.ext) ? "AIFF" : "PCM" }
        if c.hasPrefix("atrac") { return c.uppercased() }
        return backend == "FFmpeg" ? c.uppercased() : codec
    }
}

struct AlbumRef: Identifiable, Hashable, Sendable {
    let id: String
    var title: String, artist: String, year: String
    var tracks: [Track]
    var added: Date
    static func == (a: AlbumRef, b: AlbumRef) -> Bool { a.id == b.id && a.tracks == b.tracks }
    func hash(into h: inout Hasher) { h.combine(id) }
    var duration: Double { tracks.reduce(0) { $0 + $1.duration } }
    var spec: String { let s = Set(tracks.map(\.spec)); return s.count == 1 ? s.first! : Set(tracks.map(\.codecLabel)).sorted().joined(separator: " · ") }
}

struct Playlist: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var tracks: [String]     // track ids, order matters
    var created = Date()
}

func times(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...2))) + "×" }
func clock(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s.rounded(.down)), h = t / 3600, m = t % 3600 / 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, t % 60) : String(format: "%d:%02d", m, t % 60)
}
