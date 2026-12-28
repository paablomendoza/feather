# feather

native macOS app: swift, appkit, avfoundation and avkit. the target is macOS 13. there is no xcode project; build with `bash scripts/build.sh` and test with `bash scripts/test.sh`.

- use the same AVPlayer for native playback, video and AVRoutePickerView. keep libvlc as fallback for unsupported files and external subtitles. do not replace the working fallback or add dependencies without a request.
- keep app-owned text lowercase and in english, with helvetica. preserve file paths and subtitle content. all controls share the same white tone. captions use the macOS caption font, with white or yellow text and a black shadow.
- hide all media chrome after 1 s of pointer inactivity outside controls; reveal it after a 0.1 s delay. use 0.22 s fades, plus subtle button hover and press feedback. keep controls visible while the pointer is over any control, while dragging or while choosing an airplay route.
- settings hides the media chrome until it closes. its background is 75% opaque; control surfaces are 55%. an outside click closes settings and must not affect playback.
- file → close current media stops both engines and returns to the empty player. cancel pending loads and ignore updates from older requests.
- timeline length stays unchanged. play, back and forward are 32 pt squares with 8 pt gaps. back and forward seek 5 seconds. time is hover-only, with spaces around `/`. align the airplay button background to the timeline background’s right edge.
- volume starts at 50%. its vertical fill and knob must match the value from bottom (0) to top (100).
- keep settings actions beside the title, apply in a fixed bottom-right footer, and options scrollable in a small window.
- test changed behavior in a small window and actual macOS full screen. airplay transmission needs a real receiver; report when that check is unavailable.
- preserve unrelated work. do not commit or publish unless asked.
