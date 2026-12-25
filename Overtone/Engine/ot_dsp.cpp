#include "ot_dsp.hpp"
#include <algorithm>
#include <cstring>

FFT::FFT(int size) : n(size), tw(size / 2), rev(size) {
    for (int i = 0; i < n / 2; i++) tw[i] = std::polar(1.f, (float)(-2 * M_PI * i / n));
    int bits = 0; while ((1 << bits) < n) bits++;
    for (int i = 0; i < n; i++) { int r = 0; for (int b = 0; b < bits; b++) if (i >> b & 1) r |= 1 << (bits - 1 - b); rev[i] = r; }
}
void FFT::run(std::complex<float> *x, bool inv) const {
    for (int i = 0; i < n; i++) if (rev[i] > i) std::swap(x[i], x[rev[i]]);
    for (int len = 2; len <= n; len <<= 1) {
        int half = len / 2, step = n / len;
        for (int i = 0; i < n; i += len) for (int k = 0; k < half; k++) {
            auto w = tw[k * step]; float wr = w.real(), wi = inv ? -w.imag() : w.imag();
            auto a = x[i + k], b = x[i + k + half];
            std::complex<float> t(b.real() * wr - b.imag() * wi, b.real() * wi + b.imag() * wr);
            x[i + k] = a + t; x[i + k + half] = a - t;
        }
    }
}

Biquad make_biquad(const OTBand &b, double fs) {
    double f = std::clamp((double)b.freq, 5.0, fs * 0.49), q = std::max(0.05, (double)b.q), A = pow(10, b.gain / 40), w = 2 * M_PI * f / fs, c = cos(w), al = sin(w) / (2 * q), s = 2 * sqrt(A) * al;
    double b0, b1, b2, a0, a1, a2;
    switch (b.type) {
        case OT_LOWSHELF: b0 = A * ((A + 1) - (A - 1) * c + s); b1 = 2 * A * ((A - 1) - (A + 1) * c); b2 = A * ((A + 1) - (A - 1) * c - s); a0 = (A + 1) + (A - 1) * c + s; a1 = -2 * ((A - 1) + (A + 1) * c); a2 = (A + 1) + (A - 1) * c - s; break;
        case OT_HIGHSHELF: b0 = A * ((A + 1) + (A - 1) * c + s); b1 = -2 * A * ((A - 1) + (A + 1) * c); b2 = A * ((A + 1) + (A - 1) * c - s); a0 = (A + 1) - (A - 1) * c + s; a1 = 2 * ((A - 1) - (A + 1) * c); a2 = (A + 1) - (A - 1) * c - s; break;
        case OT_LOWPASS: b1 = 1 - c; b0 = b2 = b1 / 2; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al; break;
        case OT_HIGHPASS: b1 = -(1 + c); b0 = b2 = -b1 / 2; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al; break;
        case OT_NOTCH: b0 = 1; b1 = -2 * c; b2 = 1; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al; break;
        default: b0 = 1 + al * A; b1 = -2 * c; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * c; a2 = 1 - al / A;
    }
    return {b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0};
}
extern "C" float ot_eq_response_db(const OTBand *bands, int count, float freq, float fs) {
    double db = 0, w = 2 * M_PI * freq / fs; std::complex<double> z1 = std::polar(1.0, -w), z2 = z1 * z1;
    for (int i = 0; i < count; i++) if (bands[i].on) { auto q = make_biquad(bands[i], fs); db += 20 * log10(std::max(1e-9, std::abs((q.b0 + q.b1 * z1 + q.b2 * z2) / (1.0 + q.a1 * z1 + q.a2 * z2)))); }
    return (float)db;
}

