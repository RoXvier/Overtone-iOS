import SwiftUI

struct SmartListView: View {
    let id: UUID; @Environment(Library.self) private var library; @Environment(Router.self) private var router; @State private var songs: [Track]? = nil
    private struct Key: Equatable { var list: SmartList?; var count: Int; var stamp: Int }
    var body: some View {
        if let s = library.smart.first(where: { $0.id == id }) {
            SongsView(title: s.name, tracks: songs ?? []).overlay { if songs == nil { ProgressView() } }
                .task(id: Key(list: s, count: library.tracks.count, stamp: library.index.songs.count)) { let t = Array(library.tracks.values), st = library.stats; let r = await Task.detached(priority: .userInitiated) { s.pick(t, st) }.value; if !Task.isCancelled { songs = r } }
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Menu(L("more"), systemImage: "ellipsis") {
                    Button(L("edit"), systemImage: "slider.horizontal.3") { router.sheet = .smart(s) }
                    Button(L("smart_freeze"), systemImage: "snowflake") { library.playlists.append(Playlist(name: s.name, tracks: (songs ?? []).map(\.id))); Player.shared.message = L("smart_frozen", s.name) }
                    Button(L("delete"), systemImage: "trash", role: .destructive) { router.back(); library.smart.removeAll { $0.id == id } }
                } } }
        } else { EmptyNote(icon: "gearshape", title: L("nothing_here")) }
    }
}

/// One line in the list of playlists; counting happens off the main thread.
struct SmartRow: View {
    let list: SmartList; @Environment(Library.self) private var library; @State private var count: Int? = nil
    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: "gearshape").font(.title3).foregroundStyle(Color.quiet).frame(width: 46, height: 46).background(Color.quiet.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading) { Text(list.name).font(.body.weight(.medium)); Text(count.map { L("n_songs", $0) } ?? " ").font(.footnote).foregroundStyle(Color.quiet) }
        }.task(id: [list.hashValue, library.tracks.count]) { let t = Array(library.tracks.values), st = library.stats, l = list; count = await Task.detached { l.pick(t, st, sorted: false).count }.value }
    }
}

struct SmartEditor: View {
    @State var list: SmartList; let isNew: Bool
    @Environment(Library.self) private var library; @Environment(Router.self) private var router
    @State private var count: Int? = nil
    var body: some View {
        Form {
            Section { TextField(L("name"), text: $list.name) }
            Section {
                if list.rules.count > 1 { Picker(L("smart_match"), selection: $list.all) { Text(L("smart_all")).tag(true); Text(L("smart_any")).tag(false) } }
                ForEach($list.rules) { $r in RuleRow(rule: $r) }.onDelete { list.rules.remove(atOffsets: $0) }
                Button { list.rules.append(SmartRule()) } label: { Label(L("smart_add"), systemImage: "plus") }.tint(.primary)
            } header: { Text(L("smart_rules")) } footer: { if let c = count { Text(L("smart_hits", c)) } }
            Section {
                Picker(L("sort"), selection: $list.order) { ForEach(SmartList.Order.allCases, id: \.self) { Text(L("order_" + $0.rawValue)).tag($0) } }
                if list.order != .random { Picker(L("direction"), selection: $list.down) { Text(L("ascending")).tag(false); Text(L("descending")).tag(true) } }
                Picker(L("smart_limit"), selection: $list.limit) { Text(L("smart_no_limit")).tag(0); ForEach([25, 50, 100, 200, 500], id: \.self) { Text("\($0)").tag($0) } }
            }
        }
        .navigationTitle(isNew ? L("new_smart") : L("edit")).toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L("cancel"), systemImage: "xmark") { router.sheet = nil } }
            ToolbarItem(placement: .confirmationAction) { Button(L("save"), systemImage: "checkmark") { save() } }
        }
        .task(id: list) { try? await Task.sleep(for: .milliseconds(250)); guard !Task.isCancelled else { return }; let l = list, t = Array(library.tracks.values), s = library.stats; let n = await Task.detached { l.pick(t, s, sorted: false).count }.value; if !Task.isCancelled { count = n } }
    }
    private func save() {
        var l = list; l.rules.removeAll { $0.empty }; if l.name.trimmingCharacters(in: .whitespaces).isEmpty { l.name = L("new_smart") }
        if let i = library.smart.firstIndex(where: { $0.id == l.id }) { library.smart[i] = l } else { library.smart.append(l) }; router.sheet = nil; if isNew { router.open(.smart(l.id)) }
    }
    private struct RuleRow: View {
        @Binding var rule: SmartRule
        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Picker(L("smart_field"), selection: Binding(get: { rule.field }, set: { f in if f.sort != rule.field.sort { rule.op = f.ops[0]; rule.value = "" }; rule.field = f })) { ForEach(SmartRule.Field.allCases, id: \.self) { Text(L("field_" + $0.rawValue.lowercased())).tag($0) } }.padding(.leading, -12)
                    Spacer(minLength: 0)
                    Picker(L("smart_condition"), selection: $rule.op) { ForEach(rule.field.ops, id: \.self) { Text(L("op_" + $0.rawValue)).tag($0) } }
                }.labelsHidden().tint(.primary).fixedSize(horizontal: false, vertical: true)
                if rule.field.sort != .flag {
                    HStack { TextField(rule.field.sort == .text ? L("smart_text") : "0", text: $rule.value).keyboardType(rule.field.sort == .text ? .default : .decimalPad).textInputAutocapitalization(.never).autocorrectionDisabled(); if let u = unit { Text(u).foregroundStyle(Color.quiet) } }
                }
            }
        }
        private var unit: String? { switch rule.field { case .added, .played: return L("unit_days"); case .duration: return L("unit_minutes"); case .bitRate: return "kbps"; case .sampleRate: return "kHz"; case .bits: return "bit"; default: return nil } }
    }
}

