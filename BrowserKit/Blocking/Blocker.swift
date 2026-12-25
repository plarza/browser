import CryptoKit
import Foundation
import Observation
import WebKit

/// The blocker. Rules are compiled into WebKit content rule lists, which
/// WebKit enforces in its networking and style resolver: before a request
/// is made, before an element is drawn, with nothing running in the page.
///
/// A small built-in list works from the first launch; the filter lists in
/// Settings are fetched once a day and compiled behind it.
@Observable
public final class Blocker {
    public static let shared = Blocker()

    /// The last thing that went wrong fetching or compiling, for Settings.
    public private(set) var trouble: String?
    /// How many rules the lists compiled into.
    public private(set) var ruleCount = 0
    /// How each list came out the last time they were fetched, by its address: how many rules it has, or nil if it couldn't be.
    public private(set) var standing: [String: Int?] = [:]
    /// A fetch and compile is under way.
    public private(set) var isRefreshing = false
    /// When the lists were last fetched.
    public private(set) var lastFetched: Date?

    @ObservationIgnored private let lists = RuleLists()
    @ObservationIgnored private var refreshing: Task<Void, Never>?

    /// Raised when the same lists compile into different rules, so lists
    /// compiled by an older Browser are compiled again at launch.
    private static let format = 4

    private init() {
        lastFetched = Store.read(Date.self, "filters-fetched.json")
        // The lists in force were compiled by an earlier launch, which
        // left their count beside them.
        ruleCount = Store.read(Int.self, "filters-rules.json") ?? 0
        standing = Store.read([String: Int?].self, "filters-standing.json") ?? [:]
    }

    /// Every tab's content controller comes from here, so every tab gets
    /// every list, and a list compiled later reaches tabs already open.
    func contentController() -> WKUserContentController {
        lists.controller()
    }

    /// The lists older than this are fetched while Browser is in use: this device was never idle on power.
    private static let stale: TimeInterval = 8 * 24 * 60 * 60
    static let day: TimeInterval = 24 * 60 * 60

    /// Loads the compiled lists: once at launch. They're kept fresh while the device is idle (`Nightly`).
    public func start() {
        Task {
            await lists.load()
            let scriptlets = await Task.detached { Store.read(ScriptletRules.self, "scriptlets.json") }.value
            if let scriptlets { Scriptlets.shared.rules = scriptlets }
            if scriptlets == nil || Store.read(Int.self, "filters-format.json") != Blocker.format { refresh(force: true) }
            if Date().timeIntervalSince(lastFetched ?? .distantPast) > Blocker.stale { refresh(force: false) }
            Nightly.schedule()
        }
    }

    /// Fetch and compile when a day has passed, or now when `force`.
    public func refresh(force: Bool) {
        guard !isRefreshing, force || Date().timeIntervalSince(lastFetched ?? .distantPast) > Blocker.day else { return }
        isRefreshing = true
        let urls = Blocker.filterLists
        // A day's update is half a minute of a core nobody waits for: on
        // the slow, cool cores, behind everything else. The first lists,
        // and ones someone asked for, are waited for.
        let priority: TaskPriority = force || ruleCount == 0 ? .userInitiated : .background
        refreshing = Task(priority: priority) {
            await update(from: urls, priority: priority)
            isRefreshing = false
            // Edited while this was under way: what was just compiled isn't
            // the lists Settings has now.
            if urls != Blocker.filterLists { refresh(force: true) }
        }
    }

    /// The lists fetched and compiled now, because he asked; back when it's done.
    public func updateNow() async {
        refresh(force: true)
        await refreshing?.value
    }

    /// The day's update, if it's due; back when it's done.
    func refreshed() async {
        refresh(force: false)
        await refreshing?.value
    }

    /// Lines that are rules: not empty, a comment or a heading.
    nonisolated private static func counted(_ lists: [FilterList], of urls: [URL]) -> [String: Int?] {
        var all = Dictionary(urls.map { ($0.absoluteString, Int?.none) }) { first, _ in first }
        for list in lists {
            all[list.url.absoluteString] = .some(list.text.utf8.split(separator: UInt8(ascii: "\n")).count { line in
                line.first != UInt8(ascii: "!") && line.first != UInt8(ascii: "[") && line.first != UInt8(ascii: "\r")
            })
        }
        return all
    }

    /// What the fetched lists say, in short.
    nonisolated private static func fingerprint(_ lists: [FilterList]) -> String {
        var hash = SHA256()
        for list in lists {
            hash.update(data: Data(list.url.absoluteString.utf8))
            hash.update(data: Data(list.text.utf8))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static var filterLists: [URL] {
        Preferences.shared.settings.filterLists.compactMap(URL.init(string:))
    }

    private func update(from urls: [URL], priority: TaskPriority) async {
        let fetched = await FilterList.fetch(urls)
        guard !fetched.isEmpty else { trouble = "Couldn't fetch any filter list."; return }
        standing = await Task.detached(priority: priority) { Blocker.counted(fetched, of: urls) }.value
        Store.write(standing, "filters-standing.json")
        // The same lists as last time, compiled by this Browser: nothing to
        // compile. Most days most lists haven't changed, and compiling them
        // all is half a minute of a whole core.
        let source = await Task.detached(priority: priority) { Blocker.fingerprint(fetched) }.value
        if source == Store.read(String.self, "filters-source.json"), Store.read(Int.self, "filters-format.json") == Blocker.format,
           fetched.count == urls.count {
            let now = Date()
            lastFetched = now
            Store.write(now, "filters-fetched.json")
            trouble = nil
            return
        }
        do {
            // Off the main actor: several hundred thousand lines.
            let compiled = try await Task.detached(priority: priority) { try FilterCompiler.compile(fetched) }.value
            try await lists.replaceFilters(with: compiled.lists)
            Scriptlets.shared.rules = compiled.scriptlets
            await Task.detached { Store.write(compiled.scriptlets, "scriptlets.json") }.value
            ruleCount = compiled.ruleCount
            trouble = fetched.count < urls.count ? "\(urls.count - fetched.count) of \(urls.count) lists couldn't be fetched." : nil
            let now = Date()
            lastFetched = now
            Store.write(now, "filters-fetched.json")
            Store.write(Blocker.format, "filters-format.json")
            Store.write(source, "filters-source.json")
            Store.write(compiled.ruleCount, "filters-rules.json")
        } catch {
            trouble = "Compiling the filter lists failed: \(error.localizedDescription)"
        }
    }
}
