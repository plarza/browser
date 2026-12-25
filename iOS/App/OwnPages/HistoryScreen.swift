import BrowserKit
import SwiftUI

/// about://history: every word searched across addresses and titles.
/// Entries go one at a time, or all at once.
struct HistoryScreen: View {
    let open: (URL) -> Void
    @State private var query = ""
    @State private var visits: [History.Visit] = []
    @State private var clearing = false

    var body: some View {
        List {
            // Another device's open tabs, while nothing is searched for.
            if query.isEmpty {
                ForEach(Records.shared.devices) { device in
                    Section(device.name) {
                        ForEach(Array(device.tabs.enumerated()), id: \.offset) { _, tab in
                            Button { open(tab.url) } label: {
                                Row(title: tab.title ?? Look.address(tab.url.absoluteString), url: tab.url.absoluteString)
                            }
                            .tint(.primary)
                        }
                    }
                }
            }
            ForEach(HistoryDay.days(of: visits)) { day in
                Section(day.name) {
                    ForEach(day.visits, id: \.url) { visit in
                        Button {
                            if let url = URL(string: visit.url) { open(url) }
                        } label: {
                            Row(title: visit.title.isEmpty ? Look.address(visit.url) : visit.title, url: visit.url, at: visit.last)
                        }
                        .tint(.primary)
                    }
                    .onDelete { rows in
                        let gone = Set(rows.map { day.visits[$0].url })
                        for url in gone { History.shared.remove(url) }
                        visits.removeAll { gone.contains($0.url) }
                    }
                }
            }
        }
        .overlay {
            if visits.isEmpty, query.isEmpty ? Records.shared.devices.isEmpty : true {
                if query.isEmpty {
                    ContentUnavailableView("No History", systemImage: "clock")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        // At the top: along the bottom, the bar would cover it.
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search History")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .toolbar {
            Button("Clear") { clearing = true }.disabled(visits.isEmpty && query.isEmpty)
        }
        .alert("Clear all history?", isPresented: $clearing) {
            Button("Clear History", role: .destructive) { History.shared.clear() }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: Search(query: query, version: History.shared.version)) {
            visits = History.shared.search(query)
        }
    }

    /// A page: its icon, title and address.
    private struct Row: View {
        let title: String
        let url: String
        var at: Date?

        var body: some View {
            HStack(spacing: 12) {
                SiteIcon(url: URL(string: url)).frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1)
                    Text(Look.address(url)).font(.footnote).foregroundStyle(.primary.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let at { Text(at, format: .dateTime.hour().minute()).font(.footnote).monospacedDigit().foregroundStyle(.primary.opacity(0.55)) }
            }
        }
    }

    /// What the list was looked up for: looked up again when either changes.
    private struct Search: Equatable {
        let query: String
        let version: Int
    }
}
