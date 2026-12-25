import UIKit
import ActivityKit
import WidgetKit

/// Keeps the Home Screen, Lock Screen and Dynamic Island in step with the player.
@MainActor final class Outside {
    static let shared = Outside()
    private var last = Glance(), art = "", thumb: Data? = nil, line = -1, activity: Activity<NowActivity>? = nil, quiet: Task<Void, Never>? = nil, begun = false, waiting: ActivityContent<NowActivity.ContentState>? = nil, sending = false, redraw: Task<Void, Never>? = nil

    /// Once at start: activities left over from a run that was ended from outside go away.
    func begin() {
        guard !begun else { return }; begun = true; if let g = Glance.read() { last.r = g.r; last.g = g.g; last.b = g.b; last.light = g.light }   // the colours of last time, until the cover is there
        Settings.shared.onActivity = { [weak self] in guard let self else { return }; if Settings.shared.activity { self.show(self.last) } else { self.close() } }
        for a in Activity<NowActivity>.activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { guard let self else { return }; if self.last.playing { self.show(self.last) } } }
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            let done = DispatchSemaphore(value: 0); Task.detached { for a in Activity<NowActivity>.activities { await a.end(nil, dismissalPolicy: .immediate) }; done.signal() }; _ = done.wait(timeout: .now() + 2)
        }
    }
    func update(_ p: Player) {
        var g = Glance(); let v = max(0.1, Settings.shared.speed)
        if let t = p.current {
            g.id = t.id; g.title = String(t.displayTitle.prefix(70)); g.artist = String(t.displayArtist.prefix(60)); g.spec = t.spec; g.path = p.path.process; g.playing = p.isPlaying; g.live = p.live; g.at = p.position; g.length = p.duration
            g.begin = Date().addingTimeInterval(-p.position / v); g.end = g.begin.addingTimeInterval(max(p.duration, 1) / v); g.r = last.r; g.g = last.g; g.b = last.b; g.light = last.light
        }
        if let t = p.current, art != t.art(480).key { // a new cover: fetch it first, then tell everyone once
            let q = t.art(480); art = q.key; line = -1; push(g)
            Task { let c = await ArtworkStore.shared.cover(q); guard self.art == q.key else { return }; self.keep(c) }
        } else { push(g) }
    }
    private func keep(_ c: Cover) {
        var g = last; g.r = c.tone.r; g.g = c.tone.g; g.b = c.tone.b; g.light = c.tone.light
        if let f = Glance.cover, let d = Self.shrink(c.image, 480).jpegData(compressionQuality: 0.82) { try? d.write(to: f, options: .atomic) }
        // An activity's text and picture must fit into 4 KB. With a shared folder the picture comes from there and can be sharp.
        thumb = nil; if let f = Glance.small, let d = Self.shrink(c.image, 168).jpegData(compressionQuality: 0.85) { try? d.write(to: f, options: .atomic) } else { for (side, q) in [(80.0, 0.45), (64, 0.4), (48, 0.4), (36, 0.35)] { if let d = Self.shrink(c.image, side).jpegData(compressionQuality: q), d.count < 1400 { thumb = d; break } } }
        push(g, force: true)
    }
    private static func shrink(_ i: UIImage, _ side: Double) -> UIImage { let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true; let k = side / max(1, min(i.size.width, i.size.height)), w = i.size.width * k, h = i.size.height * k; return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).image { _ in i.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h)) } }

    private func push(_ g: Glance, force: Bool = false) {
        guard force || !g.same(last) else { return }; let widgets = force || g.id != last.id || g.playing != last.playing || abs(g.at - last.at) > 3 || abs(g.begin.timeIntervalSince(last.begin)) > 3; last = g; g.write()
        if widgets { refresh() }
        show(g)
    }
    /// A new song brings several changes within a moment. iOS drops requests that follow each other too closely, so they are gathered into one, with a second look a little later.
    private func refresh() {
        redraw?.cancel(); redraw = Task {
            for pause in [0.35, 5] {
                try? await Task.sleep(for: .seconds(pause)); if Task.isCancelled { return }
                if Glance.box != nil { WidgetCenter.shared.reloadTimelines(ofKind: Glance.widget) }; ControlCenter.shared.reloadControls(ofKind: Glance.control)
            }
        }
    }
    /// Called several times a second while playing; does something only when the lyrics move on.
    func beat(_ p: Player) {
        guard activity != nil, let l = p.lyrics, l.synced else { return }; let n = l.index(at: p.position + 0.25) ?? -1; if n != line { line = n; show(last) }
    }
    private func state(_ g: Glance) -> NowActivity.ContentState {
        var s = NowActivity.ContentState(now: g, thumb: thumb)
        if let l = Player.shared.lyrics, l.synced, line >= 0, line < l.lines.count { s.line = String(l.lines[line].text.prefix(80)); if line + 1 < l.lines.count { s.next = String(l.lines[line + 1].text.prefix(80)) } }
        if let d = try? JSONEncoder().encode(s), d.count > 3800 { s.thumb = nil; s.next = "" }
        return s
    }
    private func show(_ g: Glance) {
        guard Settings.shared.activity, ActivityAuthorizationInfo().areActivitiesEnabled, !g.id.isEmpty else { close(); return }
        let c = ActivityContent(state: state(g), staleDate: g.playing && !g.live ? g.end.addingTimeInterval(30) : nil)
        if let a = activity, a.activityState == .active || a.activityState == .stale { waiting = c; if !sending { sending = true; Task { while let w = waiting { waiting = nil; await a.update(w) }; sending = false } } }   // the newest state wins
        else if g.playing, UIApplication.shared.applicationState == .active { activity = try? Activity.request(attributes: NowActivity(), content: c, pushType: nil) }   // iOS allows new ones only while the app is in front
        quiet?.cancel(); quiet = g.playing ? nil : Task { try? await Task.sleep(for: .seconds(600)); if !Task.isCancelled { self.close() } }
    }
    private func close() { quiet?.cancel(); guard let a = activity else { return }; activity = nil; Task { await a.end(nil, dismissalPolicy: .immediate) } }
}
