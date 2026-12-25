import AzaUI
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

    /// The picture as large as the screen, decoded once and shared by every new tab page: ready before the first asks.
    private static var decoded: (key: String, image: UIImage)?
    private static var key: String? { Preferences.shared.newTabImageInUse.map { $0.path + String(Preferences.shared.newTabImageVersion) } }

    /// At launch, once the first page is up, and whenever another picture is chosen.
    static func prepare() {
        guard Preferences.shared.settings.newTabPage == .image, let file = Preferences.shared.newTabImageInUse, let key, decoded?.key != key else { return }
        Task.detached(priority: .utility) {
            guard let image = UIImage(contentsOfFile: file.path), let ready = await image.byPreparingThumbnail(ofSize: image.size.fitting(2622)) else { return }
            await MainActor.run {
                decoded = (key, ready)
                for page in shown.allObjects { page.show() }
            }
        }
    }

    private func show() {
        let settings = Preferences.shared.settings
        // Read so a newly chosen picture under the same setting shows too.
        _ = Preferences.shared.newTabImageVersion
        let showing = window != nil && !isHidden
        switch settings.newTabPage {
        case .image:
            backgroundColor = UIColor(Color.ground)
            guard showing else { picture.image = nil; return }
            picture.image = NewTabPageView.decoded?.image
            NewTabPageView.prepare()
        case .color:
            picture.image = nil
            backgroundColor = UIColor(Color(hex: settings.newTabColor)) // aza: the colour he chose
        case .blank:
            picture.image = nil
            backgroundColor = UIColor(Color.ground)
        }
        if !showing { picture.image = nil }
    }

    private static var shown = NSHashTable<NewTabPageView>.weakObjects()
}
