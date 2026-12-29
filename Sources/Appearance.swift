import AppKit

enum FeatherAppearance {
    static let gray = NSColor(white: 0.72, alpha: 1)
    static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        NSFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: size)!
    }
    static func apply(to view: NSView) {
        if let control = view as? NSControl { control.font = font(control.font?.pointSize ?? 12, bold: control.font?.fontDescriptor.symbolicTraits.contains(.bold) == true) }
        if let popup = view as? NSPopUpButton { popup.menu?.font = font(12) }
        view.subviews.forEach { apply(to: $0) }
    }
    static func overlayText(_ text: String, size: CGFloat) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font(size), .foregroundColor: gray])
    }
    static func controlBackground(_ view: NSView, radius: CGFloat = 10) {
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(white: 0.16, alpha: 0.55).cgColor
        view.layer?.cornerRadius = radius
        view.layer?.shadowColor = NSColor.black.cgColor
        view.layer?.shadowOpacity = 0.07
        view.layer?.shadowRadius = 4
        view.layer?.shadowOffset = NSSize(width: 0, height: -2)
    }
}

final class FeatherButton: NSButton {
    private var hoverArea: NSTrackingArea?
    private var hovering = false
    private var pressing = false
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled { hovering = false; pressing = false }
            feedback()
        }
    }

    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .enabledDuringMouseDrag], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovering = isEnabled; feedback() }
    override func mouseExited(with event: NSEvent) { hovering = false; feedback() }
    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        pressing = flag
        feedback()
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressing = true
        feedback()
        super.mouseDown(with: event)
        pressing = false
        feedback()
    }
    private func feedback() {
        guard let layer else { return }
        let pressed = pressing && isEnabled
        let hovered = hovering && isEnabled
        let color = NSColor(white: pressed ? 0.42 : hovered ? 0.30 : 0.16, alpha: pressed ? 0.75 : hovered ? 0.65 : 0.55).cgColor
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        animation.toValue = color
        animation.duration = pressed ? 0.12 : hovered ? 0.30 : 0.40
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = color
        CATransaction.commit()
        layer.add(animation, forKey: "button.feedback")
    }
}

final class TimelineSlider: NSSlider {
    var onHover: ((CGFloat?) -> Void)?
    var duration: Int64 = 0
    private(set) var isScrubbing = false
    private(set) var hoverFraction: CGFloat?
    private var hoverArea: NSTrackingArea?
    private var originX: CGFloat = 0
    private var originValue: Double = 0
    private var preciseDrag = false
    private var dragged = false
    var previewPosition: Int64? { isScrubbing ? Int64((doubleValue * Double(duration)).rounded()) : nil }
    var knobCenter: NSPoint { NSPoint(x: bounds.minX + bounds.width * CGFloat(doubleValue), y: bounds.midY) }

    override var doubleValue: Double {
        get { super.doubleValue }
        set { super.doubleValue = min(1, max(0, newValue.isFinite ? newValue : 0)); needsDisplay = true }
    }
    override func draw(_ dirtyRect: NSRect) {
        let bar = NSRect(x: bounds.minX, y: bounds.midY - 0.5, width: bounds.width, height: 1)
        NSColor(white: 0.55, alpha: 0.65).setFill()
        NSBezierPath(rect: bar).fill()
        FeatherAppearance.gray.withAlphaComponent(isEnabled ? 1 : 0.25).setFill()
        NSBezierPath(rect: NSRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(doubleValue), height: 1)).fill()
        NSBezierPath(ovalIn: NSRect(x: knobCenter.x - 2.5, y: knobCenter.y - 2.5, width: 5, height: 5)).fill()
    }
    private func fraction(at x: CGFloat) -> Double { min(1, max(0, Double((x - bounds.minX) / max(1, bounds.width)))) }
    private func quantized(_ fraction: Double) -> Double {
        guard duration > 0 else { return 0 }
        let milliseconds = (fraction * Double(duration) / 1000).rounded() * 1000
        return min(1, max(0, milliseconds / Double(duration)))
    }
    private func preview(at x: CGFloat) {
        hoverFraction = CGFloat(fraction(at: x))
        onHover?(hoverFraction)
    }
    func beginScrubbing(at x: CGFloat, precise: Bool) {
        isScrubbing = true
        originX = x; originValue = doubleValue; dragged = false
        preciseDrag = precise || abs(x - knobCenter.x) <= 8
        if !precise { doubleValue = quantized(fraction(at: x)) }
        preview(at: x)
    }
    func continueScrubbing(at x: CGFloat) {
        if abs(x - originX) >= 0.5 { dragged = true }
        if dragged {
            doubleValue = preciseDrag
                ? quantized(originValue + Double(x - originX) * 1000 / Double(max(1, duration)))
                : quantized(fraction(at: x))
        }
        preview(at: x)
    }
    func endScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        sendAction(action, to: target)
        onHover?(hoverFraction)
    }
    func step(seconds: Int) {
        guard isEnabled, duration > 0 else { return }
        doubleValue = quantized(doubleValue + Double(seconds * 1000) / Double(duration))
        sendAction(action, to: target)
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, duration > 0, let window else { return }
        window.makeFirstResponder(self)
        beginScrubbing(at: convert(event.locationInWindow, from: nil).x, precise: event.modifierFlags.contains(.shift))
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            continueScrubbing(at: convert(next.locationInWindow, from: nil).x)
            if next.type == .leftMouseUp { break }
        }
        endScrubbing()
    }
    override func accessibilityPerformIncrement() -> Bool { guard isEnabled else { return false }; step(seconds: 1); return true }
    override func accessibilityPerformDecrement() -> Bool { guard isEnabled else { return false }; step(seconds: -1); return true }

    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        hoverFraction = CGFloat(fraction(at: convert(event.locationInWindow, from: nil).x))
        onHover?(hoverFraction)
    }
    override func mouseExited(with event: NSEvent) {
        hoverFraction = nil
        onHover?(nil)
    }
}

final class VolumeSlider: NSSlider {
    override var isFlipped: Bool { false }
    override var doubleValue: Double {
        get { super.doubleValue }
        set { super.doubleValue = newValue; needsDisplay = true }
    }
    var barRect: NSRect { NSRect(x: bounds.midX - 1, y: 4, width: 2, height: max(1, bounds.height - 8)) }
    var knobCenter: NSPoint {
        NSPoint(x: bounds.midX, y: barRect.minY + barRect.height * CGFloat((doubleValue - minValue) / max(1, maxValue - minValue)))
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.55, alpha: 0.65).setFill()
        NSBezierPath(roundedRect: barRect, xRadius: 1, yRadius: 1).fill()
        FeatherAppearance.gray.withAlphaComponent(isEnabled ? 1 : 0.25).setFill()
        NSBezierPath(rect: NSRect(x: barRect.minX, y: barRect.minY, width: barRect.width, height: knobCenter.y - barRect.minY)).fill()
        NSBezierPath(ovalIn: NSRect(x: knobCenter.x - 3, y: knobCenter.y - 3, width: 6, height: 6)).fill()
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        window.makeFirstResponder(self)
        updateValue(with: event)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            updateValue(with: next)
            if next.type == .leftMouseUp { break }
        }
    }
    private func updateValue(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        doubleValue = minValue + min(1, max(0, Double((y - barRect.minY) / barRect.height))) * (maxValue - minValue)
        sendAction(action, to: target)
    }
    override func keyDown(with event: NSEvent) { super.keyDown(with: event); needsDisplay = true }
}
