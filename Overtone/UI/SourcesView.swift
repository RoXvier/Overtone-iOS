import SwiftUI

struct SourcesView: View {
    @Environment(Sources.self) private var sources; @Environment(Library.self) private var library; @Environment(Router.self) private var router; @Environment(Player.self) private var player
    @Environment(\.dynamicTypeSize) private var type
    @State private var linking = false; @State private var importing = false; @State private var asking = false; @State private var address = ""; @State private var label = ""
    var body: some View {
        List {
            if library.scanning { ScanBar().listRowBackground(Color.clear).listRowSeparator(.hidden) }
            DownloadBar().listRowBackground(Color.clear).listRowSeparator(.hidden)
            Section {
                GlassEffectContainer(spacing: 12) {
                    let g = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                    g { way("square.and.arrow.down.fill", L("import_files")) { importing = true }; way("folder.fill.badge.plus", L("link_folder")) { linking = true }; way("cloud.fill", L("add_server")) { router.sheet = .server(nil) } }.fixedSize(horizontal: false, vertical: true)
                }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
            } footer: { Text(L("servers_text")) }
            Section(L("on_device")) {
                Button { library.rescan() } label: { Label(L("rescan"), systemImage: "arrow.clockwise") }.disabled(library.scanning)
                if !library.failures.isEmpty { NavigationLink { Failures() } label: { Label(L("n_unreadable", library.failures.count), systemImage: "exclamationmark.triangle") } }
                NavigationLink { OtherApps() } label: { Label(L("other_apps"), systemImage: "square.and.arrow.down.on.square") }
            }.listRowBackground(Color.panel)
            if !sources.folders.isEmpty { Section { ForEach(sources.folders) { f in Label { VStack(alignment: .leading) { Text(f.name); if sources.unreachable.contains(f.id) { Text(L("folder_offline")).font(.footnote).foregroundStyle(Color.quiet) } } } icon: { Image(systemName: "folder") } }.onDelete { s in for i in s { let f = sources.folders[i]; sources.unlink(f); library.removeAll { if case .folder(let id, _) = $0.location { return id == f.id }; return false } } } } header: { Text(L("linked_folders")) } footer: { Text(L("linked_text")) }.listRowBackground(Color.panel) }
            if !sources.servers.isEmpty { Section { ForEach(sources.servers) { s in NavigationLink(value: Route.remote(s, "", s.name)) { Label { VStack(alignment: .leading) { Text(s.name); Text(s.kind.label).font(.footnote).foregroundStyle(Color.quiet) } } icon: { Image(systemName: s.kind.isCloud ? "cloud" : "server.rack") } }.swipeActions { Button(L("delete"), systemImage: "trash", role: .destructive) { Keychain.remove(s.id.uuidString); Keychain.remove(s.id.uuidString + ".key"); Mega.forget(s.id); let gone = s.id; Task { await CloudKeys.shared.forget(gone); await Jelly.shared.forget(gone) }; sources.servers.removeAll { $0.id == s.id }; library.removeAll { if case .remote(let id, _) = $0.location { return id == s.id }; return false } }; Button(L("edit"), systemImage: "pencil") { router.sheet = .server(s) } } } } header: { Text(L("servers")) }.listRowBackground(Color.panel) }
            Section(L("radio")) { ForEach(sources.stations) { s in Button { var t = Track(location: .url(s.url)); t.title = s.name; player.play([t]) } label: { Label(s.name, systemImage: "dot.radiowaves.left.and.right") } }.onDelete { sources.stations.remove(atOffsets: $0) }
                Button { address = ""; label = ""; asking = true } label: { Label(L("open_address"), systemImage: "link") }
            }.listRowBackground(Color.panel)
        }
        .scrollContentBackground(.hidden).background { Ambience() }.tint(.primary).navigationTitle(L("sources")).toolbarTitleDisplayMode(.inlineLarge)
        .fileImporter(isPresented: $linking, allowedContentTypes: [.folder]) { if case .success(let u) = $0 { Importer.take([u]) } }
        .background { Color.clear.fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { if case .success(let u) = $0 { Importer.take(u) } } }
        .alert(L("open_address"), isPresented: $asking) { TextField("https://…", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL); TextField(L("name"), text: $label); Button(L("play")) { let a = address.trimmingCharacters(in: .whitespacesAndNewlines); guard let u = URL(string: a), u.scheme?.hasPrefix("http") == true else { player.message = L("err_address"); return }; let n = label.isEmpty ? (u.host ?? a) : label; if !sources.stations.contains(where: { $0.url == a }) { sources.stations.append(RadioStation(name: n, url: a)) }; var t = Track(location: .url(a)); t.title = n; player.play([t]) }; Button(L("cancel"), role: .cancel) {} }
    }
    private func way(_ i: String, _ a: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { VStack(spacing: 10) { Image(systemName: i).font(.title2.weight(.semibold)).foregroundStyle(Color.signal).frame(height: 28); Text(a).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8) }.padding(.horizontal, 8).padding(.vertical, 16).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()) }
            .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
    }
    private struct Failures: View { @Environment(Library.self) private var library; var body: some View { List(Array(library.failures.enumerated()), id: \.offset) { _, f in VStack(alignment: .leading, spacing: 3) { Text(f.path).font(.subheadline.weight(.medium)); Text(f.reason).font(.footnote).foregroundStyle(Color.quiet) } }.navigationTitle(L("unreadable")).toolbarTitleDisplayMode(.inline) } }
}

