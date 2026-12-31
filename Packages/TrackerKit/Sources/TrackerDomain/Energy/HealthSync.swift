import Foundation

public enum HealthSyncTrigger: Sendable, Hashable {
    case launch
    case foreground
    /// The person asked for fresh numbers while this range was on screen.
    case refresh(DayRange)
    /// A range came on screen. Only days that were never read, or may be out of date, are read.
    case show(DayRange)
    case change(HealthChange)
}

/// Days to read again. Always whole days, because a day's totals are replaced and never adjusted.
public struct HealthSyncPlan: Sendable, Hashable {
    public internal(set) var days: Set<LocalDate> = []
    /// Something changed at an unknown time. Days outside this plan are read again before they are next shown.
    public internal(set) var distrustsOtherDays = false

    /// The days as contiguous runs, oldest first, ready for one query each.
    public var ranges: [DayRange] {
        var result: [DayRange] = []
        for day in days.sorted() {
            if let last = result.last, last.end == day {
                result[result.count - 1] = DayRange(start: last.start, end: day.adding(days: 1))
            } else {
                result.append(DayRange(day: day))
            }
        }
        return result
    }

    mutating func formUnion(_ other: HealthSyncPlan) {
        days.formUnion(other.days)
        distrustsOtherDays = distrustsOtherDays || other.distrustsOtherDays
    }
}

/// Decides which days to read again. Pure: it looks at the snapshot and the clock and touches nothing.
public struct HealthSyncPlanner: Sendable, Hashable {
    /// Days before today that are read at launch. A watch can deliver several days late.
    public var launchDays: Int
    /// Days before today that are read whenever the app comes to the front.
    public var foregroundDays: Int
    /// Days before today that are read at once after a deletion without a date. The default covers this
    /// month and the one it is compared with.
    public var rescanDays: Int

    public init(launchDays: Int = 7, foregroundDays: Int = 1, rescanDays: Int = 62) {
        self.launchDays = launchDays
        self.foregroundDays = foregroundDays
        self.rescanDays = rescanDays
    }

    public func plan(for trigger: HealthSyncTrigger, snapshot: HealthSnapshot, now: Date) -> HealthSyncPlan {
        let calendar = snapshot.basis.calendar
        let today = calendar.localDate(of: now)
        func recent(_ days: Int) -> Set<LocalDate> {
            Set(DayRange(start: today.adding(days: -days), end: today.adding(days: 1)).days)
        }
        /// Days that were still running when they were last read.
        var unfinished: [LocalDate] {
            snapshot.days.filter { $0.limits.contains(.readBeforeDayEnded) }.map(\.date)
        }
        var plan = HealthSyncPlan()
        // Nothing imported yet, or the zone or the chosen metrics changed.
        if snapshot.days.isEmpty { plan.days = recent(launchDays) }
        switch trigger {
        case .launch:
            plan.days.formUnion(recent(launchDays).union(unfinished))
        case .foreground:
            plan.days.formUnion(recent(foregroundDays).union(unfinished))
        case .refresh(let range):
            plan.days.formUnion(recent(foregroundDays).union(unfinished).union(range.days))
        case .show(let range):
            plan.days.formUnion(range.days.filter(snapshot.needsReading))
        case .change(let change):
            // A feed opened earlier can still report a metric that was disconnected since.
            guard snapshot.basis.metrics.contains(change.metric) else { break }
            // Storing an anchor claims that everything before it has been read. Where a feed starts, the anchor can
            // be younger than the last read, so nothing imported earlier is taken for granted.
            if change.anchor != nil, change.effects.isEmpty || snapshot.anchors[change.metric] == nil {
                plan.days.formUnion(recent(launchDays))
                plan.distrustsOtherDays = true
            }
            for effect in change.effects {
                let span: ClosedRange<Date>? = switch effect {
                case .added(let span): span
                case .deleted(let id): snapshot.span(ofSample: id)
                case .unknown: nil
                }
                guard let span else {
                    plan.days.formUnion(recent(rescanDays))
                    plan.distrustsOtherDays = true
                    continue
                }
                let touched = DayRange(
                    start: calendar.localDate(of: span.lowerBound),
                    end: calendar.localDate(of: span.upperBound).adding(days: 1)
                )
                // An older day nobody has looked at yet is read when it is first shown.
                let firstRecent = today.adding(days: -launchDays)
                plan.days.formUnion(touched.days.filter { $0 >= firstRecent || snapshot[$0] != nil })
            }
        }
        plan.days = plan.days.filter { $0 <= today }
        return plan
    }
}

