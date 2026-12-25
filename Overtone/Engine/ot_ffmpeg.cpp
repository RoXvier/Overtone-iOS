// FFmpeg backend: every ordinary audio format, plus raw DSD for DSF / DFF.
#include "ot_source.hpp"
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
}

namespace {
struct IOState { const OTIO *io; int64_t pos = 0, size = -1; };
int io_read(void *o, uint8_t *buf, int n) {
    auto s = (IOState *)o;
    int r = s->io->read(s->io->ctx, s->pos, buf, n);
    if (r == 0) return AVERROR_EOF;
    if (r < 0) return AVERROR(EIO);
    s->pos += r; return r;
}
int64_t io_seek(void *o, int64_t off, int whence) {
    auto s = (IOState *)o;
    if (whence & AVSEEK_SIZE) return s->size;
    whence &= ~AVSEEK_FORCE;
    if (whence == SEEK_CUR) off += s->pos; else if (whence == SEEK_END) { if (s->size < 0) return -1; off += s->size; }
    if (off < 0) return -1;
    return s->pos = off;
}

struct FF final : OTDecoder {
    AVFormatContext *fmt = nullptr; AVCodecContext *dec = nullptr; AVIOContext *avio = nullptr;
    SwrContext *swr = nullptr; AVPacket *pkt = nullptr; AVFrame *frame = nullptr;
    IOState ios{}; int stream = -1; bool raw = false, planar = false, lsb = false, dst = false;
    std::vector<float> fifo; size_t fifoPos = 0;
    std::vector<uint8_t> dfifo; size_t dPos = 0;
    int64_t startPts = 0; int64_t dropUntil = -1; bool eof = false, flushed = false; int badRun = 0;
    int swrFmt = -1, swrCh = 0, swrRate = 0;

    std::string srcPath, srcExt; bool hasPath = false; int wantSong; bool wantRaw; int64_t skipCount = 0;

    ~FF() override { closeAll(); }
    void closeAll() {
        av_frame_free(&frame); av_packet_free(&pkt); swr_free(&swr); avcodec_free_context(&dec);
        avformat_close_input(&fmt);
        if (avio) { av_freep(&avio->buffer); avio_context_free(&avio); }
    }
    static void check(int r, const char *what) { if (r < 0) { char b[128]; av_strerror(r, b, sizeof b); throw OTError{std::string(what) + ": " + b}; } }

