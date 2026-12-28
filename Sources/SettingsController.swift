import AppKit

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class SettingsController: NSViewController {
    var onApply: (() -> Void)?
    var onOpen: (() -> Void)?
    var onLoadSubtitle: (() -> Void)?
    var onSubtitleTrack: ((Int32) -> Void)?
    private let preferences: UserDefaults
    private let rate = NSPopUpButton()
    private let repeatFile = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let onTop = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let tracks = NSPopUpButton()
    private let size = NSPopUpButton()
    private let color = NSPopUpButton()
    private let outline = NSPopUpButton()
    private let margin = NSPopUpButton()
    private let delay = NSTextField(string: "0")
    let openMediaButton = FeatherButton(title: "open media…", target: nil, action: nil)
    let loadSubtitleButton = FeatherButton(title: "load subtitle file…", target: nil, action: nil)
    let applyButton = FeatherButton(title: "apply", target: nil, action: nil)
    private var availableTracks: [SubtitleTrack] = []
    private let playbackSection = NSStackView()
    private let subtitlesSection = NSStackView()

    init(preferences: UserDefaults) {
        self.preferences = preferences
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        view = SettingsDocumentView(frame: NSRect(x: 0, y: 0, width: 500, height: 420))
        populate(rate, items: [("0.5×", 50), ("0.75×", 75), ("1×", 100), ("1.25×", 125), ("1.5×", 150), ("2×", 200)])
        configureSection(playbackSection, title: "playback", rows: [("speed", rate), ("repeat current file", repeatFile), ("always on top", onTop)])
        tracks.target = self
        tracks.action = #selector(trackChanged)
        populate(size, items: [16, 20, 24, 28, 32, 36, 40, 48, 56, 72].map { ("\($0) px", $0) })
        populate(color, items: [("light gray", 0xDDDDDD), ("gray", 0xAAAAAA), ("white", 0xB8B8B8)])
        populate(outline, items: [("off", 0), ("thin", 1), ("medium", 2), ("thick", 4), ("heavy", 6)])
        populate(margin, items: [0, 16, 28, 40, 60, 80, 120, 160, 200].map { ("\($0) px", $0) })
        delay.formatter = {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.minimum = -30
            formatter.maximum = 30
            formatter.maximumFractionDigits = 2
            formatter.allowsFloats = true
            return formatter
        }()
        delay.focusRingType = .none
        configureSection(subtitlesSection, title: "subtitles", rows: [("track", tracks), ("text size", size), ("text color", color), ("outline", outline), ("bottom margin", margin), ("delay (seconds)", delay)])
        for (button, action, id) in [(openMediaButton, #selector(openMedia), "settings.open"), (loadSubtitleButton, #selector(loadSubtitleFile), "settings.loadSubtitle"), (applyButton, #selector(applySettings), "settings.apply")] {
            button.target = self
            button.action = action
            button.identifier = .init(id)
            button.isBordered = false
            button.font = FeatherAppearance.font(12)
            button.contentTintColor = FeatherAppearance.gray
            FeatherAppearance.controlBackground(button)
        }
        applyButton.contentTintColor = FeatherAppearance.gray
        FeatherAppearance.apply(to: view)
        fit(width: 500)
    }

    private func configureSection(_ section: NSStackView, title: String, rows: [(String, NSControl)]) {
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 14
        view.addSubview(section)
        section.addArrangedSubview(label(title, size: 13, bold: true))
        let grid = form(rows)
        section.addArrangedSubview(grid)
        grid.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
    }

    func fit(width: CGFloat) {
        let columns = width >= 660
        let sectionWidth = columns ? (width - 72) / 2 : width - 48
        var top: CGFloat = 20
        var bottom: CGFloat = 0
        for (index, section) in [playbackSection, subtitlesSection].enumerated() {
            section.setFrameSize(NSSize(width: sectionWidth, height: section.frame.height))
            section.layoutSubtreeIfNeeded()
            let height = section.fittingSize.height
            section.frame = NSRect(x: columns && index == 1 ? sectionWidth + 48 : 24, y: top, width: sectionWidth, height: height)
            bottom = max(bottom, top + height)
            if !columns { top += height + 24 }
        }
        view.setFrameSize(NSSize(width: width, height: bottom + 20))
    }

    func refresh(_ snapshot: PlaybackSnapshot) {
        _ = view
        let style = SubtitleStyle(preferences: preferences)
        rate.selectItem(withTag: Int((preferences.object(forKey: "rate") as? Double ?? 1) * 100))
        repeatFile.state = preferences.bool(forKey: "repeatFile") ? .on : .off
        onTop.state = preferences.bool(forKey: "onTop") ? .on : .off
        size.selectItem(withTag: style.size)
        color.selectItem(withTag: style.color)
        outline.selectItem(withTag: style.outline)
        margin.selectItem(withTag: style.margin)
        delay.doubleValue = preferences.double(forKey: "subtitles.delay")
        updateTracks(snapshot, force: true)
    }

    func updateTracks(_ snapshot: PlaybackSnapshot, force: Bool = false) {
        guard isViewLoaded else { return }
        let items = snapshot.subtitleTracks.isEmpty ? [SubtitleTrack(id: -1, title: "off")] : snapshot.subtitleTracks
        if force || items != availableTracks {
            availableTracks = items
            populate(tracks, items: items.map { ($0.title.lowercased(), Int($0.id)) })
        }
        tracks.selectItem(withTag: Int(snapshot.subtitleID))
        tracks.isEnabled = snapshot.hasVideo
        loadSubtitleButton.isEnabled = snapshot.hasVideo
    }

    private func label(_ title: String, size: CGFloat, bold: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: title)
        field.font = FeatherAppearance.font(size, bold: bold)
        field.textColor = FeatherAppearance.gray
        return field
    }

    private func populate(_ popup: NSPopUpButton, items: [(String, Int)]) {
        popup.removeAllItems()
        for (title, tag) in items {
            popup.addItem(withTitle: title)
            popup.lastItem?.tag = tag
        }
        popup.font = FeatherAppearance.font(12)
        popup.menu?.font = FeatherAppearance.font(12)
    }

    private func form(_ rows: [(String, NSControl)]) -> NSGridView {
        let grid = NSGridView(views: rows.map { [label($0.0, size: 12), $0.1] })
        grid.rowSpacing = 9
        grid.columnSpacing = 12
        grid.column(at: 0).width = 136
        grid.column(at: 1).xPlacement = .fill
        for (title, control) in rows {
            control.setAccessibilityLabel(title)
            control.heightAnchor.constraint(equalToConstant: 23).isActive = true
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        return grid
    }

    @objc private func openMedia() { onOpen?() }
    @objc private func loadSubtitleFile() { onLoadSubtitle?() }
    @objc private func trackChanged() { onSubtitleTrack?(Int32(tracks.selectedTag())) }
    @objc private func applySettings() {
        view.window?.makeFirstResponder(nil)
        var style = SubtitleStyle(preferences: preferences)
        style.size = size.selectedTag()
        style.color = color.selectedTag()
        style.outline = outline.selectedTag()
        style.margin = margin.selectedTag()
        style.save(to: preferences)
        preferences.set(Double(rate.selectedTag()) / 100, forKey: "rate")
        preferences.set(repeatFile.state == .on, forKey: "repeatFile")
        preferences.set(onTop.state == .on, forKey: "onTop")
        preferences.set(min(30, max(-30, delay.doubleValue)), forKey: "subtitles.delay")
        onApply?()
    }
}
