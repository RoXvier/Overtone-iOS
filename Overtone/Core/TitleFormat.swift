import Foundation

/// Format strings in the style of foobar2000 and Mp3tag: %field%, [optional], $function(a,b), 'literal'.
struct TitleFormat {
    let source: String
    func render(_ t: Track) -> String {
        var p = Parser(chars: Array(source), track: t)
        return p.run(until: []).text
    }

    static func field(_ name: String, _ t: Track) -> String {
        func n(_ i: Int) -> String { i > 0 ? String(i) : "" }
        switch name.lowercased() {
        case "title": return t.displayTitle
        case "artist", "track artist": return t.artist.isEmpty ? t.albumArtist : t.artist
        case "album artist", "albumartist", "album_artist", "band": return t.albumArtist.isEmpty ? t.artist : t.albumArtist
        case "album": return t.album
        case "composer": return t.composer
        case "genre": return t.genre
        case "date": return t.date
        case "year": return t.year
        case "comment": return t.comment
        case "work": return t.work
        case "movement", "movementname": return t.movement
        case "track", "tracknumber": return t.trackNo > 0 ? String(format: "%02d", t.trackNo) : ""
        case "track number": return n(t.trackNo)
        case "totaltracks", "tracktotal": return n(t.trackTotal)
        case "disc", "discnumber": return n(t.discNo)
        case "totaldiscs", "disctotal": return n(t.discTotal)
        case "codec", "_codec": return t.codecLabel
        case "codec_profile", "_bitrate_mode": return t.codec
        case "bitrate", "_bitrate": return t.bitRate > 0 ? String(t.bitRate / 1000) : ""
        case "samplerate", "_samplerate": return n(t.sampleRate)
        case "bitspersample", "__bitspersample", "_bitspersample": return n(t.bits)
        case "channels", "_channels", "_mode": return t.channels == 1 ? "mono" : t.channels == 2 ? "stereo" : "\(t.channels) ch"
        case "length", "_length": return clock(t.duration)
        case "length_seconds", "_length_seconds": return String(Int(t.duration.rounded()))
        case "filename", "_filename": return (t.location.fileName as NSString).deletingPathExtension
        case "filename_ext", "_filename_ext": return t.location.fileName
        case "extension", "_extension": return t.location.ext
        case "directoryname", "_directory": return (t.location.directory as NSString).lastPathComponent
        case "path", "_path": return t.location.directory + "/" + t.location.fileName
        case "filesize", "_file_size_bytes": return t.size > 0 ? String(t.size) : ""
        case "spec": return t.spec
        case "dsd": return t.isDSD ? "DSD\(t.dsdRate / 44100)" : ""
        case "dynamic range", "dr": return t.dynamicRange.map(String.init) ?? ""
        case "replaygain_track_gain": return t.trackGain.map { String(format: "%.2f dB", $0) } ?? ""
        case "replaygain_album_gain": return t.albumGain.map { String(format: "%.2f dB", $0) } ?? ""
        default: return t.extra[name.lowercased()] ?? ""
        }
    }

    private struct Parser {
        let chars: [Character]; let track: Track; var i = 0; var depth = 0
        init(chars: [Character], track: Track) { self.chars = chars; self.track = track }

        /// Returns the text and whether any field inside had a value.
        mutating func run(until stop: Set<Character>) -> (text: String, hit: Bool) {
            var out = "", hit = false
            while i < chars.count {
                let c = chars[i]
                if stop.contains(c) { break }
                switch c {
                case "%":
                    if let e = chars[(i + 1)...].firstIndex(of: "%") {
                        let name = String(chars[(i + 1)..<e]); i = e + 1
                        if name.isEmpty { out.append("%") } else { let v = TitleFormat.field(name, track); if !v.isEmpty { hit = true }; out += v }
                    } else { out.append(c); i += 1 }
                case "'":
                    if i + 1 < chars.count, chars[i + 1] == "'" { out.append("'"); i += 2; break }
                    if let e = chars[(i + 1)...].firstIndex(of: "'") { out += String(chars[(i + 1)..<e]); i = e + 1 } else { out.append(c); i += 1 }
                case "[":
                    i += 1; guard depth < 40 else { return (out, hit) }
                    depth += 1; let r = run(until: ["]"]); depth -= 1
                    if i < chars.count { i += 1 }
                    if r.hit { out += r.text; hit = true }
                case "$":
                    var j = i + 1; while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" { j += 1 }
                    guard j < chars.count, chars[j] == "(", j > i + 1, depth < 40 else { out.append(c); i += 1; break }
                    let name = String(chars[(i + 1)..<j]).lowercased(); i = j + 1; var args: [(text: String, hit: Bool)] = []; depth += 1
                    while true { args.append(run(until: [",", ")"])); if i >= chars.count { break }; let e = chars[i]; i += 1; if e == ")" { break } }
                    depth -= 1
                    let r = call(name, args); out += r.text; hit = hit || r.hit
                default: out.append(c); i += 1
                }
            }
            return (out, hit)
        }

