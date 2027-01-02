import SwiftUI
import AVKit
import CoreImage
import Accelerate

struct NowPlayingView: View {
    enum Mode: String { case art, lyrics, spectrum }
    let pane: Bool; var page = false, column: CGFloat = 0   // `page`: beside the pages of an opened iPhone Duo, with buttons of its own, because the edge belongs to the tabs there
    @Environment(Player.self) private var player; @Environment(Library.self) private var library; @Environment(Router.self) private var router
    @AppStorage("playerMode") private var mode = Mode.art
    @AppStorage("coverStyle") private var style = CoverStyle.immersive
    @State private var tone = Tone.plain
    @State private var cover: Cover? = nil

    var body: some View {
        Group {
            if page { Group { if let t = player.current { content(t) } else { idle } }.clipped().ignoresSafeArea(.container, edges: [.vertical, .trailing]) }
            else {
                NavigationStack {
                    Group { if let t = player.current { content(t) } else { idle } }.toolbar { bars }.toolbarTitleDisplayMode(.inline)
                }
            }
        }
        .environment(\.colorScheme, player.current == nil ? .dark : tone.scheme)
        .onChange(of: tone, initial: true) { _, t in if page { router.tone = t } }
        .task(id: player.current?.art(1200)) {
            guard let r = player.current?.art(1200) else { cover = nil; tone = .plain; return }
            var c = await ArtworkStore.shared.cover(r); guard !Task.isCancelled else { return }
            #if DEBUG
            if let p = Demo.front { c = p }
            #endif
            withAnimation(.smooth(duration: 0.45)) { cover = c; tone = c.tone }
        }
    }

    private var idle: some View {
        ZStack { Tone.plain.color.ignoresSafeArea(); VStack(spacing: 14) { Image(systemName: "waveform").font(.system(size: 40, weight: .medium)); Text(L("nothing_playing")).font(.headline); Text(L("nothing_playing_text")).font(.subheadline).opacity(0.75).multilineTextAlignment(.center) }.foregroundStyle(.white).padding(30) }
    }

    private func content(_ t: Track) -> some View {
        GeometryReader { g in
            let i = g.safeAreaInsets, row: CGFloat = page ? 46 + Self.edge + 4 : 0
            let e = page ? EdgeInsets(top: Self.edge, leading: 0, bottom: row, trailing: column) : i
            let s = Stage(size: page ? g.size : CGSize(width: g.size.width + i.leading + i.trailing, height: g.size.height + i.top + i.bottom), insets: e, crease: g.crease.map { page ? $0 : $0.offsetBy(dx: i.leading, dy: i.top) }, style: style)
            let o = page ? .zero : CGPoint(x: i.leading, y: i.top)
            ZStack(alignment: .topLeading) {
                Backdrop(cover: cover, tone: tone, hidden: mode != .art, frame: s.cover, size: s.size, style: style, across: s.across, near: s.near).offset(x: -o.x, y: -o.y)
                upper(t).frame(width: s.first.width, height: s.first.height).offset(x: s.first.minX - o.x, y: s.first.minY - o.y)
                Controls(track: t, tone: tone, centred: s.across).frame(width: s.second.width, height: s.second.height).offset(x: s.second.minX - o.x, y: s.second.minY - o.y)
                if page {
                    HStack(spacing: 0) { modes; styleButton; LayoutMenu(); Menu(L("more"), systemImage: "ellipsis") { more(t) } }.labelStyle(.iconOnly).buttonStyle(PageButton(width: min(50, (s.second.width - 24) / 7))).dynamicTypeSize(...DynamicTypeSize.xLarge).glassEffect(.regular, in: .capsule)
                        .frame(width: s.second.width, height: row, alignment: .top).offset(x: s.second.minX, y: s.size.height - row)
                }
            }.frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
        .foregroundStyle(tone.ink).tint(tone.ink)
    }
    private static let edge: CGFloat = 25   // the same distance from top and bottom as the bars of the system
    private struct PageButton: ButtonStyle { var width: CGFloat = 50; func makeBody(configuration c: Configuration) -> some View { c.label.font(.body.weight(.medium)).frame(width: width, height: 46).contentShape(Rectangle()).opacity(c.isPressed ? 0.5 : 1) } }
    private var styleButton: some View { Button(style == .immersive ? L("cover_whole") : L("cover_immersive"), systemImage: style == .immersive ? "photo.artframe" : "photo.fill") { withAnimation(.smooth(duration: 0.4)) { style = style == .immersive ? .whole : .immersive; mode = .art } } }

    @ViewBuilder private func upper(_ t: Track) -> some View {
        switch mode {
        case .art: Color.clear.contentShape(Rectangle()).onTapGesture { mode = .lyrics }.simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { v in if !pane, !router.steady, v.translation.height > 80, v.translation.height > abs(v.translation.width) * 2 { router.hidePlayer() } }).accessibilityHidden(true)
        case .lyrics: LyricsView().transition(.opacity)
        case .spectrum: VisualView(ink: tone.ink, light: tone.light).padding(.horizontal, 24).padding(.top, 12).transition(.opacity)
        }
    }

