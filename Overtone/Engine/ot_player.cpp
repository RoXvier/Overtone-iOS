// Playback pipeline: decode thread -> ring -> realtime render with DSP. Gapless, crossfade, speed, A-B loop, DoP.
#include "ot_source.hpp"
#include "ot_dsp.hpp"
#include "ot_sdm.hpp"
#include <thread>
#include <mutex>
#include <condition_variable>
#include <deque>
#include <chrono>
extern "C" {
#include <libswresample/swresample.h>
#include <libavutil/opt.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavutil/channel_layout.h>
}

struct OTVoice {
    std::unique_ptr<OTDecoder> d; OTInfo info{}; int serial = 0; double start = 0, end = 0; float gain = 1;
    int rate = 0, ch = 2; bool dop = false, raw = false;
    std::unique_ptr<Modulator> mod; std::vector<float> pcm; int pcmRate = 0; // set when PCM leaves as DSD: two PCM samples fill one DoP frame
    SwrContext *swr = nullptr; double at = 0; // position of the next output frame, seconds inside the file
    std::vector<float> in, out; size_t outPos = 0; bool dry = false; uint8_t marker = 0x05; std::vector<uint8_t> bits;
    int64_t dopFramesLeft = -1;

    ~OTVoice() { swr_free(&swr); }
    double length() const { return end > start ? end - start : std::max(0.0, info.duration - start); }
    double remaining() const { double e = end > start ? end : info.duration; return e > 0 ? e - at : 1e9; }
    void openResampler() {
        swr_free(&swr); if (dop && !mod) return; pcmRate = mod ? rate * 2 : rate;
        if (info.sample_rate == pcmRate && info.channels == ch) return;
        AVChannelLayout a{}, b{}; av_channel_layout_default(&a, info.channels); av_channel_layout_default(&b, ch);
        swr_alloc_set_opts2(&swr, &b, AV_SAMPLE_FMT_FLT, pcmRate, &a, AV_SAMPLE_FMT_FLT, info.sample_rate, 0, nullptr);
        av_opt_set_int(swr, "filter_size", 64, 0); av_opt_set_int(swr, "phase_shift", 10, 0); av_opt_set_double(swr, "cutoff", 0.97, 0); av_opt_set_int(swr, "linear_interp", 1, 0);
        av_opt_set_double(swr, "rematrix_maxval", 1.0, 0); av_opt_set_double(swr, "lfe_mix_level", 0.5, 0);
        if (info.channels == 1 && ch == 2) { const double both[2] = {1, 1}; swr_set_matrix(swr, both, 1); } // mono goes to both sides as it is, not 3 dB down
        if (swr_init(swr) < 0) swr_free(&swr);
    }
    bool seekTo(double t) {
        t = std::max(start, end > start ? std::min(t, end) : t);
        bool ok = d->seek(t); if (!ok && t > 0.05) return false;
        at = t; dry = false; out.clear(); outPos = 0; openResampler(); return true;
    }
    // produces up to n frames in output format
    int pull(float *dst, int n) { return mod ? pullModulated(dst, n) : dop ? pullDoP(dst, n) : pullPCM(dst, n); }
    int pullModulated(float *dst, int n) {
        pcm.resize((size_t)n * 2 * ch); int g = pullPCM(pcm.data(), n * 2); if (g <= 0) return 0; if (g & 1) { memset(&pcm[(size_t)g * ch], 0, sizeof(float) * ch); g++; }
        for (int i = 0; i < g / 2; i++) { for (int k = 0; k < ch; k++) { uint8_t a = mod->step(k, pcm[(size_t)i * 2 * ch + k]), b = mod->step(k, pcm[((size_t)i * 2 + 1) * ch + k]); dst[i * ch + k] = ((int32_t)((uint32_t)marker << 24 | (uint32_t)a << 16 | (uint32_t)b << 8) >> 8) / 8388608.f; } marker ^= 0xFF; }
        return g / 2;
    }
    int pullPCM(float *dst, int n) {
        double stop = end > start ? end : 1e18; int64_t cap = stop < 1e17 ? llround((stop - at) * pcmRate) : INT64_MAX;
        n = (int)std::min<int64_t>(n, std::max<int64_t>(0, cap)); int done = 0;
        while (done < n) {
            size_t have = (out.size() - outPos) / ch;
            if (have) { int k = (int)std::min<size_t>(have, n - done); memcpy(dst + (size_t)done * ch, &out[outPos], sizeof(float) * k * ch); outPos += (size_t)k * ch; done += k; continue; }
            if (dry) break;
            const int block = 4096; in.resize((size_t)block * info.channels); int g = d->read(in.data(), block);
            out.clear(); outPos = 0;
            if (!swr) { if (g <= 0) { dry = true; break; } out.assign(in.begin(), in.begin() + (size_t)g * ch); }
            else {
                int cap2 = (int)av_rescale_rnd(swr_get_delay(swr, info.sample_rate) + block, pcmRate, info.sample_rate, AV_ROUND_UP) + 64; out.resize((size_t)cap2 * ch);
                uint8_t *o = (uint8_t *)out.data(); const uint8_t *i = (const uint8_t *)in.data();
                int m = swr_convert(swr, &o, cap2, g > 0 ? &i : nullptr, g > 0 ? g : 0); out.resize((size_t)std::max(0, m) * ch);
                if (g <= 0) { dry = true; if (m <= 0) break; }
            }
        }
        if (gain != 1.f) for (int i = 0; i < done * ch; i++) dst[i] *= gain;
        at += (double)done / pcmRate; return done;
    }
    int pullDoP(float *dst, int n) { // two DSD bytes per channel per frame, marker in the top byte
        double stop = end > start ? end : 1e18; if (stop < 1e17) n = (int)std::min<int64_t>(n, std::max<int64_t>(0, llround((stop - at) * rate)));
        int c = info.channels; bits.resize((size_t)n * 2 * c); int g = d->readDSD(bits.data(), n * 2); if (g <= 0) return 0;
        int f = g / 2;
        for (int i = 0; i < f; i++) { for (int k = 0; k < ch; k++) { int s = std::min(k, c - 1); int32_t v = (int32_t)((uint32_t)marker << 24 | (uint32_t)bits[((size_t)i * 2) * c + s] << 16 | (uint32_t)bits[((size_t)i * 2 + 1) * c + s] << 8) >> 8; dst[i * ch + k] = v / 8388608.f; } marker ^= 0xFF; }
        at += (double)f / rate; return f;
    }
};

