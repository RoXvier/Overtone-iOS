// Module, chip-tune, MIDI and game-stream backends, plus format dispatch and metadata.
#include "ot_source.hpp"
#include <mutex>
#include <set>
#include <sstream>
#include <libopenmpt/libopenmpt.h>
#include "gme.h"
extern "C" {
#include "libvgmstream.h"
}
#include <sidplayfp/sidplayfp.h>
#include <sidplayfp/SidTune.h>
#include <sidplayfp/SidTuneInfo.h>
#include <sidplayfp/SidInfo.h>
#include <sidplayfp/residfp-builder.h>
extern "C" {
#include <libavutil/log.h>
}
#define TSF_IMPLEMENTATION
#include "tsf.h"
#define TML_IMPLEMENTATION
#include "tml.h"

// ---- byte access
ByteSource::ByteSource(const char *path, const OTIO *i) : io(i) {
    if (io) { length = io->size(io->ctx); return; }
    f = fopen(path, "rb"); if (!f) throw OTError{"cannot open file"};
    fseeko(f, 0, SEEK_END); length = ftello(f);
}
ByteSource::~ByteSource() { if (f) fclose(f); }
int ByteSource::read(int64_t off, void *dst, int n) {
    if (f) { if (fseeko(f, off, SEEK_SET)) return -1; return (int)fread(dst, 1, n, f); }
    int done = 0; while (done < n) { int r = io->read(io->ctx, off + done, (uint8_t *)dst + done, n - done); if (r <= 0) break; done += r; }
    return done;
}
std::vector<uint8_t> ByteSource::all(int64_t cap) {
    if (length < 0 || length > cap) throw OTError{"file too large for this format"};
    std::vector<uint8_t> v((size_t)length); v.resize(std::max(0, read(0, v.data(), (int)length))); return v;
}

