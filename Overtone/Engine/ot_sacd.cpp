// SACD disc images: reads the Scarlet Book tables, joins the audio packets and hands DST frames to FFmpeg's decoder.
#include "ot_source.hpp"
extern "C" {
#include <libavcodec/avcodec.h>
}
namespace {
constexpr int SEC = 2048;
uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }
uint16_t be16(const uint8_t *p) { return p[0] << 8 | p[1]; }

struct Image {
    ByteSource src; int stride = SEC, head = 0;
    Image(const char *p, const OTIO *io) : src(p, io) {}
    bool detect() {
        char id[8];
        for (int st : {2048, 2064}) for (int h : {0, 12}) { if (st == 2048 && h) continue;
            if (src.read((int64_t)510 * st + h, id, 8) == 8 && !memcmp(id, "SACDMTOC", 8)) { stride = st; head = h; return true; } }
        return false;
    }
    bool sectors(uint32_t lsn, int n, uint8_t *dst) {
        if (stride == SEC) return src.read((int64_t)lsn * SEC, dst, n * SEC) == n * SEC;
        for (int i = 0; i < n; i++) if (src.read((int64_t)(lsn + i) * stride + head, dst + i * SEC, SEC) != SEC) return false;
        return true;
    }
};
struct Track { uint32_t start = 0, length = 0; double t0 = 0, dur = 0; std::vector<OTDecoder::Tag> text; };
struct Area { bool multi = false; int channels = 2, format = 0; uint32_t first = 0, last = 0; std::vector<Track> tracks; };

struct SACD final : OTDecoder {
    Image img; std::vector<Area> areas; Area *area = nullptr; Track *trk = nullptr;
    bool raw; bool dstCoded = false; AVCodecContext *dec = nullptr; AVPacket *pkt = nullptr; AVFrame *frame = nullptr;
    uint32_t lsn = 0, endLsn = 0; std::vector<uint8_t> acc; bool open = false, done = false;
    std::vector<uint8_t> ready; size_t rPos = 0;        // raw interleaved DSD bytes
    std::vector<float> pcm; size_t pPos = 0; int64_t dropBytes = 0;
    std::vector<std::vector<uint8_t>> queue; size_t qPos = 0;
    int64_t bytePos = 0, byteEnd = 0;

    static double msf(const uint8_t *p) { return p[0] * 60 + p[1] + p[2] / 75.0; }

    void readArea(uint32_t toc, int size, bool multi) {
        if (!toc || !size) return;
        std::vector<uint8_t> b((size_t)size * SEC);
        if (!img.sectors(toc, size, b.data())) return;
        if (memcmp(b.data(), multi ? "MULCHTOC" : "TWOCHTOC", 8)) return;
        Area a; a.multi = multi; a.format = b[21] & 0x0F; a.channels = b[32] ? b[32] : 2;
        int n = b[69]; a.first = be32(&b[72]); a.last = be32(&b[76]); a.tracks.resize(n);
        for (int s = 1; s < size; s++) {
            const uint8_t *p = &b[(size_t)s * SEC];
            if (!memcmp(p, "SACDTRL1", 8)) for (int i = 0; i < n; i++) { a.tracks[i].start = be32(p + 8 + i * 4); a.tracks[i].length = be32(p + 8 + 255 * 4 + i * 4); }
            else if (!memcmp(p, "SACDTRL2", 8)) for (int i = 0; i < n; i++) { a.tracks[i].t0 = msf(p + 8 + i * 4); a.tracks[i].dur = msf(p + 8 + 255 * 4 + i * 4); }
            else if (!memcmp(p, "SACDTTxt", 8)) {
                size_t limit = b.size() - (size_t)s * SEC;
                for (int i = 0; i < n; i++) {
                    size_t at = be16(p + 8 + i * 2); if (!at || at + 4 >= limit) continue;
                    int count = p[at]; at += 4;
                    for (int k = 0; k < count && at + 2 < limit; k++) {
                        int type = p[at]; at += 2; size_t e = at; while (e < limit && p[e]) e++;
                        static const char *names[] = {nullptr, "title", "artist", "lyricist", "composer", "arranger", "comment", "comment"};
                        if (type >= 1 && type <= 7 && e > at) a.tracks[i].text.push_back({names[type], std::string((const char *)p + at, e - at)});
                        at = e; while (at < limit && !p[at]) at++;
                    }
                }
                // the text block may run over several sectors, all covered by `limit`
            }
        }
        areas.push_back(std::move(a));
    }

