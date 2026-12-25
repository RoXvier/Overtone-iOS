import Foundation
import ActivityKit
import AppIntents
import WidgetKit

/// What is playing, small enough to hand to the widgets and the Live Activity.
struct Glance: Codable, Hashable, Sendable {
    var id = "", title = "", artist = "", spec = "", path = ""
    var playing = false, live = false
    var begin = Date(), end = Date()          // the times this song would have started and will finish, at the current speed
    var at = 0.0, length = 0.0                // position in seconds, for when it is paused
    var r = 0.09, g = 0.1, b = 0.12, light = false

    static let widget = "NowPlaying", control = "PlayPause"
    /// Signing tools give the shared folder a name of their own and note it in the app's Info.plist. Without one there is no shared folder.
    static let box: URL? = {
        let names = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []) + ["group.com.roxvier.overtone"]
        return names.lazy.compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }.first
    }()
    static var file: URL? { box?.appendingPathComponent("now.json") }
    static var cover: URL? { box?.appendingPathComponent("now.jpg") }
    static var small: URL? { box?.appendingPathComponent("small.jpg") }
    static func read() -> Glance? { file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Glance.self, from: $0) } }
    func write() { if let f = Self.file, let d = try? JSONEncoder().encode(self) { try? d.write(to: f, options: .atomic) } }
    /// The same state for the eye: a second of drift in the clock does not count.
    func same(_ o: Glance) -> Bool { var a = self, z = o; let near = abs(begin.timeIntervalSince(o.begin)) < 1.2 && abs(at - o.at) < (playing ? 1e9 : 0.5); a.begin = z.begin; a.end = z.end; a.at = z.at; z.at = a.at; return a == z && (near || !playing && abs(at - o.at) < 0.5) }
}

struct NowActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable { var now: Glance; var line = "", next = ""; var thumb: Data? = nil }
}

// Buttons outside the app. iOS runs them inside the app, which is why the widget's own copy does nothing.
struct PlayPauseIntent: AudioPlaybackIntent, LiveActivityIntent { static let title: LocalizedStringResource = "play_pause"; init() {}; @MainActor func perform() async throws -> some IntentResult { await Remotes.toggle(); return .result() } }
struct NextIntent: AudioPlaybackIntent, LiveActivityIntent { static let title: LocalizedStringResource = "next"; init() {}; @MainActor func perform() async throws -> some IntentResult { await Remotes.next(); return .result() } }
struct PreviousIntent: AudioPlaybackIntent, LiveActivityIntent { static let title: LocalizedStringResource = "previous"; init() {}; @MainActor func perform() async throws -> some IntentResult { await Remotes.previous(); return .result() } }

@MainActor enum Remotes {
    #if WIDGETS
    static func toggle() async {}
    static func next() async {}
    static func previous() async {}
    #else
    private static func ready() async { await Library.shared.load(); Player.shared.restore() }
    // iOS redraws the widget the moment these return, so they return when the player has got there
    private static func until(_ f: () -> Bool) async { for _ in 0..<40 where !f() { try? await Task.sleep(for: .milliseconds(50)) } }
    static func toggle() async { await ready(); let p = Player.shared, was = p.isPlaying; p.toggle(); await until { p.isPlaying != was || p.current == nil }; note("toggle") }
    static func next() async { await ready(); let p = Player.shared; p.next(); await until { p.state != .loading }; note("next") }
    static func previous() async { await ready(); let p = Player.shared; p.previous(); await until { p.state != .loading }; note("previous") }
    private static func note(_ s: String) { // for the automated checks
        #if DEBUG
        let u = Paths.documents.appendingPathComponent("remotes.txt"), old = (try? String(contentsOf: u, encoding: .utf8)) ?? "", p = Player.shared; try? (old + "\(Date()) \(s) \(p.current?.title ?? "-") \(p.state) glance \(Glance.read()?.title ?? "-") \(Glance.read()?.playing ?? false)\n").write(to: u, atomically: true, encoding: .utf8)
        #endif
    }
    #endif
}
