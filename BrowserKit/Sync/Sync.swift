import CryptoKit
import Foundation
import Observation

/// Where sync data is kept: the person's aza node through the app's aza
/// client, or a stand-in in the self-test. A write must be exactly one
/// version past the stored one, or it fails.
nonisolated public protocol SyncNode: Sendable {
    func readAll() async throws -> [SyncItem]
    func readChanges() async throws -> [SyncItem]
    func write(name: String, version: UInt64, data: Data) async throws
}

/// One item of Browser's aza sync data: its name, its version on the node, and its bytes.
nonisolated public struct SyncItem: Equatable, Sendable {
    public var name: String
    public var version: UInt64
    public var data: Data

    public init(name: String, version: UInt64, data: Data) {
        self.name = name
        self.version = version
        self.data = data
    }
}

/// Moves Browser's own data to and from the aza account, encrypted on the
/// person's node, so every device has it. Each part can be turned off in
/// Settings, on each device. Items:
///
/// | Name | Holds | Two devices' copies |
/// |---|---|---|
/// | `tabs/<device>` | One device's open tabs and its name | Each device's own; the others show in History |
/// | `history/<month>` | The pages last visited that month (UTC) | Every page, the larger of each count, visit and frecency |
/// | `history/picks` | What was typed before picking each page, and the sites gone to on purpose | Merged the same way |
/// | `history/removed` | Pages removed and when History was cleared | Every removal |
/// | `settings` | Settings, as JSON | Per setting, this device's if it changed it since the last sync |
/// | `settings/newtab-image` | The new tab picture someone chose, or nothing | This device's if it changed since the last sync |
/// | `userscripts/<id>` | A userscript and the values it stored, or nothing once removed | This device's if it changed since the last sync |
///
/// Downloads stay on the device they were saved to, and so do the jars
/// of whitelisted sites: WebKit has no way to move a site's storage.
@Observable
public final class Sync {
    public static let shared = Sync()

    /// The parts that can be turned off, on each device.
    public enum Part: String, Codable, CaseIterable, Sendable {
        case tabs, history, settings, userscripts
    }