struct Tempo { // pitch-preserving speed
    AVFilterGraph *g = nullptr; AVFilterContext *src = nullptr, *sink = nullptr; int ch; AVFrame *f; std::vector<float> fifo; size_t pos = 0; int64_t pts = 0; bool ended = false;
    Tempo(int rate, int c, double speed) : ch(c), f(av_frame_alloc()) {
        g = avfilter_graph_alloc(); char a[256]; AVChannelLayout l{}; av_channel_layout_default(&l, c); char ln[64]; av_channel_layout_describe(&l, ln, sizeof ln);
        snprintf(a, sizeof a, "sample_rate=%d:sample_fmt=flt:channel_layout=%s:time_base=1/%d", rate, ln, rate);
        avfilter_graph_create_filter(&src, avfilter_get_by_name("abuffer"), "in", a, nullptr, g);
        AVFilterContext *t = nullptr, *fm = nullptr; char s[64]; snprintf(s, sizeof s, "tempo=%.4f", speed); avfilter_graph_create_filter(&t, avfilter_get_by_name("atempo"), "t", s, nullptr, g);
        avfilter_graph_create_filter(&fm, avfilter_get_by_name("aformat"), "f", "sample_fmts=flt", nullptr, g);
        avfilter_graph_create_filter(&sink, avfilter_get_by_name("abuffersink"), "out", nullptr, nullptr, g);
        if (src && t && fm && sink) { int r = avfilter_link(src, 0, t, 0) | avfilter_link(t, 0, fm, 0) | avfilter_link(fm, 0, sink, 0); if (r >= 0) r = avfilter_graph_config(g, nullptr); (void)r; }
    }
    ~Tempo() { av_frame_free(&f); avfilter_graph_free(&g); }
    void put(const float *x, int n, int rate) {
        AVFrame *i = av_frame_alloc(); i->nb_samples = n; i->format = AV_SAMPLE_FMT_FLT; i->sample_rate = rate; av_channel_layout_default(&i->ch_layout, ch); i->pts = pts; pts += n;
        if (av_frame_get_buffer(i, 0) < 0) { av_frame_free(&i); return; } memcpy(i->data[0], x, sizeof(float) * n * ch); (void)!av_buffersrc_add_frame(src, i); av_frame_free(&i); drain();
    }
    void finish() { if (!ended) { ended = true; (void)!av_buffersrc_add_frame(src, nullptr); drain(); } }
    void drain() { while (av_buffersink_get_frame(sink, f) >= 0) { auto p = (const float *)f->data[0]; fifo.insert(fifo.end(), p, p + (size_t)f->nb_samples * ch); av_frame_unref(f); } }
    int get(float *d, int n) { size_t h = (fifo.size() - pos) / ch; int k = (int)std::min<size_t>(h, n); memcpy(d, fifo.data() + pos, sizeof(float) * k * ch); pos += (size_t)k * ch; if (pos > 1 << 18) { fifo.erase(fifo.begin(), fifo.begin() + pos); pos = 0; } return k; }
};

