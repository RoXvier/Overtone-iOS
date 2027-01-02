import SwiftUI
import AppIntents

@main struct OvertoneApp: App {
    @State private var library = Library.shared; @State private var player = Player.shared; @State private var settings = Settings.shared; @State private var sources = Sources.shared; @State private var router = Router.shared
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Group { if Demo.bare { Color.ground } else { RootView() } }.frame(width: Demo.size?.width, height: Demo.size?.height).environment(library).environment(player).environment(settings).environment(sources).environment(router).environment(Downloader.shared)
                .task { Outside.shared.begin(); await library.load(); player.restore(); library.rescan(); Demo.run() }
                .onOpenURL { if $0.scheme == "overtone" { router.sheet = nil; if player.current != nil { router.showPlayer() } } else { Importer.take([$0]) } }
                .onChange(of: phase) { a, b in if b == .active, a == .background { library.rescan() } }
        }
        .commands {
            CommandMenu(L("playback")) {
                Button(L("play_pause")) { player.toggle() }.keyboardShortcut(.space, modifiers: [])
                Button(L("next")) { player.next() }.keyboardShortcut(.rightArrow, modifiers: .command)
                Button(L("previous")) { player.previous() }.keyboardShortcut(.leftArrow, modifiers: .command)
                Button(L("forward_15")) { player.skip(15) }.keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
                Button(L("back_15")) { player.skip(-15) }.keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
                Button(L("favourite")) { if let t = player.current { library.toggleFav(t) } }.keyboardShortcut("l", modifiers: .command)
            }
        }
    }
}

struct ShuffleAllIntent: AudioPlaybackIntent { static let title: LocalizedStringResource = "shuffle_all"; @MainActor func perform() async throws -> some IntentResult { await Library.shared.load(); let l = Library.shared; Player.shared.play(l.resolve(l.index.songs), shuffled: true); return .result() } }
struct OvertoneShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayPauseIntent(), phrases: ["\(.applicationName) play or pause"], shortTitle: "play_pause", systemImageName: "playpause.fill")
        AppShortcut(intent: ShuffleAllIntent(), phrases: ["Shuffle \(.applicationName)"], shortTitle: "shuffle_all", systemImageName: "shuffle")
    }
}

