import BrowserKit
import SwiftUI
import UIKit

/// What a tab with nowhere to go shows: the picture, colour or blank
/// chosen in Settings.
final class NewTabPageView: UIView {
    private let picture = UIImageView()
    private var following: Observer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        picture.contentMode = .scaleAspectFill
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        picture.frame = bounds
        addSubview(picture)
        NewTabPageView.shown.add(self)
        following = Observer { [weak self] in self?.show() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { show() } }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        show()
    }

    /// The picture, decoded once and shared by every new tab page showing;
    /// let go when none is, so it isn't held behind every page.
    private static var decoded: (key: String, image: UIImage)?

    private func show() {
        let settings = Preferences.shared.settings
        // Read so a newly chosen picture under the same setting shows too.
        let version = Preferences.shared.newTabImageVersion
        let showing = window != nil && !isHidden
        switch settings.newTabPage {
        case .image:
            backgroundColor = .systemBackground
            guard showing, let file = Preferences.shared.newTabImageInUse else { picture.image = nil; return }
            let key = "\(file.path)#\(version)"
            if let decoded = NewTabPageView.decoded, decoded.key == key {
                picture.image = decoded.image
            } else if let image = UIImage(contentsOfFile: file.path)?.preparingForDisplay() {
                NewTabPageView.decoded = (key, image)
                picture.image = image
            }
        case .color:
            picture.image = nil
            backgroundColor = UIColor(Color(hex: settings.newTabColor))
        case .blank:
            picture.image = nil
            backgroundColor = .systemBackground
        }
        // Nothing shows it any more: the shared copy goes too.
        if !showing { picture.image = nil }
        NewTabPageView.release()
    }

    private static var shown = NSHashTable<NewTabPageView>.weakObjects()

    private static func release() {
        guard let decoded else { return }
        if !shown.allObjects.contains(where: { $0.picture.image === decoded.image }) { self.decoded = nil }
    }
}
