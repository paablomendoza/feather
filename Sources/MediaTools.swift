import Foundation
import Darwin

enum MediaError: LocalizedError {
    case unavailable, invalid, timedOut, networkChanged, processing(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: return "the media converter is missing. rebuild or reinstall feather."
        case .invalid: return "this media cannot be prepared for airplay. local playback is still available."
        case .timedOut: return "preparing the media took too long. try again; local playback is still available."
        case .networkChanged: return "the local network changed. reconnect airplay to continue on your receiver."
        case .processing: return "the media converter could not prepare this file. local playback is still available. details are in the playback log."
        }
    }
}

private final class MediaJob: @unchecked Sendable {
    static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var timedOut = false
    private var errorData = Data()

    func cancel(timedOut: Bool = false) {
        lock.lock()
        if timedOut && process?.isRunning != true { lock.unlock(); return }
        self.timedOut = timedOut
        cancelled = true
        let running = process
        lock.unlock()
        if let running, running.isRunning {
            running.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if running.isRunning { kill(running.processIdentifier, SIGKILL) }
            }
        }
    }

    func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) throws -> Data {
        let task = Process()
        task.executableURL = executable
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        let output = Pipe(), errors = Pipe()
        task.standardOutput = output
        task.standardError = errors
        lock.lock()
        guard !cancelled else { lock.unlock(); throw CancellationError() }
        process = task
        do { try task.run() } catch { process = nil; lock.unlock(); throw error }
        lock.unlock()
        let expiry = DispatchWorkItem { [weak self] in self?.cancel(timedOut: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: expiry)
        let errorReader = DispatchGroup()
        errorReader.enter()
        DispatchQueue.global().async { [self] in
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); errorData = data; lock.unlock()
            errorReader.leave()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        errorReader.wait()
        expiry.cancel()
        lock.lock()
        process = nil
        let wasCancelled = cancelled
        let failure = errorData
        let timeout = timedOut
        lock.unlock()
        if timeout { throw MediaError.timedOut }
        if wasCancelled { throw CancellationError() }
        guard task.terminationStatus == 0 else {
            throw MediaError.processing(String(decoding: failure.suffix(2000), as: UTF8.self))
        }
        return data
    }
}

struct MediaSubtitle {
    let stream: Int
    let title: String
    let text: Bool
    let isDefault: Bool
    var id: Int32 { Int32(1000 + stream) }
}

struct MediaInfo {
    let duration: Double
    let video: Int?
    let audio: Int?
    let width: Int
    let height: Int
    let fps: Double
    let subtitles: [MediaSubtitle]
    let startTime: Double
    let videoCodec: String
    let videoProfile: String
    let level: Int
    let pixelFormat: String
    let transfer: String
    let audioCodec: String
    let audioProfile: String
    let channels: Int
    let sampleRate: Int
    let avcCodec: String

    var canCopyVideo: Bool {
        videoCodec == "h264" && ["High", "Main", "Baseline", "Constrained Baseline", "100", "77", "66", "578"].contains(videoProfile)
            && width <= 1920 && height <= 1080 && level <= 42 && ["yuv420p", "nv12", "yuvj420p"].contains(pixelFormat)
            && !["smpte2084", "arib-std-b67"].contains(transfer)
    }
    var canCopyAudio: Bool { audioCodec == "aac" && ["LC", "1"].contains(audioProfile) && channels <= 2 && [44100, 48000].contains(sampleRate) }
}

struct MediaTools {
    let directory: URL