    @ToolbarContentBuilder private var bars: some ToolbarContent {
        if !pane { ToolbarItem(placement: .topBarLeading) { Button(L("close"), systemImage: "chevron.down") { router.hidePlayer() } } }
        if let t = player.current {
            ToolbarItem(placement: .topBarTrailing) { styleButton }
            if router.wide { ToolbarItem(placement: .topBarTrailing) { LayoutMenu() } }
            extras(t)
            ToolbarItemGroup(placement: .bottomBar) { modes }
        }
    }
    /// Where the bar runs out of room, iOS 27 adds a "…" for what did not fit. Ours goes in there, so there is only ever one.
    @ToolbarContentBuilder private func extras(_ t: Track) -> some ToolbarContent {
        #if OLD_SDK
        ToolbarItem(placement: .topBarTrailing) { Menu(L("more"), systemImage: "ellipsis") { more(t) } }
        #else
        if #available(iOS 27.0, *) { ToolbarOverflowMenu { more(t) } } else { ToolbarItem(placement: .topBarTrailing) { Menu(L("more"), systemImage: "ellipsis") { more(t) } } }
        #endif
    }
    @ViewBuilder private func more(_ t: Track) -> some View {
        TrackMenu(track: t)
        Section {
            Button(player.loop != nil ? L("loop_clear") : player.loopStart != nil ? L("loop_b") : L("loop_a"), systemImage: "repeat") { player.markLoop() }
            Menu(L("speed"), systemImage: "gauge.with.dots.needle.67percent") { SpeedPicker() }
            SleepMenu()
            if !player.chapters.isEmpty { Menu(L("chapters"), systemImage: "list.bullet.indent") { ForEach(Array(player.chapters.enumerated()), id: \.offset) { i, c in Button(c.title.isEmpty ? L("track_n", i + 1) : c.title) { player.seek(c.start) } } } }
        }
    }
    @ViewBuilder private var modes: some View {
        Button(L("lyrics"), systemImage: mode == .lyrics ? "quote.bubble.fill" : "quote.bubble") { flip(.lyrics) }
        Button(L("spectrum"), systemImage: mode == .spectrum ? "waveform.circle.fill" : "waveform") { flip(.spectrum) }
        if !page { Button(L("equalizer"), systemImage: "slider.vertical.3") { router.sheet = .eq } }   // beside the pages it is in the tabs
        Button(L("output"), systemImage: "airplay.audio") { router.sheet = .output }
        Button(L("queue"), systemImage: "list.bullet") { router.sheet = .queue }
    }
    private func flip(_ m: Mode) { withAnimation(.smooth(duration: 0.3)) { mode = mode == m ? .art : m } }
}

enum CoverStyle: String { case immersive, whole }

