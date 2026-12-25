import BrowserKit
import Foundation

/// History under its days: "Today", "Yesterday", then the date.
struct HistoryDay: Identifiable {
    let id: Date
    var visits: [History.Visit]

    var name: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(id) { return "Today" }
        if calendar.isDateInYesterday(id) { return "Yesterday" }
        let sameYear = calendar.isDate(id, equalTo: .now, toGranularity: .year)
        return id.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    /// `visits`, the latest first, cut where a day begins.
    static func days(of visits: [History.Visit]) -> [HistoryDay] {
        var days: [HistoryDay] = []
        for visit in visits {
            let day = Calendar.current.startOfDay(for: visit.last)
            if days.last?.id == day { days[days.count - 1].visits.append(visit) } else { days.append(HistoryDay(id: day, visits: [visit])) }
        }
        return days
    }
}
