import Foundation

extension WeightEntry {
    /// Moment for a weight that names the day and no hour. Today that is now. An earlier day gets eight o'clock, because
    /// people weigh themselves in the morning, or a minute after the last of `others` on that day. The first weight of a
    /// day counts, and one that is added later must not push it aside.
    public static func instant(
        on day: LocalDate, now: Date, in calendar: ReportingCalendar, besides others: [WeightEntry] = []
    ) -> Date {
        let interval = calendar.interval(of: day)
        guard !interval.contains(now) else { return now }
        let morning = calendar.instant(on: day, at: LocalTime(hour: 8, minute: 0)!)
        let next = others.map(\.instant).filter(interval.contains).max()?.addingTimeInterval(60) ?? morning
        return min(max(morning, next), interval.upperBound.addingTimeInterval(-1))
    }

    /// The same entry with the right number, and with a new moment only when it moves to another day.
    public func corrected(
        to kilograms: Rational, on day: LocalDate, now: Date, in calendar: ReportingCalendar, besides others: [WeightEntry] = []
    ) -> WeightEntry {
        var entry = self
        entry.kilograms = kilograms
        if calendar.localDate(of: instant) != day {
            entry.instant = Self.instant(on: day, now: now, in: calendar, besides: others)
        }
        return entry
    }
}

/// The one weight that stands for a day.
///
/// It is the earliest measurement: food, drink and clothes add up during the day, so the first weighing is the
/// one most comparable with other days.
public struct DailyWeight: Sendable, Hashable, Identifiable {
    public let date: LocalDate
    public let kilograms: Rational
    /// Record the value comes from.
    public let entryID: UUID
    /// Measurements taken that day, used or not.
    public let measurements: Int

    public var id: LocalDate { date }
}

/// Seven calendar days and their mean weight.
public struct WeightWindow: Sendable, Hashable {
    public let range: DayRange
    public let observedDays: Int
    /// `nil` with fewer than four observed days. Show the count either way.
    public let mean: Rational?
    /// Middle of the days behind the mean, as a day number. Four weighings can all lie at one end of the week.
    let middle: Rational?
}

/// Two windows that share no day, both with enough measurements.
public struct WeightChange: Sendable, Hashable {
    public enum Direction: String, Sendable, Hashable, Codable, CaseIterable { case down, steady, up }

    /// Smaller changes of a mean are below what a household scale resolves.
    static let steadyKilograms: Rational = "0.1"
    /// Change per seven days worth a gentle remark, as a share of body weight. A display rule without
    /// clinical meaning: water and a different scale move weight this much too.
    static let noticeablePerWeek: Rational = "0.01"

    public let earlier: WeightWindow
    public let later: WeightWindow
    /// Later mean minus earlier mean.
    public let kilograms: Rational
    /// The same as a pace per seven days, by the distance between the days that were weighed.
    let weekly: Rational
    /// Faster than about one percent of body weight a week.
    public let isNoticeable: Bool

    public var direction: Direction {
        if kilograms.magnitude < Self.steadyKilograms { return .steady }
        return kilograms.isNegative ? .down : .up
    }

    init?(from earlier: WeightWindow, to later: WeightWindow) {
        guard earlier.range.end <= later.range.start, let before = earlier.mean, let after = later.mean,
              let start = earlier.middle, let end = later.middle else { return nil }
        self.earlier = earlier
        self.later = later
        kilograms = after - before
        weekly = kilograms * 7 / (end - start)
        isNoticeable = weekly.magnitude > before * Self.noticeablePerWeek
    }
}

/// Where the seven-day mean would be if the last two weeks simply went on. A rough range and no promise: it knows
/// nothing about food, water or the body, and it says nothing about a goal.
public struct WeightOutlook: Sendable, Hashable {
    /// Twice the two weeks behind it. Further ahead the range would be too wide to say anything.
    public static let weeks = 4
    /// A glass of water. It moves the scale however steady somebody weighs.
    static let smallestNoise: Rational = "0.25"

    public let kilograms: ClosedRange<Rational>

    /// `noise` is what single days of these two weeks are off their mean, on average. A change of the mean below that
    /// is ordinary day-to-day swing and no pace to go on with. Above it the pace is still only known up to the
    /// noise, which makes the range.
    init?(_ change: WeightChange, noise: Rational) {
        let noise = max(noise, Self.smallestNoise)
        // More than about one percent a week is mostly water, salt or another scale.
        guard let mean = change.later.mean, let middle = change.later.middle, change.kilograms.magnitude > noise,
              !change.isNoticeable else { return nil }
        // From the middle of the weighed days to the middle of the week that ends in four weeks.
        let ahead = Rational(Self.weeks) + (Rational(change.later.range.start.dayNumber) + 3 - middle) / 7
        let changeAhead = change.weekly * ahead, noiseAhead = noise * (change.weekly / change.kilograms) * ahead
        kilograms = (mean + changeAhead - noiseAhead)...(mean + changeAhead + noiseAhead)
    }
}

/// Smoothed body weight. It describes what was measured and derives no maintenance calories. Only `outlook` looks ahead.
public struct WeightTrend: Sendable, Hashable {
    public static let windowDays = 7
    public static let minimumObservedDays = 4

    /// One value per measured day, oldest first.
    public let days: [DailyWeight]
    private let byDate: [LocalDate: Rational]

    public init(entries: [WeightEntry], calendar: ReportingCalendar) {
        let groups = Dictionary(grouping: entries.filter(\.kilograms.isPositive)) {
            calendar.localDate(of: $0.instant)
        }
        days = groups.compactMap { date, entries -> DailyWeight? in
            entries.min { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }.map {
                DailyWeight(date: date, kilograms: $0.kilograms, entryID: $0.id, measurements: entries.count)
            }
        }.sorted { $0.date < $1.date }
        byDate = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0.kilograms) })
    }

    /// The day's comparable value, or `nil` when nobody stepped on a scale.
    public subscript(_ date: LocalDate) -> Rational? { byDate[date] }

    /// The seven calendar days that end on `day`.
    public func window(endingOn day: LocalDate) -> WeightWindow {
        let range = DayRange(start: day.adding(days: 1 - Self.windowDays), end: day.adding(days: 1))
        let weighed = range.days.filter { byDate[$0] != nil }, count = Rational(weighed.count)
        guard weighed.count >= Self.minimumObservedDays else {
            return WeightWindow(range: range, observedDays: weighed.count, mean: nil, middle: nil)
        }
        return WeightWindow(
            range: range, observedDays: weighed.count, mean: weighed.compactMap { byDate[$0] }.sum() / count,
            middle: weighed.map { Rational($0.dayNumber) }.sum() / count
        )
    }

    /// The last seven days against the seven before them. `nil` unless both have enough measurements.
    public func recentChange(endingOn day: LocalDate) -> WeightChange? {
        WeightChange(from: window(endingOn: day.adding(days: -Self.windowDays)), to: window(endingOn: day))
    }

    /// `nil` unless both weeks have enough measurements and differ by more than their single days do.
    public func outlook(endingOn day: LocalDate) -> WeightOutlook? {
        guard let change = recentChange(endingOn: day) else { return nil }
        let offsets = [change.earlier, change.later].flatMap { window in
            days(in: window.range).compactMap { day in window.mean.map { (day.kilograms - $0).magnitude } }
        }
        return offsets.isEmpty ? nil : WeightOutlook(change, noise: offsets.sum() / Rational(offsets.count))
    }

    public func days(in range: DayRange) -> [DailyWeight] { days.filter { range.contains($0.date) } }
}
