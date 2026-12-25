import BrowserKit
import Observation
import UIKit

/// Pictures of pages, for the grid, the stack and swipes: each tab's
/// current page, and the last few others of its back and forward list.
/// Those are in memory; each tab's last one is on disk too (`PictureFiles`),
/// so a tab always has a picture to show. A closed tab's go with it.
@Observable
final class Pictures {
    /// A place in a tab's back and forward list.
    private struct Place: Hashable {
        let tab: UUID
        let index: Int
    }

    private var kept: [Place: (address: URL, image: UIImage)] = [:]
    /// Oldest first.
    @ObservationIgnored private var order: [Place] = []
    /// How many are kept besides each tab's current page.
    private static let others = 12

    /// Each tab's last picture, whatever page it was of.
    private var last: [UUID: UIImage] = [:]
    /// The tabs those are of, the one asked for longest ago first.
    @ObservationIgnored private var asked: [UUID] = []
    @ObservationIgnored private var reading: Set<UUID> = []
    @ObservationIgnored private var open: Set<UUID>?
    /// How many tabs' last pictures are in memory: a screen of cards and
    /// what's scrolled to next, at some 5 MB each.
    private static let most = 24

    /// The page `tab` is on, or until there's one of that, its last.
    func picture(of tab: Tab) -> UIImage? {
        if let exact = picture(of: tab, at: tab.backForward.index) { return exact }
        if let image = last[tab.id] {
            asked.removeAll { $0 == tab.id }
            asked.append(tab.id)
            return image
        }
        read(tab.id)
        return nil
    }

    private func read(_ tab: UUID) {
        guard reading.insert(tab).inserted else { return }
        Task {
            // One there isn't stays in `reading`: it's looked for once, until there is one.
            guard let image = await PictureFiles.read(tab) else { return }
            reading.remove(tab)
            if last[tab] == nil { show(image, of: tab) }
        }
    }

    private func show(_ image: UIImage, of tab: UUID) {
        last[tab] = image
        asked.removeAll { $0 == tab }
        asked.append(tab)
        while asked.count > Pictures.most { last[asked.removeFirst()] = nil }
    }

    /// The tabs that are open: pictures of any other go, from the disk too.
    func only(_ tabs: Set<UUID>) {
        guard tabs != open else { return }
        open = tabs
        for tab in asked where !tabs.contains(tab) { last[tab] = nil }
        asked.removeAll { !tabs.contains($0) }
        PictureFiles.only(tabs)
    }

    /// The page at `index` in `tab`'s back and forward list, if the picture
    /// kept for that place is still of the page that is there.
    func picture(of tab: Tab, at index: Int) -> UIImage? {
        let entries = tab.backForward.entries
        guard entries.indices.contains(index), let found = kept[Place(tab: tab.id, index: index)], found.address == entries[index] else { return nil }
        return found.image
    }

    /// `image` is what `tab` shows now. Pictures of closed tabs, and all
    /// but the latest few of pages no tab is on, are let go.
    func keep(_ image: UIImage, of tab: Tab, among tabs: [Tab]) {
        let list = tab.backForward
        guard list.entries.indices.contains(list.index) else { return }
        let place = Place(tab: tab.id, index: list.index)
        kept[place] = (list.entries[list.index], image)
        reading.remove(tab.id)
        show(image, of: tab.id)
        PictureFiles.keep(image, of: tab.id)
        order.removeAll { $0 == place }
        order.append(place)

        let open = Set(tabs.map(\.id))
        // The others' are in `last`, or on disk.
        let current = Set(tabs.filter { $0 === tab }.map { Place(tab: $0.id, index: $0.backForward.index) })
        var spare = order.filter { !current.contains($0) }.count - Pictures.others
        for place in order where !open.contains(place.tab) || (spare > 0 && !current.contains(place)) {
            if open.contains(place.tab) { spare -= 1 }
            kept[place] = nil
        }
        order.removeAll { kept[$0] == nil }
    }

    /// Memory is short: only the page showing keeps its picture there.
    func shed(keeping tab: Tab?) {
        let current = tab.map { Place(tab: $0.id, index: $0.backForward.index) }
        for place in order where place != current { kept[place] = nil }
        order.removeAll { kept[$0] == nil }
        for id in asked where id != tab?.id { last[id] = nil }
        asked.removeAll { last[$0] == nil }
    }
}
