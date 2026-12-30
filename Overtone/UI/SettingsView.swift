import SwiftUI

struct SettingsView: View {
    @Environment(Settings.self) private var settings; @Environment(Library.self) private var library; @Environment(Player.self) private var player
    @State private var sound = false; @State private var clearing = false
    var body: some View {
        @Bindable var s = settings
        Form {
            Section(L("appearance")) { Picker(L("theme"), selection: $s.theme) { Text(L("theme_system")).tag(0); Text(L("theme_light")).tag(1); Text(L("theme_dark")).tag(2) }; Button { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } } label: { LabeledContent(L("language"), value: Locale.current.localizedString(forIdentifier: Bundle.main.preferredLocalizations.first ?? "") ?? "") }.tint(.primary); Toggle(L("haptics"), isOn: $s.haptics).tint(Color.signal) }
            Section { TextField("%artist%[ · %album%][ · %spec%]", text: $s.subtitleFormat).textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced()); if !settings.subtitleFormat.isEmpty, let t = player.current ?? library.tracks.values.first { LabeledContent(L("preview"), value: TitleFormat(source: settings.subtitleFormat).render(t)) } } header: { Text(L("line_format")) } footer: { Text(L("line_format_text")) }
            Section(L("playback")) { Toggle(L("resume_long"), isOn: $s.resumeLong).tint(Color.signal); Toggle(L("keep_awake"), isOn: $s.keepAwake).tint(Color.signal); Toggle(isOn: $s.activity) { VStack(alignment: .leading, spacing: 2) { Text(L("activity")); Text(L("activity_text")).font(.footnote).foregroundStyle(Color.quiet) } }.tint(Color.signal); if Glance.box == nil { Text(L("no_group_text")).font(.footnote).foregroundStyle(Color.quiet) }; LabeledContent(L("loudness_target")) { Stepper(String(format: "%.0f LUFS", settings.loudnessTarget), value: $s.loudnessTarget, in: -24 ... -9, step: 1).monospacedDigit() } }
            Section { Button { sound = true } label: { LabeledContent(L("sound_bank"), value: Player.soundFont().map { ($0 as NSString).lastPathComponent } ?? L("none")) }.tint(.primary); Toggle(L("sid_8580"), isOn: $s.sid8580).tint(Color.signal) } header: { Text(L("retro")) } footer: { Text(L("retro_text")) }
            Section(L("storage")) { LabeledContent(L("songs"), value: "\(library.tracks.count)"); Button(L("clear_cache"), role: .destructive) { clearing = true } }
            Section(L("about")) { LabeledContent("Overtone 泛音", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""); LabeledContent(L("formats"), value: L("n_formats", Library.audioExtensions.count)); NavigationLink(L("licences")) { Licences() } }
        }.scrollContentBackground(.hidden).background { Ambience() }.navigationTitle(L("settings")).toolbarTitleDisplayMode(.inline)
            .fileImporter(isPresented: $sound, allowedContentTypes: [.item]) { if case .success(let u) = $0 { if ["sf2", "sf3"].contains(u.pathExtension.lowercased()) { Importer.take([u]) } else { player.message = L("err_type") } } }
            .confirmationDialog(L("clear_cache"), isPresented: $clearing, titleVisibility: .visible) { Button(L("clear_cache"), role: .destructive) { Task { await ArtworkStore.shared.clear() } } } message: { Text(L("clear_cache_text")) }
    }
    private struct Licences: View {
        private let list = [("FFmpeg", "LGPL 2.1+"), ("libopenmpt", "BSD 3-Clause"), ("Game_Music_Emu", "LGPL 2.1+"), ("libsidplayfp / libresidfp", "GPL 2+"), ("vgmstream", "ISC"), ("TagLib", "LGPL 2.1 / MPL 1.1"), ("TinySoundFont", "MIT"), ("GeneralUser GS", "GeneralUser GS License 2.0"), ("libarchive", "BSD 2-Clause"), ("libsmb2", "LGPL 2.1"), ("libssh2", "BSD 3-Clause"), ("OpenSSL", "Apache 2.0"), ("wordfreq", "Apache 2.0 / CC BY-SA 4.0")]
        var body: some View { List { ForEach(list, id: \.0) { LabeledContent($0.0, value: $0.1) }; Text(L("licences_text")).font(.footnote).foregroundStyle(.secondary) }.navigationTitle(L("licences")).toolbarTitleDisplayMode(.inline) }
    }
}
