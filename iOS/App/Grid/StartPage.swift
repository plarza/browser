import AzaUI
import BrowserKit
import SwiftUI

/// Nothing open: the sites he is likeliest to go to, over the bar and under the thumb.
struct StartPage: View {
    let browser: Browser
    let go: (String) -> Void
    @State private var isEmpty = false

    var body: some View {
        ZStack(alignment: .bottom) {
            if isEmpty {
                Text("No Tabs").type(.heading).foregroundStyle(Color.quiet).frame(maxHeight: .infinity)
            }
            StartSites(round: browser.tabs.isEmpty, columns: 4, isEmpty: { isEmpty = $0 }, go: go)
                .padding(.horizontal, 16)
                .padding(.bottom, Look.barHeight + 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}
