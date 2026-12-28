import AppKit

final class ControlsVisibility {
    private let views: [NSView]
    private var reveal: Timer?
    private var idle: Timer?
    private var transition = 0
    private var suspended = false
    private var held = false
    private var hovered = false
    private var active = false
    private(set) var visible = true
    var onHide: (() -> Void)?

    init(views: [NSView]) { self.views = views }
    deinit { reveal?.invalidate(); idle?.invalidate() }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if value { activity() }
        else { cancelTimers(); if !suspended { fade(to: true) } }
    }

    func activity() {
        guard !suspended else { return }
        if !visible && reveal == nil {
            reveal = schedule(after: 0.1) { [weak self] in
                guard let self else { return }
                reveal = nil
                fade(to: true)
            }
        }
        armIdle()
    }

    func hold(_ value: Bool) {
        held = value
        if value { idle?.invalidate(); idle = nil }
        else { activity() }
    }

    func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        if value { idle?.invalidate(); idle = nil }
        else { armIdle() }
    }

    func suspend() {
        suspended = true
        held = false
        hovered = false
        cancelTimers()
        fade(to: false)
    }

    func resume() {
        suspended = false
        fade(to: true)
        armIdle()
    }

    private func armIdle() {
        idle?.invalidate()
        guard active && !held && !hovered && !suspended else { return }
        idle = schedule(after: 1) { [weak self] in
            if NSEvent.pressedMouseButtons & 1 != 0 { self?.armIdle(); return }
            self?.reveal?.invalidate()
            self?.reveal = nil
            self?.fade(to: false)
        }
    }

    private func cancelTimers() {
        reveal?.invalidate(); reveal = nil
        idle?.invalidate(); idle = nil
    }

    private func schedule(after delay: TimeInterval, action: @escaping () -> Void) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in action() }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func fade(to show: Bool) {
        guard visible != show else { return }
        visible = show
        transition += 1
        let request = transition
        if show { views.forEach { $0.isHidden = false } }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = show ? 0.45 : 0.55
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            views.forEach { $0.animator().alphaValue = show ? 1 : 0 }
        } completionHandler: { [weak self] in
            guard let self, transition == request, !show else { return }
            views.forEach { $0.isHidden = true }
            onHide?()
        }
    }
}
