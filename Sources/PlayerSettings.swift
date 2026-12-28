import Foundation
import MediaAccessibility
import CoreText

struct SubtitleStyle: Equatable {
    var size = 28
    static let fontName: String = {
        let descriptor = MACaptionAppearanceCopyFontDescriptorForStyle(.user, nil, .default).takeRetainedValue()
        return CTFontCopyFamilyName(CTFontCreateWithFontDescriptor(descriptor, 28, nil)) as String
    }()
    var color = 0xFFFFFF
    var outline = 2
    var margin = 28

    init(preferences: UserDefaults) {
        if let value = preferences.object(forKey: "subtitles.size") as? Int { size = min(72, max(12, value)) }
        if let value = preferences.object(forKey: "subtitles.color") as? Int { color = value == 0xFFFF00 ? 0xFFFF00 : 0xFFFFFF }
        if let value = preferences.object(forKey: "subtitles.outline") as? Int { outline = min(6, max(0, value)) }
        if let value = preferences.object(forKey: "subtitles.margin") as? Int { margin = min(200, max(0, value)) }
    }

    var arguments: [String] {
        ["--freetype-font=\(Self.fontName)", "--freetype-fontsize=\(size)",
         "--freetype-color=\(color)", "--freetype-outline-thickness=\(outline)",
         "--freetype-outline-color=0", "--freetype-outline-opacity=80", "--freetype-background-opacity=0",
         "--freetype-shadow-opacity=200", "--freetype-shadow-color=0",
         "--freetype-shadow-angle=90", "--freetype-shadow-distance=0.04", "--sub-margin=\(margin)"]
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
