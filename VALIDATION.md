# 0.9.0 validation

tested on macOS 27.2.1, apple silicon. `bash scripts/test.sh` builds the app and passes the full suite.

- playback and zero-based clocks: wav, mp3, flac, ogg, mp4, mkv, webm and avi.
- timeline clicks, one-second marker dragging, keyboard steps, settings and controls in a 560 × 320 window and actual macOS full screen.
- media drops into an empty player, replacement confirmation, cancellation and direct srt loading.
- 33 HLS segments covering 23.976 fps video, 44.1/48 khz audio, stereo aac and six-channel audio conversion. adjacent audio packets differ by less than 0.02 ms; video stays on the source clock. a sampled copied segment also decodes to the same 144 frames as the source.
- text settings retain the playing item. simulated stream failures recover locally; timeout, cancellation and sleep/wake intent are tested.
- living room apple tv: a section of a 158-minute h.264/he-aac mkv streamed with external subtitles. the user confirmed picture, subtitles and synchronized audio after several minutes. no other receiver was selected.

one sample during that stream showed 5.3% cpu and 275 mib resident memory. the segment cache is limited to 96 mib. these are observations from this mac, not performance guarantees.

remaining checks: an entire film, real network loss and machine sleep, intel hardware and an actual macOS 13 installation. living room did not expose a native variable-volume control; its slider is disabled and volume must be adjusted on the receiver. mute remains available.

the zip is a locally signed development build. no developer id identity was available for notarization. a public binary release also needs the exact bundled VLC notices and corresponding distribution sources described in [THIRD_PARTY.md](THIRD_PARTY.md).