namespace {
constexpr int RATE = 48000;
std::string g_soundfont; std::mutex g_lock; tsf *g_sf = nullptr; std::string g_sfLoaded; int g_sid8580 = 0;

void setSynth(OTInfo &i, const char *backend, const char *codec, double dur, int songs, int song) {
    i.sample_rate = RATE; i.channels = 2; i.bits = 0; i.lossless = false; i.duration = dur; i.total_frames = llround(dur * RATE);
    i.subsongs = std::max(1, songs); i.subsong = song;
    snprintf(i.backend, sizeof i.backend, "%s", backend); snprintf(i.codec, sizeof i.codec, "%s", codec); snprintf(i.container, sizeof i.container, "%s", codec);
}

// ---- tracker modules
struct Mod final : OTDecoder {
    openmpt_module *m = nullptr;
    Mod(const std::vector<uint8_t> &d, int song) {
        m = openmpt_module_create_from_memory2(d.data(), d.size(), openmpt_log_func_silent, nullptr, openmpt_error_func_ignore, nullptr, nullptr, nullptr, nullptr);
        if (!m) throw OTError{"not a module"};
        int n = openmpt_module_get_num_subsongs(m); song = std::clamp(song, 0, std::max(0, n - 1));
        openmpt_module_select_subsong(m, song); openmpt_module_set_repeat_count(m, 0);
        openmpt_module_set_render_param(m, OPENMPT_MODULE_RENDER_INTERPOLATIONFILTER_LENGTH, 8);
        auto meta = [&](const char *k) { const char *s = openmpt_module_get_metadata(m, k); std::string r = s ? s : ""; openmpt_free_string(s); return r; };
        setSynth(info, "libopenmpt", meta("type").c_str(), openmpt_module_get_duration_seconds(m), n, song);
        std::string t = meta("title"); if (n > 1) { const char *s = openmpt_module_get_subsong_name(m, song); if (s && *s) t = s; openmpt_free_string(s); }
        tag("title", t.c_str()); tag("artist", meta("artist").c_str()); tag("date", meta("date").c_str()); tag("encoder", meta("tracker").c_str());
        tag("format", meta("type_long").c_str()); tag("comment", meta("message").c_str());
        char b[32]; snprintf(b, 32, "%d", openmpt_module_get_num_channels(m)); tag("module_channels", b);
        info.bits = 0;
    }
    ~Mod() override { openmpt_module_destroy(m); }
    int read(float *d, int n) override { return (int)openmpt_module_read_interleaved_float_stereo(m, RATE, n, d); }
    bool seek(double t) override { openmpt_module_set_position_seconds(m, t); return true; }
};

// ---- console chip music
struct Gme final : OTDecoder {
    Music_Emu *e = nullptr; std::vector<short> buf; int64_t pos = 0;
    Gme(const std::vector<uint8_t> &d, int song) {
        if (auto err = gme_open_data(d.data(), (long)d.size(), &e, RATE)) throw OTError{err};
        int n = gme_track_count(e); song = std::clamp(song, 0, std::max(0, n - 1));
        gme_enable_accuracy(e, 1);
        gme_info_t *i = nullptr; double dur = 150;
        if (!gme_track_info(e, &i, song) && i) {
            dur = i->length > 0 ? i->length / 1000.0 : i->loop_length > 0 ? (std::max(0, i->intro_length) + 2 * i->loop_length) / 1000.0 : i->play_length > 0 ? i->play_length / 1000.0 : 150;
            setSynth(info, "Game_Music_Emu", i->system, dur, n, song);
            std::string t = i->song; if (t.empty() && n > 1 && *i->game) { char b[16]; snprintf(b, 16, " #%d", song + 1); t = std::string(i->game) + b; }
            tag("title", t.c_str()); tag("album", i->game); tag("artist", i->author); tag("copyright", i->copyright); tag("comment", i->comment); tag("system", i->system); tag("encoder", i->dumper);
            gme_free_info(i);
        } else setSynth(info, "Game_Music_Emu", "chip music", dur, n, song);
        if (auto err = gme_start_track(e, song)) throw OTError{err};
        fade();
    }
    void fade() { gme_set_fade_msecs(e, std::max(0, (int)(info.duration * 1000) - 6000), 6000); }
    ~Gme() override { gme_delete(e); }
    int read(float *d, int n) override {
        n = (int)std::min<int64_t>(n, info.total_frames - pos); if (n <= 0 || gme_track_ended(e)) return 0;
        buf.resize((size_t)n * 2); if (gme_play(e, n * 2, buf.data())) { errors++; return 0; }
        for (int i = 0; i < n * 2; i++) d[i] = buf[i] / 32768.f;
        pos += n; return n;
    }
    bool seek(double t) override { if (gme_seek(e, (int)(t * 1000))) return false; pos = llround(t * RATE); fade(); return true; }
};

// ---- Commodore 64
struct Sid final : OTDecoder {
    std::vector<uint8_t> data; std::unique_ptr<SidTune> tune; std::unique_ptr<ReSIDfpBuilder> chip; std::unique_ptr<sidplayfp> eng;
    std::vector<short> mix; size_t at = 0; int64_t pos = 0;
    Sid(std::vector<uint8_t> d, int song) : data(std::move(d)) {
        tune = std::make_unique<SidTune>(data.data(), (uint_least32_t)data.size());
        if (!tune->getStatus()) throw OTError{"not a SID tune"};
        int n = tune->getInfo()->songs(); song = std::clamp(song, 0, std::max(0, n - 1));
        start(song);
        auto i = tune->getInfo();
        setSynth(info, "libsidplayfp", "SID", 180, n, song);
        for (unsigned k = 0; k < i->numberOfInfoStrings() && k < 3; k++) {
            std::string s = i->infoString(k), u; for (unsigned char c : s) { if (c < 0x80) u += c; else { u += (char)(0xC0 | c >> 6); u += (char)(0x80 | (c & 0x3F)); } }
            if (k == 0) { tag("album", u.c_str()); char b[16]; snprintf(b, 16, " #%d", song + 1); tag("title", (n > 1 ? u + b : u).c_str()); } else tag(k == 1 ? "artist" : "copyright", u.c_str());
        }
        tag("system", "Commodore 64");
    }
    void start(int song) {
        eng = std::make_unique<sidplayfp>(); chip = std::make_unique<ReSIDfpBuilder>("overtone");
        tune->selectSong(song + 1);
        SidConfig c = eng->config(); c.frequency = RATE; c.samplingMethod = SidConfig::RESAMPLE_INTERPOLATE; c.sidEmulation = chip.get();
        if (g_sid8580) { c.defaultSidModel = SidConfig::MOS8580; c.forceSidModel = true; }
        if (!eng->config(c) || !eng->load(tune.get())) throw OTError{eng->error()};
        eng->initMixer(true); pos = 0; mix.clear(); at = 0;
    }
    ~Sid() override { if (eng) eng->load(nullptr); eng.reset(); chip.reset(); }
    int pull(float *d, int n) {
        int done = 0;
        while (done < n) {
            if (at >= mix.size()) {
                int s = eng->play(8000); if (s < 0) { errors++; break; } if (s == 0) continue;
                mix.resize((size_t)s * 2); unsigned g = eng->mix(mix.data(), s); mix.resize(g); at = 0; continue;
            }
            int k = (int)std::min<size_t>((mix.size() - at) / 2, n - done); if (!k) { at = mix.size(); continue; }
            if (d) for (int i = 0; i < k * 2; i++) d[done * 2 + i] = mix[at + i] / 32768.f;
            at += (size_t)k * 2; done += k;
        }
        return done;
    }
    int read(float *d, int n) override {
        n = (int)std::min<int64_t>(n, info.total_frames - pos); if (n <= 0) return 0;
        n = pull(d, n);
        int64_t fadeFrom = info.total_frames - RATE * 5;
        for (int i = 0; i < n; i++) if (pos + i > fadeFrom) { float g = (float)(info.total_frames - pos - i) / (RATE * 5); d[i * 2] *= g; d[i * 2 + 1] *= g; }
        pos += n; return n;
    }
    bool seek(double t) override {
        int64_t target = llround(t * RATE);
        if (target < pos) start(info.subsong);
        while (pos < target) { int k = pull(nullptr, (int)std::min<int64_t>(target - pos, 4800)); if (k <= 0) return false; pos += k; }
        return true;
    }
};

// ---- MIDI
struct Midi final : OTDecoder {
    tsf *s = nullptr; tml_message *first = nullptr, *cur = nullptr; double ms = 0; int64_t pos = 0;
    Midi(const std::vector<uint8_t> &d) {
        size_t off = 0; if (d.size() > 20 && !memcmp(d.data(), "RIFF", 4)) { auto it = [&] { const char m[] = {0x4D, 0x54, 0x68, 0x64}; return std::search(d.begin(), d.end(), m, m + 4); }(); if (it == d.end()) throw OTError{"not MIDI"}; off = it - d.begin(); }
        first = tml_load_memory(d.data() + off, (int)(d.size() - off)); if (!first) throw OTError{"not MIDI"};
        std::lock_guard<std::mutex> l(g_lock);
        if (g_soundfont.empty()) throw OTError{"no sound bank"};
        if (!g_sf || g_sfLoaded != g_soundfont) { if (g_sf) tsf_close(g_sf); g_sf = tsf_load_filename(g_soundfont.c_str()); g_sfLoaded = g_soundfont; }
        if (!g_sf) throw OTError{"sound bank unreadable"};
        s = tsf_copy(g_sf); tsf_set_output(s, TSF_STEREO_INTERLEAVED, RATE, -3.f); tsf_set_max_voices(s, 256);
        unsigned len = 0; tml_get_info(first, nullptr, nullptr, nullptr, nullptr, &len);
        setSynth(info, "TinySoundFont", "MIDI", len / 1000.0 + 2, 1, 0); reset();
        // track name / text events
        for (size_t i = off; i + 3 < d.size() && i < off + 65536; i++) if (d[i] == 0xFF && d[i + 1] == 0x03) { size_t n = d[i + 2]; if (n && n < 100 && i + 3 + n <= d.size()) { tag("title", std::string((const char *)&d[i + 3], n).c_str()); break; } }
    }
    ~Midi() override { if (s) tsf_close(s); tml_free(first); }
    void reset() { tsf_reset(s); for (int c = 0; c < 16; c++) tsf_channel_set_bank_preset(s, c, c == 9 ? 128 : 0, 0); cur = first; ms = 0; pos = 0; }
    void events(double until, bool notes) {
        for (; cur && cur->time <= until; cur = cur->next) switch (cur->type) {
            case TML_PROGRAM_CHANGE: tsf_channel_set_presetnumber(s, cur->channel, cur->program, cur->channel == 9); break;
            case TML_NOTE_ON: if (notes) tsf_channel_note_on(s, cur->channel, cur->key, cur->velocity / 127.f); break;
            case TML_NOTE_OFF: if (notes) tsf_channel_note_off(s, cur->channel, cur->key); break;
            case TML_PITCH_BEND: tsf_channel_set_pitchwheel(s, cur->channel, cur->pitch_bend); break;
            case TML_CONTROL_CHANGE: tsf_channel_midi_control(s, cur->channel, cur->control, cur->control_value); break;
            default: break;
        }
    }
    int read(float *d, int n) override {
        n = (int)std::min<int64_t>(n, info.total_frames - pos); if (n <= 0) return 0;
        for (int i = 0; i < n;) { int k = std::min(64, n - i); ms += k * 1000.0 / RATE; events(ms, true); tsf_render_float(s, d + i * 2, k, 0); i += k; }
        pos += n; return n;
    }
    bool seek(double t) override { reset(); ms = t * 1000; events(ms, false); pos = llround(t * RATE); return true; }
};

// ---- game streams
struct VFile { const OTIO *io; int64_t size; std::string name; };
int vread(void *u, uint8_t *d, int64_t off, int n) { auto f = (VFile *)u; if (off >= f->size) return 0; n = (int)std::min<int64_t>(n, f->size - off); int done = 0; while (done < n) { int r = f->io->read(f->io->ctx, off + done, d + done, n - done); if (r <= 0) break; done += r; } return done; }
libstreamfile_t *vopen(const OTIO *io, const std::string &name) {
    auto sf = (libstreamfile_t *)calloc(1, sizeof(libstreamfile_t)); sf->user_data = new VFile{io, io->size(io->ctx), name};
    sf->read = vread; sf->get_size = [](void *u) { return ((VFile *)u)->size; }; sf->get_name = [](void *u) { return ((VFile *)u)->name.c_str(); };
    sf->open = [](void *u, const char *n) -> libstreamfile_t * { auto f = (VFile *)u; return n && f->name == n ? vopen(f->io, f->name) : nullptr; };
    sf->close = [](libstreamfile_t *s) { if (s) { delete (VFile *)s->user_data; free(s); } };
    return sf;
}
struct Vgm final : OTDecoder {
    libvgmstream_t *v = nullptr; const float *buf = nullptr; int left = 0; int ch;
    Vgm(const char *path, const OTIO *io, const char *ext, int song) {
        libstreamfile_t *raw = io ? vopen(io, std::string("stream.") + (ext ? ext : "")) : libstreamfile_open_from_stdio(path);
        if (!raw) throw OTError{"cannot open file"};
        libstreamfile_t *sf = io ? libstreamfile_open_buffered(raw) : raw;
        libvgmstream_config_t c{}; c.loop_count = 2; c.fade_time = 8; c.force_sfmt = LIBVGMSTREAM_SFMT_FLOAT;
        v = libvgmstream_create(sf, song + 1, &c); libstreamfile_close(sf);
        if (!v) throw OTError{"unknown format"};
        auto f = v->format; ch = f->channels;
        info.sample_rate = f->sample_rate; info.channels = ch; info.total_frames = f->play_samples; info.duration = (double)f->play_samples / f->sample_rate;
        info.bit_rate = f->stream_bitrate; info.subsongs = std::max(1, f->subsong_count); info.subsong = song;
        snprintf(info.codec, sizeof info.codec, "%.63s", f->codec_name); snprintf(info.container, sizeof info.container, "%.63s", f->meta_name); snprintf(info.backend, sizeof info.backend, "vgmstream");
        info.lossless = strstr(f->codec_name, "PCM") && !strstr(f->codec_name, "ADPCM"); if (info.lossless) info.bits = 16;
        tag("title", f->stream_name); tag("format", f->meta_name);
        char b[48]; if (f->loop_flag) { snprintf(b, sizeof b, "%lld – %lld", (long long)f->loop_start, (long long)f->loop_end); tag("loop", b); }
    }
    ~Vgm() override { if (v) libvgmstream_free(v); }
    int read(float *d, int n) override {
        int done = 0;
        while (done < n) {
            if (!left) { if (v->decoder->done || libvgmstream_render(v) < 0) break; buf = (const float *)v->decoder->buf; left = v->decoder->buf_samples; if (!left) { if (v->decoder->done) break; continue; } }
            int k = std::min(left, n - done); memcpy(d + (size_t)done * ch, buf, sizeof(float) * k * ch); buf += (size_t)k * ch; left -= k; done += k;
        }
        return done;
    }
    bool seek(double t) override { libvgmstream_reset(v); libvgmstream_seek(v, llround(t * info.sample_rate)); left = 0; return true; }
};

const std::set<std::string> SIDX{"sid", "psid", "rsid", "mus", "str"}, MIDX{"mid", "midi", "kar", "rmi"},
    GMEX{"ay", "gbs", "gym", "hes", "kss", "nsf", "nsfe", "sap", "spc", "vgm", "vgz"};
const char *FFX = "mp3,mp2,mp1,mpa,m4a,m4b,m4p,m4r,mp4,aac,adts,flac,fla,alac,wav,wave,bwf,rf64,w64,aif,aiff,aifc,caf,ape,apl,mac,wv,tta,tak,ofr,shn,als,mlp,thd,truehd,"
    "ogg,oga,ogx,opus,spx,mka,mkv,webm,weba,mpc,mp+,mpp,wma,asf,wmv,ac3,eac3,ec3,dts,dtshd,dtsma,m2ts,mts,ts,vob,ra,rm,ram,rmvb,amr,awb,3ga,3gp,3g2,gsm,qoa,osq,rka,bonk,voc,au,snd,"
    "oma,omg,aa3,at3,at9,aea,dsf,dff,mov,m4v,mpg,mpeg,flv,avi,caff,sln,vqf,nist,sph,ircam,sf,paf,pvf,8svx,iff,16sv,xa,daud,dss,ds2,aptx,sbc,msbc,loas,latm,tun,acm,xwma,cda";
bool has(const char *list, const std::string &x) { std::string l = std::string(",") + list + ","; return !x.empty() && l.find("," + x + ",") != std::string::npos; }
bool vgmExt(const std::string &x) { static std::set<std::string> s = [] { std::set<std::string> r; int n = 0; auto e = libvgmstream_get_extensions(&n); for (int i = 0; i < n; i++) r.insert(e[i]); return r; }(); return s.count(x) > 0; }
}

