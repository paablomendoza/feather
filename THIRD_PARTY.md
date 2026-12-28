# media components

feather dynamically links to **libVLC 3**, copyright VideoLAN and its contributors. The build copies the engine and selected playback plugins from the VLC application provided through `VLC_APP` (default: `/Applications/VLC.app`). No VLC interface, artwork, translations or branding assets are copied.

- Project: https://www.videolan.org/vlc/
- Corresponding source releases: https://download.videolan.org/pub/videolan/vlc/
- libVLC is licensed under LGPL 2.1 or later. Some bundled plugins and their dependencies have other licenses, including the GPL. Those licenses continue to apply to their respective components.
- Source, copyright notices and license texts for the exact VLC version used to build the app are available in that version's source release. The library remains dynamically replaceable in `feather.app/Contents/MacOS/lib` and `plugins`.

This development build is for local use. Prepare the exact third-party license texts, corresponding sources and distribution terms before publishing a binary. No project-wide license for feather's own code is assigned here.

FFmpeg 8.0.4, copyright the FFmpeg developers, runs as separate `ffmpeg` and `ffprobe` helper processes for local metadata, text subtitle extraction and AirPlay conversion. it is built without GPL components, external codec libraries or network protocols, under LGPL 2.1 or later. the app includes the unmodified source archive, license, configuration and build script in `Contents/Resources/media-tool-notices`. helpers can be rebuilt with `scripts/build-media-tools.sh` and replaced in `Contents/Helpers`.

- project: https://ffmpeg.org/
- exact source: https://ffmpeg.org/releases/ffmpeg-8.0.4.tar.xz
