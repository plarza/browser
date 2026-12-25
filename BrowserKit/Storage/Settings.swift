import Foundation

/// The whole of what a person can set. Nothing in here can switch a
/// protection off; there is no key that would.
nonisolated public struct Settings: Codable, Equatable, Sendable {
    /// A search URL with `%s` where the words go. Empty until someone sets
    /// one: there is no default.
    public var searchTemplate = ""
    /// Domains whose jar is kept on disk. A domain covers its subdomains.
    public var whitelist: [String] = []
    /// Filter lists fetched once a day.
    public var filterLists = Settings.defaultFilterLists
    /// Follow the system unless a light or dark appearance is chosen.
    public var appearance = Appearance.system
    /// Where a new tab goes in the list.
    public var newTabPosition = TabPosition.below
    /// What a blank tab shows: a picture, a colour, or the desktop, frosted.
    public var newTabPage = NewTabPage.image
    public var newTabColor = "#2E4B76"
    /// The new tab page's picture or colour fills the whole window, behind
    /// a frosted sidebar.
    public var fill = false
    /// How blurred and how see-through the sidebar is over a filled window,
    /// anywhere from 0 to `fillMax`.
    public var fillBlur = 6.0
    public var fillTransparency = 4.0
    public static let fillMax = 10.0

    public enum Appearance: String, Codable, CaseIterable, Sendable {
        case system, light, dark
    }

    public enum TabPosition: String, Codable, CaseIterable, Sendable {
        case below, top, bottom
    }

    public enum NewTabPage: String, Codable, CaseIterable, Sendable {
        case image, color, blank
    }

    public static let defaultFilterLists = [
        "https://ublockorigin.github.io/uAssets/filters/filters.min.txt",
        "https://ublockorigin.github.io/uAssets/filters/privacy.min.txt",
        "https://ublockorigin.github.io/uAssets/filters/badware.min.txt",
        "https://ublockorigin.github.io/uAssets/filters/quick-fixes.min.txt",
        "https://easylist.to/easylist/easylist.txt",
        "https://easylist.to/easylist/easyprivacy.txt",
        "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=1&mimetype=plaintext",
        "https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-ag-online.txt",
        "https://filters.adtidy.org/extension/ublock/filters/18.txt",
    ]

    public init() {}

    /// Settings saved by an older Browser lack the newer keys: those keep
    /// their defaults, and everything it did save is kept.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) {
            if let found = try? saved.decodeIfPresent(Value.self, forKey: key) { value = found }
        }
        read(.searchTemplate, into: &searchTemplate)
        read(.whitelist, into: &whitelist)
        read(.filterLists, into: &filterLists)
        read(.appearance, into: &appearance)
        read(.newTabPosition, into: &newTabPosition)
        read(.newTabPage, into: &newTabPage)
        read(.newTabColor, into: &newTabColor)
        read(.fill, into: &fill)
        read(.fillBlur, into: &fillBlur)
        read(.fillTransparency, into: &fillTransparency)
    }
}

/// A search engine Settings offers by name; any other is a template typed in.
public struct SearchEngine: Identifiable, Equatable, Sendable {
    public let name: String
    public let template: String
    /// Its picture's name among the app's resources (`release/engines`).
    public let icon: String
    public var id: String { name }

    public static let all = [
        SearchEngine(name: "Google", template: "https://www.google.com/search?q=%s", icon: "google.png"),
        SearchEngine(name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s", icon: "duckduckgo.png"),
        SearchEngine(name: "Brave", template: "https://search.brave.com/search?q=%s", icon: "brave.svg"),
        SearchEngine(name: "Startpage", template: "https://www.startpage.com/do/search?query=%s", icon: "startpage.png"),
        SearchEngine(name: "Kagi", template: "https://kagi.com/search?q=%s", icon: "kagi.png"),
    ]
}

/// The domains whose jar survives. Each gets a data store of its own on
/// disk, so a site stays logged in across tabs and relaunches.
public enum Whitelist {
    /// Hosts only, lowercased, each once, in the order given.
    public nonisolated static func normalise(_ domains: [String]) -> [String] {
        var seen = Set<String>()
        return domains.compactMap { raw in
            var domain = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let host = URL(string: domain.contains("://") ? domain : "https://" + domain)?.host { domain = host }
            while domain.hasPrefix(".") { domain.removeFirst() }
            guard !domain.isEmpty, seen.insert(domain).inserted else { return nil }
            return domain
        }
    }

    /// The whitelisted domain a host falls under, if any. The longest match
    /// wins, so `a.example.com` and `example.com` can be separate jars.
    public static func domain(for host: String?) -> String? {
        guard let host = host?.lowercased() else { return nil }
        return Preferences.shared.settings.whitelist
            .filter { host == $0 || host.hasSuffix("." + $0) }
            .max { $0.count < $1.count }
    }

    nonisolated static func storeID(for domain: String) -> UUID { UUID(hashing: "browser.jar." + domain) }
}
