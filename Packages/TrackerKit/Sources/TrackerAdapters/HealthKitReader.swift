#if os(iOS)
import Foundation
import HealthKit
import TrackerDomain

/// Reads Apple Health. It never asks to write, and nothing it returns leaves the device.
public struct HealthKitReader: HealthReading {
    private let store: HKHealthStore

    public init(store: HKHealthStore = HKHealthStore()) { self.store = store }

    public var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    public func requestAccess(to metrics: Set<HealthMetric>) async throws {
        try await translatingErrors {
            try await store.requestAuthorization(toShare: [], read: Set(metrics.map(\.objectType)))
        }
    }

    public func earliestReadableDates(for metrics: Set<HealthMetric>) async throws -> [HealthMetric: Date] {
        guard #available(iOS 27.0, *) else { return [:] }
        let dates = try await translatingErrors {
            try await store.earliestAuthorizedSampleDate(for: Set(metrics.map(\.objectType)))
        }
        return Dictionary(uniqueKeysWithValues: metrics.compactMap { metric in dates[metric.objectType].map { (metric, $0) } })
    }

    // MARK: Day totals

    /// Health merges phone and watch itself. Sources are never read one by one, because their sum would count the
    /// same steps twice.
    public func dayTotals(
        of metrics: Set<HealthMetric>, over range: DayRange, in calendar: ReportingCalendar
    ) async throws -> [HealthDayTotal] {
        try await translatingErrors {
            try await withThrowingTaskGroup(of: [HealthDayTotal].self) { group in
                for metric in metrics {
                    guard let quantity = metric.quantity else { continue }
                    for run in Self.runs(of: range, in: calendar) {
                        group.addTask { try await totals(of: metric, quantity, over: run) }
                    }
                }
                return try await group.reduce(into: []) { $0 += $1 }
            }
        }
    }

    /// Neighbouring days of equal length. Health would otherwise split days in the phone's zone, which can differ
    /// from the diary's, and a day with a clock change lasts 23 or 25 hours.
    struct Run: Equatable {
        var days: [(date: LocalDate, interval: Range<Date>)]
        let length: TimeInterval

        static func == (left: Run, right: Run) -> Bool {
            left.length == right.length && left.days.map(\.interval) == right.days.map(\.interval)
        }
    }

    static func runs(of range: DayRange, in calendar: ReportingCalendar) -> [Run] {
        var runs: [Run] = []
        for date in range.days {
            let interval = calendar.interval(of: date)
            let length = interval.upperBound.timeIntervalSince(interval.lowerBound)
            if runs.last?.length == length {
                runs[runs.count - 1].days.append((date, interval))
            } else {
                runs.append(Run(days: [(date, interval)], length: length))
            }
        }
        return runs
    }

