import Foundation

/// Part of the day a dose is planned for or was taken in. Its hour is one setting for the whole diary, so nobody
/// has to enter a time for every schedule.
public enum DosePart: String, Sendable, Hashable, Codable, CaseIterable {
    case morning, midday, evening
}

extension ReminderPreferences {
    /// The hour of this part of the day.
    public func time(of part: DosePart) -> LocalTime {
        switch part {
        case .morning: morning
        case .midday: midday
        case .evening: evening
        }
    }

    public mutating func set(_ time: LocalTime, for part: DosePart) {
        switch part {
        case .morning: morning = time
        case .midday: midday = time
        case .evening: evening = time
        }
    }

    /// Moment to record for a dose taken in this part of `day`. It is never later than `now`.
    public func moment(of part: DosePart, on day: LocalDate, now: Date, in calendar: ReportingCalendar) -> Date {
        min(calendar.instant(on: day, at: time(of: part)), now)
    }

    /// Parts of `day` whose hour has come.
    public func partsPassed(on day: LocalDate, by now: Date, in calendar: ReportingCalendar) -> [DosePart] {
        DosePart.allCases.filter { calendar.instant(on: day, at: time(of: $0)) <= now }
    }
}
