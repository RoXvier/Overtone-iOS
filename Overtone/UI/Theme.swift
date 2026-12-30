import SwiftUI
import UIKit
import CoreImage

extension Font {
    /// Wide system letters for names and figures: the app's voice.
    static func wide(_ size: CGFloat, _ weight: Font.Weight = .semibold, relativeTo style: Font.TextStyle = .body) -> Font { .system(size: UIFontMetrics(forTextStyle: style.ui).scaledValue(for: size), weight: weight).width(.expanded) }
}
private extension Font.TextStyle { var ui: UIFont.TextStyle { switch self { case .largeTitle: return .largeTitle; case .title: return .title1; case .title2: return .title2; case .title3: return .title3; case .headline: return .headline; case .subheadline: return .subheadline; case .footnote: return .footnote; case .caption: return .caption1; default: return .body } } }

extension Color {
    static let ground = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.051, green: 0.059, blue: 0.071, alpha: 1) : UIColor(red: 0.945, green: 0.949, blue: 0.957, alpha: 1) })
    static let raised = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.102, green: 0.114, blue: 0.133, alpha: 1) : .white })
    static let quiet = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.64, green: 0.663, blue: 0.702, alpha: 1) : UIColor(red: 0.353, green: 0.376, blue: 0.416, alpha: 1) })
    static let hair = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.11) })
    /// Lies on the colours of the page and lets some of them through.
    static let panel = raised.opacity(0.66)
    static let signal = Color(red: 1, green: 0.357, blue: 0.22)
}

/// A cover at any size, loaded in the background.
struct ArtView: View {
    let track: Track?; var size: CGFloat = 60; var radius: CGFloat = 12; var onTone: ((Tone) -> Void)? = nil
    @State private var cover: Cover? = nil
    @Environment(\.displayScale) private var scale
    private var pixels: Int { let p = Int(size * scale); return p <= 180 ? 180 : p <= 480 ? 480 : 1200 }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.quiet.opacity(0.18))
            if let c = cover { Image(uiImage: c.image).resizable().scaledToFill() }
        }
        .aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .task(id: track?.art(pixels)) { guard let r = track?.art(pixels) else { cover = nil; return }; let c = await ArtworkStore.shared.cover(r); if !Task.isCancelled { cover = c; onTone?(c.tone) } }
        .accessibilityHidden(true)
    }
}

struct TrackRow: View {
    let track: Track; var number: Int? = nil; var showArt = true; var tap: () -> Void
    @Environment(Player.self) private var player; @Environment(Library.self) private var library; @Environment(Settings.self) private var settings
    var body: some View {
        let on = player.current?.id == track.id
        Button(action: tap) {
            HStack(spacing: 13) {
                if showArt { ArtView(track: track, size: 46, radius: 11).frame(width: 46, height: 46) }
                else if let n = number { Group { if on { Image(systemName: player.isPlaying ? "waveform" : "pause.fill").symbolEffect(.variableColor.iterative, isActive: player.isPlaying) } else { Text(n > 0 ? "\(n)" : "·") } }.font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(on ? Color.signal : Color.quiet).frame(minWidth: 26) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.displayTitle).font(.body.weight(on ? .semibold : .medium)).foregroundStyle(on && showArt ? Color.signal : Color.primary).lineLimit(1)
                    let sub = subtitle; if !sub.isEmpty { Text(sub).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1) }
                }
                Spacer(minLength: 6)
                if library.stat(track.id).fav { Image(systemName: "star.fill").font(.caption2).foregroundStyle(Color.quiet).accessibilityLabel(L("favourite")) }
                VStack(alignment: .trailing, spacing: 2) {
                    Text(clock(track.duration)).font(.footnote.monospacedDigit()).foregroundStyle(Color.quiet)
                    if showArt { Text(track.spec).font(.caption2.weight(.medium)).foregroundStyle(Color.quiet).lineLimit(1) }
                }
            }.frame(minHeight: 50).background { if on { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.panel).padding(.horizontal, -10).padding(.vertical, -3) } }.contentShape(Rectangle())
        }.buttonStyle(.plain).contextMenu { TrackMenu(track: track) }.accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
    private var subtitle: String {
        if !settings.subtitleFormat.isEmpty { return TitleFormat(source: settings.subtitleFormat).render(track) }
        return showArt ? [track.displayArtist, track.album].filter { !$0.isEmpty }.joined(separator: " · ") : (track.artist != track.albumArtist ? track.artist : "")
    }
}

