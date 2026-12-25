import SwiftUI

struct SourcesView: View {
    @Environment(Sources.self) private var sources; @Environment(Library.self) private var library; @Environment(Router.self) private var router; @Environment(Player.self) private var player
    @State private var linking = false; @State private var importing = false; @State private var asking = false; @State private var address = ""; @State private var label = ""
    var body: some View {
        List {
            if library.scanning { ScanBar().listRowBackground(Color.clear).listRowSeparator(.hidden) }
            Section(L("on_device")) {
                row("iphone", L("app_files"), L("app_files_text")) { importing = true }
                Button { library.rescan() } label: { Label(L("rescan"), systemImage: "arrow.clockwise") }.disabled(library.scanning)
                if !library.failures.isEmpty { NavigationLink { Failures() } label: { Label(L("n_unreadable", library.failures.count), systemImage: "exclamationmark.triangle") } }
            }.listRowBackground(Color.raised)
            Section { ForEach(sources.folders) { f in Label { VStack(alignment: .leading) { Text(f.name); if sources.unreachable.contains(f.id) { Text(L("folder_offline")).font(.footnote).foregroundStyle(Color.quiet) } } } icon: { Image(systemName: "folder") } }.onDelete { s in for i in s { let f = sources.folders[i]; sources.unlink(f); library.removeAll { if case .folder(let id, _) = $0.location { return id == f.id }; return false } } }
                Button { linking = true } label: { Label(L("link_folder"), systemImage: "plus") }
            } header: { Text(L("linked_folders")) } footer: { Text(L("linked_text")) }.listRowBackground(Color.raised)
            Section { ForEach(sources.servers) { s in NavigationLink(value: Route.remote(s, "", s.name)) { Label { VStack(alignment: .leading) { Text(s.name); Text(s.kind == .webdav ? "WebDAV" : "Subsonic").font(.footnote).foregroundStyle(Color.quiet) } } icon: { Image(systemName: "server.rack") } }.swipeActions { Button(L("delete"), systemImage: "trash", role: .destructive) { Keychain.remove(s.id.uuidString); sources.servers.removeAll { $0.id == s.id }; library.removeAll { if case .remote(let id, _) = $0.location { return id == s.id }; return false } }; Button(L("edit"), systemImage: "pencil") { router.sheet = .server(s) } } }
                Button { router.sheet = .server(nil) } label: { Label(L("add_server"), systemImage: "plus") }
            } header: { Text(L("servers")) } footer: { Text(L("servers_text")) }.listRowBackground(Color.raised)
            Section(L("radio")) { ForEach(sources.stations) { s in Button { var t = Track(location: .url(s.url)); t.title = s.name; player.play([t]) } label: { Label(s.name, systemImage: "dot.radiowaves.left.and.right") } }.onDelete { sources.stations.remove(atOffsets: $0) }
                Button { address = ""; label = ""; asking = true } label: { Label(L("open_address"), systemImage: "link") }
            }.listRowBackground(Color.raised)
        }
        .scrollContentBackground(.hidden).background(Color.ground).tint(.primary).navigationTitle(L("sources")).toolbarTitleDisplayMode(.inlineLarge)
        .fileImporter(isPresented: $linking, allowedContentTypes: [.folder]) { if case .success(let u) = $0 { Importer.take([u]) } }
        .background { Color.clear.fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { if case .success(let u) = $0 { Importer.take(u) } } }
        .alert(L("open_address"), isPresented: $asking) { TextField("https://…", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL); TextField(L("name"), text: $label); Button(L("play")) { let a = address.trimmingCharacters(in: .whitespacesAndNewlines); guard let u = URL(string: a), u.scheme?.hasPrefix("http") == true else { player.message = L("err_address"); return }; let n = label.isEmpty ? (u.host ?? a) : label; if !sources.stations.contains(where: { $0.url == a }) { sources.stations.append(RadioStation(name: n, url: a)) }; var t = Track(location: .url(a)); t.title = n; player.play([t]) }; Button(L("cancel"), role: .cancel) {} }
    }
    private func row(_ i: String, _ a: String, _ b: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Label { VStack(alignment: .leading, spacing: 2) { Text(a); Text(b).font(.footnote).foregroundStyle(Color.quiet) } } icon: { Image(systemName: i) } } }
    private struct Failures: View { @Environment(Library.self) private var library; var body: some View { List(Array(library.failures.enumerated()), id: \.offset) { _, f in VStack(alignment: .leading, spacing: 3) { Text(f.path).font(.subheadline.weight(.medium)); Text(f.reason).font(.footnote).foregroundStyle(Color.quiet) } }.navigationTitle(L("unreadable")).toolbarTitleDisplayMode(.inline) } }
}