/// Pages and player, half and half or with a narrow column of pages, or the player alone.
struct LayoutMenu: View {
    @Environment(Router.self) private var router
    var body: some View {
        let now = router.playing ? 2 : router.split == .half ? 0 : 1
        Menu(L("layout"), systemImage: ["rectangle.split.2x1", "sidebar.left", "rectangle.fill"][now]) {
            Picker(L("layout"), selection: Binding(get: { now }, set: { router.arrange($0 == 0 ? .half : $0 == 1 ? .side : nil) })) {
                Label(L("layout_half"), systemImage: "rectangle.split.2x1").tag(0); Label(L("layout_side"), systemImage: "sidebar.left").tag(1); Label(L("layout_full"), systemImage: "rectangle.fill").tag(2)
            }.pickerStyle(.inline)
        }
    }
}

/// Where the cover, what may take its place, and the controls go. The cover is always there as a whole, whatever the shape of the screen, and nothing lies on the crease.
struct Stage {
    let size: CGSize, across: Bool; var near: CGFloat = 90; var cover = CGRect.zero, first = CGRect.zero, second = CGRect.zero
    init(size z: CGSize, insets: EdgeInsets, crease: CGRect?, style: CoverStyle) {
        size = z; var l = insets.leading, r = insets.trailing; let t = insets.top, b = insets.bottom, whole = style == .whole
        var fold: CGRect? = nil
        if let c = crease {
            let upright = c.height > c.width, at = upright ? c.midX / max(1, z.width) : c.midY / max(1, z.height)
            if at > 0.25, at < 0.75 { fold = c } else if upright { if at <= 0.25 { l = max(l, c.maxX) } else { r = max(r, z.width - c.minX) } }   // along an edge it only takes some room
        }
        across = fold.map { $0.height > $0.width } ?? (z.width > z.height && z.width >= 640)
        if across {
            let room = z.width - l - r, gap: CGFloat = whole ? 24 : room > 760 ? 20 : 16, need: CGFloat = room > 760 ? 324 : 262, high = whole ? z.height - max(t, 20) - max(b, 20) : z.height
            var s = min(high, room - need - gap); if let f = fold { s = min(high, f.minX - l - (whole ? 40 : 0)) }
            s = max(80, s); let edge = fold?.minX ?? l + s + gap; near = room > 760 ? 84 : 52   // the colours are ready where the text begins
            cover = CGRect(x: whole || fold != nil ? l + (edge - l - s) / 2 + (whole && fold == nil ? 12 : 0) : l, y: (z.height - s) / 2, width: s, height: s)
            first = CGRect(x: l, y: t, width: edge - l, height: z.height - t - b); let x = fold?.maxX ?? edge
            second = CGRect(x: x, y: t, width: z.width - r - x, height: z.height - t - b)
        } else {
            let room = z.width - l - r, top = whole ? max(t, 16) + 6 : 0, need: CGFloat = z.height < 720 ? 206 : 280; near = z.height < 720 ? 64 : 90
            var s = min(room - (whole ? 48 : 0), z.height - b - need - top - (whole ? 6 : 0)); if let f = fold { s = min(room - (whole ? 48 : 0), f.minY - top - (whole ? 6 : 0)) }
            s = max(80, s); let edge = fold?.minY ?? top + s + (whole ? 6 : 0)
            cover = CGRect(x: l + (room - s) / 2, y: fold != nil ? top + (edge - top - s) / 2 : top, width: s, height: s)
            first = CGRect(x: l, y: t, width: room, height: max(40, edge - t)); let y = fold?.maxY ?? edge
            second = CGRect(x: l, y: y, width: room, height: max(100, z.height - b - y))
        }
    }
}