OTDecoder *ot_open_any(const char *path, const OTIO *io, const char *extension, int song, bool raw, bool probe) {
    std::string x = extension ? extension : ""; std::transform(x.begin(), x.end(), x.begin(), ::tolower);
    std::string first;
    auto attempt = [&](std::function<OTDecoder *()> f) -> OTDecoder * { try { return f(); } catch (OTError &e) { if (first.empty()) first = e.message; } catch (std::exception &e) { if (first.empty()) first = e.what(); } return nullptr; };
    OTDecoder *d = nullptr;
    bool live = io && io->size(io->ctx) < 0;
    if (!live) {
        uint8_t h[4096]; int n = 0;
        { ByteSource b(path, io); n = b.read(0, h, sizeof h); if (n < 0) throw OTError{"cannot read file"}; if (n == 0) throw OTError{"file is empty"};
          if ((x == "iso" || x == "img" || x == "bin" || x == "dat") && ot_is_sacd(b)) return ot_open_sacd(path, io, song, raw); }
        if (SIDX.count(x) || (n > 4 && (!memcmp(h, "PSID", 4) || !memcmp(h, "RSID", 4)))) if ((d = attempt([&] { ByteSource b(path, io); return new Sid(b.all(), song); }))) return d;
        if (GMEX.count(x)) if ((d = attempt([&] { ByteSource b(path, io); return new Gme(b.all(), song); }))) return d;
        if (MIDX.count(x) || (n > 4 && !memcmp(h, "MThd", 4))) if ((d = attempt([&] { ByteSource b(path, io); return new Midi(b.all()); }))) return d;
        bool common = has(FFX, x);
        if (!common && openmpt_probe_file_header(OPENMPT_PROBE_FILE_HEADER_FLAGS_DEFAULT, h, n, std::max<int64_t>(n, ByteSource(path, io).length), openmpt_log_func_silent, nullptr, openmpt_error_func_ignore, nullptr, nullptr, nullptr) == OPENMPT_PROBE_FILE_HEADER_RESULT_SUCCESS)
            if ((d = attempt([&] { ByteSource b(path, io); return new Mod(b.all(), song); }))) return d;
        if (!common && vgmExt(x)) if ((d = attempt([&] { return new Vgm(path, io, x.c_str(), song); }))) return d;
    }
    if ((d = attempt([&] { return ot_open_ffmpeg(path, io, x.c_str(), song, raw, probe); }))) return d;
    if (!live) {
        if ((d = attempt([&] { return new Vgm(path, io, x.c_str(), song); }))) return d;
        if ((d = attempt([&] { ByteSource b(path, io); return new Mod(b.all(64 << 20), song); }))) return d;
    }
    throw OTError{first.empty() ? "unknown format" : first};
}