    FF(const char *path, const OTIO *io, const char *ext, int subsong, bool rawDSD, bool) : wantSong(subsong), wantRaw(rawDSD) {
        if (path) { srcPath = path; hasPath = true; } srcExt = ext ? ext : ""; ios.io = io;
        try { open(); if (!info.live && !io && (info.duration <= 0 || fmt->duration_estimation_method == AVFMT_DURATION_FROM_BITRATE)) measure(); }
        catch (...) { closeAll(); throw; }
    }
    // containers without an index only allow guesses: walk the packets once for the true length and a seek table
    void measure() {
        auto st = fmt->streams[stream]; int64_t sum = 0, first = AV_NOPTS_VALUE, last = 0; int64_t n = 0;
        while (av_read_frame(fmt, pkt) >= 0) {
            if (pkt->stream_index == stream) {
                if (pkt->pts != AV_NOPTS_VALUE) { if (first == AV_NOPTS_VALUE) first = pkt->pts; last = std::max(last, pkt->pts + pkt->duration); }
                if (pkt->duration > 0) sum += pkt->duration; n++;
            }
            av_packet_unref(pkt);
        }
        double tb = av_q2d(st->time_base), d = std::max(sum * tb, first != AV_NOPTS_VALUE ? (last - first) * tb : 0.0);
        reopen();
        if (d <= 0 && n > 0) { // no timing at all: decode it through
            std::vector<float> b((size_t)16384 * info.channels); int64_t t = 0; int g; while ((g = read(b.data(), 16384)) > 0) t += g;
            d = (double)t / info.sample_rate; reopen();
        }
        if (d > 0) { double old = info.duration; info.duration = d; info.total_frames = llround(d * info.sample_rate); if (old <= 0 && !info.lossless && info.bit_rate <= 0) info.bit_rate = (int64_t)(avio_size(fmt->pb) * 8 / d); }
        if (info.bit_rate <= 0 && info.duration > 0 && avio_size(fmt->pb) > 0) info.bit_rate = (int64_t)(avio_size(fmt->pb) * 8 / info.duration);
    }
    void reopen() {
        OTInfo keep = info; auto t = std::move(tags); auto c = std::move(chapters); auto v = std::move(cover); int e = errors;
        closeAll(); fmt = nullptr; avio = nullptr; ios.pos = 0; fifo.clear(); fifoPos = 0; dfifo.clear(); dPos = 0; dropUntil = -1; flushed = false; badRun = 0; skipCount = 0;
        open(); double d = keep.duration; info = keep; info.duration = d; tags = std::move(t); chapters = std::move(c); cover = std::move(v); errors = e;
    }
    void open() {
        const OTIO *io = ios.io; const char *path = srcPath.c_str(), *ext = srcExt.c_str(); int subsong = wantSong; bool rawDSD = wantRaw;
        std::string url;
        if (io) {
            ios.size = io->size(io->ctx);
            avio = avio_alloc_context((uint8_t *)av_malloc(1 << 16), 1 << 16, 0, &ios, io_read, nullptr, io_seek);
            avio->seekable = ios.size >= 0 ? AVIO_SEEKABLE_NORMAL : 0;
            fmt = avformat_alloc_context(); fmt->pb = avio; fmt->flags |= AVFMT_FLAG_CUSTOM_IO;
            url = std::string("stream.") + (ext && *ext ? ext : "bin");
        } else url = std::string("file:") + path;
        check(avformat_open_input(&fmt, url.c_str(), nullptr, nullptr), "open");
        if (io) { fmt->probesize = 1 << 20; }
        check(avformat_find_stream_info(fmt, nullptr), "read");
        std::vector<int> audio;
        for (unsigned i = 0; i < fmt->nb_streams; i++) if (fmt->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_AUDIO && fmt->streams[i]->codecpar->codec_id != AV_CODEC_ID_NONE) audio.push_back(i);
        if (audio.empty()) throw OTError{"no audio stream"};
        stream = audio[std::clamp(subsong, 0, (int)audio.size() - 1)];
        for (unsigned i = 0; i < fmt->nb_streams; i++) {
            auto st = fmt->streams[i];
            if ((int)i != stream) st->discard = AVDISCARD_ALL;
            if (st->disposition & AV_DISPOSITION_ATTACHED_PIC && st->attached_pic.size > 0 && cover.empty())
                cover.assign(st->attached_pic.data, st->attached_pic.data + st->attached_pic.size);
        }
        auto st = fmt->streams[stream]; auto cp = st->codecpar;
        const AVCodec *codec = avcodec_find_decoder(cp->codec_id);
        if (!codec) throw OTError{std::string("no decoder for ") + avcodec_get_name(cp->codec_id)};
        dec = avcodec_alloc_context3(codec);
        check(avcodec_parameters_to_context(dec, cp), "decoder");
        dec->pkt_timebase = st->time_base; dec->thread_count = 1; dec->err_recognition = AV_EF_CRCCHECK;
        bool dsd = cp->codec_id == AV_CODEC_ID_DSD_LSBF || cp->codec_id == AV_CODEC_ID_DSD_MSBF || cp->codec_id == AV_CODEC_ID_DSD_LSBF_PLANAR || cp->codec_id == AV_CODEC_ID_DSD_MSBF_PLANAR;
        dst = cp->codec_id == AV_CODEC_ID_DST;
        planar = cp->codec_id == AV_CODEC_ID_DSD_LSBF_PLANAR || cp->codec_id == AV_CODEC_ID_DSD_MSBF_PLANAR;
        lsb = cp->codec_id == AV_CODEC_ID_DSD_LSBF || cp->codec_id == AV_CODEC_ID_DSD_LSBF_PLANAR;
        raw = rawDSD && (dsd || dst);
        if (raw && dst) dec->workaround_bugs = 0x0D5D;
        check(avcodec_open2(dec, codec, nullptr), "decoder");
        pkt = av_packet_alloc(); frame = av_frame_alloc();
        startPts = st->start_time == AV_NOPTS_VALUE ? 0 : st->start_time;

        if (dec->sample_rate <= 0 && dec->ch_layout.nb_channels <= 0) throw OTError{"no audio data"};
        info.sample_rate = dec->sample_rate > 0 ? dec->sample_rate : 44100;
        info.channels = std::max(1, dec->ch_layout.nb_channels);
        info.bits = dec->bits_per_raw_sample ? dec->bits_per_raw_sample : cp->bits_per_raw_sample ? cp->bits_per_raw_sample : 0;
        auto d = avcodec_descriptor_get(cp->codec_id);
        info.lossless = d && (d->props & AV_CODEC_PROP_LOSSLESS) && !(d->props & AV_CODEC_PROP_LOSSY && cp->codec_id != AV_CODEC_ID_WAVPACK);
        std::string cn = avcodec_get_name(cp->codec_id);
        if (cn.rfind("pcm_", 0) == 0) { info.lossless = cn != "pcm_alaw" && cn != "pcm_mulaw"; if (!info.bits) info.bits = av_get_bits_per_sample(cp->codec_id); info.is_float = cn.rfind("pcm_f", 0) == 0; }
        if (info.lossless && !info.bits) info.bits = cp->bits_per_coded_sample > 0 ? cp->bits_per_coded_sample : 16;
        info.is_dsd = dsd || dst;
        if (info.is_dsd) { info.dsd_rate = info.sample_rate * 8; info.bits = 1; info.lossless = true; info.dop_capable = true; }
        double dur = st->duration != AV_NOPTS_VALUE ? st->duration * av_q2d(st->time_base) : fmt->duration != AV_NOPTS_VALUE ? fmt->duration / (double)AV_TIME_BASE : 0;
        info.duration = dur > 0 ? dur : 0;
        info.total_frames = llround(info.duration * info.sample_rate);
        info.live = io && ios.size < 0 && dur <= 0;
        info.bit_rate = cp->bit_rate > 0 && audio.size() + 0 > 0 && !info.lossless ? cp->bit_rate : fmt->bit_rate > 0 ? fmt->bit_rate : cp->bit_rate;
        info.subsongs = (int)audio.size(); info.subsong = std::clamp(subsong, 0, (int)audio.size() - 1);
        const char *profile = avcodec_profile_name(cp->codec_id, cp->profile);
        snprintf(info.codec, sizeof info.codec, "%s%s%s", cn.c_str(), profile ? " " : "", profile ? profile : "");
        snprintf(info.container, sizeof info.container, "%s", fmt->iformat->name);
        snprintf(info.backend, sizeof info.backend, "FFmpeg");
        const AVDictionaryEntry *e = nullptr;
        while ((e = av_dict_iterate(st->metadata, e))) tag(e->key, e->value);
        e = nullptr; while ((e = av_dict_iterate(fmt->metadata, e))) tag(e->key, e->value);
        for (unsigned i = 0; i < fmt->nb_chapters; i++) {
            auto c = fmt->chapters[i]; auto t = av_dict_get(c->metadata, "title", nullptr, 0);
            chapters.push_back({c->start * av_q2d(c->time_base), c->end * av_q2d(c->time_base), t ? t->value : ""});
        }
    }

