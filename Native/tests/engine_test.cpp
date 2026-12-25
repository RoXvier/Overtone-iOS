// Engine checks, run on Linux against generated files. usage: engine_test <dir> [extra files…]
#include "../../Overtone/Engine/ot.h"
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <thread>
#include <chrono>
#include <map>
#include <filesystem>
static int fails = 0, passes = 0;
#define CHECK(c, ...) do { if (c) passes++; else { fails++; printf("FAIL %s:%d  ", __FILE__ + 0 ? "" : "", __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)
static std::string dir;
static std::string ext(const std::string &p) { auto k = p.rfind('.'); return p.substr(k + 1); }
static OTDecoder *op(const std::string &p, int song = 0, bool raw = false) { char e[256] = ""; auto d = ot_open(p.c_str(), nullptr, ext(p).c_str(), song, raw, e, 256); if (!d) printf("   open %s: %s\n", p.c_str(), e); return d; }
static double freqOf(const std::vector<float> &x, int ch, int c, int rate) { int z = 0; size_t n = x.size() / ch, a = 0, b = 0; for (size_t i = 1; i < n; i++) if (x[(i - 1) * ch + c] < 0 && x[i * ch + c] >= 0) { if (!z) a = i; b = i; z++; } return z > 1 ? (double)(z - 1) * rate / (b - a) : 0; }
static double level(const std::vector<float> &x, int ch, int c, int rate, double f) { double re = 0, im = 0; size_t n = x.size() / ch, a = n / 4, m = std::min<size_t>(n / 2, rate); for (size_t i = 0; i < m; i++) { double w = 2 * M_PI * f * i / rate, h = 1 - cos(2 * M_PI * i / m); re += x[(a + i) * ch + c] * cos(w) * h; im += x[(a + i) * ch + c] * sin(w) * h; } return 2 * sqrt(re * re + im * im) / m; }
static double rms(const std::vector<float> &x) { double s = 0; for (float v : x) s += v * v; return sqrt(s / std::max<size_t>(1, x.size())); }

struct MemIO { std::vector<uint8_t> d; };
static int64_t msize(void *c) { return ((MemIO *)c)->d.size(); }
static int mread(void *c, int64_t o, uint8_t *b, int n) { auto &d = ((MemIO *)c)->d; if (o >= (int64_t)d.size()) return 0; n = (int)std::min<int64_t>(n, d.size() - o); memcpy(b, &d[o], n); return n; }

static void format(const std::string &f, double dur, double fl, double fr, double tol = 0.12) {
    auto p = dir + "/" + f; if (!std::filesystem::exists(p) || !std::filesystem::file_size(p)) { printf("skip %s\n", f.c_str()); return; }
    auto d = op(p); CHECK(d, "%s does not open", f.c_str()); if (!d) return;
    OTInfo i; ot_get_info(d, &i); std::vector<float> all, b(4096 * i.channels); int n; while ((n = ot_read(d, b.data(), 4096)) > 0) all.insert(all.end(), b.begin(), b.begin() + n * i.channels);
    double got = (double)all.size() / i.channels / i.sample_rate;
    CHECK(fabs(got - dur) < tol, "%s length %.3f want %.3f (info %.3f)", f.c_str(), got, dur, i.duration);
    CHECK(i.live || fabs(i.duration - got) < 0.15, "%s reported %.3f decoded %.3f", f.c_str(), i.duration, got);
    double f0 = level(all, i.channels, 0, i.sample_rate, fl); CHECK(fabs(f0 - 0.4) < 0.06, "%s left tone level %.3f", f.c_str(), f0);
    if (i.channels > 1) { double f1 = level(all, i.channels, 1, i.sample_rate, fr); CHECK(fabs(f1 - 0.4) < 0.06, "%s right tone level %.3f", f.c_str(), f1); }
    CHECK(rms(all) > 0.15 && rms(all) < 0.4, "%s level %.3f", f.c_str(), rms(all)); CHECK(ot_error_count(d) == 0, "%s %d decode errors", f.c_str(), ot_error_count(d));
    // seek lands where it should: compare against the linear decode
    for (double t : {dur * 0.61, dur * 0.2, 0.0, dur * 0.9}) { if (f == "t.aptx") continue; // its predictor keeps state, so waveforms cannot be compared
        CHECK(ot_seek(d, t), "%s seek %.2f", f.c_str(), t); std::vector<float> s(2048 * i.channels); int g = 0; while (g < 2048) { int k = ot_read(d, &s[(size_t)g * i.channels], 2048 - g); if (k <= 0) break; g += k; }
        CHECK(g == 2048, "%s short read after seek %.2f (%d)", f.c_str(), t, g);
        int64_t at = llround(t * i.sample_rate); double best = 1e9, here = 0, ref = 1e-9; int off = 0; for (int o = -2400; o <= 2400; o++) { int64_t q = at + o; if (q < 0 || (size_t)(q + 1500) * i.channels >= all.size()) continue; double e = 0; for (int k = 512; k < 1400; k += 7) for (int c = 0; c < std::min(2, i.channels); c++) { double v = s[(size_t)k * i.channels + c] - all[(size_t)(q + k) * i.channels + c]; e += v * v; } if (o == 0) { here = e; for (int k = 512; k < 1400; k += 7) for (int c = 0; c < std::min(2, i.channels); c++) ref += pow(all[(size_t)(q + k) * i.channels + c], 2); } if (e < best - 1e-9 || (fabs(e - best) <= 1e-9 && abs(o) < abs(off))) { best = e; off = o; } }
        CHECK(std::abs(off) <= i.sample_rate / 50 || here < ref * 0.02, "%s seek %.2f lands %d frames away", f.c_str(), t, off);
    }
    ot_close(d);
    printf("ok   %-12s %-10s %-14s %6d Hz %d ch %2d bit %s\n", f.c_str(), i.backend, i.codec, i.sample_rate, i.channels, i.bits, i.lossless ? "lossless" : "");
}

