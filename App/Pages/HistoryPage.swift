import BrowserKit
import SwiftUI

/// What about://history is showing: what was searched for, and the pages
/// History found, as far down as someone has scrolled.
@Observable
final class HistoryModel {
    static let shared = HistoryModel()
    var query = "" { didSet { if query != oldValue { limit = HistoryModel.page } } }
    private(set) var results: [History.Visit] = []
    private(set) var days: [HistoryDay] = []
    private var limit = HistoryModel.page
    private static let page = 512

    func refresh() {
        let found = History.shared.search(query, limit: limit)
        guard found != results else { return }
        results = found
        days = HistoryDay.days(of: found)
    }

    /// The last row came into sight: more, if there are any.
    func more() {
        guard results.count == limit else { return }
        limit += HistoryModel.page
        refresh()
    }
}

/// about://history: every word searched across addresses and titles, under
/// the days; entries removed one at a time, or all at once.
struct HistoryPage: View {
    let open: (URL) -> Void
    @Bindable private var model = HistoryModel.shared

    /// What the results were looked up for: they are looked up again when
    /// the search or History itself changes.
    private struct Lookup: Equatable {
        let query: String
        let version: Int
    }

    var body: some View {
        GeometryReader { geometry in
            let margin = InternalPages.margin(geometry.size.width)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    SearchField(text: $model.query, placeholder: "Search History") {
                        if let first = model.results.first, let url = URL(string: first.url) { open(url) }
                    }
                    .controlSize(.large)
                    Button("Clear History") {
                        Task {
                            guard await Dialogs.ask("Clear all history?", yes: "Clear History") else { return }
                            History.shared.clear()
                        }
                    }
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                }
                .padding(.horizontal, margin + 16)
                .padding(.vertical, 16)
                let devices = model.query.isEmpty ? Records.shared.devices : []
                if !model.results.isEmpty || !devices.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            // Another device's open tabs, while nothing is searched for.
                            ForEach(devices) { device in
                                Heading(device.name)
                                ForEach(Array(device.tabs.enumerated()), id: \.offset) { _, tab in
                                    Row(visit: History.Visit(url: tab.url.absoluteString, title: tab.title ?? ""), open: open, isVisit: false)
                                    Divider()
                                }
                            }
                            ForEach(model.days) { day in
                                Heading(day.name)
                                ForEach(day.visits, id: \.url) { visit in
                                    Row(visit: visit, open: open)
                                        .onAppear { if visit.url == model.results.last?.url { model.more() } }
                                    Divider()
                                }
                            }
                        }
                        .padding(.bottom, 24)
                    }
                    .contentMargins(.horizontal, margin + 16, for: .scrollContent)
                } else if model.query.isEmpty {
                    ContentUnavailableView("No History", systemImage: "clock")
                } else {
                    ContentUnavailableView("No Results", systemImage: "magnifyingglass")
                }
            }
        }
        .onChange(of: Lookup(query: model.query, version: History.shared.version), initial: true) { model.refresh() }
    }

    private struct Heading: View {
        let text: String
        init(_ text: String) { self.text = text }

        var body: some View {
            Text(text).font(.headline).padding(.top, 20).padding(.bottom, 6)
        }
    }

    /// One page: its icon, title and address, and when; while the pointer
    /// is over it Remove, in the time's place. Clicking opens it in this tab.
    private struct Row: View {
        let visit: History.Visit
        let open: (URL) -> Void
        var isVisit = true
        @State private var hovering = false

        var body: some View {
            let bare = History.bare(visit.url)
            HStack(spacing: 10) {
                SiteIcon(url: URL(string: visit.url))
                VStack(alignment: .leading, spacing: 1) {
                    Text(visit.title.isEmpty ? bare : visit.title).lineLimit(1)
                    Text(bare).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if isVisit {
                    ZStack(alignment: .trailing) {
                        Text(visit.last, format: .dateTime.hour().minute()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .opacity(hovering ? 0 : 1)
                        Button("Remove") { History.shared.remove(visit.url) }
                            .buttonBorderShape(.capsule)
                            .opacity(hovering ? 1 : 0)
                    }
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { if let url = URL(string: visit.url) { open(url) } }
        }
    }
}
