import Foundation

private struct StreamPacket {
    let pts: Double
    let duration: Double
}

func checkStreamContinuity(fixtures: URL, tools: MediaTools) async throws {
    for (name, remux) in [("fractional.mp4", false), ("fractional.mp4", true), ("surround.mkv", true)] {
        let source = fixtures.appendingPathComponent(name)
        let info = try await tools.inspect(source)
        let index = remux ? try await tools.segmentBoundaries(source, info: info) : nil
        let stream = try AirPlayBridge(source: source, info: info, tools: tools, captions: CaptionStore(), boundaries: index)
        defer { stream.stop() }
        try expect(stream.copiesVideo == remux, "The continuity test must exercise both video encoding and remuxing")
        let (playlist, _) = try await stream.resource("video.m3u8")
        let durations = String(decoding: playlist, as: UTF8.self).components(separatedBy: "\n").compactMap { line -> Double? in
            guard line.hasPrefix("#EXTINF:") else { return nil }
            return Double(line.dropFirst(8).trimmingCharacters(in: CharacterSet(charactersIn: ",")))
        }
        var start = 0.0
        var previousAudioEnd: Double?
        var previousVideoEnd: Double?
        var maximumAudioGap = 0.0
        var maximumVideoGap = 0.0
        let temporary = fixtures.appendingPathComponent("continuity.ts")
        defer { try? FileManager.default.removeItem(at: temporary) }
        for segment in durations.indices {
            let (data, _) = try await stream.resource("segment/\(segment).ts")
            try data.write(to: temporary)
            let result = try await tools.run("ffprobe", ["-v", "error", "-show_packets", "-show_entries", "packet=stream_index,pts_time,duration_time", "-of", "json", temporary.path])
            let packets = (try JSONSerialization.jsonObject(with: result) as! [String: Any])["packets"] as! [[String: Any]]
            func values(_ kind: Int) -> [StreamPacket] {
                packets.filter { $0["stream_index"] as? Int == kind }.compactMap {
                    guard let pts = Double($0["pts_time"] as? String ?? ""), let duration = Double($0["duration_time"] as? String ?? "") else { return nil }
                    return StreamPacket(pts: pts - AirPlayClock.offset, duration: duration)
                }.sorted { $0.pts < $1.pts }
            }
            let video = values(0), audio = values(1)
            try expect(!video.isEmpty && !audio.isEmpty, "Each segment must contain decodable video and audio packets")
            if let previousAudioEnd {
                let gap = audio.first!.pts - previousAudioEnd
                maximumAudioGap = max(maximumAudioGap, abs(gap))
                try expect(abs(gap) < 0.001, "Audio samples must not overlap or disappear at segment \(segment) of \(name): \(gap) seconds")
            }
            if let previousVideoEnd {
                let gap = video.first!.pts - previousVideoEnd
                maximumVideoGap = max(maximumVideoGap, abs(gap))
                try expect(abs(gap) < 0.002, "Video frames must remain continuous at segment \(segment) of \(name): \(gap) seconds")
            }
            try expect(abs(video.first!.pts - start) <= 1 / info.fps + 0.002, "Video timestamps must remain on the source clock rather than accumulating rounding errors")
            try expect(audio.first!.pts >= start - 0.001 && audio.first!.pts - start < 0.025, "Audio must stay within one AAC frame of the same source clock")
            previousAudioEnd = audio.last!.pts + audio.last!.duration
            previousVideoEnd = video.last!.pts + video.last!.duration
            start += durations[segment]
        }
        let (again, _) = try await stream.resource("segment/0.ts")
        try expect(!again.isEmpty, "Previously generated segments must remain readable")
        print("PASS: \(name) \(remux ? "remux" : "transcode") continuity across \(durations.count) segments; audio gap < \(String(format: "%.3f", maximumAudioGap * 1000)) ms; video gap < \(String(format: "%.3f", maximumVideoGap * 1000)) ms; \(await stream.cacheMetrics())")
    }
    let commands = MediaTools(directory: URL(fileURLWithPath: "/bin"))
    do {
        _ = try await commands.run("sleep", ["2"], timeout: 0.05)
        throw TestFailure(description: "An expired conversion must report a timeout")
    } catch MediaError.timedOut { }
    let cancelled = Task { try await commands.run("sleep", ["2"]) }
    try await Task.sleep(nanoseconds: 30_000_000)
    cancelled.cancel()
    do {
        _ = try await cancelled.value
        throw TestFailure(description: "A cancelled conversion must not report success")
    } catch is CancellationError { }
    print("PASS: helper timeout and explicit cancellation remain distinct")
}
