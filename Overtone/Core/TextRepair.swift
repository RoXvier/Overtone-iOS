import Foundation

/// Tags are often stored in a legacy code page and read back as garbage. This turns the bytes into the text they were meant to be.
enum TextRepair {
    static let choices: [(id: String, name: String)] = [("utf-8", "UTF-8"), ("gb18030", "GB18030"), ("big5", "Big5"), ("shift_jis", "Shift-JIS"), ("euc-kr", "EUC-KR"), ("windows-1251", "Windows-1251"), ("windows-1252", "Windows-1252")]

    static func encoding(_ id: String) -> String.Encoding {
        func cf(_ e: CFStringEncodings) -> String.Encoding { .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue))) }
        switch id {
        case "gb18030": return cf(.GB_18030_2000)
        case "big5": return cf(.big5_HKSCS_1999)
        case "shift_jis": return .shiftJIS
        case "euc-kr": return cf(.dosKorean)
        case "windows-1251": return .windowsCP1251
        case "windows-1252": return .windowsCP1252
        default: return .utf8
        }
    }

    /// The original bytes behind a value, or nil when it is ordinary Unicode text that needs no help.
    static func legacyBytes(_ d: Data) -> Data? {
        guard d.contains(where: { $0 >= 0x80 }) else { return nil }
        guard let s = String(data: d, encoding: .utf8) else { return d }
        var out = Data(); out.reserveCapacity(s.count)
        for u in s.unicodeScalars {
            if u.value < 0x100 { out.append(UInt8(u.value)) }
            else if let b = cp1252[u.value] { out.append(b) }
            else { return nil }
        }
        return out
    }
    private static let cp1252: [UInt32: UInt8] = [0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85, 0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A, 0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92, 0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97, 0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B, 0x0153: 0x9C, 0x017E: 0x9E, 0x0178: 0x9F]

    static func decode(_ d: Data, as id: String) -> String? {
        if id == "utf-8" { return String(data: d, encoding: .utf8) }
        return String(data: d, encoding: encoding(id))
    }

    /// Picks the code page for a whole file by looking at all of its values together.
    static func detect(_ values: [Data]) -> String? {
        let bytes = values.compactMap(legacyBytes)
        guard !bytes.isEmpty else { return nil }
        let joined = bytes.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }
        // UTF-8 bytes that were read as Latin-1
        if String(data: joined, encoding: .utf8) != nil { return "utf-8" }
        let high = joined.filter { $0 >= 0x80 }.count
        var best: (String, Double)? = nil
        for id in ["gb18030", "big5", "shift_jis", "euc-kr", "windows-1251", "windows-1252"] {
            guard let s = decode(joined, as: id) else { continue }
            let v = score(s, id: id, high: high, bytes: joined)
            if best == nil || v > best!.1 { best = (id, v) }
        }
        return best?.0
    }

    private static func score(_ s: String, id: String, high: Int, bytes: Data) -> Double {
        var total = 0.0, n = 0.0; let table = tables[id] ?? [:]
        for u in s.unicodeScalars where u.value >= 0x80 {
            n += 1; let v = u.value
            switch v {
            case 0x3040...0x30FF: total += id == "shift_jis" ? 1.5 : 0
            case 0x4E00...0x9FFF, 0xAC00...0xD7A3: total += table[v] ?? -0.5
            case 0x3000...0x303F, 0xFF01...0xFF5E: total += 0.8
            case 0xFF61...0xFF9F: total -= 0.8                         // half-width kana: nearly always a wrong guess
            case 0xE000...0xF8FF, 0xFFFD, 0x80...0x9F: total -= 3
            case 0x0400...0x045F: total += id == "windows-1251" ? 0.95 : 0.1
            case 0xC0...0xFF: total += id == "windows-1252" ? 0.5 : 0
            case 0x3400...0x4DBF, 0x20000...0x2FFFF: total -= 0.8
            default: total += id == "windows-1252" ? 0.1 : -0.2
            }
        }
        guard n > 0 else { return 0 }
        if id == "windows-1252" || id == "windows-1251" {
            // accented Latin letters sit next to plain ones; Cyrillic words don't; runs of high bytes are a double-byte script
            let b = [UInt8](bytes); func letter(_ i: Int) -> Bool { b.indices.contains(i) && (b[i] | 0x20) >= 0x61 && (b[i] | 0x20) <= 0x7A }
            var latin = 0.0, beside = 0.0, count = 0.0, longest = 0, cur = 0
            for i in b.indices {
                guard b[i] >= 0x80 else { longest = max(longest, cur); cur = 0; continue }
                cur += 1; count += 1; let near = letter(i - 1) || letter(i + 1); if near { beside += 1 }
                switch b[i] {
                case 0xD7, 0xF7: latin -= 0.5
                case 0xC0...0xFF, 0x8A, 0x8C, 0x8E, 0x9A, 0x9C, 0x9E, 0x9F: latin += near ? 1 : 0.4
                case 0x85, 0x91...0x97: latin += 0.9
                case 0xA0, 0xA1, 0xAB, 0xAE, 0xB0, 0xB4, 0xB7, 0xBB, 0xBF, 0xA9, 0x99: latin += near ? -0.1 : 0.6
                default: latin -= 0.6
                }
            }
            longest = max(longest, cur)
            if id == "windows-1252" { return longest <= 2 ? latin / count * 1.2 : -Double(longest) * 0.2 }
            if beside / count > 0.25 { return -1 }
            // Cyrillic words mix case at the start only
            let lower = s.unicodeScalars.filter { (0x0430...0x044F).contains($0.value) }.count
            return total / n + (Double(lower) / n > 0.55 ? 0.6 : -0.9)
        }
        return total / n
    }

    /// How likely each character is in the language a code page belongs to: 1.6 for the most frequent, falling with rank.
    private static let tables: [String: [UInt32: Double]] = {
        func table(_ s: String) -> [UInt32: Double] {
            let u = Array(s.unicodeScalars), top = log(Double(u.count) + 20); var m = [UInt32: Double](minimumCapacity: u.count)
            for (i, c) in u.enumerated() { m[c.value] = 0.3 + 1.3 * (1 - (log(Double(i) + 20) - log(20)) / (top - log(20))) }
            return m
        }
        return ["gb18030": table(CharFrequency.simplified), "big5": table(CharFrequency.traditional), "shift_jis": table(CharFrequency.kanji), "euc-kr": table(CharFrequency.hangul)]
    }()
}