Convolver::Convolver(const std::vector<float> &l, const std::vector<float> &r) {
    const std::vector<float> *ir[2] = {&l, r.empty() ? &l : &r};
    parts = std::max<int>(1, (int)((std::max(ir[0]->size(), ir[1]->size()) + B - 1) / B));
    for (int c = 0; c < 2; c++) {
        in[c].assign(B, 0); prev[c].assign(B, 0); out[c].assign(B, 0);
        for (int p = 0; p < parts; p++) {
            std::vector<std::complex<float>> h(B * 2);
            for (int i = 0; i < B; i++) { size_t k = (size_t)p * B + i; h[i] = k < ir[c]->size() ? (*ir[c])[k] : 0.f; }
            fft.run(h.data(), false); H[c].push_back(std::move(h)); X[c].emplace_back(B * 2);
        }
    }
    acc.resize(B * 2);
}
void Convolver::process(float *x, int frames) {
    for (int i = 0; i < frames; i++) {
        for (int c = 0; c < 2; c++) { float v = x[i * 2 + c]; x[i * 2 + c] = out[c][fill]; in[c][fill] = v; }
        if (++fill < B) continue;
        fill = 0; head = (head + parts - 1) % parts;
        for (int c = 0; c < 2; c++) {
            auto &s = X[c][head];
            for (int k = 0; k < B; k++) { s[k] = prev[c][k]; s[k + B] = in[c][k]; }
            std::swap(prev[c], in[c]); fft.run(s.data(), false);
            std::fill(acc.begin(), acc.end(), std::complex<float>());
            for (int p = 0; p < parts; p++) { auto &a = X[c][(head + p) % parts], &h = H[c][p]; for (int k = 0; k < B * 2; k++) acc[k] += std::complex<float>(a[k].real() * h[k].real() - a[k].imag() * h[k].imag(), a[k].real() * h[k].imag() + a[k].imag() * h[k].real()); }
            fft.run(acc.data(), true);
            for (int k = 0; k < B; k++) out[c][k] = acc[k + B].real() / (B * 2);
        }
    }
}

void DSP::configure(const OTDSPParams &np, double r, int c) {
    bool fresh = r != rate || c != ch; p = np; rate = r; ch = std::min(c, 8);
    n = std::clamp(p.band_count, 0, OT_MAX_BANDS);
    for (int i = 0; i < n; i++) bq[i] = p.bands[i].on ? make_biquad(p.bands[i], rate) : Biquad{};
    pre = pow(10, p.preamp_db / 20);
    double fc = p.crossfeed_hz > 0 ? p.crossfeed_hz : 700; cfa = 1 - exp(-2 * M_PI * fc / rate); cfg = pow(10, -std::max(0.5f, p.crossfeed_db) / 20);
    if (fresh) reset();
}
void DSP::reset() { memset(z, 0, sizeof z); cf[0] = cf[1] = 0; env = 1; }
void DSP::process(float *x, int frames) {
    if (!p.enabled) { preNow = 1; return; }
    if (p.convolver && ch == 2) if (auto c = conv.load(std::memory_order_acquire)) c->process(x, frames);
    double step = (pre - preNow) / std::max(1, frames);
    for (int i = 0; i < frames; i++) { preNow += step; for (int c = 0; c < ch; c++) x[i * ch + c] = (float)(x[i * ch + c] * preNow); }
    for (int b = 0; b < n; b++) {
        if (!p.bands[b].on) continue; const Biquad q = bq[b];
        for (int c = 0; c < ch; c++) {
            double s1 = z[b][c][0], s2 = z[b][c][1];
            for (int i = 0; i < frames; i++) { float &v = x[i * ch + c]; double in = v, o = q.b0 * in + s1; s1 = q.b1 * in - q.a1 * o + s2; s2 = q.b2 * in - q.a2 * o; v = (float)o; }
            if (fabs(s1) < 1e-20) s1 = 0; if (fabs(s2) < 1e-20) s2 = 0; z[b][c][0] = s1; z[b][c][1] = s2;
        }
    }
    if (ch == 2) {
        if (p.crossfeed) { // low-passed opposite channel, level-compensated
            double norm = 1 / (1 + cfg * 0.6);
            for (int i = 0; i < frames; i++) { double l = x[i * 2], r = x[i * 2 + 1]; cf[0] += cfa * (l - cf[0]); cf[1] += cfa * (r - cf[1]); x[i * 2] = (float)((l + cfg * cf[1]) * norm); x[i * 2 + 1] = (float)((r + cfg * cf[0]) * norm); }
        }
        if (p.width != 1.f) for (int i = 0; i < frames; i++) { float m = (x[i * 2] + x[i * 2 + 1]) * .5f, s = (x[i * 2] - x[i * 2 + 1]) * .5f * p.width; x[i * 2] = m + s; x[i * 2 + 1] = m - s; }
        if (p.balance != 0.f) { float gl = p.balance > 0 ? 1 - p.balance : 1, gr = p.balance < 0 ? 1 + p.balance : 1; for (int i = 0; i < frames; i++) { x[i * 2] *= gl; x[i * 2 + 1] *= gr; } }
    }
    if (p.limiter) {
        const float ceil = .985f, rel = (float)(1 - exp(-1 / (0.12 * rate)));
        for (int i = 0; i < frames; i++) {
            float pk = 0; for (int c = 0; c < ch; c++) pk = std::max(pk, fabsf(x[i * ch + c]));
            float want = pk > ceil ? ceil / pk : 1.f; env = want < env ? want : env + (want - env) * rel;
            for (int c = 0; c < ch; c++) x[i * ch + c] *= env;
        }
    }
}
