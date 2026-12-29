import AppKit
import AVKit

final class PlayerView: NSView, AVRoutePickerViewDelegate, NSUserInterfaceValidations {
    let videoView = NSView()
    private(set) var session = PlaybackSession()
    private(set) var snapshot = PlaybackSnapshot()
    var controlsVisible: Bool { visibility.visible }
    var controlsHidden: Bool { [header, playbackControls, volumeDock].allSatisfy { $0.isHidden } }
    var receiverVolumeAvailable: Bool { routeVolume.available }
    private(set) var engine: PlayerEngine!
    var onOpen: (() -> Void)?

    private let header = NSView()
    private let playbackControls = NSView()
    private let volumeDock = NSView()
    private let transport = NSView()
    private let placeholder = NSStackView()
    private let heading = NSTextField(labelWithString: "feather")
    private let hint = NSTextField(labelWithString: "drop a file or press ⌘o")
    private let filenameBackground = NSView()
    private let filename = NSTextField(labelWithString: "feather")
    private let timelineBackdrop = NSView()
    private let timelineHover = NSView()
    private let timelineTime = NSTextField(labelWithString: "")
    private let seek = TimelineSlider()
    private let volumeSlider = VolumeSlider()
    private let routePicker = AVRoutePickerView()
    private let airplayButton = FeatherButton()
    private let routeVolume = RouteVolume()
    private var routeVolumeTimer: Timer?
    private var dropConfirmation: NSAlert?
    private lazy var visibility = ControlsVisibility(views: [header, playbackControls, volumeDock])
    private let playButton = FeatherButton()
    private let backButton = FeatherButton()
    private let forwardButton = FeatherButton()
    private let muteButton = FeatherButton()
    private let settingsButton = FeatherButton()
    private var settingsOverlay: SettingsOverlay!
    private var settingsController: SettingsController!
    private var monitor: Any?
    private var pointerAreas: [(NSView, NSTrackingArea)] = []
    private var pointerControls: [NSView] = []
    private var discardDismissMouseUp = false
    private var interacting: Bool { NSEvent.pressedMouseButtons & 1 != 0 }
    private var handledEnd = false
    private let preferences: UserDefaults

