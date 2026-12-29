import AVFoundation
import MediaPlayer
import Observation
import UIKit
import SwiftUI

enum RepeatMode: Int, Codable { case off, all, one }

@MainActor @Observable final class Player {
    static let shared = Player()
    enum State { case idle, loading, playing, paused }
    struct Item: Identifiable, Hashable { let id = UUID(); var track: Track; static func == (a: Item, b: Item) -> Bool { a.id == b.id }; func hash(into h: inout Hasher) { h.combine(id) } }
    struct Path: Equatable {
        var source = "", process = "", output = "", device = "", direct = false
        /// For the narrow line on the player: the first two steps and how many more there are.
        var short: String { let a = process.components(separatedBy: " · "); return a.count > 2 ? a.prefix(2).joined(separator: " · ") + " +\(a.count - 2)" : process }
    }

    private(set) var queue: [Item] = []
    private(set) var index: Int? = nil
    private(set) var state = State.idle
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var path = Path()
    private(set) var shuffle = false
    private(set) var waveform: [Float] = []
    private(set) var chapters: [(start: Double, end: Double, title: String)] = []
    private(set) var lyrics: Lyrics? = nil
    private(set) var loop: ClosedRange<Double>? = nil
    private(set) var loopStart: Double? = nil
    private(set) var live = false
    var repeatMode = RepeatMode.off { didSet { if repeatMode != oldValue { dropNext(); publish(); persist() } } }
    var message: String? = nil
    var sleepAt: Date? = nil
    var sleepAfterTrack = false { didSet { if sleepAfterTrack != oldValue { dropNext() } } }
    var current: Track? { index.flatMap { queue.indices.contains($0) ? queue[$0].track : nil } }
    var isPlaying: Bool { state == .playing || (state == .loading && wantsPlay) }
    var upNext: [Item] { guard let i = index, i + 1 < queue.count else { return [] }; return Array(queue[(i + 1)...]) }

    @ObservationIgnored let output = AudioOutput()
    @ObservationIgnored private let engine = DispatchQueue(label: "overtone.engine", qos: .userInitiated)
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var serial: Int32 = 0
    @ObservationIgnored private var currentSerial: Int32 = -1
    @ObservationIgnored private var nextSerial: Int32? = nil
    @ObservationIgnored private var nextItem: UUID? = nil
    @ObservationIgnored private var playing: (info: OTInfo, gain: Float)? = nil
    @ObservationIgnored private var nextPlaying: (info: OTInfo, gain: Float)? = nil
    @ObservationIgnored private var engineSpeed = 1.0
    @ObservationIgnored private var preparing = false
    @ObservationIgnored private var nextBlocked = false
    @ObservationIgnored private var streams: [Int32: ByteStream] = [:]
    @ObservationIgnored private var timer: DispatchSourceTimer? = nil
    @ObservationIgnored private var wantsPlay = false
    @ObservationIgnored private var failuresInRow = 0
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var original: [Item]? = nil
    @ObservationIgnored private var counted = false
    @ObservationIgnored private var outRate = 0.0
    @ObservationIgnored private var outDoP = false
    @ObservationIgnored private var learned: [String: Double] = [:]
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var sideTask: Task<Void, Never>? = nil
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var loadedImpulse: String? = nil
    @ObservationIgnored private var background: UIBackgroundTaskIdentifier = .invalid

    private init() {
        let s = Settings.shared
        s.onSound = { [weak self] in guard let self else { return }; self.applySound(); if self.outDoP, !self.dopWanted, !self.sdmWanted { self.reopen() } }   // effects need PCM
        s.onSpeed = { [weak self] in self?.applySpeed() }
        s.onOutput = { [weak self] in self?.reopen() }
        remoteCommands(); observe(); applySound()
        if let sf = Self.soundFont() { ot_set_soundfont(sf) }
    }
    static func soundFont() -> String? {
        let mine = (try? FileManager.default.contentsOfDirectory(at: Paths.soundfonts, includingPropertiesForKeys: nil))?.first { ["sf2", "sf3"].contains($0.pathExtension.lowercased()) }
        return mine?.path ?? Bundle.main.path(forResource: "GeneralUser-GS", ofType: "sf2")
    }
    private func onEngine<T: Sendable>(_ f: @escaping @Sendable () -> T) async -> T { await withCheckedContinuation { c in engine.async { c.resume(returning: f()) } } }

