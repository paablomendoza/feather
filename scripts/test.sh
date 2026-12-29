#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" == "--skip-build" ]]; then shift; else bash scripts/build.sh; fi
test_work="$(mktemp -d "${TMPDIR:-/tmp}/feather-tests.XXXXXX")"
trap 'rm -rf "$test_work"' EXIT
mkdir -p "$test_work/Sources" "$test_work/Tests"
cp Sources/*.swift Sources/LibVLC.h "$test_work/Sources/"
cp Tests/*.swift "$test_work/Tests/"
swift_sources=()
for file in "$test_work"/Sources/*.swift; do
  if [[ "$(basename "$file")" != "main.swift" ]]; then swift_sources+=("$file"); fi
done

fixtures="$PWD/.build/fixtures"
mkdir -p "$fixtures"
ffmpeg -hide_banner -loglevel error -f lavfi -i anullsrc=r=48000:cl=stereo -t 8 -c:a pcm_s16le -y "$fixtures/silence.wav"
for format in mp3 flac ogg; do
  ffmpeg -hide_banner -loglevel error -i "$fixtures/silence.wav" -y "$fixtures/silence.$format"
done
ffmpeg -hide_banner -loglevel error -f lavfi -i color=c=0x14281c:s=640x360:r=24:d=8 \
  -i "$fixtures/silence.wav" -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest -y "$fixtures/video.mp4"
ffmpeg -hide_banner -loglevel error -i "$fixtures/video.mp4" -c copy -y "$fixtures/video.mkv"
ffmpeg -hide_banner -loglevel error -i "$fixtures/video.mp4" -an -c:v libvpx -y "$fixtures/video.webm"
ffmpeg -hide_banner -loglevel error -i "$fixtures/video.mp4" -an -c:v mpeg4 -y "$fixtures/video.avi"
printf 'Not a media file.' > "$fixtures/invalid.bin"
cp "$fixtures/invalid.bin" "$fixtures/invalid.mp4"
for name in image.png image.jpg image.gif document.pdf; do
  cp "$fixtures/invalid.bin" "$fixtures/$name"
done
cat > "$fixtures/captions.srt" <<'SRT'
1
00:00:00,000 --> 00:00:08,000
feather subtitle test
SRT
ffmpeg -hide_banner -loglevel error -i "$fixtures/video.mp4" -i "$fixtures/captions.srt" \
  -c:v copy -c:a copy -c:s mov_text -disposition:s:0 default -y "$fixtures/embedded.mp4"
ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc2=s=320x180:r=24000/1001:d=66 \
  -f lavfi -i sine=frequency=440:sample_rate=44100:duration=66 -c:v libx264 -preset ultrafast \
  -g 48 -bf 2 -pix_fmt yuv420p -c:a aac -y "$fixtures/fractional.mp4"
ffmpeg -hide_banner -loglevel error -i "$fixtures/fractional.mp4" -c:v copy -ac 6 -ar 48000 -c:a ac3 -y "$fixtures/surround.mkv"

vlc_root="${VLC_APP:-/Applications/VLC.app}/Contents/MacOS"
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache \
  -import-objc-header "$test_work/Sources/LibVLC.h" -I "$vlc_root/include" \
  -L "$vlc_root/lib" -lvlc -Xlinker -rpath -Xlinker "$PWD/dist/feather.app/Contents/MacOS/lib" \
  "${swift_sources[@]}" "$test_work"/Tests/*.swift \
  -o .build/FeatherTests
.build/FeatherTests "$fixtures" "$PWD/dist/feather.app/Contents/MacOS/plugins" "$@"
