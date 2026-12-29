import AppKit

// Use the receiver control owned by AVKit. AVPlayer.volume only controls local output.
// No system output device or global Mac volume is changed here.
final class RouteVolume {
    var onChange: ((Double) -> Void)?
    private var control: NSAccessibilityProtocol?
    private var slider: NSSlider?
    private var action: Selector?
    private var target: AnyObject?
    private var retainedContext: [AnyObject] = []
    private var publishing = false
    private var lastValue: Double?
    var available: Bool { control != nil }

    func capture(from windows: [NSWindow], excluding playerWindow: NSWindow?) {
        func controls(in element: NSAccessibilityProtocol, depth: Int = 0) -> [NSAccessibilityProtocol] {
            guard depth < 20 else { return [] }
            if element.accessibilityRole() == .slider, element.isAccessibilityEnabled(),
               let minimum = element.accessibilityMinValue() as? NSNumber,
               let maximum = element.accessibilityMaxValue() as? NSNumber, maximum.doubleValue > minimum.doubleValue {
                return [element]
            }
            return (element.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
                .flatMap { controls(in: $0, depth: depth + 1) }
        }
        let panels = windows.filter { $0 !== playerWindow && $0.isVisible }
        let candidates = panels.flatMap { controls(in: $0) }
        if candidates.isEmpty { return }
        guard candidates.count == 1, let native = candidates.first else { clear(); return }
        guard (control as AnyObject?) !== (native as AnyObject) else { synchronize(); return }
        clear()
        control = native
        retainedContext = panels
        if let native = native as? NSSlider {
            slider = native; action = native.action; target = native.target
            if let model = native.infoForBinding(.value)?[.observedObject] as AnyObject? { retainedContext.append(model) }
        }
        synchronize()
        PlaybackLog.record("airplay.volume.attached")
    }

    @discardableResult func set(_ fraction: Double) -> Bool {
        guard let control, let minimum = control.accessibilityMinValue() as? NSNumber,
              let maximum = control.accessibilityMaxValue() as? NSNumber else { return false }
        publishing = true
        defer { publishing = false }
        let value = minimum.doubleValue + min(1, max(0, fraction)) * (maximum.doubleValue - minimum.doubleValue)
        if let slider, let action, let target {
            slider.doubleValue = value
            _ = slider.sendAction(action, to: target)
        } else { control.setAccessibilityValue(NSNumber(value: value)) }
        lastValue = fraction
        PlaybackLog.record("airplay.volume.changed", "value=\(String(format: "%.2f", fraction))")
        return true
    }

    func synchronize() {
        guard !publishing, let control, let number = control.accessibilityValue() as? NSNumber,
              let minimum = control.accessibilityMinValue() as? NSNumber, let maximum = control.accessibilityMaxValue() as? NSNumber,
              maximum.doubleValue > minimum.doubleValue else { return }
        let fraction = min(1, max(0, (number.doubleValue - minimum.doubleValue) / (maximum.doubleValue - minimum.doubleValue)))
        if let lastValue, abs(lastValue - fraction) < 0.001 { return }
        lastValue = fraction
        onChange?(fraction)
    }

    func clear() {
        control = nil; slider = nil; action = nil; target = nil; retainedContext.removeAll(); lastValue = nil
    }
}
