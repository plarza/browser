import BrowserKit
import UIKit

/// A page as a picture, top aligned and cut to whatever shape it is given:
/// in a card, beside the page during a swipe, under it going back, and
/// standing in for the page while it shrinks into its card.
final class Picture: UIView {
    enum Content {
        /// The page's last picture.
        case image(UIImage)
        /// An exact copy of the page as it shows on screen now.
        case copy(UIView)
        /// A tab whose page was never drawn here (another version's, or one
        /// just opened): what's known of it, set as its cover.
        case site(icon: UIImage?, title: String, host: String)
        /// A page nothing is known of.
        case plain
    }

    private let image = UIImageView()
    private let icon = UIImageView()
    private let title = UILabel()
    private let host = UILabel()
    /// The colour of the site's icon, faint, behind its cover.
    private var ground: UIColor? {
        didSet { backgroundColor = ground.map { ground in UIColor.cover(over: ground) } ?? .systemBackground }
    }
    private var copy: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        clipsToBounds = true
        isUserInteractionEnabled = false
        icon.contentMode = .scaleAspectFit
        icon.layer.cornerCurve = .continuous
        icon.clipsToBounds = true
        host.textColor = .secondaryLabel
        host.lineBreakMode = .byTruncatingMiddle
        title.textColor = .label
        title.numberOfLines = 4
        for view in [image, icon, title, host] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ content: Content) {
        if copy?.superview === self { copy?.removeFromSuperview() }
        copy = nil
        image.image = nil
        icon.isHidden = true
        title.isHidden = true
        host.isHidden = true
        ground = nil
        switch content {
        case .image(let picture):
            image.image = picture
        case .copy(let view):
            copy = view
            view.layer.anchorPoint = .zero
            view.transform = .identity
            view.frame.origin = .zero
            addSubview(view)
        case .site(let image, let name, let site):
            icon.image = image
            icon.isHidden = image == nil
            title.text = name
            title.isHidden = false
            host.text = site
            host.isHidden = name == site
            ground = image?.average
        case .plain:
            break
        }
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// Everything is sized from the width, so the same picture looks the
    /// same whether it is a card or a whole screen scaled down to one.
    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        if let size = image.image?.size, size.width > 0 {
            image.frame = CGRect(x: 0, y: 0, width: width, height: width * size.height / size.width)
        }
        if let copy, copy.bounds.width > 0 {
            let scale = width / copy.bounds.width
            copy.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        guard !title.isHidden else { return }
        // Set as a page begins: the icon, the title large under it, the site.
        let margin = width * 0.1, side = icon.isHidden ? 0 : width * 0.17
        icon.frame = CGRect(x: margin, y: width * 0.27, width: side, height: side)
        icon.layer.cornerRadius = side * 0.22
        title.font = .systemFont(ofSize: width * 0.088, weight: .bold)
        let room = title.sizeThatFits(CGSize(width: width - margin * 2, height: .greatestFiniteMagnitude))
        title.frame = CGRect(x: margin, y: width * 0.27 + side + (side > 0 ? width * 0.06 : 0), width: width - margin * 2, height: room.height)
        host.font = .systemFont(ofSize: width * 0.055, weight: .medium)
        host.frame = CGRect(x: margin, y: title.frame.maxY + width * 0.03, width: width - margin * 2, height: width * 0.08)
    }
}

private extension UIColor {
    /// Drawn on any thread, so not the main actor's.
    nonisolated static func cover(over colour: UIColor) -> UIColor {
        UIColor { @Sendable traits in
            let dark = traits.userInterfaceStyle == .dark
            let base = UIColor(white: dark ? 0.11 : 1, alpha: 1) // aza: a site's cover takes its icon's colour
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0), (x, y, z, w): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            colour.getRed(&r, green: &g, blue: &b, alpha: &a)
            base.getRed(&x, green: &y, blue: &z, alpha: &w)
            let much: CGFloat = dark ? 0.24 : 0.12
            return UIColor(red: x + (r - x) * much, green: y + (g - y) * much, blue: z + (b - z) * much, alpha: 1) // aza: a site's cover takes its icon's colour
        }
    }
}

private extension UIImage {
    /// The colour it comes to, seen from far away.
    var average: UIColor? {
        guard let cgImage, let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let pixel = context.data?.bindMemory(to: UInt8.self, capacity: 4), pixel[3] > 0 else { return nil }
        let part = { (n: Int) in min(1, CGFloat(pixel[n]) / CGFloat(pixel[3])) }
        return UIColor(red: part(0), green: part(1), blue: part(2), alpha: 1) // aza: a site's cover takes its icon's colour
    }
}

extension Picture.Content {
    /// What stands for `tab` when it isn't the live page: its picture, or
    /// for a tab never shown since launch, its icon and host.
    static func of(_ tab: Tab, in pictures: Pictures) -> Picture.Content {
        if let image = pictures.picture(of: tab) { return .image(image) }
        guard let name = tab.site else { return .plain }
        return .site(icon: tab.icon, title: tab.cardTitle, host: name)
    }
}
