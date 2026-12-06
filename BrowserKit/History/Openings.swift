import Foundation

/// Which sites you go to on purpose (an address typed, or a page picked
/// from the list under the address field), at what hour, and from which
/// site, so a new tab can suggest where you're likely to go next.
///
/// A site's suggestion score is its frecency score today, lifted by two
/// habits, the strongest cheap signals in studies of what people open next
/// (on phones, the app used last and the hour of the day):
/// - the hour: how much of the site's openings fell at this hour, on the
///   same kind of day (a weekday or the weekend), the hours either side
///   counting half;
/// - what's showing: how much of what was opened from the site you're on
///   went to this one.
/// Each share is smoothed, so one opening doesn't make a habit. Openings
/// fade by 1% a day and are forgotten under a tenth (about 230 days).
nonisolated enum Openings {
    static let fade = 0.99
    static let forgotten = 0.1
    /// How far each habit can lift a site: a site that is all of its
    /// openings at this hour scores 1 + `hour` times as much.
    static let hour = 3.0
    static let after = 4.0
    /// Openings counted against every share, so a few don't make a habit.
    static let doubt = 2.0

    /// The hour of the week as habits go: 0–23 on a weekday, 24–47 at the weekend.
    static func slot(_ date: Date, calendar: Calendar = .current) -> Int {
        calendar.component(.hour, from: date) + (calendar.isDateInWeekend(date) ? 24 : 0)
    }

    /// How much an opening in `slot` counts towards `now`: fully in the
    /// same hour, half in the hours either side, on the same kind of day.
    static func nearness(_ slot: Int, to now: Int) -> Double {
        guard slot / 24 == now / 24 else { return 0 }
        let apart = abs(slot % 24 - now % 24)
        switch min(apart, 24 - apart) {
        case 0: return 1
        case 1: return 0.5
        default: return 0
        }
    }
}

extension HistoryDatabase {
    /// `site` was gone to on purpose in `slot`, from `after` (empty from nowhere).
    func opened(_ site: String, after: String, slot: Int, today: Double) {
        db?.run("""
        INSERT INTO openings(site, slot, after, uses, day) VALUES(?1, ?2, ?3, 1, ?4)
        ON CONFLICT(site, slot, after) DO UPDATE SET uses = uses * pow(\(Openings.fade), ?4 - day) + 1, day = ?4
        """, [site, slot, after, today])
    }

    func forgetFadedOpenings(today: Double) {
        db?.run("DELETE FROM openings WHERE uses * pow(\(Openings.fade), ?1 - day) < \(Openings.forgotten)", [today])
    }

    /// The `limit` sites you're likeliest to go to next, from `after`, in
    /// `slot`, leaving out `besides`: each as its most frecent page.
    func suggestions(after: String, besides: Set<String>, slot: Int, limit: Int, today: Double) -> [History.Visit] {
        guard let db else { return [] }
        var scores: [String: Double] = [:]
        db.rows("SELECT site, sum(exp(?1 * (frecency - ?2))) FROM visits WHERE site != '' GROUP BY site", [Frecency.λ, today]) {
            scores[$0.text(0)] = $0.double(1)
        }

        var opened: [String: Double] = [:], atThisHour: [String: Double] = [:], fromHere: [String: Double] = [:]
        var fromHereInAll = 0.0
        db.rows("SELECT site, slot, after, uses * pow(\(Openings.fade), ?1 - day) FROM openings", [today]) { row in
            let site = row.text(0), uses = row.double(3)
            opened[site, default: 0] += uses
            atThisHour[site, default: 0] += uses * Openings.nearness(row.int(1), to: slot)
            if !after.isEmpty, row.text(2) == after {
                fromHere[site, default: 0] += uses
                fromHereInAll += uses
            }
        }

        let ranked = scores.compactMap { site, score -> (site: String, score: Double)? in
            guard !besides.contains(site) else { return nil }
            let hour = (atThisHour[site] ?? 0) / ((opened[site] ?? 0) + Openings.doubt)
            let here = (fromHere[site] ?? 0) / (fromHereInAll + Openings.doubt)
            return (site, score * (1 + Openings.hour * hour) * (1 + Openings.after * here))
        }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.site < $1.site }
        .prefix(limit)

        return ranked.compactMap { site, _ in
            db.first("SELECT url, title, count FROM visits WHERE site = ?1 ORDER BY frecency DESC LIMIT 1", [site]) {
                History.Visit(url: $0.text(0), title: $0.text(1), count: $0.int(2))
            }
        }
    }
}