    SACD(const char *path, const OTIO *io, int subsong, bool rawDSD) : img(path, io), raw(rawDSD) {
        if (!img.detect()) throw OTError{"not a SACD image"};
        uint8_t m[SEC]; if (!img.sectors(510, 1, m)) throw OTError{"unreadable"};
        readArea(be32(m + 64), be16(m + 84), false);
        readArea(be32(m + 72), be16(m + 86), true);
        if (areas.empty()) throw OTError{"no audio area"};
        int total = 0; for (auto &a : areas) total += (int)a.tracks.size();
        if (!total) throw OTError{"no tracks"};
        info.subsongs = total; info.subsong = std::clamp(subsong, 0, total - 1);
        int k = info.subsong, no = 0, of = 0;
        for (auto &a : areas) { if (k < (int)a.tracks.size()) { area = &a; trk = &a.tracks[k]; no = k + 1; of = (int)a.tracks.size(); break; } k -= (int)a.tracks.size(); }
        dstCoded = area->format == 0;
        info.sample_rate = 352800; info.dsd_rate = 2822400; info.channels = area->channels; info.bits = 1;
        info.is_dsd = info.lossless = info.dop_capable = true;
        info.duration = trk->dur; info.total_frames = llround(trk->dur * info.sample_rate);
        info.bit_rate = (int64_t)info.dsd_rate * info.channels;
        snprintf(info.codec, sizeof info.codec, "%s", dstCoded ? "dst" : "dsd"); snprintf(info.container, sizeof info.container, "sacd-iso"); snprintf(info.backend, sizeof info.backend, "Overtone");
        uint8_t t[SEC];
        if (img.sectors(511, 1, t) && !memcmp(t, "SACDText", 8)) {
            auto str = [&](int off) { int p = be16(t + off); return p && p < SEC ? std::string((const char *)t + p, strnlen((const char *)t + p, SEC - p)) : std::string(); };
            std::string album = str(16), artist = str(18); if (album.empty()) album = str(32); if (artist.empty()) artist = str(34);
            tag("album", album.c_str()); tag("album_artist", artist.c_str()); tag("copyright", str(22).c_str());
        }
        for (auto &x : trk->text) tag(x.key.c_str(), x.value.c_str());
        char s[32]; snprintf(s, sizeof s, "%d/%d", no, of); tag("track", s);
        if (int y = be16(m + 120)) { snprintf(s, sizeof s, "%04d", y); tag("date", s); }
        tag("sacd_area", area->multi ? "multichannel" : "stereo"); char ch[8]; snprintf(ch, 8, "%d", (int)std::count_if(areas.begin(), areas.end(), [](Area &a) { return a.multi; })); tag("sacd_has_multichannel", ch);

        const AVCodec *c = avcodec_find_decoder(dstCoded ? AV_CODEC_ID_DST : AV_CODEC_ID_DSD_MSBF);
        dec = avcodec_alloc_context3(c); dec->sample_rate = 352800; av_channel_layout_default(&dec->ch_layout, info.channels);
        if (dstCoded && raw) dec->workaround_bugs = 0x0D5D;
        if (!c || avcodec_open2(dec, c, nullptr) < 0) throw OTError{"DSD decoder"};
        pkt = av_packet_alloc(); frame = av_frame_alloc();
        rewind(0);
    }
    ~SACD() override { av_frame_free(&frame); av_packet_free(&pkt); avcodec_free_context(&dec); }

    int frameBytes() const { return 4704 * info.channels; } // one 1/75 s frame of raw DSD

    void rewind(double t) {
        t = std::clamp(t, 0.0, std::max(0.0, trk->dur));
        uint32_t len = trk->length ? trk->length : area->last - trk->start + 1;
        endLsn = trk->start + len;
        int f = (int)floor(t * 75), total = std::max(1, (int)llround(trk->dur * 75));
        // sectors are laid out at a nearly constant rate; land early and drop by time code
        double guess = (double)f / total; uint32_t back = 24;
        uint32_t off = (uint32_t)(guess * len); lsn = trk->start + (off > back ? off - back : 0);
        wantFrame = (int)llround(trk->t0 * 75) + f; sync = true; tries = 0;
        acc.clear(); open = false; done = false; ready.clear(); rPos = 0; pcm.clear(); pPos = 0; queue.clear(); qPos = 0; codes.clear();
        bytePos = llround(t * 352800); byteEnd = llround(trk->dur * 352800);
        dropBytes = bytePos - (int64_t)f * 4704;
        avcodec_flush_buffers(dec);
    }
    int wantFrame = 0, tries = 0; bool sync = false; std::vector<int> codes;

    // fills `queue` with complete frames
    bool nextFrames() {
        queue.clear(); qPos = 0; codes.clear();
        uint8_t s[SEC];
        while (queue.empty()) {
            if (lsn >= endLsn + 2) { if (open && !acc.empty()) { queue.push_back(std::move(acc)); acc.clear(); codes.push_back(curCode); open = false; return true; } return false; }
            if (!img.sectors(lsn++, 1, s)) return false;
            int packets = s[0] >> 5, frames = (s[0] >> 2) & 7; bool isDst = s[0] & 1; const uint8_t *p = s + 1;
            struct P { bool start; int type, len; } pk[8]; int np = 0;
            for (int i = 0; i < packets; i++, p += 2) { uint16_t v = be16(p); pk[np++] = {(v & 0x8000) != 0, (v >> 11) & 7, v & 0x7FF}; }
            int tc[8]; for (int i = 0; i < frames; i++, p += isDst ? 4 : 3) tc[i] = (p[0] * 60 + p[1]) * 75 + p[2];
            int fi = 0;
            for (int i = 0; i < np; i++) {
                if (p + pk[i].len > s + SEC) break;
                if (pk[i].type == 2) {
                    if (pk[i].start) {
                        if (open && !acc.empty()) { queue.push_back(std::move(acc)); acc.clear(); codes.push_back(curCode); }
                        open = true; curCode = fi < frames ? tc[fi++] : curCode + 1;
                    }
                    if (open) acc.insert(acc.end(), p, p + pk[i].len);
                }
                p += pk[i].len;
            }
        }
        return true;
    }
    int curCode = 0;