    func run(_ name: String = "ffmpeg", _ arguments: [String], timeout: TimeInterval = 45) async throws -> Data {
        let executable = directory.appendingPathComponent(name)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw MediaError.unavailable }
        let job = MediaJob()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                MediaJob.workers.addOperation {
                    let started = ProcessInfo.processInfo.systemUptime
                    let result = Result { try job.run(executable, arguments, timeout: timeout) }
                    if case .failure(let error) = result, !(error is CancellationError) {
                        let detail: String
                        if case MediaError.processing(let output) = error { detail = output }
                        else { detail = error.localizedDescription }
                        PlaybackLog.record("helper.failed", "tool=\(name) seconds=\(String(format: "%.2f", ProcessInfo.processInfo.systemUptime - started)) \(detail)")
                    }
                    continuation.resume(with: result)
                }
            }
        } onCancel: { job.cancel() }
    }

    func inspect(_ url: URL) async throws -> MediaInfo {
        let data = try await run("ffprobe", ["-v", "error", "-show_format", "-show_streams", "-show_data", "-of", "json", url.path], timeout: 20)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let format = object["format"] as? [String: Any] ?? [:]
        let streams = object["streams"] as? [[String: Any]] ?? []
        let video = streams.first { ($0["codec_type"] as? String) == "video" && (($0["disposition"] as? [String: Int])?["attached_pic"] ?? 0) == 0 }
        let audioStreams = streams.filter { ($0["codec_type"] as? String) == "audio" }
        let audio = audioStreams.first { (($0["disposition"] as? [String: Int])?["default"] ?? 0) == 1 } ?? audioStreams.first
        let duration = Double(format["duration"] as? String ?? "") ?? streams.compactMap { Double($0["duration"] as? String ?? "") }.max() ?? 0
        guard duration.isFinite, duration > 0, duration < 31_536_000, video != nil || audio != nil else { throw MediaError.invalid }
        let fraction = (video?["avg_frame_rate"] as? String ?? "24/1").split(separator: "/").compactMap { Double($0) }
        let fps = fraction.count == 2 && fraction[1] > 0 ? fraction[0] / fraction[1] : 24
        let bitmap = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"]
        let subtitles = streams.filter { ($0["codec_type"] as? String) == "subtitle" }.enumerated().map { offset, stream in
            let tags = stream["tags"] as? [String: String] ?? [:]
            return MediaSubtitle(stream: stream["index"] as? Int ?? offset, title: tags["title"] ?? tags["language"] ?? "track \(offset + 1)", text: !bitmap.contains(stream["codec_name"] as? String ?? ""), isDefault: ((stream["disposition"] as? [String: Int])?["default"] ?? 0) == 1)
        }
        let dump = video?["extradata"] as? String ?? ""
        let first = dump.split(separator: "\n").first.map(String.init) ?? ""
        let hex = first.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces).split(separator: " ").prefix(2).joined()
        let avc = hex.count == 8 && hex.hasPrefix("01") ? "avc1." + hex.dropFirst(2) : "avc1.640029"
        return MediaInfo(duration: duration, video: video?["index"] as? Int, audio: audio?["index"] as? Int, width: video?["width"] as? Int ?? 0, height: video?["height"] as? Int ?? 0, fps: max(1, min(60, fps.isFinite ? fps : 24)), subtitles: subtitles,
                         startTime: Double(format["start_time"] as? String ?? "") ?? 0,
                         videoCodec: video?["codec_name"] as? String ?? "", videoProfile: video?["profile"] as? String ?? "", level: video?["level"] as? Int ?? 0,
                         pixelFormat: video?["pix_fmt"] as? String ?? "", transfer: video?["color_transfer"] as? String ?? "",
                         audioCodec: audio?["codec_name"] as? String ?? "", audioProfile: audio?["profile"] as? String ?? "", channels: audio?["channels"] as? Int ?? 0,
                         sampleRate: Int(audio?["sample_rate"] as? String ?? "") ?? 0, avcCodec: avc)
    }

    func segmentBoundaries(_ url: URL, info: MediaInfo) async throws -> [Double]? {
        guard info.canCopyVideo else { return nil }
        let data = try await run("ffprobe", ["-v", "error", "-select_streams", "v:0", "-show_packets", "-show_entries", "packet=pts_time,flags", "-of", "csv=p=0", url.path], timeout: 20)
        var boundaries = [0.0]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let values = line.split(separator: ",")
            guard values.count >= 2, values[1].contains("K"), let pts = Double(values[0]), pts.isFinite else { continue }
            let time = pts - info.startTime
            if time >= boundaries.last! + 6 && time < info.duration - 0.1 { boundaries.append(time) }
        }
        boundaries.append(info.duration)
        guard zip(boundaries, boundaries.dropFirst()).allSatisfy({ $1 - $0 <= 30 }) else { return nil }
        return boundaries
    }

    func subtitles(_ url: URL, stream: Int? = nil) async throws -> [SubtitleCue] {
        if stream == nil, ["srt", "vtt"].contains(url.pathExtension.lowercased()),
           let data = try? Data(contentsOf: url), data.count <= 64 * 1024 * 1024 {
            let encoding: String.Encoding = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) ? .utf16 : .windowsCP1252
            if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: encoding) {
                return SubtitleCue.parse(text)
            }
        }
        var args = ["-nostdin", "-v", "error", "-i", url.path]
        if let stream { args += ["-map", "0:\(stream)"] }
        args += ["-c:s", "webvtt", "-f", "webvtt", "pipe:1"]
        return SubtitleCue.parse(String(decoding: try await run("ffmpeg", args, timeout: 30), as: UTF8.self))
    }
}
