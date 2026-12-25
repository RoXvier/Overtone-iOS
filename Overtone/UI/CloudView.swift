import SwiftUI
import AuthenticationServices
import UniformTypeIdentifiers

/// Services that speak WebDAV under an address of their own, so only the account is left to fill in.
struct Preset: Identifiable, Hashable {
    var id: String; var name: String; var kind: Server.Kind = .webdav; var address = ""; var note: String? = nil; var icon = "externaldrive.connected.to.line.below"
    static var clouds: [Preset] { [.init(id: "gdrive", name: "Google Drive", kind: .gdrive, icon: "cloud"), .init(id: "dropbox", name: "Dropbox", kind: .dropbox, icon: "cloud"), .init(id: "onedrive", name: "OneDrive", kind: .onedrive, icon: "cloud"), .init(id: "mega", name: "MEGA", kind: .mega, icon: "cloud"), .init(id: "baidu", name: L("baidu"), kind: .baidu, icon: "cloud")] }
    static var dav: [Preset] { [.init(id: "nutstore", name: L("nutstore"), address: "https://dav.jianguoyun.com/dav/", note: "note_app_password"), .init(id: "pcloud", name: "pCloud", address: "https://webdav.pcloud.com", note: "note_pcloud"), .init(id: "koofr", name: "Koofr", address: "https://app.koofr.net/dav/Koofr", note: "note_app_password"), .init(id: "infini", name: "InfiniCLOUD", note: "note_infini"), .init(id: "dav", name: L("other_webdav"))] }
    static var bridge: Preset { .init(id: "openlist", name: "OpenList / AList", note: "note_openlist", icon: "point.3.connected.trianglepath.dotted") }
    static var shares: [Preset] { [.init(id: "smb", name: L("smb_name"), kind: .smb, icon: "desktopcomputer"), .init(id: "sftp", name: "SFTP (SSH)", kind: .sftp, icon: "terminal")] }
    static var jellyfin: Preset { .init(id: "jellyfin", name: "Jellyfin", kind: .jellyfin, icon: "music.note.house") }
    static var music: Preset { .init(id: "subsonic", name: "Subsonic / Navidrome", kind: .subsonic, icon: "music.note.house") }
}

struct ServerPicker: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section(L("cloud_drives")) { ForEach(Preset.clouds, content: row) }
            Section { row(Preset.bridge) } footer: { Text(L("openlist_covers")) }
            Section("WebDAV") { ForEach(Preset.dav, content: row) }
            Section(L("shares")) { ForEach(Preset.shares, content: row) }
            Section(L("music_servers")) { row(Preset.jellyfin); row(Preset.music) }
        }.navigationTitle(L("add_server")).toolbarTitleDisplayMode(.inline).navigationDestination(for: Preset.self) { ServerForm(kind: $0.kind, preset: $0) }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("cancel"), systemImage: "xmark") { dismiss() } } }
    }
    private func row(_ p: Preset) -> some View { NavigationLink(value: p) { Label(p.name, systemImage: p.icon).frame(minHeight: 32) } }
}

