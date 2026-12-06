import Foundation

/// History as aza sync carries it (see `Sync`): its pages a month at a
/// time, by when each was last visited, and its picks and openings whole.
/// Two devices' copies merge by taking the larger of everything (count,
/// last visit, frecency, a pick's uses), so merging is the same in any
/// order and as often as it happens.
extension History {
    /// One page, as sync carries it.
    nonisolated public struct SyncedVisit: Codable, Equatable, Sendable {
        var url: String
        var title: String
        var count: Int
        /// Seconds since 1970.
        var last: Double
        var frecency: Double
    }

    nonisolated struct SyncedPick: Codable, Equatable, Sendable {
        var input: String
        var url: String
        var uses: Double
        var day: Double
    }

    nonisolated struct SyncedOpening: Codable, Equatable, Sendable {
        var site: String
        var slot: Int
        var after: String
        var uses: Double
        var day: Double
    }

    /// What changes when a month's pages do, for each month ("2026-12").
    func monthStamps() async -> [String: String] {
        await database.monthStamps()
    }

    func visits(in month: String) async -> [SyncedVisit] {
        await database.visits(in: month)
    }

    func picksAndOpenings() async -> (picks: [SyncedPick], openings: [SyncedOpening]) {
        await (database.picks(), database.openings())
    }

    /// Another device's pages, picks and openings, merged in; anything
    /// removed after its last visit, or cleared, stays out.
    func merge(visits: [SyncedVisit] = [], picks: [SyncedPick] = [], openings: [SyncedOpening] = []) async {
        let removed = removals.pages, cleared = removals.cleared
        let kept = visits.filter { visit in
            visit.last > cleared * 86400 && (removed[visit.url].map { visit.last > $0 * 86400 } ?? true)
        }
        await database.merge(kept, picks.filter { $0.day > cleared }, openings.filter { $0.day > cleared })
        version += 1
    }

    // MARK: What was taken out

    /// Pages removed and History cleared, by day since 1970, kept so
    /// another device's copy doesn't bring them back.
    struct Removals: Codable, Equatable, Sendable {
        var pages: [String: Double] = [:]
        var cleared: Double = 0
    }

    private static let removalsFile = "history-removed.json"

    var removals: Removals {
        Store.read(Removals.self, Self.removalsFile) ?? Removals()
    }

    func noteRemoved(_ url: String) {
        var removals = removals
        removals.pages[url] = Frecency.today()
        save(removals)
    }

    func noteCleared() {
        save(Removals(cleared: Frecency.today()))
    }

    /// Another device's removals: taken out here too, and kept with ours.
    func merge(_ other: Removals) async {
        var mine = removals
        let before = mine
        mine.cleared = max(mine.cleared, other.cleared)
        for (url, day) in other.pages where day > mine.cleared { mine.pages[url] = max(mine.pages[url] ?? 0, day) }
        mine.pages = mine.pages.filter { $0.value > mine.cleared }
        guard mine != before else { return }
        save(mine)
        let removals = mine
        await database.apply(removals)
        version += 1
    }

    private func save(_ removals: Removals) {
        // A removal 90 days old has nothing left to undo: every device has synced since.
        var removals = removals
        let today = Frecency.today()
        removals.pages = removals.pages.filter { today - $0.value < 90 }
        Store.write(removals, Self.removalsFile)
    }
}

extension HistoryDatabase {
    private static let month = "strftime('%Y-%m', last, 'unixepoch')"

    func monthStamps() -> [String: String] {
        var stamps: [String: String] = [:]
        db?.rows("""
        SELECT \(Self.month), count(*), sum(count), max(last), total(frecency), total(length(title))
        FROM visits GROUP BY 1
        """) { row in
            stamps[row.text(0)] = "\(row.int(1)) \(row.int(2)) \(row.double(3)) \(row.double(4)) \(row.int(5))"
        }
        return stamps
    }

