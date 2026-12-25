import AzaUI
import BrowserKit
import SwiftUI

/// Over the grid: its name, and the way to Settings.
struct GridTop: View {
    @Bindable var door: SettingsDoor
    unowned let screen: ScreenActions
    static let height: CGFloat = Space.x8 + 44 + Space.x8

    var body: some View {
        HStack {
            Text("Tabs").type(.title).dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityAddTraits(.isHeader)
            Spacer()
            ProfileButton { door.isOpen = true }
        }
        .padding(.horizontal, Measure.edge)
        .frame(maxHeight: .infinity, alignment: .center)
        .settings($door.isOpen) { BrowserSettings(path: $door.path, open: { [unowned screen] in screen.open($0) }) }
        .azaAccount()
    }
}
