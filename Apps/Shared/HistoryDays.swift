import BrowserCore
import Foundation

/// History grouped under the day of each visit, keeping its order.
struct HistoryDay: Identifiable {
    let id: Date
    let title: String
    var entries: [HistoryEntry]

    static func group(_ entries: [HistoryEntry], now: Date = .now, calendar: Calendar = .current) -> [HistoryDay] {
        var days: [HistoryDay] = []
        for entry in entries {
            let day = calendar.startOfDay(for: entry.visitedAt)
            if days.last?.id == day { days[days.count - 1].entries.append(entry) }
            else { days.append(HistoryDay(id: day, title: title(for: day, now: now, calendar: calendar), entries: [entry])) }
        }
        return days
    }

    static func title(for day: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        let format = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide).day().month(.wide)
        return day.formatted(calendar.isDate(day, equalTo: now, toGranularity: .year) ? format : format.year())
    }
}
