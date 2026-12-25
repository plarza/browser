import BrowserCore
import Foundation

/// What the scripts stored with GM_setValue: every script's values in
/// memory, each as JSON, and kept as they change.
final class UserscriptValues {
    private var stored: [String: [String: String]] = [:]
    /// Keys changed since the last write, by script.
    private var unwritten: [String: Set<String>] = [:]
    private var pendingWrites: [String: Task<Void, Never>] = [:]
    /// Raised whenever a script's values change. A copy of a script starts
    /// with the values of the moment it was made, so a web view's copy is
    /// made again at its next load.
    private var revisions: [String: Int] = [:]

    func values(of id: String) -> [String: String] { stored[id] ?? [:] }
    func revision(of id: String) -> Int { revisions[id, default: 0] }

    /// One value set, or deleted with nil.
    func set(_ value: String?, for key: String, of id: String) {
        guard stored[id]?[key] != value else { return }
        stored[id, default: [:]][key] = value
        revisions[id, default: 0] += 1
        unwritten[id, default: []].insert(key)
        writeSoon(id)
    }

    /// All of a script's values at once, from a backup: written now.
    func replace(_ values: [String: String], of id: String) {
        unwritten[id, default: []].formUnion(Set(values.keys).union(self.values(of: id).keys))
        stored[id] = values
        revisions[id, default: 0] += 1
        write(id)
    }

    /// As the store has them, at launch or because another device changed
    /// some. What's changed here and not yet written stands.
    func take(_ values: [String: String], of id: String) {
        var values = values
        for key in unwritten[id] ?? [] { values[key] = stored[id]?[key] }
        guard values != self.values(of: id) else { return }
        stored[id] = values
        revisions[id, default: 0] += 1
    }

    /// The script has gone, and what it stored with it.
    func remove(_ id: String) {
        pendingWrites.removeValue(forKey: id)?.cancel()
        unwritten[id] = nil
        stored[id] = nil
    }

    /// Values still waiting to be written, written now.
    func flush() {
        for id in Array(pendingWrites.keys) { write(id) }
    }

    /// Values are written a moment after they settle: a script that sets
    /// one on every scroll doesn't write on every scroll.
    private func writeSoon(_ id: String) {
        pendingWrites[id]?.cancel()
        pendingWrites[id] = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            write(id)
        }
    }

    private func write(_ id: String) {
        pendingWrites.removeValue(forKey: id)?.cancel()
        guard let keys = unwritten.removeValue(forKey: id) else { return }
        let values = values(of: id)
        let set = keys.compactMap { key in values[key].map { Named(name: key, value: $0) } }
        let gone = keys.filter { values[$0] == nil }.sorted()
        Records.shared.write { try await $0.setScriptValues(script: id, set: set, gone: gone) }
    }
}
