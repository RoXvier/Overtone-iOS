import SwiftUI

struct RootView: View {
    @Environment(Router.self) private var router; @Environment(Library.self) private var library; @Environment(Player.self) private var player; @Environment(Settings.self) private var settings
    @Environment(\.horizontalSizeClass) private var hSize; @Environment(\.colorScheme) private var scheme
    @Namespace private var zoom
    @State private var name = ""; @State private var covered = false
    static let phone = UIDevice.current.userInterfaceIdiom == .phone
    var body: some View {
        @Bindable var router = router
        GeometryReader { g in
            // three arrangements, chosen by the room there is, never by the model
            let regular = hSize == .regular, halves = regular && g.size.width >= 820 && g.size.width < 1000 && g.size.width > g.size.height && g.size.height >= 520, side = regular && g.size.width >= 1000
            // iPhone Duo, opened: tabs and buttons keep the place they have when it is closed, along the right edge, so both pages live inside each tab
            // Where there is room for both, the full-screen player leaves first and the second page follows: changing size and closing at once leaves iOS stuck between the two.
            let roomy = halves || side, pages = roomy && !router.playing && !covered, book = halves && pages && Self.phone, half = (g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing) / 2
            HStack(spacing: 0) {
                TabView(selection: $router.pane) {
                    Tab(L("library"), systemImage: "books.vertical", value: Pane.library) { Book(on: book, tab: .library, left: half - g.safeAreaInsets.leading) { Shell(path: $router.library) { LibraryHome() } } }
                    Tab(L("sources"), systemImage: "externaldrive.connected.to.line.below", value: Pane.sources) { Book(on: book, tab: .sources, left: half - g.safeAreaInsets.leading) { Shell(path: $router.sources) { SourcesView() } } }
                    Tab(L("sound"), systemImage: "slider.vertical.3", value: Pane.sound) { Book(on: book, tab: .sound, left: half - g.safeAreaInsets.leading) { Shell(path: .constant(NavigationPath())) { SoundView() } } }
                    Tab(value: Pane.search, role: .search) { Book(on: book, tab: .search, left: half - g.safeAreaInsets.leading) { Shell(path: $router.search) { SearchView() } } }
                }
                .modifier(TabLook()).tabBarMinimizeBehavior(.onScrollDown)
                .modifier(Accessory(on: !pages && player.current != nil, zoom: zoom, scheme: scheme))
                .environment(\.horizontalSizeClass, halves && !Self.phone ? .compact : hSize)
                .inspector(isPresented: .constant(side && pages)) { NowPlayingView(pane: true).inspectorColumnWidth(min: 320, ideal: 366, max: 420) }
                // two pages like an open book: exactly half each, so the seam of iPhone Duo falls between them
                if halves && pages && !Self.phone { NowPlayingView(pane: true).frame(width: half - g.safeAreaInsets.trailing) }
            }
            .onChange(of: roomy, initial: true) { _, w in router.wide = w }
            // Both displays of iPhone Duo are much squarer than any other iPhone's
            .onChange(of: max(g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing, g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom) > 1.6 * min(g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing, g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom), initial: true) { _, long in router.steady = Self.phone && long }
            .task(id: roomy) { if roomy { await uncover() } }
            .task(id: router.playing) { if !router.playing, covered { try? await Task.sleep(for: .seconds(1)); if !Task.isCancelled { covered = false } } }
        }
        .fullScreenCover(isPresented: $router.playing) { NowPlayingView(pane: false).frame(width: Demo.size?.width, height: Demo.size?.height).modifier(Grow(on: router.steady, zoom: zoom)).onAppear { covered = true }.onDisappear { covered = false }.sheet(item: $router.sheet) { SheetView(kind: $0) }.modifier(Message()) }
        .sheet(item: Binding(get: { router.playing ? nil : router.sheet }, set: { router.sheet = $0 })) { SheetView(kind: $0) }
        .alert(L("new_playlist"), isPresented: Binding(get: { router.newPlaylist != nil }, set: { if !$0 { router.newPlaylist = nil } })) {
            TextField(L("name"), text: $name)
            Button(L("create")) { library.playlists.append(Playlist(name: name.isEmpty ? L("new_playlist") : name, tracks: router.newPlaylist ?? [])); name = ""; router.newPlaylist = nil }
            Button(L("cancel"), role: .cancel) { name = ""; router.newPlaylist = nil }
        }
        .modifier(Message())
        .preferredColorScheme(settings.theme == 1 ? .light : settings.theme == 2 ? .dark : nil)
        .onChange(of: settings.keepAwake && player.isPlaying) { _, v in UIApplication.shared.isIdleTimerDisabled = v }
    }
    /// The phone was opened, or the window grew, with the player in front: once the new size has settled it goes away without an animation. A sheet on top of it comes back afterwards.
    private func uncover() async {
        guard router.playing else { return }; try? await Task.sleep(for: .milliseconds(450)); guard !Task.isCancelled, router.playing else { return }
        let sheet = router.sheet; var still = Transaction(); still.disablesAnimations = true
        if sheet != nil { withTransaction(still) { router.sheet = nil }; try? await Task.sleep(for: .milliseconds(350)); if Task.isCancelled { router.sheet = sheet; return } }
        withTransaction(still) { router.playing = false }
        if let sheet { try? await Task.sleep(for: .milliseconds(600)); if router.sheet == nil { router.sheet = sheet } }
    }
}

private struct Grow: ViewModifier { let on: Bool, zoom: Namespace.ID; func body(content: Content) -> some View { if on { content.navigationTransition(.zoom(sourceID: "player", in: zoom)) } else { content } } }

