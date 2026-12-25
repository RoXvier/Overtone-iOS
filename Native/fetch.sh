#!/bin/bash
# Clones the pinned third-party sources into $1.
set -euo pipefail
cd "$(dirname "$0")"; source versions.env
S=${1:?source dir}; mkdir -p "$S"
get() { [ -d "$S/$1" ] || git -c advice.detachedHead=false clone -q --depth 1 -b "$3" --recurse-submodules --shallow-submodules "https://github.com/$2" "$S/$1"; }
get ffmpeg FFmpeg/FFmpeg "$FFMPEG_TAG"
get openmpt OpenMPT/openmpt "$OPENMPT_TAG"
get gme libgme/game-music-emu "$GME_TAG"
get taglib taglib/taglib "$TAGLIB_TAG"
get sid libsidplayfp/libsidplayfp "$SIDPLAYFP_TAG"
get residfp libsidplayfp/libresidfp "$RESIDFP_TAG"
get vgmstream vgmstream/vgmstream "$VGMSTREAM_TAG"
