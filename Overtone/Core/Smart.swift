import Foundation

/// One condition of a smart playlist, such as "genre contains jazz" or "added within 30 days".
struct SmartRule: Codable, Hashable, Identifiable, Sendable {
    enum Field: String, Codable, CaseIterable, Sendable { case title, artist, album, albumArtist, composer, genre, comment, folder, codec, year, duration, bitRate, sampleRate, bits, plays, added, played, favourite, lossless, hiRes, dsd, onDevice
        enum Sort: Sendable { case text, number, date, flag }
        var sort: Sort { switch self { case .title, .artist, .album, .albumArtist, .composer, .genre, .comment, .folder, .codec: return .text; case .year, .duration, .bitRate, .sampleRate, .bits, .plays: return .number; case .added, .played: return .date; default: return .flag } }
        var ops: [Op] { switch sort { case .text: return [.contains, .lacks, .equals, .differs, .starts, .ends]; case .number: return [.least, .most, .equals, .differs]; case .date: return [.within, .before]; case .flag: return [.yes, .no] } }
    }
    enum Op: String, Codable, Sendable { case contains, lacks, equals, differs, starts, ends, least, most, within, before, yes, no }
    var id = UUID(); var field: Field = .genre; var op: Op = .contains; var value = ""

    var empty: Bool { field.sort != .flag && value.trimmingCharacters(in: .whitespaces).isEmpty }
    /// `value` is typed in the units people read: minutes, kbps, kHz, days.
    func matches(_ t: Track, _ st: Stat, now: Date) -> Bool {
        switch field.sort {
        case .text:
            let raw: String; switch field { case .title: raw = t.displayTitle; case .artist: raw = t.artist; case .album: raw = t.album; case .albumArtist: raw = t.albumArtist; case .composer: raw = t.composer; case .genre: raw = t.genre; case .comment: raw = t.comment; case .folder: raw = t.location.directory; default: raw = t.isDSD ? "DSD " + t.codecLabel : t.codecLabel }
            let a = LibraryIndex.fold(raw), b = LibraryIndex.fold(value.trimmingCharacters(in: .whitespaces))
            switch op { case .contains: return a.contains(b); case .lacks: return !a.contains(b); case .equals: return a == b || Self.parts(a).contains(b); case .differs: return a != b && !Self.parts(a).contains(b); case .starts: return a.hasPrefix(b); case .ends: return a.hasSuffix(b); default: return false }
        case .number:
            guard let v = Double(value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) else { return true }; let x: Double
            switch field { case .year: guard let y = Double(t.year) else { return op == .differs }; x = y; case .duration: x = t.duration / 60; case .bitRate: x = Double(t.bitRate) / 1000; case .sampleRate: x = Double(t.isDSD ? t.dsdRate : t.sampleRate) / 1000; case .bits: x = Double(t.isDSD ? 1 : t.bits); default: x = Double(st.plays) }
            switch op { case .least: return x >= v - 1e-6; case .most: return x <= v + 1e-6; case .equals: return abs(x - v) < 0.05; default: return abs(x - v) >= 0.05 }
        case .date:
            guard let v = Double(value.trimmingCharacters(in: .whitespaces)) else { return true }; let d = field == .added ? t.added : st.last; guard let d else { return op == .before } // never played counts as long ago
            let days = now.timeIntervalSince(d) / 86400; return op == .within ? days <= v : days > v
        case .flag:
            let on: Bool; switch field { case .favourite: on = st.fav; case .lossless: on = t.lossless || t.isDSD; case .hiRes: on = t.isHiRes; case .dsd: on = t.isDSD; default: on = !t.location.isRemote }; return on == (op == .yes)
        }
    }
    private static func parts(_ s: String) -> [String] { s.components(separatedBy: CharacterSet(charactersIn: ";/,")).map { $0.trimmingCharacters(in: .whitespaces) } }
}

struct SmartList: Codable, Hashable, Identifiable, Sendable {
    enum Order: String, Codable, CaseIterable, Sendable { case title, artist, album, year, added, played, plays, duration, random }
    var id = UUID(); var name = ""; var all = true; var rules: [SmartRule] = [SmartRule()]; var order: Order = .added; var down = true; var limit = 0; var created = Date()

