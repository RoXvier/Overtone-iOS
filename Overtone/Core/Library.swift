import Foundation
import Observation

struct Stat: Codable { var plays = 0; var last: Date? = nil; var fav = false; var resume = 0.0 }

struct LibraryIndex: Sendable {
    var albums: [AlbumRef] = [], artists: [Group] = [], composers: [Group] = [], genres: [Group] = [], specs: [Group] = [], songs: [String] = []
    var search: [String: String] = [:]
    struct Group: Identifiable, Hashable, Sendable { var id: String { name }; var name: String; var tracks: [String]; var albums: Int; var letter: String }

    static func fold(_ s: String) -> String { (s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil) }
    static func latin(_ s: String) -> String { (s.applyingTransform(.toLatin, reverse: false) ?? s).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
    static func letter(_ s: String) -> String { guard let c = latin(s).first(where: { $0.isLetter || $0.isNumber }) else { return "#" }; let u = String(c).uppercased(); return u >= "A" && u <= "Z" ? u : "#" }

    static func build(_ all: [Track]) -> LibraryIndex {
        var x = LibraryIndex(); var by: [String: [Track]] = [:]
        for t in all { by[t.albumKey, default: []].append(t) }
        var latinCache: [String: String] = [:]
        func key(_ s: String) -> String { if let v = latinCache[s] { return v }; let v = latin(s); latinCache[s] = v; return v }
        x.albums = by.map { k, ts in
            let s = ts.sorted { ($0.discNo, $0.trackNo, $0.location.key, $0.subsong, $0.start) < ($1.discNo, $1.trackNo, $1.location.key, $1.subsong, $1.start) }, f = s[0]
            let artists = Set(s.map(\.artist)); let who = !f.albumArtist.isEmpty ? f.albumArtist : artists.count == 1 ? f.displayArtist : L("various_artists")
            let title = f.album.isEmpty ? ((f.location.directory as NSString).lastPathComponent.isEmpty ? L("loose_files") : (f.location.directory as NSString).lastPathComponent) : f.album
            return AlbumRef(id: k, title: title, artist: who, year: f.year, tracks: s, added: s.map(\.added).max() ?? .distantPast)
        }.sorted { (key($0.title), $0.id) < (key($1.title), $1.id) }
        func groups(_ f: (Track) -> [String]) -> [Group] {
            var g: [String: [Track]] = [:]; for t in all { for n in f(t) where !n.isEmpty { g[n, default: []].append(t) } }
            return g.map { n, ts in Group(name: n, tracks: ts.sorted { ($0.albumKey, $0.discNo, $0.trackNo, $0.start) < ($1.albumKey, $1.discNo, $1.trackNo, $1.start) }.map(\.id), albums: Set(ts.map(\.albumKey)).count, letter: letter(n)) }.sorted { (key($0.name), $0.name) < (key($1.name), $1.name) }
        }
        func split(_ s: String) -> [String] { s.components(separatedBy: CharacterSet(charactersIn: ";\u{0}")).flatMap { $0.components(separatedBy: " / ") }.map { $0.trimmingCharacters(in: .whitespaces) } }
        x.artists = groups { t in Array(Set(split(t.albumArtist.isEmpty || t.albumArtist == L("various_artists") ? t.displayArtist : t.albumArtist) + split(t.artist))) }
        x.composers = groups { split($0.composer) }; x.genres = groups { split($0.genre) }; x.specs = groups { t in t.isDSD ? ["DSD"] + [t.spec] : [t.codecLabel] + (t.isHiRes ? ["Hi-Res"] : []) }
        x.songs = all.sorted { (key($0.displayTitle), $0.id) < (key($1.displayTitle), $1.id) }.map(\.id)
        for t in all {
            let raw = [t.displayTitle, t.artist, t.albumArtist, t.album, t.composer].filter { !$0.isEmpty }.joined(separator: " ")
            let lat = latin(raw), words = lat.split(separator: " ")
            x.search[t.id] = fold(raw) + "\u{1}" + lat.replacingOccurrences(of: " ", with: "") + "\u{1}" + String(words.compactMap(\.first))
        }
        return x
    }
}

@MainActor @Observable final class Library {
    static let shared = Library()
    private(set) var tracks: [String: Track] = [:]
    private(set) var index = LibraryIndex()
    var playlists: [Playlist] = [] { didSet { saveUser() } }
    var smart: [SmartList] = [] { didSet { saveUser() } }
    private(set) var stats: [String: Stat] = [:]
    private(set) var scanning = false
    private(set) var scanned = 0
    private(set) var total = 0
    private(set) var failures: [(path: String, reason: String)] = []
    private(set) var loaded = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var imported: [String: Seen] = [:]   // playlist files already taken in, and the state they were in

