import SwiftUI

struct LibraryHome: View {
    @Environment(Library.self) private var library; @Environment(Router.self) private var router; @Environment(Player.self) private var player
    @State private var importing = false
    var body: some View {
        ScrollView {
            if library.loaded && (library.tracks.isEmpty || Demo.empty) { Welcome(importing: $importing).padding(.top, 36).padding(.bottom, 32) }
            else {
                VStack(alignment: .leading, spacing: 26) {
                    if library.scanning { ScanBar() }
                    let recent = Array(library.recentAlbums.prefix(9))
                    if let f = recent.first { NavigationLink(value: Route.album(f.id)) { FeatureCard(album: f) }.buttonStyle(.plain) }
                    if recent.count > 1 { AlbumGrid(albums: Array(recent.dropFirst())) }
                    VStack(spacing: 0) {
                        row("albums", "square.stack", .albums, library.index.albums.count); row("artists", "music.mic", .artists, library.index.artists.count); row("songs", "music.note", .songs, library.tracks.count)
                        row("playlists", "music.note.list", .playlists, library.playlists.count + library.smart.count); row("favourites", "star", .favourites, library.favourites.count); row("most_played", "chart.bar", .mostPlayed, nil)
                        row("composers", "music.quarternote.3", .composers, library.index.composers.count); row("genres", "guitars", .genres, library.index.genres.count); row("folders", "folder", .folder(""), nil); row("specs", "cpu", .specs, library.index.specs.count); row("duplicates", "square.on.square", .duplicates, nil)
                    }
                }.padding(.horizontal, 20).padding(.bottom, 24)
            }
        }
        .scrollEdgeEffectHidden(true, for: .bottom) // dark covers would turn the fade behind the bars into a grey smudge
        .background(Color.ground).navigationTitle(L("library")).toolbarTitleDisplayMode(.inlineLarge)
        .refreshable { library.rescan() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button(L("import_files"), systemImage: "plus") { importing = true } }
            ToolbarItem(placement: .topBarTrailing) { Menu(L("more"), systemImage: "ellipsis") {
                Button(L("shuffle_all"), systemImage: "shuffle") { player.play(library.resolve(library.index.songs), shuffled: true) }.disabled(library.tracks.isEmpty)
                Button(L("rescan"), systemImage: "arrow.clockwise") { library.rescan() }
                Button(L("settings"), systemImage: "gearshape") { router.library.append(Route.settings) }
            } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { r in if case .success(let u) = r { Importer.take(u) } }
    }
    private func row(_ k: String, _ icon: String, _ r: Route, _ n: Int?) -> some View {
        NavigationLink(value: r) {
            HStack(spacing: 14) { Image(systemName: icon).frame(width: 26).foregroundStyle(Color.quiet); Text(L(k)).font(.body.weight(.medium)); Spacer(); if let n { Text("\(n)").font(.subheadline.monospacedDigit()).foregroundStyle(Color.quiet) }; Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color.quiet.opacity(0.7)) }
                .frame(minHeight: 54).contentShape(Rectangle()).overlay(alignment: .top) { Color.hair.frame(height: 1) }
        }.buttonStyle(.plain)
    }
}

struct Welcome: View {
    @Binding var importing: Bool; @Environment(Router.self) private var router
    @State private var art = Chladni.render("Overtone", width: 560, height: 560, flow: false).image
    var body: some View {
        VStack(spacing: 22) {
            Image(uiImage: art).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous)).containerRelativeFrame(.vertical) { h, _ in min(190, max(96, h * 0.27)) }.accessibilityHidden(true)
            VStack(spacing: 8) { Text(L("welcome_title")).font(.wide(24)).multilineTextAlignment(.center); Text(L("welcome_text")).font(.body).foregroundStyle(Color.quiet).multilineTextAlignment(.center) }
            VStack(spacing: 10) {
                Button { importing = true } label: { Text(L("import_files")).font(.body.weight(.semibold)).frame(maxWidth: 300).frame(height: 30).foregroundStyle(Color.ground) }.buttonStyle(.glassProminent).tint(.primary)
                Button { router.pane = .sources } label: { Text(L("connect_source")).font(.body.weight(.semibold)).frame(maxWidth: 300).frame(height: 30) }.buttonStyle(.glass)
            }.controlSize(.large)
        }.padding(.horizontal, 30).frame(maxWidth: .infinity)
    }
}

