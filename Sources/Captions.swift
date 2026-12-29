import AppKit

struct SubtitleCue: Equatable {
    let start: Double
    let end: Double
    let text: String

    static func parse(_ text: String) -> [SubtitleCue] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var result: [SubtitleCue] = []
        var index = 0
        func time(_ value: String) -> Double? {
            let tokens = value.replacingOccurrences(of: ",", with: ".").split(separator: ":")
            let parts = tokens.compactMap { Double($0) }
            guard parts.count == tokens.count, parts.count == 2 || parts.count == 3,
                  parts.allSatisfy({ $0.isFinite && $0 >= 0 }), parts.suffix(2).allSatisfy({ $0 < 60 }) else { return nil }
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        while index < lines.count {
            let range = lines[index].components(separatedBy: "-->")
            index += 1
            guard range.count == 2, let start = time(range[0].trimmingCharacters(in: .whitespaces)), let token = range[1].split(separator: " ").first, let end = time(String(token)), end > start else { continue }
            var body: [String] = []
            while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty { body.append(lines[index]); index += 1 }
            let payload = decodeEntities(body.joined(separator: "\n").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            result.append(SubtitleCue(start: start, end: end, text: payload))
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func decodeEntities(_ text: String) -> String {
        let expression = try! NSRegularExpression(pattern: "&(#(?:x[0-9a-fA-F]+|[0-9]+)|amp|lt|gt|nbsp|quot|apos);")
        var result = text
        let named = ["amp": "&", "lt": "<", "gt": ">", "nbsp": " ", "quot": "\"", "apos": "'"]
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: result), let tokenRange = Range(match.range(at: 1), in: text) else { continue }
            let token = String(text[tokenRange])
            let code = token.hasPrefix("#x") ? UInt32(token.dropFirst(2), radix: 16) : token.hasPrefix("#") ? UInt32(token.dropFirst()) : nil
            let value = named[token] ?? code.flatMap { UnicodeScalar($0 == 0 ? 0xfffd : $0).map(String.init) }
            if let value { result.replaceSubrange(range, with: value) }
        }
        return result
    }

    static func timestamp(_ seconds: Double) -> String {
        let ms = Int64(min(31_536_000, max(0, seconds.isFinite ? seconds : 0)) * 1000)
        return String(format: "%02lld:%02lld:%02lld.%03lld", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}

final class CaptionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cues: [SubtitleCue] = []
    private var delay: Double = 0
    private var enabled = false
    private var revision = 0

    func update(cues: [SubtitleCue]? = nil, delay: Double? = nil, enabled: Bool? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let cues, cues != self.cues { self.cues = cues; revision += 1 }
        if let delay, delay != self.delay { self.delay = delay; revision += 1 }
        if let enabled, enabled != self.enabled { self.enabled = enabled; revision += 1 }
    }

    func text(at seconds: Double) -> String {
        lock.lock(); defer { lock.unlock() }
        guard enabled else { return "" }
        let time = seconds - delay
        return cues.filter { $0.start <= time && time < $0.end }.map(\.text).joined(separator: "\n")
    }

    func webVTT(from start: Double, to end: Double) -> String {
        lock.lock(); defer { lock.unlock() }
        var text = "WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:\(Int64(AirPlayClock.offset * 90_000))\n\n"
        if enabled {
            for (index, cue) in cues.enumerated() where cue.end + delay > start && cue.start + delay < end {
                let escaped = cue.text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                text += "\(revision)-\(index)\n\(SubtitleCue.timestamp(max(start, cue.start + delay))) --> \(SubtitleCue.timestamp(min(end, cue.end + delay)))\n\(escaped)\n\n"
            }
        }
        return text
    }
}

final class CaptionOverlay: NSView {
    var style: SubtitleStyle { didSet { needsDisplay = true } }
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    var aspect: CGFloat = 16 / 9 { didSet { needsDisplay = true } }

    init(style: SubtitleStyle) { self.style = style; super.init(frame: .zero); identifier = .init("captions") }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let height = min(bounds.height, bounds.width / max(0.1, aspect))
        let width = min(bounds.width, height * aspect)
        let scale = max(0.6, min(1.6, height / 720))
        let font = NSFont(name: SubtitleStyle.fontName, size: CGFloat(style.size) * scale) ?? FeatherAppearance.font(CGFloat(style.size) * scale)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
        shadow.shadowBlurRadius = 4 * scale
        shadow.shadowOffset = NSSize(width: 0, height: -2 * scale)
        let caption = NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: style.color == 0xFFFF00 ? NSColor.yellow : NSColor.white,
            .shadow: shadow, .strokeColor: NSColor.black.withAlphaComponent(0.55), .strokeWidth: -Double(style.outline) / 2,
        ])
        let limit = max(1, width * 0.85)
        let size = caption.boundingRect(with: NSSize(width: limit, height: height), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        caption.draw(with: NSRect(x: bounds.midX - limit / 2, y: bounds.midY - height / 2 + CGFloat(style.margin) * scale, width: limit, height: ceil(size.height)), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}
