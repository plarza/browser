import AzaList
import BrowserKit
import CoreText
import SwiftUI

/// about://history's rows: another device's open tabs, then every page there is, under the days. Five years of them are
/// here from the first frame; what a row says is asked for as it's about to be seen, off the main thread.
nonisolated enum HistoryRow: Identifiable, Equatable, Sendable {
    case device(String, name: String)
    case tab(String, title: String, url: URL)
    case day(Date)
    case page(History.Entry, hovered: Bool = false)

    enum ID: Hashable, Sendable { case device(String), tab(String), day(Date), page(UInt32) }

    var id: ID {
        switch self {
        case .device(let id, _): .device(id)
        case .tab(let id, _, _): .tab(id)
        case .day(let day): .day(day)
        case .page(let entry, _): .page(entry.id)
        }
    }

    var isHeader: Bool {
        switch self {
        case .device, .day: true
        case .tab, .page: false
        }
    }

    /// Its address, if it goes anywhere.
    var url: String? {
        switch self {
        case .tab(_, _, let url): url.absoluteString
        case .page(let entry, _): History.page(entry.id)?.url
        case .device, .day: nil
        }
    }
}

/// What about://history shows, and what was searched for.
@Observable
final class HistoryModel {
    static let shared = HistoryModel()
    var query = "" { didSet { if query != oldValue { refresh(anew: true) } } }
    /// How many pages the search found.
    private(set) var count = 0
    private(set) var isEmpty = true
    @ObservationIgnored let list = ListModel<HistoryRow>(estimate: 60)
    @ObservationIgnored private var following: Observer?
    @ObservationIgnored private var hovered: UInt32?

    /// Kept up while it's on screen, and right the moment it comes.
    func follow() {
        following = Observer { [weak self] in
            _ = (History.shared.version, Records.shared.devices)
            self?.refresh(anew: false)
        }
    }

    func unfollow() { following = nil }

    /// `anew`: another search, seen from its top.
    private func refresh(anew: Bool) {
        let pages = History.shared.listing(query)
        var rows: [HistoryRow] = []
        rows.reserveCapacity(pages.count + pages.count / 32 + 64)
        // Another device's open tabs, while nothing is searched for.
        if query.isEmpty {
            for device in Records.shared.devices {
                rows.append(.device("\(device.id)", name: device.name))
                for (n, tab) in device.tabs.enumerated() { rows.append(.tab("\(device.id) \(n)", title: tab.title ?? "", url: tab.url)) }
            }
        }
        // The calendar is asked once a day, not once a page.
        var from = Double.infinity
        for page in pages {
            if page.last < from {
                let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: page.last))
                from = day.timeIntervalSince1970
                rows.append(.day(day))
            }
            rows.append(.page(page, hovered: page.id == hovered))
        }
        if anew {
            list.apply([.reset(rows)])
            list.scroll(to: .start, animated: false)
        } else {
            list.set(rows, animated: list.count > 0)
        }
        if count != pages.count { count = pages.count }
        if isEmpty != rows.isEmpty { isEmpty = rows.isEmpty }
    }

    /// The first page found: what Return in the search field opens.
    var first: History.Visit? {
        for n in 0 ..< min(list.count, 256) {
            if case .page(let entry, _) = list[n] { return History.page(entry.id) }
        }
        return nil
    }

    /// The pointer is over another row, which shows its Remove.
    func hover(_ id: HistoryRow.ID?) {
        var over: UInt32?
        if case .page(let place) = id { over = place }
        guard over != hovered else { return }
        let left = hovered
        hovered = over
        for place in [left, over].compactMap(\.self) {
            if case .page(let entry, _) = list.row(.page(place)) { list.update(.page(entry, hovered: place == over)) }
        }
    }

    func remove(_ row: HistoryRow) {
        if case .page = row, let url = row.url { History.shared.remove(url) }
    }
}

