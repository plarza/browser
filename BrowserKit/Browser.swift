import Foundation
import Observation
import WebKit

/// The tabs and which one is showing: what the Mac's window and the
/// iPhone's screen both arrange. Every rule about opening, closing and
/// restoring tabs lives here, so each shell only draws.
@Observable
public final class Browser {
    public private(set) var tabs: [Tab] = []
    public private(set) var selected: Tab?
    @ObservationIgnored public weak var shell: Shell?

    /// Addresses of the tabs closed this session, for Reopen Closed Tab.
    private var closed: [URL] = []
    @ObservationIgnored private var saver: Observer?
    /// The tabs whose pictures are kept.
    @ObservationIgnored private var pictured: Set<UUID> = []

    #if os(macOS)
    /// The Mac's window always has a tab, blank if need be, and a link's
    /// new tab opens behind the page.
    private static let keepsATab = true, selectsLinkedTabs = false
    #else
    /// The iPhone has no blank tabs (New Tab opens none until you go
    /// somewhere), and a link's new tab comes to the front.
    private static let keepsATab = false, selectsLinkedTabs = true
    #endif

    public init() {
        Extensions.shared.browser = self
        // Short of memory: every tab out of sight lets its page go at once.
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.sleepHidden() }
        }
        pressure.activate()
        self.pressure = pressure
    }

    // MARK: Sleeping

    /// How long a tab stays out of sight before its page is let go (see
    /// `Tab.sleep`): long enough that switching back and forth between a
    /// few tabs never reloads one, short enough that a pile of tabs costs
    /// little more than the one showing.
    nonisolated static var sleepAfter: Duration {
        #if DEBUG
        let override = UserDefaults.standard.double(forKey: "browserSleepAfter")
        if override > 0 { return .seconds(override) }
        #endif
        return .seconds(5 * 60)
    }

    @ObservationIgnored private var pressure: DispatchSourceMemoryPressure?
    @ObservationIgnored private var bedtimes: [UUID: Task<Void, Never>] = [:]

    /// `tab` went out of sight: it sleeps if it stays so.
    private func schedule(_ tab: Tab) {
        bedtimes[tab.id]?.cancel()
        bedtimes[tab.id] = Task { [weak self, weak tab] in
            try? await Task.sleep(for: Browser.sleepAfter)
            guard !Task.isCancelled, let self, let tab, self.selected !== tab, self.index(of: tab) != nil else { return }
            self.bedtimes[tab.id] = nil
            tab.sleep()
        }
    }

    private func sleepHidden() {
        for tab in tabs where tab !== selected { tab.sleep() }
        Browser.emptyProcessCache()
    }

    /// WebKit keeps the processes of pages it let go for a while, in case
    /// they're wanted again; a sleeping tab's is what was meant to go.
    static func emptyProcessCache() {
        typealias Clear = @convention(c) (AnyObject, Selector) -> Void
        guard let pool = Engine.processPool, let (clear, name) = pool.privateMethod("_clearWebProcessCache", as: Clear.self) else { return }
        clear(pool, name)
    }

    // MARK: Launch

    /// The last session's tabs, asleep until shown: a Persist tab in its
    /// jar, every other tab in a fresh identity.
    public func restore() {
        let session = Session.restore()
        for saved in session.tabs {
            // Its own again, unless it's open already.
            let id = saved.id.flatMap { id in tabs.contains { $0.id == id } ? nil : id }
            let tab = Tab(browser: self, id: id ?? UUID())
            tab.restore(saved.url, title: saved.title ?? History.shared.title(for: saved.url), place: saved.place ?? .zero, kept: saved.jar)
            tabs.append(tab)
            Extensions.shared.didOpen(tab)
        }
        // Jars nothing refers to are deleted, but only when what refers to
        // them could be read: launched while the device is locked, or with a
        // damaged store, every jar would look like an orphan.
        if Records.shared.first.isWhole {
            Task(priority: .utility) { await Identity.removeOrphans(keeping: Set(session.tabs.compactMap(\.jar))) }
        }
        if !tabs.isEmpty {
            select(tabs[min(max(session.selected, 0), tabs.count - 1)])
        } else if Browser.keepsATab {
            newTab()
        }
        // From here on the open tabs are saved whenever they change.
        saver = Observer { [weak self] in
            guard let self else { return }
            Session.save(tabs, selected: selected)
            let open = Set(tabs.map(\.id))
            if open != pictured {
                pictured = open
                PagePictureFiles.only(open)
            }
        }
    }

    /// Saves the open tabs now. They are saved a moment after each change
    /// anyway; a shell about to quit or leave the foreground calls this so
    /// the last change isn't lost.
    public func save() {
        Session.save(tabs, selected: selected, wait: true)
    }

    // MARK: Tabs

    /// A new tab in a fresh identity, placed where Settings says, loading
    /// `url` if there is one.
    @discardableResult
    public func newTab(_ url: URL? = nil, as kind: History.Kind = .link, after anchor: Tab? = nil, select shouldSelect: Bool = true) -> Tab {
        let tab = Tab(browser: self)
        let anchor = anchor ?? selected
        switch Preferences.shared.settings.newTabPosition {
        case .top:
            tabs.insert(tab, at: 0)
        case .below where anchor != nil:
            tabs.insert(tab, at: (index(of: anchor) ?? tabs.count - 1) + 1)
        case .below, .bottom:
            tabs.append(tab)
        }
        Extensions.shared.didOpen(tab)
        if let url { tab.load(url, as: kind) }
        // Opened behind: it sleeps if it's never looked at.
        if shouldSelect { select(tab) } else { schedule(tab) }
        return tab
    }

    /// A link from another app: into the blank tab if that's what's showing.
    public func open(_ url: URL) {
        if let tab = selected, tab.isBlank { tab.load(url) } else { newTab(url) }
    }

    public func select(_ tab: Tab) {
        guard index(of: tab) != nil else { return }
        let previous = selected
        previous?.lastShown = .now
        tab.lastShown = .now
        selected = tab
        bedtimes.removeValue(forKey: tab.id)?.cancel()
        if let previous, previous !== tab { schedule(previous) }
        tab.wake()
        if previous !== tab { Extensions.shared.didActivate(tab, previous: previous) }
    }

    /// Closes `tab` and destroys its session, without asking.
    public func close(_ tab: Tab) {
        guard let index = index(of: tab) else { return }
        if let url = tab.url, !tab.isPopup, !tab.isBlank { closed.append(url) }
        for popup in tab.popups { close(popup) }
        tab.close()
        bedtimes.removeValue(forKey: tab.id)?.cancel()
        tabs.removeAll { $0 === tab }
        Extensions.shared.didClose(tab)
        guard selected === tab else { return }
        selected = nil
        if let opener = tab.opener, self.index(of: opener) != nil {
            select(opener)
        } else if !tabs.isEmpty {
            select(tabs[min(index, tabs.count - 1)])
        } else if Browser.keepsATab {
            newTab()
        }
    }

    /// A person closing a tab (⌘W, its ✕, its menu, a swipe): a Persist tab
    /// asks first. Pages and extensions closing tabs don't.
    @discardableResult
    public func closeAsking(_ tab: Tab) async -> Bool {
        if tab.persist, !tab.isPopup, let shell, !(await shell.confirmClosing(tab)) { return false }
        close(tab)
        return true
    }

    /// Moves the tab at `from` to sit before the one now at `to`.
    public func move(from: Int, to: Int) {
        guard tabs.indices.contains(from) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: min(max(0, to > from ? to - 1 : to), tabs.count))
        Extensions.shared.didMove(tab, from: from)
    }

    public var canReopenClosedTab: Bool { !closed.isEmpty }

    public func reopenClosedTab() {
        if let url = closed.popLast() { newTab(url) }
    }

    public func duplicate(_ tab: Tab) {
        if let url = tab.url { newTab(url, after: tab) }
    }

    /// The tab `offset` places after the selected one, around the ends.
    public func selectTab(offset: Int) {
        guard let index = index(of: selected) else { return }
        select(tabs[((index + offset) % tabs.count + tabs.count) % tabs.count])
    }

    /// ⌘1 to ⌘8 pick a tab by its place; ⌘9 is always the last.
    public func selectTab(number: Int) {
        guard !tabs.isEmpty else { return }
        select(number == 9 ? tabs[tabs.count - 1] : tabs[min(max(number, 1), tabs.count) - 1])
    }

    public func tab(_ id: UUID) -> Tab? { tabs.first { $0.id == id } }

    public func index(of tab: Tab?) -> Int? {
        tabs.firstIndex { $0 === tab }
    }

    // MARK: Going places

    /// Open tabs for what's been typed, to go to rather than load a page
    /// twice: every word has to start a word of the title or address. Those
    /// whose site starts with it come first, then the one looked at last.
    public func openTabs(for typed: String, limit: Int = 2) -> [Tab] {
        let words = typed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return [] }
        var found: [(tab: Tab, starts: Bool)] = []
        for tab in tabs where tab !== selected && !tab.isPopup {
            guard let url = tab.url else { continue }
            let address = History.bare(url.absoluteString).lowercased()
            let text = Substring(" " + address + " " + tab.title.lowercased())
            if words.allSatisfy({ Browser.startsAWord($0, in: text) }) { found.append((tab, address.hasPrefix(first))) }
        }
        return found.sorted { $0.starts != $1.starts ? $0.starts : $0.tab.lastShown > $1.tab.lastShown }.prefix(limit).map(\.tab)
    }

    private static func startsAWord(_ word: String, in text: Substring) -> Bool {
        var rest = text
        while let found = rest.range(of: word) {
            if found.lowerBound == text.startIndex { return true }
            let before = text[text.index(before: found.lowerBound)]
            if !(before.isLetter || before.isNumber) { return true }
            rest = rest[found.upperBound...]
        }
        return false
    }

    /// Goes to an open tab from the address field: a blank one it was typed
    /// in has done its work, and goes.
    public func switchTo(_ tab: Tab) {
        let from = selected
        select(tab)
        if let from, from !== tab, from.isBlank { close(from) }
    }

    /// What was typed (or pasted) into the address field: an address, a
    /// bang, one of Browser's own pages, or words for the search engine.
    /// `inNewTab`: for a tab that doesn't exist until there is somewhere to go.
    @discardableResult
    public func go(_ text: String, inNewTab: Bool = false) -> Address.Result? {
        let result = Address.resolve(text, searchTemplate: Preferences.shared.settings.searchTemplate)
        guard case .go(let url) = result else { return result }
        if let page = InternalPage(url) {
            show(page)
        } else {
            // An address counts as typed in History; a search or a bang doesn't.
            let kind: History.Kind = Address.isAddress(text) ? .typed : .link
            if kind == .typed { History.shared.opened(url, after: selected?.url) }
            if let tab = selected, !inNewTab { tab.load(url, as: kind) } else { newTab(url, as: kind) }
        }
        return result
    }

    /// One of Browser's own pages: the tab already showing it, else this
    /// one if it's blank, else a new tab.
    public func show(_ page: InternalPage) {
        if let open = tabs.first(where: { $0.url == page.url }) {
            select(open)
        } else if let tab = selected, tab.isBlank {
            tab.load(page.url)
        } else {
            newTab(page.url)
        }
    }

    // MARK: What tabs ask for

    /// ⌘-click, middle-click, target=_blank: a new tab with a new identity.
    func open(_ url: URL, from tab: Tab) {
        newTab(url, after: tab, select: Browser.selectsLinkedTabs)
    }

    /// A `window.open` popup sharing its opener's jar: beside it, in front.
    func adopt(_ popup: Tab, from opener: Tab) {
        tabs.insert(popup, at: (index(of: opener) ?? tabs.count - 1) + 1)
        Extensions.shared.didOpen(popup)
        select(popup)
    }

    /// A userscript granted `window.focus` asked for its tab.
    func focus(_ tab: Tab) {
        select(tab)
        shell?.bringForward(tab)
    }
}
