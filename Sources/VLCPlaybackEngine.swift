import AppKit

// LibVLC may wait for Cocoa while stopping video. Keep every engine call off the main thread.
final class VLCPlaybackEngine {
    var onUpdate: ((PlaybackSnapshot) -> Void)?
    private let queue = DispatchQueue(label: "feather.playback", qos: .userInitiated)
    private var instance: OpaquePointer?
    private var player: OpaquePointer?
    private var timer: DispatchSourceTimer?
    private var url: URL?
    private var requestID: UUID?
    private var volume: Int32 = 50
    private var muted = false
    private var rate: Float = 1
    private var decodedMedia = false
    private var videoDetected = false
    private let drawable: UnsafeMutableRawPointer
    private var subtitleStyle: SubtitleStyle
    private var subtitleDelay: Int64 = 0
    private var externalSubtitle: URL?
    private var restore: (position: Int64, paused: Bool, subtitleID: Int32?)?
    private var restoringState: (position: Int64, paused: Bool)?
    private var desiredPaused = false
    private var pendingSubtitleIndex: Int?
    private var pendingSubtitleID: Int32?

    init(videoView: NSView, pluginDirectory: String, subtitleStyle: SubtitleStyle) {
        self.subtitleStyle = subtitleStyle
        drawable = Unmanaged.passUnretained(videoView).toOpaque()
        setenv("VLC_PLUGIN_PATH", pluginDirectory, 1)
        queue.async { [self] in
            createPlayer()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(40))
            timer.setEventHandler { [weak self] in self?.publish() }
            self.timer = timer
            timer.resume()
        }
    }

    func load(_ url: URL, position: Int64 = 0, paused: Bool = false, subtitle: URL? = nil, subtitleIndex: Int? = nil, style: SubtitleStyle? = nil, delay: Double = 0, requestID: UUID = UUID()) {
        queue.async { [self] in
            self.requestID = requestID
            if let style, style != subtitleStyle {
                subtitleStyle = style
                releasePlayer()
                createPlayer()
            }
            subtitleDelay = Int64(min(30, max(-30, delay.isFinite ? delay : 0)) * 1_000_000)
            externalSubtitle = subtitle
            desiredPaused = paused
            restore = position > 0 || paused || subtitle != nil || subtitleIndex != nil ? (position, paused, nil) : nil
            restoringState = nil
            pendingSubtitleID = nil
            pendingSubtitleIndex = subtitleIndex
            start(url)
        }
    }

    private func createPlayer() {
        let arguments = ["--ignore-config", "--no-plugins-cache", "--no-video-title-show", "--no-osd", "--no-stats", "--no-lua", "--quiet"] + subtitleStyle.arguments
        let strings = arguments.map { strdup($0) }
        defer { strings.forEach { free($0) } }
        instance = strings.map { UnsafePointer($0) }.withUnsafeBufferPointer { libvlc_new(Int32($0.count), $0.baseAddress) }
        if let instance { player = libvlc_media_player_new(instance) }
        if let player { libvlc_media_player_set_nsobject(player, drawable) }
    }

    private func releasePlayer() {
        if let player {
            libvlc_media_player_stop(player)
            libvlc_media_player_set_nsobject(player, nil)
            libvlc_media_player_release(player)
            self.player = nil
        }
        if let instance { libvlc_release(instance); self.instance = nil }
    }

    private func start(_ url: URL) {
        self.url = url
        guard let player, let instance else { publishFailure(); return }
        libvlc_media_player_stop(player)
        decodedMedia = false
        videoDetected = false
        guard let media = url.path.withCString({ libvlc_media_new_path(instance, $0) }) else {
            publishFailure()
            return
        }
        libvlc_media_player_set_media(player, media)
        libvlc_media_release(media)
        libvlc_audio_set_volume(player, volume)
        libvlc_audio_set_mute(player, muted ? 1 : 0)
        if libvlc_media_player_play(player) != 0 { publishFailure() }
        libvlc_media_player_set_rate(player, rate)
    }

    func configureSubtitles(style: SubtitleStyle, delay: Double) {
        queue.async { [self] in
            subtitleDelay = Int64(min(30, max(-30, delay.isFinite ? delay : 0)) * 1_000_000)
            guard style != subtitleStyle else {
                if let player { libvlc_video_set_spu_delay(player, subtitleDelay) }
                return
            }
            subtitleStyle = style
            if let player, let url {
                restore = restore ?? (restoringState?.position ?? libvlc_media_player_get_time(player), desiredPaused, libvlc_video_get_spu(player))
                restoringState = nil
                releasePlayer()
                createPlayer()
                start(url)
            } else {
                releasePlayer()
                createPlayer()
            }
        }
    }

    func selectSubtitle(_ id: Int32) {
        queue.async { [self] in
            pendingSubtitleID = id
            if let player { libvlc_video_set_spu(player, id) }
        }
    }

    func loadSubtitle(_ url: URL) {
        queue.async { [self] in
            externalSubtitle = url
            pendingSubtitleID = nil
            attachSubtitle(url)
        }
    }

    private func attachSubtitle(_ url: URL) {
        guard let player else { return }
        url.absoluteString.withCString { _ = libvlc_media_player_add_slave(player, libvlc_media_slave_type_subtitle, $0, true) }
    }

    func toggle() {
        queue.async { [self] in
            guard let player else { return }
            if [libvlc_Ended, libvlc_Error].contains(libvlc_media_player_get_state(player)) {
                desiredPaused = false
                libvlc_media_player_stop(player)
                decodedMedia = false
            } else { desiredPaused.toggle() }
            if desiredPaused { libvlc_media_player_set_pause(player, 1) }
            else {
                libvlc_media_player_play(player)
                libvlc_media_player_set_rate(player, rate)
            }
            publish()
        }
    }

    func seek(to position: Int64) {
        queue.async { [self] in
            guard let player, libvlc_media_player_is_seekable(player) != 0 else { return }
            libvlc_media_player_set_time(player, max(0, min(position, libvlc_media_player_get_length(player))))
            publish()
        }
    }

    func setVolume(_ volume: Int, muted: Bool) {
        queue.async { [self] in
            self.volume = Int32(max(0, min(100, volume)))
            self.muted = muted
            if let player {
                libvlc_audio_set_volume(player, self.volume)
                libvlc_audio_set_mute(player, muted ? 1 : 0)
            }
        }
    }

    func setRate(_ rate: Float) {
        queue.async { [self] in
            self.rate = rate
            if let player { libvlc_media_player_set_rate(player, rate) }
        }
    }

    func stop() {
        queue.async { [self] in
            if let player { libvlc_media_player_stop(player) }
        }
    }

    func close() {
        queue.async { [self] in
            if let player { libvlc_media_player_stop(player) }
            url = nil
            requestID = nil
            restore = nil
            restoringState = nil
            externalSubtitle = nil
            pendingSubtitleID = nil
            pendingSubtitleIndex = nil
            desiredPaused = true
            decodedMedia = false
            videoDetected = false
        }
    }

    func shutDown(completion: @escaping () -> Void) {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            releasePlayer()
            DispatchQueue.main.async(execute: completion)
        }
    }

    private func publishFailure() {
        let snapshot = PlaybackSnapshot(url: url, phase: .failed, requestID: requestID)
        DispatchQueue.main.async { [weak self] in self?.onUpdate?(snapshot) }
    }

    private func publish() {
        guard let player else { return }
        let duration = max(0, libvlc_media_player_get_length(player))
        let position = max(0, libvlc_media_player_get_time(player))
        let state = libvlc_media_player_get_state(player)
        if let restore, state == libvlc_Playing, libvlc_media_player_is_seekable(player) != 0, libvlc_video_get_track_count(player) <= 0 || libvlc_media_player_has_vout(player) != 0 {
            self.restore = nil
            if let externalSubtitle { attachSubtitle(externalSubtitle) }
            pendingSubtitleID = restore.subtitleID
            let position = max(0, min(restore.position, duration - 100))
            restoringState = (position, restore.paused)
            libvlc_media_player_set_time(player, position)
            if restore.paused { libvlc_media_player_set_pause(player, 1) }
            return
        }
        if let restoringState {
            let settled = abs(position - restoringState.position) < 500 && (restoringState.paused ? state == libvlc_Paused : state == libvlc_Playing)
            if settled { self.restoringState = nil }
            else if state != libvlc_Error && state != libvlc_Ended { return }
        }
        let descriptions = libvlc_video_get_spu_description(player)
        var subtitleTracks: [SubtitleTrack] = []
        var description = descriptions
        while let track = description?.pointee {
            subtitleTracks.append(SubtitleTrack(id: track.i_id, title: track.i_id == -1 ? "off" : track.psz_name.map { String(cString: $0) } ?? "subtitle \(track.i_id)"))
            description = track.p_next
        }
        if let descriptions { libvlc_track_description_list_release(descriptions) }
        if let index = pendingSubtitleIndex {
            let tracks = subtitleTracks.filter { $0.id != -1 }
            if index < 0 || tracks.indices.contains(index) {
                pendingSubtitleID = tracks.indices.contains(index) ? tracks[index].id : -1
                pendingSubtitleIndex = nil
            }
        }
        if let id = pendingSubtitleID, subtitleTracks.contains(where: { $0.id == id }) {
            libvlc_video_set_spu(player, id)
            pendingSubtitleID = nil
        }
        if libvlc_video_get_spu_delay(player) != subtitleDelay { libvlc_video_set_spu_delay(player, subtitleDelay) }
        videoDetected = videoDetected || libvlc_media_player_has_vout(player) != 0
        if state == libvlc_Playing && (position > 0 || videoDetected || libvlc_audio_get_track_count(player) > 0) { decodedMedia = true }
        let phase: PlaybackSnapshot.Phase
        switch state {
        case libvlc_Opening, libvlc_Buffering: phase = .loading
        case libvlc_Playing: phase = .playing
        case libvlc_Paused: phase = .paused
        case libvlc_Ended: phase = decodedMedia || duration > 0 ? .ended : .failed
        case libvlc_Error: phase = .failed
        case libvlc_Stopped: phase = .stopped
        default: phase = url == nil ? .idle : .loading
        }
        let snapshot = PlaybackSnapshot(
            url: url, phase: phase,
            position: position, duration: duration,
            seekable: libvlc_media_player_is_seekable(player) != 0,
            hasVideo: videoDetected,
            subtitleTracks: subtitleTracks, subtitleID: libvlc_video_get_spu(player),
            subtitleDelay: libvlc_video_get_spu_delay(player),
            requestID: requestID
        )
        DispatchQueue.main.async { [weak self] in self?.onUpdate?(snapshot) }
    }
}
