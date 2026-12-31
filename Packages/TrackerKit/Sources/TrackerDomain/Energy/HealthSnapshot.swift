import Foundation

/// Everything imported from Health, kept so the diary opens at once and still works while the phone is locked.
/// Disposable: it can always be read again, so it belongs in no export and no backup.
public struct HealthSnapshot: Sendable, Hashable, Codable {
    /// What the imported days depend on. When any part changes, every day has to be read again.
    public struct Basis: Sendable, Hashable, Codable {
        public var zoneID: String
        /// Metrics the person chose to connect.
        public var metrics: Set<HealthMetric>
        public var rule: CoverageRule

        public init(zoneID: String, metrics: Set<HealthMetric>, rule: CoverageRule = CoverageRule()) {
            self.zoneID = zoneID
            self.metrics = metrics
            self.rule = rule
        }

        var calendar: ReportingCalendar { ReportingCalendar(zoneID: zoneID) }
    }

    public let basis: Basis
    public private(set) var workouts: [HealthWorkout] = []
    public private(set) var bodyMass: [HealthBodyMass] = []
    /// Present only for metrics with a limited history.
    public internal(set) var readableFrom: [HealthMetric: Date] = [:]
    public internal(set) var anchors: [HealthMetric: HealthAnchor] = [:]
    /// Days last read before this moment may be wrong, because something changed and Health did not say when.
    public internal(set) var distrustedBefore: Date?
    private var daysByDate: [LocalDate: ActivityDay] = [:]

    public init(basis: Basis) { self.basis = basis }

    // MARK: Reading

    /// Every imported day, oldest first.
    public var days: [ActivityDay] { daysByDate.values.sorted { $0.date < $1.date } }

    public subscript(_ date: LocalDate) -> ActivityDay? { daysByDate[date] }

    /// `nil` until the first successful read.
    public var lastRefresh: Date? { daysByDate.values.map(\.refreshedAt).max() }

    /// False means "no readable data", which is all Health lets an app know.
    public var hasReadableData: Bool {
        !workouts.isEmpty || !bodyMass.isEmpty || daysByDate.values.contains { $0.hasData }
    }

    /// Weights for the trend and reports, grouped with the person's own entries.
    public var weightEntries: [WeightEntry] { bodyMass.map { $0.weightEntry(zoneID: basis.zoneID) } }

    /// Time covered by a sample that is remembered by its identifier.
    func span(ofSample id: UUID) -> ClosedRange<Date>? {
        if let workout = workouts.first(where: { $0.id == id }) {
            return workout.start...max(workout.start, workout.end)
        }
        return bodyMass.first { $0.id == id }.map { $0.instant...$0.instant }
    }

    /// Whether the day has to be read before it is shown.
    func needsReading(_ date: LocalDate) -> Bool {
        guard let day = daysByDate[date] else { return true }
        if day.limits.contains(.readBeforeDayEnded) { return true }
        return distrustedBefore.map { day.refreshedAt < $0 } ?? false
    }

    // MARK: Replacing

    /// Swaps everything known about the range for what Health says now. Nothing is ever added to an old total.
    mutating func replace(
        _ range: DayRange, totals: [HealthDayTotal], workouts newWorkouts: [HealthWorkout],
        bodyMass newBodyMass: [HealthBodyMass], refreshedAt: Date
    ) {
        let calendar = basis.calendar
        let interval = calendar.interval(of: range)
        let byDate = Dictionary(grouping: totals, by: \.date)
        for date in range.days {
            daysByDate[date] = ActivityDay(
                date: date, totals: byDate[date] ?? [], refreshedAt: refreshedAt, calendar: calendar,
                readableFrom: readableFrom, rule: basis.rule
            )
        }
        let arrivingWorkouts = Set(newWorkouts.map(\.id))
        workouts = (workouts.filter { !$0.touches(interval) && !arrivingWorkouts.contains($0.id) } + newWorkouts)
            .sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
        let arrivingMass = Set(newBodyMass.map(\.id))
        bodyMass = (bodyMass.filter { !interval.contains($0.instant) && !arrivingMass.contains($0.id) } + newBodyMass)
            .sorted { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }
    }

    // MARK: Coding

    private enum CodingKeys: String, CodingKey {
        case basis, days, workouts, bodyMass, readableFrom, anchors, distrustedBefore
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        basis = try container.decode(Basis.self, forKey: .basis)
        let days = try container.decodeIfPresent([ActivityDay].self, forKey: .days) ?? []
        daysByDate = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { _, last in last })
        workouts = try container.decodeIfPresent([HealthWorkout].self, forKey: .workouts) ?? []
        bodyMass = try container.decodeIfPresent([HealthBodyMass].self, forKey: .bodyMass) ?? []
        readableFrom = try container.decodeIfPresent([HealthMetric: Date].self, forKey: .readableFrom) ?? [:]
        anchors = try container.decodeIfPresent([HealthMetric: HealthAnchor].self, forKey: .anchors) ?? [:]
        distrustedBefore = try container.decodeIfPresent(Date.self, forKey: .distrustedBefore)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(basis, forKey: .basis)
        try container.encode(days, forKey: .days)
        try container.encode(workouts, forKey: .workouts)
        try container.encode(bodyMass, forKey: .bodyMass)
        try container.encode(readableFrom, forKey: .readableFrom)
        try container.encode(anchors, forKey: .anchors)
        try container.encodeIfPresent(distrustedBefore, forKey: .distrustedBefore)
    }
}

/// Where the app keeps the snapshot: a protected file outside backups.
public protocol HealthCache: Sendable {
    /// `nil` when nothing usable is stored, including a file this version cannot decode: a refetch replaces it.
    /// Throws only when the snapshot cannot be read right now, for example while the phone is locked.
    func load() async throws -> HealthSnapshot?
    /// Atomic. Totals and feed anchors become durable together, or neither does.
    func save(_ snapshot: HealthSnapshot) async throws
}

/// Reference cache for tests and previews.
public actor InMemoryHealthCache: HealthCache {
    public private(set) var stored: HealthSnapshot?
    /// Set by tests to prove that a failed save loses no change.
    public var failure: Error?

    public init(_ stored: HealthSnapshot? = nil) { self.stored = stored }

    public func setFailure(_ error: Error?) { failure = error }

    public func load() throws -> HealthSnapshot? {
        if let failure { throw failure }
        return stored
    }

    public func save(_ snapshot: HealthSnapshot) throws {
        if let failure { throw failure }
        stored = snapshot
    }
}
