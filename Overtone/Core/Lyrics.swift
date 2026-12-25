import Foundation

struct Lyrics: Equatable {
    struct Word: Equatable { var t: Double; var text: String }
    struct Line: Equatable, Identifiable { var id: Int; var t: Double; var text: String; var words: [Word] = []; var translation: String? = nil }
    var lines: [Line] = []
    var synced = false

    func index(at t: Double) -> Int? {
        guard synced, let first = lines.first, t >= first.t else { return nil }
        var lo = 0, hi = lines.count - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if lines[m].t <= t { lo = m } else { hi = m - 1 } }
        return lo
    }

    static func parse(_ raw: String) -> Lyrics? {
        let s = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if s.contains("<tt") && s.contains("</p>") { return ttml(s) }
        var out: [Line] = [], offset = 0.0
        for l in s.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = Substring(l), times: [Double] = []
            while rest.hasPrefix("["), let e = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<e]
                if let t = stamp(tag) { times.append(t) }
                else if tag.lowercased().hasPrefix("offset:") { offset = (Double(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) ?? 0) / 1000 }
                else if times.isEmpty, tag.contains(":") {} else { break }
                rest = rest[rest.index(after: e)...]
            }
            guard !times.isEmpty else { continue }
            var text = "", words: [Word] = [], r = rest
            while let a = r.firstIndex(of: "<"), let b = r[a...].firstIndex(of: ">"), let t = stamp(r[r.index(after: a)..<b]) {
                let before = String(r[..<a]); if words.isEmpty { text += before } else { words[words.count - 1].text += before; text += before }
                words.append(Word(t: t, text: "")); r = r[r.index(after: b)...]
            }
            if !words.isEmpty { words[words.count - 1].text += String(r) }
            text += String(r)
            if words.last?.text.isEmpty == true { words.removeLast() }
            for t in times { out.append(Line(id: 0, t: t, text: text.trimmingCharacters(in: .whitespaces), words: words)) }
        }
        if out.isEmpty {
            let plain = s.split(separator: "\n", omittingEmptySubsequences: false).filter { !($0.hasPrefix("[") && $0.contains(":") && $0.hasSuffix("]")) }
            return Lyrics(lines: plain.enumerated().map { Line(id: $0.offset, t: 0, text: $0.element.trimmingCharacters(in: .whitespaces)) }, synced: false)
        }
        // stable sort, then fold lines that share a time stamp into original + translation
        let sorted = out.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        var folded: [Line] = []
        for var l in sorted {
            l.t = max(0, l.t - offset); l.words = l.words.map { Word(t: max(0, $0.t - offset), text: $0.text) }
            if let p = folded.last, abs(p.t - l.t) < 0.02, !p.text.isEmpty, !l.text.isEmpty, p.translation == nil { folded[folded.count - 1].translation = l.text; continue }
            l.id = folded.count; folded.append(l)
        }
        return Lyrics(lines: folded, synced: true)
    }

    private static func stamp(_ s: Substring) -> Double? {
        let p = s.split(separator: ":")
        guard p.count == 2 || p.count == 3, let last = Double(p.last!.replacingOccurrences(of: ",", with: ".")) else { return nil }
        guard let a = Double(p[0]) else { return nil }
        if p.count == 3 { // mm:ss:xx or hh:mm:ss.xx
            guard let b = Double(p[1]) else { return nil }
            return p[2].contains(".") ? a * 3600 + b * 60 + last : a * 60 + b + last / 100
        }
        return a * 60 + last
    }

    private static func ttml(_ s: String) -> Lyrics? {
        func time(_ v: String?) -> Double? {
            guard let v else { return nil }
            if v.hasSuffix("ms") { return Double(v.dropLast(2)).map { $0 / 1000 } }
            if v.hasSuffix("s") { return Double(v.dropLast()) }
            let p = v.split(separator: ":").compactMap { Double($0) }
            return p.isEmpty ? nil : p.reduce(0) { $0 * 60 + $1 }
        }
        let x = XMLPick(Data(s.utf8)); var lines: [Line] = [], cur: Line? = nil, depth = 0
        for n in x.nodes {
            if n.name == "p" { if let c = cur { lines.append(c) }; cur = Line(id: lines.count, t: time(n.attributes["begin"]) ?? 0, text: n.text.trimmingCharacters(in: .whitespacesAndNewlines)); depth = n.depth }
            else if n.name == "span", cur != nil, n.depth > depth {
                if n.attributes["role"] == "x-translation" { cur!.translation = n.text; continue }
                if let t = time(n.attributes["begin"]) { cur!.words.append(Word(t: t, text: n.text)); cur!.text += n.text }
            }
        }
        if let c = cur { lines.append(c) }
        return lines.isEmpty ? nil : Lyrics(lines: lines, synced: lines.contains { $0.t > 0 })
    }
}