    private func totals(
        of metric: HealthMetric, _ quantity: (type: HKQuantityType, unit: HKUnit), over run: Run
    ) async throws -> [HealthDayTotal] {
        guard let first = run.days.first, let last = run.days.last else { return [] }
        let samples = HKQuery.predicateForSamples(withStart: first.interval.lowerBound, end: last.interval.upperBound)
        let collection = try await HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: quantity.type, predicate: samples),
            options: [.cumulativeSum, .duration, .mostRecent], anchorDate: first.interval.lowerBound,
            intervalComponents: DateComponents(second: Int(run.length))
        ).result(for: store)

        var totals: [HealthDayTotal] = []
        for (date, interval) in run.days {
            // The middle of the day cannot fall into a neighbouring bucket.
            let middle = interval.lowerBound.addingTimeInterval(run.length / 2)
            guard let day = collection.statistics(for: middle), let sum = day.sumQuantity(),
                  let value = Rational(measured: sum.doubleValue(for: quantity.unit)) else { continue }
            totals.append(HealthDayTotal(
                metric, on: date, value: value,
                // Only resting energy decides whether a day is complete, so only it needs the extra query.
                firstSample: metric == .restingEnergy ? try await firstSample(of: quantity.type, in: interval) : nil,
                lastSample: day.mostRecentQuantityDateInterval().map { min($0.end, interval.upperBound) },
                covered: day.duration()?.doubleValue(for: .second())
            ))
        }
        return totals
    }

    private func firstSample(of type: HKQuantityType, in interval: Range<Date>) async throws -> Date? {
        let samples = HKQuery.predicateForSamples(withStart: interval.lowerBound, end: interval.upperBound)
        let first = try await HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: samples)], sortDescriptors: [SortDescriptor(\.startDate)],
            limit: 1
        ).result(for: store).first
        return first.map { max($0.startDate, interval.lowerBound) }
    }

    // MARK: Samples

    public func workouts(overlapping interval: Range<Date>) async throws -> [HealthWorkout] {
        let samples = HKQuery.predicateForSamples(withStart: interval.lowerBound, end: interval.upperBound)
        let found = try await translatingErrors {
            try await HKSampleQueryDescriptor(
                predicates: [.workout(samples)], sortDescriptors: [SortDescriptor(\.startDate)]
            ).result(for: store)
        }
        return found.map { workout in
            HealthWorkout(
                id: workout.uuid, start: workout.startDate, end: workout.endDate,
                activityCode: Int(workout.workoutActivityType.rawValue),
                kilocalories: workout.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()
                    .flatMap { Rational(measured: $0.doubleValue(for: .kilocalorie())) },
                meters: Self.meters(in: workout.allStatistics), recordedTime: workout.duration
            )
        }
    }

    /// The legs of a swim, a ride and a run add up. A run also has a stride length and an oscillation in metres, but
    /// those are averages and have no sum.
    static func meters(in statistics: [HKQuantityType: HKStatistics]) -> Rational? {
        let legs = statistics.filter { $0.key.is(compatibleWith: .meter()) }.compactMap { $0.value.sumQuantity() }
            .compactMap { Rational(measured: $0.doubleValue(for: .meter())) }
        return legs.isEmpty ? nil : legs.sum()
    }

    public func bodyMass(in interval: Range<Date>) async throws -> [HealthBodyMass] {
        let samples = HKQuery.predicateForSamples(
            withStart: interval.lowerBound, end: interval.upperBound, options: .strictStartDate
        )
        return try await translatingErrors {
            try await HKSampleQueryDescriptor(
                predicates: [.quantitySample(type: HKQuantityType(.bodyMass), predicate: samples)],
                sortDescriptors: [SortDescriptor(\.startDate)]
            ).result(for: store)
        }.compactMap { sample in
            Rational(measured: sample.quantity.doubleValue(for: .gramUnit(with: .kilo)))
                .map { HealthBodyMass(id: sample.uuid, instant: sample.startDate, kilograms: $0) }
        }
    }

    // MARK: Changes

    public func changes(
        in metrics: Set<HealthMetric>, since anchors: [HealthMetric: HealthAnchor]
    ) -> AsyncThrowingStream<HealthChange, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await translatingErrors {
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            for metric in metrics {
                                group.addTask {
                                    try await follow(metric, since: anchors[metric]) { continuation.yield($0) }
                                }
                            }
                            try await group.waitForAll()
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// More changes than this are not looked at one by one. It is about three days of a watch, and reading a few days
    /// again is quicker than going through more.
    private static let mostChanges = 5000

    private func follow(
        _ metric: HealthMetric, since stored: HealthAnchor?, _ deliver: @Sendable (HealthChange) -> Void
    ) async throws {
        var samples = HKSamplePredicate<HKSample>.sample(type: metric.sampleType)
        var position = stored?.queryAnchor
        if let last = position {
            let missed = try await changes(to: samples, after: last)
            if let missed { Self.report(missed, of: metric, deliver) }
            position = missed?.newAnchor
        }
        if position == nil {
            // Replaying years of samples would be slow and pointless: past days are read as totals. Health does not say
            // where its feed stands now, but the newest samples do.
            let yesterday = HKQuery.predicateForSamples(withStart: .now.addingTimeInterval(-86_400), end: nil)
            let recent = HKSamplePredicate<HKSample>.sample(type: metric.sampleType, predicate: yesterday)
            let newest = try await HKAnchoredObjectQueryDescriptor(predicates: [recent], anchor: nil).result(for: store).newAnchor
            position = try await changes(to: samples, after: newest)?.newAnchor
            if position == nil {
                // Without a sample since yesterday that can be the very beginning. Then nothing older is followed.
                (samples, position) = (recent, newest)
            }
            deliver(HealthChange(metric, [], anchor: position.flatMap(HealthAnchor.init)))
        }
        let updates = HKAnchoredObjectQueryDescriptor(predicates: [samples], anchor: position).results(for: store)
        for try await update in updates { Self.report(update, of: metric, deliver) }
    }

    /// Everything after the position, or `nil` when that is too much.
    private func changes(
        to samples: HKSamplePredicate<HKSample>, after position: HKQueryAnchor
    ) async throws -> HKAnchoredObjectQueryDescriptor<HKSample>.Result? {
        let found = try await HKAnchoredObjectQueryDescriptor(
            predicates: [samples], anchor: position, limit: Self.mostChanges
        ).result(for: store)
        return found.addedSamples.count + found.deletedObjects.count < Self.mostChanges ? found : nil
    }

    /// Delivers nothing when nothing changed, which is what the first answer of a query often says.
    private static func report(
        _ update: HKAnchoredObjectQueryDescriptor<HKSample>.Result, of metric: HealthMetric, _ deliver: (HealthChange) -> Void
    ) {
        let effects = spans(of: update.addedSamples.map { $0.startDate...max($0.startDate, $0.endDate) })
            .map(HealthChange.Effect.added) + update.deletedObjects.map { .deleted($0.uuid) }
        if !effects.isEmpty { deliver(HealthChange(metric, effects, anchor: HealthAnchor(update.newAnchor))) }
    }

    /// Joins samples that lie close together. A synced watch delivers thousands at once, and only the days matter.
    static func spans(of samples: [ClosedRange<Date>], gap: TimeInterval = 3600) -> [ClosedRange<Date>] {
        var spans: [ClosedRange<Date>] = []
        for sample in samples.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = spans.last, sample.lowerBound.timeIntervalSince(last.upperBound) <= gap {
                spans[spans.count - 1] = last.lowerBound...max(last.upperBound, sample.upperBound)
            } else {
                spans.append(sample)
            }
        }
        return spans
    }

    // MARK: In the background

    public func wakeUps(for metrics: Set<HealthMetric>, _ refresh: @escaping @Sendable () async -> Void) async {
        guard isAvailable else { return }
        await withTaskGroup(of: Void.self) { group in
            for metric in metrics { group.addTask { await observe(metric.sampleType, refresh) } }
            for metric in HealthMetric.allCases {
                // Fails without the entitlement for background delivery. Then the app reads only while it is open.
                if metrics.contains(metric) {
                    try? await store.enableBackgroundDelivery(for: metric.objectType, frequency: .hourly)
                } else {
                    try? await store.disableBackgroundDelivery(for: metric.objectType)
                }
            }
        }
    }

    /// Keeps one observer query running until the task is cancelled.
    private func observe(_ type: HKSampleType, _ refresh: @escaping @Sendable () async -> Void) async {
        while !Task.isCancelled {
            let (failure, fail) = AsyncStream<Void>.makeStream()
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, answer, error in
                // Safe to call from any thread. The header only does not say so.
                nonisolated(unsafe) let answer = answer
                Task {
                    if error == nil { await refresh() }
                    answer()
                    if error != nil { fail.finish() }
                }
            }
            store.execute(query)
            for await _ in failure {}
            store.stop(query)
            // A query that starts while the phone is locked can fail. Without a new one the next call would find nobody.
            try? await Task.sleep(for: .seconds(300))
        }
    }

    // MARK: Errors

    private func translatingErrors<Value>(_ work: () async throws -> Value) async throws -> Value {
        do {
            return try await work()
        } catch let error as HKError {
            throw HealthReadError(error)
        }
    }
}