    bool pump() {
        while (!done) {
            if (qPos >= queue.size() && !nextFrames()) { done = true; return false; }
            if (qPos >= queue.size()) continue;
            int code = codes[qPos]; auto &f = queue[qPos++];
            if (sync) {
                if (code < wantFrame) continue;
                if (code > wantFrame && tries < 6) { // landed too late: step back
                    uint32_t step = (uint32_t)(code - wantFrame + 2) * 8u * (1u << tries); tries++;
                    lsn = lsn > trk->start + step + 32 ? lsn - step - 32 : trk->start; queue.clear(); qPos = 0; acc.clear(); open = false; continue;
                }
                sync = false;
            }
            if (!dstCoded && raw) { ready.insert(ready.end(), f.begin(), f.end()); trimRaw(); if (rPos < ready.size()) return true; continue; }
            av_packet_unref(pkt);
            if (av_new_packet(pkt, (int)f.size()) < 0) return false;
            memcpy(pkt->data, f.data(), f.size());
            if (avcodec_send_packet(dec, pkt) < 0) { errors++; silence(); return true; }
            bool got = false;
            while (avcodec_receive_frame(dec, frame) == 0) {
                got = true; int n = frame->nb_samples, ch = info.channels;
                if (raw) { size_t at = ready.size(); ready.resize(at + (size_t)n * ch); for (int i = 0; i < n * ch; i++) ready[at + i] = frame->data[0][i * 4]; trimRaw(); }
                else {
                    size_t at = pcm.size(); pcm.resize(at + (size_t)n * ch);
                    if (av_sample_fmt_is_planar((AVSampleFormat)frame->format)) { for (int c = 0; c < ch; c++) { auto src = (const float *)frame->extended_data[c]; for (int i = 0; i < n; i++) pcm[at + (size_t)i * ch + c] = src[i]; } }
                    else memcpy(&pcm[at], frame->data[0], sizeof(float) * n * ch);
                    if (dropBytes > 0) { size_t k = std::min<size_t>((size_t)dropBytes, n); pcm.erase(pcm.begin() + at, pcm.begin() + at + k * ch); dropBytes -= k; }
                }
                av_frame_unref(frame);
            }
            if (!got) { errors++; silence(); }
            if (rPos < ready.size() || pPos < pcm.size()) return true;
        }
        return false;
    }
    void silence() { if (raw) ready.insert(ready.end(), frameBytes(), 0x69); else pcm.insert(pcm.end(), frameBytes(), 0.f); }
    void trimRaw() { if (dropBytes > 0) { size_t k = std::min<size_t>((size_t)dropBytes * info.channels, ready.size() - rPos); rPos += k; dropBytes -= k / info.channels; } }

    int read(float *dst, int frames) override {
        int n = 0, ch = info.channels; frames = (int)std::min<int64_t>(frames, byteEnd - bytePos);
        while (n < frames) {
            size_t have = (pcm.size() - pPos) / ch;
            if (!have) { pcm.clear(); pPos = 0; if (!pump()) break; continue; }
            int k = (int)std::min<size_t>(have, frames - n); memcpy(dst + (size_t)n * ch, &pcm[pPos], sizeof(float) * k * ch); pPos += (size_t)k * ch; n += k;
        }
        if (n > 0) bytePos += n;
        return std::max(n, 0);
    }
    int readDSD(uint8_t *dst, int bytes) override {
        if (!raw) return -1;
        int n = 0, ch = info.channels; bytes = (int)std::min<int64_t>(bytes, byteEnd - bytePos);
        while (n < bytes) {
            size_t have = (ready.size() - rPos) / ch;
            if (!have) { ready.clear(); rPos = 0; if (!pump()) break; continue; }
            int k = (int)std::min<size_t>(have, bytes - n); memcpy(dst + (size_t)n * ch, &ready[rPos], (size_t)k * ch); rPos += (size_t)k * ch; n += k;
        }
        if (n > 0) bytePos += n;
        return std::max(n, 0);
    }
    bool seek(double t) override { rewind(t); return true; }
};
}
bool ot_is_sacd(ByteSource &b) { char id[8]; for (int64_t o : {(int64_t)510 * 2048, (int64_t)510 * 2064, (int64_t)510 * 2064 + 12}) if (b.read(o, id, 8) == 8 && !memcmp(id, "SACDMTOC", 8)) return true; return false; }
OTDecoder *ot_open_sacd(const char *path, const OTIO *io, int subsong, bool raw) { return new SACD(path, io, subsong, raw); }
