import AppKit

final class SettingsOverlay: NSView {
    var onDismiss: (() -> Void)?
    private let controller: SettingsController
    private let panel = NSView()
    private let scroll = NSScrollView()
    private let title = NSTextField(labelWithString: "settings")
    private let close = FeatherButton()
    private let headerLine = NSBox()
    private let footerLine = NSBox()

    init(controller: SettingsController) {
        self.controller = controller
        super.init(frame: .zero)
        identifier = .init("settings.overlay")
        panel.identifier = .init("settings.panel")
        panel.wantsLayer = true
        panel.layer?.backgroundColor = NSColor(white: 0.065, alpha: 0.75).cgColor
        panel.layer?.cornerRadius = 16
        panel.layer?.shadowColor = NSColor.black.cgColor
        panel.layer?.shadowOpacity = 0.18
        panel.layer?.shadowRadius = 12
        panel.layer?.shadowOffset = NSSize(width: 0, height: -3)
        addSubview(panel)
        title.font = FeatherAppearance.font(20, bold: true)
        title.textColor = FeatherAppearance.gray
        panel.addSubview(title)
        close.identifier = .init("settings.close")
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "close settings")
        close.imagePosition = .imageOnly
        close.isBordered = false
        close.contentTintColor = FeatherAppearance.gray
        close.font = FeatherAppearance.font(12)
        close.setAccessibilityLabel("close settings")
        close.target = self
        close.action = #selector(dismiss)
        FeatherAppearance.controlBackground(close)
        panel.addSubview(close)
        scroll.identifier = .init("settings.scroll")
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = controller.view
        panel.addSubview(scroll)
        for button in [controller.openMediaButton, controller.loadSubtitleButton, controller.applyButton] { panel.addSubview(button) }
        for line in [headerLine, footerLine] {
            line.boxType = .separator
            panel.addSubview(line)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let width = min(bounds.width - 32, max(500, min(1040, bounds.width * 0.72)))
        let height = min(bounds.height - 32, max(228, min(430, bounds.height * 0.72)))
        panel.frame = NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        title.frame = NSRect(x: 24, y: height - 47, width: 88, height: 28)
        controller.openMediaButton.frame = NSRect(x: 122, y: height - 48, width: 104, height: 28)
        controller.loadSubtitleButton.frame = NSRect(x: 234, y: height - 48, width: 138, height: 28)
        close.frame = NSRect(x: width - 52, y: height - 48, width: 28, height: 28)
        headerLine.frame = NSRect(x: 24, y: height - 68, width: width - 48, height: 1)
        footerLine.frame = NSRect(x: 24, y: 56, width: width - 48, height: 1)
        controller.applyButton.frame = NSRect(x: width - 104, y: 16, width: 80, height: 28)
        scroll.frame = NSRect(x: 0, y: 64, width: width, height: height - 136)
        controller.fit(width: scroll.contentSize.width)
    }

    func scrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func containsPanelPoint(_ point: NSPoint) -> Bool { panel.frame.contains(point) }

    override func mouseDown(with event: NSEvent) {
        if !panel.frame.contains(convert(event.locationInWindow, from: nil)) { onDismiss?() }
    }

    @objc private func dismiss() { onDismiss?() }
}
