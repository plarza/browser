import AzaKit
import AzaUI
import BrowserKit
import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
import SystemConfiguration
#endif

/// Runs `Sync` with the signed-in aza account: at launch, when the account
/// signs in, whenever the app comes to the front or leaves it, and every
/// five minutes while it runs. Signing out forgets what was synced.
@Observable
final class AccountSync {
    static let shared = AccountSync()
    static let appID = "browser.aza.network"
    /// Sign-in, and reading and writing Browser's sync data.
    static let scopes = ["sign-in", "read", "write"]

    /// When everything last reached the account, and what went wrong if the last try didn't.
    private(set) var lastSynced: Date? = UserDefaults.standard.object(forKey: "lastSynced") as? Date
    private(set) var problem: String?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var running = false

    /// Once, at launch: before the aza app's answer can come in.
    func start() {
        guard !started else { return }
        started = true
        Account.shared.configure(appID: Self.appID, scopes: Self.scopes)
        #if os(iOS)
        Sync.shared.deviceName = UIDevice.current.name
        #else
        // The computer name as Sharing sets it; Host.current() would look it up on the network.
        Sync.shared.deviceName = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        #endif
        watchAccount()
        Task {
            while true {
                run()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    private func watchAccount() {
        withObservationTracking { _ = Account.shared.client } onChange: {
            Task { @MainActor in
                if Account.shared.client == nil { Sync.shared.forget() }
                self.run()
                self.watchAccount()
            }
        }
    }

    /// Syncs now, or straight after the sync already running.
    func run() {
        guard started else { return }
        if running {
            again = true
            return
        }
        running = true
        #if os(iOS)
        // Leaving the app: iOS gives it a little longer to finish writing.
        var background = UIBackgroundTaskIdentifier.invalid
        let end = { if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid } }
        #endif
        let work = Task {
            repeat {
                again = false
                await once()
            } while again && !Task.isCancelled
            running = false
            #if os(iOS)
            end()
            #endif
        }
        #if os(iOS)
        background = UIApplication.shared.beginBackgroundTask(withName: "sync") {
            work.cancel()
            end()
        }
        #else
        _ = work
        #endif
    }

    private func once() async {
        guard let client = Account.shared.client, let identity = await client.identity() else {
            problem = nil
            return
        }
        do {
            try await Sync.shared.run(Node(client: client), identity: identity)
            lastSynced = .now
            UserDefaults.standard.set(lastSynced, forKey: "lastSynced")
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    nonisolated private struct Node: SyncNode {
        let client: AzaClient

        func readAll() async throws -> [BrowserKit.SyncItem] { try await client.readAll().map(Self.item) }
        func readChanges() async throws -> [BrowserKit.SyncItem] { try await client.readChanges().map(Self.item) }
        func write(name: String, version: UInt64, data: Data) async throws {
            try await client.write(name: name, version: version, data: data)
        }

        private static func item(_ i: AzaKit.SyncItem) -> BrowserKit.SyncItem {
            BrowserKit.SyncItem(name: i.name, version: i.version, data: i.data)
        }
    }
}
