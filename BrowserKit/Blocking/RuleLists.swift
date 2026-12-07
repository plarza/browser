import CryptoKit
import Foundation
import WebKit

/// The compiled content rule lists: WebKit's store of them on disk, the
/// ones in force, and every tab's content controller they are in force in.
final class RuleLists {
    private let store: WKContentRuleListStore?
    private var lists: [WKContentRuleList] = []
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()

    /// Each list is named by what it holds, so one compiled before, by
    /// this launch or an earlier one, is taken from the store rather than
    /// compiled again: WebKit's compiler is the slowest thing Browser runs.
    private static func id(_ kind: String, _ json: String) -> String {
        "browser-\(kind)-" + SHA256.hash(data: Data(json.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The filter lists' names, as last compiled.
    private var filterIDs: [String] {
        get { Store.read([String].self, "filters-lists.json") ?? [] }
        set { Store.write(newValue, "filters-lists.json") }
    }

    /// The list named `id`, from the store, or compiled from `json` into it.
    private func list(_ id: String, _ json: String) async throws -> WKContentRuleList? {
        if let stored = try? await store?.contentRuleList(forIdentifier: id) { return stored }
        return try await store?.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json)
    }

    init() {
        let folder = Store.url("Rules")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = WKContentRuleListStore(url: folder)
    }

    /// A content controller with every list in force, and every list that
    /// comes into force later.
    func controller() -> WKUserContentController {
        let controller = WKUserContentController()
        lists.forEach(controller.add)
        controllers.add(controller)
        return controller
    }

    /// At launch: the built-in list, then the filter lists as they were
    /// last compiled, with nothing fetched.
    func load() async {
        var keep: [String] = []
        if let json = try? ContentRule.encode(BaseList.rules) {
            let id = RuleLists.id("base", json)
            if let base = try? await list(id, json) {
                install(base)
                baseID = id
                keep.append(id)
            }
        }
        for id in filterIDs {
            if let list = try? await store?.contentRuleList(forIdentifier: id) { install(list) }
        }
        await removeStale(keeping: Set(keep + filterIDs))
    }

    private var baseID: String?

    /// Puts newly compiled filter lists, each as its JSON, in place of the
    /// ones in force.
    func replaceFilters(with encoded: [String]) async throws {
        var compiled: [WKContentRuleList] = []
        for json in encoded {
            if let list = try await list(RuleLists.id("filters", json), json) { compiled.append(list) }
        }
        // Swap the whole set at once, and drop lists the new set no longer has.
        let ids = compiled.compactMap(\.identifier)
        for old in filterIDs where !ids.contains(old) { remove(old) }
        compiled.forEach(install)
        filterIDs = ids
        await removeStale(keeping: Set(ids + [baseID].compactMap { $0 }))
    }

    private func install(_ list: WKContentRuleList) {
        remove(list.identifier)
        controllers.allObjects.forEach { $0.add(list) }
        lists.append(list)
    }

    private func remove(_ identifier: String) {
        for old in lists where old.identifier == identifier {
            controllers.allObjects.forEach { $0.remove(old) }
        }
        lists.removeAll { $0.identifier == identifier }
    }

    /// Compiled lists from an older set, or an older name, take up disk.
    private func removeStale(keeping current: Set<String>) async {
        guard let store else { return }
        for identifier in await store.availableIdentifiers() ?? [] where !current.contains(identifier) {
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
    }
}