    // MARK: queue
    func play(_ tracks: [Track], at i: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        let items = tracks.map { Item(track: $0) }
        if shuffled || shuffle {
            shuffle = true; original = items; let first = shuffled ? Int.random(in: items.indices) : min(max(0, i), items.count - 1)
            var rest = items; let f = rest.remove(at: first); queue = [f] + rest.shuffled(); start(0)
        } else { original = nil; queue = items; start(min(max(0, i), items.count - 1)) }
    }
    func playNext(_ ts: [Track]) { insert(ts, at: (index ?? -1) + 1) }
    func append(_ ts: [Track]) { insert(ts, at: queue.count) }
    private func insert(_ ts: [Track], at i: Int) {
        let items = ts.map { Item(track: $0) }; guard !items.isEmpty else { return }
        let empty = queue.isEmpty; queue.insert(contentsOf: items, at: min(i, queue.count)); original?.append(contentsOf: items); dropNext(); persist()
        if empty { start(0, play: false) }
    }
    func move(from: IndexSet, to: Int) { // offsets inside `upNext`
        guard let i = index else { return }; var u = upNext; u.move(fromOffsets: from, toOffset: to); queue = Array(queue[...i]) + u; dropNext(); persist()
    }
    func removeUpNext(at o: IndexSet) { guard let i = index else { return }; for k in o.sorted(by: >) where i + 1 + k < queue.count { let x = queue.remove(at: i + 1 + k); original?.removeAll { $0 == x } }; dropNext(); persist() }
    func clearUpNext() { guard let i = index else { return }; queue = Array(queue[...i]); original = nil; shuffle = false; dropNext(); persist() }
    func jump(to item: Item) { if let i = queue.firstIndex(of: item) { start(i) } }
    func toggleShuffle() {
        guard let i = index else { shuffle.toggle(); return }
        if shuffle { shuffle = false; if let o = original, let k = o.firstIndex(of: queue[i]) { queue = o; index = k }; original = nil }
        else { shuffle = true; original = queue; queue = Array(queue[...i]) + Array(queue[(i + 1)...]).shuffled() }
        dropNext(); publish(); persist()
    }
    /// Tag edits show up at once in what is playing.
    func refresh(_ t: Track) { for i in queue.indices where queue[i].track.id == t.id { queue[i].track = t }; if current?.id == t.id { publish(art: true) } }