struct OTPlayer {
    // ---- shared with render
    std::vector<float> ring; size_t cap = 0; std::atomic<uint64_t> wr{0}, rd{0}; // frames
    std::atomic<bool> paused{false}, running{false}; std::atomic_flag rlock = ATOMIC_FLAG_INIT;
    std::atomic<int> outRate{48000}, outCh{2}, under{0}; std::atomic<bool> primed{false}; // refilling after a jump is not a dropout
    std::atomic<bool> dop{false}; std::atomic<float> volume{1};
    std::atomic<bool> ended{true}; float fade = 0; uint8_t idle = 0x05;
    DSP dsp; OTDSPParams pend{}; std::atomic<int> pver{0}; int aver = -1; std::atomic_flag plock = ATOMIC_FLAG_INIT; int cfgRate = 0, cfgCh = 0;
    std::vector<float> tapL, tapR; std::atomic<uint32_t> tapAt{0}; std::atomic<float> pk[2]{}, rm[2]{};
    std::vector<Convolver *> grave;
    // ---- decode side
    std::thread th; std::mutex m; std::condition_variable cv; bool quit = false;
    std::unique_ptr<OTVoice> cur, next; double seekReq = -1, loopA = 0, loopB = 0, speed = 1, xfade = 0; bool blocked = false, speedDirty = false;
    std::unique_ptr<Tempo> tempo; std::vector<float> a, b; int errs = 0;
    struct Seg { uint64_t out; int serial; double pos, perFrame; }; std::deque<Seg> segs;

    OTPlayer() : tapL(16384), tapR(16384) { pend.width = 1; th = std::thread([this] { loop(); }); }
    ~OTPlayer() { { std::lock_guard<std::mutex> l(m); quit = true; } cv.notify_all(); th.join(); for (auto c : grave) delete c; delete dsp.conv.load(); }

    void lockR() { while (rlock.test_and_set(std::memory_order_acquire)) std::this_thread::yield(); }
    void unlockR() { rlock.clear(std::memory_order_release); }
    void flushRing() { lockR(); rd.store(wr.load()); segs.clear(); fade = 0; primed = false; unlockR(); }
    void mark() { segs.push_back({wr.load(), cur->serial, cur->at - cur->start, speedOf() / cur->rate}); if (segs.size() > 64) segs.pop_front(); }
    double speedOf() const { return cur && cur->dop ? 1.0 : speed; }
    size_t space() const { return cap - (size_t)(wr.load() - rd.load()); }
    void write(const float *x, int n) { int c = outCh; uint64_t w = wr.load(); for (int i = 0; i < n;) { size_t p = (size_t)((w + i) % cap); int k = (int)std::min<size_t>(n - i, cap - p); memcpy(&ring[p * c], x + (size_t)i * c, sizeof(float) * k * c); i += k; } wr.store(w + n, std::memory_order_release); }

