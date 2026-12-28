import Foundation
import Network
import Darwin

private actor AirPlaySegments {
    let source: URL
    let info: MediaInfo
    let tools: MediaTools
    let directory: URL
    private var pending: [Int: Task<Data, Error>] = [:]
    private var cached: [Int: Data] = [:]
    private var order: [Int] = []
    private var bytes = 0
    private var stopped = false

    init(source: URL, info: MediaInfo, tools: MediaTools) throws {
        self.source = source; self.info = info; self.tools = tools
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("feather-airplay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    func segment(_ index: Int) async throws -> Data {
        guard !stopped, index >= 0, Double(index) * 6 < info.duration else { throw MediaError.invalid }
        if let data = cached[index] { return data }
        if let task = pending[index] { return try await task.value }
        let source = source, info = info, tools = tools, directory = directory
        let task = Task<Data, Error> {
            let output = directory.appendingPathComponent("\(index).ts")
            defer { try? FileManager.default.removeItem(at: output) }
            let start = Double(index) * 6
            var base = ["-nostdin", "-v", "error", "-y", "-ss", String(start), "-i", source.path]
            if let video = info.video { base += ["-map", "0:\(video)"] }
            if let audio = info.audio { base += ["-map", "0:\(audio)"] }
            base += ["-t", String(min(6, info.duration - start)), "-sn", "-dn", "-map_metadata", "-1"]
            var videoOptions: [String] = []
            if info.video != nil {
                videoOptions = ["-vf", "scale=w='min(1920,iw)':h='min(1080,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p", "-r", String(info.fps), "-profile:v", "high", "-level:v", "4.2", "-b:v", "8000k", "-maxrate", "10000k", "-bufsize", "16000k", "-g", "360", "-bf", "0"]
            }
            let audioOptions = info.audio == nil ? [] : ["-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-ac", "2"]
            let tail = audioOptions + ["-muxdelay", "0", "-muxpreload", "0", "-output_ts_offset", String(start), "-f", "mpegts", output.path]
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
            cached[index] = data; order.append(index); bytes += data.count
            while bytes > 96 * 1024 * 1024 && order.count > 2 {
                let oldest = order.removeFirst()
                bytes -= cached.removeValue(forKey: oldest)?.count ?? 0
            }
            return data
        } catch { pending[index] = nil; throw error }
    }

    func stop() async {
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
    private(set) var url: URL?
    var diagnostics: String { queue.sync { "requests=\(served) clients=\(clients.sorted().joined(separator: ","))" } }

    init(source: URL, info: MediaInfo, tools: MediaTools, captions: CaptionStore) throws {
        self.info = info; self.captions = captions
        segments = try AirPlaySegments(source: source, info: info, tools: tools)
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start(at position: Double) async throws -> URL {
        let url: URL = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
            guard !stopped else { continuation.resume(throwing: CancellationError()); return }
            startContinuation = continuation
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, let continuation = startContinuation else { return }
                switch state {
                case .ready:
                    startContinuation = nil
                    guard let port = listener.port, let address = Self.localAddress(), let url = URL(string: "http://\(address):\(port.rawValue)/\(token)/master.m3u8") else {
                        continuation.resume(throwing: MediaError.processing("connect to a local network to use airplay")); return
                    }
                    continuation.resume(returning: url)
                case .failed(let error): startContinuation = nil; continuation.resume(throwing: error)
                case .cancelled: startContinuation = nil; continuation.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.start(queue: queue)
            }
        }
        self.url = url
        _ = try await segments.segment(0)
        let index = max(0, min(Int(info.duration / 6), Int(position / 6)))
        if index > 0 { _ = try await segments.segment(index) }
        return url
    }

    func stop() {
        listener.cancel()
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
        if case let .hostPort(host, _) = connection.endpoint { clients.insert(String(describing: host)) }
        let head = words[0] == "HEAD"
        let id = ObjectIdentifier(connection)
        requests[id] = Task { [weak self] in
            guard let self else { return }
            do {
                let (data, type) = try await resource(route)
                try Task.checkCancellation()
                queue.async { [self] in
                    guard !self.stopped else { self.finish(connection); return }
                    self.send(data, type: type, head: head, to: connection)
                }
            } catch {
                queue.async { [self] in self.send(Data(), type: "text/plain", status: 404, to: connection) }
            }
        }
    }

    func resource(_ route: String) async throws -> (Data, String) {
        let count = Int(ceil(info.duration / 6))
        if route == "master.m3u8" {
            let codecs = [info.video == nil ? nil : "avc1.64002a", info.audio == nil ? nil : "mp4a.40.2"].compactMap { $0 }.joined(separator: ",")
            let text = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"captions\",NAME=\"subtitles\",AUTOSELECT=YES,DEFAULT=YES,URI=\"subtitles.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=12000000,CODECS=\"\(codecs)\",SUBTITLES=\"captions\"\nvideo.m3u8\n"
            return (Data(text.utf8), "application/vnd.apple.mpegurl")
        }
        if route == "video.m3u8" || route == "subtitles.m3u8" {
            let subtitle = route == "subtitles.m3u8"
            var text = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:0\n"
            for index in 0..<count {
                text += "#EXTINF:\(String(format: "%.6f", min(6, info.duration - Double(index) * 6))),\n\(subtitle ? "captions" : "segment")/\(index).\(subtitle ? "vtt" : "ts")\n"
            }
            return (Data((text + "#EXT-X-ENDLIST\n").utf8), "application/vnd.apple.mpegurl")
        }
        let parts = route.split(separator: "/")
        guard parts.count == 2, let index = Int(parts[1].split(separator: ".").first ?? ""), (0..<count).contains(index) else { throw MediaError.invalid }
        if route == "segment/\(index).ts" { return (try await segments.segment(index), "video/mp2t") }
        if route == "captions/\(index).vtt" { return (Data(captions.webVTT(from: Double(index) * 6, to: min(info.duration, Double(index + 1) * 6)).utf8), "text/vtt") }
        throw MediaError.invalid
    }

    private func send(_ data: Data, type: String, status: Int = 200, head: Bool = false, to connection: NWConnection) {
        let header = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Not Found")\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        if !head { response.append(data) }
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in self?.finish(connection) })
    }
}
