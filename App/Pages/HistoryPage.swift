import AzaList
import BrowserKit
import SwiftUI

/// about://history: every page, from today to the first day, in one list, under the days. Every word is searched for
/// across addresses and titles; entries are removed one at a time, or all at once.
struct HistoryPage: View {
    let open: (URL) -> Void
    @Bindable private var model = HistoryModel.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            let margin = InternalPages.margin(geometry.size.width) + 16
            let look = HistoryLook(dark: scheme == .dark, contrast: contrast == .increased, margin: margin)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    SearchField(text: $model.query, placeholder: "Search History") {
                        if let first = model.first, let url = URL(string: first.url) { open(url) }
                    }
                    .controlSize(.large)
                    Button("Clear History") {
                        Task {
                            guard await Dialogs.ask("Clear all history?", yes: "Clear History") else { return }
                            History.shared.clear()
                        }
                    }
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                }
                .padding(.horizontal, margin)
                .padding(.vertical, 16)
                ListView(model.list, look: look, layout: HistoryLook.layout)
                    .style(chrome(look))
                    .headers(\.isHeader)
                    .images(.icons)
                    .onOpen { row in if let url = row.url.flatMap(URL.init(string:)) { open(url) } }
                    .onHit { row, hit in if case .button = hit { model.remove(row) } }
                    .onHover { model.hover($0) }
                    .menu { row, _ in menu(row) }
                    .overlay {
                        if model.isEmpty {
                            if model.query.isEmpty {
                                ContentUnavailableView("No History", systemImage: "clock")
                            } else {
                                ContentUnavailableView("No Results", systemImage: "magnifyingglass")
                            }
                        }
                    }
            }
        }
        .onAppear { model.follow() }
        .onDisappear { model.unfollow() }
    }

    private func chrome(_ look: HistoryLook) -> ListChrome {
        var chrome = ListChrome()
        chrome.ground = look.ground
        chrome.header = look.ground
        chrome.hover = look.empty
        chrome.inset = look.margin - 8
        chrome.radius = 8
        chrome.bottom = 24
        return chrome
    }

    private func menu(_ row: HistoryRow) -> [ListMenuItem] {
        guard let address = row.url, let url = URL(string: address) else { return [] }
        var items = [ListMenuItem("Open") { open(url) }, ListMenuItem("Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(address, forType: .string)
        }]
        if case .page = row { items.append(ListMenuItem("Remove", destructive: true, divided: true) { model.remove(row) }) }
        return items
    }
}

@MainActor extension HistoryLook {
    init(dark: Bool, contrast: Bool, margin: CGFloat) {
        let name: NSAppearance.Name = contrast ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua) : (dark ? .darkAqua : .aqua)
        var ink = CGColor.black, second = CGColor.black
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            ink = NSColor.labelColor.cgColor
            second = NSColor.secondaryLabelColor.cgColor
        }
        func style(_ size: CGFloat, _ weight: NSFont.Weight = .regular, _ ink: CGColor) -> AzaList.TextStyle {
            AzaList.TextStyle(font: NSFont.systemFont(ofSize: size, weight: weight), ink: ink, link: ink, mention: ink, quote: ink, codeFill: ink, highlight: ink)
        }
        self.init(title: style(13, .regular, ink), detail: style(11, .regular, second), header: style(13, .semibold, ink), button: style(12, .medium, ink),
                  icon: 16, margin: margin, gap: 10, padding: 7, empty: ink.copy(alpha: 0.06)!, fill: ink.copy(alpha: 0.1)!)
    }

    /// What a page of Browser's own lies on.
    var ground: CGColor {
        var ground = CGColor.white
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { ground = NSColor.textBackgroundColor.cgColor }
        return ground
    }
}