    nonisolated static let audioExtensions: Set<String> = {
        let odd: Set<String> = ["bin", "dat", "txt", "ini", "xml", "json", "png", "jpg", "jpeg", "gif", "bmp", "zip", "rar", "7z", "gz", "raw", "data", "lst", "str", "str2", "p", "h", "c", "o", "pdf", "exe", "dll", "log", "md", "html", "db", "nfo", "cue", "lrc", "m3u", "m3u8", "pls", "bak", "tmp", "ts", "mov", "avi", "flv", "mpg", "mpeg", "wmv", "vob", "m4v", "sf2", "sf3", "img", "ram", "cda", "sng", "ico", "csv", "doc", "rtf", "plist", "isd", "idx", "bk", "map", "sb", "sr", "ss", "sm", "lib", "a", "app", "psd", "tif", "tiff", "webp", "heic", "svg", ""]
        return Set(String(cString: ot_extensions()).lowercased().components(separatedBy: ",")).subtracting(odd)
    }()

    // MARK: storage
    private struct UserData: Codable { var stats: [String: Stat] = [:]; var playlists: [Playlist] = []; var imported: [String: Seen]? = nil; var smart: [SmartList]? = nil }
    private struct Seen: Codable { var stamp: Double; var count: Int }
    nonisolated private static var file: URL { Paths.support.appendingPathComponent("library.plist") }
    nonisolated private static var userFile: URL { Paths.support.appendingPathComponent("user.plist") }