    void begin() { // called locked, `cur` just set
        lockR(); outRate = cur->rate; outCh = cur->ch; dop = cur->dop; cap = (size_t)cur->rate * 2; ring.assign(cap * cur->ch, 0); rd = wr.load(); segs.clear(); fade = 0; primed = false; unlockR();
        makeTempo(); mark(); ended = false; blocked = false; running = true;
    }
    void makeTempo() { tempo.reset(); if (cur && !cur->dop && fabs(speed - 1) > 0.001) tempo = std::make_unique<Tempo>(cur->rate, cur->ch, speed); }
    bool follows(OTVoice *v) { return v && v->rate == outRate && v->ch == outCh && v->dop == dop; }

    double seeking = -1;
    void jump(std::unique_lock<std::mutex> &l, double t) { OTVoice *v = cur.get(); seeking = t; busy = true; l.unlock(); v->seekTo(v->start + t); l.lock(); busy = false; cv.notify_all(); }
    void loop() {
        std::unique_lock<std::mutex> l(m); const int block = 2048;
        while (!quit) {
            if (!cur) { cv.wait_for(l, std::chrono::milliseconds(200)); continue; }
            // seeking may read from the network: do it without holding the lock, `busy` keeps the voice alive
            if (seekReq >= 0) { double t = seekReq; seekReq = -1; jump(l, t); flushRing(); makeTempo(); mark(); ended = false; seeking = -1; if (seekReq >= 0) continue; }
            if (speedDirty) { speedDirty = false; double p = posLocked(); if (cur->rate > 0 && !cur->dop) { jump(l, p); flushRing(); makeTempo(); mark(); seeking = -1; } }
            if (ended || space() < (size_t)block * 4) { cv.wait_for(l, std::chrono::milliseconds(ended ? 200 : 40)); continue; }
            if (loopB > loopA && cur->at - cur->start >= loopB) { jump(l, loopA); seeking = -1; mark(); if (seekReq >= 0) continue; }
            int ch = cur->ch; a.resize((size_t)block * ch); int want = block;
            if (loopB > loopA) want = (int)std::clamp<int64_t>(llround((cur->start + loopB - cur->at) * cur->rate), 1, block);
            bool mixing = xfade > 0.05 && next && follows(next.get()) && !cur->dop && loopB <= loopA && cur->remaining() < xfade && cur->length() > xfade * 2;
            // decoding may block on the network: let callers in meanwhile
            OTVoice *v = cur.get(), *nx = mixing ? next.get() : nullptr; busy = true; l.unlock();
            int n = v->pull(a.data(), want); int e = v->d->errors;
            if (nx && n > 0) {
                b.resize((size_t)n * ch); int k = nx->pull(b.data(), n); double rem = std::max(0.0, v->remaining());
                for (int i = 0; i < n; i++) { double x = std::clamp(1 - (rem + (double)(n - i) / v->rate) / xfade, 0.0, 1.0); float ga = (float)cos(x * M_PI / 2), gb = (float)sin(x * M_PI / 2); for (int c = 0; c < ch; c++) a[(size_t)i * ch + c] = a[(size_t)i * ch + c] * ga + (i < k ? b[(size_t)i * ch + c] * gb : 0); }
            }
            l.lock(); busy = false; cv.notify_all(); errs = e;
            if (seekReq >= 0 || !cur || cur.get() != v) { if (cur && cur.get() == v) continue; continue; }
            if (n > 0) { if (tempo) { tempo->put(a.data(), n, v->rate); emit(); } else write(a.data(), n); continue; }
            if (loopB > loopA) { jump(l, loopA); seeking = -1; mark(); continue; }
            // finished: slide straight into the next item when the format allows it
            if (next && follows(next.get())) { if (cur->dop) next->marker = cur->marker; if (cur->mod && next->mod) next->mod = std::move(cur->mod); cur = std::move(next); mark(); continue; }
            if (tempo) { tempo->finish(); emit(); }
            blocked = next != nullptr; ended = true;
        }
    }
    bool busy = false;
    void emit() { std::vector<float> t((size_t)4096 * outCh); int k; while (space() > 4096 && (k = tempo->get(t.data(), 4096)) > 0) write(t.data(), k); }
    void waitIdle(std::unique_lock<std::mutex> &l) { cv.wait(l, [this] { return !busy; }); }
    double posLocked(int *serial = nullptr) {
        uint64_t r = rd.load(); while (segs.size() > 1 && segs[1].out <= r) segs.pop_front();
        if (segs.empty()) { if (serial) *serial = cur ? cur->serial : 0; return cur ? std::max(0.0, cur->at - cur->start) : 0; }
        if (serial) *serial = segs[0].serial; return std::max(0.0, segs[0].pos + (double)(r - std::min(r, segs[0].out)) * segs[0].perFrame);
    }

