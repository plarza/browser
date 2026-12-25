import Foundation

/// The open tabs' addresses, so they come back after a relaunch, each in a
/// new identity like any other load. A Persist tab's jar is named too, so it
/// comes back in it. Only this device's store has them; `Records` tells the
/// other devices the addresses and titles.
enum Session {
    nonisolated struct Saved: Codable, Equatable, Sendable {
        struct Tab: Codable, Equatable, Sendable {
            var id: UUID?
            var url: URL
            var jar: UUID?
            var title: String?
            /// How far down its page was.
            var place: CGPoint?
            var address: [String?] { [url.absoluteString, title] }
        }

        var tabs: [Tab] = []
        var selected = 0
    }

    /// The open tabs as last saved.
    private(set) static var last: Saved?

    /// Popups and tabs with nowhere to go are left out; an unchanged list
    /// isn't written again. It's written with whatever is next, a second
    /// later at most, or with `wait` before this returns, for a shell about
    /// to quit.
    static func save(_ tabs: [Tab], selected: Tab?, wait: Bool = false) {
        let own = tabs.filter { !$0.isPopup && $0.url != nil }
        let saved = Saved(tabs: own.map { Saved.Tab(id: $0.id, url: $0.url!, jar: $0.keptIdentity, title: $0.title.isEmpty ? nil : $0.title,
                                                         place: $0.place == .zero ? nil : $0.place) },
                          selected: own.firstIndex { $0 === selected } ?? 0)
        let changed = saved != last
        guard changed || wait, let data = try? JSONEncoder.stable.encode(saved) else { return }
        let json = String(decoding: data, as: UTF8.self), core = Records.shared.core
        if wait { try? core.setHereNow(key: "tabs", value: json) } else { core.setHere(key: "tabs", value: json) }
        // Scrolling is no news to the other devices.
        let shown = saved.tabs.map(\.address) != last?.tabs.map(\.address)
        last = saved
        if shown { Records.shared.showTabs() }
    }

    static func restore() -> Saved {
        let saved = last ?? Records.shared.first.tabs.flatMap { try? JSONDecoder().decode(Saved.self, from: Data($0.utf8)) } ?? Saved()
        last = saved
        return saved
    }
}