    func pick(_ tracks: [Track], _ stats: [String: Stat], now: Date = Date(), sorted: Bool = true) -> [Track] {
        let use = rules.filter { !$0.empty }
        var out = tracks.filter { t in let s = stats[t.id] ?? Stat(); return use.isEmpty || (all ? use.allSatisfy { $0.matches(t, s, now: now) } : use.contains { $0.matches(t, s, now: now) }) }
        if !sorted { return limit > 0 ? Array(out.prefix(limit)) : out }
        func by<T: Comparable>(_ f: (Track) -> T) { let k = Dictionary(out.map { ($0.id, f($0)) }, uniquingKeysWith: { a, _ in a }); out.sort { a, b in let x = k[a.id]!, y = k[b.id]!; return x == y ? a.id < b.id : down ? x > y : x < y } }
        switch order {
        case .title: by { LibraryIndex.latin($0.displayTitle) }; case .artist: by { LibraryIndex.latin($0.displayArtist) + "\u{1}" + $0.albumKey + String(format: "%03d%04d", $0.discNo, $0.trackNo) }
        case .album: by { LibraryIndex.latin($0.album) + "\u{1}" + $0.albumKey + String(format: "%03d%04d", $0.discNo, $0.trackNo) }; case .year: by { $0.year }; case .added: by { $0.added.timeIntervalSince1970 }
        case .played: by { stats[$0.id]?.last?.timeIntervalSince1970 ?? 0 }; case .plays: by { stats[$0.id]?.plays ?? 0 }; case .duration: by { $0.duration }
        case .random: // the same order all day long, so the list does not jump while it is on screen
            let day = Int(now.timeIntervalSince1970 / 86400); by { t in var h: UInt64 = 14695981039346656037; for b in "\(day)|\(id)|\(t.id)".utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }; return h }
        }
        return limit > 0 ? Array(out.prefix(limit)) : out
    }

    static var templates: [SmartList] {
        [SmartList(name: L("smart_recent"), rules: [SmartRule(field: .added, op: .within, value: "30")], order: .added), SmartList(name: L("smart_unplayed"), rules: [SmartRule(field: .plays, op: .most, value: "0")], order: .added),
         SmartList(name: L("smart_forgotten"), rules: [SmartRule(field: .plays, op: .least, value: "3"), SmartRule(field: .played, op: .before, value: "90")], order: .plays), SmartList(name: L("smart_hires"), all: false, rules: [SmartRule(field: .hiRes, op: .yes), SmartRule(field: .dsd, op: .yes)], order: .artist, down: false),
         SmartList(name: L("smart_mix"), rules: [SmartRule(field: .favourite, op: .yes)], order: .random, limit: 50)]
    }
}

/// Songs that are in the library more than once.
struct Duplicates: Sendable {
    struct Group: Identifiable, Sendable { var id: String { tracks[0].id }; var tracks: [Track]; var exact: Bool }   // best copy first

    /// Same title, same artist and nearly the same length. Pieces of one file (cue sheets, subsongs) are never compared with each other.
    static func find(_ all: [Track]) -> [Group] {
        var by: [String: [Track]] = [:]
        for t in all where !t.location.isRemote && t.duration > 0 && !(t.title.isEmpty && t.artist.isEmpty) { by[key(t.title) + "\u{1}" + key(t.artist.isEmpty ? t.albumArtist : t.artist), default: []].append(t) }
        var out: [Group] = []
        for (k, l) in by where l.count > 1 && !k.hasPrefix("\u{1}") {
            var rest = l.sorted { ($0.duration, $0.id) < ($1.duration, $1.id) }
            while !rest.isEmpty { // lengths that follow each other closely belong together, up to 2.5 s from the first
                let first = rest[0], n = rest.prefix { $0.duration - first.duration <= 2.5 }.count, some = Array(rest.prefix(n)); rest.removeFirst(n)
                guard Set(some.map(\.location)).count > 1 else { continue }
                let s = some.sorted { better($0, $1) }; out.append(Group(tracks: s, exact: false))
            }
        }
        return out.sorted { LibraryIndex.latin($0.tracks[0].displayTitle) < LibraryIndex.latin($1.tracks[0].displayTitle) }
    }
    /// Reading the whole files tells whether copies are identical to the last byte.
    static func verify(_ g: Group, _ file: (Location) -> URL?) -> Group {
        var g = g; guard Set(g.tracks.map(\.size)).count == 1, let a = file(g.tracks[0].location) else { return g }
        g.exact = g.tracks.dropFirst().allSatisfy { t in file(t.location).map { FileManager.default.contentsEqual(atPath: a.path, andPath: $0.path) } ?? false }; return g
    }
    static func key(_ s: String) -> String {
        var f = LibraryIndex.fold(s); if let r = f.range(of: #"\s*[\(\[](feat|ft|with)\.? [^\)\]]*[\)\]]"#, options: .regularExpression) { f.removeSubrange(r) }
        return String(f.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
    static func better(_ a: Track, _ b: Track) -> Bool {
        func score(_ t: Track) -> (Int, Int, Int, Int64) { t.isDSD ? (2, t.dsdRate / 44100, 1, t.size) : t.lossless ? (1, t.bits, t.sampleRate, t.size) : (0, 0, 0, t.bitRate) }
        let x = score(a), y = score(b); return x == y ? (a.added, a.id) < (b.added, b.id) : x > y
    }
}
