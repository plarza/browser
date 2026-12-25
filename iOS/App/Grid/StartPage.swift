import BrowserKit
import SwiftUI

/// Nothing open: the sites he is likeliest to go to now, as icons, over the
/// bar and under the thumb. They're chosen when the last tab goes and stay
/// where they are until then again; only one taken out of History leaves.
struct StartPage: View {
    let browser: Browser
    let go: (String) -> Void
    @State private var sites: [History.Visit] = []
    private static let columns = 4

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            if sites.isEmpty {
                Text("No Tabs").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
            } else {
                VStack(spacing: 20) {
                    ForEach(rows, id: \.first?.url) { row in
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(row, id: \.url) { site in StartSite(site: site) { go(site.url) } }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, Look.barHeight + 32)
        .onChange(of: browser.tabs.isEmpty, initial: true) { if browser.tabs.isEmpty { choose() } }
        .onChange(of: History.shared.version) {
            if sites.isEmpty || sites.contains(where: { !History.shared.has($0.url) }) { choose() }
        }
    }

    private var rows: [[History.Visit]] {
        stride(from: 0, to: sites.count, by: Self.columns).map { Array(sites[$0 ..< min($0 + Self.columns, sites.count)]) }
    }

    /// Two whole rows, one, or the few there are.
    private func choose() {
        let found = History.shared.suggestions(after: nil, besides: [], limit: Self.columns * 2)
        sites = found.count < Self.columns ? found : Array(found.prefix(found.count / Self.columns * Self.columns))
        for site in sites { if let url = URL(string: site.url) { Favicons.shared.fetch(site: url) } }
    }
}

/// A site: its icon on a tile, or until it's known its first letter.
private struct StartSite: View {
    let site: History.Visit
    let action: () -> Void

    /// A site's name in the room under an icon: without the ending every site has.
    private static func name(_ host: String) -> String {
        var parts = host.split(separator: ".").map(String.init)
        guard parts.count > 1, Int(parts.last!) == nil else { return host }
        parts.removeLast()
        // example.co.uk, example.com.au
        if parts.count > 1, ["co", "com", "net", "org", "gov", "edu", "ac"].contains(parts.last!) { parts.removeLast() }
        return parts.joined(separator: ".")
    }

    var body: some View {
        let url = URL(string: site.url), name = Self.name(Look.site(url?.host))
        Button(action: action) {
            VStack(spacing: 8) {
                Group {
                    if let icon = Favicons.shared.icon(for: url) {
                        Image(uiImage: icon).resizable().interpolation(.high).scaledToFit()
                            .clipShape(.rect(cornerRadius: 7, style: .continuous))
                    } else {
                        Text(name.prefix(1).uppercased()).font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 32, height: 32).frame(width: 60, height: 60)
                .background(Color(.systemBackground).opacity(0.7), in: .rect(cornerRadius: 17, style: .continuous))
                Text(name).font(.caption.weight(.medium)).lineLimit(1)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(maxWidth: 88).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(site.title.isEmpty ? name : site.title)
    }
}