static std::vector<float> ramp(int ch) { std::vector<float> r; for (int64_t i = 0; i < 44100 * 12; i++) { double v = ((i * 7919) % 60000 - 30000) / 32768.0 * 32767; float s = (float)(std::nearbyint(v) / 32768.0); r.push_back(s); if (ch > 1) r.push_back((float)(std::nearbyint(-v) / 32768.0)); } return r; }
static void exact(const std::string &f) {
    auto d = op(dir + "/" + f); if (!d) { CHECK(false, "%s", f.c_str()); return; } auto r = ramp(2); std::vector<float> a, b(8192); int n; while ((n = ot_read(d, b.data(), 4096)) > 0) a.insert(a.end(), b.begin(), b.begin() + n * 2);
    CHECK(a.size() == r.size(), "%s %zu samples want %zu", f.c_str(), a.size(), r.size()); size_t bad = 0; for (size_t i = 0; i < std::min(a.size(), r.size()); i++) bad += a[i] != r[i]; CHECK(bad == 0, "%s %zu samples differ", f.c_str(), bad);
    for (double t : {3.123, 0.5, 11.5}) { ot_seek(d, t); ot_read(d, b.data(), 1000); size_t at = (size_t)llround(t * 44100) * 2; bad = 0; for (int i = 0; i < 2000; i++) bad += b[i] != r[at + i]; CHECK(!bad, "%s seek %.3f not sample exact (%zu)", f.c_str(), t, bad); }
    ot_close(d); printf("ok   %s bit exact, sample exact seeks\n", f.c_str());
}

// drives the player like an audio device would, without waiting in real time
static std::vector<float> play(OTPlayer *p, double secs, bool untilEnd = true, int block = 512) {
    std::vector<float> o; int ch = ot_player_channels(p); std::vector<float> b((size_t)block * 8); int64_t want = (int64_t)(secs * 400000); OTStatus s; int idle = 0;
    while ((int64_t)o.size() / ch < want) {
        ot_player_status(p, &s); if (untilEnd && s.state == OT_ENDED) break;
        if (s.buffered < 0.05 && s.state != OT_ENDED) { std::this_thread::sleep_for(std::chrono::milliseconds(1)); if (++idle > 3000) { printf("   stalled\n"); break; } if (idle < 60 || s.buffered <= 0) continue; }
        idle = 0; int k = block; ot_player_render(p, b.data(), k); o.insert(o.end(), b.begin(), b.begin() + (size_t)k * ch);
    }
    return o;
}
static OTVoice *voice(const std::string &f, int serial, double a = 0, double e = 0, bool raw = false, OTInfo *out = nullptr) { std::string p = dir + "/" + f; static std::vector<std::string> keep; keep.push_back(p); keep.push_back(ext(p)); OTItem i{}; i.path = strdup(p.c_str()); i.ext = strdup(ext(p).c_str()); i.start = a; i.end = e; i.serial = serial; i.raw_dsd = raw; char er[200] = ""; OTInfo inf; auto v = ot_voice_open(&i, &inf, er, 200); if (!v) printf("   voice %s: %s\n", f.c_str(), er); if (out) *out = inf; return v; }

