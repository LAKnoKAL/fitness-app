import Foundation

public enum ReportPeriod: String, Sendable, Hashable, Codable, CaseIterable {
    case day, week, month
}

/// Injected clock. Domain code never calls `Date()`.
public protocol TimeSource: Sendable {
    var now: Date { get }
}

public struct SystemTimeSource: TimeSource {
    public init() {}
    public var now: Date { Date() }
}

public struct FixedTimeSource: TimeSource {
    public let now: Date
    public init(_ now: Date) { self.now = now }
}

/// Maps instants to calendar days, weeks and months in the reporting zone the person chose.
/// Records keep UTC instants plus their original zone. Only grouping depends on this value.
public struct ReportingCalendar: Sendable, Hashable, Codable {
    public let zoneID: String
    public let weekStart: Weekday

    public static let defaultZoneID = "Europe/Kyiv"

    /// Falls back to Kyiv when the identifier is unknown on this OS version.
    public init(zoneID: String = ReportingCalendar.defaultZoneID, weekStart: Weekday = .monday) {
        self.zoneID = TimeZone(identifier: zoneID) == nil ? Self.defaultZoneID : zoneID
        self.weekStart = weekStart
    }

    public var zone: TimeZone { TimeZone(identifier: zoneID) ?? TimeZone(secondsFromGMT: 0)! }

    private var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    public func localDate(of instant: Date) -> LocalDate {
        LocalDate(dayNumber: Self.localSeconds(of: instant, in: zone).flooringDivision(by: 86_400))
    }

    public func localTime(of instant: Date) -> LocalTime {
        let seconds = Self.localSeconds(of: instant, in: zone)
        let ofDay = seconds - seconds.flooringDivision(by: 86_400) * 86_400
        return LocalTime(hour: ofDay / 3600, minute: ofDay % 3600 / 60)!
    }

    private static func localSeconds(of instant: Date, in zone: TimeZone) -> Int {
        Int(instant.timeIntervalSince1970.rounded(.down)) + zone.secondsFromGMT(for: instant)
    }

    /// First instant of the day. Some zones skip midnight on a clock change, so this is resolved from noon.
    public func startOfDay(_ day: LocalDate) -> Date {
        let calendar = gregorian
        let noon = calendar.date(from: DateComponents(
            timeZone: zone, year: day.year, month: day.month, day: day.day, hour: 12
        ))!
        return calendar.startOfDay(for: noon)
    }

    /// `[start of day, start of next day)`. The length is 23, 24 or 25 hours.
    public func interval(of day: LocalDate) -> Range<Date> {
        startOfDay(day)..<startOfDay(day.adding(days: 1))
    }

    public func interval(of range: DayRange) -> Range<Date> {
        startOfDay(range.start)..<startOfDay(range.end)
    }

    public func week(containing day: LocalDate) -> DayRange {
        let start = day.adding(days: -day.weekday.distance(after: weekStart))
        return DayRange(start: start, end: start.adding(days: 7))
    }

    public func month(containing day: LocalDate) -> DayRange {
        DayRange(start: day.startOfMonth, end: day.startOfMonth.adding(months: 1))
    }

    public func range(_ period: ReportPeriod, containing day: LocalDate) -> DayRange {
        switch period {
        case .day: DayRange(day: day)
        case .week: week(containing: day)
        case .month: month(containing: day)
        }
    }

    /// Instant for a wall-clock time in the reporting zone.
    public func instant(on day: LocalDate, at time: LocalTime) -> Date {
        WallClock.resolve(day: day, time: time, zone: zone).instant
    }
}

/// Resolves a wall-clock time to one instant, including on clock-change days.
public enum WallClock {
    public enum Adjustment: String, Sendable, Hashable, Codable {
        /// The time exists once.
        case none
        /// The time was skipped in spring. The next valid local time is used.
        case movedPastGap
        /// The time happens twice in autumn. The first one is used.
        case firstOfRepeated
    }

    public struct Resolution: Sendable, Hashable {
        public let instant: Date
        public let adjustment: Adjustment
    }

    public static func resolve(day: LocalDate, time: LocalTime, zone: TimeZone) -> Resolution {
        let wall = day.dayNumber * 86_400 + time.minutesFromMidnight * 60
        // Offsets a day either side cover any clock change that could affect this wall time.
        let before = zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(wall - 86_400)))
        let after = zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(wall + 86_400)))
        let candidates = Set([before, after])
            .map { wall - $0 }
            .filter { zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double($0))) + $0 == wall }
            .sorted()
        if let first = candidates.first {
            return Resolution(
                instant: Date(timeIntervalSince1970: Double(first)),
                adjustment: candidates.count > 1 ? .firstOfRepeated : .none
            )
        }
        // Skipped time: find the exact moment the clock jumped. That moment is the next valid local time.
        var low = wall - max(before, after)
        var high = wall - min(before, after)
        while high - low > 1 {
            let middle = low + (high - low) / 2
            if zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(middle))) == before {
                low = middle
            } else {
                high = middle
            }
        }
        return Resolution(instant: Date(timeIntervalSince1970: Double(high)), adjustment: .movedPastGap)
    }
}

extension Int {
    func flooringDivision(by divisor: Int) -> Int {
        let quotient = self / divisor
        return self % divisor < 0 ? quotient - 1 : quotient
    }
}
