import SwiftUI
import PhotosUI

/// Everything about one file: what it is, what its tags say, how loud it is, and a way to repair and rewrite them.
struct InspectorView: View {
    let track: Track
    @Environment(Library.self) private var library; @Environment(Player.self) private var player; @Environment(\.dismiss) private var dismiss
    @State private var t: Track; @State private var original: Track; @State private var encoding = ""; @State private var garbled = false; @State private var raw: RawTags? = nil
    @State private var scan: OTScan? = nil; @State private var progress: Double? = nil; @State private var busy = false; @State private var problem: String? = nil; @State private var whole = false; @State private var photo: PhotosPickerItem? = nil; @State private var newCover: Data? = nil; @State private var lyric = ""; @State private var lyricWas = ""
    init(track: Track) { self.track = track; _t = State(initialValue: track); _original = State(initialValue: track) }
    private var editable: Bool { !track.location.isRemote && track.cue == nil && ["FFmpeg"].contains(track.backend) && !["wav64", "w64", "ac3", "eac3", "dts", "thd", "mlp", "caf", "au", "amr", "ts", "m2ts", "ra", "rm"].contains(track.location.ext) }
    private var peers: [Track] { library.album(original.albumKey)?.tracks.filter { $0.cue == nil && !$0.location.isRemote } ?? [] }
    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Group { if let d = newCover, let i = UIImage(data: d) { Image(uiImage: i).resizable().scaledToFill().frame(width: 104, height: 104).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous)) } else { ArtView(track: track, size: 104, radius: 20).frame(width: 104, height: 104) } }
                    VStack(alignment: .leading, spacing: 4) { Text(t.displayTitle).font(.title3.weight(.semibold)).lineLimit(3); Text([t.displayArtist, t.album].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(2); Text(track.spec).font(.footnote.weight(.semibold).monospacedDigit()) }
                }
                if editable { PhotosPicker(selection: $photo, matching: .images) { Label(L("change_cover"), systemImage: "photo") } }
            }
            if garbled || track.textEncoding != nil || !encoding.isEmpty { Section { LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) { ForEach(TextRepair.choices, id: \.id) { c in Button { choose(c.id) } label: { Text(c.name).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 44).background(encoding == c.id ? Color.primary : Color.quiet.opacity(0.14), in: Capsule()).foregroundStyle(encoding == c.id ? Color.ground : Color.primary) }.buttonStyle(.plain).accessibilityAddTraits(encoding == c.id ? .isSelected : []) } }.padding(.vertical, 4) } header: { Text(L("text_encoding")) } footer: { Text(L("text_encoding_text")) } }
            Section(L("tags")) {
                field("title", $t.title); field("artist", $t.artist); field("album", $t.album); field("album_artist", $t.albumArtist); field("composer", $t.composer); field("genre", $t.genre); field("date", $t.date); number("track_no", $t.trackNo); number("disc_no", $t.discNo); field("comment", $t.comment)
                if editable, peers.count > 1 { Toggle(L("apply_album", peers.count), isOn: $whole).tint(Color.signal) }
                if !editable { Text(track.cue != nil ? L("no_edit_cue") : L("no_edit")).font(.footnote).foregroundStyle(.secondary) }
            }
            if editable { Section(L("lyrics")) { TextField(L("lyrics_prompt"), text: $lyric, axis: .vertical).lineLimit(3...8).font(.callout) } }
            Section(L("technical")) {
                info("path_codec", [t.codecLabel, t.codec == t.codecLabel.lowercased() ? "" : t.codec, t.backend].filter { !$0.isEmpty }.joined(separator: " · ")); info("container", t.container)
                info("sample_rate", t.isDSD ? String(format: "%.4g MHz", Double(t.dsdRate) / 1e6) : t.sampleRate > 0 ? "\(Track.khz(t.sampleRate)) kHz" : ""); info("bit_depth", t.isDSD ? "1 bit" : t.bits > 0 ? "\(t.bits) bit\(t.isFloat ? " float" : "")" : ""); info("channels", t.channels > 0 ? "\(t.channels)" : ""); info("bit_rate", t.bitRate > 0 ? "\(t.bitRate / 1000) kbps" : ""); info("duration", clock(t.duration)); info("file_size", t.size > 0 ? ByteCountFormatter.string(fromByteCount: t.size, countStyle: .file) : "")
                info("place", Sources.shared.rootName(t.location) + " / " + (t.location.directory.isEmpty ? "" : t.location.directory + "/") + t.location.fileName); if let c = t.cue { info("cue", c == "embedded" ? L("cue_embedded") : c == "chapters" ? L("chapters") : (c.components(separatedBy: "@").first ?? c)) }
            }
            analysis
            if !t.extra.isEmpty { Section(L("other_fields")) { ForEach(t.extra.sorted { $0.key < $1.key }, id: \.key) { k, v in LabeledContent(k, value: v).textSelection(.enabled) } } }
        }
        .navigationTitle(L("file_info")).toolbarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("close"), systemImage: "xmark") { dismiss() } }; if editable { ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(L("save"), systemImage: "checkmark") { save() }.disabled(!dirty) } } } }
        .alert(L("save_failed"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button(L("ok")) {} } message: { Text(problem ?? "") }
        .task { await load() }
        .onChange(of: photo) { _, p in Task { if let d = try? await p?.loadTransferable(type: Data.self), let i = ArtworkStore.shrink(d, 1400) { newCover = i.jpegData(compressionQuality: 0.9) } } }
    }
    private var dirty: Bool { newCover != nil || lyric != lyricWas || edits(for: original).count > 0 || (!encoding.isEmpty && encoding != "utf-8" && garbled) }
    private func field(_ k: String, _ v: Binding<String>) -> some View { LabeledContent { if editable { TextField(L(k), text: v).multilineTextAlignment(.trailing) } else { Text(v.wrappedValue.isEmpty ? "–" : v.wrappedValue).textSelection(.enabled) } } label: { Text(L(k)) } }
    private func number(_ k: String, _ v: Binding<Int>) -> some View { field(k, Binding(get: { v.wrappedValue == 0 ? "" : String(v.wrappedValue) }, set: { v.wrappedValue = Int($0.filter(\.isNumber)) ?? 0 })).keyboardType(.numberPad) }
    @ViewBuilder private func info(_ k: String, _ v: String) -> some View { if !v.isEmpty { LabeledContent(L(k), value: v).textSelection(.enabled) } }

    @ViewBuilder private var analysis: some View {
        Section {
            if let s = scan {
                LabeledContent(L("loudness"), value: String(format: "%.1f LUFS", s.loudness_lufs)); LabeledContent(L("true_peak"), value: String(format: "%.1f dBTP", s.true_peak_db)); LabeledContent(L("loudness_range"), value: String(format: "%.1f LU", s.range_lu)); LabeledContent(L("dynamic_range"), value: "DR\(s.dynamic_range)"); LabeledContent(L("integrity"), value: s.errors == 0 ? L("no_errors") : L("n_errors", Int(s.errors)))
                VStack(alignment: .leading, spacing: 8) { Text(L("spectrum_to", String(format: "%.1f", s.cutoff_hz / 1000))).font(.footnote).foregroundStyle(.secondary); SpectrumPlot(scan: s).frame(height: 90) }.padding(.vertical, 4)
            } else if let p = progress { ProgressView(value: p) { Text(L("measuring")).font(.subheadline) }.tint(.primary) }
            else { Button { measure() } label: { Label(L("measure"), systemImage: "waveform.badge.magnifyingglass") }.disabled(track.location.isRemote) }
        } header: { Text(L("analysis")) } footer: { if scan == nil { Text(L("measure_text")) } }
    }
    struct SpectrumPlot: View {
        let scan: OTScan
        var body: some View { Canvas { c, s in var v = [Float](repeating: -160, count: 256); withUnsafeBytes(of: scan.spectrum) { r in let b = r.bindMemory(to: Float.self); for i in 0..<256 { v[i] = b[i] } }; let top = max(-60, v.max() ?? -60); var p = Path(); p.move(to: CGPoint(x: 0, y: s.height)); for i in 0..<256 { p.addLine(to: CGPoint(x: s.width * CGFloat(i) / 255, y: s.height * (1 - CGFloat(max(0, min(1, (v[i] + 120) / (top + 120))))))) }; p.addLine(to: CGPoint(x: s.width, y: s.height)); p.closeSubpath(); c.fill(p, with: .color(.signal)) }.accessibilityHidden(true) }
    }

    private func load() async {
        guard let u = Sources.shared.fileURL(track.location) else { return }; let ext = track.location.ext, sub = track.subsong
        let r = await Task.detached { try? TagReader.probe(path: u.path, ext: ext, subsong: sub) }.value; guard let r else { return }
        raw = r; garbled = r.values.contains { ["title", "artist", "album"].contains($0.key) && TextRepair.legacyBytes($0.data) != nil }; encoding = track.textEncoding ?? (garbled ? TextRepair.detect(r.values.map(\.data)) ?? "" : "")
        lyric = TagReader.longText(r, prefixes: ["lyrics", "unsyncedlyrics", "uslt", "wm/lyrics"], encoding: track.textEncoding) ?? ""; lyricWas = lyric
    }
    private func choose(_ id: String) { encoding = id; guard let r = raw else { return }; var x = t; TagReader.apply(r, to: &x, encoding: id); if track.cue == nil { t = x } else { t.artist = x.artist; t.album = x.album }; t.textEncoding = id }

    /// Only what changed, so untouched fields keep their stored form.
    private func edits(for o: Track) -> [(String, String)] {
        var e: [(String, String)] = []; func c(_ k: String, _ a: String, _ b: String) { if a != b { e.append((k, b)) } }
        c("title", o.title, t.title); c("artist", o.artist, t.artist); c("album", o.album, t.album); c("album_artist", o.albumArtist, t.albumArtist); c("composer", o.composer, t.composer); c("genre", o.genre, t.genre); c("date", o.date, t.date); c("comment", o.comment, t.comment)
        if o.trackNo != t.trackNo { e.append(("track", t.trackNo == 0 ? "" : t.trackTotal > 0 ? "\(t.trackNo)/\(t.trackTotal)" : "\(t.trackNo)")) }; if o.discNo != t.discNo { e.append(("disc", t.discNo == 0 ? "" : t.discTotal > 0 ? "\(t.discNo)/\(t.discTotal)" : "\(t.discNo)")) }
        return e
    }
    private func save() {
        busy = true; let mine = edits(for: original), shared = mine.filter { !["title", "track"].contains($0.0) }, list = whole ? peers : [track], cover = newCover, ly = lyric != lyricWas ? lyric : nil, enc = garbled && !encoding.isEmpty ? encoding : nil, me = track.id, now = t
        let jobs = list.compactMap { x in Sources.shared.fileURL(x.location).map { (x, $0) } }
        Task {
            let r = await Task.detached(priority: .userInitiated) { () -> ([Track], String?) in
                var out: [Track] = [], bad: String? = nil
                for (x, u) in jobs {
                    var e = x.id == me ? mine : shared
                    if let enc, let raw = try? TagReader.probe(path: u.path, ext: x.location.ext) { // rewrite every repaired field as Unicode
                        var y = x; TagReader.apply(raw, to: &y, encoding: enc); let z = x.id == me ? now : y
                        for (k, v) in [("title", z.title), ("artist", z.artist), ("album", z.album), ("album_artist", z.albumArtist), ("composer", z.composer), ("genre", z.genre), ("comment", z.comment)] where !v.isEmpty && !e.contains(where: { $0.0 == k }) { e.append((k, v)) }
                    }
                    if x.id == me, let ly { e.append(("lyrics", ly)) }
                    if Self.replace(u, e, cover) { var y = Track(location: x.location); let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]); y.size = Int64(v?.fileSize ?? 0); y.modified = v?.contentModificationDate ?? Date(); y.added = x.added; y.subsong = x.subsong; if let raw = try? TagReader.probe(path: u.path, ext: x.location.ext, subsong: x.subsong) { TagReader.apply(raw, to: &y); y.trackGain = y.trackGain ?? x.trackGain; y.albumGain = y.albumGain ?? x.albumGain; y.trackPeak = y.trackPeak ?? x.trackPeak; out.append(y) } } else { bad = u.lastPathComponent }
                }
                return (out, bad)
            }.value
            if !r.0.isEmpty { if cover != nil { for x in r.0 { await ArtworkStore.shared.forget(x.art(180).key) } }; library.add(r.0); for x in r.0 { player.refresh(x) }; if ly != nil { player.reloadLyrics() } }
            busy = false; if let b = r.1 { problem = L("save_failed_text", b) } else { dismiss() }
        }
    }
    /// Tags go into a copy that then takes the file's place, so a file that is playing, or a write that is cut short, never ends up damaged.
    nonisolated static func replace(_ u: URL, _ e: [(String, String)], _ cover: Data?) -> Bool {
        let fm = FileManager.default, tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(u.pathExtension); defer { try? fm.removeItem(at: tmp) }
        guard (try? fm.copyItem(at: u, to: tmp)) != nil, write(tmp.path, e, cover) else { return false }
        var ok = false, problem: NSError? = nil
        NSFileCoordinator().coordinate(writingItemAt: u, options: .forReplacing, error: &problem) { dst in
            if (try? fm.replaceItemAt(dst, withItemAt: tmp)) != nil { ok = true } else { ok = write(dst.path, e, cover) }   // some network drives can't swap files
        }
        return ok
    }
    nonisolated static func write(_ path: String, _ e: [(String, String)], _ cover: Data?) -> Bool {
        let keep = e.map { (strdup($0.0)!, strdup($0.1)!) }; defer { for (a, b) in keep { free(a); free(b) } }
        let c = keep.map { OTTagEdit(key: UnsafePointer($0.0), value: UnsafePointer($0.1)) }
        return c.withUnsafeBufferPointer { p in (cover ?? Data()).withUnsafeBytes { d in ot_write_tags(path, p.baseAddress, Int32(c.count), cover == nil ? nil : d.bindMemory(to: UInt8.self).baseAddress, Int32(cover?.count ?? 0), cover?.starts(with: [0x89, 0x50]) == true ? "image/png" : "image/jpeg", false) } }
    }
    private func measure() {
        guard let u = Sources.shared.fileURL(track.location) else { return }; progress = 0; let x = track
        final class Box: @unchecked Sendable { let f: @Sendable (Double) -> Void; init(_ f: @escaping @Sendable (Double) -> Void) { self.f = f } }
        let box = Box { v in Task { @MainActor in if scan == nil { progress = v } } }
        Task {
            let r = await Task.detached(priority: .userInitiated) { () -> OTScan? in var s = OTScan(); let ok = u.path.withCString { p in x.location.ext.withCString { e in var i = OTItem(path: p, io: nil, ext: e, subsong: Int32(x.subsong), start: x.start, end: x.end, gain_db: 0, serial: 0, raw_dsd: false); return ot_scan(&i, &s, Unmanaged.passUnretained(box).toOpaque()) { c, v in Unmanaged<Box>.fromOpaque(c!).takeUnretainedValue().f(v); return true } } }; return ok ? s : nil }.value
            progress = nil; guard let r else { problem = L("err_open"); return }; scan = r
            var y = library.tracks[track.id] ?? track; y.dynamicRange = Int(r.dynamic_range); if y.trackGain == nil, r.loudness_lufs > -70 { y.trackGain = -18 - r.loudness_lufs; y.trackPeak = pow(10, r.true_peak_db / 20) }; if library.tracks[track.id] != nil { library.update(y); player.refresh(y) }
        }
    }
}

