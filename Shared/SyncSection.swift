import AzaUI
import BrowserKit
import SwiftUI

/// Settings' first section: the aza account, and what this device syncs with it.
struct SyncSection: View {
    @Environment(Account.self) private var account

    var body: some View {
        Section("Sync") {
            AccountRow()
            if account.client != nil {
                ForEach(Sync.Part.allCases, id: \.self) { part in
                    Toggle(part.label, isOn: Binding(get: { Sync.shared.isOn(part) }, set: { on in
                        Sync.shared.set(part, on: on)
                        AccountSync.shared.run()
                    }))
                }
            }
        }
    }
}

extension Sync.Part {
    var label: String {
        switch self {
        case .tabs: "Tabs"
        case .history: "History"
        case .settings: "Settings"
        case .userscripts: "Userscripts"
        }
    }
}

extension View {
    /// The aza account for whatever shows Settings: signing in is only ever from there.
    func azaAccount() -> some View {
        azaUI(name: "Browser", icon: "B", appearance: nil, appID: AccountSync.appID, scopes: AccountSync.scopes, asksAtLaunch: false)
    }
}
