// Offline work: loudness / dynamic range / spectrum scan, and format conversion.
#include <array>
#include "ot_source.hpp"
#include "ot_dsp.hpp"
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libswresample/swresample.h>
#include <libavutil/opt.h>
#include <libavutil/channel_layout.h>
}
namespace {
struct KFilter { // ITU-R BS.1770 pre-filter + RLB
    double b[5], a[5]; std::vector<std::array<double, 5>> v;
    KFilter(double fs, int ch) : v(ch) {
        double f0 = 1681.974450955533, G = 3.999843853973347, Q = 0.7071752369554196, K = tan(M_PI * f0 / fs), Vh = pow(10, G / 20), Vb = pow(Vh, 0.4996667741545416), a0 = 1 + K / Q + K * K;
        double pb[3] = {(Vh + Vb * K / Q + K * K) / a0, 2 * (K * K - Vh) / a0, (Vh - Vb * K / Q + K * K) / a0}, pa[3] = {1, 2 * (K * K - 1) / a0, (1 - K / Q + K * K) / a0};
        f0 = 38.13547087602444; Q = 0.5003270373238773; K = tan(M_PI * f0 / fs); double d = 1 + K / Q + K * K; double rb[3] = {1, -2, 1}, ra[3] = {1, 2 * (K * K - 1) / d, (1 - K / Q + K * K) / d};
        b[0] = pb[0] * rb[0]; b[1] = pb[0] * rb[1] + pb[1] * rb[0]; b[2] = pb[0] * rb[2] + pb[1] * rb[1] + pb[2] * rb[0]; b[3] = pb[1] * rb[2] + pb[2] * rb[1]; b[4] = pb[2] * rb[2];
        a[0] = 1; a[1] = pa[1] + ra[1]; a[2] = pa[2] + pa[1] * ra[1] + ra[2]; a[3] = pa[1] * ra[2] + pa[2] * ra[1]; a[4] = pa[2] * ra[2];
        for (auto &x : v) x.fill(0);
    }
    double run(int c, double x) { auto &s = v[c]; s[0] = x - a[1] * s[1] - a[2] * s[2] - a[3] * s[3] - a[4] * s[4]; double y = b[0] * s[0] + b[1] * s[1] + b[2] * s[2] + b[3] * s[3] + b[4] * s[4]; s[4] = s[3]; s[3] = s[2]; s[2] = s[1]; s[1] = s[0]; return y; }
};
double lufs(double e) { return e > 0 ? -0.691 + 10 * log10(e) : -200; }
double gated(const std::vector<double> &blocks, double rel) {
    double s = 0; int n = 0; for (double e : blocks) if (lufs(e) > -70) { s += e; n++; } if (!n) return -200;
    double thr = lufs(s / n) + rel; s = 0; n = 0; for (double e : blocks) if (lufs(e) > -70 && lufs(e) > thr) { s += e; n++; } return n ? lufs(s / n) : -200;
}
}
extern "C" bool ot_scan(const OTItem *it, OTScan *o, void *ctx, OTProgressFn progress) {
    memset(o, 0, sizeof *o); std::unique_ptr<OTDecoder> d;
    try { d.reset(ot_open_any(it->path, it->io, it->ext, it->subsong, false, false)); } catch (...) { return false; }
    int ch = d->info.channels, fs = d->info.sample_rate; double end = it->end > it->start ? it->end : 0; if (it->start > 0) d->seek(it->start);
    // very high rates carry only noise up there: average down to ≤ 96 kHz first
    int dec = 1; while (fs / dec > 100000) dec *= 2; int rate = fs / dec;
    KFilter k(rate, ch); std::vector<double> w(ch, 1.0); if (ch >= 5) { w[ch == 5 ? 3 : 4] = 1.41; w[ch - 1] = 1.41; if (ch >= 6) { w[3] = 0; w[4] = w[5] = 1.41; } }
    int hop = rate / 10; std::vector<double> hops; double acc = 0; int inHop = 0;
    std::vector<double> peak2(ch, 0); std::vector<std::vector<double>> drRms(ch), drPk(ch); std::vector<double> ds(ch, 0), dp(ch, 0); int inDR = 0, drLen = rate * 3;
    const int N = 4096; FFT fft(N); std::vector<std::complex<float>> fx(N); std::vector<double> spec(N / 2, 0); std::vector<float> fb; int specN = 0; std::vector<float> win(N); for (int i = 0; i < N; i++) win[i] = .5f - .5f * cosf((float)(2 * M_PI * i / N));
    const int TP = 12; static float tp[4][TP]; static bool tpi = [] { for (int p = 0; p < 4; p++) for (int i = 0; i < TP; i++) { double x = i - TP / 2 + 1 - p / 4.0, s = fabs(x) < 1e-9 ? 1 : sin(M_PI * x) / (M_PI * x); tp[p][i] = (float)(s * (.5 + .5 * cos(M_PI * x / (TP / 2 + .5)))); } return true; }(); (void)tpi;
    std::vector<std::vector<float>> hist(ch, std::vector<float>(TP, 0)); double truePk = 0, samplePk = 0;
    std::vector<float> buf((size_t)16384 * ch), low((size_t)16384 * ch); std::vector<double> da(ch, 0); int dn = 0; int64_t total = 0, limit = end > 0 ? llround((end - it->start) * fs) : INT64_MAX; double dur = end > 0 ? end - it->start : d->info.duration;
    int64_t sinceSpec = 0, blockNo = 0;
    while (total < limit) {
        int n = d->read(buf.data(), (int)std::min<int64_t>(16384, limit - total)); if (n <= 0) break; total += n; int m = 0;
        if (dec > 1) { for (int i = 0; i < n; i++) { for (int c = 0; c < ch; c++) da[c] += buf[(size_t)i * ch + c]; if (++dn == dec) { for (int c = 0; c < ch; c++) { low[(size_t)m * ch + c] = (float)(da[c] / dec); da[c] = 0; } m++; dn = 0; } } } else { std::copy(buf.begin(), buf.begin() + (size_t)n * ch, low.begin()); m = n; }
        for (int i = 0; i < m; i++) {
            for (int c = 0; c < ch; c++) {
                float x = low[(size_t)i * ch + c]; double y = k.run(c, x); acc += w[c] * y * y; double ax = fabs(x); samplePk = std::max(samplePk, ax); ds[c] += (double)x * x; dp[c] = std::max(dp[c], ax);
                auto &h = hist[c]; memmove(h.data(), h.data() + 1, sizeof(float) * (TP - 1)); h[TP - 1] = x; if (ax > truePk * .7) for (int p = 0; p < 4; p++) { float s = 0; for (int j = 0; j < TP; j++) s += tp[p][j] * h[j]; truePk = std::max(truePk, (double)fabsf(s)); }
            }
            if (++inHop == hop) { hops.push_back(acc / hop); acc = 0; inHop = 0; }
            if (++inDR == drLen) { for (int c = 0; c < ch; c++) { drRms[c].push_back(sqrt(2 * ds[c] / drLen)); drPk[c].push_back(dp[c]); ds[c] = dp[c] = 0; } inDR = 0; }
        }
        for (int i = 0; i < m; i++) { if (sinceSpec++ < 0) continue; float s = 0; for (int c = 0; c < ch; c++) s += low[(size_t)i * ch + c]; fb.push_back(s / ch); if ((int)fb.size() == N) { for (int j = 0; j < N; j++) fx[j] = fb[j] * win[j]; fft.run(fx.data(), false); for (int j = 0; j < N / 2; j++) spec[j] += std::norm(fx[j]); specN++; fb.clear(); sinceSpec = -N * 3; } }
        if (progress && ++blockNo % 8 == 0 && !progress(ctx, dur > 0 ? std::min(1.0, (double)total / fs / dur) : 0)) return false;
    }
    if (inDR > rate / 2) for (int c = 0; c < ch; c++) { drRms[c].push_back(sqrt(2 * ds[c] / inDR)); drPk[c].push_back(dp[c]); }
    std::vector<double> mom, st; for (size_t i = 0; i + 4 <= hops.size(); i++) mom.push_back((hops[i] + hops[i + 1] + hops[i + 2] + hops[i + 3]) / 4);
    for (size_t i = 0; i + 30 <= hops.size(); i++) { double s = 0; for (int j = 0; j < 30; j++) s += hops[i + j]; st.push_back(s / 30); }
    if (mom.empty() && !hops.empty()) mom = hops;
    o->loudness_lufs = gated(mom, -10); double g = gated(st, -20) , thr = -200; { double s = 0; int n = 0; for (double e : st) if (lufs(e) > -70) { s += e; n++; } if (n) thr = lufs(s / n) - 20; (void)g; }
    std::vector<double> l; for (double e : st) if (lufs(e) > -70 && lufs(e) > thr) l.push_back(lufs(e)); std::sort(l.begin(), l.end()); if (l.size() > 1) o->range_lu = l[(size_t)((l.size() - 1) * .95)] - l[(size_t)((l.size() - 1) * .10)];
    o->sample_peak_db = samplePk > 0 ? 20 * log10(samplePk) : -200; truePk = std::max(truePk, samplePk); o->true_peak_db = truePk > 0 ? 20 * log10(truePk) : -200;
    double drs = 0; int drn = 0; for (int c = 0; c < ch; c++) { auto r = drRms[c]; auto p = drPk[c]; if (r.empty()) continue; std::sort(r.rbegin(), r.rend()); std::sort(p.rbegin(), p.rend()); size_t q = std::max<size_t>(1, r.size() / 5); double s = 0; for (size_t i = 0; i < q; i++) s += r[i] * r[i]; double pk = p[std::min<size_t>(1, p.size() - 1)], rm = sqrt(s / q); if (rm > 1e-6) { drs += 20 * log10(pk / rm); drn++; } } o->dynamic_range = drn ? (int)lround(drs / drn) : 0;
    double scale = 4.0 / ((double)N * N); int cut = 0; for (int i = 0; i < 256; i++) { double s = 0; int q = N / 2 / 256; for (int j = 0; j < q; j++) s += spec[i * q + j]; double db = specN && s > 0 ? 10 * log10(s / q / specN * scale) : -160; o->spectrum[i] = (float)std::max(-160.0, db); if (db > -105) cut = i; }
    o->cutoff_hz = (cut + 1) * (rate / 2.0) / 256; o->errors = d->errors; o->seconds = (double)total / fs; if (progress) progress(ctx, 1); return total > 0;
}

