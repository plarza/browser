import BrowserCore
import Foundation
import Observation

/// Pages visited: the address, the page's title, how many times and when
/// it was last visited, and its frecency. No page contents; a site's icon is
/// kept beside it while the site is in here. Also what was typed before
/// picking a page from the list under the address field. It feeds the
/// address field and about://history.
///
/// It's all in memory (`Libraries/core`), so every answer comes within the
/// keystroke that asked, and in the store behind it. A page removed, or
/// everything cleared, leaves the device's files before `remove` or `clear`
/// is done, and every other device as soon as it hears.
@Observable
public final class History {
    public static let shared = History()

    nonisolated public struct Visit: Equatable, Sendable {
        public var url: String
        public var title: String
        /// How many times it was visited.
        public var count = 1
        /// When it was last.
        public var last = Date.distantPast

        nonisolated public init(url: String, title: String, count: Int = 1, last: Date = .distantPast) {
            self.url = url
            self.title = title
            self.count = count
            self.last = last
        }

        nonisolated init(_ visit: BrowserCore.Visit) {
            self.init(url: visit.url, title: visit.title, count: Int(visit.visits), last: Date(timeIntervalSince1970: visit.last))
        }
    }

    /// How a page was reached, which sets how much the visit counts.
    public enum Kind: Sendable {
        /// Typed or picked in the address field. Not a search.
        case typed
        /// A link, a page's own navigation, back or forward.
        case link
        /// A reload, or a tab reopened at launch.
        case reload

        nonisolated var core: BrowserCore.Kind {
            switch self {
            case .typed: .typed
            case .link: .link
            case .reload: .reload
            }
        }
    }

    /// What the address field shows for what's been typed.
    public struct Completion: Sendable {
        /// The whole site name or address to fill in, if any.
        public var fill: String?
        /// Pages for the list under the field, best first.
        public var pages: [Visit]
    }

    /// Bumped whenever History changes, here or by another device, so a
    /// view showing it can keep up.
    public private(set) var version = 0

    @ObservationIgnored private let core = Records.shared.core

    /// Hears of History being read at launch, and of other devices.
    func follow() {
        guard following == nil else { return }
        following = Task { [weak self, core] in
            var seen: UInt64 = 0
            while !Task.isCancelled {
                let now = await core.historyAfter(seen: seen)
                guard now != seen else { return }
                seen = now
                self?.version += 1
            }
        }
    }

    @ObservationIgnored private var following: Task<Void, Never>?

    /// Now, in days since 1970: what frecency counts in.
    nonisolated static func today() -> Double { Date().timeIntervalSince1970 / 86400 }

    /// The hour of the week as habits go: 0–23 on a weekday, 24–47 at the weekend.
    nonisolated static func slot(_ date: Date = Date(), calendar: Calendar = .current) -> Int64 {
        Int64(calendar.component(.hour, from: date) + (calendar.isDateInWeekend(date) ? 24 : 0))
    }

    // MARK: What tabs tell it

    func add(_ url: URL, as kind: Kind) {
        core.visited(url: url.absoluteString, kind: kind.core, today: History.today())
        version += 1
    }

    /// A page that sent itself on to another without being clicked away
    /// from (a script redirect): its visit counts as little as a reload's.
    func redirected(from url: URL) {
        core.redirected(url: url.absoluteString, today: History.today())
    }

    func setTitle(_ title: String, for url: URL) {
        guard !title.isEmpty else { return }
        core.titled(url: url.absoluteString, title: title)
        version += 1
    }

