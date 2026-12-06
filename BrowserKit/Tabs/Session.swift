import Foundation

/// The open tabs' addresses (tabs.json), so they come back after a
/// relaunch, each in a new identity like any other load. A Persist tab's
/// jar is named too, so it comes back in it.
enum Session {
    nonisolated struct Saved: Codable, Equatable, Sendable {
        struct Tab: Codable, Equatable, Sendable {
            var url: URL
            var jar: UUID?
            /// For the other devices' copies sync shows.
            var title: String?
        }

        var tabs: [Tab] = []
        var selected = 0
    }

    /// The open tabs as last saved.
    private(set) static var last: Saved?
    /// Writes go in order on a queue of their own, not on the main thread at every navigation.
    private static let disk = DispatchSerialQueue(label: "Browser.Session")

    /// Popups and tabs with nowhere to go are left out; an unchanged list
    /// isn't written again.
    /// `wait`: until it's on disk, for a shell about to quit.
    static func save(_ tabs: [Tab], selected: Tab?, wait: Bool = false) {
        let own = tabs.filter { !$0.isPopup && $0.url != nil }
        let saved = Saved(tabs: own.map { Saved.Tab(url: $0.url!, jar: $0.keptIdentity, title: $0.title.isEmpty ? nil : $0.title) },
                          selected: own.firstIndex { $0 === selected } ?? 0)
        if saved != last {
            last = saved
            disk.async { Store.write(saved, "tabs.json") }
        }
        if wait { disk.sync {} }
    }

    static func restore() -> Saved {
        let saved = Store.read(Saved.self, "tabs.json") ?? Saved()
        last = saved
        return saved
    }
}
