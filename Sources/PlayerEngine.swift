import AppKit
import AVFoundation

struct PlaybackSnapshot {
    enum Phase { case idle, loading, playing, paused, stopped, ended, failed }
    var url: URL?
    var phase: Phase = .idle
    var position: Int64 = 0
    var duration: Int64 = 0
    var seekable = false
    var hasVideo = false
    var subtitleTracks: [SubtitleTrack] = []
    var subtitleID: Int32 = -1
    var subtitleDelay: Int64 = 0
    var requestID: UUID?
    var isBuffering = false
    var isSeeking = false
}

final class PlayerEngine {
    var onUpdate: ((PlaybackSnapshot) -> Void)?
    let nativePlayer = AVPlayer()
    private(set) var usesNativePlayer = false
    private var usingFallback = false
    private let nativeSurface = NSView()
    private let fallbackSurface = NSView()
    private let pluginDirectory: String
    private var fallback: VLCPlaybackEngine?
    private var snapshot = PlaybackSnapshot()
    private var loadTask: Task<Void, Never>?
    private var generation = UUID()
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var selectionGroup: AVMediaSelectionGroup?
    private var wantsToPlay = true
    private var ended = false
    private var rate: Float = 1
    private var volume = 50
    private var muted = false
    private var subtitleStyle: SubtitleStyle
    private var subtitleDelay: Double = 0
    private let tools: MediaTools
    private let captionOverlay: CaptionOverlay
    private var captionStore = CaptionStore()
    private var mediaInfo: MediaInfo?
    private var inspectionTask: Task<Void, Never>?
    private var indexTask: Task<[Double]?, Never>?
    private var subtitleTask: Task<Void, Never>?
    private var airplayTask: Task<Void, Never>?
    private var externalSubtitle: URL?
    private var selectedSubtitle: Int32 = -1
    private var originalTracks: [SubtitleTrack] = []
    private var bridge: AirPlayBridge?
    private var previousBridge: AirPlayBridge?
    private var bridgeReady = false
    private var nativeRestoring = false
    private var airplayCompletion: ((Result<Void, Error>) -> Void)?
    private var continueAirPlay = false
    private var transportObserver: NSKeyValueObservation?
    private var externalObserver: NSKeyValueObservation?
    private var failureObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var nativeHasStarted = false
    private var wasExternal = false
    private var lastAirPlayPosition: Int64 = 0
    private var sleepState: (request: UUID, resume: Bool)?
    private var sleepNetworkError: Error?
    private var pendingSeek: (id: UUID, position: Int64)?
    var onPlaybackIssue: ((String) -> Void)?
    var isPreparingAirPlay: Bool { airplayCompletion != nil }
    var airplayReady: Bool { bridgeReady && usesNativePlayer }
    var airplayDiagnostics: String { bridge?.diagnostics ?? "no stream" }
    var airplayCopiesVideo: Bool { bridge?.copiesVideo == true }
    func airplayCacheMetrics() async -> String { await bridge?.cacheMetrics() ?? "no stream" }

