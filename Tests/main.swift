import AppKit
import AVKit

struct TestFailure: Error, CustomStringConvertible { let description: String }
func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure(description: message) }
}
func waitUntil(_ message: String, timeout: TimeInterval = 8, _ condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { throw TestFailure(description: "Timed out: \(message)") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        while let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }
}
func findView(_ identifier: String, in root: NSView) -> NSView? {
    if root.identifier?.rawValue == identifier { return root }
    return root.subviews.lazy.compactMap { findView(identifier, in: $0) }.first
}
func waitForLegibleGroup(_ item: AVPlayerItem) throws -> AVMediaSelectionGroup? {
    var completed = false
    var group: AVMediaSelectionGroup?
    Task { @MainActor in
        group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        completed = true
    }
    try waitUntil("native WebVTT rendition", timeout: 10) { completed }
    return group
}

func fetch(_ url: URL) throws -> (Data, HTTPURLResponse) {
    var result: Result<(Data, URLResponse), Error>?
    Task { @MainActor in
        do { result = .success(try await URLSession.shared.data(from: url)) }
        catch { result = .failure(error) }
    }
    try waitUntil("local stream HTTP response", timeout: 15) { result != nil }
    let (data, response) = try result!.get()
    return (data, response as! HTTPURLResponse)
}
func click(_ point: NSPoint, in view: NSView) {
    let location = view.convert(point, to: nil)
    let number = view.window!.windowNumber
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
        NSApp.postEvent(event, atStart: false)
    }
}

func press(_ characters: String, code: UInt16, in window: NSWindow) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    NSApp.postEvent(event, atStart: false)
}

final class TimelineActions: NSObject {
    var count = 0
    @objc func changed(_ sender: Any?) { count += 1 }
}

final class VolumeActions: NSObject {
    var value: Double = 0
    @objc func changed(_ sender: NSSlider) { value = sender.doubleValue }
}

func checkRouteVolume(excluding window: NSWindow) throws {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 50), styleMask: [.titled], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    let slider = NSSlider(value: 0.37, minValue: 0, maxValue: 1, target: nil, action: nil)
    slider.frame = NSRect(x: 10, y: 15, width: 140, height: 20)
    let actions = VolumeActions()
    slider.target = actions; slider.action = #selector(VolumeActions.changed(_:))
    panel.contentView!.addSubview(slider)
    panel.orderFront(nil)
    let volume = RouteVolume()
    var observed: Double?
    volume.onChange = { observed = $0 }
    volume.capture(from: [window, panel], excluding: window)
    try expect(volume.available && observed == 0.37, "The receiver adapter must read the native control's actual volume")
    try expect(volume.set(0.2) && actions.value == 0.2, "Receiver volume must dispatch a proportional change rather than just mute")
    panel.orderOut(nil)
    volume.capture(from: [window], excluding: window)
    try expect(volume.set(0.4) && actions.value == 0.4, "The receiver control must retain its target after its popover closes")
    volume.clear()
    try expect(!volume.available && !volume.set(0.6), "Closing the stream must release the receiver volume control")
    panel.close()
}

func checkTimelineGeometry() throws {
    for width in [420.0, 840.0, 1080.0] {
        let slider = TimelineSlider(frame: NSRect(x: 0, y: 0, width: width, height: 14))
        slider.minValue = 0; slider.maxValue = 1; slider.duration = 7_200_000
        let actions = TimelineActions()
        slider.target = actions; slider.action = #selector(TimelineActions.changed(_:))
        slider.doubleValue = 0.5
        slider.beginScrubbing(at: width / 2 + 1, precise: false)
        let clicked = Int64(((width / 2 + 1) / width * 7200).rounded()) * 1000
        try expect(slider.previewPosition == clicked && actions.count == 0, "A click next to the marker must preview the exact full-width timeline position")
        slider.endScrubbing()
        try expect(actions.count == 1 && abs(slider.knobCenter.x - width * slider.doubleValue) < 0.001, "A click must commit once and draw the marker at the same coordinate")
        slider.doubleValue = 0.5
        slider.beginScrubbing(at: width / 2, precise: false)
        for step in 1...17 { slider.continueScrubbing(at: width / 2 + CGFloat(step)) }
        try expect(slider.previewPosition == 3_617_000 && actions.count == 1, "Dragging the marker must advance exactly one second per point without seeking while dragging")
        slider.endScrubbing()
        try expect(actions.count == 2, "A long drag must send exactly one decoder seek on release")
        slider.beginScrubbing(at: 0, precise: true)
        slider.continueScrubbing(at: -1)
        try expect(slider.previewPosition == 3_616_000, "Shift dragging must allow precise backward adjustment anywhere on the timeline")
        slider.endScrubbing()
        for (x, expected) in [(0.0, Int64(0)), (width * 0.9, Int64(6_480_000)), (width, Int64(7_200_000))] {
            slider.beginScrubbing(at: x, precise: false)
            try expect(slider.previewPosition == expected, "Timeline clicks must reach zero, a distant target and the exact end")
            slider.endScrubbing()
        }
    }
}

