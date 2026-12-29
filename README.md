# feather

<img src="Resources/AppIcon.png" width="96" alt="feather icon">

a small macOS media player. open a file from finder, drop it onto the window, or press ⌘o.

## build

requires macOS 13+, xcode command line tools and a VLC 3 installation matching the mac's architecture. the first build downloads and compiles FFmpeg 8.0.4 from its official source for macOS 13; subsequent builds reuse it.

```sh
bash scripts/build.sh
open dist/feather.app
```

the script produces the app and a zip in `dist/`. set `VLC_APP` if VLC is installed elsewhere. the finished app bundles its fallback engine; VLC does not need to be installed on the destination mac. builds are signed locally and are not notarized.

## playback

compatible files play through AVPlayer. libvlc handles local files that AVPlayer cannot open. choosing airplay prepares an HLS stream through the same AVPlayer and native route picker. compatible h.264 video up to 1080p is copied; other video is converted to h.264 up to 1080p. audio uses stereo aac, and text subtitles use WebVTT. segments are generated on demand with a 96 mib memory cache; the source file is unchanged. the mac and receiver must be able to reach each other on the local network. conversion stops when the media closes.

`file → close current media` stops playback and returns to the empty player without closing its window.

the app accepts readable local audio and video files. images, documents, folders and playlists are ignored. multiple files play in order. volume runs from 0 at the bottom to 100 at the top and starts at 50%; mute, speed, repeat, window and subtitle preferences are saved locally.

airplay volume depends on the receiver's native control. if the receiver does not expose variable volume, the slider is disabled; mute remains available. adjust the level on the tv or receiver.

drop a media file to play it automatically in an empty player. if a file is already open, choose `play` or `cancel` without interrupting it. dropping an srt, vtt, ass or ssa file attaches subtitles to the current media.

click the timeline to jump to that position. dragging previews the destination and seeks once on release. drag from the marker, or hold shift while dragging, to adjust one second per point; arrow keys adjust one second while the timeline has focus. the time display previews the destination during a drag.

| shortcut | action |
| --- | --- |
| ⌘o | open files |
| space | play / pause |
| ← / → | back / forward 5 seconds |
| ↑ / ↓ | volume |
| m | mute |
| f / double-click | full screen |
| ⌘, | settings |
| escape | close settings / leave full screen |

controls fade out over 0.55 s after 1 s without pointer activity, except while the pointer is over a control. pointer movement reveals them over 0.45 s after a 0.1 s delay. opening settings hides all media controls; closing it restores them. actual elapsed time appears on timeline hover as `0:43 / 2:00:49`.

settings includes playback speed, repeat, always on top, subtitle tracks, external subtitles and text styling. srt, vtt, ass and ssa text subtitles render independently of the local video engine, using the macOS caption font, white or yellow text, and a black shadow. applying text styles keeps the current video engine and item running. airplay uses the native caption renderer; receiver styles and subtitle buffering can affect when a change appears. bitmap subtitles remain supported by the local fallback; the airplay text track does not convert bitmap subtitles.

## tests

```sh
bash scripts/test.sh
```

requires ffmpeg to generate test fixtures. tests cover playback, precise seeking, file drops, volume, settings, subtitles, HLS packet continuity, recovery and native full screen. run them in a macOS desktop session without interacting with the test window. see [VALIDATION.md](VALIDATION.md) for the receiver check and remaining platform checks.

regenerate the app icon with `xcrun swift scripts/generate-icon.swift`.

see [THIRD_PARTY.md](THIRD_PARTY.md) for libvlc attribution and distribution notes.