struct ScanBar: View {
    @Environment(Library.self) private var library
    var body: some View { VStack(alignment: .leading, spacing: 8) { Text(L("scanning", library.scanned, library.total)).font(.subheadline.weight(.medium).monospacedDigit()); ProgressView(value: Double(library.scanned), total: Double(max(library.total, 1))).tint(.primary) }.padding(16).background(Color.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
}

struct FeatureCard: View {
    let album: AlbumRef; @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { g in FeatureArt(track: album.tracks.first).frame(width: g.size.width, height: g.size.height) }
            let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            row {
                VStack(alignment: .leading, spacing: 2) { Text(album.title).font(.headline).lineLimit(1); Text(album.artist + " · " + L("just_added")).font(.footnote).opacity(0.8).lineLimit(1) }.frame(maxWidth: .infinity, alignment: .leading)
                Text(album.spec).font(.caption.weight(.semibold)).lineLimit(1)
            }.foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 13).background(Color(red: 0.06, green: 0.065, blue: 0.08))
        }.frame(height: 216).clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous)).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
private struct FeatureArt: View { let track: Track?; @State private var c: Cover? = nil; var body: some View { ZStack { Color.quiet.opacity(0.2); if let c { Image(uiImage: c.image).resizable().scaledToFill() } }.clipped().task(id: track?.art(1200)) { if let r = track?.art(1200) { c = await ArtworkStore.shared.cover(r) } } } }

struct AlbumGrid: View {
    let albums: [AlbumRef]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 14, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(albums) { a in NavigationLink(value: Route.album(a.id)) { AlbumCell(album: a) }.buttonStyle(.plain).contextMenu { AlbumMenu(album: a) } }
        }
    }
}
struct AlbumCell: View {
    let album: AlbumRef
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtView(track: album.tracks.first, size: 180, radius: 22)
            VStack(alignment: .leading, spacing: 1) { Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(1); Text(album.artist).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1); Text(album.spec).font(.caption).foregroundStyle(Color.quiet).lineLimit(1) }
        }.contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
struct AlbumMenu: View {
    let album: AlbumRef; @Environment(Player.self) private var player; @Environment(Router.self) private var router
    var body: some View {
        Button(L("play"), systemImage: "play") { player.play(album.tracks) }; Button(L("shuffle"), systemImage: "shuffle") { player.play(album.tracks, shuffled: true) }
        Button(L("play_next"), systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(album.tracks) }; Button(L("add_queue"), systemImage: "text.append") { player.append(album.tracks) }
        AddToPlaylistMenu(tracks: album.tracks); Button(L("convert"), systemImage: "arrow.triangle.2.circlepath") { router.sheet = .convert(album.tracks) }
    }
}

struct AlbumsView: View {
    enum Order: String, CaseIterable { case title, artist, year, added }
    @Environment(Library.self) private var library; @AppStorage("albumOrder") private var order = Order.title.rawValue
    var body: some View {
        let o = Order(rawValue: order) ?? .title
        ScrollView { AlbumGrid(albums: sorted(o)).padding(20) }.background(Color.ground).navigationTitle(L("albums")).toolbarTitleDisplayMode(.inline)
            .toolbar { Menu(L("sort"), systemImage: "line.3.horizontal.decrease") { Picker(L("sort"), selection: $order) { ForEach(Order.allCases, id: \.rawValue) { Text(L("sort_" + $0.rawValue)).tag($0.rawValue) } } } }
    }
    private func sorted(_ o: Order) -> [AlbumRef] { switch o { case .title: return library.index.albums; case .artist: return library.index.albums.sorted { ($0.artist, $0.year, $0.title) < ($1.artist, $1.year, $1.title) }; case .year: return library.index.albums.sorted { ($0.year, $0.title) > ($1.year, $1.title) }; case .added: return library.recentAlbums } }
}