/// How the rows look: the fonts at the size they're read at, the colours as they are in this light, all resolved, since
/// the rows are drawn off the main thread.
nonisolated struct HistoryLook: Hashable, @unchecked Sendable {
    var title: AzaList.TextStyle, detail: AzaList.TextStyle, header: AzaList.TextStyle, button: AzaList.TextStyle
    var icon: CGFloat, margin: CGFloat, gap: CGFloat, padding: CGFloat
    var empty: CGColor, fill: CGColor
    /// Its rows say another thing on another day: "Today" is yesterday by then.
    var today = Calendar.current.startOfDay(for: .now)

    @Sendable static func layout(_ row: HistoryRow, _ look: HistoryLook, _ traits: RowTraits) -> RowLayout {
        let made = switch row {
        case .device(_, let name): look.heading(name, traits)
        case .day(let day): look.heading(look.name(of: day), traits)
        case .tab(_, let title, let url): look.page(url: url.absoluteString, title: title, at: nil, hovered: false, traits)
        case .page(let entry, let hovered):
            if let page = History.page(entry.id) {
                look.page(url: page.url, title: page.title, at: Date(timeIntervalSince1970: entry.last), hovered: hovered, traits)
            } else {
                // Removed a moment ago; the list hears of it next.
                RowLayout(height: look.height)
            }
        }
        return traits.rightToLeft ? made.mirrored(width: traits.width) : made
    }

    private nonisolated var height: CGFloat { ceil(padding * 2 + line(title) + 2 + line(detail)) }

    private nonisolated func line(_ style: AzaList.TextStyle) -> CGFloat {
        CTFontGetAscent(style.font) + CTFontGetDescent(style.font) + CTFontGetLeading(style.font)
    }

    private nonisolated func heading(_ name: String, _ traits: RowTraits) -> RowLayout {
        let text = TextLayout(RichText(name), style: header, width: traits.width - margin * 2, lines: 1)
        return RowLayout(height: ceil(text.size.height) + 26, parts: [.text(text, at: CGPoint(x: margin, y: 19))], spoken: .init(name, header: true))
    }

    /// A page: its icon, title and address, and when; while the pointer is over it Remove, in the time's place.
    private nonisolated func page(url: String, title name: String, at: Date?, hovered: Bool, _ traits: RowTraits) -> RowLayout {
        let bare = History.bare(url), when = at?.formatted(date: .omitted, time: .shortened)
        var parts: [RowLayout.Part] = [], right = traits.width - margin
        let box = CGRect(x: margin, y: (height - icon) / 2, width: icon, height: icon)
        parts.append(.image(URL(string: url)?.host()?.lowercased() ?? "", box, radius: icon * 0.18, placeholder: empty))
        if hovered {
            let text = TextLayout(RichText("Remove"), style: button, width: 200, lines: 1)
            let frame = CGRect(x: right - text.size.width - 20, y: (height - 24) / 2, width: text.size.width + 20, height: 24)
            parts += [.box(frame, corners: .init(12), fill: fill), .text(text, at: CGPoint(x: frame.minX + 10, y: frame.midY - text.size.height / 2)),
                      .button("remove", frame, label: "Remove")]
            right = frame.minX - gap
        } else if let when {
            let text = TextLayout(RichText(when), style: detail, width: 200, lines: 1)
            parts.append(.text(text, at: CGPoint(x: right - text.size.width, y: (height - text.size.height) / 2)))
            right -= text.size.width + gap
        }
        let left = box.maxX + gap, shown = name.isEmpty ? bare : name
        parts.append(.text(TextLayout(RichText(shown), style: title, width: right - left, lines: 1), at: CGPoint(x: left, y: padding)))
        parts.append(.text(TextLayout(RichText(bare), style: detail, width: right - left, lines: 1), at: CGPoint(x: left, y: padding + line(title) + 2)))
        return RowLayout(height: height, parts: parts, spoken: .init(shown, value: [bare, when].compactMap(\.self).joined(separator: ", ")))
    }

    private nonisolated func name(of day: Date) -> String {
        let calendar = Calendar.current
        if day == today { return "Today" }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        let sameYear = calendar.isDate(day, equalTo: today, toGranularity: .year)
        return day.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
    }
}

extension ListImages {
    /// Sites' icons, by host, from this device only: scrolling through five years asks no site for anything.
    static let icons = ListImages(cached: { host, _ in icon(host) }, load: { host, _ in icon(host) })

    private static func icon(_ host: String) -> Any? {
        guard !host.isEmpty, let icon = URL(string: "https://\(host)/").flatMap({ Favicons.shared.icon(for: $0) }) else { return nil }
        #if os(macOS)
        return icon.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return icon.cgImage
        #endif
    }
}