static void player() {
    auto p = ot_player_new(); OTDSPParams off{}; off.width = 1; ot_player_set_dsp(p, &off); auto r = ramp(2);
    { // transparent path
        auto v = voice("ramp.flac", 1); ot_voice_set_output(v, 44100, 2, false); ot_player_start(p, v, 0); auto o = play(p, 20); size_t bad = 0, from = 2000 * 2; for (size_t i = from; i < r.size() && i < o.size(); i++) bad += o[i] != r[i]; CHECK(!bad && o.size() >= r.size(), "player changes samples (%zu of %zu, out %zu)", bad, r.size(), o.size()); }
    { // gapless across a CUE style split of one file, and across files
        auto a = voice("ramp.flac", 10, 0, 5.0), b = voice("ramp.flac", 11, 5.0, 0); ot_voice_set_output(a, 44100, 2, false); ot_voice_set_output(b, 44100, 2, false); ot_player_start(p, a, 0); ot_player_set_next(p, b); auto o = play(p, 20); size_t bad = 0; for (size_t i = 4000; i < r.size() && i < o.size(); i++) bad += o[i] != r[i]; CHECK(!bad && o.size() >= r.size() && o.size() < r.size() + 4096, "split track is not seamless (%zu wrong, %zu of %zu)", bad, o.size(), r.size()); }
    { // position and serial reporting over a boundary
        auto a = voice("ramp.flac", 20, 0, 2.0), b = voice("ramp.flac", 21, 2.0, 4.0); ot_voice_set_output(a, 44100, 2, false); ot_voice_set_output(b, 44100, 2, false); ot_player_start(p, a, 0); ot_player_set_next(p, b); std::this_thread::sleep_for(std::chrono::milliseconds(100)); std::vector<float> x(2 * 44100); ot_player_render(p, x.data(), 44100); OTStatus s; ot_player_status(p, &s); CHECK(s.serial == 20 && fabs(s.position - 1.0) < 0.01, "position %.3f serial %d", s.position, s.serial); std::this_thread::sleep_for(std::chrono::milliseconds(100)); ot_player_render(p, x.data(), 44100); std::this_thread::sleep_for(std::chrono::milliseconds(60)); ot_player_render(p, x.data(), 22050); ot_player_status(p, &s); CHECK(s.serial == 21 && fabs(s.position - 0.5) < 0.01, "after boundary %.3f serial %d", s.position, s.serial);
        ot_player_seek(p, 1.0); std::this_thread::sleep_for(std::chrono::milliseconds(120)); ot_player_status(p, &s); CHECK(fabs(s.position - 1.0) < 0.02, "seek reports %.3f", s.position); auto o = play(p, 20); CHECK(fabs(o.size() / 2 / 44100.0 - 1.0) < 0.03, "plays %.3f s after seek", o.size() / 2 / 44100.0); }
    { // different format must stop and ask
        auto a = voice("ramp.flac", 30, 0, 1.0), b = voice("hi.wav", 31); ot_voice_set_output(a, 44100, 2, false); ot_voice_set_output(b, 96000, 2, false); ot_player_start(p, a, 0); ot_player_set_next(p, b); play(p, 5); OTStatus s; ot_player_status(p, &s); CHECK(s.state == OT_ENDED && s.next_blocked, "format change: state %d blocked %d", s.state, s.next_blocked); }
    { // resampled output keeps pitch and length
        auto a = voice("hi.wav", 40); ot_voice_set_output(a, 48000, 2, false); ot_player_start(p, a, 0); auto o = play(p, 20); double f = freqOf(o, 2, 0, 48000); CHECK(fabs(f - 440) < 1 && fabs(o.size() / 2 / 48000.0 - 6) < 0.05, "resample %.1f Hz %.3f s", f, o.size() / 2 / 48000.0); }
    { // speed keeps pitch
        ot_player_set_speed(p, 1.5); auto a = voice("a.wav", 50); ot_voice_set_output(a, 44100, 2, false); ot_player_start(p, a, 0); auto o = play(p, 20); double f = freqOf(o, 2, 0, 44100); CHECK(fabs(f - 440) < 3 && fabs(o.size() / 2 / 44100.0 - 8) < 0.2, "speed 1.5: %.1f Hz %.3f s", f, o.size() / 2 / 44100.0); ot_player_set_speed(p, 1); }
    { // crossfade shortens the pair and never clips above the mix
        ot_player_set_crossfade(p, 2); auto a = voice("a.wav", 60), b = voice("a.wav", 61); ot_voice_set_output(a, 44100, 2, false); ot_voice_set_output(b, 44100, 2, false); ot_player_start(p, a, 0); ot_player_set_next(p, b); auto o = play(p, 40); CHECK(fabs(o.size() / 2 / 44100.0 - 22) < 0.1, "crossfade total %.3f", o.size() / 2 / 44100.0); ot_player_set_crossfade(p, 0); }
    { // A-B loop
        auto a = voice("a.wav", 70); ot_voice_set_output(a, 44100, 2, false); ot_player_start(p, a, 0); ot_player_set_loop(p, 1, 2); std::vector<float> b(4096); double mn = 99, mx = 0; for (int i = 0; i < 300; i++) { OTStatus s; ot_player_status(p, &s); if (s.buffered < 0.06) { std::this_thread::sleep_for(std::chrono::milliseconds(3)); continue; } ot_player_render(p, b.data(), 2048); ot_player_status(p, &s); if (i > 5) { mn = std::min(mn, s.position); mx = std::max(mx, s.position); } } CHECK(mn >= 0.98 && mx <= 2.06, "loop ran %.2f – %.2f", mn, mx); ot_player_set_loop(p, 0, 0); }
    { // equaliser does what the curve says
        OTDSPParams d{}; d.enabled = true; d.width = 1; d.band_count = 1; d.bands[0] = {OT_PEAK, true, 440, -12, 4}; ot_player_set_dsp(p, &d); auto a = voice("a.wav", 80); ot_voice_set_output(a, 44100, 2, false); ot_player_start(p, a, 0); auto o = play(p, 5, false); std::vector<float> l, rr; for (size_t i = 44100; i < o.size() / 2 && i < 88200; i++) { l.push_back(o[i * 2]); rr.push_back(o[i * 2 + 1]); } double dl = 20 * log10(rms(l) / (0.4 / sqrt(2))), dr = 20 * log10(rms(rr) / (0.4 / sqrt(2))); CHECK(fabs(dl + 12) < 0.3, "EQ gave %.2f dB at 440", dl); CHECK(fabs(dr - ot_eq_response_db(d.bands, 1, 660, 44100)) < 0.3, "EQ off-band %.2f", dr); ot_player_set_dsp(p, &off); }
    { // limiter keeps full scale
        OTDSPParams d{}; d.enabled = true; d.width = 1; d.preamp_db = 12; d.limiter = true; ot_player_set_dsp(p, &d); auto a = voice("a.wav", 81); ot_voice_set_output(a, 44100, 2, false); ot_player_start(p, a, 0); auto o = play(p, 5, false); float m = 0; for (float v : o) m = std::max(m, fabsf(v)); CHECK(m <= 0.99f && m > 0.9f, "limiter peak %.3f", m); ot_player_set_dsp(p, &off); }
    { // convolution with a delayed unit impulse is a pure delay
        CHECK(ot_player_load_ir(p, (dir + "/ir.wav").c_str()), "impulse response not loaded"); OTDSPParams d{}; d.enabled = true; d.width = 1; d.convolver = true; ot_player_set_dsp(p, &d); auto a = voice("ramp.flac", 82); ot_voice_set_output(a, 44100, 2, false); ot_player_start(p, a, 0); auto o = play(p, 5, false); double e = 0; int dly = 512 + 1000; for (size_t i = 60000; i < 80000; i++) e = std::max(e, (double)fabsf(o[i * 2] - r[(i - dly) * 2] * 0.5f)); CHECK(e < 2e-5, "convolution error %g", e); ot_player_set_dsp(p, &off); ot_player_load_ir(p, nullptr); }
    { // pause holds the position and is silent, resume continues
        auto a = voice("a.wav", 90); ot_voice_set_output(a, 44100, 2, false); ot_player_start(p, a, 3); std::this_thread::sleep_for(std::chrono::milliseconds(80)); std::vector<float> b(8192 * 2); ot_player_render(p, b.data(), 8192); ot_player_pause(p, true); ot_player_render(p, b.data(), 8192); OTStatus s1, s2; ot_player_render(p, b.data(), 8192); ot_player_status(p, &s1); ot_player_render(p, b.data(), 8192); ot_player_status(p, &s2); float m = 0; for (float v : b) m = std::max(m, fabsf(v)); CHECK(m == 0 && s1.position == s2.position && s1.position > 3.15 && s1.position < 3.6, "pause: level %.3f pos %.3f %.3f", m, s1.position, s2.position); ot_player_pause(p, false); }
    ot_player_stop(p); ot_player_free(p);
}

