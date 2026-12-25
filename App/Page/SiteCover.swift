import AzaUI
import AppKit
import BrowserKit

/// What stands for a page there's no picture of, as one from before Browser was last opened: its site's icon and name, in
/// the middle, until the page itself draws.
final class SiteCover: NSStackView {
    convenience init(_ url: URL) {
        self.init()
        orientation = .vertical
        spacing = 12
        if let icon = Favicons.shared.icon(for: url) {
            let view = NSImageView(image: icon)
            view.imageScaling = .scaleProportionallyUpOrDown
            view.wantsLayer = true
            view.layer?.cornerRadius = Corner.medium
            view.layer?.cornerCurve = .continuous
            view.layer?.masksToBounds = true
            view.widthAnchor.constraint(equalToConstant: 64).isActive = true
            view.heightAnchor.constraint(equalToConstant: 64).isActive = true
            addArrangedSubview(view)
        }
        let name = NSTextField(labelWithString: InternalPage(url)?.title ?? History.bare(url.host() ?? url.absoluteString))
        name.font = .systemFont(ofSize: 15, weight: .medium)
        name.textColor = .secondaryLabelColor
        addArrangedSubview(name)
    }
}

extension NSView {
    /// `view` in the middle of this one.
    func center(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: centerXAnchor), view.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
}
