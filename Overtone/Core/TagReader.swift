import Foundation

struct RawTags {
    var info = OTInfo()
    var values: [(key: String, data: Data)] = []
    var cover: Data? = nil
    var chapters: [(start: Double, end: Double, title: String)] = []
}

enum TagReader {
    struct Failure: Error { let message: String }
    /// What went wrong, in the person's language instead of the decoder's.
    static func explain(_ e: Error) -> String {
        guard let m = (e as? Failure)?.message else { return L("err_open") }
        if m == L("err_empty_audio") || m.contains("empty") || m.contains("no audio") { return L("err_empty_audio") }
        if m.contains("cannot open") || m.contains("cannot read") { return L("err_open") }
        return L("err_damaged")
    }

    static func probe(path: String?, io: ByteStream? = nil, ext: String, subsong: Int = 0) throws -> RawTags {
        final class Box { var r = RawTags() }
        let box = Box(), ctx = Unmanaged.passUnretained(box).toOpaque()
        var info = OTInfo(), err = [CChar](repeating: 0, count: 256)
        let ok = withExtendedLifetime(box) { () -> Bool in
            let run: (UnsafePointer<OTIO>?) -> Bool = { ioPtr in
                ot_probe(path, ioPtr, ext, Int32(subsong), &info, ctx, { c, k, v, n in
                    guard let c, let k, let v, n > 0 else { return }
                    let b = Unmanaged<Box>.fromOpaque(c).takeUnretainedValue()
                    b.r.values.append((String(cString: k).lowercased(), Data(bytes: v, count: Int(min(n, 1 << 20)))))
                }, { c, _, d, n in
                    guard let c, let d, n > 0 else { return }
                    let b = Unmanaged<Box>.fromOpaque(c).takeUnretainedValue()
                    if b.r.cover == nil { b.r.cover = Data(bytes: d, count: Int(n)) }
                }, { c, s, e, t in
                    guard let c else { return }
                    Unmanaged<Box>.fromOpaque(c).takeUnretainedValue().r.chapters.append((s, e, t.map { String(cString: $0) } ?? ""))
                }, &err, 256)
            }
            if let io { return run(io.pointer) }
            return run(nil)
        }
        guard ok else { throw Failure(message: String(cString: err)) }
        box.r.info = info
        return box.r
    }

    static func text(_ t: UnsafePointer<CChar>) -> String { String(cString: t) }

    /// Fills a track from raw tags. `encoding` overrides the guess when the user picked one.
    static func apply(_ raw: RawTags, to t: inout Track, encoding: String? = nil) {
        var info = raw.info
        t.duration = info.duration; t.sampleRate = Int(info.sample_rate); t.bits = Int(info.bits); t.channels = Int(info.channels)
        t.dsdRate = Int(info.dsd_rate); t.bitRate = info.bit_rate; t.lossless = info.lossless; t.isFloat = info.is_float; t.dopCapable = info.dop_capable
        t.codec = withUnsafeBytes(of: &info.codec) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        t.container = withUnsafeBytes(of: &info.container) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        t.backend = withUnsafeBytes(of: &info.backend) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }

        let guess = encoding ?? TextRepair.detect(raw.values.map(\.data))
        t.textEncoding = encoding ?? (guess == "utf-8" || guess == "windows-1252" ? nil : guess)
        var v: [String: String] = [:]
        for (k, d) in raw.values {
            guard v[k] == nil else { continue }
            var s: String? = nil
            if let g = guess, let b = TextRepair.legacyBytes(d) { s = TextRepair.decode(b, as: g) }
            v[k] = (s ?? String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)).trimmingCharacters(in: CharacterSet(charactersIn: "\0 \t\r\n"))
        }
        func pick(_ ks: String...) -> String { for k in ks { if let s = v[k], !s.isEmpty { return s } }; return "" }
        t.title = pick("title", "tit2"); t.artist = pick("artist", "author", "tpe1", "performer")
        t.albumArtist = pick("album_artist", "albumartist", "album artist", "tpe2", "wm/albumartist"); t.album = pick("album", "talb", "wm/albumtitle")
        t.composer = pick("composer", "tcom", "wm/composer"); t.genre = genreName(pick("genre", "tcon", "wm/genre"))
        t.date = pick("date", "originaldate", "year", "tdrc", "tyer", "wm/year", "creation_time"); t.comment = pick("comment", "description")
        t.work = pick("work", "grouping", "tit1", "©wrk"); t.movement = pick("movementname", "movement", "mvnm", "©mvn")
        (t.trackNo, t.trackTotal) = pair(pick("track", "tracknumber", "trck", "wm/tracknumber"), pick("tracktotal", "totaltracks"))
        (t.discNo, t.discTotal) = pair(pick("disc", "discnumber", "disk", "tpos", "wm/partofset"), pick("disctotal", "totaldiscs"))
        t.trackGain = number(pick("replaygain_track_gain")) ?? r128(pick("r128_track_gain"))
        t.albumGain = number(pick("replaygain_album_gain")) ?? r128(pick("r128_album_gain"))
        t.trackPeak = number(pick("replaygain_track_peak"))
        t.dynamicRange = Int(pick("dynamic range", "dr", "album dynamic range").filter(\.isNumber))
        let known: Set<String> = ["title", "artist", "album_artist", "album", "composer", "genre", "date", "comment", "track", "disc", "encoder", "major_brand", "minor_version", "compatible_brands", "lyrics", "unsyncedlyrics", "cuesheet", "id3v2_priv"]
        t.extra = v.filter { !known.contains($0.key) && !$0.key.hasPrefix("lyrics") && !$0.key.hasPrefix("id3v2_priv") && !$0.value.isEmpty && $0.value.count < 300 }
    }

    /// Finds a long text tag without keeping it in the library.
    static func longText(_ raw: RawTags, prefixes: [String], encoding: String?) -> String? {
        for (k, d) in raw.values where prefixes.contains(where: { k == $0 || k.hasPrefix($0 + "-") || k.hasSuffix("/" + $0) }) {
            if let e = encoding, let b = TextRepair.legacyBytes(d), let s = TextRepair.decode(b, as: e) { return s }
            if let s = String(data: d, encoding: .utf8), !s.isEmpty { return s }
        }
        return nil
    }

    private static func pair(_ s: String, _ total: String) -> (Int, Int) {
        let p = s.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }) ?? 0 }
        return (p.first ?? 0, p.count > 1 ? p[1] : Int(total) ?? 0)
    }
    static func number(_ s: String) -> Double? { Double(s.lowercased().replacingOccurrences(of: "db", with: "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) }
    private static func r128(_ s: String) -> Double? { Double(s).map { $0 / 256 + 5 } }   // R128 references −23 LUFS, ReplayGain −18

    private static func genreName(_ s: String) -> String {
        guard !s.isEmpty else { return s }
        let digits = s.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        if let n = Int(digits), n >= 0, n < genres.count { return genres[n] }
        if s.hasPrefix("("), let r = s.firstIndex(of: ")"), s.index(after: r) < s.endIndex { return String(s[s.index(after: r)...]) }
        return s
    }
    private static let genres = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise", "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native US", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock"]
}
