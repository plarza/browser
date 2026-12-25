import AzaUI
import BrowserKit
import SwiftUI

/// What the address sheet holds: the field at its top, and under it pages
/// from History, looked up as you type. If what's typed isn't an address,
/// a last row searches for it. Nothing is fetched while typing. For a new
/// tab, before anything is typed, the sites it's likeliest to go to.
struct AddressSheet: View {
    /// What the field starts with, selected.
    let address: String
    /// For a new tab: what shows behind it, and the tabs already open.
    let newTab: (after: URL?, besides: [URL])?
    /// The page showing, when the sheet is for it: what can be done with it stands under its address.
    var page: Tab?
    /// Open tabs for what's typed, to go to rather than open a page twice.
    var tabs: (String) -> [Tab] = { _ in [] }
    let go: (String) -> Void
    /// The sheet goes, then this happens to the page.
    var act: (@escaping () -> Void) -> Void = { _ in }
    var show: (Tab) -> Void = { _ in }

    /// What was actually typed: the field may show more, filled in.
    @State private var typed = ""
    @State private var completion: History.Completion?

    var body: some View {
        // The keyboard's height comes in as safe area. Nothing moves out of
        // its way, but the list scrolls clear of it.
        GeometryReader { box in
            VStack(spacing: 6) {
                field
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(open, id: \.id) { tab in
                            AddressRow(title: tab.cardTitle, detail: "Open tab") {
                                SiteIcon(url: tab.url)
                            } action: {
                                show(tab)
                            }
                        }
                        ForEach((completion?.pages ?? []).filter { page in !open.contains { $0.url?.absoluteString == page.url } }, id: \.url) { page in
                            AddressRow(title: page.title.isEmpty ? Look.address(page.url) : page.title, detail: Look.address(page.url)) {
                                SiteIcon(url: URL(string: page.url))
                            } action: {
                                History.shared.picked(page.url, after: typed)
                                go(page.url)
                            }
                        }
                        if searches {
                            AddressRow(title: typed, detail: nil) {
                                Image(systemName: "magnifyingglass").resizable().scaledToFit().foregroundStyle(.primary.opacity(0.7))
                            } action: {
                                go(typed)
                            }
                        }
                    }
                }
                .scrollDismissesKeyboard(.never)
                .contentMargins(.bottom, box.safeAreaInsets.bottom + 12, for: .scrollContent)
                // The page's own buttons and what's found stand in one place, and fade into each other.
                .opacity(showsActions ? 0 : 1)
                .overlay(alignment: .top) {
                    if let page { PageActions(tab: page, act: act).padding(.top, 8).opacity(showsActions ? 1 : 0).allowsHitTesting(showsActions) }
                }
                .motion(.quick, value: showsActions)
            }
            .padding(.top, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.keyboard)
        }
        .background {
            UnevenRoundedRectangle(topLeadingRadius: Corner.large, topTrailingRadius: Corner.large, style: .continuous).fill(Look.panel)
                .glassEffect(.regular, in: .rect(topLeadingRadius: Corner.large, topTrailingRadius: Corner.large, style: .continuous))
                .ignoresSafeArea()
        }
        // Within the letter's own frame. History still being read at launch
        // looks again once it's there.
        .onChange(of: Lookup(typed: typed, isRead: History.shared.isLoaded), initial: true) {
            var looked = History.shared.complete(typed)
            if let newTab, typed.isEmpty {
                looked.pages = History.shared.suggestions(after: newTab.after, besides: newTab.besides)
            }
            completion = looked
        }
    }

    private struct Lookup: Equatable {
        let typed: String
        let isRead: Bool
    }

    private var showsActions: Bool { page != nil && typed.isEmpty }

    /// Open tabs for what's typed.
    private var open: [Tab] { tabs(typed) }

    /// Words, not an address: the last row searches for them.
    private var searches: Bool {
        !typed.trimmingCharacters(in: .whitespaces).isEmpty && !Address.isAddress(typed)
    }

    private var field: some View {
        AddressField(address: address, typed: $typed, fill: completion?.fill, go: go)
            .padding(.horizontal, 20)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 52)
            .background(.fill.tertiary, in: .capsule)
            .padding(.horizontal, 16)
    }
}

/// Back, Forward, Reload, Find, Share and Copy, in one row over the keyboard. They were only behind a long press.
private struct PageActions: View {
    let tab: Tab
    let act: (@escaping () -> Void) -> Void

    var body: some View {
        HStack(spacing: 0) {
            button("Back", "chevron.backward", enabled: tab.canGoBack) { tab.goBack() }
            button("Forward", "chevron.forward", enabled: tab.canGoForward) { tab.goForward() }
            button("Reload", "arrow.clockwise") { tab.reload() }
            button("Find", "text.magnifyingglass", enabled: tab.page == nil) { tab.webView.findInteraction?.presentFindNavigator(showingReplace: false) }
            if let url = tab.url, tab.page == nil {
                ShareLink(item: url) { label("Share", "square.and.arrow.up") }.buttonStyle(.plain).frame(maxWidth: .infinity)
                button("Copy", "link") { UIPasteboard.general.url = url }
            }
        }
        .padding(.horizontal, 16)
    }

    private func button(_ name: String, _ symbol: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button { act(action) } label: { label(name, symbol) }
            .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.3).frame(maxWidth: .infinity)
    }

    private func label(_ name: String, _ symbol: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).type(.heading).frame(height: 24)
            Text(name).type(.note).lineLimit(1).minimumScaleFactor(0.75)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(maxWidth: .infinity, minHeight: 50).contentShape(.rect)
    }
}

/// A page from History, or the search for what's typed.
private struct AddressRow<Icon: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                icon.frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    if let detail {
                        Text(detail).type(.note).foregroundStyle(Color.quiet).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