    // The displays want PCM: averaging the 16 one-bit samples of a frame and two gentle low-passes bring back a rough copy.
    float lp[2][2] = {};
    void listen(const float *d, int n, int c) {
        if (n <= 0) return; uint32_t t = tapAt.load(); float p[2] = {}, s[2] = {}; const float k = 1 - expf(-2 * (float)M_PI * 24000 / outRate);
        for (int i = 0; i < n; i++) for (int j = 0; j < 2; j++) { int32_t v = (int32_t)lrintf(d[(size_t)i * c + (c > 1 ? j : 0)] * 8388608.f); float x = (__builtin_popcount((uint32_t)v & 0xFFFF) - 8) / 4.f; lp[j][0] += k * (x - lp[j][0]); lp[j][1] += k * (lp[j][0] - lp[j][1]); float y = lp[j][1]; (j ? tapR : tapL)[(t + i) & 16383] = y; p[j] = std::max(p[j], fabsf(y)); s[j] += y * y; }
        tapAt = t + n; for (int j = 0; j < 2; j++) { pk[j] = p[j]; rm[j] = sqrtf(s[j] / n); }
    }

    void render(float *dst, int n) {
        if (rlock.test_and_set(std::memory_order_acquire)) { silence(dst, n); return; }
        int c = outCh, got = 0; bool hold = paused;
        if (running && cap) {
            uint64_t r = rd.load(), w = wr.load(std::memory_order_acquire); bool stopNow = hold && fade <= 0;
            if (!stopNow) {
                got = (int)std::min<uint64_t>(n, w - r);
                for (int i = 0; i < got;) { size_t p = (size_t)((r + i) % cap); int k = (int)std::min<size_t>(got - i, cap - p); memcpy(dst + (size_t)i * c, &ring[p * c], sizeof(float) * k * c); i += k; }
                rd.store(r + got, std::memory_order_release); if (got == n) primed = true; else if (!ended && primed) under++;
            }
        }
        if (dop) { for (int i = got; i < n; i++) { float v = (float)(((int32_t)((uint32_t)idle << 24 | 0x696900u)) >> 8) / 8388608.f; for (int k = 0; k < c; k++) dst[(size_t)i * c + k] = v; idle ^= 0xFF; } if (hold) fade = 0; else fade = 1; if (got && got < n) idle = 0x05; if (!hold) listen(dst, got, c); unlockR(); return; }
        if (got < n) memset(dst + (size_t)got * c, 0, sizeof(float) * (n - got) * c);
        // new DSP settings
        if (!plock.test_and_set(std::memory_order_acquire)) { int v = pver.load(); if (v != aver || cfgRate != outRate || cfgCh != c) { dsp.configure(pend, outRate, c); aver = v; cfgRate = outRate; cfgCh = c; } plock.clear(std::memory_order_release); }
        if (got) dsp.process(dst, n);
        float target = hold ? 0.f : 1.f, step = 1.f / (outRate * 0.018f), vol = volume;
        if (fade != target || vol != 1.f) for (int i = 0; i < n; i++) { if (fade < target) fade = std::min(target, fade + step); else if (fade > target) fade = std::max(target, fade - step); float g = fade * vol; for (int k = 0; k < c; k++) dst[(size_t)i * c + k] *= g; }
        uint32_t t = tapAt.load(); float p0 = 0, p1 = 0, s0 = 0, s1 = 0; int rc = c > 1 ? 1 : 0;
        for (int i = 0; i < n; i++) { float L = dst[(size_t)i * c], R = dst[(size_t)i * c + rc]; tapL[(t + i) & 16383] = L; tapR[(t + i) & 16383] = R; p0 = std::max(p0, fabsf(L)); p1 = std::max(p1, fabsf(R)); s0 += L * L; s1 += R * R; }
        tapAt = t + n; pk[0] = p0; pk[1] = p1; rm[0] = sqrtf(s0 / n); rm[1] = sqrtf(s1 / n);
        unlockR();
    }
    void silence(float *d, int n) { int c = outCh; if (dop) { for (int i = 0; i < n; i++) { float v = (float)(((int32_t)((uint32_t)idle << 24 | 0x696900u)) >> 8) / 8388608.f; for (int k = 0; k < c; k++) d[(size_t)i * c + k] = v; idle ^= 0xFF; } } else memset(d, 0, sizeof(float) * n * c); }
};

