import AppKit
import BrowserKit

/// A two-point line across the top of the page while it loads.
final class ProgressLine: NSView {
    private let bar = CALayer()
    private var value = 1.0
    private var tab: UUID?
    private var following: Observer?

    init(browser: Browser) {
        super.init(frame: .zero)
        wantsLayer = true
        bar.backgroundColor = NSColor.controlAccentColor.cgColor
        layer?.addSublayer(bar)
        alphaValue = 0
        following = Observer { [weak self] in
            guard let self, let tab = browser.selected else { return }
            let value = tab.isLoading ? tab.progress : 1
            // Another tab's: how far it is, at once, not on its way from the last one's.
            if tab.id != self.tab {
                self.tab = tab.id
                self.value = value
                alphaValue = value >= 1 ? 0 : 1
                CATransaction.run { self.place() }
            } else {
                set(value)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func set(_ value: Double) {
        let done = value >= 1
        if !done && self.value >= 1 {
            // A new load: start from nothing, without animating back.
            CATransaction.run { bar.frame.size.width = 0 }
        }
        self.value = value
        NSAnimationContext.runAnimationGroup { context in
            context.duration = done ? 0.35 : 0.2
            animator().alphaValue = done ? 0 : 1
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setAnimationTimingFunction(LayerMotion.ease)
        place()
        CATransaction.commit()
    }

    private func place() {
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width * max(0.06, value), height: bounds.height)
    }
}