/// A phone has tabs and nothing else; an iPad may turn them into a sidebar.
private struct TabLook: ViewModifier { func body(content: Content) -> some View { if RootView.phone { content.tabViewStyle(.tabBarOnly) } else { content.tabViewStyle(.sidebarAdaptable) } } }

/// The opened book: the right page is exactly what the closed iPhone Duo shows, tabs and buttons included, and the player joins it on the left.
private struct Book<Content: View>: View {
    let on: Bool, tab: Pane, left: CGFloat; @ViewBuilder var content: () -> Content
    @Environment(Router.self) private var router; @Environment(\.horizontalSizeClass) private var hSize
    var body: some View {
        HStack(spacing: 0) {
            if on { Group { if router.pane == tab { NowPlayingView(pane: true, page: true) } else { Tone.plain.color.ignoresSafeArea() } }.frame(width: left) }
            content().environment(\.horizontalSizeClass, on ? .compact : hSize)
        }
    }
}

private struct Accessory: ViewModifier {
    let on: Bool; let zoom: Namespace.ID; let scheme: ColorScheme
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) { content.tabViewBottomAccessory(isEnabled: on) { MiniPlayer(scheme: scheme).matchedTransitionSource(id: "player", in: zoom) } }
        else if on { content.tabViewBottomAccessory { MiniPlayer(scheme: scheme).matchedTransitionSource(id: "player", in: zoom) } } else { content }
    }
}

/// Short notices that never block.
struct Message: ViewModifier {
    @Environment(Player.self) private var player
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let m = player.message {
                Text(m).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 18).padding(.vertical, 12).glassEffect(.regular, in: .capsule).padding(.horizontal, 24).padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity)).onTapGesture { player.message = nil }.task(id: m) { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { player.message = nil } }.accessibilityAddTraits(.isStaticText)
            }
        }.animation(.snappy, value: player.message)
    }
}

/// One tab.
struct Shell<Content: View>: View {
    @Binding var path: NavigationPath; @ViewBuilder var content: () -> Content
    var body: some View { NavigationStack(path: $path) { content().navigationDestination(for: Route.self) { Destination(route: $0) } } }
}

struct Destination: View {
    let route: Route; @Environment(Library.self) private var library
    var body: some View {
        switch route {
        case .albums: AlbumsView()
        case .artists: GroupsView(kind: "artists", groups: library.index.artists)
        case .composers: GroupsView(kind: "composers", groups: library.index.composers)
        case .genres: GroupsView(kind: "genres", groups: library.index.genres)
        case .specs: GroupsView(kind: "specs", groups: library.index.specs)
        case .songs: SongsView(title: L("songs"), tracks: library.resolve(library.index.songs))
        case .favourites: SongsView(title: L("favourites"), tracks: library.favourites)
        case .mostPlayed: SongsView(title: L("most_played"), tracks: library.mostPlayed)
        case .recent: ScrollView { AlbumGrid(albums: Array(library.recentAlbums.prefix(60))).padding(20) }.background(Color.ground).navigationTitle(L("recently_added"))
        case .playlists: PlaylistsView()
        case .album(let id): AlbumView(id: id)
        case .group(let k, let n): GroupView(kind: k, name: n)
        case .playlist(let id): PlaylistView(id: id)
        case .smart(let id): SmartListView(id: id)
        case .duplicates: DuplicatesView()
        case .folder(let p): FolderView(path: p)
        case .settings: SettingsView()
        case .remote(let s, let p, let n): RemoteView(server: s, path: p, name: n)
        }
    }
}

struct SheetView: View {
    let kind: SheetKind
    var body: some View {
        switch kind {
        case .info(let t): NavigationStack { InspectorView(track: t) }
        case .convert(let ts): NavigationStack { ConvertView(tracks: ts) }
        case .queue: NavigationStack { QueueView() }.presentationDetents([.medium, .large]).presentationBackground(.thickMaterial)
        case .eq: NavigationStack { SoundView(sheet: true) }
        case .server(let s): NavigationStack { if let s { ServerForm(kind: s.kind, server: s) } else { ServerPicker() } }
        case .smart(let s): NavigationStack { SmartEditor(list: s ?? SmartList(), isNew: s == nil || !Library.shared.smart.contains { $0.id == s?.id }) }
        case .output: NavigationStack { OutputView() }.presentationDetents([.medium, .large]).presentationBackground(.thickMaterial)
        }
    }
}

/// The glass under it takes on the colours of whatever scrolls by, so the bar keeps its own ground and the text stays readable over any cover.
struct MiniPlayer: View {
    let scheme: ColorScheme
    @Environment(Player.self) private var player; @Environment(Router.self) private var router; @Environment(\.tabViewBottomAccessoryPlacement) private var place
    var body: some View {
        if let t = player.current {
            HStack(spacing: 12) {
                Button { router.showPlayer() } label: {
                    HStack(spacing: 12) {
                        ArtView(track: t, size: 36, radius: 18).frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 0) { Text(t.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1); if place != .inline { Text(t.displayArtist).font(.caption).foregroundStyle(Color.quiet).lineLimit(1) } }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(L("open_player", t.displayTitle))
                Button { player.toggle() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 40, height: 40).contentTransition(.symbolEffect(.replace)) }.accessibilityLabel(player.isPlaying ? L("pause") : L("play"))
                if place != .inline { Button { player.next() } label: { Image(systemName: "forward.fill").font(.body).frame(width: 36, height: 40) }.accessibilityLabel(L("next")) }
            }.buttonStyle(.plain).padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(scheme == .dark ? Color.white : Color.black).background(Color.ground.opacity(0.72), in: Capsule()).environment(\.colorScheme, scheme)
        }
    }
}
