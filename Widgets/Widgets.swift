import WidgetKit
import SwiftUI
import AppIntents

@main struct OvertoneWidgets: WidgetBundle { var body: some Widget { NowWidget(); if #available(iOS 18, *) { PlayControl() }; NowLive() } }

struct Moment: TimelineEntry { var date = Date(); var now: Glance? = nil; var cover: UIImage? = nil }
struct Teller: TimelineProvider {
    private func now(_ size: CGSize? = nil) -> Moment { let g = Glance.read(); return Moment(now: g?.id.isEmpty == false ? g : nil, cover: Glance.cover.flatMap { UIImage(contentsOfFile: $0.path) }) }
    func placeholder(in c: Context) -> Moment { Moment() }
    func getSnapshot(in c: Context, completion: @escaping (Moment) -> Void) { completion(now()) }
    func getTimeline(in c: Context, completion: @escaping (Timeline<Moment>) -> Void) {
        let m = now(); var all = [m]; if let g = m.now, g.playing, !g.live, g.end > Date() { var n = m; n.date = g.end.addingTimeInterval(45); n.now?.playing = false; all.append(n) }   // if the app is ended without notice, the widget does not claim to play forever
        completion(Timeline(entries: all, policy: .never))
    }
}

extension Glance {
    var ground: Color { Color(.sRGB, red: r, green: g, blue: b) }
    var onBlack: Glance { var x = self; x.light = false; return x }
    var ink: Color { light ? Color(.sRGB, red: 0.05, green: 0.06, blue: 0.07) : .white }
}
private let brand = Glance()

struct NowWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Glance.widget, provider: Teller()) { NowWidgetView(m: $0) }
            .configurationDisplayName(L("w_now")).description(L("w_now_text")).supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline]).contentMarginsDisabled()
    }
}

struct NowWidgetView: View {
    let m: Moment; @Environment(\.widgetFamily) private var family; @Environment(\.widgetRenderingMode) private var mode
    private var g: Glance { m.now ?? brand }
    var body: some View {
        Group {
            switch family {
            case .accessoryInline: Label(m.now.map { $0.title } ?? "Overtone", systemImage: g.playing ? "waveform" : "music.note")
            case .accessoryCircular: Button(intent: PlayPauseIntent()) { ZStack { AccessoryWidgetBackground(); Image(systemName: g.playing ? "pause.fill" : "play.fill").font(.title2) } }.buttonStyle(.plain)
            case .accessoryRectangular: HStack { VStack(alignment: .leading, spacing: 1) { Text(m.now?.title ?? "Overtone").font(.headline).lineLimit(1); Text(m.now?.artist ?? L("w_idle")).font(.subheadline).lineLimit(1); Text(m.now?.spec ?? "").font(.caption2).lineLimit(1).opacity(0.8) }.frame(maxWidth: .infinity, alignment: .leading); Button(intent: PlayPauseIntent()) { Image(systemName: g.playing ? "pause.fill" : "play.fill").font(.title2).frame(width: 34, height: 34) }.buttonStyle(.plain) }
            case .systemMedium: medium
            case .systemLarge: large
            default: small
            }
        }
        .containerBackground(for: .widget) { if family == .systemSmall || family == .systemLarge { back } else if family == .systemMedium { g.ground } else { Color.clear } }
        .widgetURL(URL(string: "overtone://player"))
    }
    @ViewBuilder private var picture: some View { if let c = m.cover, m.now != nil { Image(uiImage: c).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill() } else { ZStack { g.ground; Image(systemName: "waveform").font(.system(size: 34, weight: .medium)).foregroundStyle(g.ink.opacity(0.85)) } } }
    private var back: some View { GeometryReader { s in ZStack(alignment: .top) { g.ground; picture.frame(width: s.size.width, height: s.size.width).clipped().mask { LinearGradient(stops: [.init(color: .black, location: 0.42), .init(color: .clear, location: family == .systemLarge ? 0.86 : 0.8)], startPoint: .top, endPoint: .bottom) } } } }
    private func names(_ big: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(m.now?.title ?? "Overtone").font(big ? .title3.weight(.semibold) : .subheadline.weight(.semibold)).lineLimit(big ? 2 : 1); Text(m.now?.artist ?? L("w_idle")).font(big ? .subheadline : .caption).opacity(0.85).lineLimit(1) }.foregroundStyle(g.ink)
    }
    private func round(_ i: some AppIntent, _ icon: String, _ d: CGFloat, _ label: String) -> some View { Button(intent: i) { Image(systemName: icon).font(.system(size: d * 0.4, weight: .semibold)).foregroundStyle(g.ink).frame(width: d, height: d).background(g.ink.opacity(0.16), in: Circle()).contentTransition(.symbolEffect(.replace)) }.buttonStyle(.plain).accessibilityLabel(label) }
    private var play: some View { round(PlayPauseIntent(), g.playing ? "pause.fill" : "play.fill", 40, L("play_pause")) }
    private func buttons(_ d: CGFloat) -> some View { HStack(spacing: 14) { round(PreviousIntent(), "backward.fill", d * 0.82, L("previous")); round(PlayPauseIntent(), g.playing ? "pause.fill" : "play.fill", d, L("play_pause")); round(NextIntent(), "forward.fill", d * 0.82, L("next")) } }
    private var small: some View { VStack(alignment: .leading) { Spacer(); HStack(alignment: .bottom, spacing: 6) { names(false).frame(maxWidth: .infinity, alignment: .leading); play } }.padding(14) }
    private var medium: some View {
        HStack(spacing: 0) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay { picture }.clipped()
            VStack(alignment: .leading, spacing: 6) { Text(m.now?.spec ?? "").font(.caption2.weight(.semibold)).foregroundStyle(g.ink.opacity(0.8)).lineLimit(1); names(true); Spacer(minLength: 2); progress; buttons(40).frame(maxWidth: .infinity) }.padding(14)
        }
    }
    private var large: some View { VStack(alignment: .leading, spacing: 10) { Spacer(); HStack(alignment: .bottom) { names(true).frame(maxWidth: .infinity, alignment: .leading); Text(m.now?.spec ?? "").font(.caption.weight(.semibold)).foregroundStyle(g.ink.opacity(0.85)).lineLimit(1) }; progress; buttons(52).frame(maxWidth: .infinity) }.padding(18) }
    @ViewBuilder private var progress: some View { if let n = m.now, !n.live, n.length > 0 { Bar(g: n) } }
}