    /// The title History holds for this address, if it's in History.
    public func title(for url: URL) -> String? {
        core.title(url: url.absoluteString).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether this address is in History.
    public func has(_ url: String) -> Bool { core.title(url: url) != nil }

    /// Whether History has been read since launch.
    public var isLoaded: Bool {
        _ = version
        return core.historyIsLoaded()
    }

    /// Whether any visit is to `host`.
    func knows(host: String) -> Bool { core.knows(host: host) }

    // MARK: The address field

    /// As you type: what to fill in (the most frecent site whose name
    /// starts with what's typed, or after a `/` a whole address that does)
    /// and the best matching pages, those picked before for this first.
    public func complete(_ typed: String, limit: Int = 8) -> Completion {
        let found = core.complete(typed: typed, limit: UInt32(limit), today: History.today())
        return Completion(fill: found.fill, pages: found.pages.map(Visit.init))
    }

    /// `url` was picked from the list under the address field after typing
    /// `input`: next time that input, or the start of it, puts it first.
    public func picked(_ url: String, after input: String) {
        core.picked(url: url, input: input, today: History.today())
    }

    // MARK: A new tab

    /// A site gone to on purpose, from the one showing before (nil for none).
    func opened(_ url: URL, after before: URL?) {
        core.opened(url: url.absoluteString, after: before?.absoluteString, slot: History.slot(), today: History.today())
    }

    /// Where a new tab is likeliest to go, opened while `after` shows,
    /// leaving out the sites of `besides` (the tabs already open): by
    /// frecency, lifted by the sites usually opened at this hour and from
    /// this one. One page a site, its most frecent.
    public func suggestions(after: URL?, besides: [URL], limit: Int = 8) -> [Visit] {
        core.suggest(after: after?.absoluteString, besides: besides.map(\.absoluteString), slot: History.slot(), limit: UInt32(limit), today: History.today())
            .map(Visit.init)
    }

    /// An address without its scheme and `www.`, as the field shows and matches it.
    public nonisolated static func bare(_ url: String) -> String {
        var bare = Substring(url)
        for scheme in ["https://", "http://"] where bare.hasPrefix(scheme) { bare.removeFirst(scheme.count) }
        if bare.hasPrefix("www.") { bare.removeFirst(4) }
        return String(bare)
    }

    // MARK: about://history

    /// Every word, across addresses and titles; most recent first.
    public func search(_ query: String, limit: Int = 512) -> [Visit] {
        core.search(query: query, limit: UInt32(limit)).map(Visit.init)
    }

    /// A page in a listing: its place, for asking what it says when it's about to be seen, and when it was last visited.
    nonisolated public struct Entry: Equatable, Identifiable, Sendable {
        public let id: UInt32
        /// Another when the address or title at this place is another.
        let stamp: UInt32
        /// Seconds since 1970.
        public let last: Double
    }

    /// Every page a search finds, however many, the latest first. A hundred thousand take some ten milliseconds.
    public func listing(_ query: String) -> [Entry] {
        let bytes = core.listing(query: query)
        return bytes.withUnsafeBytes { all in
            stride(from: 0, to: all.count, by: 16).map { at in
                Entry(id: all.loadUnaligned(fromByteOffset: at, as: UInt32.self), stamp: all.loadUnaligned(fromByteOffset: at + 4, as: UInt32.self),
                      last: all.loadUnaligned(fromByteOffset: at + 8, as: Double.self))
            }
        }
    }

    /// What the page at a place of a listing says. On any thread, so a list can lay out its rows off the main one.
    nonisolated public static func page(_ place: UInt32) -> Visit? {
        Records.sharedCore.pageAt(place: place).map(Visit.init)
    }

    /// The page goes, with what was typed to pick it, and its site's icon
    /// if that was the site's last page.
    public func remove(_ url: String) {
        core.remove(url: url)
        erased()
        if let host = URL(string: url)?.host?.lowercased(), !knows(host: host) { Favicons.shared.forget(host: host) }
    }

    /// Everything goes: every page, every pick, every icon.
    public func clear() {
        core.clear()
        erased()
        Favicons.shared.forgetAll()
    }

    /// Out of the files too, whatever becomes of the app next.
    private func erased() {
        version += 1
        Records.shared.write { try await $0.erased() }
    }
}