struct AlbumView: View {
    let id: String
    @Environment(Library.self) private var library; @Environment(Player.self) private var player; @Environment(Router.self) private var router; @Environment(\.horizontalSizeClass) private var h
    @State private var room: CGFloat = 700
    var body: some View {
        if let a = library.album(id) {
            let discs = Set(a.tracks.map(\.discNo)).count > 1
            List {
                Header(album: a, cover: min(460, room * 0.6)).listRowSeparator(.hidden).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 14, trailing: 20))
                ForEach(Array(a.tracks.enumerated()), id: \.element.id) { i, t in
                    if discs, i == 0 || a.tracks[i - 1].discNo != t.discNo { Text(L("disc_n", t.discNo)).font(.subheadline.weight(.semibold)).foregroundStyle(Color.quiet).listRowBackground(Color.clear).listRowSeparator(.hidden) }
                    TrackRow(track: t, number: t.trackNo, showArt: false) { player.play(a.tracks, at: i) }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair)
                        .swipeActions(edge: .leading) { Button(L("play_next"), systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([t]) }.tint(.gray) }
                }
                Text([L("n_songs", a.tracks.count), clock(a.duration), a.tracks.first.map { Sources.shared.rootName($0.location) } ?? ""].joined(separator: " · ")).font(.footnote).foregroundStyle(Color.quiet).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }.plainList().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }.navigationTitle(a.title).toolbarTitleDisplayMode(.inline)
                .toolbar { Menu(L("more"), systemImage: "ellipsis") { AlbumMenu(album: a); if let t = a.tracks.first, !t.location.isRemote { Button(L("edit_album"), systemImage: "pencil") { router.sheet = .info(t) } } } }
        } else { EmptyNote(icon: "square.stack", title: L("album_gone")) }
    }
    struct Header: View {
        let album: AlbumRef; let cover: CGFloat /* leaves the play button in sight on short pages */; @Environment(Player.self) private var player
        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 24) { ArtView(track: album.tracks.first, size: 220, radius: 28).frame(width: 220, height: 220); VStack(alignment: .leading, spacing: 14) { titles; buttons }.frame(minWidth: 260, maxWidth: .infinity, alignment: .leading) }
                VStack(alignment: .leading, spacing: 16) { ArtView(track: album.tracks.first, size: 460, radius: 30).frame(maxWidth: cover); titles; buttons }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        private var titles: some View { VStack(alignment: .leading, spacing: 4) { Text(album.title).font(.wide(28, relativeTo: .title)).lineLimit(3); Text([album.artist, album.year].filter { !$0.isEmpty }.joined(separator: " · ")).font(.callout).foregroundStyle(Color.quiet); Text(album.spec).font(.subheadline.weight(.medium)).foregroundStyle(Color.quiet) } }
        private var buttons: some View { HStack(spacing: 10) { Button { player.play(album.tracks) } label: { Label(L("play"), systemImage: "play.fill").font(.body.weight(.semibold)).padding(.horizontal, 10).frame(height: 30).foregroundStyle(Color.ground) }.buttonStyle(.glassProminent).tint(.primary); Button { player.play(album.tracks, shuffled: true) } label: { Label(L("shuffle"), systemImage: "shuffle").font(.body.weight(.semibold)).padding(.horizontal, 6).frame(height: 30).foregroundStyle(Color.primary) }.buttonStyle(.glass) } }
    }
}

