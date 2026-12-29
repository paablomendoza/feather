import Foundation
import Network
import Darwin

enum AirPlayClock {
    // Keep B-frame decode timestamps positive for receivers that reject a wrap
    // at the beginning of the transport stream. Playlist time still starts at 0.
    static let offset: Double = 10
}

private actor AirPlaySegments {
    let source: URL
    let info: MediaInfo
    let tools: MediaTools
    let directory: URL
    let boundaries: [Double]
    let copiesVideo: Bool
    private var pending: [Int: Task<Data, Error>] = [:]
    private var cached: [Int: Data] = [:]
    private var order: [Int] = []
    private var bytes = 0
    private var stopped = false
    private var hits = 0
    private var generated = 0
    private var peakBytes = 0
    private var generationSeconds: Double = 0

    init(source: URL, info: MediaInfo, tools: MediaTools, boundaries: [Double], copiesVideo: Bool) throws {
        self.source = source; self.info = info; self.tools = tools
        self.boundaries = boundaries; self.copiesVideo = copiesVideo
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("feather-airplay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    func segment(_ index: Int) async throws -> Data {
        guard !stopped, (0..<boundaries.count - 1).contains(index) else { throw MediaError.invalid }
        if let data = cached[index] { hits += 1; return data }
        if let task = pending[index] { hits += 1; return try await task.value }
        let source = source, info = info, tools = tools, directory = directory
        let start = boundaries[index], end = boundaries[index + 1], copiesVideo = copiesVideo
        let started = ProcessInfo.processInfo.systemUptime
        let task = Task<Data, Error> {
            let audioStart = start + info.startTime, audioEnd = end + info.startTime
            // AAC frames share a global sample grid. Discard encoder priming and
            // boundary packets instead of repeating them in every HLS segment.
            let audioAnchor = info.startTime + max(0, floor((start - 0.15) * 48_000 / 1024) * 1024 / 48_000)
            let firstSample = Int64((audioAnchor * Double(max(1, info.sampleRate))).rounded())
            let encodedAudio = ["-af", "aresample=48000:async=1:first_pts=\(firstSample)", "-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-ac", "2"]
            let audioWindow = ["-bsf:a", "noise=drop=lt(pts*tb\\,\(audioStart))+gte(pts*tb\\,\(audioEnd))"]
            let output = directory.appendingPathComponent("\(index).ts")
            defer { try? FileManager.default.removeItem(at: output) }
            if copiesVideo {
                let seek = start == 0 ? 0 : start + min(0.15, (end - start) / 4)
                var args = ["-nostdin", "-v", "error", "-y", "-copyts", "-noaccurate_seek", "-ss", String(seek), "-i", source.path,
                            "-to", String(info.startTime + end + 0.5), "-map", "0:\(info.video!)", "-c:v", "copy"]
                if let audio = info.audio {
                    args += ["-map", "0:\(audio)"]
                    args += (info.canCopyAudio ? ["-c:a", "copy"] : encodedAudio) + audioWindow
                }
                args += ["-sn", "-dn", "-map_metadata", "-1", "-output_ts_offset", String(AirPlayClock.offset - info.startTime), "-avoid_negative_ts", "disabled", "-muxdelay", "0", "-muxpreload", "0",
                         "-bsf:v", "h264_mp4toannexb,noise=drop=lt(pts*tb\\,\(audioStart))+gte(pts*tb\\,\(audioEnd))",
                         "-mpegts_copyts", "1", "-mpegts_flags", "+resend_headers", "-f", "mpegts", output.path]
                _ = try await tools.run("ffmpeg", args)
                try Task.checkCancellation()
                return try Data(contentsOf: output)
            }
            var base = ["-nostdin", "-v", "error", "-y", "-copyts", "-ss", String(max(0, start - 0.15)), "-i", source.path]
            if let video = info.video { base += ["-map", "0:\(video)"] }
            if let audio = info.audio { base += ["-map", "0:\(audio)"] }
            base += ["-to", String(audioEnd + 0.1), "-sn", "-dn", "-map_metadata", "-1"]
            var videoOptions: [String] = []
            if info.video != nil {
                videoOptions = ["-vf", "trim=start=\(audioStart):end=\(audioEnd),scale=w='min(1920,iw)':h='min(1080,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p", "-fps_mode:v", "passthrough", "-enc_time_base:v", "1:90000", "-profile:v", "high", "-level:v", "4.2", "-b:v", "8000k", "-maxrate", "10000k", "-bufsize", "16000k", "-g", "360", "-bf", "0"]
            }
            let audioOptions = info.audio == nil ? [] : encodedAudio + audioWindow
            let tail = audioOptions + ["-muxdelay", "0", "-muxpreload", "0", "-output_ts_offset", String(AirPlayClock.offset - info.startTime), "-avoid_negative_ts", "disabled", "-mpegts_copyts", "1", "-f", "mpegts", output.path]
            do {
                let encoder = info.video == nil ? [] : ["-c:v", "h264_videotoolbox", "-allow_sw", "0", "-realtime", "1"]
                _ = try await tools.run("ffmpeg", base + encoder + videoOptions + tail)
            } catch is CancellationError { throw CancellationError() }
            catch {
                guard info.video != nil else { throw error }
                _ = try await tools.run("ffmpeg", base + ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-realtime", "0"] + videoOptions + tail)
            }
            try Task.checkCancellation()
            return try Data(contentsOf: output)
        }
        pending[index] = task
        do {
            let data = try await task.value
            pending[index] = nil
            guard !stopped else { throw CancellationError() }
            generated += 1
            generationSeconds += ProcessInfo.processInfo.systemUptime - started
            if data.count <= 96 * 1024 * 1024 {
                cached[index] = data; order.append(index); bytes += data.count
                while bytes > 96 * 1024 * 1024 && !order.isEmpty {
                    let oldest = order.removeFirst()
                    bytes -= cached.removeValue(forKey: oldest)?.count ?? 0
                }
            }
            peakBytes = max(peakBytes, bytes)
            return data
        } catch { pending[index] = nil; throw error }
    }

    func metrics() -> String { "generated=\(generated) cache_hits=\(hits) cached_bytes=\(bytes) peak_bytes=\(peakBytes) generation_seconds=\(String(format: "%.3f", generationSeconds)) pending=\(pending.count)" }

    func stop() async {
        guard !stopped else { return }
        PlaybackLog.record("airplay.cache.closed", metrics())
        stopped = true
        let tasks = Array(pending.values)
        tasks.forEach { $0.cancel() }
        for task in tasks { _ = try? await task.value }
        pending.removeAll(); cached.removeAll(); order.removeAll(); bytes = 0
        try? FileManager.default.removeItem(at: directory)
    }
}

// Mutable connection state is confined to queue; segment work and captions have their own isolation.
final class AirPlayBridge: @unchecked Sendable {
    let info: MediaInfo
    let captions: CaptionStore
    private let segments: AirPlaySegments
    private let listener: NWListener
    private let queue = DispatchQueue(label: "feather.airplay.http")
    private let token = UUID().uuidString.lowercased()
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var stopped = false
    private var startContinuation: CheckedContinuation<URL, Error>?
    private var clients = Set<String>()
    private var served = 0
    private var captionRequests = 0
    private var mediaRequests = 0
    private let boundaries: [Double]
    let copiesVideo: Bool
    var onFailure: ((Error) -> Void)?
    private let pathMonitor = NWPathMonitor()
    private var initialAddress: String?
    private var failureReported = false
    private(set) var url: URL?
    var diagnostics: String { queue.sync { "mode=\(copiesVideo ? "remux" : "transcode") requests=\(served) video_requests=\(mediaRequests) caption_requests=\(captionRequests) clients=\(clients.sorted().joined(separator: ","))" } }
    var captionRequestCount: Int { queue.sync { captionRequests } }
    func cacheMetrics() async -> String { await segments.metrics() }

    init(source: URL, info: MediaInfo, tools: MediaTools, captions: CaptionStore, boundaries indexed: [Double]? = nil) throws {
        self.info = info; self.captions = captions
        copiesVideo = indexed != nil && info.canCopyVideo
        let period = info.video == nil ? 6 : Double(max(1, Int((info.fps * 6).rounded()))) / info.fps
        boundaries = indexed ?? stride(from: 0.0, to: info.duration - 0.00001, by: period).map { $0 } + [info.duration]
        segments = try AirPlaySegments(source: source, info: info, tools: tools, boundaries: boundaries, copiesVideo: copiesVideo)
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start(at position: Double) async throws -> URL {
        let url: URL = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !stopped else { continuation.resume(throwing: CancellationError()); return }
                startContinuation = continuation
                listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let continuation = startContinuation else { return }
                    startContinuation = nil
                    guard let port = listener.port, let address = Self.localAddress(), let url = URL(string: "http://\(address):\(port.rawValue)/\(token)/master.m3u8") else {
                        continuation.resume(throwing: MediaError.processing("connect to a local network to use airplay")); return
                    }
                    initialAddress = address
                    continuation.resume(returning: url)
                case .failed(let error):
                    if let continuation = startContinuation { startContinuation = nil; continuation.resume(throwing: error) }
                    else { reportFailure(error) }
                case .cancelled:
                    if let continuation = startContinuation { startContinuation = nil; continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.start(queue: queue)
                pathMonitor.pathUpdateHandler = { [weak self] path in
                    guard let self, initialAddress != nil, !stopped else { return }
                    if path.status == .unsatisfied || Self.localAddress() != initialAddress { reportFailure(MediaError.networkChanged) }
                }
                pathMonitor.start(queue: queue)
            }
        }
        self.url = url
        _ = try await segments.segment(0)
        let index = max(0, min(boundaries.count - 2, (boundaries.firstIndex { $0 > position } ?? boundaries.count - 1) - 1))
        if index > 0 { _ = try await segments.segment(index) }
        PlaybackLog.record("airplay.prepared", "mode=\(copiesVideo ? "remux" : "transcode") codec=\(sourceCodec) segments=\(boundaries.count - 1)")
        return url
    }

    private var sourceCodec: String { info.videoCodec.isEmpty ? info.audioCodec : info.videoCodec }

    private func reportFailure(_ error: Error) {
        guard !stopped, !failureReported else { return }
        failureReported = true
        PlaybackLog.record("airplay.connection.failed", error.localizedDescription)
        DispatchQueue.main.async { [weak self] in self?.onFailure?(error) }
    }

    func stop() {
        listener.cancel()
        pathMonitor.cancel()
        queue.async { [self] in
            stopped = true
            requests.values.forEach { $0.cancel() }
            requests.removeAll()
            connections.values.forEach { $0.cancel() }
            connections.removeAll()
        }
        Task { await segments.stop() }
    }

    private static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var current = list
        while let interface = current {
            defer { current = interface.pointee.ifa_next }
            let name = String(cString: interface.pointee.ifa_name)
            guard name.hasPrefix("en"), let address = interface.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET), interface.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(cString: buffer)
                if !value.hasPrefix("169.254.") { return value }
            }
        }
        return nil
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, connections.count < 16 else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish(connection) }
            if case .cancelled = state { self?.finish(connection) }
        }
        connection.start(queue: queue)
        receive(connection, data: Data())
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, connections[id] != nil, requests[id] == nil else { return }
            finish(connection)
        }
    }

    private func finish(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        requests.removeValue(forKey: id)?.cancel()
        connections[id] = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, complete, error in
            guard let self, !stopped else { connection.cancel(); return }
            var bytes = data
            if let chunk { bytes.append(chunk) }
            guard bytes.count <= 8192 else { finish(connection); return }
            if let text = String(data: bytes, encoding: .utf8), text.contains("\r\n\r\n") {
                serve(text, to: connection)
            } else if complete || error != nil { finish(connection) }
            else { receive(connection, data: bytes) }
        }
    }

    private func serve(_ request: String, to connection: NWConnection) {
        let words = request.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
        guard words.count == 3, ["GET", "HEAD"].contains(String(words[0])),
              let path = URLComponents(string: "http://local" + words[1])?.path,
              path.hasPrefix("/\(token)/") else { send(Data(), type: "text/plain", status: 404, to: connection); return }
        let route = String(path.dropFirst(token.count + 2))
        served += 1
        if route.hasPrefix("captions/") { captionRequests += 1 }
        if route.hasPrefix("segment/") { mediaRequests += 1 }
        if case let .hostPort(host, _) = connection.endpoint { clients.insert(String(describing: host)) }
        let head = words[0] == "HEAD"
        let range = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range:") }.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        let id = ObjectIdentifier(connection)
        requests[id] = Task { [weak self] in
            guard let self else { return }
            do {
                let (data, type) = try await resource(route)
                try Task.checkCancellation()
                queue.async { [self] in
                    guard !self.stopped else { self.finish(connection); return }
                    self.send(data, type: type, head: head, range: range, to: connection)
                }
            } catch {
                queue.async { [self] in self.send(Data(), type: "text/plain", status: 404, to: connection) }
            }
        }
    }

    func resource(_ route: String) async throws -> (Data, String) {
        let count = boundaries.count - 1
        if route == "master.m3u8" {
            let codecs = [info.video == nil ? nil : copiesVideo ? info.avcCodec : "avc1.64002a", info.audio == nil ? nil : "mp4a.40.2"].compactMap { $0 }.joined(separator: ",")
            let text = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"captions\",NAME=\"subtitles\",LANGUAGE=\"und\",AUTOSELECT=YES,DEFAULT=YES,URI=\"subtitles.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=12000000,CODECS=\"\(codecs)\",SUBTITLES=\"captions\"\nvideo.m3u8\n"
            return (Data(text.utf8), "application/vnd.apple.mpegurl")
        }
        if route == "video.m3u8" || route == "subtitles.m3u8" {
            let subtitle = route == "subtitles.m3u8"
            let target = Int(ceil(zip(boundaries, boundaries.dropFirst()).map { $1 - $0 }.max() ?? 6))
            var text = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(target)\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:0\n"
            for index in 0..<count {
                text += "#EXTINF:\(String(format: "%.6f", boundaries[index + 1] - boundaries[index])),\n\(subtitle ? "captions" : "segment")/\(index).\(subtitle ? "vtt" : "ts")\n"
            }
            return (Data((text + "#EXT-X-ENDLIST\n").utf8), "application/vnd.apple.mpegurl")
        }
        let parts = route.split(separator: "/")
        guard parts.count == 2, let index = Int(parts[1].split(separator: ".").first ?? ""), (0..<count).contains(index) else { throw MediaError.invalid }
        if route == "segment/\(index).ts" { return (try await segments.segment(index), "video/mp2t") }
        if route == "captions/\(index).vtt" { return (Data(captions.webVTT(from: boundaries[index], to: boundaries[index + 1]).utf8), "text/vtt") }
        throw MediaError.invalid
    }

    private func send(_ data: Data, type: String, status: Int = 200, head: Bool = false, range: String? = nil, to connection: NWConnection) {
        var body = data, code = status, contentRange = ""
        if status == 200, let range {
            let parts = range.hasPrefix("bytes=") ? range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false) : []
            var first: Int?, last: Int?
            if parts.count == 2 {
                if parts[0].isEmpty, let suffix = Int(parts[1]), suffix > 0 { first = max(0, data.count - suffix); last = data.count - 1 }
                else { first = Int(parts[0]); last = parts[1].isEmpty ? data.count - 1 : Int(parts[1]) }
            }
            if let first, let last, first >= 0, first < data.count, last >= first {
                let end = min(last, data.count - 1)
                body = data.subdata(in: first..<(end + 1)); code = 206
                contentRange = "Content-Range: bytes \(first)-\(end)/\(data.count)\r\n"
            } else { code = 416; body = Data(); contentRange = "Content-Range: bytes */\(data.count)\r\n" }
        }
        let reason = code == 200 ? "OK" : code == 206 ? "Partial Content" : code == 416 ? "Range Not Satisfiable" : "Not Found"
        let header = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nAccept-Ranges: bytes\r\n\(contentRange)Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        if !head { response.append(body) }
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in self?.finish(connection) })
    }
}
