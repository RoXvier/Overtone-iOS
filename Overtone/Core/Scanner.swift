import Foundation
import CryptoKit

/// Walks folders, reads tags, applies cue sheets and picks up playlist files. Runs off the main thread.
struct Scanner: Sendable {
    struct Result: Sendable { var tracks: [Track] = [], playlists: [(list: Playlist, stamp: Double)] = [], failures: [(path: String, reason: String)] = [], unreadable: Set<UUID> = [] }
    let roots: [Library.Root]
    let old: [String: [Track]]
    let progress: @Sendable (Int, Int) async -> Void
    let partial: @Sendable ([Track]) async -> Void
    init(roots: [Library.Root], old: [String: [Track]], progress: @escaping @Sendable (Int, Int) async -> Void, partial: @escaping @Sendable ([Track]) async -> Void) { self.roots = roots; self.old = old; self.progress = progress; self.partial = partial }

    private struct Found: Sendable { var rel: String; var url: URL; var size: Int64; var date: Date; var loc: Location; var cloud = false }

    func run() async -> Result {
        var res = Result(); var all: [(Library.Root, [Found], [Found], [Found])] = []
        for r in roots {
            var audio: [Found] = [], cues: [Found] = [], lists: [Found] = []
            let base = r.url.standardizedFileURL.resolvingSymlinksInPath().path
            guard let e = FileManager.default.enumerator(at: r.url, includingPropertiesForKeys: Self.keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { if case .folder(let id, _) = r.make("") { res.unreadable.insert(id) }; continue }
            while let u = e.nextObject() as? URL {
                let x = u.pathExtension.lowercased(); let isAudio = Library.audioExtensions.contains(x)
                guard isAudio || x == "cue" || PlaylistFile.extensions.contains(x), let v = try? u.resourceValues(forKeys: Set(Self.keys)), v.isRegularFile == true else { continue }
                let full = u.standardizedFileURL.resolvingSymlinksInPath().path
                guard full.hasPrefix(base) else { continue }
                let rel = String(full.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let f = Found(rel: rel, url: u, size: Int64(v.fileSize ?? 0), date: v.contentModificationDate ?? .distantPast, loc: r.make(rel), cloud: v.ubiquitousItemDownloadingStatus == .notDownloaded)
                if isAudio { audio.append(f) } else if x == "cue" { cues.append(f) } else { lists.append(f) }
            }
            all.append((r, audio.sorted { $0.rel < $1.rel }, cues, lists))
        }
        let total = all.reduce(0) { $0 + $1.1.count }; var done = 0; await progress(0, total)
        for (_, audio, cues, lists) in all {
            // cue sheets claim the audio file they describe
            var claimed: [String: (CueSheet, [CueSheet.Entry], String)] = [:]
            let byLower = Dictionary(audio.map { ($0.rel.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            for c in cues {
                guard let d = try? Data(contentsOf: c.url), let s = CueSheet(text: CueSheet.decode(d)) else { continue }
                let dir = (c.rel as NSString).deletingLastPathComponent
                for (file, es) in Dictionary(grouping: s.entries, by: \.file) {
                    var hit = byLower[PlaylistFile.resolve(file, relativeTo: dir).lowercased()]
                    if hit == nil { // renamed or re-encoded: same name with another extension, or the only audio file beside the sheet
                        let stems = [(file as NSString).deletingPathExtension, ((c.rel as NSString).lastPathComponent as NSString).deletingPathExtension].map { ($0.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? $0).lowercased() }
                        let near = audio.filter { ($0.rel as NSString).deletingLastPathComponent == dir }
                        hit = near.first { stems.contains((($0.rel as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()) } ?? (near.count == 1 && Set(s.entries.map(\.file)).count == 1 ? near[0] : nil)
                    }
                    if let h = hit, es.count > 1 { claimed[h.rel] = (s, es, c.rel + "@\(c.date.timeIntervalSince1970)") }
                }
            }
            // a few files at a time: tags are small, disks and providers are the limit
            var batch: [Track] = []; var it = audio.makeIterator()
            await withTaskGroup(of: (Found, [Track], String?).self) { g in
                func next() -> Bool {
                    guard let f = it.next() else { return false }
                    let c = claimed[f.rel], prev = old[f.loc.key]
                    g.addTask { Self.read(f, claim: c, old: prev) }
                    return true
                }
                for _ in 0..<4 { _ = next() }
                for await (f, ts, err) in g {
                    done += 1; res.tracks += ts; batch += ts.filter { t in !(old[f.loc.key]?.contains { $0.id == t.id } ?? false) }
                    if let e = err { res.failures.append((f.rel, e)) }
                    if done % 12 == 0 || done == total { await progress(done, total) }
                    if batch.count >= 200 { await partial(batch); batch = [] }
                    _ = next()
                }
            }
            for l in lists {
                guard let d = try? Data(contentsOf: l.url) else { continue }
                let dir = (l.rel as NSString).deletingLastPathComponent; let here = Dictionary(grouping: res.tracks.filter { !$0.location.isRemote }, by: { Self.path($0.location).lowercased() })
                let names = Dictionary(grouping: res.tracks, by: { $0.location.fileName.lowercased() })
                let ids = PlaylistFile.read(d, ext: (l.rel as NSString).pathExtension.lowercased()).flatMap { line -> [String] in
                    if line.contains("://"), !line.hasPrefix("file:") { return [] }
                    let p = PlaylistFile.resolve(line, relativeTo: dir).lowercased()
                    if let t = here[p] { return t.map(\.id) }
                    if let t = names[(p as NSString).lastPathComponent], Set(t.map(\.location)).count == 1 { return t.map(\.id) }
                    return []
                }
                guard !ids.isEmpty else { continue }
                let h = Array(Insecure.MD5.hash(data: Data(l.loc.key.utf8)))
                let id = UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
                res.playlists.append((Playlist(id: id, name: ((l.rel as NSString).lastPathComponent as NSString).deletingPathExtension, tracks: ids), l.date.timeIntervalSince1970))
            }
        }
        await progress(total, total)
        return res
    }

    private static let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
    private static func path(_ l: Location) -> String { switch l { case .local(let p), .folder(_, let p), .remote(_, let p): return p; case .url(let u): return u } }

    private static func read(_ f: Found, claim: (CueSheet, [CueSheet.Entry], String)?, old: [Track]?) -> (Found, [Track], String?) {
        // Still in iCloud: list it by name instead of downloading a whole library. It is read properly once the file is here.
        if f.cloud { if let o = old { return (f, o, nil) }; var t = Track(location: f.loc); t.size = f.size; t.modified = .distantPast; t.album = ((f.rel as NSString).deletingLastPathComponent as NSString).lastPathComponent; return (f, [t], nil) }
        if let o = old, let first = o.first, first.size == f.size, abs(first.modified.timeIntervalSince(f.date)) < 1.5 {
            let external = first.cue.map { !$0.hasPrefix("embedded") && !$0.hasPrefix("chapters") } ?? false
            if claim == nil ? !external : first.cue == claim!.2 { return (f, o, nil) }
        }
        let encoding = old?.first?.textEncoding
        do { return (f, try expand(f.loc, path: f.url.path, size: f.size, date: f.date, claim: claim, encoding: encoding), nil) }
        catch { return (f, [], TagReader.explain(error)) }
    }

    /// One file can hold several tracks: cue sheets, chapters, sub-songs, SACD areas.
    static func expand(_ loc: Location, path: String?, io: ByteStream? = nil, size: Int64, date: Date, claim: (CueSheet, [CueSheet.Entry], String)? = nil, encoding: String? = nil) throws -> [Track] {
        let ext = loc.ext; let raw = try TagReader.probe(path: path, io: io, ext: ext)
        var base = Track(location: loc); base.size = size; base.modified = date; TagReader.apply(raw, to: &base, encoding: encoding)
        guard base.duration > 0.05 || raw.info.live || base.lossless else { throw TagReader.Failure(message: L("err_empty_audio")) }
        if let (s, es, src) = claim { return s.tracks(from: base, entries: es, source: src) }
        if let txt = TagReader.longText(raw, prefixes: ["cuesheet"], encoding: base.textEncoding), let s = CueSheet(text: txt), s.entries.count > 1 { return s.tracks(from: base, entries: s.entries, source: "embedded") }
        if raw.chapters.count > 1, ["mka", "mkv", "webm", "ogg", "opus", "flac"].contains(ext) {
            return raw.chapters.enumerated().map { i, c in var t = base; t.cue = "chapters"; t.start = c.start; t.end = c.end; t.duration = c.end - c.start; t.title = c.title.isEmpty ? L("track_n", i + 1) : c.title; t.trackNo = i + 1; t.trackTotal = raw.chapters.count; if base.album.isEmpty { t.album = base.title }; return t }
        }
        let n = Int(raw.info.subsongs)
        guard n > 1 else { return [base] }
        if base.backend == "FFmpeg" { // several audio streams in one container
            return (0..<min(n, 32)).compactMap { i in guard let r = try? TagReader.probe(path: path, io: io, ext: ext, subsong: i) else { return nil }; var t = base; TagReader.apply(r, to: &t, encoding: encoding); t.subsong = i; if i > 0 { t.title = base.displayTitle + " · \(t.codecLabel) \(t.channels) ch" }; return t }
        }
        return (0..<min(n, 512)).compactMap { i in
            guard let r = try? TagReader.probe(path: path, io: io, ext: ext, subsong: i) else { return nil }
            var t = Track(location: loc); t.size = size; t.modified = date; TagReader.apply(r, to: &t, encoding: encoding); t.subsong = i
            if t.album.isEmpty { t.album = base.title.isEmpty ? (loc.fileName as NSString).deletingPathExtension : base.title }
            if t.trackNo == 0 { t.trackNo = i + 1 }
            if t.title.isEmpty { t.title = L("track_n", i + 1) }
            if t.extra["sacd_area"] == "multichannel" { t.album += " [\(t.channels == 6 ? "5.1" : "\(t.channels) ch")]" }
            return t
        }
    }
}