struct ServerForm: View {
    let kind: Server.Kind; var preset: Preset? = nil; var server: Server? = nil
    @Environment(Sources.self) private var sources; @Environment(Router.self) private var router; @Environment(\.webAuthenticationSession) private var web; @Environment(\.openURL) private var openURL
    @State private var name = ""; @State private var address = ""; @State private var user = ""; @State private var password = ""; @State private var client = ""; @State private var secret = ""; @State private var mfa = ""; @State private var needsCode = false
    @State private var key = ""; @State private var picking = false; @State private var nearby = Nearby()
    @State private var busy = false; @State private var problem: String? = nil; @State private var code: SignIn.Code? = nil; @State private var job: Task<Void, Never>? = nil
    private var oauth: Bool { [.gdrive, .dropbox, .onedrive, .baidu].contains(kind) }
    private var title: String { preset?.name ?? server?.name ?? kind.label }
    private var ready: Bool { oauth ? !client.isEmpty && (kind != .baidu || !secret.isEmpty) : kind == .mega ? Mega.link(address) != nil || !user.isEmpty && !password.isEmpty : !address.isEmpty }
    var body: some View {
        Form {
            if oauth { keys } else if kind == .mega { mega } else { plain }
            if let c = code { Section { LabeledContent(L("signin_code")) { Text(c.user).font(.title2.weight(.semibold).monospaced()).textSelection(.enabled) }; Button { UIPasteboard.general.string = c.user; openURL(c.page) } label: { Label(L("copy_open"), systemImage: "safari") } } footer: { Text(L("signin_code_text")) } }
            Section { TextField(L("name_optional"), text: $name) }
            if let p = problem { Section { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
        }
        .navigationTitle(title).toolbarTitleDisplayMode(.inline)
        .toolbar {
            if server != nil { ToolbarItem(placement: .cancellationAction) { Button(L("cancel"), systemImage: "xmark") { job?.cancel(); router.sheet = nil } } }
            ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(oauth ? L("sign_in") : L("connect"), systemImage: "checkmark") { connect() }.disabled(!ready) } }
        }
        .onAppear { guard client.isEmpty, address.isEmpty, user.isEmpty else { return }; if let s = server { name = s.name; address = s.address; user = s.user; client = s.clientID ?? ""; if oauth { secret = CloudKeys.read(s).secret } else { password = Keychain.get(s.id.uuidString); key = Net.keyText(s.id) } } else { address = preset?.address ?? ""; client = UserDefaults.standard.string(forKey: "client." + kind.rawValue) ?? "" } }
        .onAppear { if kind == .smb || kind == .sftp { nearby.start(kind) } }
        .onDisappear { job?.cancel(); nearby.stop() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { r in
            guard case .success(let u) = r else { return }; let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
            if let t = try? String(contentsOf: u, encoding: .utf8), t.contains("PRIVATE KEY-----") { key = t; problem = nil } else { problem = L("err_ssh_key") }
        }
    }
    @ViewBuilder private var plain: some View {
        if !nearby.found.isEmpty { Section(L("nearby")) { ForEach(nearby.found, id: \.address) { n in Button { address = n.address; if name.isEmpty { name = n.name } } label: { HStack { Label(n.name, systemImage: "desktopcomputer"); Spacer(); if address == n.address { Image(systemName: "checkmark") } } }.tint(.primary) } } }
        Section { TextField(hint, text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled(); account } footer: { Text(preset?.note.map { L($0) } ?? L([Server.Kind.subsonic: "subsonic_text", .jellyfin: "jellyfin_text", .smb: "smb_text", .sftp: "sftp_text"][kind] ?? "webdav_text")) }
        if kind == .sftp { Section { if key.isEmpty { Button { picking = true } label: { Label(L("ssh_key"), systemImage: "key") }.tint(.primary) } else { LabeledContent { Button(L("remove"), role: .destructive) { key = "" } } label: { Label(L("ssh_key_set"), systemImage: "key.fill") } } } footer: { Text(L("ssh_key_text")) } }
    }
    private var hint: String { preset?.id == "openlist" ? "http://192.168.1.10:5244/dav" : [Server.Kind.subsonic: "https://music.example.com", .jellyfin: "http://192.168.1.10:8096", .smb: "192.168.1.10/Music", .sftp: "192.168.1.10"][kind] ?? "https://example.com/dav" }
    @ViewBuilder private var account: some View {
        TextField(kind == .mega ? L("email") : L("user"), text: $user).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username).keyboardType(kind == .mega ? .emailAddress : .default); SecureField(L("password"), text: $password).textContentType(.password)
    }
    @ViewBuilder private var mega: some View {
        Section { account; if needsCode { TextField(L("two_step_code"), text: $mfa).keyboardType(.numberPad).textContentType(.oneTimeCode) } }
        Section { TextField("https://mega.nz/folder/…", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled() } header: { Text(L("or_public_link")) } footer: { Text(L("note_mega")) }
    }
    @ViewBuilder private var keys: some View {
        Section {
            TextField(kind == .baidu ? "AppKey" : kind == .dropbox ? "App key" : "Client ID", text: $client).textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced()); if kind == .baidu { SecureField("SecretKey", text: $secret) }
            if kind != .baidu, !client.isEmpty { LabeledContent(L("redirect")) { Text(SignIn(kind, client: client).redirect).font(.caption.monospaced()).multilineTextAlignment(.trailing).textSelection(.enabled) } }
            if let u = URL(string: ["gdrive": "https://console.cloud.google.com/auth/clients", "dropbox": "https://www.dropbox.com/developers/apps", "onedrive": "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade", "baidu": "https://pan.baidu.com/union/console/applist"][kind.rawValue] ?? "") { Link(destination: u) { Label(L("get_key"), systemImage: "arrow.up.forward.square") } }
        } footer: { Text(L("note_" + kind.rawValue)) }
    }

    private func keep(_ s: Server) { if let i = sources.servers.firstIndex(where: { $0.id == s.id }) { sources.servers[i] = s } else { sources.servers.append(s) }; busy = false; router.sheet = nil }
    private func connect() {
        busy = true; problem = nil; code = nil; var s = server ?? Server(kind: kind, name: "", address: "", user: ""); let id = client.trimmingCharacters(in: .whitespacesAndNewlines)
        s.address = address.trimmingCharacters(in: .whitespacesAndNewlines); s.user = user.trimmingCharacters(in: .whitespacesAndNewlines); s.clientID = oauth ? id : nil
        s.name = !name.isEmpty ? name : preset.map { ["dav", "openlist", "subsonic", "jellyfin", "smb", "sftp"].contains($0.id) ? kind == .smb || kind == .sftp ? Net.address(s)?.host ?? s.address : URL(string: s.address.contains("://") ? s.address : "http://" + s.address)?.host ?? s.address : $0.name } ?? kind.label
        s.name = String(s.name.prefix(60)); let ready = s, sshKey = kind == .sftp ? key : ""
        job = Task {
            do {
                if oauth {
                    UserDefaults.standard.set(id, forKey: "client." + kind.rawValue); let p: CloudKeys.Pair
                    if kind == .baidu { let c = try await SignIn.code(client: id); code = c; p = try await SignIn.wait(c, client: id, secret: secret.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    else { let q = SignIn(kind, client: id); guard let u = q.page else { throw Remote.Failure(text: L("err_address")) }; p = try await q.finish(try await web.authenticate(using: u, callbackURLScheme: q.scheme)) }
                    await CloudKeys.shared.keep(p, for: ready); try await Cloud(ready).check()
                } else if kind == .mega {
                    Mega.forget(ready.id); if Mega.link(ready.address) == nil { try await Mega.shared(ready).signIn(password: password, code: mfa.isEmpty ? nil : mfa); Keychain.set(password, for: ready.id.uuidString) }; try await Cloud(ready).check()
                } else if kind == .smb || kind == .sftp {
                    guard let a = Net.address(ready) else { throw Remote.Failure(text: L("err_address")) }; let w = password, share = Net.split(ready, a.base, "").share; var last = ready
                    last.pin = kind == .sftp ? try await Net.away { try Net.open(ready, share: share, password: w, key: sshKey, pin: "").1 } : nil   // connecting by hand accepts the host key shown now
                    if kind == .smb { _ = try await Net.away { try Net.open(ready, share: share, password: w, key: "", pin: "") } }
                    Net.sweep(all: true); Keychain.set(w, for: ready.id.uuidString); if sshKey.isEmpty { Keychain.remove(ready.id.uuidString + ".key") } else { Keychain.set(sshKey, for: ready.id.uuidString + ".key") }
                    do { _ = try await Remote(last).list("") } catch { if server == nil { Keychain.remove(ready.id.uuidString); Keychain.remove(ready.id.uuidString + ".key") }; throw error }
                    try Task.checkCancellation(); keep(last); return
                } else { try await Remote(ready, password: password).check(); Keychain.set(password, for: ready.id.uuidString) }
                try Task.checkCancellation(); keep(ready)
            } catch let e as Mega.Failure where e.needsCode { needsCode = true; problem = e.text }
            catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin { problem = L("err_signin_cancelled") }
            catch is CancellationError {} catch { problem = error.localizedDescription }
            busy = false; code = nil
        }
    }
}

/// Computers and NAS boxes that announce themselves on the local network.
@MainActor @Observable final class Nearby: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    struct Host: Hashable { var name: String, address: String }
    private(set) var found: [Host] = []
    @ObservationIgnored private var browser: NetServiceBrowser? = nil
    @ObservationIgnored private var asked: [NetService] = []
    @ObservationIgnored private var usual = 0
    func start(_ k: Server.Kind) { guard browser == nil else { return }; usual = k == .smb ? 445 : 22; let b = NetServiceBrowser(); b.delegate = self; b.searchForServices(ofType: k == .smb ? "_smb._tcp." : "_sftp-ssh._tcp.", inDomain: "local."); browser = b }
    func stop() { browser?.stop(); browser = nil; asked.forEach { $0.stop() }; asked = [] }
    nonisolated func netServiceBrowser(_ b: NetServiceBrowser, didFind s: NetService, moreComing: Bool) { nonisolated(unsafe) let s = s; MainActor.assumeIsolated { asked.append(s); s.delegate = self; s.resolve(withTimeout: 8) } }
    nonisolated func netServiceDidResolveAddress(_ s: NetService) {
        nonisolated(unsafe) let s = s
        MainActor.assumeIsolated { guard var h = s.hostName else { return }; if h.hasSuffix(".") { h.removeLast() }; let n = Host(name: s.name, address: s.port == usual || s.port <= 0 ? h : "\(h):\(s.port)"); if !found.contains(n) { found.append(n); found.sort { $0.name < $1.name } } }
    }
}

struct DownloadBar: View {
    @Environment(Downloader.self) private var d
    var body: some View {
        if d.busy { HStack(spacing: 14) { VStack(alignment: .leading, spacing: 8) { Text(L("downloading", min(d.done + 1, max(d.total, 1)), max(d.total, 1))).font(.subheadline.weight(.medium).monospacedDigit()); ProgressView(value: min(1, (Double(d.done) + d.part) / Double(max(d.total, 1)))).tint(.primary); Text(d.current).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1) }; Button(L("cancel"), systemImage: "xmark") { d.cancel() }.labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 44, height: 44) }.padding(16).background(Color.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }
}

/// Drives that offer no way in for other apps still let their own app hand files over.
struct OtherApps: View {
    var body: some View {
        List {
            Section { ForEach(Array(["other_apps_1", "other_apps_2", "other_apps_3"].enumerated()), id: \.offset) { i, k in Label { Text(L(k)) } icon: { Image(systemName: "\(i + 1).circle") } } } footer: { Text(L("other_apps_note")) }
            Section { Label { Text(L("files_app_text")) } icon: { Image(systemName: "folder") } }
            Section { Label { Text(L("openlist_covers")) } icon: { Image(systemName: "point.3.connected.trianglepath.dotted") } }
        }.navigationTitle(L("other_apps")).toolbarTitleDisplayMode(.inline)
    }
}