extern "C" bool ot_convert(const OTItem *it, const char *dst, const char *format, int rate, int bits, int bitrate, const OTTagEdit *tags, int nt, void *ctx, OTProgressFn progress, char *err, int errlen) {
    AVFormatContext *fc = nullptr; AVCodecContext *ec = nullptr; SwrContext *swr = nullptr; AVFrame *f = nullptr; AVPacket *pk = nullptr; bool ok = false;
    try {
        std::unique_ptr<OTDecoder> d(ot_open_any(it->path, it->io, it->ext, it->subsong, false, false)); if (it->start > 0) d->seek(it->start);
        std::string F = format; const char *mux = F == "wav" ? "wav" : F == "flac" ? "flac" : F == "opus" ? "opus" : "ipod"; AVCodecID id = F == "flac" ? AV_CODEC_ID_FLAC : F == "alac" ? AV_CODEC_ID_ALAC : F == "aac" ? AV_CODEC_ID_AAC : F == "opus" ? AV_CODEC_ID_OPUS : bits > 16 || (!bits && d->info.bits != 16) ? AV_CODEC_ID_PCM_S24LE : AV_CODEC_ID_PCM_S16LE;
        bool lossyOut = F == "aac" || F == "opus"; int inBits = d->info.bits, depth = bits ? bits : (inBits == 16 && !d->info.is_dsd ? 16 : 24);
        int r = rate ? rate : d->info.is_dsd ? 88200 : d->info.sample_rate; if (F == "opus") r = 48000; if (F == "aac") r = std::min(r, r % 44100 == 0 ? 44100 : 48000); if (!lossyOut) r = std::min(r, 384000);
        int ch = lossyOut ? std::min(2, d->info.channels) : std::min(8, d->info.channels);
        const AVCodec *c = avcodec_find_encoder(id); if (!c) throw OTError{"no encoder"}; ec = avcodec_alloc_context3(c); av_channel_layout_default(&ec->ch_layout, ch); ec->sample_rate = r; ec->time_base = {1, r};
        AVSampleFormat sf = AV_SAMPLE_FMT_FLTP; if (F == "flac") sf = depth > 16 ? AV_SAMPLE_FMT_S32 : AV_SAMPLE_FMT_S16; else if (F == "alac") sf = depth > 16 ? AV_SAMPLE_FMT_S32P : AV_SAMPLE_FMT_S16P; else if (F == "wav") sf = id == AV_CODEC_ID_PCM_S24LE ? AV_SAMPLE_FMT_S32 : AV_SAMPLE_FMT_S16;
        ec->sample_fmt = sf; if (depth > 16 && !lossyOut) ec->bits_per_raw_sample = 24; if (lossyOut) ec->bit_rate = bitrate ? bitrate : F == "aac" ? 256000 : 160000; ec->strict_std_compliance = -2; if (F == "flac") ec->compression_level = 8;
        if (avformat_alloc_output_context2(&fc, nullptr, mux, dst) < 0) throw OTError{"output"}; if (fc->oformat->flags & AVFMT_GLOBALHEADER) ec->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
        if (avcodec_open2(ec, c, nullptr) < 0) throw OTError{"encoder"}; AVStream *st = avformat_new_stream(fc, nullptr); avcodec_parameters_from_context(st->codecpar, ec); st->time_base = {1, r};
        if (avio_open(&fc->pb, (std::string("file:") + dst).c_str(), AVIO_FLAG_WRITE) < 0) throw OTError{"cannot write file"}; if (avformat_write_header(fc, nullptr) < 0) throw OTError{"header"};
        AVChannelLayout il{}, ol{}; av_channel_layout_default(&il, d->info.channels); av_channel_layout_default(&ol, ch); swr_alloc_set_opts2(&swr, &ol, sf, r, &il, AV_SAMPLE_FMT_FLT, d->info.sample_rate, 0, nullptr);
        av_opt_set_int(swr, "filter_size", 64, 0); if (depth <= 16 && !lossyOut && inBits != 16) av_opt_set_int(swr, "dither_method", SWR_DITHER_TRIANGULAR_HIGHPASS, 0); if (swr_init(swr) < 0) throw OTError{"resampler"};
        int fs = ec->frame_size > 0 ? ec->frame_size : 4096; f = av_frame_alloc(); pk = av_packet_alloc(); std::vector<float> in((size_t)8192 * d->info.channels); int64_t got = 0, pts = 0, limit = it->end > it->start ? llround((it->end - it->start) * d->info.sample_rate) : INT64_MAX; double dur = it->end > it->start ? it->end - it->start : d->info.duration; bool eof = false; int blocks = 0;
        auto pump = [&](AVFrame *x) { int e = avcodec_send_frame(ec, x); if (e < 0) throw OTError{"encode"}; while ((e = avcodec_receive_packet(ec, pk)) >= 0) { av_packet_rescale_ts(pk, ec->time_base, st->time_base); pk->stream_index = 0; if (av_interleaved_write_frame(fc, pk) < 0) throw OTError{"disk full?"}; } };
        while (true) {
            while (!eof && swr_get_out_samples(swr, 0) < fs) { int n = got < limit ? d->read(in.data(), (int)std::min<int64_t>(8192, limit - got)) : 0; if (n <= 0) { eof = true; swr_convert(swr, nullptr, 0, nullptr, 0); break; } got += n; const uint8_t *p = (const uint8_t *)in.data(); swr_convert(swr, nullptr, 0, &p, n); }
            f->nb_samples = fs; f->format = sf; f->sample_rate = r; av_channel_layout_copy(&f->ch_layout, &ec->ch_layout); if (av_frame_get_buffer(f, 0) < 0) throw OTError{"memory"};
            int n = swr_convert(swr, f->extended_data, fs, nullptr, 0); if (n <= 0) { av_frame_unref(f); if (eof) break; continue; }
            f->nb_samples = n; f->pts = pts; pts += n; pump(f); av_frame_unref(f);
            if (progress && ++blocks % 16 == 0 && !progress(ctx, dur > 0 ? std::min(1.0, (double)got / d->info.sample_rate / dur) : 0)) throw OTError{"cancelled"};
        }
        pump(nullptr); if (av_write_trailer(fc) < 0) throw OTError{"finish"}; ok = true;
        avio_closep(&fc->pb); std::vector<uint8_t> cov = d->cover; bool png = cov.size() > 4 && cov[1] == 'P'; ot_write_tags(dst, tags, nt, cov.empty() ? nullptr : cov.data(), (int)cov.size(), png ? "image/png" : "image/jpeg", false);
        if (progress) progress(ctx, 1);
    } catch (OTError &e) { if (err) snprintf(err, errlen, "%s", e.message.c_str()); } catch (std::exception &e) { if (err) snprintf(err, errlen, "%s", e.what()); }
    if (fc && fc->pb) avio_closep(&fc->pb); av_frame_free(&f); av_packet_free(&pk); swr_free(&swr); avcodec_free_context(&ec); avformat_free_context(fc); if (!ok) remove(dst); return ok;
}

