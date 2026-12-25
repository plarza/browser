import UIKit
import WebKit

/// Behind the grid and the cards: Arc's and Safari's soft lavender.
final class Backdrop: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let gradient = layer as! CAGradientLayer
        gradient.startPoint = .zero
        gradient.endPoint = CGPoint(x: 1, y: 1)
        colour()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (backdrop: Backdrop, _) in backdrop.colour() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func colour() {
        let hexes: [UInt32] = traitCollection.userInterfaceStyle == .dark ? [0x1F1F2B, 0x141419] : [0xE8E6F7, 0xDBDBF0, 0xEBE3ED]
        (layer as! CAGradientLayer).colors = hexes.map { hex in
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1).cgColor // aza: the grid's own backdrop
        }
    }
}

/// The lavender again, over the top of the grid and fading out downwards,
/// so cards scrolling up fade out under the clock.
final class BackdropFade: UIView {
    private let backdrop = Backdrop()
    private let fade = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        addSubview(backdrop)
        fade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        layer.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Covers the top of `bounds` down to just under the clock. The
    /// lavender keeps the frame it has behind the grid, so the two line up.
    func layout(in bounds: CGRect, top: CGFloat) {
        frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + 12)
        backdrop.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = self.bounds
        // Going over the last 28 points.
        fade.locations = [0, NSNumber(value: (top - 16) / (top + 12)), 1]
        CATransaction.commit()
    }
}

/// A frost behind the clock that fades into the page, so text scrolling up
/// never runs into the clock.
final class Frost: UIVisualEffectView {
    /// The frost's shape. It is also how the frost comes and goes: a blur
    /// can't be faded by its own alpha, but its mask can.
    private let shape = FadingMask()

    init() {
        super.init(effect: UIBlurEffect(style: .systemMaterial))
        isUserInteractionEnabled = false
        mask = shape
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// What a move stops when a finger takes over from its spring.
    var moved: UIView { shape }

    /// 0 gone, 1 there: it goes as the grid comes.
    var strength: CGFloat = 1 {
        didSet { shape.alpha = isWanted ? strength : 0 }
    }

    /// A web page is showing. Browser's own pages and the new tab page
    /// have nothing to keep clear of the clock, so there it fades away.
    var isWanted = true {
        didSet {
            guard isWanted != oldValue else { return }
            UIView.animate(springDuration: Move.duration, bounce: Move.bounce) { self.shape.alpha = self.isWanted ? self.strength : 0 } // aza: Springs.move, on UIKit's layers
        }
    }

    func layout(width: CGFloat, top: CGFloat) {
        frame = CGRect(x: 0, y: 0, width: width, height: top + 16)
        shape.frame = bounds
    }

    private final class FadingMask: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }

        override init(frame: CGRect) {
            super.init(frame: frame)
            let gradient = layer as! CAGradientLayer
            gradient.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
            gradient.locations = [0, 0.7, 1]
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
    }
}

/// Under the bar, over the page: the page's own ground, coming in just above
/// the bar, so no words read through the glass or between its buttons. At
/// the page's end, where what's last comes to rest clear of the bar, it
/// keeps to the bar's own height and lies over nothing.
final class PageFloor: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    private var watching: [NSKeyValueObservation] = []
    private weak var webView: WKWebView?
    /// How far the ground takes to come in.
    static let fade: CGFloat = 24

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (floor: PageFloor, _) in floor.colour() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Shrunk to the site's name, the bar leaves more of the page to see.
    var isLow = false {
        didSet { if isLow != oldValue { UIView.animate(springDuration: Move.duration, bounce: Move.bounce) { self.place() } } } // aza: Springs.move, on UIKit's layers
    }

    /// The page is scrolled to its end.
    var isAtEnd = false {
        didSet { if isAtEnd != oldValue { UIView.animate(springDuration: Move.duration, bounce: Move.bounce) { self.place() } } } // aza: Springs.move, on UIKit's layers
    }

    /// The page it lies over; nil for none.
    func watch(_ page: WKWebView?) {
        isHidden = page == nil
        guard page !== webView else { return }
        webView = page
        watching = [
            page?.observe(\.underPageBackgroundColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.colour() } },
            page?.scrollView.observe(\.contentOffset, options: .initial) { [weak self] _, _ in MainActor.assumeIsolated { self?.scrolled() } },
        ].compactMap(\.self)
        colour()
    }

    private func scrolled() {
        guard let scroll = webView?.scrollView else { return }
        isAtEnd = scroll.contentOffset.y + scroll.bounds.height - scroll.contentInset.bottom >= scroll.contentSize.height - PageFloor.fade
    }

    private func colour() {
        let ground = (webView?.underPageBackgroundColor ?? .systemBackground).resolvedColor(with: traitCollection)
        (layer as! CAGradientLayer).colors = [0, 1, 1].map { ground.withAlphaComponent($0).cgColor }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place()
        CATransaction.commit()
    }

    private func place() {
        guard bounds.height > 0 else { return }
        // `fade` of it stands above the bar's own height.
        let solid = PageFloor.fade + (isLow ? Look.barHeight - 40 : 2), top = isAtEnd ? max(PageFloor.fade, solid - 4) : solid - PageFloor.fade
        (layer as! CAGradientLayer).locations = [top, solid, bounds.height].map { NSNumber(value: $0 / bounds.height) }
    }
}