/// The whole cover, either out of focus all over the screen around itself and behind the controls, or as a clean square on its ground.
struct Backdrop: View {
    let cover: Cover?; let tone: Tone; let hidden: Bool; let frame: CGRect, size: CGSize, style: CoverStyle, across: Bool, near: CGFloat
    private struct Key: Equatable { var cover: ObjectIdentifier?, alone: Bool, light: Bool, size: CGSize, frame: CGRect, across: Bool }
    private struct Shot { var image: UIImage, key: Key, n: Int }
    @State private var shot: Shot? = nil
    var body: some View {
        let clear = style == .whole, key = Key(cover: clear ? nil : cover.map { ObjectIdentifier($0.image) }, alone: hidden, light: tone.light, size: size, frame: frame, across: across)
        ZStack(alignment: .topLeading) {
            tone.color
            if !clear, let shot { Image(uiImage: shot.image).resizable().interpolation(.high).frame(width: size.width, height: size.height).id(shot.n).transition(.opacity) }
            if let c = cover {
                Image(uiImage: c.image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: frame.width, height: frame.height)
                    .clipShape(RoundedRectangle(cornerRadius: clear ? 14 : 0, style: .continuous)).overlay { if clear { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tone.ink.opacity(0.16), lineWidth: 1) } }.mask { edges(clear) }.offset(x: frame.minX, y: frame.minY).opacity(hidden ? 0 : 1)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading).clipped().animation(.smooth(duration: 0.35), value: hidden).accessibilityHidden(true).allowsHitTesting(false)
        .task(id: key) {
            guard let i = cover?.image, key.cover != nil else { shot = nil; return }
            let old = shot, same = old.map { $0.key.cover == key.cover && $0.key.alone == key.alone } ?? false
            if same { if old?.key == key { return }; try? await Task.sleep(for: .milliseconds(25)); if Task.isCancelled { return } }   // while a window is being dragged, only its last size counts
            let near = near
            guard let g = await Task.detached(priority: .userInitiated, operation: { Self.blur(i, key, near) }).value, !Task.isCancelled else { return }
            if same { shot = Shot(image: g, key: key, n: old!.n) } else { withAnimation(.smooth(duration: 0.35)) { shot = Shot(image: g, key: key, n: (old?.n ?? 0) + 1) } }
        }
    }
    /// Only the outermost rim gives way, and only where the picture does not end with the screen.
    private func edges(_ clear: Bool) -> some View {
        let k = clear ? 0 : 0.006, a = frame.minX > 1 ? k : 0, b = frame.maxX < size.width - 1 ? k : 0, c = frame.minY > 1 ? k : 0, d = frame.maxY < size.height - 1 ? k : 0
        return LinearGradient(stops: [.init(color: a > 0 ? .clear : .black, location: 0), .init(color: .black, location: a), .init(color: .black, location: 1 - b), .init(color: b > 0 ? .clear : .black, location: 1)], startPoint: .leading, endPoint: .trailing)
            .mask { LinearGradient(stops: [.init(color: c > 0 ? .clear : .black, location: 0), .init(color: .black, location: c), .init(color: .black, location: 1 - d), .init(color: d > 0 ? .clear : .black, location: 1)], startPoint: .top, endPoint: .bottom) }
    }
    nonisolated private static func blur(_ i: UIImage, _ key: Key, _ near: CGFloat) -> UIImage? {
        guard let g = i.cgImage, g.width > 0, g.height > 0, key.size.width > 1, key.size.height > 1, key.frame.width > 1, let space = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let info = CGImageAlphaInfo.noneSkipLast.rawValue, most = CGFloat(max(g.width, g.height)), pw = CGFloat(g.width) / most, ph = CGFloat(g.height) / most, cw = max(2, Int((256 * pw).rounded())), ch = max(2, Int((256 * ph).rounded()))
        var px = [UInt8](repeating: 0, count: cw * ch * 4)
        let drawn = px.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4, space: space, bitmapInfo: info) else { return false }
            c.interpolationQuality = .high; c.setShouldAntialias(false); c.draw(g, in: CGRect(x: 0, y: 0, width: cw, height: ch)); return true
        }
        guard drawn else { return nil }
        let k = min(256 / key.frame.width, (400_000 / (key.size.width * key.size.height)).squareRoot()), w = max(1, Int((key.size.width * k).rounded())), h = max(1, Int((key.size.height * k).rounded()))
        let sx = CGFloat(w) / key.size.width, sy = CGFloat(h) / key.size.height, f = key.frame, fw = f.width * pw, fh = f.height * ph
        let o = Halo(cover: px, cw: cw, ch: ch, width: w, height: h, x: Float((f.midX - fw / 2) * sx), y: Float((f.midY - fh / 2) * sy), w: Float(fw * sx), h: Float(fh * sy), near: Float(near * k), wide: Float(100 * k), across: key.across, light: key.light, alone: key.alone).render()
        guard !o.isEmpty, let d = CGDataProvider(data: Data(o) as CFData), let m = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: m)
    }
}