/// Drives the app to a given screen for automated checks: `-demo album`, `-demo player`, …  Does nothing in normal use.
@MainActor enum Demo {
    /// `-frame 951x669` lays the app out in that much room, to see one screen size on another device.
    static let size: CGSize? = { let a = ProcessInfo.processInfo.arguments; guard let i = a.firstIndex(of: "-frame"), i + 1 < a.count else { return nil }; let p = a[i + 1].split(separator: "x").compactMap { Double($0) }; return p.count == 2 ? CGSize(width: p[0], height: p[1]) : nil }()
    /// `-crease v` or `-crease h` pretends that the frame is half folded there.
    static let crease: Bool? = { let a = ProcessInfo.processInfo.arguments; guard let i = a.firstIndex(of: "-crease"), i + 1 < a.count else { return nil }; return a[i + 1] == "v" }()
    /// The self-test checks everything but the screen, and leaves it empty: drawing glass without a graphics chip can bring a build machine to a halt.
    static let bare: Bool = { let a = ProcessInfo.processInfo.arguments; return a.firstIndex(of: "-demo").map { $0 + 1 < a.count && a[$0 + 1] == "selftest" } ?? false }()
    #if DEBUG
    /// `-printed`: an ordinary cover with a picture, a border and words on it, to see what becomes of those.
    @MainActor static let printed: Cover? = {
        guard ProcessInfo.processInfo.arguments.contains("-printed") else { return nil }
        let n: CGFloat = 900, f = UIGraphicsImageRendererFormat(); f.scale = 1
        let i = UIGraphicsImageRenderer(size: CGSize(width: n, height: n), format: f).image { c in
            let g = CGGradient(colorsSpace: nil, colors: [UIColor(red: 0.98, green: 0.6, blue: 0.36, alpha: 1).cgColor, UIColor(red: 0.42, green: 0.25, blue: 0.55, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
            c.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: n), options: [])
            UIColor(red: 1, green: 0.88, blue: 0.59, alpha: 1).setFill(); c.cgContext.fillEllipse(in: CGRect(x: 270, y: 230, width: 360, height: 360))
            UIColor(red: 0.24, green: 0.15, blue: 0.33, alpha: 1).setFill(); let m = UIBezierPath(); m.move(to: CGPoint(x: 0, y: 720)); for p in [(260, 430), (480, 700), (650, 520), (900, 760), (900, 900), (0, 900)] { m.addLine(to: CGPoint(x: p.0, y: p.1)) }; m.close(); m.fill()
            UIColor.white.setStroke(); c.cgContext.setLineWidth(8); c.cgContext.stroke(CGRect(x: 18, y: 18, width: n - 36, height: n - 36))
            func say(_ t: String, _ y: CGFloat, _ s: CGFloat) { (t as NSString).draw(at: CGPoint(x: 60, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: s, weight: .bold), .foregroundColor: UIColor.white]) }
            say("专辑名称", 50, 96); say("底部文字也要看到", 780, 70)
        }
        return Cover(image: i, tone: Tone(r: 0.18, g: 0.11, b: 0.24).readable(), generated: false)
    }()
    #endif
    static let empty = ProcessInfo.processInfo.arguments.contains("-empty")
    static func run() {
        let a = ProcessInfo.processInfo.arguments; guard let i = a.firstIndex(of: "-demo"), i + 1 < a.count else { return }; let what = a[i + 1]
        Task {
            for _ in 0..<150 { if !Library.shared.scanning && Library.shared.index.songs.count > 0 { break }; try? await Task.sleep(for: .milliseconds(200)) }
            let l = Library.shared, p = Player.shared, r = Router.shared, s = Settings.shared; guard let album = l.index.albums.filter({ $0.title == "板面图形" }).max(by: { $0.tracks.count < $1.tracks.count }) ?? l.index.albums.first else { return }
            if what != "home" { p.play(album.tracks, at: min(1, album.tracks.count - 1)); try? await Task.sleep(for: .seconds(4)) }
            switch what {
            case "album": r.open(.album(album.id)); case "player": r.showPlayer(); case "loop": p.repeatMode = .one; case "playerqueue": r.showPlayer(); try? await Task.sleep(for: .seconds(3)); r.sheet = .queue; case "lyrics": UserDefaults.standard.set("lyrics", forKey: "playerMode"); r.showPlayer(); case "bars", "waterfall", "scope", "meters": UserDefaults.standard.set("spectrum", forKey: "playerMode"); UserDefaults.standard.set(what, forKey: "visual"); r.showPlayer()
            case "playlists", "smart", "editor": if l.smart.isEmpty { l.smart = [SmartList.templates[3], SmartList.templates[0]] }; if what == "smart" { r.open(.smart(l.smart[0].id)) } else { r.open(.playlists) }; if what == "editor" { r.sheet = .smart(l.smart[0]) }
            case "duplicates": r.open(.duplicates)
            case "smb", "sftp", "jellyfin": var v = Server(kind: Server.Kind(rawValue: what)!, name: "", address: "", user: ""); v.name = what; r.sheet = .server(v)
            case "sound": s.sound.enabled = true; s.sound.bands[1].gain = 4.5; s.sound.bands[4].gain = -3; s.sound.bands[7].gain = 3; r.pane = .sound
            case "sources": r.pane = .sources; case "drives": r.sheet = .server(nil); case "info": r.sheet = .info(l.tracks.values.first { $0.textEncoding != nil } ?? album.tracks[0]); case "settings": r.library.append(Route.settings); case "songs": r.open(.songs); case "queue": r.sheet = .queue; case "output": r.sheet = .output; case "search": r.pane = .search
            case "selftest": await SelfTest.run()
            default: break
            }
        }
    }
}
