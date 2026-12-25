#if os(macOS)
import AppKit
#endif
import CoreGraphics
import Foundation
import WebKit

extension PageView {
    /// The tab's last picture over its page until that draws. On the iPhone
    /// the shell does this, with pictures it has in memory.
    func holdPicture(of tab: UUID) {
        #if os(macOS)
        // As large as it's shown: read and decoded in some ten milliseconds,
        // so it's in the frame that shows the tab.
        guard let picture = PagePictureFiles.read(tab, longest: 2048) else { return }
        let view = NSImageView()
        view.image = NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height))
        view.imageScaling = .scaleAxesIndependently
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        hold(view)
        #endif
    }
}

extension WKWebView {
    /// A web view with nothing in it yet is a white sheet, in dark as well: until its first page is there, what's behind shows.
    func showsGround(_ on: Bool) {
        #if os(macOS)
        setValue(on, forKey: "drawsBackground")
        #else
        isOpaque = on
        if !on { backgroundColor = .clear }
        #endif
    }
}