static void dsd() {
    FILE *f = fopen((dir + "/dsdref.bin").c_str(), "rb"); if (!f) { printf("skip DSD\n"); return; } std::vector<uint8_t> ref(1 << 22); ref.resize(fread(ref.data(), 1, ref.size(), f)); fclose(f);
    for (std::string n : {"t.dsf", "t.dff"}) { auto d = op(dir + "/" + n, 0, true); if (!d) { CHECK(false, "%s", n.c_str()); continue; } OTInfo i; ot_get_info(d, &i); CHECK(i.dsd_rate == 2822400 && i.is_dsd, "%s rate %d", n.c_str(), i.dsd_rate); std::vector<uint8_t> a, b(9000); int g; while ((g = ot_read_dsd(d, b.data(), 4500)) > 0) a.insert(a.end(), b.begin(), b.begin() + g * 2); size_t bad = 0; for (size_t k = 0; k < ref.size() && k < a.size(); k++) bad += a[k] != ref[k]; CHECK(a.size() >= ref.size() && !bad, "%s raw bits differ: %zu of %zu", n.c_str(), bad, a.size()); ot_close(d); }
    for (int song : {0, 1}) { auto d = op(dir + "/t.iso", song, true); if (!d) { CHECK(false, "iso"); continue; } OTInfo i; ot_get_info(d, &i); size_t from = song ? (size_t)150 * 9408 : 0; std::vector<uint8_t> a, b(20000); int g; while ((g = ot_read_dsd(d, b.data(), 7777)) > 0) a.insert(a.end(), b.begin(), b.begin() + g * 2); size_t bad = 0, want = (size_t)llround(i.duration * 75) * 9408; for (size_t k = 0; k < a.size() && from + k < ref.size(); k++) bad += a[k] != ref[from + k]; CHECK(i.subsongs == 2 && a.size() == want && !bad, "iso track %d: %d tracks, %zu bytes want %zu, %zu differ", song + 1, i.subsongs, a.size(), want, bad);
        for (double t : {1.0, 0.337, 1.7}) { ot_seek(d, t); g = ot_read_dsd(d, b.data(), 3000); size_t at = from + (size_t)llround(t * 352800) * 2; bad = 0; for (int k = 0; k < g * 2; k++) bad += b[k] != ref[at + k]; CHECK(g == 3000 && !bad, "iso track %d seek %.3f: got %d, %zu differ", song + 1, t, g, bad); } ot_close(d); }
    // DoP frames: alternating markers, bits intact, no processing even with EQ on
    auto p = ot_player_new(); OTDSPParams e{}; e.enabled = true; e.width = 1; e.preamp_db = -6; ot_player_set_dsp(p, &e); auto v = voice("t.dsf", 1, 0, 0, true); ot_voice_set_output(v, 176400, 2, true); ot_player_start(p, v, 0); auto o = play(p, 1, false); size_t bad = 0, mk = 0, off = 0;
    for (size_t i = 0; i < 100000 && i * 2 + 1 < o.size(); i++) for (int c = 0; c < 2; c++) { int32_t s = (int32_t)(o[i * 2 + c] * 8388608.0); uint8_t m = s >> 16 & 0xFF; mk += m != (i & 1 ? 0xFA : 0x05); uint8_t h = s >> 8 & 0xFF, l = s & 0xFF; bad += h != ref[(i * 2 + off) * 2 + c] || l != ref[(i * 2 + 1 + off) * 2 + c]; }
    CHECK(!mk && !bad, "DoP: %zu bad markers, %zu bad words", mk, bad);
    ot_player_pause(p, true); std::vector<float> b(4096); ot_player_render(p, b.data(), 2048); uint8_t last = 0; bool ok = true; for (int i = 0; i < 2048; i++) { int32_t s = (int32_t)(b[i * 2] * 8388608.0); uint8_t m = s >> 16 & 0xFF; if (m != 0x05 && m != 0xFA) ok = false; if (i && m == last) ok = false; last = m; } CHECK(ok, "DoP pause loses the marker pattern"); ot_player_free(p); printf("ok   DSD, SACD image and DoP bits\n");
}

