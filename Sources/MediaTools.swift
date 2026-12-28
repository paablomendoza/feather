import Foundation
import Darwin

enum MediaError: LocalizedError {
    case unavailable, invalid, processing(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: return "media converter is unavailable"
        case .invalid: return "unable to read this media"
        case .processing(let message): return message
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
    private var errorData = Data()

    func cancel() {
        lock.lock()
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
        let expiry = DispatchWorkItem { [weak self] in self?.cancel() }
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
        lock.unlock()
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
                    continuation.resume(with: Result { try job.run(executable, arguments, timeout: timeout) })
                }
            }
        } onCancel: { job.cancel() }
    }

    func inspect(_ url: URL) async throws -> MediaInfo {
        let data = try await run("ffprobe", ["-v", "error", "-show_format", "-show_streams", "-of", "json", url.path], timeout: 20)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let format = object["format"] as? [String: Any] ?? [:]
        let streams = object["streams"] as? [[String: Any]] ?? []
        let video = streams.first { ($0["codec_type"] as? String) == "video" && (($0["disposition"] as? [String: Int])?["attached_pic"] ?? 0) == 0 }
        let audio = streams.first { ($0["codec_type"] as? String) == "audio" }
        let duration = Double(format["duration"] as? String ?? "") ?? streams.compactMap { Double($0["duration"] as? String ?? "") }.max() ?? 0
        guard duration.isFinite, duration > 0, video != nil || audio != nil else { throw MediaError.invalid }
        let fraction = (video?["avg_frame_rate"] as? String ?? "24/1").split(separator: "/").compactMap { Double($0) }
        let fps = fraction.count == 2 && fraction[1] > 0 ? fraction[0] / fraction[1] : 24
        let bitmap = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"]
        let subtitles = streams.filter { ($0["codec_type"] as? String) == "subtitle" }.enumerated().map { offset, stream in
            let tags = stream["tags"] as? [String: String] ?? [:]
            return MediaSubtitle(stream: stream["index"] as? Int ?? offset, title: tags["title"] ?? tags["language"] ?? "track \(offset + 1)", text: !bitmap.contains(stream["codec_name"] as? String ?? ""), isDefault: ((stream["disposition"] as? [String: Int])?["default"] ?? 0) == 1)
        }
        return MediaInfo(duration: duration, video: video?["index"] as? Int, audio: audio?["index"] as? Int, width: video?["width"] as? Int ?? 0, height: video?["height"] as? Int ?? 0, fps: max(1, min(60, fps.isFinite ? fps : 24)), subtitles: subtitles)
    }

    func subtitles(_ url: URL, stream: Int? = nil) async throws -> [SubtitleCue] {
        if stream == nil, ["srt", "vtt"].contains(url.pathExtension.lowercased()), let text = try? String(contentsOf: url, encoding: .utf8) {
            return SubtitleCue.parse(text)
        }
        var args = ["-nostdin", "-v", "error", "-i", url.path]
        if let stream { args += ["-map", "0:\(stream)"] }
        args += ["-c:s", "webvtt", "-f", "webvtt", "pipe:1"]
        return SubtitleCue.parse(String(decoding: try await run("ffmpeg", args, timeout: 30), as: UTF8.self))
    }
}
