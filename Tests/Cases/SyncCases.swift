#if DEBUG
import AppKit
import BrowserKit

/// aza sync, against a node kept in memory: what this Mac has goes up, what
/// another device wrote comes in, a change made here since the last sync
/// stands, and a part switched off is left alone.
extension SelfTest {
    var syncCases: [Case] {
        [Case("sync with another device") { await self.syncWithAnotherDevice() }]
    }

    private func syncWithAnotherDevice() async {
        let node = MemoryNode()
        let sync = Sync.shared
        sync.forget()
        for part in Sync.Part.allCases { sync.set(part, on: true) }
        sync.deviceName = "This Mac"
        let page = server.url("/page/WebKit-Test-Page")
        _ = await open(page)
        browser.save()
        Preferences.shared.settings.searchTemplate = "https://here.example/?q=%s"
        let script = Userscripts.shared.create()

        // Up: everything this Mac has.
        _ = try? await sync.run(node, identity: "self-test")
        let names = node.names()
        let month = names.first { $0.hasPrefix("history/") && $0 != "history/picks" && $0 != "history/removed" }
        check("this Mac's tabs, history, settings and scripts go up",
              names.contains { $0.hasPrefix("tabs/") } && month != nil && names.contains("settings") && names.contains("userscripts/\(script.id)"),
              "items=\(names.sorted())")
        let visits = node.json(month ?? "", inflated: true) as? [[String: Any]] ?? []
        check("the page visited is in its month", visits.contains { $0["url"] as? String == page.absoluteString }, "visits=\(visits)")

        // Another device writes: a page, its settings, its tabs, and takes the script away.
        let other = "https://other.example/read"
        var theirs = visits
        theirs.append(["url": other, "title": "Read Elsewhere", "count": 3, "last": Date().timeIntervalSince1970, "frecency": Date().timeIntervalSince1970 / 86400 + 1])
        node.put(month ?? "", json: theirs, deflated: true)
        var settings = node.json("settings") as? [String: Any] ?? [:]
        settings["searchTemplate"] = "https://there.example/?q=%s"
        node.put("settings", json: settings)
        let iso = ISO8601DateFormatter().string(from: Date())
        node.put("tabs/another", json: ["id": "another", "name": "Their iPhone", "at": iso,
                                              "tabs": [["url": "https://other.example/open", "title": "Open There"]]])
        node.put("userscripts/\(script.id)", data: Data())

        _ = try? await sync.run(node, identity: "self-test")
        let found = await History.shared.search("Read Elsewhere")
        check("another device's page comes into History", found.first?.url == other, "found=\(found.map(\.url))")
        check("another device's setting comes in", Preferences.shared.settings.searchTemplate == "https://there.example/?q=%s",
              "template=\(Preferences.shared.settings.searchTemplate)")
        check("another device's open tabs show", sync.devices.first?.name == "Their iPhone" && sync.devices.first?.tabs.first?.title == "Open There",
              "devices=\(sync.devices.map(\.name))")
        check("a script another device removed goes here too", Userscripts.shared.script(script.id) == nil, "scripts=\(Userscripts.shared.scripts.map(\.id))")

        // A setting changed here and there: this Mac's, changed since the last sync, stands and goes up.
        Preferences.shared.settings.searchTemplate = "https://mine.example/?q=%s"
        settings["searchTemplate"] = "https://theirs-again.example/?q=%s"
        node.put("settings", json: settings)
        _ = try? await sync.run(node, identity: "self-test")
        let up = node.json("settings") as? [String: Any]
        check("a setting changed here since the last sync stands, and goes up",
              Preferences.shared.settings.searchTemplate == "https://mine.example/?q=%s" && up?["searchTemplate"] as? String == "https://mine.example/?q=%s",
              "here=\(Preferences.shared.settings.searchTemplate) node=\(up?["searchTemplate"] ?? "nil")")

        // A page removed here stays removed, though another device still has it.
        History.shared.remove(other)
        _ = try? await sync.run(node, identity: "self-test")
        node.put(month ?? "", json: theirs, deflated: true)
        _ = try? await sync.run(node, identity: "self-test")
        let removed = node.json("history/removed") as? [String: Any]
        let gone = await History.shared.search("Read Elsewhere")
        check("a page removed here stays removed, and the removal goes up",
              gone.isEmpty && (removed?["pages"] as? [String: Any])?[other] != nil, "found=\(gone.map(\.url)) removed=\(String(describing: removed))")

        // Tabs off: another device's tabs no longer show.
        sync.set(.tabs, on: false)
        check("with tabs off, no other device's tabs show", sync.devices.isEmpty)
        for part in Sync.Part.allCases { sync.set(part, on: true) }
        sync.forget()
    }
}

/// Sync data kept in memory, as a node keeps it: each item's latest
/// version, a write refused unless it's exactly one past the stored one,
/// and changes read since a counter.
/// Only ever used from the main actor.
private final class MemoryNode: SyncNode, @unchecked Sendable {
    private var items: [String: (version: UInt64, data: Data, counter: Int)] = [:]
    private var counter = 0
    private var read = 0

    func readAll() async -> [SyncItem] {
        read = counter
        return items.map { SyncItem(name: $0.key, version: $0.value.version, data: $0.value.data) }
    }

    func readChanges() async -> [SyncItem] {
        defer { read = counter }
        return items.filter { $0.value.counter > read }.map { SyncItem(name: $0.key, version: $0.value.version, data: $0.value.data) }
    }

    func write(name: String, version: UInt64, data: Data) async throws {
        guard version == (items[name]?.version ?? 0) + 1 else { throw CocoaError(.fileWriteUnknown) }
        counter += 1
        items[name] = (version, data, counter)
    }

    func names() -> [String] { Array(items.keys) }

    /// Another device's write.
    func put(_ name: String, data: Data) {
        counter += 1
        items[name] = ((items[name]?.version ?? 0) + 1, data, counter)
    }

    func put(_ name: String, json: Any, deflated: Bool = false) {
        var data = (try? JSONSerialization.data(withJSONObject: json, options: .sortedKeys)) ?? Data()
        if deflated { data = (try? (data as NSData).compressed(using: .lzfse) as Data) ?? data }
        put(name, data: data)
    }

    func json(_ name: String, inflated: Bool = false) -> Any? {
        guard var data = items[name]?.data else { return nil }
        if inflated { data = (try? (data as NSData).decompressed(using: .lzfse) as Data) ?? data }
        return try? JSONSerialization.jsonObject(with: data)
    }
}
#endif
