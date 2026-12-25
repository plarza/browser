import AzaUI
import BrowserKit
import SwiftUI

/// Settings' first section: the aza account, and what this device syncs with it.
struct SyncSection: View {
    @Environment(Account.self) private var account

    var body: some View {
        Section("Sync") {
            AccountRow()
                #if os(iOS)
                // It's a card of its own.
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                #endif
            if account.client != nil {
                ForEach(Records.Part.allCases, id: \.self) { part in
                    Toggle(part.label, isOn: Binding(get: { Records.shared.isOn(part) }, set: { Records.shared.set(part, on: $0) }))
                }
            }
            if let trouble = Records.shared.trouble {
                Label(trouble, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
        }
    }
}

extension Records.Part {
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
        azaUI(AccountSync.app, accent: "0A84FF", icon: "B", asksAtLaunch: false)
    }
}
