import AppKit
import AzaUI
import SwiftUI

/// A number carried by a spring, a step for every frame the screen shows. It can be turned round at any moment, from where
/// it is and at the speed it has, or be handed the fingers' speed; nothing waits for it to end.
final class Move: NSObject {
    private(set) var value: CGFloat
    private(set) var target: CGFloat
    private let place: (CGFloat) -> Void
    private var velocity: CGFloat = 0
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var done: (() -> Void)?
    private static let spring = Motion.move.spring

    init(at value: CGFloat = 0, place: @escaping (CGFloat) -> Void) {
        self.value = value
        target = value
        self.place = place
    }

    var isMoving: Bool { link != nil || timer != nil }

    /// Put there now.
    func set(_ value: CGFloat) {
        stop()
        self.value = value
        target = value
        place(value)
    }

    /// Carried to `target`, at `velocity` a second or the speed it already has.
    func carry(to target: CGFloat, velocity: CGFloat? = nil, in view: NSView, then done: (() -> Void)? = nil) {
        self.target = target
        self.done = done
        if let velocity { self.velocity = velocity }
        if Motion.reduced || view.window == nil { return finish() }
        guard link == nil, timer == nil else { return }
        last = CACurrentMediaTime()
        // The screen's, not the view's: that one stops while the window is covered.
        link = (view.window?.screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
        isTicking = false
        // A screen that's asleep has no frames, and nothing may be left halfway: then it goes by the clock.
        let started = last
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.064) { [weak self] in
            guard let self, link != nil || timer != nil, last == started, !isTicking else { return }
            timer = Timer(timeInterval: 1 / 64, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step(to: CACurrentMediaTime()) } }
            timer.map { RunLoop.main.add($0, forMode: .common) }
        }
    }

    private var timer: Timer?
    private var isTicking = false

    @objc private func tick(_ link: CADisplayLink) {
        isTicking = true
        timer?.invalidate()
        timer = nil
        step(to: link.targetTimestamp)
    }

    private func step(to now: CFTimeInterval) {
        let passed = min(max(now - last, 0), 1 / 15)
        last = now
        Move.spring.update(value: &value, velocity: &velocity, target: target, deltaTime: passed)
        if abs(value - target) < 0.25, abs(velocity) < 8 { finish() } else { place(value) }
    }

    private func finish() {
        let done = done
        set(target)
        done?()
    }

    private func stop() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
        velocity = 0
        done = nil
    }
}