func checkTimelinePlayback(in view: PlayerView) throws {
    let slider = findView("timeline", in: view)! as! TimelineSlider
    if view.snapshot.phase == .playing { view.togglePlayback() }
    try waitUntil("paused before precise timeline check") { view.snapshot.phase == .paused }
    for second in [1, 2, 7, 3] {
        view.mediaPointerMoved(over: view.convert(NSPoint(x: slider.bounds.midX, y: slider.bounds.midY), from: slider))
        try waitUntil("reveal timeline before clicking") { view.controlsVisible && !view.controlsHidden }
        let point = view.convert(NSPoint(x: slider.bounds.width * CGFloat(second) * 1000 / CGFloat(view.snapshot.duration), y: slider.bounds.midY), from: slider)
        click(point, in: view)
        try waitUntil("timeline click seeks to second \(second)", timeout: 15) { !view.snapshot.isSeeking && abs(view.snapshot.position - Int64(second * 1000)) < 100 }
        try expect(view.snapshot.phase == .paused, "Timeline seeking must preserve pause")
    }
    let start = slider.convert(slider.knobCenter, to: nil)
    for (type, delta) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 1.0), (.leftMouseUp, 1.0)] {
        let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + delta, y: start.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        NSApp.postEvent(event, atStart: false)
    }
    try waitUntil("one-point drag advances exactly one second", timeout: 15) { !view.snapshot.isSeeking && abs(view.snapshot.position - 4000) < 100 }
    press("", code: 123, in: view.window!)
    try waitUntil("focused timeline arrow steps one second") { !view.snapshot.isSeeking && abs(view.snapshot.position - 3000) < 100 }
}

func checkDrops(in view: PlayerView, fixtures: URL) throws {
    let video = fixtures.appendingPathComponent("video.mp4")
    let replacement = fixtures.appendingPathComponent("video.mkv")
    let subtitle = fixtures.appendingPathComponent("captions.srt")
    view.closeCurrentMedia()
    try expect(!view.handleDroppedFiles([subtitle]), "A subtitle alone must not open an empty player")
    try expect(view.handleDroppedFiles([video]), "A media drop must be accepted by the empty player")
    try waitUntil("media drop plays automatically") { view.snapshot.url == video && view.snapshot.phase == .playing }
    let item = view.engine.nativePlayer.currentItem
    try expect(view.handleDroppedFiles([subtitle]), "Dropping an SRT must load it without prompting")
    try waitUntil("dropped external SRT selected") { view.snapshot.subtitleID == 1_000_000 && !(findView("captions", in: view) as! CaptionOverlay).text.isEmpty }
    try expect(view.window?.attachedSheet == nil && view.engine.nativePlayer.currentItem === item, "An SRT drop must leave the current item playing")
    let request = view.snapshot.requestID
    try expect(view.handleDroppedFiles([replacement]), "Replacing loaded media must show a confirmation")
    try waitUntil("media replacement confirmation") { view.window?.attachedSheet != nil }
    let position = view.snapshot.position, started = Date()
    try waitUntil("playback continues behind confirmation") { Date().timeIntervalSince(started) > 0.3 && view.snapshot.position > position }
    view.window!.endSheet(view.window!.attachedSheet!, returnCode: .alertSecondButtonReturn)
    try waitUntil("cancel media drop") { view.window?.attachedSheet == nil }
    try expect(view.snapshot.requestID == request && view.session.current == video, "Cancelling must keep the current movie, position and subtitles")
    try expect(view.handleDroppedFiles([replacement, subtitle]), "A combined media/subtitle drop must be accepted")
    try waitUntil("second media confirmation") { view.window?.attachedSheet != nil }
    view.window!.endSheet(view.window!.attachedSheet!, returnCode: .alertFirstButtonReturn)
    try waitUntil("confirmed media replacement with SRT", timeout: 12) { view.session.current == replacement && view.snapshot.phase == .playing && view.snapshot.subtitleID == 1_000_000 }
    try expect(view.handleDroppedFiles([video]), "A new confirmation must be possible after replacing media")
    view.closeCurrentMedia()
    try waitUntil("closing cancels a pending drop") { view.window?.attachedSheet == nil }
    try expect(view.session.current == nil, "A stale drop response must not reopen closed media")
    try expect(!view.handleDroppedFiles([fixtures.appendingPathComponent("image.png")]), "An image drop must remain rejected")
}

func checkSettings(in view: PlayerView) throws {
    let numberOfWindows = NSApp.windows.count
    view.showSettings()
    let overlay = findView("settings.overlay", in: view)!
    try waitUntil("media controls fade behind settings", timeout: 2) { view.controlsHidden }
    view.mediaPointerMoved()
    try expect(!view.controlsVisible, "Pointer activity inside settings must not reveal media controls")
    let panel = findView("settings.panel", in: view)!
    let scroll = findView("settings.scroll", in: view)! as! NSScrollView
    let apply = findView("settings.apply", in: view)!
    try expect(!overlay.isHidden && panel.window === view.window, "Settings must be inside the player window")
    try expect(NSApp.windows.count == numberOfWindows, "Settings must not create another window")
    let panelRect = view.convert(panel.bounds, from: panel)
    try expect(abs(panelRect.midX - view.bounds.midX) < 0.5 && abs(panelRect.midY - view.bounds.midY) < 0.5, "Settings must be centered")
    try expect(view.bounds.contains(panelRect), "Settings must stay within the player")
    try expect(panelRect.width >= min(500, view.bounds.width - 32) && panelRect.width >= min(1040, view.bounds.width * 0.70), "Settings must use the available horizontal space")
    try expect(abs(panel.layer!.backgroundColor!.alpha - 0.75) < 0.01, "Settings must have a 75 percent background")
    try expect(!scroll.drawsBackground && !scroll.contentView.drawsBackground && scroll.documentView!.layer?.backgroundColor == nil, "The settings content must preserve panel translucency")
    try expect(scroll.hasVerticalScroller && scroll.documentView!.frame.width <= scroll.contentSize.width + 0.5, "Settings must fit horizontally and allow scrolling")
    try expect(apply.superview === panel && panel.bounds.contains(apply.frame), "Apply must remain in the fixed panel footer")
    try expect(apply.frame.maxY < scroll.frame.minY && abs(panel.bounds.maxX - apply.frame.maxX - 24) < 0.5, "Apply must be at the bottom right below the scrolling options")
    for id in ["settings.open", "settings.loadSubtitle"] {
        let button = findView(id, in: view)!
        try expect(button.superview === panel && button.frame.minY > scroll.frame.maxY && panel.bounds.contains(button.frame), "Both file actions must stay in the fixed settings header")
    }
    if view.bounds.height <= 320 {
        try expect(scroll.documentView!.frame.height > scroll.contentSize.height, "Small windows must scroll all settings options")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.documentView!.bounds.height))
        try expect(panel.bounds.contains(apply.frame), "Apply must remain visible while options scroll")
    }
    let close = findView("settings.close", in: view)! as! NSButton
    close.performClick(nil)
    try expect(overlay.isHidden, "The X must close Settings")
}