    // MARK: transport
    func toggle() { isPlaying ? pause() : resume() }
    func resume() {
        guard current != nil else { return }
        wantsPlay = true
        if state == .paused, currentSerial == serialOfLoaded {
            if output.running { carryOn() } else { wake() }
        } else if state != .loading { start(index!, from: position) }
    }
    @ObservationIgnored private var waking = false
    /// Starts the audio hardware again. That can take a moment, so it happens off the main thread, like every other call that touches the unit.
    private func wake() {
        guard !waking, index != nil else { return }; waking = true; let my = token, o = output
        Task { let ok = await onEngine { (try? o.activate()) != nil && o.start() }; waking = false; guard my == token, wantsPlay else { return }; if ok { carryOn() } else { start(index!, from: position) } }
    }
    private func carryOn() { ot_player_pause(output.player, false); state = .playing; tick(true); publish() }
    @ObservationIgnored private var serialOfLoaded: Int32 = -2
    func pause() {
        wantsPlay = false; guard state == .playing else { publish(); return }
        ot_player_pause(output.player, true); state = .paused; publish(); persist(); saveResume()
        let t = token; DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in guard let self, self.token == t, self.state == .paused else { return }; let o = self.output; self.engine.async { o.stop() }; self.tick(false) }
    }
    func next() { guard let i = index else { return }; if i + 1 < queue.count { start(i + 1) } else if repeatMode == .all { start(0) } else { finish() } }
    func previous() { guard let i = index else { return }; if position > 4 || i == 0 && repeatMode != .all { seek(0) } else { start(i > 0 ? i - 1 : queue.count - 1) } }
    func seek(_ t: Double) {
        guard current != nil, !live else { return }
        let p = min(max(0, t), max(0, duration - 0.3)); position = p
        if state == .idle || state == .loading || serialOfLoaded != currentSerial { if state == .loading { start(index!, from: p, play: wantsPlay) } else { persist(); publish() }; return }
        if let l = loop, !l.contains(p) { clearLoop() }
        ot_player_seek(output.player, p); if nextSerial != nil { dropNext() }; publish(); persist()
    }
    func skip(_ d: Double) { seek(position + d) }
    func markLoop() {
        if loop != nil { clearLoop(); return }
        if let a = loopStart { let b = position; if b > a + 0.3 { loop = a...b; ot_player_set_loop(output.player, a, b) }; loopStart = nil } else { loopStart = position }
    }
    private func clearLoop() { loop = nil; loopStart = nil; ot_player_set_loop(output.player, 0, 0) }
    func livePosition() -> Double { guard state == .playing else { return position }; var s = OTStatus(); ot_player_status(output.player, &s); return s.serial == currentSerial ? s.position : position }

    // MARK: opening
    private func gain(_ t: Track) -> Float {
        let s = Settings.shared; guard !s.bitPerfect, s.loudness != .off else { return 0 }
        let sameAlbum = !shuffle && queue.count > 1 && queue.allSatisfy { $0.track.albumKey == t.albumKey }
        let g: Double?; switch s.loudness { case .album: g = t.albumGain ?? t.trackGain; case .track: g = t.trackGain ?? t.albumGain; default: g = sameAlbum ? t.albumGain ?? t.trackGain : t.trackGain ?? t.albumGain }
        guard var v = g else { return 0 }
        v += s.loudnessTarget + 18; if let p = t.trackPeak, p > 0 { v = min(v, -20 * log10(p)) } else { v = min(v, 0) }
        return Float(max(-30, min(15, v)))
    }
    private struct Plan: Sendable, Equatable { var rate: Double; var dop: Bool }
    private func plan(_ info: OTInfo, wantDoP: Bool, wantSDM: Bool) -> Plan {
        let s = Settings.shared
        if info.is_dsd { return wantDoP && info.dop_capable ? Plan(rate: Double(info.dsd_rate) / 16, dop: true) : Plan(rate: Double(s.dsdRate), dop: false) }
        if wantSDM { return Plan(rate: Double(176400 * s.pcmDSD / 64), dop: true) }
        return Plan(rate: Double(min(max(info.sample_rate, 8000), 768000)), dop: false)
    }
    private var speedNow: Double { Settings.shared.bitPerfect ? 1 : Settings.shared.speed }
    private var effectsOn: Bool { Settings.shared.sound.touchesSignal && !Settings.shared.bitPerfect }
    private var dopWanted: Bool { Settings.shared.dop && output.route.isUSB && !effectsOn && speedNow == 1 }
    /// Turning PCM into DSD changes the signal, so it stays off while effects are passed over.
    private var sdmWanted: Bool { let s = Settings.shared; return s.pcmDSD > 0 && !s.bitPerfect && !s.sound.touchesSignal && s.speed == 1 && (output.route.isUSB || Self.pretendUSB) }
    static let pretendUSB = ProcessInfo.processInfo.arguments.contains("-pretend-usb")   // the checks have no DAC

    private struct Opened: @unchecked Sendable { var voice: OpaquePointer; var info: OTInfo; var stream: ByteStream?; var gain: Float }
    private struct OpenError: Error { var text: String; var refused = false }
    private nonisolated static func openVoice(_ what: Playable, _ t: Track, serial: Int32, gain: Float, raw: Bool, register: @escaping @Sendable (ByteStream) -> Void) -> Result<Opened, OpenError> {
        var stream: ByteStream? = nil, path: String? = nil
        switch what {
        case .missing(let m): return .failure(OpenError(text: m))
        case .path(let p): guard FileManager.default.fileExists(atPath: p) else { return .failure(OpenError(text: L("err_missing"))) }; path = p
        case .cloud: return .failure(OpenError(text: L("err_server_gone")))
        case .feed(let f): let b = ByteStream(f); register(b); guard b.open() else { return .failure(OpenError(text: b.failure ?? L("err_network"), refused: b.refused)) }; stream = b
        }
        var ext = t.location.ext
        if let c = stream?.contentType.lowercased(), ext.isEmpty || ext.count > 5 { ext = c.contains("mpeg") ? "mp3" : c.contains("aac") ? "aac" : c.contains("ogg") ? "ogg" : c.contains("flac") ? "flac" : ext }
        var info = OTInfo(), err = [CChar](repeating: 0, count: 256)
        let v: OpaquePointer? = (path ?? "").withCString { p in ext.withCString { x in
            var i = OTItem(path: path == nil ? nil : p, io: stream?.pointer, ext: x, subsong: Int32(t.subsong), start: t.start, end: t.end, gain_db: gain, serial: serial, raw_dsd: raw)
            return ot_voice_open(&i, &info, &err, 256)
        } }
        guard let v else { return .failure(OpenError(text: TagReader.explain(TagReader.Failure(message: String(cString: err))))) }
        return .success(Opened(voice: v, info: info, stream: stream, gain: gain))
    }
    private func open(_ t: Track, raw: Bool, serial n: Int32, again: Bool = false) async -> Result<Opened, OpenError> {
        var what = Sources.shared.playable(t.location); let g = gain(t)
        if case .cloud(let s, let p) = what { do { what = .feed(try await Remote(s).feed(p)) } catch { return .failure(OpenError(text: error.localizedDescription)) } }
        let how = what
        var cloud: Server? = nil; if case .cloud(let s, _) = Sources.shared.playable(t.location) { cloud = s }
        let reg: @Sendable (ByteStream) -> Void = { b in Task { @MainActor in Player.shared.streams[n] = b } }
        let r = await Task.detached(priority: .userInitiated) { Self.openVoice(how, t, serial: n, gain: g, raw: raw, register: reg) }.value
        guard !again, let s = cloud, Remote(s).canRenew, case .failure(let e) = r, e.refused else { return r }
        try? await Remote(s).renew(); return await open(t, raw: raw, serial: n, again: true)   // the key was withdrawn early: one more try with a fresh one
    }

    private func start(_ i: Int, from pos: Double? = nil, play: Bool = true) {
        guard queue.indices.contains(i) else { return }
        saveResume(); token += 1; let my = token; let t = queue[i].track; let fresh = index != i || pos == nil
        index = i; wantsPlay = play; state = .loading; duration = t.duration; live = false; clearLoop(); dropNext(discard: true)
        let long = t.duration > 1200 && Settings.shared.resumeLong ? Library.shared.stat(t.id).resume : 0
        let from = pos ?? (long > 10 && long < t.duration - 30 ? long : 0); position = from
        if fresh { waveform = []; chapters = []; lyrics = nil; counted = false; retries = 0; publish(art: true) } else { publish() }
        for (_, s) in streams { s.cancel() }
        if state == .loading { ot_player_pause(output.player, true) }
        if !play { state = .paused; serialOfLoaded = -2; if fresh { loadSide(t, my) }; persist(); publish(); let o = output; engine.async { o.stop() }; return }
        serial += 1; let n = serial; beginBackground()
        Task {
            var r = await open(t, raw: dopWanted, serial: n)
            guard my == token else { discard(r, n); return }
            if case .failure(let e) = r { fail(e.text, t); endBackground(); return }
            guard case .success(var o) = r else { return }
            let sess = output; if await onEngine({ (try? sess.activate()) == nil }) { message = L("err_audio_session") }
            guard my == token else { discard(r, n); return }
            Settings.shared.switchDevice(output.route.uid)
            var p = plan(o.info, wantDoP: dopWanted, wantSDM: sdmWanted)
            let out = output, asked = p.rate; var actual = await onEngine { out.negotiate(asked) }; if Self.pretendUSB { actual = asked }
            if p.dop && abs(actual - p.rate) > 1 { // the DAC refused: decode to PCM instead
                discard(r, n); serial += 1; let m = serial; r = await open(t, raw: false, serial: m)
                guard my == token else { discard(r, m); return }
                guard case .success(let o2) = r else { fail(L("err_open"), t); endBackground(); return }
                o = o2; p = plan(o.info, wantDoP: false, wantSDM: false); let rate = p.rate; actual = await onEngine { out.negotiate(rate) }
            }
            guard my == token else { discard(r, serial); return }
            learned["\(output.route.uid)|\(Int(p.rate))"] = actual
            let voice = o.voice, dop = p.dop, startAt = from, use = serial, pl = out.player, rate = actual, seekable = !o.info.live
            let ok = await onEngine { () -> Bool in
                out.stop(); guard out.configure(rate: rate) else { ot_voice_close(voice); return false }
                ot_voice_set_output(voice, Int32(rate), 2, dop); ot_player_start(pl, voice, seekable ? startAt : 0); ot_player_pause(pl, true); return true
            }
            guard my == token else { return }
            guard ok else { fail(L("err_audio_session"), t); endBackground(); return }
            currentSerial = use; serialOfLoaded = use; outRate = actual; outDoP = dop; live = o.info.live; failuresInRow = 0
            prune(keep: [use]); if o.info.duration > 0, t.end <= t.start { duration = max(0, o.info.duration - t.start) }
            if t.duration <= 0 || t.sampleRate == 0 || t.codec.isEmpty { adopt(o.info, i) }
            playing = (o.info, dop ? 0 : o.gain); describe(); applyImpulse()
            let want = wantsPlay, running = want ? await onEngine { out.start() } : false; guard my == token else { return }
            state = .paused
            if wantsPlay { if running { ot_player_pause(pl, false); state = .playing } else if want { wantsPlay = false; message = L("err_audio_session") } else { resume() } }
            tick(true); publish(art: fresh); persist(); endBackground(); if fresh { loadSide(t, my) }
        }
    }
    private func discard(_ r: Result<Opened, OpenError>, _ n: Int32) { if case .success(let o) = r { let v = o.voice; o.stream?.cancel(); engine.async { ot_voice_close(v) } }; streams[n]?.cancel(); streams[n] = nil }
    private func prune(keep: [Int32]) { for (k, s) in streams where !keep.contains(k) { s.cancel(); streams[k] = nil } }
    private func adopt(_ info: OTInfo, _ i: Int) {
        guard queue.indices.contains(i) else { return }; var raw = RawTags(); raw.info = info; var t = queue[i].track; let keep = t; TagReader.apply(raw, to: &t)
        t.title = keep.title; t.artist = keep.artist; t.album = keep.album; t.albumArtist = keep.albumArtist; t.date = keep.date; t.genre = keep.genre; t.trackNo = keep.trackNo; t.trackGain = keep.trackGain; t.albumGain = keep.albumGain; t.extra = keep.extra; t.discNo = keep.discNo; if t.duration <= 0 { t.duration = keep.duration }; queue[i].track = t
    }
    private func fail(_ why: String, _ t: Track) {
        state = .paused; message = "\(t.displayTitle): \(why)"; failuresInRow += 1; serialOfLoaded = -2; publish()
        if wantsPlay, failuresInRow < 5, let i = index, i + 1 < queue.count { let my = token; DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in guard let self, self.token == my else { return }; self.start(i + 1) } } else { wantsPlay = false }
    }

    // MARK: gapless
    private func nextIndex() -> Int? { guard let i = index else { return nil }; if repeatMode == .one { return i }; if sleepAfterTrack { return nil }; if i + 1 < queue.count { return i + 1 }; return repeatMode == .all && !queue.isEmpty ? 0 : nil }
    private func dropNext(discard: Bool = false) {
        nextItem = nil; nextBlocked = false; preparing = false
        if let n = nextSerial { nextSerial = nil; if !discard { let p = output.player; engine.async { ot_player_set_next(p, nil) } }; if n != currentSerial { streams[n]?.cancel(); streams[n] = nil } }
    }
    private func prepareNext() {
        guard !preparing, nextSerial == nil, !nextBlocked, let i = nextIndex(), !live else { return }
        let t = queue[i].track, id = queue[i].id, my = token; preparing = true; serial += 1; let n = serial, raw = outDoP && dopWanted, sdm = outDoP && sdmWanted
        Task {
            let r = await open(t, raw: raw, serial: n)
            guard my == token, preparing, let k = nextIndex(), queue[k].id == id else { discard(r, n); if my == token { preparing = false }; return }
            preparing = false
            guard case .success(let o) = r else { nextBlocked = true; return }
            let p = plan(o.info, wantDoP: raw, wantSDM: sdm); let rate = p.rate == outRate ? outRate : learned["\(output.route.uid)|\(Int(p.rate))"] ?? -1
            guard abs(rate - outRate) < 1, p.dop == outDoP else { discard(r, n); nextBlocked = true; return }
            nextSerial = n; nextItem = id; nextPlaying = (o.info, p.dop ? 0 : o.gain); let v = o.voice, pl = output.player, hz = Int32(outRate), dop = p.dop
            engine.async { ot_voice_set_output(v, hz, 2, dop); ot_player_set_next(pl, v) }
        }
    }

    // MARK: clockwork
    private func tick(_ on: Bool) {
        if !on { timer?.cancel(); timer = nil; return }; guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main); t.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(20)); t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.beat() } }; t.resume(); timer = t
    }
    private func beat() {
        ticks += 1
        if let s = sleepAt, Date() >= s { sleepAt = nil; pause(); return }
        guard state == .playing else { return }
        if !output.running { wake(); return }   // stopped underneath us
        var s = OTStatus(); ot_player_status(output.player, &s)
        if let n = nextSerial, s.serial == n { advance(n) }
        guard s.serial == currentSerial else { return }
        if abs(position - s.position) > 0.04 { position = live ? s.position : min(s.position, max(duration, s.position - 0.5)) }
        if !counted, position > min(30, max(2, duration * 0.5)), let t = current { counted = true; Library.shared.played(t) }
        if ticks % 50 == 0 { saveResume(); persist() }
        if ticks % 3 == 0 { Outside.shared.beat(self) }
        if ticks % 100 == 0 { publish() }
        if position > 1.5 || duration < 4 { prepareNext() }
        if Int(s.state) == OT_ENDED { ended() }
    }
    private func advance(_ n: Int32) {
        guard let i = nextIndex() else { return }
        if repeatMode != .one { saveResume(finished: true) }
        currentSerial = n; serialOfLoaded = n; nextSerial = nil; nextItem = nil; nextBlocked = false; token += 1; let my = token
        let same = index == i; index = i; let t = queue[i].track; position = 0; duration = t.duration; counted = false; loop = nil; loopStart = nil
        if !same { waveform = []; chapters = []; lyrics = nil }
        if let x = nextPlaying { playing = x; nextPlaying = nil }; describe(); prune(keep: [n]); publish(art: !same); persist(); if !same { loadSide(t, my) }
    }
    private func ended() {
        // a dropped connection looks like an early end
        if let t = current, t.location.isRemote, !live, duration > 10, position < duration - 6, retries < 3 { retries += 1; start(index!, from: position); return }
        saveResume(finished: true)
        if sleepAfterTrack { sleepAfterTrack = false; stopAtEnd(); if let i = nextIndex() { start(i, play: false) } else { finish() }; return }
        if let i = nextIndex() { start(i, from: 0) } else { finish() }
    }
    private func finish() { stopAtEnd(); position = 0; if !queue.isEmpty { index = 0; duration = queue[0].track.duration; waveform = []; lyrics = nil; chapters = []; loadSide(queue[0].track, token) }; publish(art: true); persist() }
    private func stopAtEnd() { token += 1; wantsPlay = false; dropNext(discard: true); state = queue.isEmpty ? .idle : .paused; serialOfLoaded = -2; let o = output; engine.async { o.stop(); ot_player_stop(o.player) }; tick(false) }

    private func reopen() { applySound(); guard index != nil, serialOfLoaded == currentSerial else { return }; start(index!, from: position, play: isPlaying) }
    private func applySound() {
        let s = Settings.shared; var p = s.sound.params; p.enabled = effectsOn   // nothing set: not even the limiter touches the signal
        ot_player_set_dsp(output.player, &p); ot_player_set_crossfade(output.player, s.bitPerfect ? 0 : s.crossfade); setSpeed(); applyImpulse(); label()
    }
    private func setSpeed() { if speedNow != engineSpeed { engineSpeed = speedNow; ot_player_set_speed(output.player, engineSpeed) } }
    private func applyImpulse() {
        let want = Settings.shared.sound.impulse.map { "\($0)|\(Int(outRate))" }; guard want != loadedImpulse, outRate > 0 || want == nil else { return }; loadedImpulse = want
        let p = output.player, f = Settings.shared.sound.impulse.map { Paths.impulses.appendingPathComponent($0).path }
        engine.async { if let f { if !ot_player_load_ir(p, f) { Task { @MainActor in Player.shared.message = L("err_impulse"); Settings.shared.sound.impulse = nil } } } else { _ = ot_player_load_ir(p, nil) } }
    }
    private func applySpeed() { setSpeed(); label(); if outDoP != (dopWanted && current?.isDSD == true || sdmWanted && current?.isDSD == false), outDoP || Settings.shared.dop || Settings.shared.pcmDSD > 0 { reopen() }; publish() }
    private func describe() { path = Path(source: current?.spec ?? "", output: "\(Track.khz(Int(outRate))) kHz", device: output.route.name); label() }
    /// Says everything that happens to the samples on their way out, and calls them bit-perfect only when nothing does.
    private func label() {
        guard let (i, gain) = playing, serialOfLoaded == currentSerial else { return }; let s = Settings.shared
        if outDoP { path.process = i.is_dsd ? L("path_dop") : L("path_to_dsd", s.pcmDSD); path.direct = i.is_dsd; return }
        var a: [String] = []
        if i.is_dsd { a.append("PCM") }; if effectsOn { a.append(L("path_dsp")) }; if gain != 0 { a.append(L("loudness")) }; if speedNow != 1 { a.append(times(speedNow)) }
        if s.crossfade > 0, !s.bitPerfect { a.append(L("crossfade")) }; if i.channels > 2 { a.append(L("path_downmix")) }
        if !i.is_dsd, abs(Double(i.sample_rate) - outRate) > 1 { a.append(L("path_resample")) }
        let exact = i.lossless && (i.is_float ? i.bits <= 32 : i.bits <= 24) && output.route.isUSB
        path.direct = a.isEmpty; path.process = !a.isEmpty ? a.joined(separator: " · ") : exact ? L("path_exact") : L("path_none")
    }

    // MARK: lyrics, chapters, outline
    private func loadSide(_ t: Track, _ my: Int) {
        sideTask?.cancel(); let file = Sources.shared.fileURL(t.location)?.path
        sideTask = Task {
            let r = await Task.detached(priority: .utility) { () -> (Lyrics?, [(start: Double, end: Double, title: String)]) in
                guard let p = file else { return (nil, []) }; var ly: Lyrics? = nil
                let stem = (p as NSString).deletingPathExtension
                for c in [stem + ".lrc", stem + ".LRC", stem + ".ttml", ((p as NSString).deletingLastPathComponent as NSString).appendingPathComponent(t.displayTitle + ".lrc")] { if let d = FileManager.default.contents(atPath: c), let l = Lyrics.parse(CueSheet.decode(d)) { ly = l; break } }
                let raw = try? TagReader.probe(path: p, ext: t.location.ext, subsong: t.subsong)
                if ly == nil, let raw, let s = TagReader.longText(raw, prefixes: ["lyrics", "unsyncedlyrics", "syncedlyrics", "uslt", "wm/lyrics", "©lyr"], encoding: t.textEncoding) { ly = Lyrics.parse(s) }
                return (ly, t.cue == nil ? raw?.chapters ?? [] : [])
            }.value
            guard !Task.isCancelled, my == token else { return }
            lyrics = r.0; chapters = r.1.count > 1 ? r.1 : []
            guard let p = file, t.duration > 1, t.duration < 3 * 3600 else { return }
            let w = await Outline.shared.get(t, path: p); if !Task.isCancelled, my == token { waveform = w }
        }
    }
    func reloadLyrics() { if let t = current { loadSide(t, token) } }

    // MARK: system
    private func observe() {
        let n = NotificationCenter.default
        n.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] x in
            let type = (x.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init), opt = (x.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated { guard let self else { return }
                if type == .began { self.interrupted = self.isPlaying; if self.isPlaying { self.pause() }; let o = self.output; self.engine.async { o.stop() } }
                else if self.interrupted { self.interrupted = false; if opt.contains(.shouldResume) { self.resume() } }
            }
        }
        n.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] x in
            let why = (x.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated { guard let self else { return }
                switch why {
                case .oldDeviceUnavailable: if self.isPlaying { self.pause() }; self.routeChanged()
                case .newDeviceAvailable, .override: self.routeChanged()
                default: self.path.device = self.output.route.name
                }
            }
        }
        n.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { guard let self else { return }; let o = self.output; self.engine.async { o.teardown() }; self.outRate = 0; if let i = self.index { self.start(i, from: self.position, play: false) } } }
        n.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.saveResume(); self?.persist(now: true); Settings.shared.save(); Library.shared.flushUser() } }
    }
    private func routeChanged() { Settings.shared.switchDevice(output.route.uid); path.device = output.route.name; guard index != nil, serialOfLoaded == currentSerial else { return }; start(index!, from: position, play: isPlaying) }
    private func beginBackground() { guard background == .invalid else { return }; background = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.endBackground() } } }
    private func endBackground() { if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid } }

    private func remoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { _ in MainActor.assumeIsolated { Player.shared.resume() }; return .success }
        c.pauseCommand.addTarget { _ in MainActor.assumeIsolated { Player.shared.pause() }; return .success }
        c.stopCommand.addTarget { _ in MainActor.assumeIsolated { Player.shared.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { _ in MainActor.assumeIsolated { Player.shared.toggle() }; return .success }
        c.nextTrackCommand.addTarget { _ in MainActor.assumeIsolated { Player.shared.next() }; return .success }
        c.previousTrackCommand.addTarget { _ in MainActor.assumeIsolated { Player.shared.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { e in guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }; let t = e.positionTime; MainActor.assumeIsolated { Player.shared.seek(t) }; return .success }
        c.changeRepeatModeCommand.addTarget { e in guard let e = e as? MPChangeRepeatModeCommandEvent else { return .commandFailed }; let m = e.repeatType; MainActor.assumeIsolated { Player.shared.repeatMode = m == .one ? .one : m == .all ? .all : .off }; return .success }
        c.changeShuffleModeCommand.addTarget { e in guard let e = e as? MPChangeShuffleModeCommandEvent else { return .commandFailed }; let on = e.shuffleType != .off; MainActor.assumeIsolated { if Player.shared.shuffle != on { Player.shared.toggleShuffle() } }; return .success }
    }
    private func publish(art: Bool = false) {
        let c = MPNowPlayingInfoCenter.default(); guard let t = current else { c.nowPlayingInfo = nil; Outside.shared.update(self); return }
        var i = c.nowPlayingInfo ?? [:]
        i[MPMediaItemPropertyTitle] = t.displayTitle; i[MPMediaItemPropertyArtist] = t.displayArtist; i[MPMediaItemPropertyAlbumTitle] = t.album; i[MPMediaItemPropertyComposer] = t.composer
        i[MPMediaItemPropertyPlaybackDuration] = duration; i[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position; i[MPNowPlayingInfoPropertyPlaybackRate] = state == .playing ? Settings.shared.speed : 0; i[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Settings.shared.speed
        i[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue; i[MPNowPlayingInfoPropertyIsLiveStream] = live; i[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index ?? 0; i[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
        if art { i[MPMediaItemPropertyArtwork] = nil }
        c.nowPlayingInfo = i; let r = MPRemoteCommandCenter.shared(); r.changeRepeatModeCommand.currentRepeatType = repeatMode == .one ? .one : repeatMode == .all ? .all : .off; r.changeShuffleModeCommand.currentShuffleType = shuffle ? .items : .off
        Outside.shared.update(self)
        if art { let q = t.art(600), id = t.id; Task { let v = await ArtworkStore.shared.cover(q); guard self.current?.id == id else { return }; c.nowPlayingInfo?[MPMediaItemPropertyArtwork] = Self.artwork(v.image) } }
    }
    private nonisolated static func artwork(_ i: UIImage) -> MPMediaItemArtwork { MPMediaItemArtwork(boundsSize: i.size) { _ in i } }

    // MARK: memory
    private struct Saved: Codable { var tracks: [Track]; var index: Int; var position: Double; var shuffle: Bool; var repeatMode: RepeatMode }
    private static var file: URL { Paths.support.appendingPathComponent("queue.plist") }
    @ObservationIgnored private var persistTask: Task<Void, Never>? = nil
    private func persist(now: Bool = false) {
        guard let i = index else { return }; let from = max(0, i - 50), part = Array(queue[from..<min(queue.count, i + 1000)])
        let s = Saved(tracks: part.map(\.track), index: i - from, position: position, shuffle: shuffle, repeatMode: repeatMode), f = Self.file
        let w: @Sendable () -> Void = { let e = PropertyListEncoder(); e.outputFormat = .binary; if let d = try? e.encode(s) { try? d.write(to: f, options: .atomic) } }
        persistTask?.cancel(); if now { w(); return }
        persistTask = Task.detached(priority: .utility) { try? await Task.sleep(for: .milliseconds(800)); if !Task.isCancelled { w() } }
    }
    func restore() {
        guard queue.isEmpty, let d = try? Data(contentsOf: Self.file), let s = try? PropertyListDecoder().decode(Saved.self, from: d), s.tracks.indices.contains(s.index) else { return }
        queue = s.tracks.map { Item(track: Library.shared.tracks[$0.id] ?? $0) }; shuffle = s.shuffle; repeatMode = s.repeatMode; index = s.index; let t = queue[s.index].track
        position = min(s.position, max(0, t.duration - 1)); duration = t.duration; state = .paused; serialOfLoaded = -2; loadSide(t, token); publish(art: true)
    }
    private func saveResume(finished: Bool = false) { guard let t = current, t.duration > 1200, Settings.shared.resumeLong else { return }; Library.shared.remember(t, at: finished || position > t.duration - 30 ? 0 : position) }
}

/// Loudness outlines for the scrubber, computed once per track and kept on disk.
actor Outline {
    static let shared = Outline()
    static let count = 180
    func get(_ t: Track, path: String) async -> [Float] {
        let f = Paths.caches.appendingPathComponent("w" + String(Chladni.seed(t.id + "\(t.modified.timeIntervalSince1970)"), radix: 36) + ".wave")
        if let d = try? Data(contentsOf: f), d.count == Self.count { return d.map { Float($0) / 255 } }
        final class Flag: @unchecked Sendable { var stop = false }; let flag = Flag()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) { () -> [Float] in
                var out = [Float](repeating: 0, count: Self.count)
                let ok = path.withCString { p in t.location.ext.withCString { x in
                    var i = OTItem(path: p, io: nil, ext: x, subsong: Int32(t.subsong), start: t.start, end: t.end, gain_db: 0, serial: 0, raw_dsd: false)
                    return ot_waveform(&i, &out, Int32(Self.count), Unmanaged.passUnretained(flag).toOpaque()) { c, _ in !Unmanaged<Flag>.fromOpaque(c!).takeUnretainedValue().stop }
                } }
                guard ok, !flag.stop else { return [] }
                try? Data(out.map { UInt8(max(0, min(255, $0 * 255))) }).write(to: f); return out
            }.value
        } onCancel: { flag.stop = true }
    }
}