static void tools() {
    std::string s = dir + "/a.wav"; OTItem i{}; i.path = s.c_str(); i.ext = "wav"; OTScan r; CHECK(ot_scan(&i, &r, nullptr, nullptr), "scan"); double want = -0.691 + 10 * log10(2 * 0.08); // two sines at 0.4
    CHECK(fabs(r.loudness_lufs - want) < 0.6, "loudness %.2f want about %.2f", r.loudness_lufs, want); CHECK(fabs(r.true_peak_db - 20 * log10(0.4)) < 0.2, "true peak %.2f", r.true_peak_db); CHECK(r.dynamic_range == 0, "DR of a sine %d", r.dynamic_range); CHECK(r.cutoff_hz < 3000, "cutoff %.0f", r.cutoff_hz);
    for (std::string f : {"flac", "alac", "wav", "aac", "opus"}) {
        std::string src = dir + "/cover.flac", out = dir + "/conv." + (f == "alac" || f == "aac" ? f + ".m4a" : f); OTItem q{}; q.path = src.c_str(); q.ext = "flac"; q.start = 1; q.end = 5; OTTagEdit t[] = {{"title", "転換テスト"}, {"artist", "甲"}, {"track", "3/9"}}; char e[200] = ""; bool ok = ot_convert(&q, out.c_str(), f.c_str(), 0, 0, 0, t, 3, nullptr, nullptr, e, 200); CHECK(ok, "convert to %s: %s", f.c_str(), e); if (!ok) continue;
        struct Got { std::map<std::string, std::string> t; int pic = 0; } g; OTInfo inf; ot_probe(out.c_str(), nullptr, ext(out).c_str(), 0, &inf, &g, [](void *c, const char *k, const uint8_t *v, int n) { std::string kk = k; for (auto &x : kk) x = tolower(x); ((Got *)c)->t[kk] = std::string((const char *)v, n); }, [](void *c, int, const uint8_t *, int n) { ((Got *)c)->pic = n; }, nullptr, e, 200);
        CHECK(fabs(inf.duration - 4) < 0.05, "%s duration %.3f", f.c_str(), inf.duration); CHECK(g.t["title"] == "転換テスト", "%s title '%s'", f.c_str(), g.t["title"].c_str()); if (f != "wav" ) CHECK(g.pic > 100, "%s lost its cover", f.c_str()); }
    { std::string a = dir + "/ramp.flac", b = dir + "/ramp2.flac"; OTItem q{}; q.path = a.c_str(); q.ext = "flac"; char e[200]; CHECK(ot_convert(&q, b.c_str(), "alac", 0, 0, 0, nullptr, 0, nullptr, nullptr, e, 200), "%s", e); std::filesystem::rename(b, dir + "/ramp2.m4a"); exact("ramp2.m4a"); CHECK(ot_convert(&q, b.c_str(), "flac", 0, 0, 0, nullptr, 0, nullptr, nullptr, e, 200), "%s", e); exact("ramp2.flac"); }
    for (std::string f : {"t.mp3", "t.flac", "t.m4a", "t.ogg", "t.opus", "t.wv", "t.wma", "t.aiff", "t.tta", "t.dsf", "a.wav", "t.mka", "t.dff", "t.ac3"}) { if (f == "t.ac3") { OTTagEdit t[] = {{"title", "x"}}; CHECK(!ot_write_tags((dir + "/" + f).c_str(), t, 1, nullptr, 0, nullptr, false), "raw ac3 must refuse tags"); continue; }
        std::string c = dir + "/tag_" + f; if (!std::filesystem::exists(dir + "/" + f)) continue; std::filesystem::copy_file(dir + "/" + f, c, std::filesystem::copy_options::overwrite_existing); OTTagEdit t[] = {{"title", "修好的標題"}, {"album_artist", "群星"}, {"lyrics", "[00:01.00]一\n[00:02.00]二"}, {"artist", nullptr}}; uint8_t pic[300]; memset(pic, 7, 300); pic[0] = 0xFF; pic[1] = 0xD8; pic[2] = 0xFF; CHECK(ot_write_tags(c.c_str(), t, 4, pic, 300, "image/jpeg", false), "write tags %s", f.c_str());
        struct Got { std::map<std::string, std::string> t; int pic = 0; } g; OTInfo inf; char e[200] = ""; bool ok = ot_probe(c.c_str(), nullptr, ext(c).c_str(), 0, &inf, &g, [](void *c, const char *k, const uint8_t *v, int n) { std::string kk = k; for (auto &x : kk) x = tolower(x); auto &m = ((Got *)c)->t; if (!m.count(kk)) m[kk] = std::string((const char *)v, n); }, [](void *c, int, const uint8_t *, int n) { ((Got *)c)->pic = n; }, nullptr, e, 200); CHECK(ok, "%s unreadable after tagging: %s", f.c_str(), e); CHECK(g.t["title"] == "修好的標題", "%s title '%s'", f.c_str(), g.t["title"].c_str()); if (f != "t.mka") CHECK(g.t["artist"].empty(), "%s artist not removed: %s", f.c_str(), g.t["artist"].c_str());
        bool ly = false; for (auto &x : g.t) if (x.first.find("lyrics") != std::string::npos && x.second.find("二") != std::string::npos) ly = true; if (!ly) printf("note %s: lyrics not read back\n", f.c_str()); if (g.pic != 300) printf("note %s: cover %d bytes\n", f.c_str(), g.pic); }
}