struct Controls: View {
    let track: Track; let tone: Tone; var centred = false
    @Environment(Player.self) private var player; @Environment(Library.self) private var library; @Environment(Router.self) private var router; @Environment(Settings.self) private var settings; @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        GeometryReader { g in
            let narrow = g.size.width < 360, slim = g.size.width < 320, tight = g.size.height < 330 || narrow, low = g.size.height < 236
            VStack(spacing: low ? 7 : tight ? 10 : 16) {
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.displayTitle).font(.wide(tight ? 26 : 31, relativeTo: .title)).lineLimit(g.size.height < 250 ? 1 : 2).minimumScaleFactor(0.75)
                        Text(settings.subtitleFormat.isEmpty ? [track.displayArtist, track.album].filter { !$0.isEmpty }.joined(separator: " · ") : TitleFormat(source: settings.subtitleFormat).render(track)).font(.callout.weight(.medium)).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    let fav = library.stat(track.id).fav
                    Button { library.toggleFav(track) } label: { Image(systemName: fav ? "star.fill" : "star").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }.accessibilityLabel(fav ? L("unfavourite") : L("favourite"))
                }
                Scrubber(ink: tone.ink, height: low ? 32 : tight ? 40 : 54)
                transport(tight, slim, low ? 60 : g.size.width < 285 ? 58 : tight ? 68 : 80, g.size.width < 285 ? 34 : 44)
                if g.size.height > (type > .large ? 310 : 278) { signal }
                if centred { Spacer(minLength: 0) } else { Spacer(minLength: 0).frame(maxHeight: tight ? 4 : 14) }
            }
            .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.xxxLarge).padding(.horizontal, g.size.width < 285 ? 8 : slim ? 12 : narrow ? 16 : 24).frame(maxWidth: 560).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private func transport(_ tight: Bool, _ slim: Bool, _ play: CGFloat, _ side: CGFloat) -> some View {
        HStack {
            Button { player.toggleShuffle() } label: { Image(systemName: "shuffle").font(.body.weight(.semibold)).opacity(player.shuffle ? 1 : 0.62).frame(width: side, height: 44).overlay(alignment: .bottom) { if player.shuffle { Circle().frame(width: 4, height: 4) } } }.accessibilityLabel(L("shuffle")).accessibilityValue(player.shuffle ? L("on") : L("off"))
            Spacer(minLength: 4)
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: slim ? 6 : 12) {
                    glass("backward.fill", slim ? 48 : tight ? 54 : 62, 0.36, L("previous")) { player.previous() }
                    glass(player.isPlaying ? "pause.fill" : "play.fill", play, 0.4, player.isPlaying ? L("pause") : L("play")) { player.toggle() }
                    glass("forward.fill", slim ? 48 : tight ? 54 : 62, 0.36, L("next")) { player.next() }
                }
            }
            Spacer(minLength: 4)
            Button { player.repeatMode = RepeatMode(rawValue: (player.repeatMode.rawValue + 1) % 3)! } label: { Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").font(.body.weight(.semibold)).opacity(player.repeatMode == .off ? 0.62 : 1).frame(width: side, height: 44).overlay(alignment: .bottom) { if player.repeatMode != .off { Circle().frame(width: 4, height: 4) } } }.accessibilityLabel(L("repeat")).accessibilityValue(L(["off", "repeat_all", "repeat_one"][player.repeatMode.rawValue]))
        }.sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying) { _, _ in settings.haptics }
    }
    private func glass(_ icon: String, _ d: CGFloat, _ k: CGFloat, _ name: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: icon).font(.system(size: d * k, weight: .semibold)).contentTransition(.symbolEffect(.replace)).frame(width: d, height: d).contentShape(Circle()) }.glassEffect(.clear.interactive(), in: .circle).accessibilityLabel(name)
    }
    private var signal: some View {
        Button { router.sheet = .output } label: {
            HStack(spacing: 8) { Text(player.path.source.isEmpty ? track.spec : player.path.source).layoutPriority(1); line; if !player.path.process.isEmpty { Text(player.path.short).layoutPriority(1); line }; Text(player.path.output.isEmpty ? L("ready") : player.path.output).layoutPriority(1) }
                .font(.caption.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.large).frame(height: 28).contentShape(Rectangle())
        }.accessibilityLabel(L("signal_path")).accessibilityValue([player.path.source, player.path.process, player.path.output, player.path.device].joined(separator: ", "))
    }
    private var line: some View { tone.ink.opacity(0.55).frame(height: 1.5).frame(minWidth: 8) }
}