    init(videoView: NSView, pluginDirectory: String, subtitleStyle: SubtitleStyle) {
        self.pluginDirectory = pluginDirectory
        self.subtitleStyle = subtitleStyle
        tools = MediaTools(directory: URL(fileURLWithPath: pluginDirectory).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers"))
        captionOverlay = CaptionOverlay(style: subtitleStyle)
        for surface in [fallbackSurface, nativeSurface] {
            surface.frame = videoView.bounds
            surface.autoresizingMask = [.width, .height]
            videoView.addSubview(surface)
        }
        captionOverlay.frame = videoView.bounds
        captionOverlay.autoresizingMask = [.width, .height]
        videoView.addSubview(captionOverlay)
        nativeSurface.wantsLayer = true
        let layer = AVPlayerLayer(player: nativePlayer)
        layer.videoGravity = .resizeAspect
        nativeSurface.layer = layer
        nativePlayer.allowsExternalPlayback = true
        nativePlayer.volume = 0.5
        timeObserver = nativePlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] _ in self?.publishNative() }
        externalObserver = nativePlayer.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] player, _ in
            guard let self else { return }
            let active = player.isExternalPlaybackActive, item = player.currentItem
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let disconnected = wasExternal && !active
                wasExternal = active
                if active { PlaybackLog.record("airplay.connected") }
                if disconnected {
                    let request = generation
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        guard let self, generation == request, nativePlayer.currentItem === item, !nativePlayer.isExternalPlaybackActive, bridgeReady, !ended, sleepState == nil else { return }
                        snapshot.position = lastAirPlayPosition
                        recoverAirPlay(MediaError.networkChanged, announce: false)
                    }
                }
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.prepareForSleep() },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.resumeAfterWake() },
        ]
    }

    func load(_ url: URL) {
        guard MediaFiles.accepts(url) else { return }
        continueAirPlay = nativePlayer.isExternalPlaybackActive
        inspectionTask?.cancel(); indexTask?.cancel(); indexTask = nil; subtitleTask?.cancel(); airplayTask?.cancel()
        sleepState = nil; sleepNetworkError = nil; lastAirPlayPosition = 0
        if continueAirPlay && bridgeReady {
            previousBridge?.stop()
            previousBridge = bridge
        } else { bridge?.stop() }
        bridge = nil; bridgeReady = false
        finishAirPlay(.failure(CancellationError()))
        mediaInfo = nil; externalSubtitle = nil; selectedSubtitle = -1; originalTracks = []
        captionStore = CaptionStore()
        captionStore.update(delay: subtitleDelay)
        captionOverlay.text = ""
        loadTask?.cancel()
        generation = UUID()
        let request = generation
        stopNative(clear: !continueAirPlay)
        fallback?.stop()
        snapshot = PlaybackSnapshot(url: url, phase: .loading, requestID: request)
        wantsToPlay = true
        ended = false
        usesNativePlayer = false
        usingFallback = false
        onUpdate?(snapshot)
        inspectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let info = try await tools.inspect(url)
                guard !Task.isCancelled, generation == request else { return }
                installInfo(info)
                if info.canCopyVideo {
                    indexTask = Task { [tools] in try? await tools.segmentBoundaries(url, info: info) }
                }
                if continueAirPlay { prepareAirPlay { _ in } }
            } catch { /* Native and fallback playback can continue without conversion metadata. */ }
        }
        let nativeFormats: Set<String> = ["mp4", "m4v", "mov", "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac"]
        guard !continueAirPlay, nativeFormats.contains(url.pathExtension.lowercased()) else { startFallback(); return }
        loadTask = Task { @MainActor [weak self] in
            let asset = AVURLAsset(url: url)
            do {
                let playable = try await asset.load(.isPlayable)
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                let group = try await asset.loadMediaSelectionGroup(for: .legible)
                guard let self, !Task.isCancelled, generation == request else { return }
                if playable {
                    startNative(asset: asset, hasVideo: !videoTracks.isEmpty, group: group)
                } else { startFallback() }
            } catch {
                guard let self, !Task.isCancelled, generation == request else { return }
                startFallback()
            }
        }
    }

    private func startNative(asset: AVAsset, hasVideo: Bool, group: AVMediaSelectionGroup?, position: Int64 = 0, prepared: Bool = false) {
        stopNative(clear: false)
        usesNativePlayer = true
        usingFallback = false
        nativeSurface.isHidden = false
        fallbackSurface.isHidden = true
        snapshot.hasVideo = hasVideo
        selectionGroup = group
        let item = AVPlayerItem(asset: asset)
        applyNativeCaptionStyle(item)
        item.preferredForwardBufferDuration = 6
        nativeRestoring = position > 0 || prepared
        nativePlayer.replaceCurrentItem(with: item)
        nativePlayer.volume = Float(volume) / 100
        nativePlayer.isMuted = muted
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, usesNativePlayer, nativePlayer.currentItem === item else { return }
                if item.status == .failed {
                    if prepared { recoverAirPlay(item.error ?? MediaError.invalid, announce: true) }
                    else { startFallback(restoring: true) }
                }
                else if item.status == .readyToPlay && !nativeHasStarted {
                    nativeHasStarted = true
                    if nativeRestoring {
                        nativePlayer.seek(to: CMTime(value: position, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                            DispatchQueue.main.async {
                                guard let self, finished, self.nativePlayer.currentItem === item else { return }
                                self.nativeRestoring = false
                                self.fallback?.stop()
                                self.updateNativeSelection()
                                self.nativeHasStarted = true
                                self.observeTransport(item)
                                if self.wantsToPlay { self.nativePlayer.playImmediately(atRate: self.rate) }
                                self.publishNative()
                                if prepared { self.bridgeReady = true; self.finishAirPlay(.success(())) }
                            }
                        }
                    } else {
                        updateNativeSelection()
                        nativeHasStarted = true
                        observeTransport(item)
                        if wantsToPlay { nativePlayer.playImmediately(atRate: rate) }
                        publishNative()
                    }
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            guard let self, usesNativePlayer, nativePlayer.currentItem === item else { return }
            let duration = item.duration.seconds
            guard duration.isFinite, nativePlayer.currentTime().seconds >= duration - 0.25 else { return }
            ended = true
            publishNative()
        }
        failureObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
            guard let self, usesNativePlayer, nativePlayer.currentItem === item else { return }
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? MediaError.invalid
            if bridge != nil { recoverAirPlay(error, announce: true) }
            else { PlaybackLog.record("native.playback.failed", error.localizedDescription); startFallback(restoring: true) }
        }
    }

    private func stopNative(clear: Bool = true) {
        pendingSeek = nil
        snapshot.isSeeking = false
        transportObserver = nil
        statusObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver); self.failureObserver = nil }
        nativeHasStarted = false
        nativePlayer.pause()
        if clear { nativePlayer.replaceCurrentItem(with: nil) }
        selectionGroup = nil
        nativeRestoring = false
    }

    private func observeTransport(_ item: AVPlayerItem) {
        transportObserver = nativePlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            DispatchQueue.main.async { [weak self] in
                guard let self, nativeHasStarted, usesNativePlayer, !nativeRestoring, nativePlayer.currentItem === item,
                      status == nativePlayer.timeControlStatus, sleepState == nil, pendingSeek == nil else { return }
                if nativePlayer.isExternalPlaybackActive {
                    if status == .playing { wantsToPlay = true }
                    else if status == .paused && !ended { wantsToPlay = false }
                }
                publishNative()
            }
        }
    }

    private func startFallback(restoring: Bool = false, subtitle: URL? = nil) {
        guard let url = snapshot.url else { return }
        let position = restoring ? snapshot.position : 0
        let paused = !wantsToPlay
        let subtitleIndex: Int?
        if mediaInfo != nil || externalSubtitle != nil {
            if let index = mediaInfo?.subtitles.firstIndex(where: { $0.id == selectedSubtitle && !$0.text }) { subtitleIndex = index }
            else { subtitleIndex = -1 }
        } else { subtitleIndex = nil }
        usesNativePlayer = false
        usingFallback = true
        stopNative(clear: !continueAirPlay)
        nativeSurface.isHidden = true
        fallbackSurface.isHidden = false
        if fallback == nil {
            let engine = VLCPlaybackEngine(videoView: fallbackSurface, pluginDirectory: pluginDirectory, subtitleStyle: subtitleStyle)
            engine.onUpdate = { [weak self] state in
                guard let self, usingFallback, state.url == snapshot.url, state.requestID == generation else { return }
                originalTracks = state.subtitleTracks
                snapshot = state
                publishSnapshot()
            }
            fallback = engine
        }
        fallback?.setRate(rate)
        fallback?.setVolume(volume, muted: muted)
        fallback?.load(url, position: position, paused: paused, subtitle: subtitle, subtitleIndex: subtitleIndex, style: subtitleStyle, delay: subtitleDelay, requestID: generation)
    }

    func toggle() {
        sleepState = nil
        guard snapshot.url != nil else { return }
        if !usesNativePlayer && !usingFallback { wantsToPlay.toggle(); return }
        guard usesNativePlayer else { wantsToPlay.toggle(); fallback?.toggle(); return }
        if ended {
            let request = generation
            wantsToPlay = true
            nativePlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                DispatchQueue.main.async {
                    guard let self, finished, self.usesNativePlayer, self.generation == request else { return }
                    self.ended = false
                    if self.wantsToPlay { self.nativePlayer.playImmediately(atRate: self.rate) }
                    self.publishNative()
                }
            }
            return
        }
        wantsToPlay.toggle()
        if wantsToPlay { nativePlayer.playImmediately(atRate: rate) } else { nativePlayer.pause() }
        publishNative()
    }

    func seek(to position: Int64) {
        guard usesNativePlayer else { if usingFallback { fallback?.seek(to: position) }; return }
        guard snapshot.seekable, let item = nativePlayer.currentItem else { return }
        let value = max(0, min(position, snapshot.duration))
        let id = UUID()
        pendingSeek = (id, value)
        item.cancelPendingSeeks()
        ended = value >= snapshot.duration && snapshot.duration > 0
        publishNative()
        nativePlayer.seek(to: CMTime(value: value, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.nativePlayer.currentItem === item, self.pendingSeek?.id == id else { return }
                self.pendingSeek = nil
                if !self.wantsToPlay { self.nativePlayer.pause() }
                self.publishNative()
            }
        }
    }

    func setVolume(_ volume: Int, muted: Bool) {
        self.volume = max(0, min(100, volume))
        self.muted = muted
        nativePlayer.volume = Float(self.volume) / 100
        nativePlayer.isMuted = muted
        fallback?.setVolume(self.volume, muted: muted)
    }

    func setRate(_ rate: Float) {
        self.rate = rate
        nativePlayer.defaultRate = rate
        if usesNativePlayer && wantsToPlay && nativePlayer.timeControlStatus != .paused && nativePlayer.currentItem?.status == .readyToPlay { nativePlayer.rate = rate }
        fallback?.setRate(rate)
    }

    func configureSubtitles(style: SubtitleStyle, delay: Double) {
        let timingChanged = delay != subtitleDelay
        subtitleStyle = style
        subtitleDelay = min(30, max(-30, delay.isFinite ? delay : 0))
        captionOverlay.style = style
        captionStore.update(delay: subtitleDelay)
        if let item = nativePlayer.currentItem { applyNativeCaptionStyle(item) }
        fallback?.configureSubtitles(style: style, delay: subtitleDelay)
        if timingChanged { refreshNativeCaptions() }
        publishSnapshot()
    }

    func selectSubtitle(_ id: Int32) {
        if id == -1 || id == 1_000_000 || mediaInfo?.subtitles.contains(where: { $0.id == id }) == true {
            selectedSubtitle = id
            subtitleTask?.cancel()
            captionStore.update(cues: [], enabled: false)
            captionOverlay.text = ""
            updateNativeSelection()
            if let track = mediaInfo?.subtitles.first(where: { $0.id == id }), !track.text {
                let index = mediaInfo!.subtitles.firstIndex(where: { $0.id == id })!
                let tracks = originalTracks.filter { $0.id != -1 }
                if tracks.indices.contains(index) { fallback?.selectSubtitle(tracks[index].id) }
            } else {
                fallback?.selectSubtitle(-1)
                let source = id == 1_000_000 ? externalSubtitle : snapshot.url
                let stream = mediaInfo?.subtitles.first { $0.id == id }?.stream
                if id != -1, let source {
                    let request = generation
                    subtitleTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        do {
                            let cues = try await tools.subtitles(source, stream: stream)
                            guard !Task.isCancelled, generation == request, selectedSubtitle == id else { return }
                            captionStore.update(cues: cues, enabled: true)
                            refreshNativeCaptions()
                            publishSnapshot()
                        } catch {
                            guard !Task.isCancelled, generation == request else { return }
                            PlaybackLog.record("captions.failed", "extension=\(source.pathExtension) \(error.localizedDescription)")
                            onPlaybackIssue?("unable to read the subtitle file. video playback continues.")
                        }
                    }
                }
            }
            publishSnapshot()
            return
        }
        guard usesNativePlayer else { fallback?.selectSubtitle(id); return }
        guard let group = selectionGroup, let item = nativePlayer.currentItem else { return }
        let index = Int(id) - 1
        item.select(group.options.indices.contains(index) ? group.options[index] : nil, in: group)
        publishNative()
    }

    func loadSubtitle(_ url: URL) {
        guard snapshot.url != nil, url.isFileURL else { return }
        if ["srt", "vtt", "ass", "ssa"].contains(url.pathExtension.lowercased()) {
            externalSubtitle = url
            selectSubtitle(1_000_000)
        } else if usingFallback { fallback?.loadSubtitle(url) }
    }

    private func publishNative() {
        guard usesNativePlayer, !nativeRestoring, let item = nativePlayer.currentItem else { return }
        let duration = item.duration.seconds
        let position = nativePlayer.currentTime().seconds
        snapshot.duration = duration.isFinite ? max(0, Int64(duration * 1000)) : 0
        snapshot.position = pendingSeek?.position ?? (position.isFinite ? max(0, Int64(position * 1000)) : 0)
        snapshot.isSeeking = pendingSeek != nil
        snapshot.seekable = item.status == .readyToPlay && snapshot.duration > 0
        snapshot.phase = item.status != .readyToPlay ? .loading : ended && pendingSeek == nil ? .ended : wantsToPlay ? .playing : .paused
        snapshot.isBuffering = wantsToPlay && !ended && nativePlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if nativePlayer.isExternalPlaybackActive { lastAirPlayPosition = snapshot.position }
        snapshot.subtitleTracks = [SubtitleTrack(id: -1, title: "off")]
        snapshot.subtitleID = -1
        if let group = selectionGroup {
            for (index, option) in group.options.enumerated() {
                let id = Int32(index + 1)
                snapshot.subtitleTracks.append(SubtitleTrack(id: id, title: option.displayName.lowercased()))
                if item.currentMediaSelection.selectedMediaOption(in: group) === option { snapshot.subtitleID = id }
            }
        }
        publishSnapshot()
    }

    private func installInfo(_ info: MediaInfo) {
        mediaInfo = info
        if info.width > 0 && info.height > 0 { captionOverlay.aspect = CGFloat(info.width) / CGFloat(info.height) }
        guard externalSubtitle == nil else { publishSnapshot(); return }
        var index = info.subtitles.firstIndex { $0.isDefault }
        if let group = selectionGroup, let item = nativePlayer.currentItem, let option = item.currentMediaSelection.selectedMediaOption(in: group) {
            index = group.options.firstIndex { $0 === option }
        } else if snapshot.subtitleID != -1 { index = originalTracks.filter { $0.id != -1 }.firstIndex { $0.id == snapshot.subtitleID } ?? index }
        selectSubtitle(index.flatMap { info.subtitles.indices.contains($0) ? info.subtitles[$0].id : nil } ?? -1)
    }

    private func publishSnapshot() {
        if let info = mediaInfo {
            snapshot.subtitleTracks = [SubtitleTrack(id: -1, title: "off")] + info.subtitles.map { SubtitleTrack(id: $0.id, title: $0.title) }
        }
        if let externalSubtitle {
            if !snapshot.subtitleTracks.contains(where: { $0.id == -1 }) { snapshot.subtitleTracks.insert(SubtitleTrack(id: -1, title: "off"), at: 0) }
            snapshot.subtitleTracks.removeAll { $0.id == 1_000_000 }
            snapshot.subtitleTracks.append(SubtitleTrack(id: 1_000_000, title: externalSubtitle.lastPathComponent))
        }
        if mediaInfo != nil || externalSubtitle != nil { snapshot.subtitleID = selectedSubtitle }
        snapshot.subtitleDelay = Int64(subtitleDelay * 1_000_000)
        captionOverlay.text = usesNativePlayer && bridge != nil ? "" : captionStore.text(at: Double(snapshot.position) / 1000)
        onUpdate?(snapshot)
    }

    private func applyNativeCaptionStyle(_ item: AVPlayerItem) {
        let color: [Double] = subtitleStyle.color == 0xFFFF00 ? [1, 1, 1, 0] : [1, 1, 1, 1]
        if let rule = AVTextStyleRule(textMarkupAttributes: [
            kCMTextMarkupAttribute_FontFamilyName as String: SubtitleStyle.fontName,
            kCMTextMarkupAttribute_ForegroundColorARGB as String: color,
            kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight as String: Double(subtitleStyle.size) / 7.2,
            kCMTextMarkupAttribute_CharacterEdgeStyle as String: kCMTextMarkupCharacterEdgeStyle_DropShadow,
            kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection as String: 100 - Double(subtitleStyle.margin) / 7.2,
        ]) { item.textStyleRules = [rule] }
    }

    private func updateNativeSelection() {
        guard let group = selectionGroup, let item = nativePlayer.currentItem else { return }
        if bridge != nil { item.select(selectedSubtitle == -1 ? nil : group.options.first, in: group) }
        else if mediaInfo != nil || externalSubtitle != nil {
            if let index = mediaInfo?.subtitles.firstIndex(where: { $0.id == selectedSubtitle && !$0.text }), group.options.indices.contains(index) { item.select(group.options[index], in: group) }
            else { item.select(nil, in: group) }
        }
    }

    private func refreshNativeCaptions() {
        guard bridgeReady, selectedSubtitle != -1, let group = selectionGroup, let item = nativePlayer.currentItem else { return }
        item.select(nil, in: group)
        let request = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, generation == request, nativePlayer.currentItem === item else { return }
            updateNativeSelection()
        }
    }

    func prepareAirPlay(completion: @escaping (Result<Void, Error>) -> Void) {
        if airplayReady { completion(.success(())); return }
        guard let source = snapshot.url, airplayCompletion == nil else { return }
        airplayCompletion = completion
        let request = generation
        airplayTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let info: MediaInfo
                if let existing = mediaInfo { info = existing } else { info = try await tools.inspect(source) }
                guard !Task.isCancelled, generation == request else { return }
                let boundaries: [Double]?
                if let indexTask { boundaries = await indexTask.value }
                else { boundaries = try? await tools.segmentBoundaries(source, info: info) }
                guard !Task.isCancelled, generation == request else { return }
                let stream = try AirPlayBridge(source: source, info: info, tools: tools, captions: captionStore, boundaries: boundaries)
                stream.onFailure = { [weak self, weak stream] error in
                    guard let self, bridge === stream else { return }
                    if sleepState != nil { sleepNetworkError = error; return }
                    recoverAirPlay(error, announce: true)
                }
                bridge = stream
                let url = try await stream.start(at: Double(snapshot.position) / 1000)
                let asset = AVURLAsset(url: url)
                let group = try await asset.loadMediaSelectionGroup(for: .legible)
                guard !Task.isCancelled, generation == request else { stream.stop(); return }
                startNative(asset: asset, hasVideo: info.video != nil, group: group, position: snapshot.position, prepared: true)
            } catch {
                guard generation == request else { return }
                bridge?.stop(); bridge = nil; bridgeReady = false
                finishAirPlay(.failure(error))
            }
        }
    }

    private func finishAirPlay(_ result: Result<Void, Error>) {
        let callback = airplayCompletion
        airplayCompletion = nil
        callback?(result)
    }

    private func recoverAirPlay(_ error: Error, announce: Bool) {
        guard snapshot.url != nil, bridge != nil else { return }
        let preparing = isPreparingAirPlay
        PlaybackLog.record("airplay.recover.local", String(reflecting: error))
        bridge?.stop(); bridge = nil; bridgeReady = false
        previousBridge?.stop(); previousBridge = nil
        continueAirPlay = false
        finishAirPlay(.failure(error))
        startFallback(restoring: true)
        if announce && !preparing { onPlaybackIssue?("airplay was interrupted. playback continues on this mac. reconnect airplay when the receiver is available.") }
    }

    func prepareForSleep() {
        guard snapshot.url != nil, sleepState == nil else { return }
        let resume = wantsToPlay && !ended
        sleepState = (generation, resume)
        if resume {
            wantsToPlay = false
            if usesNativePlayer { nativePlayer.pause(); publishNative() }
            else if usingFallback { fallback?.toggle() }
        }
        PlaybackLog.record("playback.sleep", "resume=\(resume)")
    }

    func resumeAfterWake() {
        guard let state = sleepState else { return }
        sleepState = nil
        guard state.request == generation, state.resume, snapshot.url != nil else { return }
        wantsToPlay = true
        if let error = sleepNetworkError {
            sleepNetworkError = nil
            recoverAirPlay(error, announce: false)
            return
        }
        if usesNativePlayer { nativePlayer.playImmediately(atRate: rate); publishNative() }
        else if usingFallback { fallback?.toggle() }
        PlaybackLog.record("playback.wake")
    }

    func close() {
        inspectionTask?.cancel(); inspectionTask = nil
        indexTask?.cancel(); indexTask = nil
        sleepState = nil; sleepNetworkError = nil
        subtitleTask?.cancel(); subtitleTask = nil
        airplayTask?.cancel(); airplayTask = nil
        bridge?.stop(); bridge = nil; bridgeReady = false
        previousBridge?.stop(); previousBridge = nil
        finishAirPlay(.failure(CancellationError()))
        continueAirPlay = false
        mediaInfo = nil; externalSubtitle = nil; selectedSubtitle = -1
        captionStore.update(cues: [], enabled: false)
        captionOverlay.text = ""
        loadTask?.cancel()
        loadTask = nil
        generation = UUID()
        usesNativePlayer = false
        usingFallback = false
        wantsToPlay = false
        ended = false
        stopNative()
        fallback?.close()
        nativeSurface.isHidden = true
        fallbackSurface.isHidden = true
        snapshot = PlaybackSnapshot(requestID: generation)
        onUpdate?(snapshot)
    }

    func shutDown(completion: @escaping () -> Void) {
        close()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        transportObserver = nil; externalObserver = nil
        if let timeObserver { nativePlayer.removeTimeObserver(timeObserver); self.timeObserver = nil }
        if let fallback { fallback.shutDown(completion: completion) } else { DispatchQueue.main.async(execute: completion) }
    }
}