struct SongsView: View {
    let title: String; let tracks: [Track]; var numbered = false
    @Environment(Player.self) private var player
    var body: some View {
        List {
            if !tracks.isEmpty { HStack(spacing: 10) { Button { player.play(tracks) } label: { Label(L("play"), systemImage: "play.fill").frame(maxWidth: .infinity).frame(height: 30).foregroundStyle(Color.ground) }.buttonStyle(.glassProminent).tint(.primary); Button { player.play(tracks, shuffled: true) } label: { Label(L("shuffle"), systemImage: "shuffle").frame(maxWidth: .infinity).frame(height: 30).foregroundStyle(Color.primary) }.buttonStyle(.glass) }.font(.body.weight(.semibold)).listRowBackground(Color.clear).listRowSeparator(.hidden) }
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in TrackRow(track: t) { player.play(tracks, at: i) }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair).swipeActions(edge: .leading) { Button(L("play_next"), systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([t]) }.tint(.gray) } }
        }.plainList().navigationTitle(title).toolbarTitleDisplayMode(.inline).overlay { if tracks.isEmpty { EmptyNote(icon: "music.note", title: L("nothing_here")) } }
    }
}

struct GroupsView: View {
    let kind: String; let groups: [LibraryIndex.Group]
    var body: some View {
        List(groups) { g in
            NavigationLink(value: Route.group(kind, g.name)) { HStack { Text(g.name).font(.body.weight(.medium)).lineLimit(1); Spacer(); Text(kind == "specs" || kind == "genres" ? L("n_songs", g.tracks.count) : L("n_albums", g.albums)).font(.footnote).foregroundStyle(Color.quiet) }.frame(minHeight: 44) }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair)
        }.plainList().navigationTitle(L(kind)).toolbarTitleDisplayMode(.inline).overlay { if groups.isEmpty { EmptyNote(icon: "music.note", title: L("nothing_here")) } }
    }
}
struct GroupView: View {
    let kind: String, name: String; @Environment(Library.self) private var library; @Environment(Player.self) private var player
    var body: some View {
        let all = kind == "artists" ? library.index.artists : kind == "composers" ? library.index.composers : kind == "genres" ? library.index.genres : library.index.specs
        let ts = library.resolve(all.first { $0.name == name }?.tracks ?? [])
        if kind == "artists" {
            let keys = Set(ts.map(\.albumKey)), al = library.index.albums.filter { keys.contains($0.id) }.sorted { ($0.year, $0.title) > ($1.year, $1.title) }
            ScrollView { VStack(alignment: .leading, spacing: 20) { HStack(spacing: 10) { Button { player.play(ts) } label: { Label(L("play"), systemImage: "play.fill").padding(.horizontal, 10).frame(height: 30).foregroundStyle(Color.ground) }.buttonStyle(.glassProminent).tint(.primary); Button { player.play(ts, shuffled: true) } label: { Label(L("shuffle"), systemImage: "shuffle").padding(.horizontal, 6).frame(height: 30).foregroundStyle(Color.primary) }.buttonStyle(.glass); NavigationLink(value: Route.group("artist_songs", name)) { Text(L("all_songs")).padding(.horizontal, 6).frame(height: 30) }.buttonStyle(.glass) }.font(.body.weight(.semibold)); AlbumGrid(albums: al) }.padding(20) }.background(Color.ground).navigationTitle(name).toolbarTitleDisplayMode(.inline)
        } else { SongsView(title: name, tracks: kind == "artist_songs" ? library.resolve(library.index.artists.first { $0.name == name }?.tracks ?? []) : ts) }
    }
}