struct RemoteView: View {
    let server: Server, path: String, name: String
    @Environment(Player.self) private var player; @Environment(Library.self) private var library; @Environment(Downloader.self) private var downloads
    @State private var items: [RemoteEntry] = []; @State private var loading = true; @State private var problem: String? = nil
    var body: some View {
        let ts = items.compactMap(\.track)
        List {
            DownloadBar().listRowSeparator(.hidden)
            ForEach(items.filter { $0.kind != .beside }) { e in
                if let t = e.track { TrackRow(track: t, number: t.trackNo, showArt: server.kind.isLibrary && t.trackNo == 0) { player.play(ts, at: ts.firstIndex { $0.id == t.id } ?? 0) }.swipeActions { save([e]) } }
                else { NavigationLink(value: Route.remote(server, e.id, e.name)) { HStack(spacing: 12) { Image(systemName: e.kind == .album ? "square.stack" : e.kind == .artist ? "music.mic" : "folder").foregroundStyle(Color.quiet).frame(width: 28); VStack(alignment: .leading) { Text(e.name).lineLimit(1); if !e.detail.isEmpty { Text(e.detail).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1) } } }.frame(minHeight: 44) }.swipeActions { save([e]) }.contextMenu { save([e]) } }
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        }.plainList().navigationTitle(name).toolbarTitleDisplayMode(.inline)
            .toolbar {
                if !ts.isEmpty { ToolbarItem(placement: .topBarTrailing) { Button(L("play"), systemImage: "play.fill") { player.play(ts) } } }
                if !items.isEmpty { ToolbarItem(placement: .topBarTrailing) { Menu(L("more"), systemImage: "ellipsis") {
                    if !ts.isEmpty { Button(L("add_library"), systemImage: "plus") { library.add(ts); downloads.readTags(of: ts); player.message = L("added_n", ts.count) } }
                    if !(path.isEmpty && ts.isEmpty) { Button(L("download_all"), systemImage: "arrow.down.circle") { downloads.take(items, from: server, folder: path.isEmpty ? "" : Downloader.safe(name)) } }
                } } }
            }
            .overlay { if loading { ProgressView() } else if let p = problem { ContentUnavailableView { Label(L("cannot_connect"), systemImage: "wifi.exclamationmark") } description: { Text(p) } actions: { Button(L("retry")) { Task { await load() } } } } else if items.isEmpty { EmptyNote(icon: "folder", title: L("nothing_here")) } }
            .task { if items.isEmpty { await load() } }.refreshable { await load(fresh: true) }
    }
    private func save(_ e: [RemoteEntry]) -> some View { Button(L("download"), systemImage: "arrow.down.circle") { downloads.take(e, from: server, folder: path.isEmpty ? "" : Downloader.safe(name)) }.tint(.gray) }
    private func load(fresh: Bool = false) async { loading = items.isEmpty; problem = nil; do { items = try await Remote(server).list(path, fresh: fresh) } catch { if items.isEmpty { problem = error.localizedDescription } }; loading = false }
}