// PCM sent out as DSD: markers, level, noise, two songs in a row, seeking
static void modulated() {
    for (int rate : {176400, 352800}) {
        auto p = ot_player_new(); OTInfo i; char e[200] = ""; std::string a = dir + "/t.flac", b = dir + "/hi.wav"; OTItem x{}; x.path = a.c_str(); x.ext = "flac"; x.serial = 1; OTItem y = x; y.path = b.c_str(); y.ext = "wav"; y.serial = 2;
        OTVoice *v = ot_voice_open(&x, &i, e, 200), *w = ot_voice_open(&y, nullptr, e, 200); double d1 = i.duration; CHECK(v && w, "%s", e); if (!v || !w) return;
        ot_voice_set_output(v, rate, 2, true); ot_voice_set_output(w, rate, 2, true); ot_player_start(p, v, 0); ot_player_set_next(p, w); auto o = play(p, 60); int64_t n = (int64_t)o.size() / 2;
        size_t mk = 0; std::vector<float> pcm(o.size()); for (int64_t k = 0; k < n; k++) for (int c = 0; c < 2; c++) { int32_t s = (int32_t)lrint(o[k * 2 + c] * 8388608.0); if (k < n - 4096 && (s >> 16 & 0xFF) != (k & 1 ? 0xFA : 0x05)) mk++; pcm[k * 2 + c] = (__builtin_popcount(s & 0xFFFF) - 8) / 8.f; }
        CHECK(!mk, "DSD from PCM at %d: %zu bad markers", rate, mk); CHECK(fabs((double)n / rate - d1 - 6) < 0.15, "DSD from PCM length %.3f want %.3f", (double)n / rate, d1 + 6);
        std::vector<float> one(pcm.begin(), pcm.begin() + (int64_t)(d1 * rate) * 2), two(pcm.begin() + (int64_t)((d1 + 0.5) * rate) * 2, pcm.begin() + (int64_t)((d1 + 5) * rate) * 2);
        for (auto *z : {&one, &two}) { double l = level(*z, 2, 0, rate, 440), r = level(*z, 2, 1, rate, 660), x1 = level(*z, 2, 0, rate, 660), x2 = level(*z, 2, 0, rate, 3001); CHECK(fabs(l - 0.2) < 0.01 && fabs(r - 0.2) < 0.01, "DSD from PCM levels %.3f %.3f", l, r); CHECK(x1 < 0.0005 && x2 < 0.0005, "DSD from PCM leaks %.5f %.5f", x1, x2); }
        float tl[4096], tr[4096]; CHECK(ot_player_tap(p, tl, tr, 4096) == rate, "tap rate"); ot_player_free(p);
        // displays get a readable copy
        p = ot_player_new(); v = ot_voice_open(&x, &i, e, 200); ot_voice_set_output(v, rate, 2, true); ot_player_start(p, v, 1.5); play(p, 0.4, false); OTStatus s; ot_player_status(p, &s); CHECK(s.position > 1.4 && s.position < 3.5, "position %.2f", s.position); std::vector<float> dl(16000), dr(16000); ot_player_tap(p, dl.data(), dr.data(), 16000); CHECK(fabs(rms(dl) - 0.283) < 0.02 && fabs(rms(dr) - 0.283) < 0.02, "display level %.3f %.3f", rms(dl), rms(dr)); ot_player_free(p);
    }
    printf("ok   PCM to DSD64 and DSD128\n");
}

