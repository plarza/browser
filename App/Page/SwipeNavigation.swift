import AzaUI
import AppKit
import BrowserKit

/// Two-finger swipes left and right go back and forward, as in Safari.
/// Browser keeps its own back and forward lists (a wipe swaps the web view
/// out), so the swipe is followed here, from the scroll gesture's phases:
/// going back, the page follows the fingers off to the right, a picture
/// of the page before coming out from under it; going forward, the page
/// after slides in over it. Letting go far enough, or with a flick,
/// finishes, and the picture stays until the next page draws.
final class SwipeNavigation {
    let pictures: PagePictures
    private let browser: Browser
    private let pageArea: PageArea
    private var monitor: EventMonitor?

    /// The swipe under way: the tab it started in, which way, how far the
    /// fingers have gone and their last step, and the other page's picture.
    private struct Swipe {
        let tab: Tab
        let back: Bool
        var distance: CGFloat
        /// Points a second, over the last few steps.
        var speed: CGFloat
        var time: CFTimeInterval
        /// The fingers have it.
        var held = true
        /// Let go, and on its way to the next page.
        var goes = false
        let picture: NSImageView
    }

    private var swipe: Swipe?
    private lazy var move = Move { [weak self] in self?.place($0) }

    init(browser: Browser, pageArea: PageArea) {
        self.browser = browser
        self.pageArea = pageArea
        pictures = PagePictures(browser: browser)
        monitor = EventMonitor(.scrollWheel) { [weak self] event in
            self?.scrolled(event)
            return false
        }
    }

    private func scrolled(_ event: NSEvent) {
        guard event.window === pageArea.window else { return }
        let onPage = pageArea.contains(event)
        // A swipe under way follows the fingers off the page too, so
        // it always ends; only a new one has to start on the page.
        guard onPage || swipe != nil else { return }
        // The page came to rest: its picture, for swiping back to it.
        if onPage, event.phase == .ended || event.momentumPhase == .ended { pictures.captureSoon() }
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled else { return }
        follow(event.phase, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
    }

    /// One step of the scroll gesture.
    func follow(_ phase: NSEvent.Phase, dx: CGFloat, dy: CGFloat) {
        guard let tab = browser.selected else { return }
        let stage = pageArea.stage
        switch phase {
        case .began:
            guard abs(dx) > abs(dy) * 2 else { return }
            // Fingers down again on one still on its way: it's caught where it is, or, all but there, done with.
            if let going = swipe {
                if !going.goes || move.value < pageArea.bounds.width * 0.75 {
                    swipe?.goes = false
                    swipe?.held = true
                    swipe?.speed = 0
                    swipe?.time = CACurrentMediaTime()
                    let at = move.value
                    swipe?.distance = at
                    return move.set(at)
                }
                settle(going.picture)
            }
            // Fingers moving right (a positive delta) mean back.
            let back = dx > 0
            guard swipe == nil, back ? tab.canGoBack : tab.canGoForward, tab.page == nil, !stage.isHidden,
                  stage.page === tab.view else { return }
            pictures.capture(tab)
            let picture = NSImageView(frame: pageArea.bounds)
            picture.imageScaling = .scaleAxesIndependently
            let place = tab.backForward.index + (back ? -1 : 1)
            picture.image = pictures.picture(of: tab, at: place)
            if picture.image == nil, tab.backForward.entries.indices.contains(place) { picture.center(SiteCover(tab.backForward.entries[place])) }
            picture.wantsLayer = true
            picture.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            stage.add(picture, below: back)
            let top = back ? tab.view : picture
            top.wantsLayer = true
            top.layer?.shadowColor = NSColor.black.cgColor
            top.layer?.shadowOpacity = 0.2
            top.layer?.shadowRadius = 12
            top.layer?.shadowPath = CGPath(rect: pageArea.bounds, transform: nil)
            swipe = Swipe(tab: tab, back: back, distance: abs(dx), speed: 0, time: CACurrentMediaTime(), picture: picture)
            move.set(abs(dx))
        case .changed:
            guard let current = swipe, current.held else { return }
            let step = current.back ? dx : -dx
            let now = CACurrentMediaTime(), distance = min(pageArea.bounds.width, max(0, current.distance + step))
            swipe?.distance = distance
            swipe?.speed = current.speed / 2 + step / max(now - current.time, 1 / 240) / 2
            swipe?.time = now
            move.set(distance)
        case .ended, .cancelled:
            guard let current = swipe, current.held else { return }
            guard current.tab === tab else { return cancel() }
            let width = pageArea.bounds.width
            // Held still before letting go, the fingers have no speed.
            let speed = CACurrentMediaTime() - current.time > 0.064 ? 0 : current.speed
            // Where the fingers were taking it, a moment on.
            let goes = phase == .ended && current.distance + speed / 4 > width / 2
            swipe?.goes = goes
            swipe?.held = false
            move.carry(to: goes ? width : 0, velocity: speed, in: pageArea) { [weak self] in self?.settle(current.picture) }
        default:
            break
        }
    }

    /// The page the fingers move, and under it, a third as far, the other.
    private func place(_ x: CGFloat) {
        guard let swipe, swipe.tab === browser.selected else { return }
        let width = pageArea.bounds.width
        let (moving, under) = swipe.back ? (x, -(width - x) / 3) : (-x / 3, width - x)
        CATransaction.run {
            swipe.tab.view.setFrameOrigin(NSPoint(x: moving, y: 0))
            swipe.picture.setFrameOrigin(NSPoint(x: under, y: 0))
        }
    }

    /// The swipe of `picture` settled: it goes back or forward if it was let go
    /// that way and is still the swipe under way, in the tab still showing.
    private func settle(_ picture: NSImageView) {
        guard let swipe, swipe.picture === picture else { return }
        cancel()
        guard swipe.goes, swipe.tab === browser.selected else { return }
        // The picture stays over the page until the next one draws.
        swipe.tab.view.hold(picture)
        if swipe.back { swipe.tab.goBack() } else { swipe.tab.goForward() }
    }

    /// The swipe stops where it is: its page back in place, its picture
    /// gone. Any other tab showing, a new swipe, or the swipe settling ends it.
    private func cancel() {
        guard let swipe else { return }
        self.swipe = nil
        move.set(0)
        swipe.tab.view.frame = pageArea.stage.bounds
        swipe.tab.view.layer?.shadowOpacity = 0
        swipe.picture.layer?.shadowOpacity = 0
        swipe.picture.removeFromSuperview()
    }

    /// A swipe belongs to the tab it started in: `tab` showing ends any other's.
    func end(unlessIn tab: Tab?) {
        if swipe?.tab !== tab { cancel() }
    }
}
