# changes

## 0.9.0

- make timeline clicks match the drawn line; preview scrubbing and commit once on release, with one-second fine adjustment.
- load dropped text subtitles directly and confirm media replacement while another file is open.
- preserve source timestamps and AAC sample boundaries in airplay segments; copy compatible h.264 video without re-encoding.
- recover interrupted streams locally and preserve playback state across sleep notifications.
- keep late native status notifications from resuming a paused file after a seek.

## 0.8.0

- prepare h.264/aac HLS for airplay from mkv, mp4 and other decodable local media.
- include external and embedded text subtitles as a native WebVTT rendition.
- apply text styles without recreating libvlc or replacing the current native item.
- keep supported mp4 files on the native engine regardless of text style preferences.
- preserve the active airplay route and allow the previous stream to finish its handoff when changing files.
- bundle a macOS 13 build of FFmpeg, its license, source archive and build script.

## 0.7.2

- show elapsed playback time on timeline hover, independent of the pointer position.
- accept only readable local audio and video files across all entry points.
- keep the airplay player attached between playback progress updates.
- make button hover and press feedback clearer; fade controls in over 0.45 seconds and out over 0.55 seconds.

## 0.7.1

- add subtle hover and press feedback to buttons, with 0.22 second control fades.
- use the macOS caption font, a black shadow, and white/yellow subtitle choices.
- fix replay after reaching the end of a native file.

## 0.7.0

- add file → close current media, returning to the empty player.
- add a monochrome feather app icon.
- align airplay with the right edge of the timeline background.
- ignore stale playback updates after closing or reopening files.
- keep keyboard shortcuts working after using a slider.

## 0.6.1

- keep controls visible while hovered; use a 1 second inactivity timeout elsewhere.
- correct vertical volume orientation: 0 at the bottom, 100 at the top.
- use the same white tone for all controls.

## 0.6.0

- media controls now fade with pointer activity and stay hidden behind settings.
- play, back and forward share a 32 pt size and sit closer together.
- volume starts at 50%, with a moving knob and matching vertical fill.
- native playback and airplay share an AVPlayer; libvlc remains the fallback.
- settings background is 75% opaque; control backgrounds are 55%.
- accent changed to `#0f3040`; hover time now has spaces around `/`.
- filename uses the same rounded background and shadow as the controls.

## 0.5.0

uniform header buttons, hover-only time, translucent settings and lowercase interface text.

## 0.4.0

bottom transport controls and scrollable settings inside the player window.

## 0.3.0

subtitle styling, vertical volume and helvetica typography.

## 0.2.0

renamed to feather and replaced the browser player with a native macOS app using libvlc.

## 0.1.0

initial local browser player.