extension HealthReadError {
    init(_ error: HKError) {
        self = switch error.code {
        case .errorHealthDataUnavailable, .errorHealthDataRestricted: .unavailable
        case .errorDatabaseInaccessible: .deviceLocked
        case .errorAuthorizationNotDetermined: .accessNotRequested
        default: .failed(code: error.errorCode)
        }
    }
}

extension HealthMetric {
    /// Type and unit of a metric that is summed per day.
    var quantity: (type: HKQuantityType, unit: HKUnit)? {
        switch self {
        case .activeEnergy: (HKQuantityType(.activeEnergyBurned), .kilocalorie())
        case .restingEnergy: (HKQuantityType(.basalEnergyBurned), .kilocalorie())
        case .steps: (HKQuantityType(.stepCount), .count())
        case .exerciseMinutes: (HKQuantityType(.appleExerciseTime), .minute())
        case .workouts, .bodyMass: nil
        }
    }

    var sampleType: HKSampleType {
        switch self {
        case .workouts: .workoutType()
        case .bodyMass: HKQuantityType(.bodyMass)
        case .activeEnergy, .restingEnergy, .steps, .exerciseMinutes: quantity?.type ?? .workoutType()
        }
    }

    var objectType: HKObjectType { sampleType }
}

extension HealthAnchor {
    init?(_ anchor: HKQueryAnchor) {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true) else {
            return nil
        }
        self.init(data)
    }

    /// `nil` for data another version wrote. The feed then starts at the present again.
    var queryAnchor: HKQueryAnchor? { try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data) }
}
#endif