    func visits(in month: String) -> [History.SyncedVisit] {
        var visits: [History.SyncedVisit] = []
        db?.rows("SELECT url, title, count, last, frecency FROM visits WHERE \(Self.month) = ?1 ORDER BY url", [month]) {
            visits.append(History.SyncedVisit(url: $0.text(0), title: $0.text(1), count: $0.int(2), last: $0.double(3), frecency: $0.double(4)))
        }
        return visits
    }

    func picks() -> [History.SyncedPick] {
        var picks: [History.SyncedPick] = []
        db?.rows("SELECT input, url, uses, day FROM picks ORDER BY input, url") {
            picks.append(History.SyncedPick(input: $0.text(0), url: $0.text(1), uses: $0.double(2), day: $0.double(3)))
        }
        return picks
    }

    func openings() -> [History.SyncedOpening] {
        var openings: [History.SyncedOpening] = []
        db?.rows("SELECT site, slot, after, uses, day FROM openings ORDER BY site, slot, after") {
            openings.append(History.SyncedOpening(site: $0.text(0), slot: $0.int(1), after: $0.text(2), uses: $0.double(3), day: $0.double(4)))
        }
        return openings
    }

    /// Each the larger of both, in one transaction. A title comes with the later visit.
    func merge(_ visits: [History.SyncedVisit], _ picks: [History.SyncedPick], _ openings: [History.SyncedOpening]) {
        guard let db else { return }
        _ = db.execute("BEGIN")
        for visit in visits {
            guard let url = URL(string: visit.url) else { continue }
            let bare = History.bare(visit.url).lowercased(), lower = visit.title.lowercased()
            let host = url.host?.lowercased() ?? ""
            db.run("""
            INSERT INTO visits(url, title, bare, ltitle, words, host, site, count, last, frecency)
            VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
            ON CONFLICT(url) DO UPDATE SET
                title = CASE WHEN excluded.last > last AND excluded.title != '' THEN excluded.title ELSE title END,
                ltitle = CASE WHEN excluded.last > last AND excluded.title != '' THEN excluded.ltitle ELSE ltitle END,
                words = CASE WHEN excluded.last > last AND excluded.title != '' THEN excluded.words ELSE words END,
                count = max(count, excluded.count), last = max(last, excluded.last), frecency = max(frecency, excluded.frecency)
            """, [visit.url, visit.title, bare, lower, Matching.words(bare: bare, title: lower), host, Matching.site(host),
                  visit.count, visit.last, visit.frecency])
        }
        for pick in picks {
            db.run("""
            INSERT INTO picks(input, url, uses, day) VALUES(?1, ?2, ?3, ?4)
            ON CONFLICT(input, url) DO UPDATE SET uses = max(uses, excluded.uses), day = max(day, excluded.day)
            """, [pick.input, pick.url, pick.uses, pick.day])
        }
        for opening in openings {
            db.run("""
            INSERT INTO openings(site, slot, after, uses, day) VALUES(?1, ?2, ?3, ?4, ?5)
            ON CONFLICT(site, slot, after) DO UPDATE SET uses = max(uses, excluded.uses), day = max(day, excluded.day)
            """, [opening.site, opening.slot, opening.after, opening.uses, opening.day])
        }
        _ = db.execute("COMMIT")
    }

    /// Pages removed since their last visit, and everything from before a clear.
    func apply(_ removals: History.Removals) {
        guard let db else { return }
        _ = db.execute("BEGIN")
        for (url, day) in removals.pages {
            db.run("DELETE FROM visits WHERE url = ?1 AND last <= ?2 * 86400", [url, day])
            db.run("DELETE FROM picks WHERE url = ?1 AND day <= ?2", [url, day])
        }
        if removals.cleared > 0 {
            db.run("DELETE FROM visits WHERE last <= ?1 * 86400", [removals.cleared])
            db.run("DELETE FROM picks WHERE day <= ?1", [removals.cleared])
            db.run("DELETE FROM openings WHERE day <= ?1", [removals.cleared])
        }
        _ = db.execute("COMMIT")
    }
}
