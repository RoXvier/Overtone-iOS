import Foundation

struct CueSheet {
    struct Entry { var number = 0, title = "", performer = "", songwriter = "", start = 0.0, end = 0.0, file = "", isrc = "", gain: Double? = nil }
    var title = "", performer = "", genre = "", date = "", comment = "", songwriter = "", disc = 0, discs = 0, albumGain: Double? = nil
    var entries: [Entry] = []

    static func decode(_ d: Data) -> String {
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: d.dropFirst(3), as: UTF8.self) }
        if d.starts(with: [0xFF, 0xFE]) { return String(data: d.dropFirst(2), encoding: .utf16LittleEndian) ?? "" }
        if d.starts(with: [0xFE, 0xFF]) { return String(data: d.dropFirst(2), encoding: .utf16BigEndian) ?? "" }
        if let s = String(data: d, encoding: .utf8) { return s }
        let id = TextRepair.detect([d]) ?? "windows-1252"
        return TextRepair.decode(d, as: id) ?? String(decoding: d, as: UTF8.self)
    }

    init?(text: String) {
        var cur: Entry? = nil, file = "", pending: Double? = nil
        func value(_ s: Substring) -> String {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("\""), let e = t.dropFirst().lastIndex(of: "\"") { return String(t[t.index(after: t.startIndex)..<e]) }
            return t
        }
        func time(_ s: String) -> Double? {
            let p = s.split(separator: ":").compactMap { Double($0) }
            return p.count == 3 ? p[0] * 60 + p[1] + p[2] / 75 : nil
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let sp = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let word = line[..<sp].uppercased(), rest = line[line.index(after: sp)...]
            switch word {
            case "FILE":
                let t = rest.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("\"") { file = value(rest) } else { file = t.split(separator: " ").dropLast().joined(separator: " ") }
            case "TRACK":
                if let c = cur { entries.append(c) }
                cur = Entry(); cur!.number = Int(rest.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }) ?? entries.count + 1; cur!.file = file; pending = nil
            case "TITLE": if cur != nil { cur!.title = value(rest) } else { title = value(rest) }
            case "PERFORMER": if cur != nil { cur!.performer = value(rest) } else { performer = value(rest) }
            case "SONGWRITER": if cur != nil { cur!.songwriter = value(rest) } else { songwriter = value(rest) }
            case "ISRC": cur?.isrc = value(rest)
            case "INDEX":
                let p = rest.split(separator: " ", omittingEmptySubsequences: true)
                guard p.count >= 2, let n = Int(p[0]), let t = time(String(p[1])) else { continue }
                if n == 0 { pending = t } else if n == 1 { cur?.start = t; cur?.file = file }
                _ = pending
            case "REM":
                let p = rest.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
                guard p.count == 2 else { continue }
                let v = value(Substring(p[1]))
                switch p[0].uppercased() {
                case "GENRE": genre = v
                case "DATE": date = v
                case "COMMENT": comment = v
                case "DISCNUMBER": disc = Int(v) ?? 0
                case "TOTALDISCS": discs = Int(v) ?? 0
                case "REPLAYGAIN_ALBUM_GAIN": albumGain = TagReader.number(v)
                case "REPLAYGAIN_TRACK_GAIN": cur?.gain = TagReader.number(v)
                default: break
                }
            default: break
            }
        }
        if let c = cur { entries.append(c) }
        guard !entries.isEmpty else { return nil }
        for i in entries.indices.dropLast() where entries[i + 1].file == entries[i].file { entries[i].end = entries[i + 1].start }
    }

    /// Cuts `base` (the whole file) into one track per entry.
    func tracks(from base: Track, entries list: [Entry], source: String) -> [Track] {
        list.map { e in
            var t = base
            t.cue = source; t.start = e.start; t.end = e.end
            t.duration = max(0, (e.end > e.start ? e.end : base.duration) - e.start)
            t.title = e.title.isEmpty ? L("track_n", e.number) : e.title
            t.artist = e.performer.isEmpty ? (performer.isEmpty ? base.artist : performer) : e.performer
            t.albumArtist = performer.isEmpty ? base.albumArtist : performer
            t.album = title.isEmpty ? base.album : title
            if !genre.isEmpty { t.genre = genre }
            if !date.isEmpty { t.date = date }
            let w = e.songwriter.isEmpty ? songwriter : e.songwriter
            if !w.isEmpty { t.composer = w }
            t.trackNo = e.number; t.trackTotal = entries.count
            if disc > 0 { t.discNo = disc; t.discTotal = discs }
            t.trackGain = e.gain ?? nil; t.albumGain = albumGain ?? base.albumGain
            if !e.isrc.isEmpty { t.extra["isrc"] = e.isrc }
            return t
        }
    }
}
