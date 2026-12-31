import Foundation

/// Health data the app may ask for. Raw values are stored.
public enum HealthMetric: String, Sendable, Hashable, Codable, CaseIterable, CodingKeyRepresentable {
    case activeEnergy, restingEnergy, steps, exerciseMinutes
    case workouts, bodyMass

    /// Read as one merged total per day. Workouts and body mass are read as separate samples.
    public var isDailyTotal: Bool { self != .workouts && self != .bodyMass }
}

public enum HealthReadError: Error, Sendable, Hashable {
    /// The device has no Health store, or Health is restricted on it.
    case unavailable
    /// Health data is encrypted while the phone is locked. Worth retrying after unlock.
    case deviceLocked
    /// Access has to be requested before the first read.
    case accessNotRequested
    /// Anything else, with the system code for the diagnostics screen.
    case failed(code: Int)
}

/// One total for one local day, already merged across devices. Phone and watch are never added up.
public struct HealthDayTotal: Sendable, Hashable {
    public var metric: HealthMetric
    public var date: LocalDate
    /// kcal, steps or minutes.
    public var value: Rational
    /// Start of the first sample. Resting energy needs both times: they decide how far the day can be trusted.
    public var firstSample: Date?
    /// End of the last sample.
    public var lastSample: Date?
    /// Time the merged samples cover, which reveals gaps that the first and last sample hide.
    /// `nil` when the reader cannot tell.
    public var covered: TimeInterval?

    public init(
        _ metric: HealthMetric, on date: LocalDate, value: Rational, firstSample: Date? = nil,
        lastSample: Date? = nil, covered: TimeInterval? = nil
    ) {
        self.metric = metric
        self.date = date
        self.value = value
        self.firstSample = firstSample
        self.lastSample = lastSample
        self.covered = covered
    }
}

public struct HealthWorkout: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var start: Date
    public var end: Date
    /// Health's own activity type number. The app maps it to a name and a symbol.
    public var activityCode: Int
    /// Already inside the day's active energy. Shown as detail and never added to a total.
    public var kilocalories: Rational?
    public var meters: Rational?
    /// Recorded time without pauses. `nil` means the whole span counts.
    public var recordedTime: TimeInterval?

    public init(
        id: UUID = UUID(), start: Date, end: Date, activityCode: Int, kilocalories: Rational? = nil,
        meters: Rational? = nil, recordedTime: TimeInterval? = nil
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.activityCode = activityCode
        self.kilocalories = kilocalories
        self.meters = meters
        self.recordedTime = recordedTime
    }

    /// Shares time with the interval. A workout without length counts where it starts.
    func touches(_ interval: Range<Date>) -> Bool {
        interval.contains(start) || (start < interval.lowerBound && end > interval.lowerBound)
    }

    /// Recorded minutes inside the interval, so a workout across midnight is shared between both days.
    /// Health does not say when a pause happened, so pauses are spread evenly.
    func minutes(in interval: Range<Date>) -> Rational {
        let span = Self.milliseconds(from: start, to: end)
        guard span > 0 else { return 0 }
        let inside = Self.milliseconds(from: max(start, interval.lowerBound), to: min(end, interval.upperBound))
        guard inside > 0 else { return 0 }
        let recorded = recordedTime.map { min(max(Int(($0 * 1000).rounded()), 0), span) } ?? span
        return Rational(recorded, 60_000) * Rational(inside, span)
    }

    /// Differences of rounded instants, so the parts of a split always add up to the whole.
    private static func milliseconds(from start: Date, to end: Date) -> Int {
        Int((end.timeIntervalSince1970 * 1000).rounded()) - Int((start.timeIntervalSince1970 * 1000).rounded())
    }
}

public struct HealthBodyMass: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var instant: Date
    public var kilograms: Rational

    public init(id: UUID = UUID(), instant: Date, kilograms: Rational) {
        self.id = id
        self.instant = instant
        self.kilograms = kilograms
    }

    /// The same sample always gives the same record, so importing it twice changes nothing.
    public func weightEntry(zoneID: String) -> WeightEntry {
        WeightEntry(
            id: StableID.make("health-body-mass", id.uuidString), kilograms: kilograms, instant: instant,
            zoneID: zoneID, source: .health, externalID: id.uuidString
        )
    }
}