struct PlaylistsView: View {
    @Environment(Library.self) private var library; @Environment(Router.self) private var router
    var body: some View {
        List {
            if !library.smart.isEmpty { Section { ForEach(library.smart) { s in NavigationLink(value: Route.smart(s.id)) { SmartRow(list: s) }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair).swipeActions { Button(L("delete"), systemImage: "trash", role: .destructive) { library.smart.removeAll { $0.id == s.id } }; Button(L("edit"), systemImage: "pencil") { router.sheet = .smart(s) } } } } header: { Text(L("smart_lists")) } }
            Section { ForEach(library.playlists) { p in NavigationLink(value: Route.playlist(p.id)) { HStack(spacing: 13) { ArtView(track: library.resolve(p.tracks).first, size: 46, radius: 11).frame(width: 46, height: 46); VStack(alignment: .leading) { Text(p.name).font(.body.weight(.medium)); Text(L("n_songs", p.tracks.count)).font(.footnote).foregroundStyle(Color.quiet) } } }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair) }.onDelete { library.playlists.remove(atOffsets: $0) }.onMove { library.playlists.move(fromOffsets: $0, toOffset: $1) } } header: { if !library.smart.isEmpty, !library.playlists.isEmpty { Text(L("playlists")) } }
        }.plainList().navigationTitle(L("playlists")).toolbarTitleDisplayMode(.inline).toolbar { Menu(L("new_playlist"), systemImage: "plus") { Button(L("new_playlist"), systemImage: "music.note.list") { router.newPlaylist = [] }; Button(L("new_smart"), systemImage: "gearshape") { router.sheet = .smart(nil) }; Menu(L("smart_ready"), systemImage: "sparkles") { ForEach(SmartList.templates) { t in Button(t.name) { library.smart.append(t); router.open(.smart(t.id)) } } } } }
            .overlay { if library.playlists.isEmpty, library.smart.isEmpty { EmptyNote(icon: "music.note.list", title: L("no_playlists"), text: L("no_playlists_text")) } }
    }
}
struct PlaylistView: View {
    let id: UUID; @Environment(Library.self) private var library; @Environment(Player.self) private var player; @State private var renaming = false; @State private var name = ""
    var body: some View {
        if let i = library.playlists.firstIndex(where: { $0.id == id }) {
            let p = library.playlists[i], rows = p.tracks.enumerated().compactMap { k, t in library.tracks[t].map { (k, $0) } }, ts = rows.map(\.1)
            List {
                ForEach(Array(rows.enumerated()), id: \.offset) { n, r in TrackRow(track: r.1) { player.play(ts, at: n) }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair) }
                    .onDelete { s in let gone = s.map { rows[$0].0 }; for g in gone.sorted(by: >) { library.playlists[i].tracks.remove(at: g) } }
                    .onMove { a, b in var o = rows.map { p.tracks[$0.0] }; o.move(fromOffsets: a, toOffset: b); library.playlists[i].tracks = o }
            }.plainList().navigationTitle(p.name).toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem { Button(L("play"), systemImage: "play.fill") { player.play(ts) }.disabled(ts.isEmpty) }
                    ToolbarItem { Menu(L("more"), systemImage: "ellipsis") { Button(L("shuffle"), systemImage: "shuffle") { player.play(ts, shuffled: true) }; Button(L("rename"), systemImage: "pencil") { name = p.name; renaming = true }; ShareLink(item: PlaylistExport(name: p.name, text: PlaylistFile.write(ts)), preview: SharePreview(p.name + ".m3u8")) { Label(L("export_m3u"), systemImage: "square.and.arrow.up") }; EditButton() } }
                }
                .alert(L("rename"), isPresented: $renaming) { TextField(L("name"), text: $name); Button(L("save")) { if !name.isEmpty { library.playlists[i].name = name } }; Button(L("cancel"), role: .cancel) {} }
                .overlay { if ts.isEmpty { EmptyNote(icon: "music.note.list", title: L("nothing_here")) } }
        } else { EmptyNote(icon: "music.note.list", title: L("nothing_here")) }
    }
}
struct PlaylistExport: Transferable { let name: String, text: String; static var transferRepresentation: some TransferRepresentation { DataRepresentation(exportedContentType: .m3uPlaylist) { Data($0.text.utf8) }.suggestedFileName { $0.name + ".m3u8" } } }

