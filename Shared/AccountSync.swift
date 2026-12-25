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

/// Hands Browser's records to whoever is signed in with aza. From there
/// they keep themselves the same on every device, and nothing here runs in
/// between: no timer, one quiet connection.
final class AccountSync {
    static let shared = AccountSync()
    /// Sign-in, and reading and writing Browser's own records.
    static let app = AzaApp(name: "Browser", appID: "browser.aza.network", scopes: ["sign-in", "read", "write"])

    private var following: Observer?
    private var ready: Task<Void, Never>?

    /// Once, at launch: before the aza app's answer can come in.
    func start() {
        guard following == nil else { return }
        ready = Task { await Account.shared.configure(Self.app) }
        #if os(iOS)
        Records.shared.deviceName = UIDevice.current.name
        #else
        // The computer name as Sharing sets it; Host.current() would look it up on the network.
        Records.shared.deviceName = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        #endif
        Records.shared.follow()
        following = Observer { Records.shared.connect(Account.shared.client) }
    }

    /// The aza app's answer to signing in, https://browser.aza.network/aza#aza=…: taken here. Any other link is a page's.
    func take(_ link: URL) -> Bool {
        guard link.scheme == "https", link.host() == Self.app.appID, link.path() == "/aza", link.fragment()?.hasPrefix("aza=") == true else { return false }
        Task {
            await ready?.value
            _ = await Account.shared.receive(link)
        }
        return true
    }

    /// The app came forward: a connection that failed is tried again.
    func resume() {
        if following != nil { Records.shared.connect(Account.shared.client) }
    }
}
