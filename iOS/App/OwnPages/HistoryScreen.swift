import AzaList
import AzaUI
import BrowserKit
import SwiftUI

/// about://history: everywhere he has been, from today to the first day, in one list. Every word is searched for across
/// addresses and titles. Entries go one at a time, or all at once.
struct HistoryScreen: View {
    let open: (URL) -> Void
    @Bindable private var model = HistoryModel.shared
    @State private var clearing = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    var body: some View {
        ListView(model.list, look: HistoryLook(scheme, size, contrast), layout: HistoryLook.layout)
            .style(chrome)
            .headers(\.isHeader)
            .images(.icons)
            .onOpen { row in if let url = row.url.flatMap(URL.init(string:)) { open(url) } }
            .swipe { row, side in
                guard side == .trailing, case .page = row else { return [] }
                return [AzaList.SwipeAction("Delete", icon: UIImage(systemName: "trash")?.cgImage, fill: UIColor.systemRed.resolvedColor(with: traits).cgColor, ink: UIColor.white.cgColor, removes: true) { model.remove(row) }]
            }
            .menu { row, _ in menu(row) }
            .overlay {
                if model.isEmpty {
                    if model.query.isEmpty {
                        ContentUnavailableView("No history", systemImage: "clock")
                    } else {
                        ContentUnavailableView.search(text: model.query)
                    }
                }
            }
            // At the top: along the bottom, the bar would cover it.
            .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search history")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .toolbar {
                Button("Clear") { clearing = true }.disabled(model.isEmpty && model.query.isEmpty)
            }
            .asks($clearing, Setting.Question("Clear all history?", "Every page goes, here and on your other devices.", yes: "Clear history")) { History.shared.clear() }
            .onAppear { model.follow() }
            .onDisappear { model.unfollow() }
    }

    private var traits: UITraitCollection { HistoryLook.traits(scheme, size, contrast) }

    private var chrome: ListChrome {
        var chrome = ListChrome()
        let ground = UIColor.systemBackground.resolvedColor(with: traits).cgColor
        chrome.ground = ground
        chrome.header = ground
        chrome.press = UIColor.secondarySystemFill.resolvedColor(with: traits).cgColor
        chrome.separator = UIColor.separator.resolvedColor(with: traits).cgColor
        chrome.separatorInset = 48
        chrome.swipe = HistoryLook(scheme, size, contrast).button
        return chrome
    }

    private func menu(_ row: HistoryRow) -> [ListMenuItem] {
        guard let address = row.url, let url = URL(string: address) else { return [] }
        var items = [ListMenuItem("Open", symbol: "arrow.up.right") { open(url) }, ListMenuItem("Copy Link", symbol: "link") { UIPasteboard.general.url = url }]
        if case .page = row { items.append(ListMenuItem("Delete", symbol: "trash", destructive: true, divided: true) { model.remove(row) }) }
        return items
    }
}

@MainActor extension HistoryLook {
    static func traits(_ scheme: ColorScheme, _ size: DynamicTypeSize, _ contrast: ColorSchemeContrast) -> UITraitCollection {
        UITraitCollection { traits in
            traits.userInterfaceStyle = scheme == .dark ? .dark : .light
            traits.preferredContentSizeCategory = UIContentSizeCategory(size)
            traits.accessibilityContrast = contrast == .increased ? .high : .normal
        }
    }

    init(_ scheme: ColorScheme, _ size: DynamicTypeSize, _ contrast: ColorSchemeContrast) {
        let traits = HistoryLook.traits(scheme, size, contrast), ink = UIColor.label.resolvedColor(with: traits).cgColor
        func style(_ role: UIFont.TextStyle, bold: Bool = false, alpha: CGFloat = 1) -> AzaList.TextStyle {
            var font = UIFont.preferredFont(forTextStyle: role, compatibleWith: traits) // aza: AzaList's rows are drawn off the main thread, where AzaUI's type can't be asked for yet
            if bold { font = .systemFont(ofSize: font.pointSize, weight: .semibold) }
            let ink = ink.copy(alpha: alpha) ?? ink
            return AzaList.TextStyle(font: font, ink: ink, link: ink, mention: ink, quote: ink, codeFill: ink, highlight: ink)
        }
        self.init(title: style(.body), detail: style(.footnote, alpha: 0.65), header: style(.footnote, bold: true, alpha: 0.65), button: style(.footnote, bold: true),
                  icon: 20, margin: 16, gap: 12, padding: 10,
                  empty: ink.copy(alpha: 0.08)!, fill: ink.copy(alpha: 0.08)!)
    }
}
