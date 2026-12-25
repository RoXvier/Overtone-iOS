import Foundation

enum PlaylistFile {
    static let extensions: Set<String> = ["m3u", "m3u8", "pls", "xspf", "wpl", "asx"]

    /// Paths and addresses in order, as written in the file.
    static func read(_ data: Data, ext: String) -> [String] {
        let text = CueSheet.decode(data)
        switch ext {
        case "pls":
            return text.split(whereSeparator: \.isNewline).compactMap { l in
                guard l.lowercased().hasPrefix("file"), let e = l.firstIndex(of: "=") else { return nil }
                return String(l[l.index(after: e)...]).trimmingCharacters(in: .whitespaces)
            }
        case "xspf": return XMLPick(data).values(of: "location").map { u in u.hasPrefix("file:") ? (URL(string: u)?.path ?? u) : u.contains("://") ? u : (u.removingPercentEncoding ?? u) }
        case "wpl": return XMLPick(data).attributes(of: "media", "src")
        case "asx": return XMLPick(data).attributes(of: "ref", "href")
        default:
            return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        }
    }

    static func write(_ tracks: [Track]) -> String {
        "#EXTM3U\n" + tracks.map { t in
            let path: String
            switch t.location { case .local(let p), .folder(_, let p), .remote(_, let p): path = p; case .url(let u): path = u }
            return "#EXTINF:\(Int(t.duration.rounded())),\(t.displayArtist) - \(t.displayTitle)\n\(path)"
        }.joined(separator: "\n") + "\n"
    }

    /// Turns a line into a path relative to the same root as the playlist.
    static func resolve(_ line: String, relativeTo dir: String) -> String {
        var s = line.replacingOccurrences(of: "\\", with: "/")
        if s.hasPrefix("file://") { s = URL(string: s)?.path ?? s }
        if s.count > 2, s[s.index(after: s.startIndex)] == ":" { s = String(s.dropFirst(2)) }   // C:/…
        if s.hasPrefix("/") { return String(s.dropFirst()) }
        var parts = dir.isEmpty ? [] : dir.components(separatedBy: "/")
        for p in s.components(separatedBy: "/") { if p == ".." { _ = parts.popLast() } else if p != "." && !p.isEmpty { parts.append(p) } }
        return parts.joined(separator: "/")
    }
}

/// Small XML reader for the few places that need one.
final class XMLPick: NSObject, XMLParserDelegate {
    struct Node { var name: String; var attributes: [String: String]; var text: String; var depth: Int; var path: String }
    private(set) var nodes: [Node] = []
    private var stack: [Int] = []
    init(_ d: Data) { super.init(); let p = XMLParser(data: d); p.shouldProcessNamespaces = true; p.delegate = self; _ = p.parse() }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        nodes.append(Node(name: name.lowercased(), attributes: Dictionary(attributes.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a }), text: "", depth: stack.count, path: (stack.last.map { nodes[$0].path } ?? "") + "/" + name.lowercased()))
        stack.append(nodes.count - 1)
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { if let i = stack.last { nodes[i].text += s } }
    func parser(_ parser: XMLParser, foundCDATA d: Data) { if let i = stack.last, let s = String(data: d, encoding: .utf8) { nodes[i].text += s } }
    func parser(_ parser: XMLParser, didEndElement: String, namespaceURI: String?, qualifiedName: String?) { _ = stack.popLast() }
    func values(of n: String) -> [String] { nodes.filter { $0.name == n }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) } }
    func attributes(of n: String, _ a: String) -> [String] { nodes.filter { $0.name == n }.compactMap { $0.attributes[a] } }
}