extern "C" bool ot_waveform(const OTItem *it, float *out, int n, void *ctx, OTProgressFn progress) {
    std::unique_ptr<OTDecoder> d; try { d.reset(ot_open_any(it->path, it->io, it->ext, it->subsong, false, false)); } catch (...) { return false; }
    int ch = d->info.channels, fs = d->info.sample_rate; double dur = it->end > it->start ? it->end - it->start : d->info.duration - it->start; if (dur <= 0 || n < 1) return false; if (it->start > 0) d->seek(it->start);
    int64_t total = llround(dur * fs), at = 0; std::vector<double> e(n, 0), c(n, 0); std::vector<float> b((size_t)8192 * ch); int k = 0;
    while (at < total) { int g = d->read(b.data(), (int)std::min<int64_t>(8192, total - at)); if (g <= 0) break; for (int i = 0; i < g; i++) { int q = (int)std::min<int64_t>(n - 1, (at + i) * n / total); double s = 0; for (int j = 0; j < ch; j++) s = std::max(s, (double)fabsf(b[(size_t)i * ch + j])); e[q] += s * s; c[q]++; } at += g; if (progress && ++k % 32 == 0 && !progress(ctx, (double)at / total)) return false; }
    double top = 0; for (int i = 0; i < n; i++) { e[i] = c[i] > 0 ? sqrt(e[i] / c[i]) : 0; top = std::max(top, e[i]); }
    for (int i = 0; i < n; i++) out[i] = top > 1e-6 ? (float)pow(e[i] / top, 0.8) : 0; return at > 0;
}