if CommandLine.arguments.contains("--streams-only") {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var outcome: Result<Void, Error>?
    Task {
        do {
            try await checkStreamContinuity(fixtures: URL(fileURLWithPath: CommandLine.arguments[1]), tools: MediaTools(directory: root.appendingPathComponent("dist/feather.app/Contents/Helpers")))
            outcome = .success(())
        } catch { outcome = .failure(error) }
    }
    while outcome == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    do { try outcome!.get(); exit(0) } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
app.appearance = NSAppearance(named: .darkAqua)
let uiOnly = CommandLine.arguments.contains("--ui-only")
let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
let preferencesName = "app.feather.tests.\(UUID().uuidString)"
let preferences = UserDefaults(suiteName: preferencesName)!
preferences.set(true, forKey: "muted")
let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 720, height: 420), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.collectionBehavior = .fullScreenPrimary
let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 720, height: 420), pluginDirectory: CommandLine.arguments[2], preferences: preferences)
window.contentView = view
window.makeKeyAndOrderFront(nil)

do {
    try checkTimelineGeometry()
    try checkRouteVolume(excluding: window)
    print("PASS: long-film timeline geometry, nearby clicks, one-second precision and one seek per drag")
    var session = PlaybackSession()
    let first = fixtures.appendingPathComponent("silence.wav")
    let second = fixtures.appendingPathComponent("silence.flac")
    session.replace(with: [first, first, URL(string: "https://example.com/video.mp4")!, second])
    try expect(session.files == [first, second], "Queue must normalize local paths and ignore duplicates and remote URLs")
    try expect(session.advance(by: -1) == nil, "Previous must respect the start of the queue")
    try expect(session.advance(by: 1) == second, "Next must select the second file")
    try expect(session.advance(by: 1) == nil && session.current == second, "End of queue must not wrap")
    let rejected = ["image.png", "image.jpg", "image.gif", "document.pdf", "captions.srt", "invalid.bin", "missing.mp4"].map { fixtures.appendingPathComponent($0) }
    session.replace(with: rejected + [fixtures, first])
    try expect(session.files == [first], "Only readable audio and video files may enter the queue; reject images, documents, subtitles, folders and missing paths")
    try expect(playbackTime(-1) == "0:00" && playbackTime(3_661_000) == "1:01:01", "Invalid and long time values")
    let captionStyle = SubtitleStyle(preferences: preferences)
    try expect(captionStyle.color == 0xFFFFFF && !SubtitleStyle.fontName.isEmpty && captionStyle.arguments.contains("--freetype-shadow-opacity=200"), "Captions must default to white with the macOS font and black shadow")
    let feedbackButton = FeatherButton(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    FeatherAppearance.controlBackground(feedbackButton)
    let pointer = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    feedbackButton.mouseEntered(with: pointer)
    try expect(abs(feedbackButton.layer!.backgroundColor!.alpha - 0.65) < 0.01, "Hover feedback must brighten the button surface")
    try expect(feedbackButton.layer!.backgroundColor == NSColor(white: 0.30, alpha: 0.65).cgColor, "Hover must be visibly brighter than the resting background")
    feedbackButton.layer!.removeAllAnimations()
    feedbackButton.isEnabled = true
    try expect(feedbackButton.layer!.animation(forKey: "button.feedback") == nil, "Unchanged playback updates must not restart hover feedback")
    feedbackButton.highlight(true)
    try expect(abs(feedbackButton.layer!.backgroundColor!.alpha - 0.75) < 0.01, "Press feedback must remain distinct from hover")
    feedbackButton.highlight(false)
    feedbackButton.mouseExited(with: pointer)
    try expect(abs(feedbackButton.layer!.backgroundColor!.alpha - 0.55) < 0.01, "Exit feedback must restore the button surface")
    print("PASS: local queue, boundaries, caption defaults and button feedback")

    for dimensions in [NSSize(width: 560, height: 320), NSSize(width: 960, height: 540), NSSize(width: 1440, height: 900)] {
        window.setContentSize(dimensions)
        view.layoutSubtreeIfNeeded()
        let timeline = findView("timeline", in: view)!
        let play = findView("play", in: view)!
        let back = findView("back5", in: view)!
        let forward = findView("forward5", in: view)!
        let volume = findView("volume", in: view)!
        let lineRect = view.convert(timeline.bounds, from: timeline)
        let playRect = view.convert(play.bounds, from: play)
        let backRect = view.convert(back.bounds, from: back)
        let forwardRect = view.convert(forward.bounds, from: forward)
        try expect(abs(playRect.midX - view.bounds.midX) < 0.5 && playRect.maxY < view.bounds.midY, "Playback controls must be centered at the bottom and leave the video center clear")
        let backdrop = findView("timeline.background", in: view)!
        let backdropRect = view.convert(backdrop.bounds, from: backdrop)
        try expect(abs(backdropRect.minY - playRect.maxY - 8) < 0.5, "The timeline-to-buttons gap must be 8 pt")
        try expect(backdropRect.contains(lineRect) && abs(lineRect.minX - backdropRect.minX - 12) < 0.5 && abs(backdropRect.maxX - lineRect.maxX - 12) < 0.5, "The timeline background must extend 12 pt beyond both ends of the line")
        try expect(abs(backdrop.layer!.backgroundColor!.alpha - 0.55) < 0.01 && backdrop.layer!.cornerRadius == 10, "Control surfaces must be translucent with slightly rounder corners")
        let headerButtons = ["header.settings", "header.fullscreen", "header.minimize", "header.close"].map { findView($0, in: view)! }
        try expect(headerButtons.allSatisfy { $0.frame.size == NSSize(width: 28, height: 28) && $0.layer!.cornerRadius == 10 && $0.layer!.shadowRadius == 4 && $0.layer!.shadowOpacity == 0.07 }, "All header button backgrounds and shadows must have identical dimensions and styling")
        try expect(playRect.size == backRect.size && playRect.size == forwardRect.size && playRect.width == 32, "All three transport buttons must be 32 pt squares")
        try expect(abs(playRect.minX - backRect.maxX - 8) < 0.5 && abs(forwardRect.minX - playRect.maxX - 8) < 0.5, "Transport buttons must have 8 pt horizontal gaps")
        let airplay = findView("airplay", in: view)! as! AVRoutePickerView
        let airplayRect = view.convert(airplay.bounds, from: airplay)
        try expect(abs(airplayRect.maxX - backdropRect.maxX) < 0.5 && abs(airplayRect.midY - playRect.midY) < 0.5, "Airplay and timeline backgrounds must share the right edge and transport row")
        try expect(volume.bounds.height > volume.bounds.width && view.convert(volume.bounds, from: volume).midX > lineRect.maxX, "Volume must be vertical and on the right")
        try expect((back as! NSButton).title.isEmpty && (back as! NSButton).image != nil && (forward as! NSButton).title.isEmpty && (forward as! NSButton).image != nil, "Skip controls must be symbols without text")
        try expect(play.layer?.backgroundColor != nil && play.layer!.cornerRadius > 0 && play.layer!.shadowOpacity > 0, "Controls must have rounded gray backgrounds and soft shadows")
        try checkSettings(in: view)
    }
    window.setContentSize(NSSize(width: 720, height: 420))
    print("PASS: equal compact controls, timeline padding, native route picker and translucent settings at three window sizes")
    let volume = findView("volume", in: view)! as! VolumeSlider
    try expect(volume.doubleValue == 50 && abs(volume.knobCenter.y - volume.bounds.midY) < 0.5, "Volume must start at a real 50 percent")
    let volumeRect = view.convert(volume.bounds, from: volume)
    for value in [0.0, 100.0, 50.0] {
        let physicalPoint = NSPoint(x: volumeRect.midX, y: volumeRect.minY + 4 + (volumeRect.height - 8) * value / 100)
        let point = volume.convert(physicalPoint, from: view)
        click(physicalPoint, in: view)
        try waitUntil("volume click at \(value) percent") { abs(volume.doubleValue - value) < 0.5 }
        try expect(abs(volume.knobCenter.y - point.y) < 0.5 && abs(Double(view.engine.nativePlayer.volume) * 100 - value) < 0.5, "Volume knob, fill and engine level must agree")
    }
    view.toggleMute()
    print("PASS: vertical volume input, knob, fill and engine values at 0/50/100 percent")
    window.makeFirstResponder(volume)
    press("m", code: 46, in: window)
    try waitUntil("mute shortcut after volume focus") { !preferences.bool(forKey: "muted") }
    press("m", code: 46, in: window)
    try waitUntil("restore mute after slider shortcut") { preferences.bool(forKey: "muted") }
    print("PASS: keyboard shortcuts remain active after using volume")
    try checkDrops(in: view, fixtures: fixtures)
    print("PASS: automatic media drops, direct SRT loading, cancel/play confirmation and stale drop cancellation")

    let builtApp = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/feather.app")
    let icon = NSImage(contentsOf: builtApp.appendingPathComponent("Contents/Resources/AppIcon.icns"))
    try expect(icon?.isValid == true && icon!.representations.contains { $0.pixelsWide == 1024 }, "The built app must contain a valid high-resolution icon")

    let playbackFiles = uiOnly ? [("video.mp4", true)] : [("silence.wav", false), ("silence.mp3", false), ("silence.flac", false), ("silence.ogg", false), ("video.mp4", true), ("video.mkv", true), ("video.webm", true), ("video.avi", true)]
    for (file, video) in playbackFiles {
        view.open([fixtures.appendingPathComponent(file)])
        try waitUntil("decode \(file), state=\(view.snapshot.phase)") {
            view.snapshot.phase == .playing && view.snapshot.position > 150 && view.snapshot.duration > 0 && view.snapshot.hasVideo == video
        }
        if file == "video.mp4" {
            let picker = findView("airplay", in: view)! as! AVRoutePickerView
            try expect(view.engine.usesNativePlayer && picker.player === view.engine.nativePlayer && picker.player!.allowsExternalPlayback, "Native video and the route picker must share the actual playing AVPlayer")
            var routeChanges = 0
            let observer = picker.observe(\.player, options: [.new]) { _, _ in routeChanges += 1 }
            let observedAt = Date()
            try waitUntil("playback updates while the route stays attached", timeout: 2) { Date().timeIntervalSince(observedAt) > 0.5 }
            try expect(routeChanges == 0, "Playback progress must not rebind the AirPlay player or disturb route selection")
            observer.invalidate()
        }
        if ["silence.ogg", "video.mkv", "video.webm", "video.avi"].contains(file) {
            try expect(!view.engine.usesNativePlayer, "The fallback must handle formats outside the native playback set")
        }
        view.togglePlayback()
        try waitUntil("pause \(file) for initial clock") { view.snapshot.phase == .paused }
        view.engine.seek(to: 0)
        try waitUntil("zero clock for \(file)") { !view.snapshot.isSeeking && view.snapshot.position < 100 }
        let clockTimeline = findView("timeline", in: view)! as! TimelineSlider
        for fraction in [0.2, 0.8] {
            let point = clockTimeline.convert(NSPoint(x: clockTimeline.bounds.width * fraction, y: clockTimeline.bounds.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
            clockTimeline.mouseMoved(with: event)
            let text = findView("timeline.time", in: view)! as! NSTextField
            try expect(text.stringValue == "0:00 / \(playbackTime(view.snapshot.duration))", "Hover must show the actual zero clock at any cursor position in \(file)")
            clockTimeline.mouseExited(with: event)
        }
        view.togglePlayback()
        try waitUntil("resume \(file) after initial clock") { view.snapshot.phase == .playing }
        print("PASS: real decoding, playback and zero-based elapsed clock of \(file)")
    }

    window.makeFirstResponder(findView("timeline", in: view))
    press(" ", code: 49, in: window)
    try waitUntil("pause with timeline focused") { view.snapshot.phase == .paused }
    view.engine.seek(to: 3000)
    try waitUntil("seek") { view.snapshot.position >= 2500 }
    let timeline = findView("timeline", in: view)! as! TimelineSlider
    let timeHover = findView("timeline.hover", in: view)!
    let timeText = findView("timeline.time", in: view)! as! NSTextField
    let exitHover = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    timeline.mouseExited(with: exitHover)
    try expect(timeHover.isHidden, "Time must not be shown outside timeline hover")
    let hoverPoint = timeline.convert(NSPoint(x: timeline.bounds.midX, y: timeline.bounds.midY), to: nil)
    let hoverEvent = NSEvent.mouseEvent(with: .mouseMoved, location: hoverPoint, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    let positionBeforeHover = view.snapshot.position
    timeline.mouseMoved(with: hoverEvent)
    try expect(!timeHover.isHidden && timeText.stringValue == "\(playbackTime(view.snapshot.position)) / \(playbackTime(view.snapshot.duration))", "Timeline hover must show actual playback time / total with spaces")
    try expect(view.snapshot.position == positionBeforeHover && view.snapshot.phase == .paused, "Hover must not seek or change playback")
    timeline.mouseExited(with: hoverEvent)
    try expect(timeHover.isHidden, "Time must hide immediately when leaving the timeline")
    print("PASS: hover-only timeline time without affecting playback")
    try checkTimelinePlayback(in: view)
    print("PASS: precise timeline clicks, marker drag and one-second keyboard steps in a window")
    view.mediaPointerMoved(over: NSPoint(x: view.bounds.midX, y: view.bounds.midY))
    try waitUntil("controls disappear after inactivity", timeout: 2) { view.controlsHidden }
    let motionAt = Date()
    view.mediaPointerMoved()
    try expect(!view.controlsVisible, "Pointer movement must not reveal controls immediately")
    try waitUntil("before the reveal delay", timeout: 0.2) { Date().timeIntervalSince(motionAt) >= 0.07 }
    try expect(!view.controlsVisible, "Controls must wait a tenth of a second before revealing")
    try waitUntil("delayed fade in", timeout: 0.3) { view.controlsVisible }
    try expect(Date().timeIntervalSince(motionAt) >= 0.09, "Reveal delay must be approximately 0.1 seconds")
    try waitUntil("idle fade out", timeout: 2) { view.controlsHidden }
    let hoverPlay = findView("play", in: view)!
    let hoverPlayRect = view.convert(hoverPlay.bounds, from: hoverPlay)
    view.mediaPointerMoved(over: NSPoint(x: hoverPlayRect.midX, y: hoverPlayRect.midY))
    try waitUntil("hover reveals controls", timeout: 0.5) { view.controlsVisible }
    let hoverStarted = Date()
    try waitUntil("hover beyond the inactivity timeout", timeout: 2) { Date().timeIntervalSince(hoverStarted) > 1.3 }
    try expect(view.controlsVisible && !view.controlsHidden, "Hovering a control must prevent the inactivity fade")
    let leftControlAt = Date()
    view.mediaPointerMoved(over: NSPoint(x: view.bounds.midX, y: view.bounds.midY))
    try waitUntil("before the new idle timeout", timeout: 1) { Date().timeIntervalSince(leftControlAt) > 0.7 }
    try expect(view.controlsVisible, "Leaving a control must allow a full second before hiding")
    try waitUntil("middle of the slower fade", timeout: 1) { Date().timeIntervalSince(leftControlAt) > 1.25 }
    try expect(!view.controlsHidden, "The fade out must still be in progress a quarter-second after the inactivity threshold")
    try waitUntil("hide after leaving controls", timeout: 1) { view.controlsHidden }
    try expect(Date().timeIntervalSince(leftControlAt) >= 1.5, "The inactivity fade must take approximately 0.55 seconds")
    window.setContentSize(NSSize(width: 560, height: 320))
    view.layoutSubtreeIfNeeded()
    try checkTimelinePlayback(in: view)
    view.showSettings()
    try waitUntil("settings hides all media chrome") { view.controlsHidden }
    let play = findView("play", in: view)!
    let playRect = view.convert(play.bounds, from: play)
    let positionBeforeDismiss = view.snapshot.position
    let dismissPoint = NSPoint(x: playRect.midX, y: playRect.minY + 4)
    let settingsPanel = findView("settings.panel", in: view)!
    try expect(!view.convert(settingsPanel.bounds, from: settingsPanel).contains(dismissPoint), "The dismissing test click must be outside the panel")
    click(dismissPoint, in: view)
    try waitUntil("outside click dismisses settings") { findView("settings.overlay", in: view)!.isHidden }
    let dismissedAt = Date()
    try waitUntil("dismissal does not click through", timeout: 1) { Date().timeIntervalSince(dismissedAt) > 0.3 }
    try expect(view.snapshot.phase == .paused && abs(view.snapshot.position - positionBeforeDismiss) < 100, "Outside click must not activate the play button underneath")
    view.showSettings()
    (findView("settings.apply", in: view)! as! NSButton).performClick(nil)
    try expect(findView("settings.overlay", in: view)!.isHidden, "Apply must close settings")
    window.setContentSize(NSSize(width: 720, height: 420))
    view.togglePlayback()
    try waitUntil("resume") { view.snapshot.phase == .playing }
    try waitUntil("playing video shows no media chrome", timeout: 2) { view.controlsHidden }
    view.showSettings()
    click(NSPoint(x: 24, y: 24), in: view)
    try waitUntil("outside dismissal during playback") { findView("settings.overlay", in: view)!.isHidden }
    try expect(view.snapshot.phase == .playing, "Outside dismissal must not pause playback")
    print("PASS: 0.1 s delayed reveal, 1 s idle fade, settings suppression, apply and outside dismissal")

    if !uiOnly {
    let videoURL = fixtures.appendingPathComponent("video.mp4")
    view.open([videoURL])
    try waitUntil("video ready for subtitles") { view.snapshot.phase == .playing && view.snapshot.hasVideo }
    view.togglePlayback()
    try waitUntil("pause before subtitle styling") { view.snapshot.phase == .paused }
    view.engine.seek(to: 3000)
    try waitUntil("subtitle test position") { !view.snapshot.isSeeking && abs(view.snapshot.position - 3000) < 100 }
    view.engine.loadSubtitle(fixtures.appendingPathComponent("captions.srt"))
    try waitUntil("load and select external subtitles") { !view.snapshot.subtitleTracks.filter({ $0.id != -1 }).isEmpty && view.snapshot.subtitleID != -1 }
    try expect(view.snapshot.phase == .paused && abs(view.snapshot.position - 3000) < 500, "Switching to fallback for external subtitles must retain pause and position")
    let subtitleID = view.snapshot.subtitleID
    let subtitlePosition = view.snapshot.position
    let subtitleItem = view.engine.nativePlayer.currentItem
    try waitUntil("external caption text without engine replacement") { (findView("captions", in: view) as! CaptionOverlay).text == "feather subtitle test" }
    try expect(view.engine.usesNativePlayer && subtitleItem != nil, "External text subtitles must preserve native video playback")
    var style = SubtitleStyle(preferences: preferences)
    style.size = 40
    style.color = 0xFFFF00
    style.outline = 4
    style.margin = 60
    view.engine.configureSubtitles(style: style, delay: 1.25)
    try expect(view.engine.nativePlayer.currentItem === subtitleItem, "Applying text styles must not replace the playing item or switch engines")
    try waitUntil("subtitle styling preserves pause, position and selection", timeout: 12) {
        view.snapshot.phase == .paused && abs(view.snapshot.position - subtitlePosition) < 500 && view.snapshot.subtitleDelay == 1_250_000 && view.snapshot.subtitleID == subtitleID
    }
    view.engine.selectSubtitle(-1)
    try waitUntil("turn subtitles off") { view.snapshot.subtitleID == -1 }
    view.togglePlayback()
    try waitUntil("resume before live subtitle styling") { view.snapshot.phase == .playing }
    let playingPosition = view.snapshot.position
    style.size = 32
    view.engine.configureSubtitles(style: style, delay: 0.5)
    try waitUntil("subtitle styling preserves active playback", timeout: 12) {
        view.snapshot.phase == .playing && view.snapshot.position >= playingPosition - 500 && view.snapshot.subtitleDelay == 500_000 && view.snapshot.subtitleID == -1
    }
    print("PASS: external subtitles and hot text styling without replacing native video")

    for file in ["video.mkv", "video.webm", "video.avi", "video.mp4", "embedded.mp4"] {
        let originalURL = fixtures.appendingPathComponent(file)
        view.open([originalURL])
        try waitUntil("ready for airplay conversion of \(file)") { view.snapshot.phase == .playing && view.snapshot.position > 150 }
        if file == "embedded.mp4" { try expect(view.engine.usesNativePlayer, "Custom caption preferences must not force a supported mp4 into libvlc") }
        view.togglePlayback()
        try waitUntil("pause before airplay conversion") { view.snapshot.phase == .paused }
        view.engine.seek(to: 3000)
        try waitUntil("position before airplay conversion") { !view.snapshot.isSeeking && abs(view.snapshot.position - 3000) < 100 }
        view.engine.loadSubtitle(fixtures.appendingPathComponent("captions.srt"))
        try waitUntil("external captions ready before conversion") { !(findView("captions", in: view) as! CaptionOverlay).text.isEmpty }
        var result: Result<Void, Error>?
        view.engine.prepareAirPlay { result = $0 }
        try waitUntil("airplay-compatible stream for \(file)", timeout: 45) { result != nil }
        try result!.get()
        try expect(view.engine.airplayReady && view.engine.usesNativePlayer && view.snapshot.url == originalURL, "Airplay conversion must use the shared native player and preserve the source identity")
        try expect(view.snapshot.phase == .paused && abs(view.snapshot.position - 3000) < 200 && view.snapshot.duration >= 7900, "Conversion must preserve pause, position and full media duration")
        let convertedItem = view.engine.nativePlayer.currentItem!
        let group = try? waitForLegibleGroup(convertedItem)
        try expect(group != nil, "The compatible stream must include a native WebVTT subtitle rendition")
        try expect(convertedItem.currentMediaSelection.selectedMediaOption(in: group!) != nil, "The loaded external subtitles must be selected for native and remote rendering")
        let masterURL = (convertedItem.asset as! AVURLAsset).url
        let (captionData, response) = try fetch(masterURL.deletingLastPathComponent().appendingPathComponent("captions/0.vtt"))
        try expect(response.statusCode == 200 && String(decoding: captionData, as: UTF8.self).contains("feather subtitle test"), "The receiver must be able to fetch the external subtitle text with an MPEG timestamp map")
        let (_, rejectedResponse) = try fetch(masterURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("not-a-session/master.m3u8"))
        try expect(rejectedResponse.statusCode == 404, "The HTTP bridge must reject URLs outside the current unguessable session")
        style.color = style.color == 0xFFFFFF ? 0xFFFF00 : 0xFFFFFF
        view.engine.configureSubtitles(style: style, delay: 0.25)
        try expect(view.engine.nativePlayer.currentItem === convertedItem && view.engine.airplayReady, "Applying settings must keep the AirPlay item and connection intact")
        view.engine.seek(to: 7000)
        try waitUntil("seek across converted segment boundary", timeout: 15) { !view.snapshot.isSeeking && abs(view.snapshot.position - 7000) < 200 }
        view.closeCurrentMedia()
        var closedServer = false
        do { _ = try fetch(masterURL) } catch { closedServer = true }
        try expect(closedServer, "Closing media must stop its HTTP stream")
        print("PASS: HLS conversion, external WebVTT, hot settings and seeking for \(file)")
    }
    view.open([fixtures.appendingPathComponent("video.mkv")])
    try waitUntil("ready before cancelling airplay preparation") { view.snapshot.phase == .playing }
    var cancelledAirPlay: Result<Void, Error>?
    view.engine.prepareAirPlay { cancelledAirPlay = $0 }
    view.closeCurrentMedia()
    try waitUntil("airplay preparation cancellation", timeout: 3) { cancelledAirPlay != nil }
    if case .success = cancelledAirPlay! { throw TestFailure(description: "Closed media must not complete AirPlay preparation") }
    let cancellationAt = Date()
    try waitUntil("cancelled conversion cannot revive media", timeout: 2) { Date().timeIntervalSince(cancellationAt) > 0.5 }
    try expect(view.snapshot.phase == .idle && view.engine.nativePlayer.currentItem == nil && !view.engine.airplayReady, "Cancelled conversion must leave the player empty")
    print("PASS: AirPlay server cleanup and pending conversion cancellation")

    view.open([fixtures.appendingPathComponent("video.mp4")])
    try waitUntil("native playback before sleep simulation") { view.snapshot.phase == .playing && view.snapshot.position > 100 }
    view.engine.prepareForSleep()
    try waitUntil("pause on sleep notification") { view.snapshot.phase == .paused }
    view.engine.resumeAfterWake()
    try waitUntil("resume after wake notification") { view.snapshot.phase == .playing }
    view.togglePlayback()
    try waitUntil("user pause before sleep notification") { view.snapshot.phase == .paused }
    view.engine.prepareForSleep(); view.engine.resumeAfterWake()
    try expect(view.snapshot.phase == .paused, "Wake must preserve an explicit user pause")
    view.engine.seek(to: 3000)
    try waitUntil("ready before simulated receiver failure") { !view.snapshot.isSeeking && abs(view.snapshot.position - 3000) < 100 }
    var recoveryPreparation: Result<Void, Error>?
    view.engine.prepareAirPlay { recoveryPreparation = $0 }
    try waitUntil("prepare recovery stream", timeout: 30) { recoveryPreparation != nil }
    try recoveryPreparation!.get()
    let failedItem = view.engine.nativePlayer.currentItem!
    let originalIssueHandler = view.engine.onPlaybackIssue
    var recoveredIssue = false
    view.engine.onPlaybackIssue = { _ in recoveredIssue = true }
    NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: failedItem)
    try waitUntil("recover receiver failure locally", timeout: 12) { !view.engine.usesNativePlayer && view.snapshot.phase == .paused && abs(view.snapshot.position - 3000) < 150 }
    try expect(recoveredIssue && !view.engine.airplayReady, "A failed stream must return to local playback with its pause and position intact")
    view.engine.onPlaybackIssue = originalIssueHandler
    view.closeCurrentMedia()
    view.engine.resumeAfterWake()
    NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: failedItem)
    try expect(view.snapshot.phase == .idle, "Stale receiver and wake notifications must not reopen closed media")
    print("PASS: sleep/wake intent, local stream recovery and stale receiver notifications")

    var streamChecks: Result<Void, Error>?
    Task { @MainActor in
        do {
            try await checkStreamContinuity(fixtures: fixtures, tools: MediaTools(directory: builtApp.appendingPathComponent("Contents/Helpers")))
            streamChecks = .success(())
        } catch { streamChecks = .failure(error) }
    }
    try waitUntil("audio/video packet continuity across HLS boundaries", timeout: 180) { streamChecks != nil }
    try streamChecks!.get()

    view.open([first, second])
    try waitUntil("first queued file") { view.snapshot.url == first && view.snapshot.phase == .playing && view.snapshot.duration > 0 }
    view.engine.seek(to: view.snapshot.duration)
    try waitUntil("advance automatically") { view.session.current == second && view.snapshot.phase == .playing }
    view.engine.seek(to: view.snapshot.duration)
    try waitUntil("stop after the last file") { view.snapshot.phase == .ended }
    try expect(view.session.current == second, "End must retain the current file")
    view.togglePlayback()
    try waitUntil("replay after the last file") { view.snapshot.phase == .playing && view.snapshot.position < view.snapshot.duration }
    print("PASS: automatic advance and end of queue")

    let activeBeforeRejected = view.snapshot.requestID
    view.open(rejected + [fixtures])
    try expect(view.snapshot.requestID == activeBeforeRejected, "Rejected non-media inputs must preserve current playback")
    view.open([fixtures.appendingPathComponent("invalid.mp4")])
    try waitUntil("invalid file error") { view.snapshot.phase == .failed }
    view.open([first])
    try waitUntil("recover after a decoding error") { view.snapshot.phase == .playing && view.snapshot.position > 0 }
    print("PASS: malformed media and engine recovery")
    }

    let closeItem = NSMenuItem(title: "close current media", action: #selector(PlayerView.closeCurrentMedia), keyEquivalent: "")
    for file in ["video.mp4", "video.avi"] {
        let url = fixtures.appendingPathComponent(file)
        view.open([url])
        try waitUntil("ready before closing \(file)") { view.snapshot.phase == .playing && view.snapshot.position > 150 }
        try expect(view.validateUserInterfaceItem(closeItem), "Close media must be enabled for a loaded file")
        view.showSettings()
        let windowsBeforeClose = NSApp.windows.count
        view.closeCurrentMedia()
        try expect(view.session.current == nil && view.session.files.isEmpty && view.snapshot.phase == .idle, "Close media must clear the queue and playback state")
        try expect(window.isVisible && NSApp.windows.count == windowsBeforeClose && findView("settings.overlay", in: view)!.isHidden, "Closing media must retain the player window and close settings")
        try expect(!(findView("play", in: view)! as! NSButton).isEnabled && !(findView("timeline", in: view)! as! NSSlider).isEnabled && view.engine.nativePlayer.currentItem == nil, "Idle controls must not retain media")
        try expect((findView("airplay", in: view)! as! AVRoutePickerView).player == nil && !view.validateUserInterfaceItem(closeItem), "Idle airplay and close media must be unavailable")
        let idleAt = Date()
        try waitUntil("old callbacks cannot revive closed media", timeout: 2) { Date().timeIntervalSince(idleAt) > 1.2 }
        try expect(view.snapshot.phase == .idle && view.controlsVisible, "The home screen must remain idle with visible controls")
        view.open([url])
        try waitUntil("reopen \(file)") { view.snapshot.phase == .playing && view.snapshot.position > 150 }
        let activeRequest = view.snapshot.requestID
        view.open([URL(string: "https://example.com/not-local.mp4")!])
        try expect(view.session.current == url && view.snapshot.requestID == activeRequest, "Rejected inputs must preserve the active local media")
    }
    for file in ["video.mp4", "video.avi", "video.mp4", "video.avi"] {
        view.open([fixtures.appendingPathComponent(file)])
        view.closeCurrentMedia()
    }
    let cancelledAt = Date()
    try waitUntil("cancel pending native and fallback loads", timeout: 2) { Date().timeIntervalSince(cancelledAt) > 0.6 }
    try expect(view.snapshot.phase == .idle && view.engine.nativePlayer.currentItem == nil, "Cancelled loads must not restart playback")
    print("PASS: close, home screen, cancelled loads, reopening and rejected inputs for both engines")

    view.open([fixtures.appendingPathComponent("video.mp4")])
    try waitUntil("video ready for full-screen interface check") { view.snapshot.phase == .playing && view.snapshot.hasVideo }
    view.togglePlayback()
    try waitUntil("pause full-screen fixture") { view.snapshot.phase == .paused }
    var enteredFullScreen = false
    var exitedFullScreen = false
    let enteredObserver = NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { _ in enteredFullScreen = true }
    let exitedObserver = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in exitedFullScreen = true }
    view.showSettings()
    let normalSettingsWidth = findView("settings.panel", in: view)!.frame.width
    view.closeSettings()
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(volume)
    press("f", code: 3, in: window)
    try waitUntil("enter actual full screen with volume focused", timeout: 15) { enteredFullScreen }
    view.layoutSubtreeIfNeeded()
    try checkTimelinePlayback(in: view)
    try checkSettings(in: view)
    try expect(findView("settings.panel", in: view)!.frame.width > normalSettingsWidth, "Settings must expand horizontally in full screen")
    let fullPlay = findView("play", in: view)!
    let fullAirplay = findView("airplay", in: view)!
    let fullTimelineBackground = findView("timeline.background", in: view)!
    try expect(abs(view.convert(fullAirplay.bounds, from: fullAirplay).maxX - view.convert(fullTimelineBackground.bounds, from: fullTimelineBackground).maxX) < 0.5, "Full screen must preserve airplay's right-edge alignment")
    try expect(view.convert(fullPlay.bounds, from: fullPlay).maxY < view.bounds.midY, "Full screen must keep controls at the bottom")
    // The desktop pointer can physically overlap a full-screen control. Ignore
    // external mouse events during this deterministic inactivity timer check.
    window.ignoresMouseEvents = true
    let trackingSettled = Date()
    try waitUntil("settle full-screen tracking events", timeout: 1) { Date().timeIntervalSince(trackingSettled) > 0.2 }
    view.mediaPointerMoved(over: NSPoint(x: view.bounds.midX, y: view.bounds.midY))
    try waitUntil("full-screen chrome hides with inactivity", timeout: 2) { view.controlsHidden }
    view.mediaPointerMoved()
    try waitUntil("full-screen chrome reappears after movement", timeout: 0.5) { view.controlsVisible }
    window.ignoresMouseEvents = false
    window.toggleFullScreen(nil)
    try waitUntil("leave full screen", timeout: 12) { exitedFullScreen }
    NotificationCenter.default.removeObserver(enteredObserver)
    NotificationCenter.default.removeObserver(exitedObserver)
    print("PASS: controls and Settings in actual macOS full-screen mode")

    var didStop = false
    view.engine.shutDown { didStop = true }
    try waitUntil("engine shutdown without blocking Cocoa") { didStop }
    window.close()
    preferences.removePersistentDomain(forName: preferencesName)
    print("PASS: clean shutdown")
    exit(0)
} catch {
    fputs("FAIL: \(error)\nSnapshot: \(view.snapshot)\n", stderr)
    var didStop = false
    view.engine.shutDown { didStop = true }
    try? waitUntil("shutdown after test failure", timeout: 5) { didStop }
    preferences.removePersistentDomain(forName: preferencesName)
    exit(1)
}