/// Opaque position in the change feed. Store it only after everything it covers has been stored.
public struct HealthAnchor: Sendable, Hashable, Codable {
    public var data: Data
    public init(_ data: Data) { self.data = data }
}

/// One delivery from the change feed, for one metric.
public struct HealthChange: Sendable, Hashable {
    public enum Effect: Sendable, Hashable {
        /// A sample arrived. It may be days old, for example when a watch syncs late.
        case added(ClosedRange<Date>)
        /// A sample disappeared. Health gives its identifier but not its date.
        case deleted(UUID)
        /// Something changed and nobody can say when. Read a safe window again.
        case unknown
    }

    public var metric: HealthMetric
    /// Empty when the feed starts at this point. Nothing is known then about what happened before.
    public var effects: [Effect]
    /// Where to resume once this change is stored. `nil` when the reader cannot resume.
    public var anchor: HealthAnchor?

    public init(_ metric: HealthMetric, _ effects: [Effect], anchor: HealthAnchor? = nil) {
        self.metric = metric
        self.effects = effects
        self.anchor = anchor
    }
}

/// Read-only access to Apple Health.
///
/// Health does not reveal a refusal. Neither a finished access request nor an empty result says whether
/// reading is allowed, so the app shows "no readable data" and never "denied" or zero.
public protocol HealthReading: Sendable {
    /// False on a device without a Health store.
    var isAvailable: Bool { get }

    /// Shows the system sheet when needed. Returning normally means the sheet was answered, not that reading is
    /// allowed.
    func requestAccess(to metrics: Set<HealthMetric>) async throws

    /// At most one merged total per metric and day. A day without samples is left out, never reported as zero.
    func dayTotals(
        of metrics: Set<HealthMetric>, over range: DayRange, in calendar: ReportingCalendar
    ) async throws -> [HealthDayTotal]

    /// Workouts that touch the interval, including one that began before it.
    func workouts(overlapping interval: Range<Date>) async throws -> [HealthWorkout]

    func bodyMass(in interval: Range<Date>) async throws -> [HealthBodyMass]

    /// Only metrics for which the person shared a limited history are in the result.
    func earliestReadableDates(for metrics: Set<HealthMetric>) async throws -> [HealthMetric: Date]

    /// Everything that changed since the anchors, then live changes until the consuming task is cancelled.
    ///
    /// A metric starts at the present when it has no anchor, when the anchor can no longer be used, or when more
    /// happened since than is worth going through, because older samples are read as day totals. The feed then first
    /// delivers a change without effects that carries the current anchor, and delivers none like it later. Without
    /// it, whatever happens before the first live change would be lost when the app closes.
    func changes(
        in metrics: Set<HealthMetric>, since anchors: [HealthMetric: HealthAnchor]
    ) -> AsyncThrowingStream<HealthChange, Error>

    /// Asks Health to start or wake the app about once an hour when one of these metrics changed, and to do so for no
    /// other metric. Then runs `refresh` for every such call until the surrounding task is cancelled. Returns at once
    /// when there is nothing to listen for.
    ///
    /// Health gets its answer when `refresh` returns, whatever came of it. After a few calls without an answer it
    /// would stop waking the app. It may also refuse to wake it at all, and then the app reads only while it is open.
    func wakeUps(for metrics: Set<HealthMetric>, _ refresh: @escaping @Sendable () async -> Void) async
}

extension Rational {
    /// Sensors deliver binary floating point. Three decimals are finer than any of them and keep long sums small.
    /// `nil` when the value is not finite or absurdly large.
    public init?(measured value: Double) {
        guard value.isFinite, value.magnitude < 1e12 else { return nil }
        self.init(Int((value * 1000).rounded()), 1000)
    }
}