struct ServerForm: View {
    let server: Server?
    @Environment(Sources.self) private var sources; @Environment(\.dismiss) private var dismiss
    @State private var kind = Server.Kind.subsonic; @State private var name = ""; @State private var address = ""; @State private var user = ""; @State private var password = ""; @State private var busy = false; @State private var problem: String? = nil
    var body: some View {
        Form {
            Section { Picker(L("kind"), selection: $kind) { Text("Subsonic").tag(Server.Kind.subsonic); Text("WebDAV").tag(Server.Kind.webdav) }.pickerStyle(.segmented) } footer: { Text(kind == .subsonic ? L("subsonic_text") : L("webdav_text")) }
            Section { TextField("https://music.example.com", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled(); TextField(L("user"), text: $user).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username); SecureField(L("password"), text: $password).textContentType(.password); TextField(L("name_optional"), text: $name) }
            if let p = problem { Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
        }
        .navigationTitle(server == nil ? L("add_server") : L("edit")).toolbarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("cancel"), systemImage: "xmark") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(L("connect"), systemImage: "checkmark") { connect() }.disabled(address.isEmpty) } } }
        .onAppear { if let s = server { kind = s.kind; name = s.name; address = s.address; user = s.user; password = Keychain.get(s.id.uuidString) } }
    }
    private func connect() {
        busy = true; problem = nil; var s = server ?? Server(kind: kind, name: "", address: "", user: ""); s.kind = kind; s.address = address.trimmingCharacters(in: .whitespacesAndNewlines); s.user = user; s.name = name.isEmpty ? (URL(string: s.address.contains("://") ? s.address : "http://" + s.address)?.host ?? s.address) : name
        Task { do { try await Remote(s, password: password).check(); Keychain.set(password, for: s.id.uuidString); if let i = sources.servers.firstIndex(where: { $0.id == s.id }) { sources.servers[i] = s } else { sources.servers.append(s) }; dismiss() } catch { problem = error.localizedDescription }; busy = false }
    }
}

struct RemoteView: View {
    let server: Server, path: String, name: String
    @Environment(Player.self) private var player; @Environment(Library.self) private var library
    @State private var items: [RemoteEntry] = []; @State private var loading = true; @State private var problem: String? = nil
    var body: some View {
        let ts = items.compactMap(\.track)
        List {
            ForEach(items) { e in
                if let t = e.track { TrackRow(track: t, number: t.trackNo, showArt: server.kind == .subsonic && t.trackNo == 0) { player.play(ts, at: ts.firstIndex { $0.id == t.id } ?? 0) } }
                else { NavigationLink(value: Route.remote(server, e.id, e.name)) { HStack(spacing: 12) { Image(systemName: e.kind == .album ? "square.stack" : e.kind == .artist ? "music.mic" : "folder").foregroundStyle(Color.quiet).frame(width: 28); VStack(alignment: .leading) { Text(e.name).lineLimit(1); if !e.detail.isEmpty { Text(e.detail).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1) } } }.frame(minHeight: 44) } }
            }.listRowBackground(Color.clear).listRowSeparatorTint(Color.hair)
        }.plainList().navigationTitle(name).toolbarTitleDisplayMode(.inline)
            .toolbar { if !ts.isEmpty { Button(L("play"), systemImage: "play.fill") { player.play(ts) }; Button(L("add_library"), systemImage: "plus") { library.add(ts); player.message = L("added_n", ts.count) } } }
            .overlay { if loading { ProgressView() } else if let p = problem { ContentUnavailableView { Label(L("cannot_connect"), systemImage: "wifi.exclamationmark") } description: { Text(p) } actions: { Button(L("retry")) { Task { await load() } } } } else if items.isEmpty { EmptyNote(icon: "folder", title: L("nothing_here")) } }
            .task { if items.isEmpty { await load() } }.refreshable { await load() }
    }
    private func load() async { loading = items.isEmpty; problem = nil; do { items = try await Remote(server).list(path) } catch { if items.isEmpty { problem = error.localizedDescription } }; loading = false }
}