/// Keeps the snapshot in step with Health.
///
/// The order is fixed: read, replace whole days, store, and only then move the feed anchor. When any step
/// fails, the stored totals and the anchor stay as they were and the change is processed again later.
public actor HealthSync {
    /// The system woke the app before anything was ever read, so nobody knows the zone yet.
    struct NothingReadYet: Error {}

    private let reader: any HealthReading
    private let cache: any HealthCache
    private let clock: any TimeSource
    private let planner: HealthSyncPlanner
    /// `nil` until the diary is open. See `wantedBasis`.
    private var basis: HealthSnapshot.Basis?
    private var snapshot: HealthSnapshot?
    /// Changes that were delivered but not stored yet.
    private var unprocessed: [HealthChange] = []
    private var lastJob: Task<Void, Never>?

    /// Leave out the basis when the system started the app in the background and the diary is not open yet.
    public init(
        reader: any HealthReading, cache: any HealthCache, clock: any TimeSource, basis: HealthSnapshot.Basis? = nil,
        planner: HealthSyncPlanner = HealthSyncPlanner()
    ) {
        self.reader = reader
        self.cache = cache
        self.clock = clock
        self.basis = basis
        self.planner = planner
    }

    /// Call after the reporting zone or the chosen metrics changed. The next sync starts from an empty snapshot.
    public func use(_ basis: HealthSnapshot.Basis) { self.basis = basis }

    /// What was imported earlier, without touching Health. Empty when it was grouped in another zone.
    public func imported() async throws -> HealthSnapshot {
        try await inOrder { try await self.current(for: self.wantedBasis()) }
    }

    /// Reads what the trigger calls for, stores it and returns the result.
    @discardableResult
    public func sync(_ trigger: HealthSyncTrigger) async throws -> HealthSnapshot {
        try await inOrder { try await self.perform(trigger) }
    }

    /// Reads recent days because the system woke the app. Health reports every metric on its own, so several calls
    /// arrive together. A read that began after a call has seen everything it was about, so they share one.
    /// - Parameter arrived: When the call came, if that was earlier than now.
    @discardableResult
    public func wakeUp(at arrived: Date? = nil) async throws -> HealthSnapshot {
        let arrived = arrived ?? clock.now
        return try await inOrder {
            if let read = try await self.recentDays(readSince: arrived) { return read }
            return try await self.perform(.foreground)
        }
    }

    /// Processes live changes until the surrounding task is cancelled or the feed breaks. A change that cannot
    /// be stored now, for example because the phone is locked, is included in the next sync of any kind.
    /// Start it again after `use(_:)`, because the feed belongs to the metrics it was opened with.
    public func followChanges(
        _ received: @Sendable (Result<HealthSnapshot, any Error>) async -> Void
    ) async throws {
        let start = try await imported()
        for try await change in reader.changes(in: start.basis.metrics, since: start.anchors) {
            do {
                await received(.success(try await sync(.change(change))))
            } catch {
                await received(.failure(error))
            }
        }
    }

    // MARK: One at a time

    /// Two overlapping syncs could store older totals over newer ones, so each waits for the one before it.
    private func inOrder(
        _ job: @escaping @Sendable () async throws -> HealthSnapshot
    ) async throws -> HealthSnapshot {
        let previous = lastJob
        let task = Task {
            await previous?.value
            return try await job()
        }
        lastJob = Task { _ = await task.result }
        return try await task.value
    }

    /// What the diary needs, or what was read last as long as nobody has opened it.
    private func wantedBasis() async throws -> HealthSnapshot.Basis {
        if let basis { return basis }
        if snapshot == nil { snapshot = try await cache.load() }
        guard let last = snapshot?.basis else { throw NothingReadYet() }
        return last
    }

    /// The snapshot, if today was read at this moment or later.
    private func recentDays(readSince instant: Date) async throws -> HealthSnapshot? {
        let basis = try await wantedBasis()
        guard let snapshot, snapshot.basis == basis,
              let today = snapshot[basis.calendar.localDate(of: instant)], today.refreshedAt >= instant else { return nil }
        return snapshot
    }

    private func current(for basis: HealthSnapshot.Basis) async throws -> HealthSnapshot {
        if snapshot == nil { snapshot = try await cache.load() }
        if let snapshot, snapshot.basis == basis { return snapshot }
        var fresh = HealthSnapshot(basis: basis)
        // Anchors say which samples were processed, not how they were grouped, so they stay valid.
        fresh.anchors = (snapshot?.anchors ?? [:]).filter { basis.metrics.contains($0.key) }
        return fresh
    }

    private func perform(_ trigger: HealthSyncTrigger) async throws -> HealthSnapshot {
        // Taken before reading: totals can only be newer than this, never older.
        let startedAt = clock.now
        if case .change(let change) = trigger { unprocessed.append(change) }
        guard reader.isAvailable else { throw HealthReadError.unavailable }

        let basis = try await wantedBasis()
        var next = try await current(for: basis), plan = HealthSyncPlan()
        for change in unprocessed { plan.formUnion(planner.plan(for: .change(change), snapshot: next, now: startedAt)) }
        // Set before the trigger is planned: the day that somebody opens now may be one of those in doubt.
        if plan.distrustsOtherDays { next.distrustedBefore = startedAt }
        plan.formUnion(planner.plan(for: trigger, snapshot: next, now: startedAt))

        if !plan.days.isEmpty {
            next.readableFrom = try await reader.earliestReadableDates(for: basis.metrics)
        }
        for range in plan.ranges {
            let interval = basis.calendar.interval(of: range)
            let totals = try await reader.dayTotals(
                of: basis.metrics.filter(\.isDailyTotal), over: range, in: basis.calendar
            )
            let workouts = basis.metrics.contains(.workouts) ? try await reader.workouts(overlapping: interval) : []
            let bodyMass = basis.metrics.contains(.bodyMass) ? try await reader.bodyMass(in: interval) : []
            next.replace(range, totals: totals, workouts: workouts, bodyMass: bodyMass, refreshedAt: startedAt)
        }
        for change in unprocessed {
            guard let anchor = change.anchor, basis.metrics.contains(change.metric) else { continue }
            next.anchors[change.metric] = anchor
        }
        if next != snapshot { try await cache.save(next) }
        snapshot = next
        unprocessed.removeAll()
        return next
    }
}
