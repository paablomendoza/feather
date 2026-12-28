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

compatible files play through AVPlayer. libvlc handles local files that AVPlayer cannot open. choosing airplay prepares an HLS stream through the same AVPlayer and native route picker: video is converted to h.264 up to 1080p, audio to stereo aac, and text subtitles to WebVTT. segments are generated on demand with a bounded memory cache; the source file is unchanged. the mac and receiver must be able to reach each other on the local network. conversion stops when the media closes.

`file → close current media` stops playback and returns to the empty player without closing its window.

the app accepts readable local audio and video files. images, documents, folders and playlists are ignored. multiple files play in order. volume runs from 0 at the bottom to 100 at the top and starts at 50%; mute, speed, repeat, window and subtitle preferences are saved locally.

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

requires ffmpeg to generate silent fixtures. tests cover playback, seeking, volume, visibility timing, settings, queue transitions, subtitles, error recovery and native full screen. run them in a macOS desktop session without interacting with the test window.

regenerate the app icon with `xcrun swift scripts/generate-icon.swift`.

see [THIRD_PARTY.md](THIRD_PARTY.md) for libvlc attribution and distribution notes.