struct Scrubber: View {
    let ink: Color; let height: CGFloat
    @Environment(Player.self) private var player
    @State private var drag: Double? = nil
    var body: some View {
        let d = max(player.duration, 0.01), p = (drag ?? player.position) / d
        VStack(spacing: 5) {
            GeometryReader { g in
                Canvas { c, s in
                    let step: CGFloat = 5, n = max(1, Int(s.width / step)), w = player.waveform; var a = Path(), b = Path()
                    for i in 0..<n {
                        let f = Double(i) / Double(n), v = w.isEmpty ? 0.06 : CGFloat(w[min(w.count - 1, Int(f * Double(w.count)))]), h = max(3, v * (s.height - 3)), x = CGFloat(i) * step + 1.2
                        let r = Path(roundedRect: CGRect(x: x, y: (s.height - h) / 2, width: 2.4, height: h), cornerRadius: 1.2)
                        if f < p { a.addPath(r) } else { b.addPath(r) }
                    }
                    c.fill(b, with: .color(ink.opacity(0.4))); c.fill(a, with: .color(ink))
                    if let l = player.loop { for x in [l.lowerBound, l.upperBound] { c.fill(Path(CGRect(x: s.width * x / d - 1, y: 0, width: 2, height: s.height)), with: .color(ink)) } }
                }
                .animation(.smooth(duration: 0.4), value: player.waveform).contentShape(Rectangle().inset(by: -8))
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in if !player.live { drag = min(1, max(0, v.location.x / g.size.width)) * d } }.onEnded { _ in if let t = drag { player.seek(t) }; drag = nil })
            }.frame(height: height)
            HStack { Text(clock(drag ?? player.position)); Spacer(); if player.live { Text(L("live")) } else { Text("-" + clock(max(0, player.duration - (drag ?? player.position)))) } }.font(.footnote.weight(.medium).monospacedDigit())
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(L("position")).accessibilityValue(L("position_of", clock(player.position), clock(player.duration)))
        .accessibilityAdjustableAction { player.skip($0 == .increment ? 15 : -15) }
    }
}

struct LyricsView: View {
    @Environment(Player.self) private var player
    var body: some View {
        if let l = player.lyrics {
            if l.synced {
                TimelineView(.periodic(from: .now, by: 0.05)) { _ in
                    let t = player.livePosition() + 0.12
                    Synced(lyrics: l, time: t, now: l.index(at: t)) { player.seek($0) }
                }
            } else { ScrollView { VStack(alignment: .leading, spacing: 10) { ForEach(l.lines) { Text($0.text.isEmpty ? " " : $0.text) } }.font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(24) }.scrollIndicators(.hidden) }
        } else { VStack(spacing: 8) { Image(systemName: "quote.bubble").font(.title); Text(L("no_lyrics")).font(.headline); Text(L("no_lyrics_text")).font(.subheadline).opacity(0.8).multilineTextAlignment(.center) }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
    private struct Synced: View {
        let lyrics: Lyrics; let time: Double; let now: Int?; let seek: (Double) -> Void
        var body: some View {
            ScrollViewReader { r in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(lyrics.lines) { l in
                            Button { seek(l.t) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Group { if l.id == now, !l.words.isEmpty { l.words.reduce(Text("")) { Text("\($0)\(Text($1.text).foregroundStyle(.primary.opacity($1.t <= time ? 1 : 0.45)))") } } else { Text(l.text.isEmpty ? "♪" : l.text) } }.font(.title2.weight(.semibold))
                                    if let x = l.translation { Text(x).font(.body.weight(.medium)).opacity(0.85) }
                                }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).opacity(l.id == now ? 1 : 0.62).contentShape(Rectangle())
                            }.buttonStyle(.plain).id(l.id)
                        }
                    }.padding(.horizontal, 24).padding(.vertical, 40)
                }.scrollIndicators(.hidden)
                    // lines fade out before they reach the buttons at the top
                    .mask { VStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 36); Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24) } }
                    .onChange(of: now, initial: true) { _, n in if let n { withAnimation(.smooth(duration: 0.45)) { r.scrollTo(n, anchor: .init(x: 0, y: 0.38)) } } }
            }
        }
    }
}

