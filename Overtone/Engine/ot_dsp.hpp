#pragma once
#include "ot.h"
#include <vector>
#include <atomic>
#include <memory>
#include <cmath>
#include <complex>

// in-place radix-2 FFT, size is a power of two
struct FFT {
    int n; std::vector<std::complex<float>> tw; std::vector<int> rev;
    explicit FFT(int size);
    void run(std::complex<float> *x, bool inverse) const;
};

struct Biquad { double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0; };
Biquad make_biquad(const OTBand &, double rate);

// uniformly partitioned convolution, stereo
struct Convolver {
    static constexpr int B = 512;
    FFT fft{B * 2}; int parts = 0, irch = 1, head = 0, fill = 0;
    std::vector<std::vector<std::complex<float>>> H[2], X[2];
    std::vector<float> in[2], prev[2], out[2]; std::vector<std::complex<float>> acc;
    Convolver(const std::vector<float> &l, const std::vector<float> &r);
    void process(float *lr, int frames);
};

struct DSP {
    void configure(const OTDSPParams &, double rate, int channels);  // realtime safe, no allocation
    void process(float *x, int frames);
    void reset();
    std::atomic<Convolver *> conv{nullptr};
    OTDSPParams p{}; double rate = 48000; int ch = 2;
private:
    int n = 0; Biquad bq[OT_MAX_BANDS]; double z[OT_MAX_BANDS][8][2]{};
    double pre = 1; double cfa = 0, cfg = 0; double cf[2] = {0, 0}; float env = 1;
    double preNow = 1;
};
