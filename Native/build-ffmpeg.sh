#!/bin/bash
# Audio-only FFmpeg. usage: build-ffmpeg.sh <src> <prefix> <linux|iphoneos|iphonesimulator>
set -euo pipefail
SRC=$(cd "$1" && pwd); mkdir -p "$2"; PREFIX=$(cd "$2" && pwd); T=$3
B=$PREFIX/build-ffmpeg; rm -rf "$B"; mkdir -p "$B"; cd "$B"
# let the DST decoder hand back the raw 1-bit stream (needed for DoP); switched on per decoder by the engine
python3 - "$SRC/libavcodec/dstdec.c" <<'P'
import sys
p=sys.argv[1]; t=open(p).read()
if '0x0D5D' not in t:
    a='memcpy(frame->data[0], avpkt->data + 1, FFMIN(avpkt->size - 1, frame->nb_samples * channels));'
    assert a in t and '\ndsd:\n' in t
    # stored (uncompressed) frames must use the same 4-byte spacing as decoded ones
    t=t.replace(a,'memset(frame->data[0], 0, (size_t)frame->nb_samples * channels * 4); for (i = 0; i < FFMIN(avpkt->size - 1, frame->nb_samples * channels); i++) frame->data[0][i * 4] = avpkt->data[1 + i];')
    t=t.replace('\ndsd:\n','\ndsd:\n    if (avctx->workaround_bugs == 0x0D5D) { *got_frame_ptr = 1; return avpkt->size; }\n')
    open(p,'w').write(t)
P
grep -q 0x0D5D "$SRC/libavcodec/dstdec.c"
# every audio decoder FFmpeg knows, read from its own table; decoders that need outside libraries are skipped
DEC=$(python3 - "$SRC" <<'P'
import re,sys
t=open(sys.argv[1]+'/libavcodec/allcodecs.c').read(); d=open(sys.argv[1]+'/libavcodec/codec_desc.c').read()
section=set(re.findall(r'extern const FFCodec ff_(\w+)_decoder;',t[t.index('/* audio codecs */'):t.index('/* subtitles */')]))
audio=set(re.findall(r'\.type\s*=\s*AVMEDIA_TYPE_AUDIO,\s*\.name\s*=\s*"(\w+)"',d))
names=[n for n in re.findall(r'extern const FFCodec ff_(\w+)_decoder;',t) if n in section or n in audio]
print(','.join(n for n in names if not re.search(r'_at$|_mediacodec|^lib|_fixed$|^anull$',n)))
P
)
FLAGS=(--prefix="$PREFIX" --enable-static --disable-shared --enable-pic --enable-small --disable-debug
 --disable-programs --disable-doc --disable-avdevice --disable-swscale --disable-network --disable-autodetect --enable-zlib
 --disable-everything
 --enable-decoder="$DEC" --enable-demuxers --enable-parsers
 --enable-encoder=flac,alac,aac,opus,wavpack,tta,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_s16be,pcm_s24be
 --enable-muxer=flac,ipod,wav,w64,aiff,caf,ogg,opus,wv,tta,matroska_audio
 --enable-bsf=aac_adtstoasc
 --enable-protocol=file,data
 --enable-filter=atempo,aresample,aformat,anull,abuffer,abuffersink)
case $T in
 linux) ;;
 iphoneos|iphonesimulator)
  SDK=$(xcrun --sdk $T --show-sdk-path); MIN=26.0
  TGT=arm64-apple-ios$MIN; [ $T = iphonesimulator ] && TGT=$TGT-simulator
  FLAGS+=(--enable-cross-compile --target-os=darwin --arch=arm64 --cc="$(xcrun --sdk $T -f clang)" --sysroot="$SDK"
   --extra-cflags="-target $TGT -O2" --extra-ldflags="-target $TGT") ;;
esac
"$SRC/configure" "${FLAGS[@]}" > configure.log 2>&1 || { tail -40 configure.log ffbuild/config.log; exit 1; }
make -j"$(getconf _NPROCESSORS_ONLN)" > make.log 2>&1 || { grep -n -i error make.log | head -20; tail -20 make.log; exit 1; }
make install > /dev/null
cd "$PREFIX"; rm -rf "$B" share
ls -la lib/*.a