/// Moves by itself while playing, without the app having to redraw it.
struct Bar: View {
    let g: Glance
    var body: some View {
        Group { if g.playing, g.end > g.begin { ProgressView(timerInterval: g.begin...g.end, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() }) } else { ProgressView(value: min(g.at, g.length), total: max(g.length, 0.1)) } }.progressViewStyle(.linear).tint(g.ink).labelsHidden()
    }
}

@available(iOS 18, *) struct PlayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Glance.control) { ControlWidgetButton(action: PlayPauseIntent()) { Label(L("w_play"), systemImage: Glance.read()?.playing == true ? "pause.fill" : "play.fill") } }.displayName("w_play").description("w_control_text")
    }
}

struct NowLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NowActivity.self) { c in LockView(s: c.state).activityBackgroundTint(c.state.now.ground).activitySystemActionForegroundColor(c.state.now.ink).widgetURL(URL(string: "overtone://player")) } dynamicIsland: { c in
            let s = c.state, g = s.now
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Thumb(d: s.thumb, side: 52, radius: 12) }
                DynamicIslandExpandedRegion(.trailing) { Text(g.spec).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).multilineTextAlignment(.trailing).frame(maxWidth: 76, maxHeight: 52) }
                DynamicIslandExpandedRegion(.center) { VStack(spacing: 1) { Text(g.title).font(.headline).lineLimit(1); Text(g.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) } }
                DynamicIslandExpandedRegion(.bottom) { VStack(spacing: 8) { if !s.line.isEmpty { Text(s.line).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.center).id(s.line).transition(.push(from: .bottom)).padding(.top, 6) }; if !g.live { Bar(g: g.onBlack) }; Controls(playing: g.playing, ink: .white, size: 44) } }
            } compactLeading: { Thumb(d: s.thumb, side: 24, radius: 6) } compactTrailing: { Image(systemName: g.playing ? "waveform" : "pause.fill").symbolEffect(.variableColor.iterative, isActive: g.playing).foregroundStyle(Color(red: 1, green: 0.357, blue: 0.22)) } minimal: { Thumb(d: s.thumb, side: 24, radius: 12) }
                .widgetURL(URL(string: "overtone://player")).keylineTint(Color(red: 1, green: 0.357, blue: 0.22))
        }
    }
}
private struct Thumb: View { let d: Data?, side: CGFloat, radius: CGFloat; var body: some View { Group { if let i = d.flatMap({ UIImage(data: $0) }) ?? Glance.small.flatMap({ UIImage(contentsOfFile: $0.path) }) { Image(uiImage: i).resizable().scaledToFill() } else { ZStack { Color.gray.opacity(0.4); Image(systemName: "music.note") } } }.frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous)) } }
private struct Controls: View {
    let playing: Bool, ink: Color, size: CGFloat
    var body: some View { HStack(spacing: 18) { one(PreviousIntent(), "backward.fill", L("previous")); one(PlayPauseIntent(), playing ? "pause.fill" : "play.fill", L("play_pause")); one(NextIntent(), "forward.fill", L("next")) } }
    private func one(_ i: some AppIntent, _ icon: String, _ label: String) -> some View { Button(intent: i) { Image(systemName: icon).font(.system(size: size * 0.42, weight: .semibold)).frame(width: size, height: size * 0.82).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(ink).accessibilityLabel(label) }
}
struct LockView: View {
    let s: NowActivity.ContentState
    var body: some View {
        let g = s.now
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Thumb(d: s.thumb, side: 50, radius: 12)
                VStack(alignment: .leading, spacing: 1) { Text(g.title).font(.headline).lineLimit(1); Text(g.artist).font(.subheadline).opacity(0.85).lineLimit(1) }.frame(maxWidth: .infinity, alignment: .leading)
                Controls(playing: g.playing, ink: g.ink, size: 34).fixedSize()
            }
            if !s.line.isEmpty { VStack(spacing: 2) { Text(s.line).font(.body.weight(.semibold)).lineLimit(2); if !s.next.isEmpty { Text(s.next).font(.footnote).opacity(0.7).lineLimit(1) } }.multilineTextAlignment(.center).frame(maxWidth: .infinity).id(s.line).transition(.push(from: .bottom)) }
            HStack(spacing: 12) { if !g.live, g.length > 0 { Bar(g: g) }; Text(g.spec).font(.caption2.weight(.semibold)).opacity(0.85).lineLimit(1).fixedSize() }
        }.foregroundStyle(g.ink).padding(16)
    }
}
