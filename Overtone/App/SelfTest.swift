import Foundation
import AVFoundation

/// Runs inside the simulator during automated checks and writes `selftest.txt` into Documents.
@MainActor enum SelfTest {
    private static var log: [String] = [], bad = 0
    private static func check(_ ok: Bool, _ what: String) { if !ok { bad += 1 }; log.append((ok ? "ok    " : "FAIL  ") + what); try? log.joined(separator: "\n").write(to: Paths.documents.appendingPathComponent("selftest.txt"), atomically: true, encoding: .utf8) }
    private static func wait(_ s: Double = 6, _ f: () -> Bool) async -> Bool { let end = Date().addingTimeInterval(s); while Date() < end { if f() { return true }; try? await Task.sleep(for: .milliseconds(50)) }; return f() }

    static func run() async {
        let l = Library.shared, p = Player.shared, s = Settings.shared; p.pause()
        texts(); formats()
        check(l.failures.count == l.failures.filter { $0.path.contains("broken") || $0.path.hasSuffix("t.it") || $0.path.hasSuffix("t.adx") }.count /* two samples in the set are faulty themselves */, "only the damaged files are unreadable: \(l.failures.map { "\($0.path): \($0.reason)" })")
        let cue = l.tracks.values.filter { $0.album == "CUE 整轨" }.sorted { $0.trackNo < $1.trackNo }
        check(cue.count == 3 && cue.first?.title == "第一段" && abs((cue.dropFirst().first?.start ?? 0) - 4) < 0.02, "cue sheet split: \(cue.map { "\($0.title)@\($0.start)" })")
        check(l.playlists.contains { $0.name == "清单" && $0.tracks.count == 3 }, "m3u8 playlist picked up: \(l.playlists.map { "\($0.name) \($0.tracks.count)" })")
        let g = l.tracks.values.first { $0.location.fileName == "gbk.mp3" }; check(g?.title == "海拔一千二" && g?.artist == "雾港三重奏", "legacy text repaired: \(g?.title ?? "-") / \(g?.artist ?? "-") [\(g?.textEncoding ?? "-")]")
        check(!l.search("haiba").isEmpty && !l.search("海拔").isEmpty && !l.search("hbyqe").isEmpty, "search by hanzi, pinyin and initials"); check(!l.search("霧港").isEmpty, "traditional query finds simplified text")
        // every format really plays
        let quiet: Set<String> = ["t.shn", "t.ape", "t.mptm", "t.xm"] // these samples are silent or start silent
        for t in l.tracks.values.filter({ $0.location.directory == "格式" && $0.duration > 0.5 }).sorted(by: { $0.location.fileName < $1.location.fileName }) {
            p.play([t]); let ok = await wait(8) { p.state == .playing && p.position > 0.35 }; var st = OTStatus(); ot_player_status(p.output.player, &st)
            check(ok && (st.rms.0 > 0.01 || quiet.contains(t.location.fileName)), "plays \(t.location.fileName) [\(t.spec)] level \(String(format: "%.3f", st.rms.0)) \(p.path.process) \(p.path.output) \(p.message ?? "")"); p.message = nil
        }
        // transport
        let a = l.index.albums.filter { $0.title == "板面图形" }.max { $0.tracks.count < $1.tracks.count }?.tracks ?? []; check(a.count >= 3, "test album present: \(a.count)"); guard a.count >= 3 else { finish(); return }
        p.play(a); check(await wait { p.state == .playing && p.position > 0.3 }, "album starts"); p.pause(); let at = p.position; try? await Task.sleep(for: .milliseconds(500)); check(p.state == .paused && abs(p.position - at) < 0.05, "pause holds the position"); p.resume(); check(await wait { p.state == .playing && p.position > at + 0.3 }, "resume continues")
        p.seek(5); check(await wait { p.position > 5.2 && p.position < 7 }, "seek forward: \(p.position)"); p.seek(1); check(await wait { p.position > 1.2 && p.position < 2.5 }, "seek back: \(p.position)")
        p.next(); check(await wait { p.current?.id == a[1].id && p.state == .playing && p.position > 0.2 }, "next"); p.seek(4.5); p.previous(); check(await wait { p.current?.id == a[1].id && p.position < 1.5 }, "previous restarts first"); p.previous(); check(await wait { p.current?.id == a[0].id && p.state == .playing }, "previous goes back")
        check(await wait { p.state == .playing && p.position > 2 }, "runs on"); p.seek(p.duration - 2.2); check(await wait(8) { p.current?.id == a[1].id && p.state == .playing && p.position > 0.2 }, "moves to the next track by itself: \(p.current?.title ?? "-") \(p.position)"); var u = OTStatus(); ot_player_status(p.output.player, &u); check(u.underruns == 0, "no dropouts across the change: \(u.underruns)")
        p.repeatMode = .one; p.seek(p.duration - 2.2); try? await Task.sleep(for: .seconds(4)); check(p.current?.id == a[1].id && p.position < 4 && p.state == .playing, "repeat one: \(p.position)"); p.repeatMode = .off
        p.toggleShuffle(); check(p.queue.count == a.count && Set(p.queue.map(\.track.id)) == Set(a.map(\.id)) && p.current?.id == a[1].id, "shuffle keeps every track"); p.toggleShuffle(); check(p.queue.map(\.track.id) == a.map(\.id) && p.index == 1, "unshuffle restores the order")
        p.playNext([a[0]]); check(p.queue[2].track.id == a[0].id, "play next"); p.removeUpNext(at: IndexSet(integer: 0)); check(p.queue.map(\.track.id) == a.map(\.id), "remove from queue")
        for v in [1.5, 0.75, 1.0] { s.speed = v; let q = p.position, t0 = Date(); try? await Task.sleep(for: .seconds(1.6)); let r = (p.position - q) / Date().timeIntervalSince(t0); check(abs(r - v) < 0.35, "speed \(v): ran at \(String(format: "%.2f", r))") }
        s.sound.enabled = true; s.sound.bands[5].gain = -12; check(p.path.process == L("path_dsp"), "path shows processing: \(p.path.process)"); s.speed = 1.5; s.crossfade = 3; check(p.path.process.contains(L("path_dsp")) && p.path.process.contains(times(1.5)) && p.path.process.contains(L("crossfade")), "path lists every step: \(p.path.process) | \(p.path.short)")
        s.bitPerfect = true; check(await wait { p.state == .playing && plain(p) }, "bypass passes over all of it: \(p.path.process)"); let q0 = p.position, t1 = Date(); try? await Task.sleep(for: .seconds(1.2)); check(abs((p.position - q0) / Date().timeIntervalSince(t1) - 1) < 0.3, "bypass plays at normal speed"); s.bitPerfect = false; check(await wait { p.state == .playing && p.path.process.contains(L("path_dsp")) }, "effects come back: \(p.path.process)")
        s.speed = 1; s.crossfade = 0; s.sound = SoundSettings(); s.sound.enabled = true; check(plain(p), "a flat equalizer is no effect: \(p.path.process)"); s.sound = SoundSettings(); check(s.loudness == .off, "loudness is off by default")
        p.sleepAfterTrack = true; check(await wait { p.state == .playing }, "playing again"); p.seek(p.duration - 1.2); check(await wait(6) { p.state == .paused }, "sleep after track"); check(!p.sleepAfterTrack, "sleep resets"); check(p.current?.id != nil && p.position < 0.5, "waits at the start of the next track: \(p.current?.title ?? "-") \(p.position)")
        check(await wait(10) { !p.waveform.isEmpty }, "waveform computed: \(p.waveform.count)"); p.play(a, at: 1); check(await wait { (p.lyrics?.lines.count ?? 0) > 2 && p.lyrics?.synced == true }, "lyrics found: \(p.lyrics?.lines.count ?? 0)")
        await modulating(a); smart(l); await duplicates(l, a[0]); glance(); await tagging(l); archives(); await drives(); finish()
    }
    /// Nothing but, on a device that cannot follow the file, another sample rate.
    private static func plain(_ p: Player) -> Bool { [L("path_none"), L("path_exact"), L("path_resample")].contains(p.path.process) }
    private static func finish() { check(bad == 0, "finished, \(bad) problems"); log.append("DONE"); try? log.joined(separator: "\n").write(to: Paths.documents.appendingPathComponent("selftest.txt"), atomically: true, encoding: .utf8) }

