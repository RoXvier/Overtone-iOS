// Internal decoder interface shared by the engine's C++ files.
#pragma once
#include "ot.h"
#include <string>
#include <vector>
#include <memory>
#include <functional>
#include <cstring>
#include <algorithm>
#include <cmath>

struct OTDecoder {
    OTInfo info{};
    int errors = 0;
    virtual ~OTDecoder() {}
    virtual int read(float *dst, int frames) = 0;
    virtual int readDSD(uint8_t *, int) { return -1; }
    virtual bool seek(double seconds) = 0;
    struct Tag { std::string key, value; };
    struct Chapter { double start, end; std::string title; };
    std::vector<Tag> tags;
    std::vector<Chapter> chapters;
    std::vector<uint8_t> cover;
    void tag(const char *k, const char *v) { if (v && *v) tags.push_back({k, v}); }
};

struct OTError { std::string message; };

// random access over a path or an OTIO
struct ByteSource {
    const OTIO *io; FILE *f = nullptr; int64_t length = 0;
    ByteSource(const char *path, const OTIO *io);
    ~ByteSource();
    int read(int64_t off, void *dst, int n);
    std::vector<uint8_t> all(int64_t cap = 192 << 20);
};

OTDecoder *ot_open_sacd(const char *path, const OTIO *io, int subsong, bool raw_dsd);
bool ot_is_sacd(ByteSource &);
OTDecoder *ot_open_ffmpeg(const char *path, const OTIO *io, const char *ext, int subsong, bool raw_dsd, bool probe_only);
OTDecoder *ot_open_any(const char *path, const OTIO *io, const char *ext, int subsong, bool raw_dsd, bool probe_only);

inline uint8_t ot_reverse_bits(uint8_t b) {
    b = (b & 0xF0) >> 4 | (b & 0x0F) << 4; b = (b & 0xCC) >> 2 | (b & 0x33) << 2; return (b & 0xAA) >> 1 | (b & 0x55) << 1;
}
