import BrowserCore
import Foundation

/// An installed userscript: its source as written, and what it fetched
/// when it was installed (@require and @resource), so it runs without
/// asking the network for anything.
nonisolated public struct Userscript: Identifiable, Equatable, Sendable {
    public let id: String
    public var source: String { didSet { meta = UserscriptMeta.parse(source) ?? UserscriptMeta() } }
    /// Read out of the source once: it's asked for at every navigation.
    public private(set) var meta: UserscriptMeta
    public var enabled = true
    /// Where it was installed from; updates come from its @updateURL,
    /// @downloadURL, or here.
    public var installURL: String?
    /// Changed here since it was installed: updates leave it alone.
    public var edited = false
    /// @require URL to its text.
    public var requires: [String: String] = [:]
    /// @resource name to what it holds.
    public var resources: [String: Resource] = [:]
    public var installed = Date()
    public var updated = Date()

    public struct Resource: Codable, Equatable, Sendable {
        var url: String
        var mime: String
        /// Base64.
        var data: String
    }

    public var name: String { meta.name.isEmpty ? "Untitled" : meta.name }

    init(id: String, source: String) {
        self.id = id
        self.source = source
        meta = UserscriptMeta.parse(source) ?? UserscriptMeta()
    }

    /// A script that has never been kept, with an id of its own.
    static func new(_ source: String) -> Userscript {
        Userscript(id: UUID().uuidString.lowercased(), source: source)
    }
}

// MARK: As its record has it

nonisolated extension Userscript {
    init(_ record: Script) {
        self.init(id: record.id, source: record.files.first { $0.kind == "source" }?.text ?? "")
        enabled = record.enabled
        installURL = record.installUrl
        edited = record.edited
        installed = Date(timeIntervalSince1970: Double(record.installed) / 1000)
        updated = Date(timeIntervalSince1970: Double(record.updated) / 1000)
        for file in record.files {
            switch file.kind {
            case "require": requires[file.name] = file.text
            case "resource": resources[file.name] = try? JSONDecoder().decode(Resource.self, from: Data(file.text.utf8))
            default: break
            }
        }
    }

    var record: Script {
        var files = [ScriptFile(kind: "source", name: "", text: source)]
        files += requires.map { ScriptFile(kind: "require", name: $0.key, text: $0.value) }
        files += resources.compactMap { name, resource in
            (try? JSONEncoder.stable.encode(resource)).map { ScriptFile(kind: "resource", name: name, text: String(decoding: $0, as: UTF8.self)) }
        }
        let ms = { (date: Date) in Int64((date.timeIntervalSince1970 * 1000).rounded()) }
        return Script(id: id, enabled: enabled, installUrl: installURL, edited: edited, installed: ms(installed), updated: ms(updated), files: files)
    }
}

public struct UserscriptError: LocalizedError {
    public let errorDescription: String?
}

extension UserscriptError {
    init(_ text: String) { errorDescription = text }
}
