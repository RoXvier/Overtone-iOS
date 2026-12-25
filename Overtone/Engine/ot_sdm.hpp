// PCM to one-bit DSD: 8x interpolation, then a 7th order noise shaper with its zeros spread over the audible band.
#pragma once
#include <vector>
#include <cmath>
#include <cstdint>
#include <cstring>

struct Modulator {
    static constexpr int phases = 8, taps = 12, chMax = 2;
    // {b1, b2, a1, a2}: noise transfer function (1 + b1 z + b2 z²) / (1 + a1 z + a2 z²) per section, peak gain 1.45
    static constexpr double k[4][4] = {{-1.0, 0.0, -0.84678181430443178, 0.0}, {-1.9996031224491118, 1.0, -1.7176292500080022, 0.74143865487038951}, {-1.9986752031175448, 1.0, -1.7888536592795927, 0.81365036148593473}, {-1.9978298270843173, 1.0, -1.90287611043067, 0.92925336717335627}};
    struct Channel { float hist[taps] = {}; double s1[4] = {}, s2[4] = {}; double dither = 0; } c[chMax];
    uint32_t seed = 0x1234567; int resets = 0;

    static const float *table() { // Kaiser window, > 100 dB down before the first image of a 352.8 kHz source
        static const std::vector<float> t = [] {
            const int n = phases * taps; std::vector<double> h(n); double beta = 10.5, sum = 0; auto bessel = [](double x) { double s = 1, u = 1; for (int i = 1; i < 40; i++) { u *= x / (2 * i) * (x / (2 * i)); s += u; } return s; };
            for (int i = 0; i < n; i++) { double x = i - (n - 1) / 2.0, w = 2 * x / (n - 1); double fc = 0.5 / phases * 1.0; h[i] = (x == 0 ? 2 * fc : sin(2 * M_PI * fc * x) / (M_PI * x)) * bessel(beta * sqrt(std::max(0.0, 1 - w * w))) / bessel(beta); sum += h[i]; }
            std::vector<float> o(n); for (int p = 0; p < phases; p++) for (int j = 0; j < taps; j++) o[p * taps + j] = (float)(h[p + (taps - 1 - j) * phases] * phases / sum); return o;
        }();
        return t.data();
    }
    /// One PCM sample in (full scale ±1), eight bits out, first bit in the top place. Full scale becomes 50 % modulation, the 0 dB of an SACD.
    uint8_t step(int ch, float x) {
        Channel &q = c[ch]; const float *h = table(); memmove(q.hist, q.hist + 1, sizeof(float) * (taps - 1)); q.hist[taps - 1] = x; uint8_t out = 0;
        for (int p = 0; p < phases; p++) {
            float s = 0; for (int j = 0; j < taps; j++) s += q.hist[j] * h[p * taps + j];
            double u = s * 0.5; if (u > 0.55) u = 0.55; else if (u < -0.55) u = -0.55;
            double y = u + q.s1[0] + q.s1[1] + q.s1[2] + q.s1[3];
            seed = seed * 1664525u + 1013904223u; double d = (int32_t)seed * (0.02 / 2147483648.0); // breaks up idle tones
            double v = y + d >= 0 ? 1 : -1, e = v - y; // the error the loop pushes out of the audible band
            if (std::fabs(y) > 12) { memset(q.s1, 0, sizeof q.s1); memset(q.s2, 0, sizeof q.s2); e = 0; resets++; }
            double in = e; for (int i = 0; i < 4; i++) { double o = in + q.s1[i]; q.s1[i] = k[i][0] * in - k[i][2] * o + q.s2[i]; q.s2[i] = k[i][1] * in - k[i][3] * o; in = o; }
            out = (uint8_t)(out << 1 | (v > 0));
        }
        return out;
    }
};
