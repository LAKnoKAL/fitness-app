import Foundation

/// When imported totals may stand for a whole day.
///
/// Health never says whether a device was recording all day, and one sample proves nothing. Resting energy is the
/// evidence for the burn: a device writes it around the clock, while steps and active energy stop whenever the
/// person sits still. Burn and balance count when the day was read after it ended and resting energy covers nearly
/// all of it.
public struct CoverageRule: Sendable, Hashable, Codable {
    /// Longest time without resting energy in a day whose burn still counts.
    ///
    /// Two hours are one charge of a watch and a shower. With less, somebody who charges every day would never see a
    /// whole day. Two hours at rest are about 150 kcal. With more, the gap would grow as large as the difference
    /// between eaten and burned that people look for. This is a choice, not a measurement, so whatever is missing is
    /// shown next to the burn.
    public var allowedGap: TimeInterval

    /// Shorter gaps are not worth a word. Half an hour at rest is about 40 kcal, less than 2% of what most people
    /// burn in a day, and the first and the last sample rarely touch midnight.
    static let negligibleGap: TimeInterval = 1800

    public init(allowedGap: TimeInterval = 2 * 3600) { self.allowedGap = allowedGap }
}

/// Health totals for one local day. Disposable: reading Health again replaces the whole value, and a stored day
/// that no longer decodes is simply read again. No field is optional, so a gap can never turn into "usable".
public struct ActivityDay: Sendable, Hashable, Codable, Identifiable {
    /// Something that keeps the burn of the day from counting as whole.
    public enum Limit: String, Sendable, Hashable, Codable, CaseIterable {
        case readBeforeDayEnded
        /// Without resting energy nothing shows that a device was recording.
        case restingMissing
        case restingGaps
    }

    public let date: LocalDate
    public let refreshedAt: Date
    public let limits: Set<Limit>
    /// Metrics whose shared history starts after this day began, for people who share only recent data.
    public let historyLimited: Set<HealthMetric>
    /// How far the burn reaches: to the end of the day, or to the last sample of energy when the day was still running.
    /// Samples arrive late, so that can be well before the read.
    let recordedUntil: Date
    /// Time up to `recordedUntil` without resting energy. All of it when there is none.
    let unrecorded: TimeInterval
    private let readings: [HealthMetric: MetricReading]
    /// Recorded by a watch on the wrist. A phone counts steps as well.
    private static let needsTheWatch: Set<HealthMetric> = [.restingEnergy, .activeEnergy, .exerciseMinutes]

    public var id: LocalDate { date }

    /// `readableFrom` holds the earliest shared date of each metric with a limited history.
    public init(
        date: LocalDate, totals: [HealthDayTotal], refreshedAt: Date, calendar: ReportingCalendar,
        readableFrom: [HealthMetric: Date] = [:], rule: CoverageRule = CoverageRule()
    ) {
        let interval = calendar.interval(of: date)
        // Totals are merged already, so a repeated metric replaces the earlier one and is never added to it.
        let merged = Dictionary(
            totals.filter { $0.date == date && !$0.value.isNegative }.map { ($0.metric, $0) },
            uniquingKeysWith: { _, last in last }
        )
        let resting = merged[.restingEnergy], isOver = refreshedAt >= interval.upperBound
        // The phone can record a run after the watch has gone quiet. Its calories belong to the hours until its end.
        let lastSample = [resting, merged[.activeEnergy]].compactMap { $0?.lastSample }.max()
        let end = isOver ? interval.upperBound : min(refreshedAt, lastSample ?? refreshedAt)
        let window = interval.lowerBound..<max(interval.lowerBound, end)
        let unrecorded = resting?.uncovered(in: window) ?? window.upperBound.timeIntervalSince(window.lowerBound)

        var limits: Set<Limit> = []
        if !isOver { limits.insert(.readBeforeDayEnded) }
        if resting == nil {
            limits.insert(.restingMissing)
        } else if unrecorded > rule.allowedGap {
            limits.insert(.restingGaps)
        }
        self.date = date
        self.refreshedAt = refreshedAt
        self.limits = limits
        let historyLimited = Set(readableFrom.filter { $0.value > interval.lowerBound }.keys)
        self.historyLimited = historyLimited
        recordedUntil = window.upperBound
        self.unrecorded = unrecorded
        readings = merged.mapValues { total in
            // Movement counts once the day is over. Health cannot tell a quiet afternoon from a phone left at home,
            // and waiting for proof would keep everybody without a watch from ever reaching a step goal. With a watch,
            // long gaps in resting energy are the proof that it was off, and its other numbers lack those hours too.
            let hasGaps = Self.needsTheWatch.contains(total.metric) && limits.contains(.restingGaps)
            return MetricReading(
                value: total.value,
                coverage: isOver && !hasGaps && !historyLimited.contains(total.metric) ? .usable : .partial,
                firstSample: total.firstSample, lastSample: total.lastSample
            )
        }
    }

    /// Never zero for a missing metric: no sample means "no readable data".
    public subscript(_ metric: HealthMetric) -> MetricReading { readings[metric] ?? .unavailable }

    public var hasData: Bool { !readings.isEmpty }

    /// Hours that resting energy lacks, once they are long enough to matter. Say so wherever the burn is shown: the
    /// real one is higher. `nil` without resting energy, because then there is no burn at all.
    public var gap: TimeInterval? {
        self[.restingEnergy].value != nil && unrecorded >= CoverageRule.negligibleGap ? unrecorded : nil
    }
}

extension HealthDayTotal {
    /// Time in the window that no sample covers. Samples without dates, or with dates that contradict each other,
    /// cover nothing.
    func uncovered(in window: Range<Date>) -> TimeInterval {
        let length = window.upperBound.timeIntervalSince(window.lowerBound)
        guard let first = firstSample, let last = lastSample, first <= last else { return length }
        let edges = max(first.timeIntervalSince(window.lowerBound), 0) + max(window.upperBound.timeIntervalSince(last), 0)
        return min(max(edges, length - (covered ?? length)), length)
    }
}