extern "C" {
OTVoice *ot_voice_open(const OTItem *i, OTInfo *info, char *err, int errlen) {
    try {
        auto v = std::make_unique<OTVoice>(); v->d.reset(ot_open_any(i->path, i->io, i->ext, i->subsong, i->raw_dsd, false));
        v->info = v->d->info; v->serial = i->serial; v->start = std::max(0.0, i->start); v->end = i->end; v->gain = powf(10.f, i->gain_db / 20); v->raw = i->raw_dsd; v->at = v->start;
        v->rate = v->pcmRate = v->info.sample_rate; v->ch = std::min(2, v->info.channels); if (info) *info = v->info;
        if (v->start > 0) v->d->seek(v->start); return v.release();
    } catch (OTError &e) { if (err) snprintf(err, errlen, "%s", e.message.c_str()); } catch (std::exception &e) { if (err) snprintf(err, errlen, "%s", e.what()); } return nullptr;
}
void ot_voice_close(OTVoice *v) { delete v; }
void ot_voice_set_output(OTVoice *v, int rate, int ch, bool dop) { v->rate = rate; v->ch = std::clamp(ch, 1, 8); v->mod.reset(); if (dop && !v->raw && !v->info.is_dsd) { v->ch = 2; v->mod = std::make_unique<Modulator>(); } v->dop = dop && (v->raw || v->mod); v->openResampler(); }
OTPlayer *ot_player_new(void) { return new OTPlayer(); }
void ot_player_free(OTPlayer *p) { delete p; }
void ot_player_start(OTPlayer *p, OTVoice *v, double pos) {
    std::unique_ptr<OTVoice> nv(v), old; if (pos > 0.01) nv->seekTo(nv->start + pos);
    { std::unique_lock<std::mutex> l(p->m); p->waitIdle(l); old = std::move(p->cur); p->cur = std::move(nv); p->next.reset(); p->seekReq = -1; p->seeking = -1; p->loopA = p->loopB = 0; p->under = 0; p->begin(); } p->cv.notify_all();
}
void ot_player_set_next(OTPlayer *p, OTVoice *v) { std::unique_ptr<OTVoice> nv(v), old; { std::unique_lock<std::mutex> l(p->m); p->waitIdle(l); old = std::move(p->next); p->next = std::move(nv); if (p->ended && p->follows(p->next.get()) && p->cur) { p->cur = std::move(p->next); p->makeTempo(); p->mark(); p->ended = false; } else p->blocked = p->ended && p->next; } p->cv.notify_all(); }
void ot_player_stop(OTPlayer *p) { std::unique_ptr<OTVoice> a, b; { std::unique_lock<std::mutex> l(p->m); p->waitIdle(l); a = std::move(p->cur); b = std::move(p->next); p->running = false; p->ended = true; p->flushRing(); } }
void ot_player_pause(OTPlayer *p, bool v) { p->paused = v; }
void ot_player_seek(OTPlayer *p, double t) { { std::lock_guard<std::mutex> l(p->m); p->seekReq = std::max(0.0, t); } p->cv.notify_all(); }
void ot_player_set_loop(OTPlayer *p, double a, double b) { std::lock_guard<std::mutex> l(p->m); p->loopA = a; p->loopB = b; if (b > a) p->seekReq = a; p->cv.notify_all(); }
void ot_player_set_speed(OTPlayer *p, double s) { { std::lock_guard<std::mutex> l(p->m); p->speed = std::clamp(s, 0.5, 4.0); p->speedDirty = p->cur != nullptr; } p->cv.notify_all(); }
void ot_player_set_crossfade(OTPlayer *p, double s) { std::lock_guard<std::mutex> l(p->m); p->xfade = s; }
void ot_player_set_volume(OTPlayer *p, float v) { p->volume = v; }
void ot_player_set_dsp(OTPlayer *p, const OTDSPParams *d) { while (p->plock.test_and_set(std::memory_order_acquire)) std::this_thread::yield(); p->pend = *d; p->pver++; p->plock.clear(std::memory_order_release); }
bool ot_player_load_ir(OTPlayer *p, const char *path) {
    Convolver *c = nullptr;
    if (path) { try {
        std::unique_ptr<OTDecoder> d(ot_open_any(path, nullptr, "wav", 0, false, false)); int r = p->outRate, n = d->info.channels; std::vector<float> x, l, rr; x.resize(65536 * (size_t)n); std::vector<float> all; int g;
        while ((g = d->read(x.data(), 65536)) > 0 && all.size() < (size_t)n * d->info.sample_rate * 10) all.insert(all.end(), x.begin(), x.begin() + (size_t)g * n);
        double ratio = (double)d->info.sample_rate / r; size_t frames = all.size() / n, m = (size_t)(frames / ratio); if (!m) return false;
        for (size_t i = 0; i < m; i++) { double s = i * ratio; size_t k = (size_t)s; double f = s - k; auto at = [&](size_t q, int c) { return q < frames ? all[q * n + c] : 0.f; }; l.push_back((float)((at(k, 0) * (1 - f) + at(k + 1, 0) * f) * ratio)); int c2 = n > 1 ? 1 : 0; rr.push_back((float)((at(k, c2) * (1 - f) + at(k + 1, c2) * f) * ratio)); }
        c = new Convolver(l, rr);
    } catch (...) { return false; } }
    p->lockR(); Convolver *o = p->dsp.conv.exchange(c); p->unlockR(); delete o; return true;
}
void ot_player_status(OTPlayer *p, OTStatus *s) {
    std::lock_guard<std::mutex> l(p->m); memset(s, 0, sizeof *s); s->position = p->posLocked(&s->serial); if (p->seekReq >= 0) s->position = p->seekReq; else if (p->seeking >= 0) s->position = p->seeking;
    uint64_t left = p->wr.load() - p->rd.load(); s->buffered = (double)left / p->outRate; s->state = !p->cur ? OT_IDLE : p->ended && left == 0 ? OT_ENDED : left == 0 ? OT_BUFFERING : OT_PLAYING;
    for (int i = 0; i < 2; i++) { s->peak[i] = p->pk[i]; s->rms[i] = p->rm[i]; } s->underruns = p->under; s->decode_errors = p->errs; s->next_blocked = p->blocked;
}
void ot_player_render(OTPlayer *p, float *d, int n) { p->render(d, n); }
int ot_player_channels(OTPlayer *p) { return p->outCh; }
int ot_player_tap(OTPlayer *p, float *L, float *R, int n) { uint32_t t = p->tapAt.load(); for (int i = 0; i < n; i++) { L[i] = p->tapL[(t - n + i) & 16383]; R[i] = p->tapR[(t - n + i) & 16383]; } return p->outRate; }
}