/// Browses the library the way it lies on disk.
struct FolderView: View {
    let path: String   // "" or "<root key>/sub/dir"
    @Environment(Library.self) private var library; @Environment(Player.self) private var player
    var body: some View {
        let (dirs, files) = contents()
        List {
            ForEach(dirs, id: \.0) { d in NavigationLink(value: Route.folder(d.0)) { Label { Text(d.1).lineLimit(1) } icon: { Image(systemName: path.isEmpty ? "externaldrive" : "folder").foregroundStyle(Color.quiet) }.frame(minHeight: 44) }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair) }
            ForEach(Array(files.enumerated()), id: \.element.id) { i, t in TrackRow(track: t, number: t.trackNo, showArt: false) { player.play(files, at: i) }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair) }
        }.plainList().navigationTitle(path.isEmpty ? L("folders") : name).toolbarTitleDisplayMode(.inline)
    }
    private var name: String { let p = path.split(separator: "/"); return p.count > 1 ? String(p.last!) : (root(String(p.first ?? ""))) }
    private func root(_ k: String) -> String { k == "l" ? L("on_device") : UUID(uuidString: k).flatMap { u in Sources.shared.folders.first { $0.id == u }?.name } ?? k }
    private func full(_ t: Track) -> String? { switch t.location { case .local(let p): return "l/" + p; case .folder(let u, let p): return u.uuidString + "/" + p; default: return nil } }
    private func contents() -> ([(String, String)], [Track]) {
        var d: Set<String> = [], f: [(String, Track)] = []; let pre = path.isEmpty ? "" : path + "/"
        for t in library.tracks.values { guard let p = full(t), p.hasPrefix(pre) else { continue }; let r = p.dropFirst(pre.count); if let s = r.firstIndex(of: "/") { d.insert(pre + r[..<s]) } else { f.append((p, t)) } }
        return (d.map { ($0, path.isEmpty ? root($0) : ($0 as NSString).lastPathComponent) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }, f.sorted { $0.0 == $1.0 ? ($0.1.subsong, $0.1.start) < ($1.1.subsong, $1.1.start) : $0.0.localizedStandardCompare($1.0) == .orderedAscending }.map(\.1))
    }
}

struct SearchView: View {
    @Environment(Library.self) private var library; @Environment(Player.self) private var player; @Environment(Router.self) private var router
    @State private var q = ""; @State private var hits: [Track] = []; @State private var albums: [AlbumRef] = []
    var body: some View {
        List {
            if !albums.isEmpty { ScrollView(.horizontal) { HStack(alignment: .top, spacing: 14) { ForEach(albums) { a in NavigationLink(value: Route.album(a.id)) { AlbumCell(album: a).frame(width: 140) }.buttonStyle(.plain) } }.padding(.horizontal, 20) }.scrollIndicators(.hidden).listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 0)).listRowBackground(Color.clear).listRowSeparator(.hidden) }
            ForEach(Array(hits.prefix(300).enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { player.play(hits, at: i) }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair) }
        }.plainList().navigationTitle(L("search")).searchable(text: $q, prompt: L("search_prompt"))
            .overlay { if q.isEmpty { EmptyNote(icon: "magnifyingglass", title: L("search_empty"), text: L("search_hint")) } else if hits.isEmpty { ContentUnavailableView.search(text: q) } }
            .task(id: q) { try? await Task.sleep(for: .milliseconds(140)); guard !Task.isCancelled else { return }; hits = library.search(q); let f = LibraryIndex.fold(q), k = Set(hits.map(\.albumKey)); albums = q.isEmpty ? [] : Array(library.index.albums.filter { k.contains($0.id) && (LibraryIndex.fold($0.title).contains(f) || LibraryIndex.fold($0.artist).contains(f) || LibraryIndex.latin($0.title).replacingOccurrences(of: " ", with: "").contains(f)) }.prefix(12)) }
    }
}