    /// Another device's open tabs.
    public struct Device: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var tabs: [OtherTab]
        /// When it last wrote them.
        public var at: Date
    }

    public struct OtherTab: Codable, Equatable, Sendable {
        public var url: URL
        public var title: String?
    }

    /// What this device keeps about syncing: which parts are on, its own
    /// name among the devices, and each item's version and what it held
    /// when last read or written, in short.
    private struct State: Codable {
        var parts = Set(Part.allCases)
        var device = UUID().uuidString
        var identity: String?
        var versions: [String: UInt64] = [:]
        var synced: [String: String] = [:]
        var devices: [Device] = []

        init() {}

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            parts = try c.decodeIfPresent(Set<Part>.self, forKey: .parts) ?? Set(Part.allCases)
            device = try c.decodeIfPresent(String.self, forKey: .device) ?? UUID().uuidString
            identity = try c.decodeIfPresent(String.self, forKey: .identity)
            versions = try c.decodeIfPresent([String: UInt64].self, forKey: .versions) ?? [:]
            synced = try c.decodeIfPresent([String: String].self, forKey: .synced) ?? [:]
            devices = try c.decodeIfPresent([Device].self, forKey: .devices) ?? []
        }
    }

    private static let file = "sync.json"
    private var state: State
    private var running = false

    /// What this device is called among the others: set by the app.
    @ObservationIgnored public var deviceName = ""

    /// The other devices' open tabs, most recent first; a device not heard
    /// from in 30 days is left out.
    public var devices: [Device] {
        state.devices.filter { $0.id != state.device && $0.at.timeIntervalSinceNow > -30 * 86400 && !$0.tabs.isEmpty }
            .sorted { $0.at > $1.at }
    }

    private init() {
        state = Store.read(State.self, Self.file) ?? State()
    }

    public func isOn(_ part: Part) -> Bool { state.parts.contains(part) }

    public func set(_ part: Part, on: Bool) {
        if on { state.parts.insert(part) } else { state.parts.remove(part) }
        if part == .tabs, !on { state.devices = [] }
        save()
    }

    /// Signed out: what was synced is forgotten, so signing in again, to
    /// this account or another, starts afresh. The switches stay.
    public func forget() {
        let parts = state.parts, device = state.device
        state = State()
        state.parts = parts
        state.device = device
        save()
    }

    // MARK: Running

    /// Reads what changed on the node, takes it in, then writes what's new
    /// here. A write another device got to first is read and merged, then
    /// tried again. True when anything came in.
    @discardableResult
    public func run(_ node: SyncNode, identity: String) async throws -> Bool {
        guard !running else { return false }
        running = true
        defer { running = false }
        if state.identity != identity {
            forget()
            state.identity = identity
        }
        var changed = false
        var lastError: Error?
        for _ in 0 ..< 3 {
            let items = state.versions.isEmpty ? try await node.readAll() : try await node.readChanges()
            // Removals first, so another device's older copy of a removed page doesn't bring it back.
            for item in items.sorted(by: { ($0.name == "history/removed" ? 0 : 1) < ($1.name == "history/removed" ? 0 : 1) }) {
                if await take(item) { changed = true }
            }
            save()
            do {
                try await push(node)
                return changed
            } catch {
                lastError = error
            }
        }
        throw lastError!
    }

    // MARK: Reading

    private func take(_ item: SyncItem) async -> Bool {
        guard item.version > state.versions[item.name] ?? 0 else { return false }
        state.versions[item.name] = item.version
        let name = item.name, data = item.data
        switch name {
        case let name where name.hasPrefix("tabs/"):
            guard let device = try? Self.decoder.decode(Device.self, from: data), device.id != state.device else { return false }
            state.devices.removeAll { $0.id == device.id }
            guard isOn(.tabs) else { return false }
            state.devices.append(device)
            return true
        // Each merged in. What's synced is what's here only if here now holds
        // exactly what came: anything only this device had is written next.
        case "history/removed":
            guard isOn(.history), let removals = try? Self.decoder.decode(History.Removals.self, from: data) else { return false }
            await History.shared.merge(removals)
            let mine = History.shared.removals
            state.synced[name] = mine == removals ? Self.hash(mine) : nil
            return true
        case "history/picks":
            guard isOn(.history), let both = try? Self.decoder.decode(PicksAndOpenings.self, from: Self.inflate(data)) else { return false }
            await History.shared.merge(picks: both.picks, openings: both.openings)
            let mine = await picksAndOpenings()
            state.synced[name] = mine.value == both ? mine.hash : nil
            return true
        case let name where name.hasPrefix("history/"):
            guard isOn(.history), let visits = try? Self.decoder.decode([History.SyncedVisit].self, from: Self.inflate(data)) else { return false }
            let month = String(name.dropFirst(8))
            await History.shared.merge(visits: visits)
            let mine = await History.shared.visits(in: month)
            state.synced[name] = mine == visits ? await History.shared.monthStamps()[month] : nil
            return true
        case "settings":
            guard isOn(.settings) else { return false }
            return takeSettings(data)
        case "settings/newtab-image":
            guard isOn(.settings) else { return false }
            let mine = Self.newTabImage
            // Changed here since the last sync: this device's stands, and is written next.
            if state.synced[name] != nil, Self.hash(mine) != state.synced[name] { return false }
            if data.isEmpty {
                try? FileManager.default.removeItem(at: Settings.newTabImage)
            } else {
                try? data.write(to: Settings.newTabImage, options: Store.writing)
            }
            Preferences.shared.newTabImageChanged()
            state.synced[name] = Self.hash(data)
            return true
        case let name where name.hasPrefix("userscripts/"):
            guard isOn(.userscripts) else { return false }
            return takeUserscript(id: String(name.dropFirst(12)), data)
        default:
            return false
        }
    }

    /// Per setting: another device's, unless this one changed it since the last sync.
    private func takeSettings(_ data: Data) -> Bool {
        guard let remote = Self.fields(data) else { return false }
        let synced = state.synced["settings.fields"].flatMap { Self.fields(Data($0.utf8)) }
        var mine = Self.fields(Self.encode(Preferences.shared.settings)) ?? [:]
        var changed = false
        for (key, value) in remote where mine[key] != value {
            if let synced, mine[key] != synced[key] { continue }
            mine[key] = value
            changed = true
        }
        if changed, let merged = try? Self.decoder.decode(Settings.self, from: Self.join(mine)) {
            Preferences.shared.settings = merged
        }
        state.synced["settings.fields"] = String(decoding: Self.join(remote), as: UTF8.self)
        // A setting kept from here makes the settings differ from what came, so they're written next.
        let came = (try? Self.decoder.decode(Settings.self, from: data)).map { Self.hash(Self.encode($0)) }
        state.synced["settings"] = came
        return changed
    }

    private struct SyncedScript: Codable {
        var script: Userscript
        var values: [String: String]
    }

    /// Another device's script, or its removal: taken in unless this device changed it since the last sync.
    private func takeUserscript(id: String, _ data: Data) -> Bool {
        let name = "userscripts/\(id)"
        let mine = userscriptData(id)
        if state.synced[name] != nil, Self.hash(mine) != state.synced[name] { return false }
        let scripts = Userscripts.shared
        if data.isEmpty {
            if scripts.script(id) != nil { scripts.remove(id) }
        } else {
            guard let synced = try? Self.decoder.decode(SyncedScript.self, from: data) else { return false }
            scripts.put(synced.script)
            scripts.setValues(synced.values, of: id)
        }
        state.synced[name] = Self.hash(userscriptData(id))
        return true
    }

    // MARK: Writing

    private func push(_ node: SyncNode) async throws {
        if isOn(.tabs) {
            let tabs = (Session.last?.tabs ?? []).map { OtherTab(url: $0.url, title: $0.title) }
            let name = "tabs/\(state.device)"
            let content = Self.encode(tabs) + Data(deviceName.utf8)
            if state.synced[name] != Self.hash(content) {
                try await write(node, name, Self.encode(Device(id: state.device, name: deviceName, tabs: tabs, at: Date())), synced: Self.hash(content))
            }
        }
        if isOn(.history) {
            let removals = History.shared.removals
            if removals != History.Removals(), state.synced["history/removed"] != Self.hash(removals) {
                try await write(node, "history/removed", Self.encode(removals), synced: Self.hash(removals))
            }
            // Newest first: this month's pages matter more than last year's.
            for (month, stamp) in await History.shared.monthStamps().sorted(by: { $0.key > $1.key }) where state.synced["history/\(month)"] != stamp {
                let visits = await History.shared.visits(in: month)
                try await write(node, "history/\(month)", Self.deflate(Self.encode(visits)), synced: stamp)
            }
            let both = await picksAndOpenings()
            if !both.value.picks.isEmpty || !both.value.openings.isEmpty, state.synced["history/picks"] != both.hash {
                try await write(node, "history/picks", Self.deflate(Self.encode(both.value)), synced: both.hash)
            }
        }
        if isOn(.settings) {
            let settings = Self.encode(Preferences.shared.settings)
            if state.synced["settings"] != Self.hash(settings) {
                try await write(node, "settings", settings, synced: Self.hash(settings))
                state.synced["settings.fields"] = String(decoding: Self.join(Self.fields(settings) ?? [:]), as: UTF8.self)
                save()
            }
            let image = Self.newTabImage
            let name = "settings/newtab-image"
            if state.synced[name] != Self.hash(image), !(image.isEmpty && state.synced[name] == nil) {
                try await write(node, name, image, synced: Self.hash(image))
            }
        }
        if isOn(.userscripts) {
            let ids = Set(Userscripts.shared.scripts.map(\.id))
                .union(state.synced.keys.filter { $0.hasPrefix("userscripts/") }.map { String($0.dropFirst(12)) })
            for id in ids.sorted() {
                let name = "userscripts/\(id)", data = userscriptData(id)
                // Gone here and never synced, or its removal already written: nothing to say.
                if data.isEmpty, state.synced[name] == nil { continue }
                if state.synced[name] != Self.hash(data) { try await write(node, name, data, synced: Self.hash(data)) }
            }
        }
    }

    private func write(_ node: SyncNode, _ name: String, _ data: Data, synced: String) async throws {
        let version = (state.versions[name] ?? 0) + 1
        try await node.write(name: name, version: version, data: data)
        state.versions[name] = version
        state.synced[name] = synced
        save()
    }

    // MARK: Parts as bytes

    private struct PicksAndOpenings: Codable, Equatable {
        var picks: [History.SyncedPick]
        var openings: [History.SyncedOpening]
    }

    private func picksAndOpenings() async -> (value: PicksAndOpenings, hash: String) {
        let both = await History.shared.picksAndOpenings()
        let value = PicksAndOpenings(picks: both.picks, openings: both.openings)
        return (value, Self.hash(value))
    }

    /// A script and its values; nothing once it's removed.
    private func userscriptData(_ id: String) -> Data {
        guard let script = Userscripts.shared.script(id) else { return Data() }
        return Self.encode(SyncedScript(script: script, values: Userscripts.shared.values(of: id)))
    }

    private static var newTabImage: Data {
        (try? Data(contentsOf: Settings.newTabImage)) ?? Data()
    }

    private func save() { Store.write(state, Self.file) }

    private static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(value)) ?? Data()
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static func hash(_ value: some Encodable) -> String { hash(encode(value)) }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Each top-level key's value, as JSON text.
    private static func fields(_ data: Data) -> [String: String]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object.compactMapValues { value in
            (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    private static func join(_ fields: [String: String]) -> Data {
        let object = fields.compactMapValues { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) }
        return (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()
    }

    private static func deflate(_ data: Data) -> Data {
        (try? (data as NSData).compressed(using: .lzfse) as Data) ?? data
    }

    private static func inflate(_ data: Data) -> Data {
        (try? (data as NSData).decompressed(using: .lzfse) as Data) ?? data
    }
}
