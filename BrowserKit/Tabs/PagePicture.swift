import ImageIO
import UniformTypeIdentifiers
import WebKit

/// A page as it looked, for a tab that let go of it: one pixel a point and
/// JPEG, so some 100 KB, kept in memory only.
enum PagePicture {
    /// Nil if the page doesn't answer within two seconds, or on the iPhone,
    /// whose shell keeps pictures of its own.
    static func take(of page: WKWebView) async -> Data? {
        #if os(iOS)
        return nil
        #else
        guard page.bounds.width > 0 else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: page.bounds.width / (page.window?.backingScaleFactor ?? 2))
        configuration.afterScreenUpdates = false
        let image: CGImage? = await withCheckedContinuation { continuation in
            var asked: CheckedContinuation<CGImage?, Never>? = continuation
            let answer = { (image: CGImage?) in
                asked?.resume(returning: image)
                asked = nil
            }
            page.takeSnapshot(with: configuration) { image, _ in answer(image?.cgImage(forProposedRect: nil, context: nil, hints: nil)) }
            Task {
                try? await Task.sleep(for: .seconds(2))
                answer(nil)
            }
        }
        guard let image else { return nil }
        return await Task.detached(priority: .utility) { jpeg(image) }.value
        #endif
    }

    private nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(to) ? data as Data : nil
    }
}

extension PageView {
    /// `picture` over the page until it draws.
    func hold(picture: Data) {
        #if os(macOS)
        guard let image = NSImage(data: picture) else { return }
        let view = NSImageView()
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        hold(view)
        #endif
    }
}
