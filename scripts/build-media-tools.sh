#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

cache="$PWD/.build/media-tools"
version="8.0.4"
mkdir -p "$cache"
if [[ ! -x "$cache/ffmpeg" || ! -x "$cache/ffprobe" ]]; then
  archive="$cache/ffmpeg-$version.tar.xz"
  if [[ ! -f "$archive" ]]; then
    curl --fail --location --retry 2 "https://ffmpeg.org/releases/ffmpeg-$version.tar.xz" -o "$archive.part"
    mv "$archive.part" "$archive"
  fi
  work="$(mktemp -d "${TMPDIR:-/tmp}/feather-ffmpeg.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  tar -xf "$archive" -C "$work"
  source="$work/ffmpeg-$version"
  (
    cd "$source"
    ./configure --disable-shared --enable-static --disable-autodetect \
      --disable-network --disable-doc --disable-debug --disable-ffplay --disable-avdevice \
      --disable-programs --enable-ffmpeg --enable-ffprobe --disable-encoders \
      --enable-encoder=h264_videotoolbox,aac,webvtt --enable-videotoolbox --enable-audiotoolbox \
      --enable-small --extra-cflags=-mmacosx-version-min=13.0 --extra-ldflags=-mmacosx-version-min=13.0 \
      > "$cache/configure.log" 2>&1
    make -j8 ffmpeg ffprobe > "$cache/make.log" 2>&1
  )
  cp "$source/ffmpeg" "$source/ffprobe" "$cache/"
  cp "$source/COPYING.LGPLv2.1" "$cache/"
  "$cache/ffmpeg" -version > "$cache/build.txt"
fi

if [[ $# -gt 0 ]]; then
  app="$1"
  mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/media-tool-notices"
  cp "$cache/ffmpeg" "$cache/ffprobe" "$app/Contents/Helpers/"
  cp "$cache/COPYING.LGPLv2.1" "$cache/build.txt" "$cache/ffmpeg-$version.tar.xz" "$app/Contents/Resources/media-tool-notices/"
  cp scripts/build-media-tools.sh "$app/Contents/Resources/media-tool-notices/"
fi
