import Foundation

/// Scripted stand-in for Apple Health, for tests and previews. Never ship it as a data source.
///
/// It holds samples and derives day totals from them, so a late import or a deletion behaves like the real
/// store: the total simply becomes a different number the next time it is read.
public final class FakeHealthReader: HealthReading, @unchecked Sendable {
    public struct Sample: Sendable, Hashable, Identifiable {
        public var id: UUID
        public var metric: HealthMetric
        public var span: ClosedRange<Date>
        public var value: Rational

        public init(id: UUID = UUID(), _ metric: HealthMetric, _ value: Rational, over span: ClosedRange<Date>) {
            self.id = id
            self.metric = metric
            self.span = span
            self.value = value
        }
    }

    fileprivate struct Listener {
        let metrics: Set<HealthMetric>
        let feed: AsyncThrowingStream<HealthChange, Error>.Continuation
    }

    fileprivate struct State {
        var samples: [UUID: Sample] = [:]
        var workouts: [UUID: HealthWorkout] = [:]
        var bodyMass: [UUID: HealthBodyMass] = [:]
        var failure: HealthReadError?
        var hiddenMetrics: Set<HealthMetric> = []
        var readableFrom: [HealthMetric: Date] = [:]
        var requestedMetrics: Set<HealthMetric> = []
        var readRanges: [DayRange] = []
        /// Every change so far. An anchor is a position in this list.
        var log: [HealthChange] = []
        var listeners: [UUID: Listener] = [:]
        var wokenFor: Set<HealthMetric> = []
        var refresh: (@Sendable () async -> Void)?
    }

    public let isAvailable: Bool
    private let lock = NSLock()
    private var state = State()

    public init(isAvailable: Bool = true) { self.isAvailable = isAvailable }

    // MARK: Script

    /// Thrown by every read while set. `.deviceLocked` simulates a locked phone.
    public var failure: HealthReadError? {
        get { lock.withLock { state.failure } }
        set { lock.withLock { state.failure = newValue } }
    }

    /// Metrics that return nothing, exactly like a refusal or an empty store.
    public var hiddenMetrics: Set<HealthMetric> {
        get { lock.withLock { state.hiddenMetrics } }
        set { lock.withLock { state.hiddenMetrics = newValue } }
    }

    /// Simulates a person who shares only recent history.
    public var readableFrom: [HealthMetric: Date] {
        get { lock.withLock { state.readableFrom } }
        set { lock.withLock { state.readableFrom = newValue } }
    }

    public var requestedMetrics: Set<HealthMetric> { lock.withLock { state.requestedMetrics } }

    /// Every range read so far, oldest first.
    public var readRanges: [DayRange] { lock.withLock { state.readRanges } }

    public func add(_ sample: Sample) {
        change(sample.metric, .added(sample.span)) { $0.samples[sample.id] = sample }
    }

    public func add(_ workout: HealthWorkout) {
        change(.workouts, .added(workout.start...workout.end)) { $0.workouts[workout.id] = workout }
    }

    public func add(_ mass: HealthBodyMass) {
        change(.bodyMass, .added(mass.instant...mass.instant)) { $0.bodyMass[mass.id] = mass }
    }

    /// Removes a sample, workout or weight. As in Health, listeners learn only its identifier.
    public func delete(_ id: UUID) {
        let metric: HealthMetric? = lock.withLock {
            if let sample = state.samples[id] { return sample.metric }
            if state.workouts[id] != nil { return .workouts }
            return state.bodyMass[id] == nil ? nil : .bodyMass
        }
        guard let metric else { return }
        change(metric, .deleted(id)) {
            $0.samples[id] = nil
            $0.workouts[id] = nil
            $0.bodyMass[id] = nil
        }
    }

    /// Reports a change without details, or breaks the feed for everyone listening.
    public func announceUnknownChange(in metric: HealthMetric) { change(metric, .unknown) { _ in } }

    public func breakFeed(with error: HealthReadError) {
        let feeds = lock.withLock {
            defer { state.listeners = [:] }
            return state.listeners.values.map(\.feed)
        }
        for feed in feeds { feed.finish(throwing: error) }
    }

    /// Metrics the app is woken for at the moment.
    public var wokenFor: Set<HealthMetric> { lock.withLock { state.wokenFor } }

    /// Wakes the app the way Health does after a change, and waits for the answer. False when nobody listens.
    public func wakeApp() async -> Bool {
        guard let refresh = lock.withLock({ state.refresh }) else { return false }
        await refresh()
        return true
    }

    private func change(_ metric: HealthMetric, _ effect: HealthChange.Effect, _ edit: (inout State) -> Void) {
        lock.withLock {
            edit(&state)
            state.log.append(HealthChange(metric, [effect]))
            let change = HealthChange(metric, [effect], anchor: state.anchor)
            state.log[state.log.count - 1] = change
            for listener in state.listeners.values where listener.metrics.contains(metric) {
                listener.feed.yield(change)
            }
        }
    }