    void push(AVFrame *f) {
        int ch = f->ch_layout.nb_channels, rate = f->sample_rate;
        if (!swr || swrFmt != f->format || swrCh != ch || swrRate != rate) {
            swr_free(&swr);
            AVChannelLayout out{}; av_channel_layout_default(&out, info.channels);
            const AVChannelLayout *target = ch == info.channels ? &f->ch_layout : &out;
            if (swr_alloc_set_opts2(&swr, target, AV_SAMPLE_FMT_FLT, info.sample_rate, &f->ch_layout, (AVSampleFormat)f->format, rate, 0, nullptr) < 0 || swr_init(swr) < 0) { errors++; return; }
            swrFmt = f->format; swrCh = ch; swrRate = rate;
        }
        int64_t skip = 0;
        if (dropUntil >= 0) {
            if (f->pts != AV_NOPTS_VALUE) {
                int64_t at = av_rescale_q(f->pts - startPts, fmt->streams[stream]->time_base, AVRational{1, info.sample_rate});
                skip = dropUntil - at;
                if (skip >= f->nb_samples) return;
                if (skip < 0) { landed = -skip < info.sample_rate / 20 || at <= 0; skip = 0; } else landed = true;
            }
            dropUntil = -1;
        }
        size_t at = fifo.size(); int cap = (int)av_rescale_rnd(swr_get_delay(swr, rate) + f->nb_samples, info.sample_rate, rate, AV_ROUND_UP) + 16;
        fifo.resize(at + (size_t)cap * info.channels);
        uint8_t *o = (uint8_t *)(fifo.data() + at);
        int n = swr_convert(swr, &o, cap, (const uint8_t **)f->extended_data, f->nb_samples);
        fifo.resize(at + (size_t)std::max(n, 0) * info.channels);
        if (skip > 0 && n > 0) { size_t k = std::min<size_t>((size_t)skip * info.channels, fifo.size() - at); fifo.erase(fifo.begin() + at, fifo.begin() + at + k); }
    }

