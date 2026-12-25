// Overtone engine: one C interface over every decoder, the DSP chain and the playback pipeline.
#ifndef OT_H
#define OT_H
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

// ---- byte sources (nil = open the path directly)
typedef struct OTIO {
    void *ctx;
    int64_t (*size)(void *ctx);                                  // -1 = unknown (live stream)
    int (*read)(void *ctx, int64_t offset, uint8_t *dst, int n); // bytes read, 0 = end, <0 = error
    void (*close)(void *ctx);
} OTIO;

typedef struct OTInfo {
    int sample_rate, channels, bits;   // what the file holds; for DSD the PCM rate it decodes to
    bool is_float, lossless, is_dsd, live;
    int dsd_rate;                      // 2822400 for DSD64, 0 when not DSD
    bool dop_capable;
    int64_t total_frames;              // at sample_rate, 0 = unknown
    double duration;                   // seconds
    int64_t bit_rate;                  // bits per second
    int subsongs, subsong;             // count and current (0-based)
    char codec[64], container[64], backend[24];
} OTInfo;

typedef struct OTDecoder OTDecoder;

void ot_global_init(void);
void ot_set_soundfont(const char *path);
void ot_set_sid_model(int force8580);

OTDecoder *ot_open(const char *path, const OTIO *io, const char *ext, int subsong, bool raw_dsd, char *err, int errlen);
void ot_get_info(OTDecoder *, OTInfo *);
int ot_read(OTDecoder *, float *dst, int frames);                    // interleaved, 0 = end, <0 = error
int ot_read_dsd(OTDecoder *, uint8_t *dst, int bytes_per_channel);   // interleaved bytes, MSB first
bool ot_seek(OTDecoder *, double seconds);
int ot_error_count(OTDecoder *);
void ot_close(OTDecoder *);
// comma separated list of every file extension the engine opens
const char *ot_extensions(void);

// ---- metadata, read without decoding
typedef void (*OTTagFn)(void *ctx, const char *key, const uint8_t *value, int len); // bytes as stored, may not be UTF-8
typedef void (*OTPictureFn)(void *ctx, int type, const uint8_t *data, int len);     // type 3 = front cover
typedef void (*OTChapterFn)(void *ctx, double start, double end, const char *title);
bool ot_probe(const char *path, const OTIO *io, const char *ext, int subsong, OTInfo *info, void *ctx,
              OTTagFn tag, OTPictureFn picture, OTChapterFn chapter, char *err, int errlen);

// ---- tag writing (nil value removes the field)
typedef struct OTTagEdit { const char *key; const char *value; } OTTagEdit;
bool ot_write_tags(const char *path, const OTTagEdit *edits, int count, const uint8_t *cover, int cover_len,
                   const char *cover_mime, bool remove_cover);

// ---- DSP
enum { OT_PEAK = 0, OT_LOWSHELF, OT_HIGHSHELF, OT_LOWPASS, OT_HIGHPASS, OT_NOTCH };
typedef struct OTBand { int type; bool on; float freq, gain, q; } OTBand;
#define OT_MAX_BANDS 32
typedef struct OTDSPParams {
    bool enabled;
    float preamp_db;
    int band_count;
    OTBand bands[OT_MAX_BANDS];
    bool crossfeed; float crossfeed_hz, crossfeed_db;
    float balance;      // -1 left … 1 right
    float width;        // 0 mono … 1 normal … 2 wide
    bool limiter;
    bool convolver;
} OTDSPParams;
float ot_eq_response_db(const OTBand *bands, int count, float freq, float sample_rate);

// ---- player
typedef struct OTItem {
    const char *path; const OTIO *io; const char *ext;
    int subsong;
    double start, end;      // seconds inside the file; end <= start = to the end
    float gain_db;          // loudness match, not applied to DoP
    int serial;             // chosen by the caller, reported back
    bool raw_dsd;
} OTItem;
typedef struct OTVoice OTVoice;
typedef struct OTPlayer OTPlayer;
enum { OT_IDLE = 0, OT_PLAYING, OT_BUFFERING, OT_ENDED };
typedef struct OTStatus {
    int state, serial;
    double position;        // seconds inside the item
    double buffered;        // seconds ready in the ring
    float peak[2], rms[2];
    int underruns, decode_errors;
    bool next_blocked;      // the queued item needs another output format
} OTStatus;

OTVoice *ot_voice_open(const OTItem *, OTInfo *info, char *err, int errlen);
void ot_voice_close(OTVoice *);
void ot_voice_set_output(OTVoice *, int rate, int channels, bool dop); // what it wants; decides whether it can follow gaplessly. PCM asked for as DoP is turned into DSD at 16 x rate

OTPlayer *ot_player_new(void);
void ot_player_free(OTPlayer *);
void ot_player_start(OTPlayer *, OTVoice *, double position);   // takes the voice; output format is the voice's
void ot_player_set_next(OTPlayer *, OTVoice *);                 // takes the voice; NULL clears
void ot_player_stop(OTPlayer *);
void ot_player_pause(OTPlayer *, bool);
void ot_player_seek(OTPlayer *, double position);
void ot_player_set_loop(OTPlayer *, double a, double b);        // b <= a clears
void ot_player_set_speed(OTPlayer *, double);
void ot_player_set_crossfade(OTPlayer *, double seconds);
void ot_player_set_volume(OTPlayer *, float);
void ot_player_set_dsp(OTPlayer *, const OTDSPParams *);
bool ot_player_load_ir(OTPlayer *, const char *path);           // impulse response; NULL clears
void ot_player_status(OTPlayer *, OTStatus *);
void ot_player_render(OTPlayer *, float *dst, int frames);      // realtime safe, interleaved, output channels
int ot_player_channels(OTPlayer *);
int ot_player_tap(OTPlayer *, float *left, float *right, int n); // newest samples played; returns the sample rate

// ---- offline tools
typedef bool (*OTProgressFn)(void *ctx, double done);           // return false to cancel
typedef struct OTScan {
    double loudness_lufs, true_peak_db, range_lu, sample_peak_db;
    int dynamic_range;      // DR as in the TT meter
    double cutoff_hz;
    float spectrum[256];    // average level in dB, 0 … Nyquist
    int errors; double seconds;
} OTScan;
bool ot_scan(const OTItem *, OTScan *out, void *ctx, OTProgressFn progress);
// loudness outline of a whole item, `n` values 0…1
bool ot_waveform(const OTItem *, float *out, int n, void *ctx, OTProgressFn progress);
// format: "flac", "alac", "wav", "aac", "opus"; rate/bits 0 = keep
bool ot_convert(const OTItem *, const char *dst, const char *format, int rate, int bits, int bitrate,
                const OTTagEdit *tags, int tag_count, void *ctx, OTProgressFn progress, char *err, int errlen);

// ---- archives: `name` maps a stored name (raw bytes) to a relative path, or returns false to skip the entry
typedef bool (*OTNameFn)(void *ctx, const char *stored, char *out, int cap);
int ot_extract(const char *file, const char *dest, void *ctx, OTNameFn name, OTProgressFn progress, char *err, int errlen); // files written, -1 = failed

#ifdef __cplusplus
}
#endif
#endif
