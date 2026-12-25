#!/bin/bash
# usage: build-all.sh <iphoneos|iphonesimulator>   -> Native/out/<sdk>/{lib,include}
set -euo pipefail
cd "$(dirname "$0")"; T=$1; OUT=$PWD/out/$T; S=$PWD/.src
./fetch.sh "$S"
./build-ffmpeg.sh "$S/ffmpeg" "$OUT" "$T"
cmake -S . -B "$OUT/b" -DSRC="$S" -DFF="$OUT" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$T" -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY > "$OUT/cmake.log" 2>&1 || { tail -40 "$OUT/cmake.log"; exit 1; }
cmake --build "$OUT/b" -j"$(getconf _NPROCESSORS_ONLN)" > "$OUT/make.log" 2>&1 || { grep -n "error" "$OUT/make.log" | head -30; tail -20 "$OUT/make.log"; exit 1; }
find "$OUT/b" -name '*.a' -exec cp {} "$OUT/lib/" \;
I=$OUT/include
mkdir -p "$I/libopenmpt" "$I/taglib" "$I/sidplayfp" "$I/residfp"
cp "$S"/openmpt/libopenmpt/libopenmpt*.h "$I/libopenmpt/"
cp "$S"/gme/gme/gme.h "$I/"
cp "$S"/vgmstream/src/libvgmstream*.h "$I/"
cp "$S"/taglib/taglib/*.h "$S"/taglib/taglib/*.tcc "$OUT"/b/taglib/*.h "$I/taglib/" 2>/dev/null || true
for d in toolkit mpeg mpeg/id3v1 mpeg/id3v2 mpeg/id3v2/frames ogg flac ape mp4 asf riff riff/wav riff/aiff dsf dsdiff wavpack trueaudio mpc ogg/vorbis ogg/opus ogg/speex ogg/flac matroska; do [ -d "$S/taglib/taglib/$d" ] && cp "$S"/taglib/taglib/$d/*.h "$S"/taglib/taglib/$d/*.tcc "$I/taglib/" 2>/dev/null || true; done
cp "$S"/sid/src/sidplayfp/*.h "$OUT"/b/gen/sidplayfp/sidversion.h "$I/sidplayfp/"
cp "$S"/sid/src/builders/residfp-builder/residfp.h "$I/sidplayfp/residfp-builder.h"
rm -rf "$OUT/b" "$OUT/cmake.log" "$OUT/make.log"
du -sh "$OUT/lib"
