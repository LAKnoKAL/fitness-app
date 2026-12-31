import Foundation
import TrackerDomain

extension Display {
    /// "14–20 грудня", or "28 грудня – 3 січня" across two months.
    func period(_ range: DayRange, year: Bool = false) -> String {
        guard range.count > 1 else { return dayText(range.start, year: year) }
        guard range.start.startOfMonth == range.last.startOfMonth else {
            return dayText(range.start, year: year && range.start.year != range.last.year) + " – " + dayText(range.last, year: year)
        }
        return "\(range.start.day)–" + dayText(range.last, year: year)
    }

    /// Heading of a report: "Сьогодні", "14–20 грудня" or "Грудень 2026".
    func title(_ scope: ReportScope, _ range: DayRange, today: LocalDate) -> String {
        switch scope {
        case .day: dayTitle(range.start, today: today)
        case .month: monthTitle(range.start)
        case .week, .last7Days: period(range, year: range.last.year != today.year)
        }
    }

    /// "3–5, 9 грудня, 1 січня": days in a row are joined, and each month is named once.
    func dayList(_ days: [LocalDate]) -> String {
        var runs: [DayRange] = []
        for day in days.sorted() {
            if let last = runs.last, last.end == day, last.start.startOfMonth == day.startOfMonth {
                runs[runs.count - 1] = DayRange(start: last.start, end: day.adding(days: 1))
            } else {
                runs.append(DayRange(day: day))
            }
        }
        return runs.enumerated().map { index, run in
            let isLastOfMonth = index == runs.count - 1 || runs[index + 1].start.startOfMonth != run.start.startOfMonth
            if isLastOfMonth { return period(run) }
            return run.count > 1 ? "\(run.start.day)–\(run.last.day)" : String(run.start.day)
        }.joined(separator: ", ")
    }
}