struct TrackMenu: View {
    let track: Track
    @Environment(Player.self) private var player; @Environment(Library.self) private var library; @Environment(Router.self) private var router
    var body: some View {
        Section {
            Button(L("play_next"), systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([track]) }
            Button(L("add_queue"), systemImage: "text.append") { player.append([track]) }
            Button(library.stat(track.id).fav ? L("unfavourite") : L("favourite"), systemImage: library.stat(track.id).fav ? "star.slash" : "star") { library.toggleFav(track) }
            if library.tracks[track.id] != nil { AddToPlaylistMenu(tracks: [track]) }
        }
        Section {
            if let a = library.album(track.albumKey) { Button(L("go_album"), systemImage: "square.stack") { router.open(.album(a.id)) } }
            Button(L("file_info"), systemImage: "info.circle") { router.sheet = .info(track) }
            if !track.location.isRemote { Button(L("convert"), systemImage: "arrow.triangle.2.circlepath") { router.sheet = .convert([track]) } }
        }
    }
}
struct AddToPlaylistMenu: View {
    let tracks: [Track]; @Environment(Library.self) private var library; @Environment(Router.self) private var router
    var body: some View {
        Menu(L("add_playlist"), systemImage: "music.note.list") {
            Button(L("new_playlist"), systemImage: "plus") { router.newPlaylist = tracks.map(\.id) }
            ForEach(library.playlists) { p in Button(p.name) { if let i = library.playlists.firstIndex(where: { $0.id == p.id }) { library.playlists[i].tracks += tracks.map(\.id) } } }
        }
    }
}

enum Route: Hashable { case albums, artists, songs, composers, genres, specs, playlists, favourites, mostPlayed, recent, album(String), group(String, String), playlist(UUID), smart(UUID), duplicates, folder(String), settings, remote(Server, String, String) }
enum SheetKind: Identifiable { case info(Track), convert([Track]), queue, eq, server(Server?), output, smart(SmartList?)
    var id: String { switch self { case .info(let t): return "i" + t.id; case .convert: return "c"; case .queue: return "q"; case .eq: return "e"; case .server(let s): return "s" + (s?.id.uuidString ?? ""); case .output: return "o"; case .smart(let s): return "m" + (s?.id.uuidString ?? "") } } }
enum Pane: Hashable { case library, sources, sound, search }

