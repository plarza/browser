import BrowserKit
import Observation
import UIKit

/// Pictures of pages, for the grid, the stack and swipes. A tab always has
/// one to show: its last is on disk (`PagePictureFiles`), read before it's
/// wanted, and a tiny one of every tab is in memory for the moment a flick
/// outruns the disk.
@Observable
final class Pictures {
    /// A place in a tab's back and forward list.
    private struct Place: Hashable {
        let tab: UUID
        let index: Int
    }

    /// Pages lately shown, at full size: what swipes and the grid's opening need.
    private var kept: [Place: (address: URL, image: UIImage)] = [:]
    /// Oldest first.
    @ObservationIgnored private var order: [Place] = []
    /// How many are kept, at some 5 MB each.
    private static let full = 8

    /// Each tab's last picture as large as a card, whatever page it was of.
    private var cards: [UUID: UIImage] = [:]
    /// The tabs those are of, the one asked for longest ago first.
    @ObservationIgnored private var asked: [UUID] = []
    /// How many, at 1.5 MB each: some eight screens of the grid.
    private static let most = 48
    /// A card's longer side, in pixels.
    private nonisolated static let cardSide = 1024, tinySide = 32
    @ObservationIgnored private var tiny: [UUID: UIImage] = [:]
    @ObservationIgnored private var reading: Set<UUID> = []
    /// Tabs with no picture on disk, so it's asked once.
    @ObservationIgnored private var without: Set<UUID> = []
    @ObservationIgnored private var open: Set<UUID> = []

    /// Changed since they were last written.
    @ObservationIgnored private var unwritten: [UUID: UIImage] = [:]
    @ObservationIgnored private var writing: Task<Void, Never>?

    // MARK: Asking

    /// The page `tab` is on, or until there's one of that, its last.
    func picture(of tab: Tab) -> UIImage? {
        if let exact = picture(of: tab, at: tab.backForward.index) { return exact }
        if let card = cards[tab.id] {
            touch(tab.id)
            return card
        }
        read(tab.id)
        return tiny[tab.id]
    }

    /// The page at `index` in `tab`'s back and forward list, if the picture
    /// kept for that place is still of the page that is there.
    func picture(of tab: Tab, at index: Int) -> UIImage? {
        let entries = tab.backForward.entries
        guard entries.indices.contains(index), let found = kept[Place(tab: tab.id, index: index)], found.address == entries[index] else { return nil }
        return found.image
    }

    /// These are about to be looked at.
    func prepare(_ tabs: [UUID]) {
        for tab in tabs where cards[tab] == nil { read(tab) }
    }

    private func touch(_ tab: UUID) {
        asked.removeAll { $0 == tab }
        asked.append(tab)
    }

    private func read(_ tab: UUID) {
        guard !without.contains(tab), reading.insert(tab).inserted else { return }
        Task {
            let found = await Task.detached(priority: .userInitiated) { PagePictureFiles.read(tab, longest: Pictures.cardSide) }.value
            reading.remove(tab)
            guard open.contains(tab) else { return }
            guard let found else { return _ = without.insert(tab) }
            if cards[tab] == nil { put(UIImage(cgImage: found), of: tab) }
        }
    }

    private func put(_ card: UIImage, of tab: UUID) {
        without.remove(tab)
        cards[tab] = card
        touch(tab)
        while asked.count > Pictures.most { cards[asked.removeFirst()] = nil }
    }

    // MARK: Keeping

    /// `image` is what `tab` shows now.
    func keep(_ image: UIImage, of tab: Tab) {
        let list = tab.backForward
        guard list.entries.indices.contains(list.index) else { return }
        let place = Place(tab: tab.id, index: list.index)
        kept[place] = (list.entries[list.index], image)
        order.removeAll { $0 == place }
        order.append(place)
        while order.count > Pictures.full { kept[order.removeFirst()] = nil }
        put(image, of: tab.id)
        unwritten[tab.id] = image
        // A page read for a while is written once, not at every rest.
        if writing == nil {
            writing = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.write()
            }
        }
    }

    /// Onto the disk now: the app is being left.
    func write() {
        writing?.cancel()
        writing = nil
        for (tab, image) in unwritten {
            guard let picture = image.cgImage else { continue }
            PagePictureFiles.keep(picture, of: tab)
            tiny[tab] = image.preparingThumbnail(of: image.size.fitting(CGFloat(Pictures.tinySide)))
        }
        unwritten = [:]
    }

    /// The tabs that are open, in their order. The first time, a tiny
    /// picture of each is read, the ones nearest the page showing first.
    func only(_ tabs: [UUID], near selected: Int) {
        let now = Set(tabs)
        guard now != open else { return }
        let first = open.isEmpty
        open = now
        for tab in asked where !now.contains(tab) { cards[tab] = nil }
        asked.removeAll { !now.contains($0) }
        for tab in tiny.keys where !now.contains(tab) { tiny[tab] = nil }
        without.formIntersection(now)
        for tab in unwritten.keys where !now.contains(tab) { unwritten[tab] = nil }
        for place in order where !now.contains(place.tab) { kept[place] = nil }
        order.removeAll { kept[$0] == nil }
        guard first, !tabs.isEmpty else { return }
        let nearest = tabs.indices.sorted { abs($0 - selected) < abs($1 - selected) }.map { tabs[$0] }
        prepare(Array(nearest.prefix(Pictures.most / 2)))
        Task { [weak self] in
            let found = Task.detached(priority: .utility) {
                AsyncStream { all in
                    for tab in nearest { if let picture = PagePictureFiles.read(tab, longest: Pictures.tinySide) { all.yield((tab, picture)) } }
                    all.finish()
                }
            }
            for await (tab, picture) in await found.value {
                guard let self else { return }
                if open.contains(tab), tiny[tab] == nil { tiny[tab] = UIImage(cgImage: picture) }
            }
        }
    }

    /// Memory is short: only the page showing keeps its picture there.
    func shed(keeping tab: Tab?) {
        write()
        let current = tab.map { Place(tab: $0.id, index: $0.backForward.index) }
        for place in order where place != current { kept[place] = nil }
        order.removeAll { kept[$0] == nil }
        for id in asked where id != tab?.id { cards[id] = nil }
        asked.removeAll { cards[$0] == nil }
    }
}