/// Live analyser fed by the samples that were just played.
final class Analyser {
    private let n = 4096; private let setup = vDSP_DFT_zop_CreateSetup(nil, 4096, .FORWARD)!; private var win = [Float](repeating: 0, count: 4096)
    private(set) var bands = [Float](repeating: 0, count: 40), peaks = [Float](repeating: 0, count: 40)
    private var l = [Float](repeating: 0, count: 4096), r = [Float](repeating: 0, count: 4096), im = [Float](repeating: 0, count: 4096), or = [Float](repeating: 0, count: 4096), oi = [Float](repeating: 0, count: 4096)
    init() { vDSP_hann_window(&win, 4096, Int32(vDSP_HANN_NORM)) }
    deinit { vDSP_DFT_DestroySetup(setup) }
    func step(_ p: OpaquePointer, active: Bool) {
        let rate = Float(ot_player_tap(p, &l, &r, Int32(n))); var x = [Float](repeating: 0, count: n)
        for i in 0..<n { x[i] = active ? (l[i] + r[i]) * 0.5 * win[i] : 0 }
        vDSP_DFT_Execute(setup, x, im, &or, &oi)
        let k = bands.count, lo: Float = 32, hi: Float = min(18000, rate * 0.48)
        for b in 0..<k {
            let f0 = lo * powf(hi / lo, Float(b) / Float(k)), f1 = lo * powf(hi / lo, Float(b + 1) / Float(k)); let a = max(1, Int(f0 / rate * Float(n))), z = min(n / 2 - 1, max(a, Int(f1 / rate * Float(n))))
            var m: Float = 0; for i in a...z { m = max(m, or[i] * or[i] + oi[i] * oi[i]) }
            let db = 10 * log10f(max(1e-12, m / Float(n * n) * 4)), v = min(1, max(0, (db + 72 + Float(b) * 0.35) / 66))
            bands[b] = v > bands[b] ? bands[b] + (v - bands[b]) * 0.65 : bands[b] * 0.86 + v * 0.14; peaks[b] = max(bands[b], peaks[b] - 0.009)
        }
    }
}
struct SpectrumView: View {
    let ink: Color; @Environment(Player.self) private var player; @State private var a = Analyser()
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !player.isPlaying && a.peaks.allSatisfy { $0 < 0.01 })) { t in
            Canvas { c, s in
                _ = t.date; a.step(player.output.player, active: player.state == .playing); let n = a.bands.count, w = s.width / CGFloat(n), bw = max(2, w - 3)
                for i in 0..<n { let x = CGFloat(i) * w + (w - bw) / 2, h = max(bw, CGFloat(a.bands[i]) * s.height), q = CGFloat(a.peaks[i]) * s.height; c.fill(Path(roundedRect: CGRect(x: x, y: s.height - max(h, q), width: bw, height: max(h, q)), cornerRadius: bw / 2), with: .color(ink.opacity(0.28))); c.fill(Path(roundedRect: CGRect(x: x, y: s.height - h, width: bw, height: h), cornerRadius: bw / 2), with: .color(ink)) }
            }
        }.accessibilityLabel(L("spectrum"))
    }
}