    init(frame: NSRect, pluginDirectory: String, preferences: UserDefaults = .standard) {
        self.preferences = preferences
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        videoView.frame = bounds
        videoView.autoresizingMask = [.width, .height]
        addSubview(videoView)
        configurePlaceholder()
        configureHeader()
        configurePlaybackControls()
        configureVolume()
        routeVolume.onChange = { [weak self] value in
            guard let self, engine?.nativePlayer.isExternalPlaybackActive == true, !interacting else { return }
            volumeSlider.doubleValue = value * 100
            updateMuteIcon()
        }
        configureSettings()
        registerForDraggedTypes([.fileURL])

        engine = PlayerEngine(videoView: videoView, pluginDirectory: pluginDirectory, subtitleStyle: SubtitleStyle(preferences: preferences))
        engine.onUpdate = { [weak self] in self?.update($0) }
        engine.onPlaybackIssue = { [weak self] message in
            guard let self, let window, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = "playback"
            alert.informativeText = message
            alert.addButton(withTitle: "close")
            if let content = alert.window.contentView { FeatherAppearance.apply(to: content) }
            alert.beginSheetModal(for: window)
        }
        volumeSlider.doubleValue = 50
        updateRoutePicker()
        engine.setVolume(volumeSlider.integerValue, muted: preferences.bool(forKey: "muted"))
        applySettings()
        updateMuteIcon()
        playButton.isEnabled = false
        backButton.isEnabled = false
        forwardButton.isEnabled = false
        seek.isEnabled = false
        installEventMonitor()
        visibility.onHide = { [weak self] in
            guard let self, window?.isKeyWindow == true, snapshot.hasVideo, settingsOverlay.isHidden else { return }
            let point = convert(window!.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(point) && !pointerControls.contains(where: { self.convert($0.bounds, from: $0).contains(point) }) { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    deinit {
        routeVolumeTimer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.level = preferences.bool(forKey: "onTop") ? .floating : .normal
    }

    override func updateTrackingAreas() {
        for (view, area) in pointerAreas { view.removeTrackingArea(area) }
        pointerAreas.removeAll()
        for view in [self] + pointerControls {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .enabledDuringMouseDrag], owner: self, userInfo: nil)
            view.addTrackingArea(area)
            pointerAreas.append((view, area))
        }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { mediaPointerMoved(over: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) { mediaPointerMoved(over: point) }
        else { visibility.setHovered(false) }
    }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: bounds.height - 50, width: bounds.width, height: 50)
        let width = min(840, bounds.width * 0.75)
        playbackControls.frame = NSRect(x: bounds.midX - (width + 24) / 2, y: 16, width: width + 24, height: 96)
        timelineBackdrop.frame = NSRect(x: 0, y: 40, width: width + 24, height: 20)
        seek.frame = NSRect(x: 12, y: 43, width: width, height: 14)
        transport.frame = NSRect(x: playbackControls.bounds.midX - 56, y: 0, width: 112, height: 32)
        backButton.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
        playButton.frame = NSRect(x: 40, y: 0, width: 32, height: 32)
        forwardButton.frame = NSRect(x: 80, y: 0, width: 32, height: 32)
        routePicker.frame = NSRect(x: timelineBackdrop.frame.maxX - 32, y: 0, width: 32, height: 32)
        airplayButton.frame = routePicker.frame
        volumeDock.frame = NSRect(x: bounds.width - 55, y: bounds.midY - 80, width: 30, height: 160)
        volumeSlider.frame = NSRect(x: 7, y: 36, width: 16, height: 120)
        muteButton.frame = NSRect(x: 1, y: 0, width: 28, height: 28)
        placeholder.frame = NSRect(x: 24, y: session.current == nil ? bounds.midY - 40 : min(bounds.height - 110, bounds.midY + 108), width: bounds.width - 48, height: 68)
        settingsOverlay.frame = bounds
        updateTimelineHover(seek.hoverFraction)
    }

    func open(_ urls: [URL]) {
        var candidate = PlaybackSession()
        candidate.replace(with: urls)
        guard candidate.current != nil else { return }
        cancelDropConfirmation()
        session = candidate
        loadCurrent()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func loadCurrent() {
        guard let url = session.current else { return }
        if !engine.nativePlayer.isExternalPlaybackActive { routeVolume.clear() }
        handledEnd = false
        snapshot = PlaybackSnapshot(url: url, phase: .loading)
        heading.stringValue = url.lastPathComponent.lowercased()
        hint.stringValue = "opening…"
        filename.attributedStringValue = FeatherAppearance.overlayText(url.lastPathComponent.lowercased(), size: 11)
        filename.toolTip = url.path
        window?.title = "\(url.lastPathComponent.lowercased()) — feather"
        placeholder.isHidden = false
        playButton.isEnabled = true
        seek.isEnabled = false
        seek.doubleValue = 0
        timelineHover.isHidden = true
        needsLayout = true
        engine.load(url)
        visibility.setActive(true)
        visibility.resume()
    }

    private func update(_ snapshot: PlaybackSnapshot) {
        guard snapshot.url == session.current else { return }
        self.snapshot = snapshot
        if snapshot.phase == .ended, !handledEnd {
            handledEnd = true
            if preferences.bool(forKey: "repeatFile") { loadCurrent(); return }
            if session.advance(by: 1) != nil { loadCurrent(); return }
        }
        let playing = snapshot.phase == .playing
        playButton.isEnabled = snapshot.url != nil
        playButton.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: playing ? "pause" : "play")
        playButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        playButton.toolTip = playing ? "pause (space)" : "play (space)"
        playButton.setAccessibilityLabel(playing ? "pause" : "play")
        seek.duration = snapshot.duration
        if !seek.isScrubbing { seek.doubleValue = snapshot.duration > 0 ? Double(snapshot.position) / Double(snapshot.duration) : 0 }
        seek.isEnabled = snapshot.seekable && snapshot.duration > 0
        backButton.isEnabled = seek.isEnabled
        forwardButton.isEnabled = seek.isEnabled
        seek.setAccessibilityValueDescription("\(playbackTime(snapshot.position)) of \(playbackTime(snapshot.duration))")
        updateTimelineHover(seek.hoverFraction)
        placeholder.isHidden = snapshot.hasVideo && snapshot.phase != .failed
        if session.current != nil { hint.stringValue = snapshot.phase == .failed ? "unable to play this file. open another file with ⌘o." : snapshot.phase == .loading ? "opening…" : "audio" }
        settingsController.updateTracks(snapshot)
        visibility.setActive(snapshot.url != nil && snapshot.phase != .failed)
        updateRoutePicker()
    }

    private func updateRoutePicker() {
        let external = engine.nativePlayer.isExternalPlaybackActive
        if external { routeVolume.synchronize() }
        let adjustable = !external || routeVolume.available
        if volumeSlider.isEnabled != adjustable { volumeSlider.isEnabled = adjustable; volumeSlider.needsDisplay = true }
        volumeSlider.toolTip = adjustable ? "volume" : "adjust volume on your tv or receiver"
        let player = engine.nativePlayer.currentItem != nil ? engine.nativePlayer : nil
        if routePicker.player !== player { routePicker.player = player }
        routePicker.alphaValue = engine.usesNativePlayer ? 1 : 0.35
        routePicker.toolTip = "airplay"
        routePicker.subviews.compactMap { $0 as? NSControl }.forEach { $0.isEnabled = engine.usesNativePlayer }
        routePicker.isHidden = !engine.airplayReady
        airplayButton.isHidden = engine.airplayReady
        airplayButton.isEnabled = snapshot.url != nil && snapshot.phase != .failed && !engine.isPreparingAirPlay
    }

    private func configurePlaceholder() {
        heading.font = FeatherAppearance.font(20)
        heading.textColor = FeatherAppearance.gray
        heading.lineBreakMode = .byTruncatingMiddle
        hint.font = FeatherAppearance.font(11)
        hint.textColor = NSColor(white: 0.42, alpha: 1)
        placeholder.orientation = .vertical
        placeholder.alignment = .centerX
        placeholder.spacing = 10
        placeholder.addArrangedSubview(heading)
        placeholder.addArrangedSubview(hint)
        addSubview(placeholder)
    }

    private func prepareOverlay(_ view: NSView) {
        view.wantsLayer = true
        addSubview(view)
    }

    private func configureHeader() {
        prepareOverlay(header)
        configure(settingsButton, symbol: "gearshape", label: "settings (⌘,)", action: #selector(showSettings))
        settingsButton.identifier = .init("header.settings")
        filename.font = FeatherAppearance.font(11)
        filename.attributedStringValue = FeatherAppearance.overlayText("feather", size: 11)
        filename.textColor = FeatherAppearance.gray
        filename.lineBreakMode = .byTruncatingMiddle
        let fullscreen = button(symbol: "arrow.up.left.and.arrow.down.right", label: "full screen (f)", action: #selector(toggleFullscreen))
        let minimize = button(symbol: "minus", label: "minimize", action: #selector(minimizeWindow))
        let close = button(symbol: "xmark", label: "close", action: #selector(closeWindow))
        fullscreen.identifier = .init("header.fullscreen")
        minimize.identifier = .init("header.minimize")
        close.identifier = .init("header.close")
        FeatherAppearance.controlBackground(filenameBackground)
        filenameBackground.identifier = .init("filename.background")
        filename.translatesAutoresizingMaskIntoConstraints = false
        filenameBackground.addSubview(filename)
        NSLayoutConstraint.activate([
            filename.leadingAnchor.constraint(equalTo: filenameBackground.leadingAnchor, constant: 10),
            filename.trailingAnchor.constraint(equalTo: filenameBackground.trailingAnchor, constant: -10),
            filename.centerYAnchor.constraint(equalTo: filenameBackground.centerYAnchor),
            filenameBackground.heightAnchor.constraint(equalToConstant: 28),
        ])
        pointerControls += [settingsButton, filenameBackground, fullscreen, minimize, close]
        let row = NSStackView(views: [settingsButton, filenameBackground, NSView(), fullscreen, minimize, close])
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            row.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        filename.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func configurePlaybackControls() {
        prepareOverlay(playbackControls)
        seek.minValue = 0
        seek.maxValue = 1
        seek.target = self
        seek.action = #selector(seekChanged)
        seek.isContinuous = false
        seek.toolTip = "drag the marker or hold shift for precise seeking; arrow keys adjust 1 second"
        seek.focusRingType = .none
        seek.setAccessibilityLabel("playback position")
        seek.identifier = .init("timeline")
        timelineBackdrop.identifier = .init("timeline.background")
        FeatherAppearance.controlBackground(timelineBackdrop)
        playbackControls.addSubview(timelineBackdrop)
        playbackControls.addSubview(seek)
        seek.onHover = { [weak self] in self?.updateTimelineHover($0) }
        timelineHover.identifier = .init("timeline.hover")
        timelineHover.isHidden = true
        FeatherAppearance.controlBackground(timelineHover)
        timelineTime.identifier = .init("timeline.time")
        timelineTime.font = FeatherAppearance.font(11)
        timelineTime.textColor = FeatherAppearance.gray
        timelineTime.alignment = .center
        timelineHover.addSubview(timelineTime)
        playbackControls.addSubview(timelineHover)
        playbackControls.addSubview(transport)
        configure(playButton, symbol: "play.fill", label: "play", action: #selector(togglePlayback), fixedSize: false)
        playButton.contentTintColor = FeatherAppearance.gray
        playButton.identifier = .init("play")
        for (button, symbol, label, action, id) in [(backButton, "gobackward", "back 5 seconds", #selector(backFiveSeconds), "back5"), (forwardButton, "goforward", "forward 5 seconds", #selector(forwardFiveSeconds), "forward5")] {
            configure(button, symbol: symbol, label: label, action: action, fixedSize: false)
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
            button.identifier = .init(id)
        }
        [backButton, playButton, forwardButton].forEach { transport.addSubview($0) }
        routePicker.identifier = .init("airplay")
        routePicker.setAccessibilityLabel("airplay")
        routePicker.delegate = self
        routePicker.isRoutePickerButtonBordered = false
        routePicker.setRoutePickerButtonColor(FeatherAppearance.gray, for: .normal)
        routePicker.setRoutePickerButtonColor(FeatherAppearance.gray, for: .active)
        FeatherAppearance.controlBackground(routePicker)
        playbackControls.addSubview(routePicker)
        configure(airplayButton, symbol: "airplayvideo", label: "airplay", action: #selector(showAirPlay), fixedSize: false)
        airplayButton.identifier = .init("airplay.prepare")
        playbackControls.addSubview(airplayButton)
        pointerControls += [timelineBackdrop, backButton, playButton, forwardButton, routePicker, airplayButton]
    }

    private func updateTimelineHover(_ fraction: CGFloat?) {
        guard let fraction, snapshot.duration > 0, settingsOverlay?.isHidden != false else {
            timelineHover.isHidden = true
            return
        }
        timelineTime.stringValue = "\(playbackTime(seek.previewPosition ?? snapshot.position)) / \(playbackTime(snapshot.duration))"
        let width = ceil(timelineTime.intrinsicContentSize.width) + 16
        let x = min(playbackControls.bounds.width - width, max(0, seek.frame.minX + fraction * seek.frame.width - width / 2))
        timelineHover.frame = NSRect(x: x, y: timelineBackdrop.frame.maxY + 8, width: width, height: 28)
        timelineTime.frame = NSRect(x: 8, y: 7, width: width - 16, height: 14)
        timelineHover.isHidden = false
    }

    private func configureVolume() {
        prepareOverlay(volumeDock)
        FeatherAppearance.controlBackground(volumeDock, radius: 12)
        volumeSlider.minValue = 0
        volumeSlider.maxValue = 100
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeChanged)
        volumeSlider.isContinuous = true
        volumeSlider.focusRingType = .none
        volumeSlider.setAccessibilityLabel("volume")
        volumeSlider.identifier = .init("volume")
        configure(muteButton, symbol: "speaker.wave.2", label: "mute (m)", action: #selector(toggleMute), fixedSize: false)
        volumeDock.addSubview(volumeSlider)
        volumeDock.addSubview(muteButton)
        pointerControls.append(volumeDock)
    }

    private func configureSettings() {
        settingsController = SettingsController(preferences: preferences)
        settingsController.onApply = { [weak self] in self?.applySettings(); self?.closeSettings() }
        settingsController.onOpen = { [weak self] in self?.closeSettings(); self?.onOpen?() }
        settingsController.onLoadSubtitle = { [weak self] in self?.closeSettings(); self?.openSubtitlePanel() }
        settingsController.onSubtitleTrack = { [weak self] in self?.engine.selectSubtitle($0) }
        settingsOverlay = SettingsOverlay(controller: settingsController)
        settingsOverlay.onDismiss = { [weak self] in self?.closeSettings() }
        settingsOverlay.isHidden = true
        addSubview(settingsOverlay)
    }

    private func applySettings() {
        let savedRate = preferences.object(forKey: "rate") as? Double ?? 1
        engine.setRate(Float([0.5, 0.75, 1, 1.25, 1.5, 2].contains(savedRate) ? savedRate : 1))
        engine.configureSubtitles(style: SubtitleStyle(preferences: preferences), delay: preferences.double(forKey: "subtitles.delay"))
        window?.level = preferences.bool(forKey: "onTop") ? .floating : .normal
    }

    private func openSubtitlePanel() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = "load subtitles"
        panel.prompt = "load"
        panel.canChooseDirectories = false
        let requestID = snapshot.requestID
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, snapshot.requestID == requestID, session.current != nil else { return }
            if response == .OK, let url = panel.url { engine.loadSubtitle(url) }
        }
        if let content = panel.contentView { FeatherAppearance.apply(to: content) }
    }

    private func button(symbol: String, label: String, action: Selector) -> NSButton {
        let button = FeatherButton()
        configure(button, symbol: symbol, label: label, action: action)
        return button
    }
    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector, fixedSize: Bool = true) {
        button.cell = NSButtonCell()
        button.setButtonType(.momentaryPushIn)
        button.title = ""
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.font = FeatherAppearance.font(12)
        button.contentTintColor = FeatherAppearance.gray
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        FeatherAppearance.controlBackground(button)
        if fixedSize {
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
    }

    private func updateMuteIcon() {
        let muted = preferences.bool(forKey: "muted") || volumeSlider.integerValue == 0
        muteButton.image = NSImage(systemSymbolName: muted ? "speaker.slash" : "speaker.wave.2", accessibilityDescription: muted ? "unmute" : "mute")
        muteButton.setAccessibilityLabel(muted ? "unmute" : "mute")
    }

    @objc func closeCurrentMedia() {
        cancelDropConfirmation()
        routeVolume.clear()
        routeVolumeTimer?.invalidate(); routeVolumeTimer = nil
        session.replace(with: [])
        handledEnd = false
        settingsOverlay.isHidden = true
        timelineHover.isHidden = true
        heading.stringValue = "feather"
        hint.stringValue = "drop a file or press ⌘o"
        filename.attributedStringValue = FeatherAppearance.overlayText("feather", size: 11)
        filename.toolTip = nil
        window?.title = "feather"
        window?.makeFirstResponder(nil)
        NSCursor.setHiddenUntilMouseMoves(false)
        engine.close()
        visibility.setActive(false)
        visibility.resume()
        needsLayout = true
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(closeCurrentMedia) ? session.current != nil : true
    }

    @objc func togglePlayback() { guard session.current != nil else { return }; engine.toggle() }
    @objc private func showAirPlay() {
        guard session.current != nil, !engine.isPreparingAirPlay else { return }
        let request = snapshot.requestID
        visibility.hold(true)
        airplayButton.isEnabled = false
        engine.prepareAirPlay { [weak self] result in
            guard let self else { return }
            visibility.hold(false)
            guard snapshot.requestID == request else { return }
            updateRoutePicker()
            switch result {
            case .success:
                guard settingsOverlay.isHidden else { return }
                openNativeRoutePicker()
            case .failure(let error):
                guard !(error is CancellationError), let window else { return }
                let alert = NSAlert()
                alert.messageText = "unable to start airplay"
                alert.informativeText = String(error.localizedDescription.prefix(300))
                alert.addButton(withTitle: "close")
                if let content = alert.window.contentView { FeatherAppearance.apply(to: content) }
                alert.beginSheetModal(for: window)
            }
        }
    }
    @objc func backFiveSeconds() { engine.seek(to: snapshot.position - 5000) }
    @objc func forwardFiveSeconds() { engine.seek(to: snapshot.position + 5000) }
    @objc func closeWindow() { window?.close() }
    @objc func minimizeWindow() { window?.miniaturize(nil) }
    @objc func toggleFullscreen() { window?.toggleFullScreen(nil) }
    @objc func nextFile() { if session.advance(by: 1) != nil { loadCurrent() } }
    @objc func previousFile() {
        if snapshot.position > 3000 { engine.seek(to: 0) }
        else if session.advance(by: -1) != nil { loadCurrent() }
    }
    @objc func showSettings() {
        guard settingsOverlay.isHidden else { return }
        settingsController.refresh(snapshot)
        NSCursor.setHiddenUntilMouseMoves(false)
        settingsOverlay.isHidden = false
        visibility.suspend()
        timelineHover.isHidden = true
        settingsOverlay.needsLayout = true
        layoutSubtreeIfNeeded()
        settingsOverlay.scrollToTop()
        window?.makeFirstResponder(nil)
    }
    @objc func closeSettings() {
        settingsOverlay.isHidden = true
        visibility.resume()
        if let window { mediaPointerMoved(over: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
        window?.makeFirstResponder(nil)
    }
    @objc private func seekChanged() { engine.seek(to: Int64((seek.doubleValue * Double(snapshot.duration)).rounded())) }
    @objc private func volumeChanged() {
        guard volumeSlider.isEnabled else { return }
        if engine.nativePlayer.isExternalPlaybackActive {
            guard routeVolume.set(volumeSlider.doubleValue / 100) else { return }
        }
        preferences.set(volumeSlider.integerValue == 0, forKey: "muted")
        engine.setVolume(volumeSlider.integerValue, muted: volumeSlider.integerValue == 0)
        updateMuteIcon()
    }
    @objc func toggleMute() {
        let muted = !preferences.bool(forKey: "muted") && volumeSlider.integerValue > 0
        if volumeSlider.integerValue == 0 {
            volumeSlider.doubleValue = 50
            if engine.nativePlayer.isExternalPlaybackActive { routeVolume.set(0.5) }
        }
        preferences.set(muted, forKey: "muted")
        engine.setVolume(volumeSlider.integerValue, muted: muted)
        updateMuteIcon()
    }

    private func installEventMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .keyDown]) { [weak self] event in
            guard let self, event.window === window else { return event }
            if event.type == .leftMouseDown { discardDismissMouseUp = false }
            if event.type == .leftMouseUp && discardDismissMouseUp {
                discardDismissMouseUp = false
                return nil
            }
            if !settingsOverlay.isHidden {
                if event.type == .leftMouseDown {
                    let point = settingsOverlay.convert(event.locationInWindow, from: nil)
                    if !settingsOverlay.containsPanelPoint(point) {
                        discardDismissMouseUp = true
                        closeSettings()
                        return nil
                    }
                }
                if event.type == .keyDown && event.keyCode == 53 { closeSettings(); return nil }
                return event
            }
            if event.type == .mouseMoved || event.type == .leftMouseDragged { mediaPointerMoved(over: convert(event.locationInWindow, from: nil)) }
            if event.type == .keyDown { visibility.activity() }
            switch event.type {
            case .leftMouseDown:
                let point = convert(event.locationInWindow, from: nil)
                if !playbackControls.frame.contains(point) && !volumeDock.frame.contains(point) {
                    if event.clickCount == 2 { toggleFullscreen(); return nil }
                    if header.frame.contains(point), header.hitTest(convert(point, to: header)) is NSTextField {
                        window?.performDrag(with: event)
                        return nil
                    }
                }
            case .keyDown:
                if event.modifierFlags.contains(.command) || NSApp.modalWindow != nil { return event }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case " ": if !event.isARepeat { togglePlayback() }; return nil
                case "m": if !event.isARepeat { toggleMute() }; return nil
                case "f": if !event.isARepeat { toggleFullscreen() }; return nil
                default: break
                }
                switch event.keyCode {
                case 123, 124:
                    if window?.firstResponder === seek || event.modifierFlags.contains(.shift) { seek.step(seconds: event.keyCode == 123 ? -1 : 1) }
                    else if event.keyCode == 123 { backFiveSeconds() } else { forwardFiveSeconds() }
                    return nil
                case 125, 126:
                    if volumeSlider.isEnabled {
                        volumeSlider.doubleValue = min(100, max(0, volumeSlider.doubleValue + (event.keyCode == 125 ? -5 : 5)))
                        volumeChanged()
                    }
                    return nil
                case 53: if window?.styleMask.contains(.fullScreen) == true { toggleFullscreen(); return nil }
                default: break
                }
            default: break
            }
            return event
        }
    }

    func mediaPointerMoved(over point: NSPoint? = nil) {
        guard settingsOverlay.isHidden else { return }
        visibility.setHovered(point.map { position in pointerControls.contains { convert($0.bounds, from: $0).contains(position) } } ?? false)
        visibility.activity()
    }
    private func openNativeRoutePicker() {
        routePicker.layoutSubtreeIfNeeded()
        func button(in view: NSView) -> NSButton? {
            if let button = view as? NSButton { return button }
            return view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        button(in: routePicker)?.performClick(nil)
    }

    private func captureRouteVolume() {
        routeVolume.capture(from: NSApp.windows, excluding: window)
    }

    func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        routeVolume.clear()
        visibility.hold(true)
        routeVolumeTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.captureRouteVolume() }
        routeVolumeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        captureRouteVolume()
        routeVolumeTimer?.invalidate(); routeVolumeTimer = nil
        visibility.hold(false)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard urls.contains(where: MediaFiles.accepts) || (session.current != nil && urls.contains(where: MediaFiles.acceptsSubtitle)) else { return [] }
        layer?.borderColor = FeatherAppearance.gray.cgColor
        layer?.borderWidth = 1
        return .copy
    }
    private func cancelDropConfirmation() {
        let sheet = dropConfirmation?.window
        dropConfirmation = nil
        if let sheet { window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { layer?.borderWidth = 0 }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        layer?.borderWidth = 0
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return handleDroppedFiles(urls)
    }

    @discardableResult func handleDroppedFiles(_ urls: [URL]) -> Bool {
        let media = urls.filter(MediaFiles.accepts)
        let subtitle = urls.first(where: MediaFiles.acceptsSubtitle)
        guard !media.isEmpty else {
            guard session.current != nil, let subtitle else { return false }
            engine.loadSubtitle(subtitle)
            return true
        }
        func playDrop() {
            open(media)
            if let subtitle { engine.loadSubtitle(subtitle) }
        }
        guard session.current != nil else { playDrop(); return true }
        guard let window, window.attachedSheet == nil else { return false }
        let request = snapshot.requestID
        let alert = NSAlert()
        alert.messageText = "play this file?"
        alert.informativeText = media[0].lastPathComponent
        alert.addButton(withTitle: "play")
        alert.addButton(withTitle: "cancel").keyEquivalent = "\u{1b}"
        dropConfirmation = alert
        if let content = alert.window.contentView { FeatherAppearance.apply(to: content) }
        alert.beginSheetModal(for: window) { [weak self, weak alert] response in
            guard let self, let alert, dropConfirmation === alert else { return }
            dropConfirmation = nil
            guard response == .alertFirstButtonReturn, snapshot.requestID == request else { return }
            open(media)
            if let subtitle { engine.loadSubtitle(subtitle) }
        }
        return true
    }
}