    // decodes until something is available; false = finished
    bool pump() {
        while (true) {
            int r = avcodec_receive_frame(dec, frame);
            if (r == 0) {
                badRun = 0;
                if (raw && dst) {
                    int n = frame->nb_samples * info.channels; size_t at = dfifo.size(); dfifo.resize(at + n);
                    for (int i = 0; i < n; i++) dfifo[at + i] = frame->data[0][i * 4];
                    dropDSD(frame->pts, frame->nb_samples, at);
                } else push(frame);
                av_frame_unref(frame);
                if (fifoPos < fifo.size() || dPos < dfifo.size()) return true;
                continue;
            }
            if (r == AVERROR_EOF) return false;
            if (r != AVERROR(EAGAIN)) { errors++; if (++badRun > 400) return false; }
            if (flushed) return false;
            r = av_read_frame(fmt, pkt);
            if (r < 0) { if (r != AVERROR_EOF && r != AVERROR(EAGAIN)) errors++; flushed = true; avcodec_send_packet(dec, nullptr); continue; }
            if (pkt->stream_index != stream) { av_packet_unref(pkt); continue; }
            if (raw && !dst) {
                int ch = info.channels, per = pkt->size / ch; size_t at = dfifo.size(); dfifo.resize(at + (size_t)per * ch);
                for (int i = 0; i < per; i++) for (int c = 0; c < ch; c++) {
                    uint8_t b = planar ? pkt->data[(size_t)c * per + i] : pkt->data[i * ch + c];
                    dfifo[at + (size_t)i * ch + c] = lsb ? ot_reverse_bits(b) : b;
                }
                dropDSD(pkt->pts, per, at); av_packet_unref(pkt);
                if (dPos < dfifo.size()) return true;
                continue;
            }
            r = avcodec_send_packet(dec, pkt); av_packet_unref(pkt);
            if (r < 0 && r != AVERROR(EAGAIN)) { errors++; if (++badRun > 400) return false; }
        }
    }
    void dropDSD(int64_t pts, int n, size_t at) {
        if (dropUntil < 0) return;
        if (pts == AV_NOPTS_VALUE) { dropUntil = -1; landed = false; return; }
        int64_t skip = dropUntil - av_rescale_q(pts - startPts, fmt->streams[stream]->time_base, AVRational{1, info.sample_rate});
        if (skip >= n) { dfifo.resize(at); return; }
        if (skip > 0) dfifo.erase(dfifo.begin() + at, dfifo.begin() + at + (size_t)skip * info.channels);
        landed = true; dropUntil = -1;
    }
    int read(float *dst, int frames) override {
        int done = 0, ch = info.channels;
        while (done < frames) {
            size_t have = (fifo.size() - fifoPos) / ch;
            if (!have) { fifo.clear(); fifoPos = 0; if (!pump()) break; continue; }
            int n = (int)std::min<size_t>(have, frames - done);
            memcpy(dst + (size_t)done * ch, fifo.data() + fifoPos, sizeof(float) * n * ch);
            fifoPos += (size_t)n * ch; done += n;
        }
        return done;
    }
    int readDSD(uint8_t *dst, int bytes) override {
        if (!raw) return -1;
        int done = 0, ch = info.channels;
        while (done < bytes) {
            size_t have = (dfifo.size() - dPos) / ch;
            if (!have) { dfifo.clear(); dPos = 0; if (!pump()) break; continue; }
            int n = (int)std::min<size_t>(have, bytes - done);
            memcpy(dst + (size_t)done * ch, dfifo.data() + dPos, (size_t)n * ch);
            dPos += (size_t)n * ch; done += n;
        }
        return done;
    }
    bool seek(double t) override {
        if (info.live) return false;
        t = std::max(0.0, t);
        auto st = fmt->streams[stream]; int64_t target = llround(t * info.sample_rate);
        double pre = info.lossless ? 0 : 0.25;
        int64_t ts = startPts + llround(std::max(0.0, t - pre) / av_q2d(st->time_base));
        int r = noIndex ? -1 : av_seek_frame(fmt, stream, ts, AVSEEK_FLAG_BACKWARD);
        if (r >= 0) {
            avcodec_flush_buffers(dec); swr_free(&swr); fifo.clear(); fifoPos = 0; dfifo.clear(); dPos = 0; flushed = false; badRun = 0; skipCount = 0; dropUntil = target;
            landed = false; int e = errors; bool got = pump(); errors = e;
            if (got || (info.duration > 0 && t > info.duration - 0.2)) { if (landed || !got) return true; }
        }
        // no usable time stamps: start over and count samples
        noIndex = true; try { reopen(); } catch (...) { return false; }
        skipCount = target; std::vector<float> b; std::vector<uint8_t> q; int ch = info.channels;
        while (skipCount > 0) {
            int k = (int)std::min<int64_t>(skipCount, 8192), g; if (raw) { q.resize((size_t)k * ch); g = readDSD(q.data(), k); } else { b.resize((size_t)k * ch); g = read(b.data(), k); }
            if (g <= 0) break; skipCount -= g;
        }
        return true;
    }
    bool noIndex = false, landed = true;
};
}

OTDecoder *ot_open_ffmpeg(const char *path, const OTIO *io, const char *ext, int subsong, bool raw, bool probe) { return new FF(path, io, ext, subsong, raw, probe); }
