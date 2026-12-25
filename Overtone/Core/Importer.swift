import Foundation

@MainActor enum Importer {
    nonisolated static let archives: Set<String> = ["zip", "7z", "rar", "tar", "gz", "tgz", "xz", "bz2", "cbz"]
    /// Folders are linked in place; single files are copied into the app; archives are unpacked.
    static func take(_ urls: [URL]) {
        var files: [URL] = [], linked = false
        for u in urls {
            let ok = u.startAccessingSecurityScopedResource(); let dir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true || u.hasDirectoryPath; if ok { u.stopAccessingSecurityScopedResource() }
            if dir { if Sources.shared.link(u) != nil { linked = true } else { Player.shared.message = L("err_folder") } } else { files.append(u) }
        }
        if files.isEmpty { if linked { Library.shared.rescan() }; return }
        Player.shared.message = L("importing")
        Task {
            let r = await Task.detached(priority: .userInitiated) { () -> (Int, String?) in var n = 0, e: String? = nil; for f in files { do { n += try copy(f) } catch { e = "\(f.lastPathComponent): \((error as? Bad)?.text ?? error.localizedDescription)" } }; return (n, e) }.value
            Player.shared.message = r.1 ?? L("imported", r.0); if r.0 > 0 || linked { Library.shared.rescan() }
            if let sf = Player.soundFont() { ot_set_soundfont(sf) }
        }
    }
    struct Bad: Error { let text: String }

    nonisolated private static func copy(_ u: URL) throws -> Int {
        let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
        let x = u.pathExtension.lowercased(), fm = FileManager.default
        if x == "sf2" || x == "sf3" { let d = Paths.soundfonts.appendingPathComponent(u.lastPathComponent); for o in (try? fm.contentsOfDirectory(at: Paths.soundfonts, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: o) }; try fm.copyItem(at: u, to: d); return 1 }
        if archives.contains(x) { return try unpack(u) }
        guard Library.audioExtensions.contains(x) || PlaylistFile.extensions.contains(x) || ["cue", "lrc", "ttml", "jpg", "jpeg", "png"].contains(x) else { throw Bad(text: L("err_type")) }
        let d = free(Paths.documents.appendingPathComponent(u.lastPathComponent), like: u); if d == nil { return 0 }
        try fm.copyItem(at: u, to: d!); return 1
    }
    /// A name that does not clash; nil when the very same file is already there.
    nonisolated private static func free(_ d: URL, like src: URL?) -> URL? {
        let fm = FileManager.default; var t = d, n = 2
        while fm.fileExists(atPath: t.path) {
            if let s = src, let a = try? s.resourceValues(forKeys: [.fileSizeKey]).fileSize, let b = try? t.resourceValues(forKeys: [.fileSizeKey]).fileSize, a == b, fm.contentsEqual(atPath: s.path, andPath: t.path) { return nil }
            let stem = d.deletingPathExtension().lastPathComponent, x = d.pathExtension; t = d.deletingLastPathComponent().appendingPathComponent("\(stem) \(n)" + (x.isEmpty ? "" : "." + x)); n += 1
        }
        return t
    }
    nonisolated static func unpack(_ u: URL) throws -> Int {
        guard let dest = free(Paths.documents.appendingPathComponent(u.deletingPathExtension().lastPathComponent, isDirectory: true), like: nil) else { return 0 }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true); try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: tmp) }
        var err = [CChar](repeating: 0, count: 256)
        let n = ot_extract(u.path, tmp.path, nil, { _, raw, out, cap in
            guard let raw, let out else { return false }; let d = Data(bytes: raw, count: strlen(raw))
            let s = String(data: d, encoding: .utf8) ?? TextRepair.detect([d]).flatMap { TextRepair.decode(d, as: $0) } ?? String(decoding: d, as: UTF8.self)
            let parts = s.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/").filter { !$0.isEmpty && $0 != "." && $0 != ".." && $0 != "__MACOSX" && !$0.hasPrefix("._") }; guard !parts.isEmpty, !s.contains("__MACOSX") else { return false }
            let p = parts.joined(separator: "/"); guard p.utf8.count < Int(cap) - 1 else { return false }; _ = p.withCString { strlcpy(out, $0, Int(cap)) }; return true
        }, nil, &err, 256)
        guard n > 0 else { throw Bad(text: L(n == 0 ? "err_archive_empty" : "err_archive")) }
        // an archive holding one folder needs no second one around it
        let top = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        if top.count == 1, (try? top[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, let d = free(Paths.documents.appendingPathComponent(top[0].lastPathComponent, isDirectory: true), like: nil) { try FileManager.default.moveItem(at: top[0], to: d) } else { try FileManager.default.moveItem(at: tmp, to: dest) }
        return Int(n)
    }
}
