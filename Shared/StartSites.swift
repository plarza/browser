import AzaUI
import BrowserKit
import SwiftUI

/// The sites he is likeliest to go to now, as icons a tap or a click away:
/// the iPhone with nothing open, and the Mac's new tab. Chosen when they come
/// up and still from then on; only one taken out of History leaves.
struct StartSites: View {
    /// Each time it's another, they're chosen again.
    let round: AnyHashable
    let columns: Int
    var after: URL?
    var besides: [URL] = []
    /// There are none yet, as with no history.
    var isEmpty: (Bool) -> Void = { _ in }
    let go: (String) -> Void
    @State private var sites: [History.Visit] = []

    var body: some View {
        VStack(spacing: 20) {
            ForEach(rows, id: \.first?.url) { row in
                HStack(alignment: .top, spacing: 8) {
                    ForEach(row, id: \.url) { site in StartSite(site: site) { go(site.url) } }
                }
            }
        }
        .onChange(of: round, initial: true) { choose() }
        .onChange(of: History.shared.version) {
            if sites.isEmpty || sites.contains(where: { !History.shared.has($0.url) }) { choose() }
        }
    }

    private var rows: [[History.Visit]] {
        stride(from: 0, to: sites.count, by: columns).map { Array(sites[$0 ..< min($0 + columns, sites.count)]) }
    }

    /// Whole rows, or the few there are.
    private func choose() {
        let found = History.shared.suggestions(after: after, besides: besides, limit: 8)
        sites = found.count < columns ? found : Array(found.prefix(found.count / columns * columns))
        isEmpty(sites.isEmpty)
        for site in sites { if let url = URL(string: site.url) { Favicons.shared.fetch(site: url) } }
    }
}

/// A site: its icon on a tile, or until it's known its first letter.
private struct StartSite: View {
    let site: History.Visit
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let url = URL(string: site.url), name = Self.name(url?.host ?? "")
        Button(action: action) {
            VStack(spacing: 8) {
                Group {
                    if let icon = Favicons.shared.icon(for: url) {
                        picture(icon).resizable().interpolation(.high).scaledToFit().clipShape(.rect(cornerRadius: Corner.small, style: .continuous))
                    } else {
                        Text(name.prefix(1).uppercased()).type(.title).foregroundStyle(Color.quiet)
                    }
                }
                .frame(width: 32, height: 32).frame(width: 60, height: 60)
                .background(.background.opacity(hovering ? 0.95 : 0.75), in: .rect(cornerRadius: Corner.medium, style: .continuous))
                Text(name).type(.note).lineLimit(1)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(maxWidth: 88).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(site.title.isEmpty ? name : site.title)
    }

    private func picture(_ icon: PlatformImage) -> Image {
        #if os(macOS)
        Image(nsImage: icon)
        #else
        Image(uiImage: icon)
        #endif
    }

    /// A site's name in the room under an icon: without the ending every site has.
    private static func name(_ host: String) -> String {
        var parts = host.split(separator: ".").map(String.init)
        if parts.first == "www" { parts.removeFirst() }
        guard parts.count > 1, Int(parts.last!) == nil else { return parts.joined(separator: ".") }
        parts.removeLast()
        // example.co.uk, example.com.au
        if parts.count > 1, ["co", "com", "net", "org", "gov", "edu", "ac"].contains(parts.last!) { parts.removeLast() }
        return parts.joined(separator: ".")
    }
}
