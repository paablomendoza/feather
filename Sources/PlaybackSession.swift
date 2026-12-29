import Foundation
import UniformTypeIdentifiers

enum MediaFiles {
    private static let extensions = ["mp4", "m4v", "mov", "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "aifc", "caf", "au", "ac3", "eac3", "dts", "mkv", "mka", "webm", "weba", "ogg", "oga", "ogv", "ogm", "opus", "flac", "wmv", "wma", "flv", "avi", "divx", "mpg", "mpeg", "mpe", "m2v", "vob", "ts", "mts", "m2ts", "3gp", "3g2"]
    static let contentTypes: [UTType] = [.audio, .movie] + extensions.compactMap { UTType(filenameExtension: $0) }

    static func accepts(_ url: URL) -> Bool {
        guard url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: url.path) else { return false }
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        guard type?.conforms(to: .image) != true else { return false }
        return type?.conforms(to: .audio) == true || type?.conforms(to: .movie) == true || extensions.contains(ext)
    }

    static func acceptsSubtitle(_ url: URL) -> Bool {
        url.isFileURL && ["srt", "vtt", "ass", "ssa"].contains(url.pathExtension.lowercased())
            && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isReadableFile(atPath: url.path)
    }
}

struct PlaybackSession {
    private(set) var files: [URL] = []
    private(set) var index = 0
    var current: URL? { files.indices.contains(index) ? files[index] : nil }

    mutating func replace(with urls: [URL]) {
        var seen = Set<URL>()
        files = urls.filter(MediaFiles.accepts).map(\.standardizedFileURL).filter { seen.insert($0).inserted }
        index = 0
    }

    mutating func advance(by direction: Int) -> URL? {
        guard files.indices.contains(index + direction) else { return nil }
        index += direction
        return current
    }
}

func playbackTime(_ milliseconds: Int64) -> String {
    let seconds = max(0, milliseconds) / 1000
    if seconds >= 3600 {
        return String(format: "%lld:%02lld:%02lld", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    return String(format: "%lld:%02lld", seconds / 60, seconds % 60)
}