struct DuplicatesView: View {
    @Environment(Library.self) private var library; @Environment(Player.self) private var player
    @State private var groups: [Duplicates.Group]? = nil; @State private var drop: Set<String> = []; @State private var asking = false
    var body: some View {
        let g = groups ?? [], marked = g.flatMap(\.tracks).filter { drop.contains($0.id) }
        List {
            if !g.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("dup_text")).font(.footnote).foregroundStyle(Color.quiet)
                    Button(drop.isEmpty ? L("dup_mark") : L("dup_unmark")) { drop = drop.isEmpty ? Set(g.flatMap { $0.tracks.dropFirst().filter { $0.cue == nil }.map(\.id) }) : [] }.font(.subheadline.weight(.semibold)).buttonStyle(.glass)
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            ForEach(g) { x in
                Section {
                    ForEach(x.tracks) { t in
                        HStack(spacing: 12) {
                            Button { player.play([t]) } label: { ArtView(track: t, size: 46, radius: 11).frame(width: 46, height: 46) }.buttonStyle(.plain).accessibilityLabel(L("play"))
                            VStack(alignment: .leading, spacing: 2) { Text(t.spec + " · " + clock(t.duration)).font(.subheadline.weight(.medium)).monospacedDigit(); Text(Sources.shared.rootName(t.location) + " / " + (t.location.directory.isEmpty ? "" : t.location.directory + "/") + t.location.fileName).font(.caption).foregroundStyle(Color.quiet).lineLimit(2).truncationMode(.middle) }
                            Spacer(minLength: 4)
                            if t.cue == nil { Button { if drop.contains(t.id) { drop.remove(t.id) } else if x.tracks.filter({ !drop.contains($0.id) }).count > 1 { drop.insert(t.id) } else { player.message = L("dup_keep_one") } } label: { Image(systemName: drop.contains(t.id) ? "trash.circle.fill" : "circle").font(.title2).foregroundStyle(drop.contains(t.id) ? Color.signal : Color.quiet).frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel(L("dup_delete_copy")).accessibilityAddTraits(drop.contains(t.id) ? .isSelected : []) }
                        }
                    }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair)
                } header: { HStack { Text([x.tracks[0].displayTitle, x.tracks[0].displayArtist].joined(separator: " · ")).lineLimit(1); Spacer(); if x.exact { Text(L("dup_exact")) } } }
            }
        }.plainList().navigationTitle(L("duplicates")).toolbarTitleDisplayMode(.inline)
            .overlay { if groups == nil { ProgressView() } else if g.isEmpty { EmptyNote(icon: "checkmark.circle", title: L("dup_none"), text: L("dup_none_text")) } }
            .safeAreaInset(edge: .bottom) { if !marked.isEmpty { Button(role: .destructive) { asking = true } label: { Text(L("dup_delete_n", marked.count, ByteCountFormatter.string(fromByteCount: marked.reduce(0) { $0 + $1.size }, countStyle: .file))).font(.body.weight(.semibold)).frame(maxWidth: 420).frame(height: 32).foregroundStyle(.white) }.buttonStyle(.glassProminent).tint(Color(red: 0.8, green: 0.16, blue: 0.08)).padding(.horizontal, 20).padding(.bottom, 8) } }
            .confirmationDialog(L("dup_ask", marked.count), isPresented: $asking, titleVisibility: .visible) { Button(L("delete"), role: .destructive) { erase(marked, g) } } message: { Text(L("dup_ask_text")) }
            .task(id: library.tracks.count) { await look() }
    }
    private func look() async {
        let t = Array(library.tracks.values), files = Dictionary(t.compactMap { x in Sources.shared.fileURL(x.location).map { (x.location, $0) } }, uniquingKeysWith: { a, _ in a })
        let found = await Task.detached(priority: .userInitiated) { Duplicates.find(t).map { Duplicates.verify($0) { files[$0] } } }.value; if !Task.isCancelled { groups = found; drop = drop.filter { id in found.contains { $0.tracks.contains { $0.id == id } } } }
    }
    private func erase(_ marked: [Track], _ g: [Duplicates.Group]) {
        for x in g { if let keep = x.tracks.first(where: { !drop.contains($0.id) }) { library.inherit(from: x.tracks.filter { drop.contains($0.id) }, to: keep) } }
        let bad = library.erase(marked); drop = []; player.message = bad > 0 ? L("dup_failed", bad) : L("dup_deleted", marked.count)
    }
}