    // MARK: HealthReading

    public func requestAccess(to metrics: Set<HealthMetric>) async throws {
        guard isAvailable else { throw HealthReadError.unavailable }
        lock.withLock { state.requestedMetrics.formUnion(metrics) }
    }

    public func dayTotals(
        of metrics: Set<HealthMetric>, over range: DayRange, in calendar: ReportingCalendar
    ) async throws -> [HealthDayTotal] {
        try read { state in
            state.readRanges.append(range)
            return range.days.flatMap { date in
                metrics.filter(\.isDailyTotal).compactMap { metric in
                    state.total(of: metric, on: date, within: calendar.interval(of: date))
                }
            }
        }
    }

    public func workouts(overlapping interval: Range<Date>) async throws -> [HealthWorkout] {
        try read { state in
            state.visible(state.workouts.values, .workouts, \.start).filter { $0.touches(interval) }
        }
    }

    public func bodyMass(in interval: Range<Date>) async throws -> [HealthBodyMass] {
        try read { state in
            state.visible(state.bodyMass.values, .bodyMass, \.instant).filter { interval.contains($0.instant) }
        }
    }

    public func earliestReadableDates(for metrics: Set<HealthMetric>) async throws -> [HealthMetric: Date] {
        try read { state in state.readableFrom.filter { metrics.contains($0.key) } }
    }

    public func changes(
        in metrics: Set<HealthMetric>, since anchors: [HealthMetric: HealthAnchor]
    ) -> AsyncThrowingStream<HealthChange, Error> {
        AsyncThrowingStream { feed in
            let id = UUID()
            lock.withLock {
                let positions = anchors.compactMapValues { Int(String(decoding: $0.data, as: UTF8.self)) }
                for metric in HealthMetric.allCases where metrics.contains(metric) && positions[metric] == nil {
                    feed.yield(HealthChange(metric, [], anchor: state.anchor))
                }
                for (index, change) in state.log.enumerated() where metrics.contains(change.metric) {
                    if let position = positions[change.metric], index >= position { feed.yield(change) }
                }
                state.listeners[id] = Listener(metrics: metrics, feed: feed)
            }
            feed.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { self.state.listeners[id] = nil }
            }
        }
    }

    public func wakeUps(for metrics: Set<HealthMetric>, _ refresh: @escaping @Sendable () async -> Void) async {
        lock.withLock { (state.wokenFor, state.refresh) = (metrics, metrics.isEmpty ? nil : refresh) }
        guard !metrics.isEmpty else { return }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        lock.withLock { (state.wokenFor, state.refresh) = ([], nil) }
    }

    private func read<T>(_ body: (inout State) throws -> T) throws -> T {
        guard isAvailable else { throw HealthReadError.unavailable }
        return try lock.withLock {
            if let failure = state.failure { throw failure }
            return try body(&state)
        }
    }
}

extension FakeHealthReader.State {
    var anchor: HealthAnchor { HealthAnchor(Data(String(log.count).utf8)) }

    func visible<T>(_ items: some Sequence<T>, _ metric: HealthMetric, _ start: (T) -> Date) -> [T] {
        if hiddenMetrics.contains(metric) { return [] }
        guard let from = readableFrom[metric] else { return Array(items) }
        return items.filter { start($0) >= from }
    }

    /// A sample across midnight is shared between both days in proportion to time.
    func total(of metric: HealthMetric, on date: LocalDate, within day: Range<Date>) -> HealthDayTotal? {
        var value: Rational = 0
        var parts: [ClosedRange<Date>] = []
        for sample in visible(samples.values, metric, \.span.lowerBound) where sample.metric == metric {
            let span = sample.span
            let start = max(span.lowerBound, day.lowerBound), end = min(span.upperBound, day.upperBound)
            let isInstant = span.lowerBound == span.upperBound
            guard isInstant ? day.contains(span.lowerBound) : start < end else { continue }
            let whole = Int(span.upperBound.timeIntervalSince(span.lowerBound).rounded())
            let inside = Int(end.timeIntervalSince(start).rounded())
            value += whole == 0 ? sample.value : sample.value * Rational(inside, whole)
            parts.append(start...end)
        }
        guard let first = parts.map(\.lowerBound).min(), let last = parts.map(\.upperBound).max() else { return nil }
        var covered: TimeInterval = 0
        var reached = first
        for part in parts.sorted(by: { $0.lowerBound < $1.lowerBound }) where part.upperBound > reached {
            covered += part.upperBound.timeIntervalSince(max(reached, part.lowerBound))
            reached = part.upperBound
        }
        return HealthDayTotal(metric, on: date, value: value, firstSample: first, lastSample: last, covered: covered)
    }
}
