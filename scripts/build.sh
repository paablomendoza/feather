#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

vlc_app="${VLC_APP:-/Applications/VLC.app}"
vlc_root="$vlc_app/Contents/MacOS"
output="$PWD/dist/feather.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
staging="$(mktemp -d "${TMPDIR:-/tmp}/feather-build.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/feather.app"
if [[ ! -f "$vlc_root/include/vlc/vlc.h" ]]; then
  echo "Install VLC 3 for your Mac architecture, or set VLC_APP to its .app path." >&2
  exit 1
fi

mkdir -p .build/module-cache "$app/Contents/MacOS/lib" "$app/Contents/MacOS/plugins" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp THIRD_PARTY.md "$app/Contents/Resources/"
cp -P "$vlc_root"/lib/*.dylib "$app/Contents/MacOS/lib/"

# Keep local playback codecs, demuxers, renderers and subtitles; omit interfaces,
# capture, streaming, encoders, disc support, discovery and visual effects.
plugins=(
  filesystem attachment cache_block cache_read prefetch inflate decomp archive
  avcodec videotoolbox dav1d aom vpx theora flac vorbis opus mpg123 mad faad
  araw adpcm g711 lpcm speex tta rawaud rawvideo cdg gme mod sid
  mp4 mkv avi asf ogg wav aiff caf au flacsys es h26x mpgv ps ts
  rawdv rawvid mjpeg nsv nuv real voc xa smf
  packetizer_a52 packetizer_av1 packetizer_copy packetizer_dirac packetizer_dts
  packetizer_flac packetizer_h264 packetizer_hevc packetizer_mlp
  packetizer_mpeg4audio packetizer_mpeg4video packetizer_mpegaudio packetizer_mpegvideo packetizer_vc1
  auhal vout_macosx caopengllayer cvpx glconv_cvpx swscale yuv yuvp
  i420_10_p010 i420_nv12 i420_rgb i420_yuy2 i422_i420 i422_yuy2 yuy2_i420 yuy2_i422
  float_mixer integer_mixer simple_channel_mixer trivial_channel_mixer
  headphone_channel_mixer audio_format samplerate ugly_resampler speex_resampler
  scaletempo scaletempo_pitch spdif tospdif dolby_surround_decoder
  subsdec subtitle freetype libass substx3g subsusf webvtt ttml stl demux_stl
  aribsub cc dvbsub cvdsub spudec svcdsub vobsub kate telx textst t140
  blend deinterlace adjust transform croppadd scale gain taglib skiptags
)
for plugin in "${plugins[@]}"; do
  source="$vlc_root/plugins/lib${plugin}_plugin.dylib"
  if [[ -f "$source" ]]; then cp "$source" "$app/Contents/MacOS/plugins/"; fi
done

bash scripts/build-media-tools.sh "$app"

xcrun swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path .build/module-cache \
  -import-objc-header Sources/LibVLC.h -I "$vlc_root/include" \
  -L "$vlc_root/lib" -lvlc -Xlinker -rpath -Xlinker @executable_path/lib \
  Sources/Appearance.swift Sources/PlayerSettings.swift Sources/PlaybackSession.swift \
  Sources/MediaTools.swift Sources/Captions.swift Sources/AirPlayBridge.swift \
  Sources/VLCPlaybackEngine.swift Sources/PlayerEngine.swift Sources/ControlsVisibility.swift Sources/SettingsController.swift Sources/SettingsOverlay.swift Sources/PlayerView.swift Sources/main.swift \
  -o "$app/Contents/MacOS/feather"

xattr -cr "$app"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
mkdir -p dist
ditto -c -k --norsrc --keepParent "$app" "$PWD/dist/feather-$version-macos-$(uname -m).zip"
if [[ -d "$output" ]]; then rm -rf "$output"; fi
ditto --noextattr "$app" "$output"
codesign --verify --deep "$output"
echo "Built feather $version: $output"