@MainActor @Observable final class Router {
    static let shared = Router()
    var pane = Pane.library
    var library = NavigationPath()
    var sources = NavigationPath()
    var search = NavigationPath()
    var playing = false
    var tone = Tone.plain    // of the player beside the pages; the tabs float on it
    var sheet: SheetKind? = nil
    var newPlaylist: [String]? = nil
    var wide = false       // a now-playing pane is already on screen
    /// The screen keeps its size, so iOS may present the player and let it grow out of the mini player. Not so on iPhone Duo and in iPad windows.
    var steady: Bool { Self.rigid && !square }
    var square = false     // seen once with the shape of an iPhone Duo display
    private static let rigid: Bool = {
        var n = utsname(); uname(&n); let id = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? withUnsafeBytes(of: &n.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return UIDevice.current.userInterfaceIdiom == .phone && id != "iPhone19,4"
    }()
    func open(_ r: Route) { playing = false; if wide { full = false; touched = false }; sheet = nil; if pane == .search { search.append(r) } else { pane = .library; library.append(r) } }
    func back() { if pane == .search { if !search.isEmpty { search.removeLast() } } else if !library.isEmpty { library.removeLast() } }
    // MARK: big screens: pages and player side by side, or the player alone
    enum Split: String { case half, side }
    private(set) var split = Split(rawValue: UserDefaults.standard.string(forKey: "layoutSplit") ?? "") ?? .half { didSet { UserDefaults.standard.set(split.rawValue, forKey: "layoutSplit") } }
    private(set) var full = UserDefaults.standard.bool(forKey: "layoutFull") { didSet { UserDefaults.standard.set(full, forKey: "layoutFull") } }
    /// Which half was touched last while both were there, and what was there before.
    @ObservationIgnored var touched: Bool? = nil; @ObservationIgnored private var before = false
    func arrange(_ s: Split?) { withAnimation(.smooth(duration: 0.4)) { if let s { split = s; full = false; playing = false; touched = true } else { full = true; playing = true } } }
    /// iPhone Duo opens or closes, or turns: whoever was on the player finds the player again, and whoever was in the library the library.
    func resize(wide w: Bool, music: Bool) {
        guard w != wide else { return }; wide = w; var still = Transaction(); still.disablesAnimations = true
        withTransaction(still) { if w { before = playing; touched = nil; playing = full && music } else { playing = music && (playing || touched ?? before) } }
    }
    func showPlayer() { if !wide || full { withAnimation(.smooth(duration: 0.4)) { playing = true } } }
    func hidePlayer() { withAnimation(.smooth(duration: 0.35)) { playing = false; if wide { full = false; touched = nil; before = false } } }
}

struct EmptyNote: View { let icon: String, title: String; var text = ""; var body: some View { ContentUnavailableView { Label(title, systemImage: icon) } description: { if !text.isEmpty { Text(text) } } } }

/// The page takes on the colours of the music: the cover that is playing, far out of focus, from the top down. Glass has something to bend that way.
/// Pulled towards white or black first, so text stays readable over any cover.
struct Ambience: View {
    var track: Track? = nil
    @Environment(Player.self) private var player; @Environment(Library.self) private var library; @Environment(\.colorScheme) private var scheme; @Environment(\.accessibilityReduceTransparency) private var plain
    @State private var wash: UIImage? = nil
    var body: some View {
        let t = track ?? player.current ?? library.recentAlbums.first?.tracks.first, dark = scheme == .dark
        ZStack(alignment: .top) {
            Color.ground
            if let wash, !plain, !Demo.empty { GeometryReader { g in Image(uiImage: wash).resizable().interpolation(.high).frame(width: g.size.width, height: g.size.height).opacity(dark ? 0.75 : 0.6).mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.75), location: 0.4), .init(color: .black.opacity(0.28), location: 1)], startPoint: .top, endPoint: .bottom) } }.transition(.opacity) }
        }
        .ignoresSafeArea().accessibilityHidden(true)
        .task(id: "\(dark)|\(t?.albumKey ?? "")|\(t?.album.isEmpty == true ? t!.id : "")") {
            guard let r = t?.art(180) else { return }; let i = await ArtworkStore.shared.cover(r).image; guard !Task.isCancelled else { return }
            let w = await Task.detached(priority: .utility) { Self.make(i, dark) }.value; if !Task.isCancelled { withAnimation(.smooth(duration: 0.8)) { wash = w } }
        }
    }
    nonisolated private static func make(_ i: UIImage, _ dark: Bool) -> UIImage? {
        let n = CGSize(width: 72, height: 72), f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
        let s = UIGraphicsImageRenderer(size: n, format: f).image { _ in i.draw(in: CGRect(origin: .zero, size: n)) }
        guard let x = CIImage(image: s), let o = CIContext().createCGImage(x.clampedToExtent().applyingGaussianBlur(sigma: 13).applyingFilter("CIColorControls", parameters: ["inputSaturation": 1.35]).cropped(to: x.extent), from: x.extent) else { return nil }
        return UIGraphicsImageRenderer(size: n, format: f).image { c in UIImage(cgImage: o).draw(in: CGRect(origin: .zero, size: n)); UIColor(white: dark ? 0 : 1, alpha: dark ? 0.45 : 0.5).setFill(); c.fill(CGRect(origin: .zero, size: n), blendMode: .normal) }
    }
}

extension View {
    func panel(_ r: CGFloat = 28) -> some View { background(Color.panel, in: RoundedRectangle(cornerRadius: r, style: .continuous)).overlay { RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 1).allowsHitTesting(false) } }
    @ViewBuilder func plainList() -> some View { listStyle(.plain).scrollContentBackground(.hidden).background { Ambience() } }
}

/// Notices where a finger comes down and lets every other gesture have it.
struct TouchWatch: UIGestureRecognizerRepresentable {
    let seen: (CGPoint) -> Void
    final class Watch: UIGestureRecognizer {
        var seen: ((CGPoint) -> Void)?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { if let t = touches.first { seen?(t.location(in: nil)) }; state = .failed }
    }
    func makeUIGestureRecognizer(context: Context) -> Watch { let w = Watch(); w.cancelsTouchesInView = false; w.delaysTouchesEnded = false; w.seen = seen; return w }
    func updateUIGestureRecognizer(_ w: Watch, context: Context) { w.seen = seen }
}

extension GeometryProxy {
    /// The crease of a half folded iPhone Duo, in this view. Nothing while the phone is flat or closed.
    @MainActor var crease: CGRect? {
        if let c = Demo.crease, let s = Demo.size { let f = frame(in: .global), w = UIScreen.main.bounds; return c ? CGRect(x: w.midX - 20 - f.minX, y: w.midY - s.height / 2 - f.minY, width: 40, height: s.height) : CGRect(x: w.midX - s.width / 2 - f.minX, y: w.midY - 20 - f.minY, width: s.width, height: 40) }
        #if !OLD_SDK
        if #available(iOS 27.1, *) { return reservedRegions(kind: .division).first { $0.isActive }?.frame }
        #endif
        return nil
    }
}
