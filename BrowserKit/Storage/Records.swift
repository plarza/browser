import AzaKit
import AzaSync
import BrowserCore
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// Everything Browser remembers, in one store on this device: History, settings, userscripts, the
/// open tabs and the list of downloads. Signed in with aza, all but the downloads and this
/// device's own tabs are the same on every device, encrypted on the person's node; each part can
/// be kept off that on each device.
///
/// It's opened as the app starts, beside everything else that has to happen then, and what the
/// first window needs is read in one go (`first`). Writes go in order, one after another, off the
/// main thread.
@Observable
public final class Records {
    public static let shared = Records()

    /// The parts that can be turned off, on each device.
    public enum Part: String, CaseIterable, Sendable {
        case tabs, history, settings, userscripts

        nonisolated var core: BrowserCore.Part {
            switch self {
            case .tabs: .tabs
            case .history: .history
            case .settings: .settings
            case .userscripts: .userscripts
            }
        }
    }

    /// Another device's open tabs.
    public struct Device: Equatable, Identifiable, Sendable {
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

    /// What the first window needs.
    nonisolated struct First: Sendable {
        var settings: [Named] = []
        var newTabImage: String?
        var tabs: String?
        var device: String?
        var downloads: [BrowserCore.Download] = []
        var scripts: [(script: Script, values: [Named])] = []
        /// All of it could be read, and nothing was damaged.
        var isWhole = false
    }

    @ObservationIgnored nonisolated let core: BrowserRecords
    /// The same, for what asks off the main actor.
    nonisolated static let sharedCore = BrowserRecords.open(folder: Store.directory.path)
    /// The other devices, the last one used first; one not heard from in 30 days is left out.
    public private(set) var devices: [Device] = []
    /// The engine that keeps the account's records the same everywhere, for its status.
    public private(set) var sync: AzaSync
    /// What went wrong with writing here, such as a full disk; nil once a write works again.
    public private(set) var problem: String?
    /// Bumped when a part is turned on or off.
    private var parts = 0

    /// What this device is called among the others: set by the app.
    @ObservationIgnored public var deviceName = ""
    /// Its ID among them.
    @ObservationIgnored private(set) var device = ""

    @ObservationIgnored private let opening: Opening
    @ObservationIgnored private let line: AsyncStream<@Sendable () async throws -> Void>.Continuation
    @ObservationIgnored private var showing: Task<Void, Never>?
    @ObservationIgnored private var account: AzaClient?
    @ObservationIgnored private var connecting: Task<Void, Never>?

    /// The first reading, waited for by whoever needs it first.
    private nonisolated final class Opening: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var first = First()

        func finish(_ first: First) {
            self.first = first
            done.signal()
        }

        func wait() -> First {
            done.wait()
            done.signal()
            return first
        }
    }

    private init() {
        #if os(iOS)
        // Out of reach while the phone is locked, but for what is open already.
        try? FileManager.default.createDirectory(at: Store.directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: Store.directory.path)
        #endif
        let core = Records.sharedCore, opening = Opening()
        self.core = core
        self.opening = opening
        sync = AzaSync(core: core.sync())
        let (writes, line) = AsyncStream<@Sendable () async throws -> Void>.makeStream()
        self.line = line
        let lastSynced = Records.lastSynced
        Task.detached(priority: .userInitiated) {
            var first = First()
            do {
                try await core.start(lastSynced: lastSynced)
                first.settings = try await core.settings()
                first.newTabImage = try await core.newTabImage()
                first.tabs = try await core.here(key: "tabs")
                first.device = try await core.here(key: "device")
                first.downloads = try await core.downloads()
                for script in try await core.scripts() {
                    first.scripts.append((script, try await core.scriptValues(script: script.id)))
                }
                if first.device == nil {
                    let device = UUID().uuidString
                    core.setHere(key: "device", value: device)
                    first.device = device
                }
                first.isWhole = !core.wasDamaged()
            } catch {
                NSLog("Browser: its records can't be read (\(error))")
            }
            opening.finish(first)
            // After that window's reading, so nothing holds it up.
            try? await core.loadHistory(lastSynced: lastSynced)
            for await write in writes {
                // One that can't be written, as on a full disk, holds up those
                // after it until it can: nothing is lost, and nothing is said
                // to be kept that isn't.
                var wait = 1.0
                while true {
                    do {
                        try await write()
                        await Records.shared.wrote(nil)
                        break
                    } catch {
                        await Records.shared.wrote(error.localizedDescription)
                        guard case RecordsError.Later = error else { break }
                        try? await Task.sleep(for: .seconds(wait))
                        wait = min(wait * 2, 64)
                    }
                }
            }
        }
    }

    /// When a version before this one last reached the account, in milliseconds since 1970.
    private static let lastSynced: Int64 = {
        let date = UserDefaults.standard.object(forKey: "lastSynced") as? Date
        return date.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
    }()

    /// Starts opening the store. The first thing the app does.
    public static func open() { _ = shared }

    /// What the first window needs, waited for if it isn't read yet.
    @ObservationIgnored lazy var first: First = {
        let first = opening.wait()
        device = first.device ?? UUID().uuidString
        return first
    }()

    #if DEBUG
    /// What's in the store for this device alone, for the self-test.
    public func kept(_ key: String) async -> String? { try? await core.here(key: key) }

    /// Waits for every write so far, for the self-test.
    public func settled() async {
        await withCheckedContinuation { done in write { _ in done.resume() } }
    }

