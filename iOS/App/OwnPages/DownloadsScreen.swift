import AzaUI
import BrowserKit
import QuickLook
import SwiftUI

/// about://downloads: every download until it is cleared. The files are
/// in `Downloads`, in Browser's folder in the Files app.
struct DownloadsScreen: View {
    @State private var clearing = false
    @State private var cancelling: Downloads.Item?
    @State private var previewed: URL?

    var body: some View {
        let downloads = Downloads.shared
        ScrollView {
            if !downloads.items.isEmpty {
                AzaUI.Card {
                    ForEach(downloads.items) { item in
                        DownloadRow(item: item) {
                            if item.state == .finished { previewed = item.file }
                        }
                        .swipes(left: item.state == .active
                            ? AzaUI.SwipeAction("Cancel", "xmark") { cancelling = item }
                            : AzaUI.SwipeAction("Remove", "trash", red: true) { downloads.remove(item) })
                    }
                }
                .padding(.horizontal, Measure.edge).padding(.vertical, Space.x8)
            }
        }
        .overlay {
            if downloads.items.isEmpty { Says("arrow.down.circle", "No downloads", "What you save from a page is kept here.") {} }
        }
        .toolbar {
            Button("Clear") { clearing = true }.disabled(downloads.items.isEmpty)
        }
        .asks($clearing, Setting.Question("Clear downloads?", "The files stay in the Files app.", yes: "Clear")) { downloads.clear() }
        .asks(Binding { cancelling != nil } set: { if !$0 { cancelling = nil } }, Setting.Question("Cancel this download?", cancelling?.name, yes: "Cancel download")) {
            if let item = cancelling { downloads.cancel(item) }
        }
        .quickLookPreview($previewed)
    }
}

/// A download: its name, the site it came from, and how it is doing.
private struct DownloadRow: View {
    let item: Downloads.Item
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(spacing: 0) {
                Row(item.name, detail: status)
                if item.state == .active { AzaUI.Bar(item.fraction ?? 0).padding(.horizontal, Measure.inset).padding(.bottom, Space.x8) }
            }
        }
        .buttonStyle(PressStyle())
    }

    private var status: String {
        let size = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        let progress = switch item.state {
        case .active: item.expected > 0 ? "\(size(item.received)) of \(size(item.expected))" : size(item.received)
        case .finished: size(item.received)
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
        return item.site.isEmpty ? progress : "\(item.site) · \(progress)"
    }
}