struct QueueView: View {
    @Environment(Player.self) private var player; @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            if let t = player.current { Section(L("now_playing")) { TrackRow(track: t) { player.toggle() } } }
            Section(player.upNext.isEmpty ? "" : L("up_next", player.upNext.count)) {
                ForEach(player.upNext) { i in TrackRow(track: i.track) { player.jump(to: i) } }.onMove { player.move(from: $0, to: $1) }.onDelete { player.removeUpNext(at: $0) }
            }
        }.overlay { if player.current == nil { EmptyNote(icon: "list.bullet", title: L("queue_empty")) } }
            .navigationTitle(L("queue")).toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button(L("clear")) { player.clearUpNext() }.disabled(player.upNext.isEmpty) }; ToolbarItem(placement: .topBarTrailing) { EditButton() }; ToolbarItem(placement: .confirmationAction) { Button(L("done"), systemImage: "checkmark") { dismiss() } } }
    }
}

struct SpeedPicker: View { @Environment(Settings.self) private var settings; var body: some View { @Bindable var s = settings; Picker(L("speed"), selection: $s.speed) { ForEach([0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3], id: \.self) { Text(times($0)).tag($0) } } } }
struct SleepMenu: View {
    @Environment(Player.self) private var player
    var body: some View {
        Menu(L("sleep_timer"), systemImage: player.sleepAt != nil || player.sleepAfterTrack ? "moon.fill" : "moon") {
            if let s = player.sleepAt { Text(L("sleep_until", s.formatted(date: .omitted, time: .shortened))) }
            ForEach([10, 15, 30, 45, 60, 90], id: \.self) { m in Button(L("n_minutes", m)) { player.sleepAt = Date().addingTimeInterval(Double(m) * 60); player.sleepAfterTrack = false } }
            Button(L("after_track")) { player.sleepAfterTrack = true; player.sleepAt = nil }
            if player.sleepAt != nil || player.sleepAfterTrack { Button(L("cancel_timer"), role: .destructive) { player.sleepAt = nil; player.sleepAfterTrack = false } }
        }
    }
}

struct RoutePicker: UIViewRepresentable { func makeUIView(context: Context) -> AVRoutePickerView { let v = AVRoutePickerView(); v.prioritizesVideoDevices = false; v.tintColor = .label; v.activeTintColor = .label; return v }; func updateUIView(_ v: AVRoutePickerView, context: Context) {} }

struct OutputView: View {
    @Environment(Player.self) private var player; @Environment(Settings.self) private var settings; @Environment(\.dismiss) private var dismiss
    var body: some View {
        @Bindable var s = settings; let r = player.output.route
        Form {
            Section { HStack(spacing: 14) { Image(systemName: r.isUSB ? "cable.connector" : r.isWireless ? "wave.3.right" : r.type == "Speaker" ? "speaker.wave.2" : "headphones").font(.title2).frame(width: 34); VStack(alignment: .leading) { Text(r.name.isEmpty ? L("no_device") : r.name).font(.headline); Text(player.path.output.isEmpty ? L("ready") : player.path.output).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }; Spacer(); RoutePicker().frame(width: 44, height: 44).accessibilityLabel(L("choose_device")) } }
            Section(L("signal_path")) { LabeledContent(L("path_source"), value: player.path.source.isEmpty ? "–" : player.path.source); LabeledContent(L("path_process"), value: player.path.process.isEmpty ? "–" : player.path.process).multilineTextAlignment(.trailing); LabeledContent(L("output"), value: player.path.output.isEmpty ? "–" : player.path.output) }
            Section { Toggle(L("bypass"), isOn: $s.bitPerfect).tint(Color.signal) } footer: { Text(L("bypass_text")) }
            Section { Toggle(L("dop"), isOn: $s.dop).tint(Color.signal); Picker(L("dsd_rate"), selection: $s.dsdRate) { Text("88.2 kHz").tag(88200); Text("176.4 kHz").tag(176400); Text("352.8 kHz").tag(352800) } } header: { Text("DSD") } footer: { Text(L("dop_text")) }
            Section { Picker(L("pcm_dsd"), selection: $s.pcmDSD) { Text(L("off")).tag(0); Text("DSD64").tag(64); Text("DSD128").tag(128) }.disabled(settings.bitPerfect) } footer: { Text(L("pcm_dsd_text")) }
        }.navigationTitle(L("output")).toolbarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("done"), systemImage: "checkmark") { dismiss() } } }
    }
}
