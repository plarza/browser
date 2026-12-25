import AzaUI
import BrowserKit
import SwiftUI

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

extension Records.Part {
    var symbol: String {
        switch self {
        case .tabs: "square.on.square"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        case .userscripts: "curlybraces"
        }
    }
}

extension View {
    /// The aza account for whatever shows Settings: signing in is only ever from there.
    func azaAccount() -> some View {
        azaUI(AccountSync.app, accent: "0A84FF", icon: "B", asksAtLaunch: false)
    }
}