int main(int argc, char **argv) {
    ot_global_init(); dir = argv[1]; setvbuf(stdout, nullptr, _IOLBF, 0);
    if (getenv("OT_SF")) ot_set_soundfont(getenv("OT_SF"));
    for (auto f : {"a.wav", "t.flac", "t.alac.m4a", "t.m4a", "t.mp3", "t.ogg", "t.opus", "t.wv", "t.tta", "t.mka", "t.ac3", "t.eac3", "t.dts", "t.thd", "t.mlp", "t.wma", "t.aiff", "t.caf", "t.au", "t.mp2", "t.w64", "t.sbc", "t.voc", "t.aptx", "t.adx"}) format(f, 12, 440, 660);
    format("hi.wav", 6, 440, 660);  format("t.dsf", 4, 440, 660); format("t.dff", 4, 440, 660);
    for (auto f : {"ramp.wav", "ramp.flac", "ramp.m4a", "ramp.wv", "ramp.tta"}) exact(f);
    { MemIO m; FILE *f = fopen((dir + "/t.flac").c_str(), "rb"); m.d.resize(1 << 24); m.d.resize(fread(m.d.data(), 1, m.d.size(), f)); fclose(f); OTIO io{&m, msize, mread, nullptr}; char e[200] = ""; auto d = ot_open(nullptr, &io, "flac", 0, false, e, 200); CHECK(d, "custom IO: %s", e); if (d) { std::vector<float> b(8192); CHECK(ot_seek(d, 6) && ot_read(d, b.data(), 4096) > 0, "custom IO read"); ot_close(d); } }
    for (auto f : {"junk.mp3", "empty.flac", "cut.flac"}) { auto p = dir + "/" + f; if (!std::filesystem::exists(p)) continue; char e[200] = ""; auto d = ot_open(p.c_str(), nullptr, ext(p).c_str(), 0, false, e, 200); if (d) { std::vector<float> b(8192 * 8); int n = 0; for (int k = 0; k < 2000 && (n = ot_read(d, b.data(), 4096)) > 0; k++) {} ot_seek(d, 5); ot_read(d, b.data(), 100); ot_close(d); } printf("ok   damaged %s handled (%s)\n", f, d ? "partly readable" : e); }
    dsd(); modulated(); player(); tools();
    for (int i = 2; i < argc; i++) { std::string p = argv[i]; char e[200] = ""; auto d = ot_open(p.c_str(), nullptr, ext(p).c_str(), 0, false, e, 200); CHECK(d, "%s: %s", p.c_str(), e); if (!d) continue; OTInfo inf; ot_get_info(d, &inf); std::vector<float> b((size_t)48000 * inf.channels), all; int64_t t = 0; int n; while (t < inf.sample_rate * 4 && (n = ot_read(d, b.data(), 48000)) > 0) { all.insert(all.end(), b.begin(), b.begin() + (size_t)n * inf.channels); t += n; } bool sk = ot_seek(d, std::min(2.0, inf.duration / 2)); n = ot_read(d, b.data(), 4096); CHECK(t > 0 && ((sk && n > 0) || inf.duration < 0.2), "%s: %lld frames, seek %d read %d", p.c_str(), (long long)t, sk, n); printf("ok   %-34s %-16s %-26s %7.1f s  %d songs  level %.3f\n", std::filesystem::path(p).filename().c_str(), inf.backend, inf.codec, inf.duration, inf.subsongs, rms(all)); ot_close(d); }
    printf("\n%d checks passed, %d failed\n", passes, fails); return fails ? 1 : 0;
}