    func load() async {
        guard !loaded else { return }
        let r = await Task.detached { () -> ([Track], UserData, LibraryIndex) in
            let ts = (try? Data(contentsOf: Self.file)).flatMap { try? PropertyListDecoder().decode([Track].self, from: $0) } ?? []
            let u = (try? Data(contentsOf: Self.userFile)).flatMap { try? PropertyListDecoder().decode(UserData.self, from: $0) } ?? UserData()
            return (ts, u, LibraryIndex.build(ts))
        }.value
        tracks = Dictionary(r.0.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }); index = r.2; stats = r.1.stats; imported = r.1.imported ?? [:]; playlists = r.1.playlists; smart = r.1.smart ?? []; loaded = true
    }
    @ObservationIgnored private var trackTask: Task<Void, Never>? = nil
    nonisolated private static let disk = DispatchQueue(label: "library.disk", qos: .utility)
    /// Writes happen one after another, so an older copy can never land on top of a newer one.
    private func saveTracks() {
        trackTask?.cancel(); trackTask = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { writeTracks() } }
    }
    private func writeTracks() { let a = Array(tracks.values), f = Self.file; Self.disk.async { let e = PropertyListEncoder(); e.outputFormat = .binary; if let d = try? e.encode(a) { try? d.write(to: f, options: .atomic) } } }
    @ObservationIgnored private var userTask: Task<Void, Never>? = nil
    private func saveUser() {
        guard loaded else { return }
        userTask?.cancel(); userTask = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { flushUser() } }
    }
    func flushUser() { guard loaded else { return }; let u = UserData(stats: stats, playlists: playlists, imported: imported, smart: smart); let e = PropertyListEncoder(); e.outputFormat = .binary; if let d = try? e.encode(u) { try? d.write(to: Self.userFile, options: .atomic) } }

    func stat(_ id: String) -> Stat { stats[id] ?? Stat() }
    func toggleFav(_ t: Track) { stats[t.id, default: Stat()].fav.toggle(); saveUser() }
    func played(_ t: Track) { stats[t.id, default: Stat()].plays += 1; stats[t.id]!.last = Date(); saveUser() }
    func remember(_ t: Track, at p: Double) { if stats[t.id]?.resume != p { stats[t.id, default: Stat()].resume = p; saveUser() } }

    func resolve(_ ids: [String]) -> [Track] { ids.compactMap { tracks[$0] } }
    func album(_ key: String) -> AlbumRef? { index.albums.first { $0.id == key } }
    var favourites: [Track] { index.songs.filter { stats[$0]?.fav == true }.compactMap { tracks[$0] } }
    var mostPlayed: [Track] { stats.filter { $0.value.plays > 0 }.sorted { ($0.value.plays, $0.key) > ($1.value.plays, $1.key) }.prefix(100).compactMap { tracks[$0.key] } }
    var recentAlbums: [AlbumRef] { index.albums.sorted { ($0.added, $0.id) > ($1.added, $1.id) } }

    func search(_ q: String) -> [Track] {
        let f = LibraryIndex.fold(q).split(separator: " ").map(String.init); guard !f.isEmpty else { return [] }
        return index.songs.filter { id in guard let k = index.search[id] else { return false }; return f.allSatisfy { k.contains($0) } }.compactMap { tracks[$0] }
    }

    // MARK: changes
    func add(_ ts: [Track]) { for t in ts { tracks[t.id] = t }; reindex(); saveTracks() }
    func update(_ t: Track) { tracks[t.id] = t; reindex(); saveTracks() }
    func remove(_ ids: [String]) { for i in ids { tracks[i] = nil }; reindex(); saveTracks() }
    /// Playlists, plays and the star of copies about to go move over to the one that stays.
    func inherit(from gone: [Track], to keep: Track) {
        let ids = Set(gone.map(\.id)); for i in playlists.indices where playlists[i].tracks.contains(where: ids.contains) { playlists[i].tracks = playlists[i].tracks.map { ids.contains($0) ? keep.id : $0 } }
        for id in ids { guard let o = stats[id] else { continue }; var s = stat(keep.id); s.plays += o.plays; s.fav = s.fav || o.fav; s.last = [s.last, o.last].compactMap { $0 }.max(); stats[keep.id] = s; stats[id] = nil }; saveUser()
    }
    /// Deletes files of the app and of linked folders for good. Cue sheet pieces keep their file. Returns how many could not be deleted.
    func erase(_ ts: [Track]) -> Int {
        var gone: [String] = [], failed = 0
        for t in ts { guard t.cue == nil, let u = Sources.shared.fileURL(t.location) else { failed += 1; continue }; do { try FileManager.default.removeItem(at: u); gone += tracks.values.filter { $0.location == t.location }.map(\.id) } catch { failed += 1 } }
        remove(gone); return failed
    }
    func removeAll(where f: (Track) -> Bool) { remove(tracks.values.filter(f).map(\.id)) }
    @ObservationIgnored private var indexTask: Task<Void, Never>? = nil
    private func reindex() {
        let a = Array(tracks.values); indexTask?.cancel()
        indexTask = Task { let x = await Task.detached(priority: .userInitiated) { LibraryIndex.build(a) }.value; if !Task.isCancelled { index = x } }
    }

    // MARK: scanning
    struct Root: Sendable { var url: URL; var make: @Sendable (String) -> Location }
    func rescan() {
        guard loaded else { return }
        if scanning { again = true; return }
        scanning = true; scanned = 0; total = 0; failures = []
        var roots = [Root(url: Paths.documents, make: { .local($0) })]
        for f in Sources.shared.folders { if let u = Sources.shared.open[f.id] { let id = f.id; roots.append(Root(url: u, make: { .folder(id, $0) })) } }
        let old = Dictionary(grouping: tracks.values.filter { !$0.location.isRemote }, by: { $0.location.key })
        let covered = roots.map(\.url.path)
        Task.detached(priority: .userInitiated) {
            let result = await Scanner(roots: roots, old: old) { n, t in await MainActor.run { Library.shared.scanned = n; Library.shared.total = t } } partial: { ts in await MainActor.run { Library.shared.add(ts) } }.run()
            await MainActor.run { Library.shared.finish(result, reachable: covered) }
        }
    }
    private func finish(_ r: Scanner.Result, reachable: [String]) {
        // keep entries of folders that could not be reached this time
        let gone = Set(Sources.shared.folders.map(\.id)).subtracting(Sources.shared.open.keys)
        var next = tracks.filter { _, t in if t.location.isRemote { return true }; if case .folder(let id, _) = t.location { return gone.contains(id) || r.unreadable.contains(id) }; return false }
        for t in r.tracks { var t = t; if let o = tracks[t.id] { t.added = o.added; if t.trackGain == nil { t.trackGain = o.trackGain; t.trackPeak = o.trackPeak; t.albumGain = o.albumGain }; if t.dynamicRange == nil { t.dynamicRange = o.dynamicRange } }; next[t.id] = t }
        tracks = next; failures = r.failures; reindex(); saveTracks()
        // A playlist file is read again only after it changed, so edits and deletions made in the app stay.
        for (p, stamp) in r.playlists {
            let k = p.id.uuidString, was = imported[k], mine = playlists.first { $0.id == p.id }
            // or when songs it names have turned up since and nobody touched it
            guard was == nil || was!.stamp != stamp || (p.tracks.count > was!.count && mine?.tracks.count == was!.count) else { continue }
            imported[k] = Seen(stamp: stamp, count: p.tracks.count); if let i = playlists.firstIndex(where: { $0.id == p.id }) { playlists[i].tracks = p.tracks } else { playlists.append(p) }
        }
        scanning = false
        if again { again = false; rescan() }
    }
}