        func call(_ f: String, _ a: [(text: String, hit: Bool)]) -> (text: String, hit: Bool) {
            func s(_ k: Int) -> String { k < a.count ? a[k].text : "" }
            func num(_ k: Int) -> Int { let t = s(k).trimmingCharacters(in: .whitespaces); return Int(t) ?? Int(t.prefix { $0.isNumber || $0 == "-" }) ?? 0 }
            // conditions: a comparison yields "1" / "" and counts as true when non-empty and not "0"
            func yes(_ k: Int) -> Bool { k < a.count && (a[k].hit || s(k) == "1") }
            func b(_ v: Bool) -> (String, Bool) { (v ? "1" : "", v) }
            let any = a.contains { $0.hit }
            switch f {
            case "if": return a.count == 1 ? (yes(0) ? s(0) : "", yes(0)) : (yes(0) ? s(1) : s(2), yes(0) || (a.count > 2 && a[2].hit))
            case "if2": return yes(0) ? (s(0), true) : (s(1), a.count > 1 && a[1].hit)
            case "if3": for k in a.indices where yes(k) { return (s(k), true) }; return (a.last?.text ?? "", false)
            case "ifequal", "ifeql": return (num(0) == num(1) ? s(2) : s(3), true)
            case "ifgreater": return (num(0) > num(1) ? s(2) : s(3), true)
            case "iflonger": return (s(0).count > num(1) ? s(2) : s(3), true)
            case "and": return b(!a.isEmpty && a.indices.allSatisfy(yes))
            case "or": return b(a.indices.contains(where: yes))
            case "not": return b(!yes(0))
            case "eql": return b(num(0) == num(1))
            case "neql": return b(num(0) != num(1))
            case "grtr", "greater": return b(num(0) > num(1))
            case "less": return b(num(0) < num(1))
            case "geql": return b(num(0) >= num(1))
            case "leql": return b(num(0) <= num(1))
            case "strcmp": return b(s(0) == s(1))
            case "stricmp": return b(s(0).lowercased() == s(1).lowercased())
            case "strstr", "strchr": return b(!s(1).isEmpty && s(0).contains(s(1)))
            case "upper": return (s(0).uppercased(), any)
            case "lower": return (s(0).lowercased(), any)
            case "caps", "caps2": return (s(0).capitalized, any)
            case "num": return (String(repeating: "0", count: max(0, min(40, num(1)) - String(num(0)).count)) + String(num(0)), any)
            case "left", "cut": return (String(s(0).prefix(max(0, num(1)))), any)
            case "right": return (String(s(0).suffix(max(0, num(1)))), any)
            case "mid", "substr": let st = max(0, num(1) - 1); return (String(s(0).dropFirst(st).prefix(max(0, f == "mid" ? num(2) : num(2) - st))), any)
            case "len", "length": return (String(s(0).count), any)
            case "trim": return (s(0).trimmingCharacters(in: .whitespaces), any)
            case "replace": var r = s(0); var k = 1; while k + 1 < a.count { if !s(k).isEmpty { r = r.replacingOccurrences(of: s(k), with: s(k + 1)) }; k += 2 }; return (r, any)
            case "regexp": return ((try? NSRegularExpression(pattern: s(1), options: num(3) == 1 ? .caseInsensitive : [])).map { $0.stringByReplacingMatches(in: s(0), range: NSRange(s(0).startIndex..., in: s(0)), withTemplate: s(2)) } ?? s(0), any)
            case "repeat": return (String(repeating: s(0), count: max(0, min(200, num(1)))), any)
            case "add": return (String(a.indices.reduce(0) { $0 &+ num($1) }), any)
            case "sub": return (String(a.indices.dropFirst().reduce(num(0)) { $0 &- num($1) }), any)
            case "mul": return (String(a.indices.reduce(1) { $0 &* num($1) }), any)
            case "div": return (num(1) == 0 ? "" : String(num(0) / num(1)), any)
            case "mod": return (num(1) == 0 ? "" : String(num(0) % num(1)), any)
            case "char": return (UnicodeScalar(UInt32(max(0, num(0)))).map { String(Character($0)) } ?? "", any)
            case "year": return (String(s(0).prefix(4)), any)
            case "directory": let p = s(0).components(separatedBy: "/").dropLast(); let k = max(1, a.count > 1 ? num(1) : 1); return (p.count >= k ? p[p.count - k] : "", any)
            case "ext": return ((s(0) as NSString).pathExtension, any)
            case "meta": return { let v = TitleFormat.field(s(0), track); return (v, !v.isEmpty) }()
            case "info": return { let v = TitleFormat.field("_" + s(0), track); return (v, !v.isEmpty) }()
            default: return ("", false)
            }
        }
    }
}
