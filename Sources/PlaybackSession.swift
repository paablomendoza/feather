import Foundation

struct PlaybackSession {
    private(set) var files: [URL] = []
    private(set) var index = 0
    var current: URL? { files.indices.contains(index) ? files[index] : nil }

    mutating func replace(with urls: [URL]) {
        var seen = Set<URL>()
        files = urls.filter(\.isFileURL).map(\.standardizedFileURL).filter { seen.insert($0).inserted }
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
