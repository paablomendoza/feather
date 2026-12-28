#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/build.sh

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

vlc_root="${VLC_APP:-/Applications/VLC.app}/Contents/MacOS"
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache \
  -import-objc-header Sources/LibVLC.h -I "$vlc_root/include" \
  -L "$vlc_root/lib" -lvlc -Xlinker -rpath -Xlinker "$PWD/dist/feather.app/Contents/MacOS/lib" \
  Sources/Appearance.swift Sources/PlayerSettings.swift Sources/PlaybackSession.swift \
  Sources/MediaTools.swift Sources/Captions.swift Sources/AirPlayBridge.swift \
  Sources/VLCPlaybackEngine.swift Sources/PlayerEngine.swift Sources/ControlsVisibility.swift Sources/SettingsController.swift Sources/SettingsOverlay.swift Sources/PlayerView.swift Tests/main.swift \
  -o .build/FeatherTests
.build/FeatherTests "$fixtures" "$PWD/dist/feather.app/Contents/MacOS/plugins" "$@"
