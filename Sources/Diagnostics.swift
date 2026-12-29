import Foundation
import os

enum PlaybackLog {
    private static let logger = Logger(subsystem: "app.feather.player", category: "playback")
    private static let queue = DispatchQueue(label: "feather.diagnostics")
    static var fileURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/feather/playback.log")
    }

    static func record(_ event: String, _ detail: String = "") {
        let message = event + (detail.isEmpty ? "" : " " + detail)
        logger.info("\(message, privacy: .public)")
        queue.async {
            let url = fileURL
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 1_048_576 {
                    let previous = url.appendingPathExtension("previous")
                    try? FileManager.default.removeItem(at: previous)
                    try FileManager.default.moveItem(at: url, to: previous)
                }
            } catch { /* A missing log must not interrupt playback. */ }
            let line = "\(ISO8601DateFormatter().string(from: Date())) \(message.replacingOccurrences(of: "\n", with: " ").prefix(2000))\n"
            if !FileManager.default.fileExists(atPath: url.path) { _ = FileManager.default.createFile(atPath: url.path, contents: nil) }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            }
        }
    }
}