void ot_taglib_read(const char *path, std::vector<std::pair<std::string, std::string>> &out, std::vector<uint8_t> &cover);
static void fail(char *err, int n, const std::string &m) { if (err && n > 0) snprintf(err, n, "%s", m.c_str()); }
extern "C" {
void ot_global_init(void) { av_log_set_callback([](void *, int, const char *, va_list) {}); libvgmstream_set_log(LIBVGMSTREAM_LOG_LEVEL_NONE, nullptr); }
void ot_set_soundfont(const char *p) { std::lock_guard<std::mutex> l(g_lock); g_soundfont = p ? p : ""; }
void ot_set_sid_model(int f) { g_sid8580 = f; }
OTDecoder *ot_open(const char *path, const OTIO *io, const char *ext, int song, bool raw, char *err, int errlen) {
    try { return ot_open_any(path, io, ext, song, raw, false); } catch (OTError &e) { fail(err, errlen, e.message); } catch (std::exception &e) { fail(err, errlen, e.what()); } return nullptr;
}
void ot_get_info(OTDecoder *d, OTInfo *i) { *i = d->info; }
int ot_read(OTDecoder *d, float *p, int n) { return d->read(p, n); }
int ot_read_dsd(OTDecoder *d, uint8_t *p, int n) { return d->readDSD(p, n); }
bool ot_seek(OTDecoder *d, double t) { return d->seek(t); }
int ot_error_count(OTDecoder *d) { return d->errors; }
void ot_close(OTDecoder *d) { delete d; }
const char *ot_extensions(void) {
    static std::string all = [] {
        std::string s = FFX; for (auto g : {&SIDX, &MIDX, &GMEX}) for (auto &e : *g) s += "," + e;
        s += ",iso"; const char *m = openmpt_get_supported_extensions(); std::string mm = m; openmpt_free_string(m); std::replace(mm.begin(), mm.end(), ';', ','); s += "," + mm;
        int n = 0; auto v = libvgmstream_get_extensions(&n); for (int i = 0; i < n; i++) s += std::string(",") + v[i]; return s; }();
    return all.c_str();
}
bool ot_probe(const char *path, const OTIO *io, const char *ext, int song, OTInfo *info, void *ctx, OTTagFn tag, OTPictureFn pic, OTChapterFn chap, char *err, int errlen) {
    try {
        std::unique_ptr<OTDecoder> d(ot_open_any(path, io, ext, song, false, true)); *info = d->info;
        if (path && ext && !strcasecmp(ext, "dff") && d->tags.empty()) { std::vector<std::pair<std::string, std::string>> t; ot_taglib_read(path, t, d->cover); for (auto &x : t) d->tag(x.first.c_str(), x.second.c_str()); }
        if (tag) for (auto &t : d->tags) tag(ctx, t.key.c_str(), (const uint8_t *)t.value.data(), (int)t.value.size());
        if (pic && !d->cover.empty()) pic(ctx, 3, d->cover.data(), (int)d->cover.size());
        if (chap) for (auto &c : d->chapters) chap(ctx, c.start, c.end, c.title.c_str());
        return true;
    } catch (OTError &e) { fail(err, errlen, e.message); } catch (std::exception &e) { fail(err, errlen, e.what()); }
    return false;
}
}
