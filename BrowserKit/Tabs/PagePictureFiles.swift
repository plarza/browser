import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Each open tab's last picture, on disk, so a tab shows its page at once
/// when it's gone to again, after a sleep or a relaunch too. In `Pictures`,
/// one JPEG a tab, named by the tab and locked with the device; it goes
/// when the tab does.
public nonisolated enum PagePictureFiles {
    private static let queue = DispatchSerialQueue(label: "Browser.Pictures", qos: .utility)
    private static var folder: URL { Store.url("Pictures") }
    private static func file(_ tab: UUID) -> URL { folder.appending(path: tab.uuidString + ".jpg") }

    /// Written behind everything else, at most `longest` pixels tall or wide.
    public static func keep(_ image: CGImage, of tab: UUID, longest: Int = 2048) {
        queue.async {
            let data = NSMutableData()
            guard let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.75, kCGImageDestinationImageMaxPixelSize: longest] as CFDictionary)
            guard CGImageDestinationFinalize(to) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? (data as Data).write(to: file(tab), options: Store.writing)
        }
    }

    /// Decoded, its longer side at most `longest` pixels: JPEG gives a small
    /// one for a fraction of the whole's work.
    public static func read(_ tab: UUID, longest: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file(tab) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longest, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// Only these tabs are open: every other picture goes.
    static func only(_ tabs: Set<UUID>) {
        queue.async {
            let names = Set(tabs.map { $0.uuidString + ".jpg" })
            for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !names.contains(old.lastPathComponent) {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }
}