struct ConvertView: View {
    let tracks: [Track]
    @Environment(\.dismiss) private var dismiss; @Environment(Library.self) private var library
    @AppStorage("convertFormat") private var format = "flac"; @AppStorage("convertBits") private var bits = 0; @AppStorage("convertRate") private var rate = 0; @AppStorage("convertKbps") private var kbps = 256
    @State private var done = 0; @State private var part = 0.0; @State private var running = false; @State private var problem: String? = nil; @State private var finished = false; @State private var job: Task<Void, Never>? = nil
    private var lossy: Bool { format == "aac" || format == "opus" }
    var body: some View {
        Form {
            Section { Picker(L("format"), selection: $format) { Text("FLAC").tag("flac"); Text("ALAC").tag("alac"); Text("WAV").tag("wav"); Text("AAC").tag("aac"); Text("Opus").tag("opus") }
                if lossy { Picker(L("bit_rate"), selection: $kbps) { ForEach([128, 160, 192, 256, 320], id: \.self) { Text("\($0) kbps").tag($0) } } } else { Picker(L("bit_depth"), selection: $bits) { Text(L("keep")).tag(0); Text("16 bit").tag(16); Text("24 bit").tag(24) }; Picker(L("sample_rate"), selection: $rate) { Text(L("keep")).tag(0); ForEach([44100, 48000, 88200, 96000, 176400, 192000], id: \.self) { Text(Track.khz($0) + " kHz").tag($0) } } }
            } footer: { Text(L("convert_text", tracks.count)) }.disabled(running)
            if running || finished { Section { ProgressView(value: (Double(done) + part) / Double(max(1, tracks.count))) { Text(finished ? L("converted_n", done) : L("converting_n", done + 1, tracks.count)).monospacedDigit() }.tint(.primary) } }
            if let p = problem { Section { Label(p, systemImage: "exclamationmark.triangle") } }
        }.navigationTitle(L("convert")).toolbarTitleDisplayMode(.inline).interactiveDismissDisabled(running)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("close"), systemImage: "xmark") { job?.cancel(); dismiss() } }; ToolbarItem(placement: .confirmationAction) { if !running { Button(finished ? L("done") : L("start"), systemImage: finished ? "checkmark" : "play.fill") { finished ? dismiss() : run() } } } }
    }
    private func run() {
        running = true; done = 0; part = 0; problem = nil; let f = format, b = lossy ? 0 : bits, r = lossy ? 0 : rate, k = kbps * 1000, list = tracks
        final class Box: @unchecked Sendable { var stop = false; let f: @Sendable (Double) -> Void; init(_ f: @escaping @Sendable (Double) -> Void) { self.f = f } }
        let box = Box { v in Task { @MainActor in part = v } }
        job = Task {
            await withTaskCancellationHandler {
                for t in list {
                    guard !Task.isCancelled, let u = Sources.shared.fileURL(t.location) else { continue }
                    let e = await Task.detached(priority: .userInitiated) { () -> String? in
                        func safe(_ s: String) -> String { String(s.map { "/\\:*?\"<>|\n".contains($0) ? "_" : $0 }.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
                        let dir = Paths.documents.appendingPathComponent(L("converted")).appendingPathComponent(safe(t.album.isEmpty ? t.displayArtist : t.album)); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let x = f == "alac" || f == "aac" ? "m4a" : f, n = (t.trackNo > 0 ? String(format: "%02d ", t.trackNo) : "") + safe(t.displayTitle); var d = dir.appendingPathComponent(n + "." + x), i = 2; while FileManager.default.fileExists(atPath: d.path) { d = dir.appendingPathComponent("\(n) \(i).\(x)"); i += 1 }
                        var tags: [(String, String)] = [("title", t.displayTitle), ("artist", t.artist), ("album", t.album), ("album_artist", t.albumArtist), ("composer", t.composer), ("genre", t.genre), ("date", t.date), ("comment", t.comment)]; if t.trackNo > 0 { tags.append(("track", t.trackTotal > 0 ? "\(t.trackNo)/\(t.trackTotal)" : "\(t.trackNo)")) }; if t.discNo > 0 { tags.append(("disc", "\(t.discNo)")) }; tags.removeAll { $0.1.isEmpty }
                        let keep = tags.map { (strdup($0.0)!, strdup($0.1)!) }; defer { for (a, b) in keep { free(a); free(b) } }; let c = keep.map { OTTagEdit(key: UnsafePointer($0.0), value: UnsafePointer($0.1)) }; var err = [CChar](repeating: 0, count: 256)
                        let ok = u.path.withCString { p in t.location.ext.withCString { e in var it = OTItem(path: p, io: nil, ext: e, subsong: Int32(t.subsong), start: t.start, end: t.end, gain_db: 0, serial: 0, raw_dsd: false); return ot_convert(&it, d.path, f, Int32(r), Int32(b), Int32(k), c, Int32(c.count), Unmanaged.passUnretained(box).toOpaque(), { c, v in let b = Unmanaged<Box>.fromOpaque(c!).takeUnretainedValue(); b.f(v); return !b.stop }, &err, 256) } }
                        return ok ? nil : "\(t.displayTitle): \(String(cString: err))"
                    }.value
                    if let e, !box.stop { problem = e } else { done += 1 }; part = 0
                }
                running = false; finished = true; library.rescan()
            } onCancel: { box.stop = true }
        }
    }
}
