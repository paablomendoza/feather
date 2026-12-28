# feather

<img src="Resources/AppIcon.png" width="96" alt="feather icon">

a small macOS media player. open a file from finder, drop it onto the window, or press ⌘o.

## build

requires macOS 13+, xcode command line tools and a VLC 3 installation matching the mac's architecture.

```sh
bash scripts/build.sh
open dist/feather.app
```

the script produces the app and a zip in `dist/`. set `VLC_APP` if VLC is installed elsewhere. the finished app bundles its fallback engine; VLC does not need to be installed on the destination mac. builds are signed locally and are not notarized.

## playback

compatible files play through AVPlayer, shared with the native airplay picker. libvlc handles files that AVPlayer cannot open, and external subtitle files. airplay is unavailable while the fallback engine is active. airplay requires a compatible receiver.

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

settings includes playback speed, repeat, always on top, subtitle tracks, external subtitles and text styling. captions use the macOS caption font with white or yellow text and a black shadow. libvlc approximates the native appearance; authored subtitle styles may differ. applying subtitle styles may switch native playback to libvlc. image subtitles and authored ASS styles can retain their own appearance.

## tests

```sh
bash scripts/test.sh
```

requires ffmpeg to generate silent fixtures. tests cover playback, seeking, volume, visibility timing, settings, queue transitions, subtitles, error recovery and native full screen. run them in a macOS desktop session without interacting with the test window.

regenerate the app icon with `xcrun swift scripts/generate-icon.swift`.

see [THIRD_PARTY.md](THIRD_PARTY.md) for libvlc attribution and distribution notes.
