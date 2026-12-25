# Overtone 泛音

An audio player for iPhone, iPad and iPhone Duo. iOS 26 or later, built with the iOS 27.1 SDK.

- **Formats**: FFmpeg, libopenmpt, Game_Music_Emu, libsidplayfp, vgmstream and TinySoundFont behind one interface; DSD (DSF, DFF, SACD images, DST) to PCM or DoP.
- **Output**: follows the file's sample rate, bit-perfect mode, gapless, crossfade, ReplayGain and measured loudness.
- **Sound**: parametric equalizer with AutoEq import, convolution, crossfeed, balance, stereo width, limiter, one setup per output device.
- **Library**: tags in any code page, cue sheets, chapters, playlists, folders, synced lyrics, pinyin search, tag editor, format conversion, loudness and spectrum analysis.
- **Sources**: files, linked folders, Google Drive, Dropbox, OneDrive, MEGA, Baidu Netdisk, WebDAV (Nutstore, pCloud, Koofr, InfiniCLOUD, OpenList / AList …), Subsonic, radio.

## Layout

| Folder | What it holds |
| --- | --- |
| `Native` | versions, build scripts and tests of the decoding libraries |
| `Overtone/Engine` | the C and C++ engine and its interface `ot.h` |
| `Overtone/Core` | library, tags, playback, sources, cloud drives |
| `Overtone/UI`, `Overtone/App` | screens, start-up, the built-in self-test |
| `Tools` | interface text in four languages, test library, stand-in cloud drives |

## Building

`Native/build-all.sh iphoneos` once, then open `Overtone.xcodeproj` in Xcode 27.1. The cloud build does the same, runs the self-test in a simulator and packs an unsigned IPA.

To change interface text, edit `Tools/strings.tsv` and run `Tools/strings.py`.
