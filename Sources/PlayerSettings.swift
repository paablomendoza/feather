import Foundation

struct SubtitleStyle: Equatable {
    var size = 28
    var color = 0xDDDDDD
    var outline = 2
    var margin = 28

    init(preferences: UserDefaults) {
        if let value = preferences.object(forKey: "subtitles.size") as? Int { size = min(72, max(12, value)) }
        if let value = preferences.object(forKey: "subtitles.color") as? Int { color = [0x5C9B73, 0x0F3040].contains(value) ? 0xB8B8B8 : min(0xFFFFFF, max(0, value)) }
        if let value = preferences.object(forKey: "subtitles.outline") as? Int { outline = min(6, max(0, value)) }
        if let value = preferences.object(forKey: "subtitles.margin") as? Int { margin = min(200, max(0, value)) }
    }

    var arguments: [String] {
        ["--freetype-font=Helvetica", "--freetype-fontsize=\(size)",
         "--freetype-color=\(color)", "--freetype-outline-thickness=\(outline)",
         "--freetype-outline-color=0", "--freetype-background-opacity=0",
         "--freetype-shadow-opacity=0", "--sub-margin=\(margin)"]
    }

    func save(to preferences: UserDefaults) {
        preferences.set(size, forKey: "subtitles.size")
        preferences.set(color, forKey: "subtitles.color")
        preferences.set(outline, forKey: "subtitles.outline")
        preferences.set(margin, forKey: "subtitles.margin")
    }
}

struct SubtitleTrack: Equatable {
    let id: Int32
    let title: String
}