    /// Writes as another device's changes arrive: past everything that
    /// watches for its own.
    public func elsewhere(setting name: String, to json: String) { write { try await $0.setSettings(changed: [Named(name: name, value: json)]) } }
    public func elsewhere(tabs: String, of name: String) {
        write { try await $0.showTabs(me: BrowserCore.Device(id: "self-test", name: name, tabs: tabs, at: Int64(Date().timeIntervalSince1970 * 1000))) }
    }
    public func elsewhere(removing script: String) { write { try await $0.removeScript(id: script) } }
    public func elsewhere(value: String, for key: String, of script: String) {
        write { try await $0.setScriptValues(script: script, set: [Named(name: key, value: value)], gone: []) }
    }
    #endif

    // MARK: Writing

    /// After every write before it.
    nonisolated func write(_ write: @escaping @Sendable (BrowserRecords) async throws -> Void) {
        let core = core
        line.yield { try await write(core) }
    }

    /// Waits until everything written so far is in the store: only for an app about to quit, and
    /// two seconds at most.
    public func flush() {
        let done = DispatchSemaphore(value: 0)
        line.yield { done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    private func wrote(_ problem: String?) {
        if self.problem != problem { self.problem = problem }
    }

    // MARK: Parts

    public func isOn(_ part: Part) -> Bool {
        _ = parts
        return core.isOn(part: part.core)
    }

    public func set(_ part: Part, on: Bool) {
        let me = device
        write { [weak self] core in
            try await core.turn(part: part.core, on: on, me: me)
            await self?.turned(part)
        }
    }

    private func turned(_ part: Part) {
        parts += 1
        changed([part])
        if part == .tabs { showTabs() }
    }

    // MARK: Other devices

    /// Follows what other devices change, from launch on.
    public func follow() {
        let changes = core.changes()
        Task { [weak self] in
            // The first answer is what's there already.
            while let parts = await changes.next() {
                self?.changed(parts.map { part in
                    switch part {
                    case .tabs: .tabs
                    case .history: .history
                    case .settings: .settings
                    case .userscripts: .userscripts
                    }
                })
            }
        }
        History.shared.follow()
    }

    private func changed(_ parts: [Part]) {
        for part in Set(parts) {
            switch part {
            case .tabs: readDevices()
            case .settings: Preferences.shared.readAgain()
            case .userscripts: Userscripts.shared.readAgain()
            case .history: break
            }
        }
    }

    private func readDevices() {
        write { [weak self] core in
            let decoder = JSONDecoder()
            let found = try await core.devices().map { device in
                Device(id: device.id, name: device.name, tabs: (try? decoder.decode([OtherTab].self, from: Data(device.tabs.utf8))) ?? [],
                       at: Date(timeIntervalSince1970: Double(device.at) / 1000))
            }
            await self?.show(found)
        }
    }

    private func show(_ found: [Device]) {
        let others = found.filter { $0.id != device && $0.at.timeIntervalSinceNow > -30 * 86400 && !$0.tabs.isEmpty }
        if others != devices { devices = others }
    }

    /// This device's open tabs, for the others: once they've held still for a moment.
    func showTabs() {
        guard account != nil else { return }
        showing?.cancel()
        showing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.showTabsNow() }
        }
    }

    private func showTabsNow() {
        let tabs = (Session.last?.tabs ?? []).map { OtherTab(url: $0.url, title: $0.title) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let json = try? encoder.encode(tabs) else { return }
        let me = BrowserCore.Device(id: device, name: deviceName, tabs: String(decoding: json, as: UTF8.self), at: Int64(Date().timeIntervalSince1970 * 1000))
        write { try await $0.showTabs(me: me) }
    }

    // MARK: The account

    /// Whoever is signed in, or nobody. Signed out, everything stays here.
    public func connect(_ client: AzaClient?) {
        guard client !== account else { return }
        account = client
        connecting?.cancel()
        guard let client else { return sync.disconnect() }
        connecting = Task { [weak self] in
            // An identity that can't be read yet, as on a locked phone, is asked for again.
            var identity = await client.identity()
            while identity == nil, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                identity = await client.identity()
            }
            guard let self, let identity, !Task.isCancelled else { return }
            do {
                if try await core.belongTo(identity: identity) {
                    sync = AzaSync(core: core.sync())
                    follow()
                }
                guard account === client else { return }
                try await sync.connect(client)
                showTabs()
            } catch {
                problem = error.localizedDescription
                // Tried again when the app next comes forward.
                account = nil
            }
        }
    }

    /// What Settings says of syncing when it isn't well.
    public var trouble: String? {
        if let problem { return problem }
        switch sync.status.state {
        case .full: return "Your aza account is full."
        case .needsUpdate: return "Update Browser to go on syncing."
        case .signedOut: return "Browser was signed out of your aza account."
        case .offline, .syncing, .idle: return nil
        }
    }

    /// How it stands with the account, for Settings.
    public enum Standing: Equatable, Sendable { case well(Date?), syncing, offline, full, problem(String) }

    public var standing: Standing {
        if let problem { return .problem(problem) }
        return switch sync.status.state {
        case .idle: .well(lastSynced)
        case .syncing: .syncing
        case .offline: .offline
        case .full: .full
        case .needsUpdate, .signedOut: .problem(trouble ?? "")
        }
    }

    public var lastSynced: Date? { sync.status.last.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
}

extension AzaClient: @retroactive SyncAccount {}

nonisolated extension JSONEncoder {
    /// The same value is always the same text.
    static let stable: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}
