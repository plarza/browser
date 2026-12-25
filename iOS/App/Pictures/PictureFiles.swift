import BrowserKit
import UIKit

/// Each open tab's last picture, on disk, so its card shows the page after a
/// restart too. In `Pictures`, one file a tab, named by the tab and locked
/// with the phone; it goes when the tab does.
nonisolated enum PictureFiles {
    private static let queue = DispatchSerialQueue(label: "Browser.Pictures", qos: .utility)
    private static var folder: URL { Store.url("Pictures") }
    private static func file(_ tab: UUID) -> URL { folder.appending(path: tab.uuidString + ".jpg") }

    static func keep(_ image: UIImage, of tab: UUID) {
        queue.async {
            guard let data = image.jpegData(compressionQuality: 0.7) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file(tab), options: Store.writing)
        }
    }

    /// Ready to draw, at most as large as a card needs on the sharpest screen.
    static func read(_ tab: UUID) async -> UIImage? {
        await withCheckedContinuation { done in
            queue.async {
                let image = UIImage(contentsOfFile: file(tab).path)
                done.resume(returning: image.flatMap { $0.preparingThumbnail(of: $0.size.fitting(1200)) ?? $0 })
            }
        }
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