    private static func modulating(_ a: [Track]) async {
        guard Player.pretendUSB else { return }; let p = Player.shared, s = Settings.shared; s.pcmDSD = 64; p.play(a)
        var ok = await wait(8) { p.state == .playing && p.position > 1 }; var st = OTStatus(); ot_player_status(p.output.player, &st)
        check(ok && p.path.process == L("path_to_dsd", 64) && st.rms.0 > 0.01, "PCM to DSD64: \(p.path.process) | \(p.path.output) level \(String(format: "%.3f", st.rms.0)) \(p.message ?? "")")
        p.seek(p.duration - 2.2); ok = await wait(8) { p.current?.id == a[1].id && p.state == .playing && p.position > 0.3 }; ot_player_status(p.output.player, &st); check(ok && p.path.process == L("path_to_dsd", 64) && st.underruns == 0, "stays DSD across tracks, dropouts \(st.underruns)")
        s.sound.enabled = true; s.sound.bands[5].gain = -6; ok = await wait(8) { p.state == .playing && p.path.process == L("path_dsp") }; check(ok, "equalizer brings PCM back: \(p.path.process)"); s.sound = SoundSettings()
        s.pcmDSD = 128; p.play(a, at: 2); ok = await wait(8) { p.state == .playing && p.position > 0.5 }; check(ok && p.path.process == L("path_to_dsd", 128), "PCM to DSD128: \(p.path.process) | \(p.path.output)"); s.pcmDSD = 0; p.play(a); ok = await wait(8) { p.state == .playing && p.position > 0.3 }; check(ok && plain(p), "off again: \(p.path.process)")
    }
    private static func smart(_ l: Library) {
        let all = Array(l.tracks.values), now = Date(); func n(_ r: [SmartRule], any: Bool = false) -> Set<String> { Set(SmartList(all: !any, rules: r).pick(all, l.stats, now: now).map(\.id)) }; func want(_ f: (Track) -> Bool) -> Set<String> { Set(all.filter(f).map(\.id)) }
        let hi = want { $0.isHiRes }, fl = want { $0.codec == "flac" }; check(n([SmartRule(field: .hiRes, op: .yes)]) == hi && !hi.isEmpty, "smart: hi-res \(hi.count)"); check(n([SmartRule(field: .codec, op: .equals, value: "flac")]) == fl && !fl.isEmpty, "smart: format \(fl.count)")
        check(n([SmartRule(field: .hiRes, op: .yes), SmartRule(field: .codec, op: .contains, value: "FLAC")]) == hi.intersection(fl) && n([SmartRule(field: .hiRes, op: .yes), SmartRule(field: .codec, op: .contains, value: "FLAC")], any: true) == hi.union(fl), "smart: all and any")
        check(n([SmartRule(field: .artist, op: .contains, value: "霧港")]) == want { LibraryIndex.fold($0.artist).contains(LibraryIndex.fold("雾港")) }, "smart: traditional text finds simplified"); check(n([SmartRule(field: .added, op: .within, value: "1")]).count == all.count && n([SmartRule(field: .added, op: .before, value: "1")]).isEmpty, "smart: dates"); check(n([SmartRule(field: .genre, op: .contains, value: " ")]).count == all.count, "smart: an empty rule counts for nothing")
        check(n([SmartRule(field: .duration, op: .most, value: "0,1")]) == want { $0.duration <= 6 }, "smart: length with a decimal comma"); let r = SmartList(rules: [], order: .random, limit: 5), x = r.pick(all, l.stats, now: now), y = r.pick(all.shuffled(), l.stats, now: now), z = r.pick(all, l.stats, now: now.addingTimeInterval(86400)); check(x.count == 5 && x.map(\.id) == y.map(\.id) && x.map(\.id) != z.map(\.id), "smart: random order holds for a day")
        let e = SmartList(order: .title, down: false).pick(all, l.stats).map { LibraryIndex.latin($0.displayTitle) }; check(e == e.sorted(), "smart: sorted"); let m = SmartList.templates, back = (try? PropertyListEncoder().encode(m)).flatMap { try? PropertyListDecoder().decode([SmartList].self, from: $0) }; check(back == m, "smart: saved and read back")
    }
    private static func duplicates(_ l: Library, _ t: Track) async {
        guard let u = Sources.shared.fileURL(t.location) else { check(false, "file for duplicates"); return }; let fm = FileManager.default, dir = Paths.documents.appendingPathComponent("副本"); try? fm.createDirectory(at: dir, withIntermediateDirectories: true); let c = dir.appendingPathComponent("again.flac"); try? fm.copyItem(at: u, to: c)
        l.rescan(); _ = await wait(3) { l.scanning }; check(await wait(20) { !l.scanning && l.tracks.values.contains { $0.location.fileName == "again.flac" } }, "copy is in the library")
        let g = Duplicates.find(Array(l.tracks.values)).map { Duplicates.verify($0) { Sources.shared.fileURL($0) } }, mine = g.filter { $0.tracks.contains { $0.location.fileName == "again.flac" } }; check(mine.count == 1 && mine[0].tracks.count == 2 && mine[0].exact && mine[0].tracks[0].id == t.id, "duplicate found, identical, original first: \(g.map { "\($0.tracks[0].title) ×\($0.tracks.count)" })")
        guard let x = mine.first, x.tracks.count == 2 else { try? fm.removeItem(at: dir); return }; let d = x.tracks[1], list = Playlist(name: "dup", tracks: [d.id]), was = l.stat(t.id).plays; l.playlists.append(list); for _ in 0..<3 { l.played(d) }; l.toggleFav(d)
        l.inherit(from: [d], to: t); check(l.playlists.last?.tracks == [t.id] && l.stat(t.id).plays == was + 3 && l.stat(t.id).fav && l.stats[d.id] == nil, "the copy that stays inherits playlists, plays and star"); check(l.erase([d]) == 0 && !fm.fileExists(atPath: c.path) && fm.fileExists(atPath: u.path) && l.tracks[d.id] == nil && l.tracks[t.id] != nil, "only the copy is deleted")
        l.playlists.removeAll { $0.id == list.id }; l.toggleFav(t); try? fm.removeItem(at: dir)
    }
    private static func glance() {
        guard Glance.box != nil else { check(true, "no shared folder here: widgets show only their buttons"); return }; let g = Glance.read(); check(g?.id == Player.shared.current?.id && g?.title.isEmpty == false && Glance.cover.map { FileManager.default.fileExists(atPath: $0.path) } == true, "widgets know the song: \(g?.title ?? "-") \(g?.spec ?? "-")")
    }
    private static func tagging(_ l: Library) async {
        guard let t = l.tracks.values.first(where: { $0.location.fileName == "t.mp3" }), let u = Sources.shared.fileURL(t.location) else { check(false, "file for tagging"); return }
        let c = Paths.documents.appendingPathComponent("tagged.mp3"); try? FileManager.default.removeItem(at: c); try? FileManager.default.copyItem(at: u, to: c)
        let ok = InspectorView.write(c.path, [("title", "新标题 '测试'"), ("album_artist", "群星"), ("genre", "")], nil); var y = Track(location: .local("tagged.mp3")); if let r = try? TagReader.probe(path: c.path, ext: "mp3") { TagReader.apply(r, to: &y) }
        check(ok && y.title == "新标题 '测试'" && y.albumArtist == "群星" && y.artist == t.artist, "tags written: \(y.title) / \(y.albumArtist) / \(y.artist)"); try? FileManager.default.removeItem(at: c)
        l.rescan(); check(await wait(20) { !l.scanning }, "rescan finishes")
    }
    private static func drives() async {
        let a = ProcessInfo.processInfo.arguments; func arg(_ k: String) -> String? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        guard let port = arg("-mock").flatMap({ Int($0) }), let p = arg("-mockpass"), let s = arg("-mockshare") else { return }; await DriveTest.run(port: port, password: p, share: s) { check($0, $1) }
    }
    private static func archives() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("archives"), fm = FileManager.default; guard fm.fileExists(atPath: dir.path) else { return }
        for (f, want) in [("压缩包.zip", "压缩包/解压专辑/一号.opus"), ("seven.7z", "七号文件夹/二号.opus")] {
            let n = (try? Importer.unpack(dir.appendingPathComponent(f))) ?? -1, u = Paths.documents.appendingPathComponent(want); check(n > 0 && fm.fileExists(atPath: u.path), "unpacks \(f): \(n) files"); try? fm.removeItem(at: Paths.documents.appendingPathComponent(String(want.split(separator: "/")[0])))
        }
        check((try? Importer.unpack(dir.appendingPathComponent("damaged.zip"))) == nil, "damaged archive is refused"); check(!fm.fileExists(atPath: Paths.documents.deletingLastPathComponent().appendingPathComponent("逃逸.opus").path), "archive can't write outside its folder")
    }
    private static func texts() {
        let zh = "雾港三重奏"; for (e, s) in [("gb18030", zh), ("gb18030", "海拔一千二"), ("big5", "霧港三重奏"), ("big5", "周杰倫"), ("shift_jis", "ひらがなの歌"), ("shift_jis", "カタカナ"), ("euc-kr", "안녕하세요"), ("windows-1251", "Привет мир")] { let d = s.data(using: TextRepair.encoding(e))!; let latin = Data(String(d.map { Character(UnicodeScalar($0)) }).utf8); check(TextRepair.detect([d]).flatMap { TextRepair.decode(d, as: $0) } == s, "detects \(e): \(s) → \(TextRepair.detect([d]) ?? "-")"); check(TextRepair.detect([latin]).flatMap { x in TextRepair.legacyBytes(latin).flatMap { TextRepair.decode($0, as: x) } } == s, "detects \(e) read as Latin-1") }
        for s in ["Café del Mar", "Motörhead", "Sigur Rós – Ágætis byrjun", "Beyoncé"] { let d = Data(s.utf8); check((TextRepair.legacyBytes(d).flatMap { b in TextRepair.detect([d]).flatMap { TextRepair.decode(b, as: $0) } } ?? s) == s, "leaves \(s) alone") }
        check(TextRepair.detect([Data("正常的中文".utf8)]) == nil, "leaves UTF-8 Chinese alone")
    }
    private static func formats() {
        var t = Track(location: .local("A/B/x.flac")); t.title = "Song"; t.artist = "Ann"; t.album = "Rec"; t.trackNo = 3; t.codec = "flac"; t.lossless = true; t.bits = 24; t.sampleRate = 96000; t.extra["suffix"] = "CD"
        for (f, w) in [("%artist% - %title%", "Ann - Song"), ("%tracknumber%. %title%[ (%composer%)]", "03. Song"), ("$if(%composer%,yes,no)", "no"), ("$if(%suffix%,'['%suffix%']',)", "[CD]"), ("$upper(%artist%)|$num(%track number%,3)", "ANN|003"), ("%spec%", "FLAC 24/96"), ("$ifgreater(%bitspersample%,16,Hi-Res,CD)", "Hi-Res"), ("$if2(%composer%,%artist%)", "Ann"), ("$left(%title%,2)$right(%title%,1)", "Sog"), ("$if($strcmp(%codec%,FLAC),a,b)", "a"), ("%directoryname%", "B"), ("$replace(%album%,e,3)", "R3c")] { let r = TitleFormat(source: f).render(t); check(r == w, "format \(f) → \(r)") }
        let c = CueSheet(text: "PERFORMER \"P\"\nTITLE \"T\"\nFILE \"a.ape\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"One\"\n    INDEX 01 00:00:00\n  TRACK 02 AUDIO\n    TITLE \"Two\"\n    INDEX 00 03:58:00\n    INDEX 01 04:00:37\n"); check(c?.entries.count == 2 && abs((c?.entries[1].start ?? 0) - 240.4933) < 0.001 && c?.entries[0].end == c?.entries[1].start, "cue parser")
        let y = Lyrics.parse("[ti:x]\n[00:01.50]一\n[00:01.50]one\n[00:03.00][00:09.00]二\n[00:05.00]<00:05.00>三<00:05.50>四"); check(y?.lines.count == 4 && y?.lines[0].translation == "one" && y?.lines[2].words.count == 2 && y?.index(at: 3.2) == 1, "lyrics parser: \(y?.lines.count ?? 0)")
        let q = Settings.parseEQ("Preamp: -6.2 dB\nFilter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70\nFilter 2: ON PK Fc 2200 Hz Gain -3.1 dB Q 1.40", name: "h"); check(q?.bands.count == 2 && q?.preamp == -6.2 && q?.bands[0].type == 1 && q?.bands[1].gain == -3.1, "AutoEq import")
        check(PlaylistFile.resolve("..\\Music\\a.mp3", relativeTo: "Lists/x") == "Lists/Music/a.mp3", "playlist paths")
    }
}
