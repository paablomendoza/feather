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

    init(videoView: NSView, pluginDirectory: String, subtitleStyle: SubtitleStyle) {
        self.pluginDirectory = pluginDirectory
        self.subtitleStyle = subtitleStyle
        for surface in [fallbackSurface, nativeSurface] {
            surface.frame = videoView.bounds
            surface.autoresizingMask = [.width, .height]
            videoView.addSubview(surface)
        }
        nativeSurface.wantsLayer = true
        let layer = AVPlayerLayer(player: nativePlayer)
        layer.videoGravity = .resizeAspect
        nativeSurface.layer = layer
        nativePlayer.allowsExternalPlayback = true
        nativePlayer.volume = 0.5
        timeObserver = nativePlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] _ in self?.publishNative() }
    }

    func load(_ url: URL) {
        guard MediaFiles.accepts(url) else { return }
        loadTask?.cancel()
        generation = UUID()
        let request = generation
        stopNative()
        fallback?.stop()
        snapshot = PlaybackSnapshot(url: url, phase: .loading, requestID: request)
        wantsToPlay = true
        ended = false
        usesNativePlayer = false
        usingFallback = false
        onUpdate?(snapshot)
        let nativeFormats: Set<String> = ["mp4", "m4v", "mov", "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac"]
        guard nativeFormats.contains(url.pathExtension.lowercased()) else { startFallback(); return }
        loadTask = Task { @MainActor [weak self] in
            let asset = AVURLAsset(url: url)
            do {
                let playable = try await asset.load(.isPlayable)
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                let group = try await asset.loadMediaSelectionGroup(for: .legible)
                guard let self, !Task.isCancelled, generation == request else { return }
                let customSubtitles = subtitleStyle.size != 28 || subtitleStyle.color != 0xFFFFFF || subtitleStyle.outline != 2 || subtitleStyle.margin != 28 || subtitleDelay != 0
                if playable && !(group?.options.isEmpty == false && customSubtitles) {
                    startNative(asset: asset, hasVideo: !videoTracks.isEmpty, group: group)
                } else { startFallback() }
            } catch {
                guard let self, !Task.isCancelled, generation == request else { return }
                startFallback()
            }
        }
    }

    private func startNative(asset: AVAsset, hasVideo: Bool, group: AVMediaSelectionGroup?) {
        usesNativePlayer = true
        usingFallback = false
        nativeSurface.isHidden = false
        fallbackSurface.isHidden = true
        snapshot.hasVideo = hasVideo
        selectionGroup = group
        let item = AVPlayerItem(asset: asset)
        let captionColor: [Double] = subtitleStyle.color == 0xFFFF00 ? [1, 1, 1, 0] : [1, 1, 1, 1]
        if let rule = AVTextStyleRule(textMarkupAttributes: [
            kCMTextMarkupAttribute_FontFamilyName as String: SubtitleStyle.fontName,
            kCMTextMarkupAttribute_ForegroundColorARGB as String: captionColor
        ]) {
            item.textStyleRules = [rule]
        }
        nativePlayer.replaceCurrentItem(with: item)
        nativePlayer.volume = Float(volume) / 100
        nativePlayer.isMuted = muted
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, usesNativePlayer, nativePlayer.currentItem === item else { return }
                if item.status == .failed { startFallback(restoring: true) }
                else if item.status == .readyToPlay {
                    if wantsToPlay { nativePlayer.playImmediately(atRate: rate) }
                    publishNative()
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
    }

    private func stopNative() {
        statusObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        nativePlayer.pause()
        nativePlayer.replaceCurrentItem(with: nil)
        selectionGroup = nil
    }

    private func startFallback(restoring: Bool = false, subtitle: URL? = nil) {
        guard let url = snapshot.url else { return }
        let position = restoring ? snapshot.position : 0
        let paused = !wantsToPlay
        let subtitleIndex = restoring && subtitle == nil ? Int(snapshot.subtitleID) - 1 : nil
        usesNativePlayer = false
        usingFallback = true
        stopNative()
        nativeSurface.isHidden = true
        fallbackSurface.isHidden = false
        if fallback == nil {
            let engine = VLCPlaybackEngine(videoView: fallbackSurface, pluginDirectory: pluginDirectory, subtitleStyle: subtitleStyle)
            engine.onUpdate = { [weak self] state in
                guard let self, usingFallback, state.url == snapshot.url, state.requestID == generation else { return }
                snapshot = state
                onUpdate?(state)
            }
            fallback = engine
        }
        fallback?.setRate(rate)
        fallback?.setVolume(volume, muted: muted)
        fallback?.load(url, position: position, paused: paused, subtitle: subtitle, subtitleIndex: subtitleIndex, style: subtitleStyle, delay: subtitleDelay, requestID: generation)
    }

    func toggle() {
        guard snapshot.url != nil else { return }
        if !usesNativePlayer && !usingFallback { wantsToPlay.toggle(); return }
        guard usesNativePlayer else { fallback?.toggle(); return }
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
        let value = max(0, min(position, snapshot.duration))
        ended = value >= snapshot.duration && snapshot.duration > 0
        nativePlayer.seek(to: CMTime(value: value, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { self?.publishNative() }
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
        if usesNativePlayer && wantsToPlay && nativePlayer.currentItem?.status == .readyToPlay { nativePlayer.rate = rate }
        fallback?.setRate(rate)
    }

    func configureSubtitles(style: SubtitleStyle, delay: Double) {
        let changed = style != subtitleStyle || delay != subtitleDelay
        subtitleStyle = style
        subtitleDelay = delay
        if usesNativePlayer && changed && selectionGroup?.options.isEmpty == false { startFallback(restoring: true) }
        else { fallback?.configureSubtitles(style: style, delay: delay) }
    }

    func selectSubtitle(_ id: Int32) {
        guard usesNativePlayer else { fallback?.selectSubtitle(id); return }
        guard let group = selectionGroup, let item = nativePlayer.currentItem else { return }
        let index = Int(id) - 1
        item.select(group.options.indices.contains(index) ? group.options[index] : nil, in: group)
        publishNative()
    }

    func loadSubtitle(_ url: URL) {
        guard snapshot.url != nil else { return }
        if usesNativePlayer { startFallback(restoring: true, subtitle: url) }
        else { fallback?.loadSubtitle(url) }
    }

    private func publishNative() {
        guard usesNativePlayer, let item = nativePlayer.currentItem else { return }
        let duration = item.duration.seconds
        let position = nativePlayer.currentTime().seconds
        snapshot.duration = duration.isFinite ? max(0, Int64(duration * 1000)) : 0
        snapshot.position = position.isFinite ? max(0, Int64(position * 1000)) : 0
        snapshot.seekable = item.status == .readyToPlay && snapshot.duration > 0
        snapshot.phase = item.status != .readyToPlay ? .loading : ended ? .ended : wantsToPlay ? .playing : .paused
        snapshot.subtitleTracks = [SubtitleTrack(id: -1, title: "off")]
        snapshot.subtitleID = -1
        if let group = selectionGroup {
            for (index, option) in group.options.enumerated() {
                let id = Int32(index + 1)
                snapshot.subtitleTracks.append(SubtitleTrack(id: id, title: option.displayName.lowercased()))
                if item.currentMediaSelection.selectedMediaOption(in: group) === option { snapshot.subtitleID = id }
            }
        }
        onUpdate?(snapshot)
    }

    func close() {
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
        if let timeObserver { nativePlayer.removeTimeObserver(timeObserver); self.timeObserver = nil }
        if let fallback { fallback.shutDown(completion: completion) } else { DispatchQueue.main.async(execute: completion) }
    }
}
