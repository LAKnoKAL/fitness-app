import Foundation
import Testing
@testable import TrackerDomain

private let allMetrics = Set(HealthMetric.allCases)

private extension FakeHealthReader {
    /// Resting energy in even steps around the clock plus one block of active energy, like a worn watch.
    /// Returns the identifier of the active block.
    @discardableResult
    func wear(_ iso: String, resting: Rational = 2000, active: Rational = 600, in calendar: ReportingCalendar = kyiv) -> UUID {
        let interval = calendar.interval(of: day(iso))
        let step = interval.upperBound.timeIntervalSince(interval.lowerBound) / 24
        for hour in 0..<24 {
            let start = interval.lowerBound.addingTimeInterval(Double(hour) * step)
            add(Sample(.restingEnergy, resting / 24, over: start...start.addingTimeInterval(step)))
        }
        let block = Sample(.activeEnergy, active, over: at(iso, "10:00", calendar)...at(iso, "18:00", calendar))
        add(block)
        return block.id
    }
}

private struct Rig {
    let reader = FakeHealthReader()
    let cache = InMemoryHealthCache()
    let clock: TestClock
    let sync: HealthSync

    init(now: Date, metrics: Set<HealthMetric> = allMetrics, zone: String = "Europe/Kyiv") {
        clock = TestClock(now)
        sync = HealthSync(reader: reader, cache: cache, clock: clock,
                          basis: HealthSnapshot.Basis(zoneID: zone, metrics: metrics))
    }

    /// The same cache and Health store seen by a freshly launched app.
    func relaunch(zone: String = "Europe/Kyiv", metrics: Set<HealthMetric> = allMetrics) -> HealthSync {
        HealthSync(reader: reader, cache: cache, clock: clock, basis: HealthSnapshot.Basis(zoneID: zone, metrics: metrics))
    }
}

/// Lets a test hold a task at one point.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }
}

/// Holds back the result of its first read, like a query over a large Health store.
private struct SlowReader: HealthReading {
    let base: FakeHealthReader
    let hasRead = Gate(), mayReturn = Gate()

    var isAvailable: Bool { base.isAvailable }
    func requestAccess(to metrics: Set<HealthMetric>) async throws { try await base.requestAccess(to: metrics) }

    func dayTotals(
        of metrics: Set<HealthMetric>, over range: DayRange, in calendar: ReportingCalendar
    ) async throws -> [HealthDayTotal] {
        let isFirst = base.readRanges.isEmpty
        let totals = try await base.dayTotals(of: metrics, over: range, in: calendar)
        if isFirst {
            await hasRead.open()
            await mayReturn.wait()
        }
        return totals
    }

    func workouts(overlapping interval: Range<Date>) async throws -> [HealthWorkout] {
        try await base.workouts(overlapping: interval)
    }

    func bodyMass(in interval: Range<Date>) async throws -> [HealthBodyMass] { try await base.bodyMass(in: interval) }

    func earliestReadableDates(for metrics: Set<HealthMetric>) async throws -> [HealthMetric: Date] {
        try await base.earliestReadableDates(for: metrics)
    }

    func changes(
        in metrics: Set<HealthMetric>, since anchors: [HealthMetric: HealthAnchor]
    ) -> AsyncThrowingStream<HealthChange, Error> {
        base.changes(in: metrics, since: anchors)
    }

    func wakeUps(for metrics: Set<HealthMetric>, _ refresh: @escaping @Sendable () async -> Void) async {
        await base.wakeUps(for: metrics, refresh)
    }
}

private func burn(_ snapshot: HealthSnapshot, _ iso: String) -> Rational? {
    snapshot[day(iso)].flatMap { EnergyMath.burn(resting: $0[.restingEnergy], active: $0[.activeEnergy]) }
}

private func workout(_ iso: String, _ from: String, to: String, endingOn end: String? = nil) -> HealthWorkout {
    HealthWorkout(start: at(iso, from), end: at(end ?? iso, to), activityCode: 50, kilocalories: 350)
}

@Suite struct HealthSyncTests {
    /// S09: 2600, still 2600 after a workout appears, 2400 after a deletion, and nothing piles up on reload.
    @Test func aWorkoutAddsNothingAndADeletionLowersTheTotal() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20", active: 400)
        let extra = FakeHealthReader.Sample(.activeEnergy, 200, over: at("2026-12-20", "19:00")...at("2026-12-20", "19:30"))
        rig.reader.add(extra)
        #expect(burn(try await rig.sync.sync(.launch), "2026-12-20") == 2600)

        // The workout's energy is already inside the day's active energy.
        let lifting = workout("2026-12-20", "18:00", to: "19:30")
        rig.reader.add(lifting)
        let withWorkout = try await rig.sync.sync(.change(HealthChange(.workouts, [.added(lifting.start...lifting.end)])))
        #expect(withWorkout.workouts.map(\.id) == [lifting.id])
        #expect(burn(withWorkout, "2026-12-20") == 2600)

        for _ in 0..<3 { try await rig.sync.sync(.refresh(DayRange(day: day("2026-12-20")))) }
        #expect(burn(try await rig.sync.imported(), "2026-12-20") == 2600)

        rig.reader.delete(extra.id)
        let afterDeletion = try await rig.sync.sync(.change(HealthChange(.activeEnergy, [.deleted(extra.id)])))
        #expect(burn(afterDeletion, "2026-12-20") == 2400)
        for _ in 0..<3 { try await rig.sync.sync(.refresh(DayRange(day: day("2026-12-20")))) }
        #expect(burn(try await rig.relaunch().sync(.launch), "2026-12-20") == 2400)
    }

    /// S10: the sheet was answered, nothing is readable. That is neither "denied" nor zero.
    @Test func anAnsweredRequestWithoutDataIsNoReadableData() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20")
        rig.reader.hiddenMetrics = allMetrics
        try await rig.reader.requestAccess(to: allMetrics)
        #expect(rig.reader.requestedMetrics == allMetrics)
        let snapshot = try await rig.sync.sync(.launch)
        #expect(!snapshot.hasReadableData)
        #expect(snapshot.lastRefresh == rig.clock.now, "It was read. There was just nothing to see")
        let yesterday = try #require(snapshot[day("2026-12-20")])
        for metric in HealthMetric.allCases { #expect(yesterday[metric] == .unavailable) }
    }

    @Test func aLateImportCompletesThePastDay() async throws {
        let rig = Rig(now: at("2026-12-20", "21:00"))
        rig.reader.add(.init(.restingEnergy, 1700, over: at("2026-12-20", "00:00")...at("2026-12-20", "20:50")))
        rig.reader.add(.init(.activeEnergy, 500, over: at("2026-12-20", "10:00")...at("2026-12-20", "20:00")))
        let evening = try await rig.sync.sync(.launch)
        #expect(evening[day("2026-12-20")]?.limits == [.readBeforeDayEnded])

        // Next morning the watch has not delivered the last hours yet.
        rig.clock.now = at("2026-12-21", "07:00")
        #expect(try await rig.sync.sync(.foreground)[day("2026-12-20")]?.limits == [.restingGaps])
        let late = FakeHealthReader.Sample(.restingEnergy, 300, over: at("2026-12-20", "20:50")...at("2026-12-21", "00:00"))
        rig.reader.add(late)
        #expect(burn(try await rig.sync.sync(.change(HealthChange(.restingEnergy, [.added(late.span)]))), "2026-12-20") == 2500)
    }

    @Test func aLockedPhoneKeepsTheOldTotalsAndTheChange() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20", active: 600)
        let before = try await rig.sync.sync(.launch)

        let added = FakeHealthReader.Sample(.activeEnergy, 100, over: at("2026-12-20", "20:00")...at("2026-12-20", "20:30"))
        rig.reader.add(added)
        rig.reader.failure = .deviceLocked
        let change = HealthChange(.activeEnergy, [.added(added.span)], anchor: HealthAnchor(Data([7])))
        await #expect(throws: HealthReadError.deviceLocked) { try await rig.sync.sync(.change(change)) }
        #expect(await rig.cache.stored == before, "Neither totals nor the anchor may move")
        #expect(try await rig.sync.imported() == before)

        // Any later sync picks the change up, even one that would not look at that day by itself.
        rig.reader.failure = nil
        rig.clock.now = at("2026-12-21", "09:05")
        let after = try await rig.sync.sync(.show(DayRange(day: day("2026-12-21"))))
        #expect(burn(after, "2026-12-20") == 2700)
        #expect(after.anchors[.activeEnergy] == HealthAnchor(Data([7])))
        #expect(await rig.cache.stored == after)
    }

    @Test func theAnchorWaitsUntilTotalsAreStored() async throws {
        struct DiskFull: Error {}
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20", active: 600)
        let before = try await rig.sync.sync(.launch)
        let added = FakeHealthReader.Sample(.activeEnergy, 100, over: at("2026-12-20", "20:00")...at("2026-12-20", "20:30"))
        rig.reader.add(added)
        await rig.cache.setFailure(DiskFull())
        let change = HealthChange(.activeEnergy, [.added(added.span)], anchor: HealthAnchor(Data([1])))
        await #expect(throws: DiskFull.self) { try await rig.sync.sync(.change(change)) }
        await rig.cache.setFailure(nil)
        #expect(await rig.cache.stored == before)
        #expect(try await rig.sync.imported() == before, "What is shown must not run ahead of what is stored")
        // The app dies here. The next launch still has the old anchor, so Health will deliver the change again.
        #expect(try await rig.relaunch().imported().anchors.isEmpty)
        // Without a crash the pending change is stored by the next sync.
        let after = try await rig.sync.sync(.foreground)
        #expect(burn(after, "2026-12-20") == 2700)
        #expect(after.anchors[.activeEnergy] == HealthAnchor(Data([1])))
    }

    @Test func anUnreadableCacheIsNotAnEmptyOne() async throws {
        struct Locked: Error {}
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20")
        let before = try await rig.sync.sync(.launch)
        let relaunched = rig.relaunch()
        await rig.cache.setFailure(Locked())
        await #expect(throws: Locked.self) { try await relaunched.sync(.launch) }
        await rig.cache.setFailure(nil)
        #expect(await rig.cache.stored == before)
        #expect(try await relaunched.imported() == before)
    }

    @Test func aNewZoneDiscardsEveryDay() async throws {
        let rig = Rig(now: at("2026-12-21", "12:00"))
        // 23:00 on the 19th in Kyiv is still the 19th in London, and so is 01:00 on the 20th.
        rig.reader.add(.init(.steps, 100, over: at("2026-12-20", "01:00")...at("2026-12-20", "01:00")))
        rig.reader.add(.init(.steps, 40, over: at("2026-12-19", "23:00")...at("2026-12-19", "23:00")))
        let night = at("2026-12-20", "01:00")
        let change = HealthChange(.steps, [.added(night...night)], anchor: HealthAnchor(Data([3])))
        let inKyiv = try await rig.sync.sync(.change(change))
        #expect(inKyiv[day("2026-12-20")]?[.steps].value == 100)
        #expect(inKyiv[day("2026-12-19")]?[.steps].value == 40)

        await rig.sync.use(HealthSnapshot.Basis(zoneID: "Europe/London", metrics: allMetrics))
        #expect(try await rig.sync.imported().days.isEmpty, "Old grouping must not be shown under the new zone")
        let inLondon = try await rig.sync.sync(.show(DayRange(day: day("2026-12-19"))))
        #expect(inLondon.basis.zoneID == "Europe/London")
        #expect(inLondon[day("2026-12-19")]?[.steps].value == 140)
        #expect(inLondon[day("2026-12-20")]?[.steps].value == nil)
        #expect(inLondon.anchors == inKyiv.anchors, "Samples stay processed, however they are grouped")
        #expect(try await rig.relaunch(zone: "Europe/London").imported() == inLondon)
    }

    @Test func changingTheChosenMetricsStartsOver() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"), metrics: [.steps])
        rig.reader.wear("2026-12-20")
        rig.reader.add(.init(.steps, 5000, over: at("2026-12-20", "10:00")...at("2026-12-20", "11:00")))
        let stepsOnly = try await rig.sync.sync(.launch)
        #expect(stepsOnly[day("2026-12-20")]?[.steps].value == 5000)
        #expect(stepsOnly[day("2026-12-20")]?[.activeEnergy] == .unavailable, "Not chosen, so never read")
        await rig.sync.use(HealthSnapshot.Basis(zoneID: "Europe/Kyiv", metrics: [.activeEnergy, .restingEnergy]))
        let energyOnly = try await rig.sync.sync(.foreground)
        #expect(burn(energyOnly, "2026-12-20") == 2600)
        #expect(energyOnly.days.allSatisfy { $0[.steps] == .unavailable })
    }

    @Test func aWorkoutAcrossMidnightIsForgottenOnBothDays() async throws {
        let rig = Rig(now: at("2026-12-21", "12:00"))
        let run = workout("2026-12-19", "23:30", to: "00:30", endingOn: "2026-12-20")
        rig.reader.add(run)
        #expect(try await rig.sync.sync(.launch).workouts == [run])
        rig.reader.delete(run.id)
        let read = rig.reader.readRanges.count
        let after = try await rig.sync.sync(.change(HealthChange(.workouts, [.deleted(run.id)])))
        #expect(after.workouts.isEmpty)
        #expect(rig.reader.readRanges.dropFirst(read) == [DayRange(start: day("2026-12-19"), end: day("2026-12-21"))])
        #expect(after.distrustedBefore == nil, "The workout was remembered, so nothing else is in doubt")
    }

    @Test func anUndatedDeletionIsCorrectedForOldDaysToo() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        let old = rig.reader.wear("2026-05-10", active: 600)
        try await rig.sync.sync(.launch)
        let may = DayRange(day: day("2026-05-10"))
        #expect(burn(try await rig.sync.sync(.show(may)), "2026-05-10") == 2600)
        let reads = rig.reader.readRanges.count
        try await rig.sync.sync(.show(may))
        #expect(rig.reader.readRanges.count == reads, "A finished day is not read twice")

        rig.reader.delete(old)
        rig.clock.now = at("2026-12-21", "09:10")
        let rescanned = try await rig.sync.sync(.change(HealthChange(.activeEnergy, [.deleted(old)])))
        #expect(rescanned.distrustedBefore == rig.clock.now)
        // May is outside the safe window. It is read again before it is shown.
        rig.clock.now = at("2026-12-21", "09:20")
        #expect(try await rig.sync.sync(.show(may))[day("2026-05-10")]?[.activeEnergy].value == nil)
    }

    /// The deletion arrived while the phone was locked, so it is still waiting when somebody opens the day.
    @Test func aWaitingDeletionReachesTheDayThatIsOpened() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-09-10", active: 600)
        let extra = FakeHealthReader.Sample(.activeEnergy, 200, over: at("2026-09-10", "19:00")...at("2026-09-10", "20:00"))
        rig.reader.add(extra)
        let september = DayRange(day: day("2026-09-10"))
        #expect(burn(try await rig.sync.sync(.show(september)), "2026-09-10") == 2800)

        rig.reader.failure = .deviceLocked
        rig.reader.delete(extra.id)
        rig.clock.now = at("2026-12-21", "09:10")
        let deletion = HealthChange(.activeEnergy, [.deleted(extra.id)])
        await #expect(throws: HealthReadError.deviceLocked) { try await rig.sync.sync(.change(deletion)) }
        rig.reader.failure = nil
        rig.clock.now = at("2026-12-21", "09:20")
        #expect(burn(try await rig.sync.sync(.show(september)), "2026-09-10") == 2600)
    }

    /// A slow refresh that read the old total must not overwrite a change that was stored in the meantime.
    @Test(.timeLimit(.minutes(1))) func aSlowReadNeverOverwritesANewerOne() async throws {
        let fake = FakeHealthReader(), cache = InMemoryHealthCache()
        fake.wear("2026-12-20", active: 600)
        let reader = SlowReader(base: fake)
        let sync = HealthSync(reader: reader, cache: cache, clock: FixedTimeSource(at("2026-12-21", "09:00")),
                              basis: HealthSnapshot.Basis(zoneID: "Europe/Kyiv", metrics: allMetrics))
        let refresh = Task { try await sync.sync(.launch) }
        await reader.hasRead.wait()
        let added = FakeHealthReader.Sample(.activeEnergy, 100, over: at("2026-12-20", "20:00")...at("2026-12-20", "20:30"))
        fake.add(added)
        let change = Task { try await sync.sync(.change(HealthChange(.activeEnergy, [.added(added.span)]))) }
        // Enough time for the change to finish if nothing made it wait.
        try await Task.sleep(for: .milliseconds(50))
        await reader.mayReturn.open()
        _ = try await refresh.value
        #expect(burn(try await change.value, "2026-12-20") == 2700)
        #expect(await cache.stored.flatMap { burn($0, "2026-12-20") } == 2700)
    }

    @Test func overlappingSyncsFinishInOrder() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20", active: 0)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 1...20 {
                let span = at("2026-12-20", "12:00")...at("2026-12-20", "12:10")
                rig.reader.add(.init(.activeEnergy, 10, over: span))
                let anchor = HealthAnchor(Data([UInt8(index)]))
                group.addTask { try await rig.sync.sync(.change(HealthChange(.activeEnergy, [.added(span)], anchor: anchor))) }
                group.addTask { try await rig.sync.sync(.refresh(DayRange(day: day("2026-12-20")))) }
            }
            try await group.waitForAll()
        }
        #expect(burn(try await rig.sync.imported(), "2026-12-20") == 2200)
        #expect(await rig.cache.stored == (try await rig.sync.imported()))
    }

    @Test func aDeviceWithoutHealthSaysSo() async throws {
        let reader = FakeHealthReader(isAvailable: false)
        let sync = HealthSync(reader: reader, cache: InMemoryHealthCache(), clock: FixedTimeSource(at("2026-12-21", "09:00")),
                              basis: HealthSnapshot.Basis(zoneID: "Europe/Kyiv", metrics: allMetrics))
        await #expect(throws: HealthReadError.unavailable) { try await sync.sync(.launch) }
        #expect(try await sync.imported().days.isEmpty)
        await #expect(throws: HealthReadError.unavailable) { try await reader.requestAccess(to: [.steps]) }
    }

    @Test func limitedHistoryIsRemembered() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-18")
        rig.reader.wear("2026-12-19")
        rig.reader.wear("2026-12-20")
        let from = at("2026-12-19", "12:00")
        rig.reader.readableFrom = [.restingEnergy: from, .activeEnergy: from]
        let snapshot = try await rig.sync.sync(.launch)
        #expect(snapshot.readableFrom == rig.reader.readableFrom)
        #expect(snapshot[day("2026-12-18")]?.hasData == false)
        #expect(snapshot[day("2026-12-19")]?.historyLimited == [.restingEnergy, .activeEnergy])
        #expect(burn(snapshot, "2026-12-19") == nil)
        #expect(burn(snapshot, "2026-12-20") == 2600)
    }

    @Test func bodyMassBecomesOneStableRecord() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        let mass = HealthBodyMass(instant: at("2026-12-20", "08:00"), kilograms: "81.4")
        rig.reader.add(mass)
        let first = try await rig.sync.sync(.launch).weightEntries
        let second = try await rig.sync.sync(.refresh(DayRange(day: day("2026-12-20")))).weightEntries
        #expect(first.count == 1)
        #expect(first == second, "Importing twice gives the same identity")
        #expect(first[0].source == .health && first[0].externalID == mass.id.uuidString)
        rig.reader.delete(mass.id)
        #expect(try await rig.sync.sync(.change(HealthChange(.bodyMass, [.deleted(mass.id)]))).weightEntries.isEmpty)
    }

    /// The live feed applies changes, resumes where it stopped and survives a locked phone.
    @Test(.timeLimit(.minutes(1))) func theFeedResumesFromTheStoredAnchor() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20", active: 600)
        try await rig.sync.sync(.launch)

        /// Runs the feed until `count` results arrived, then cancels it like a closed app.
        func follow(
            _ sync: HealthSync, until count: Int, then action: @escaping @Sendable () -> Void
        ) async -> [Result<HealthSnapshot, any Error>] {
            let (updates, feed) = AsyncStream<Result<HealthSnapshot, any Error>>.makeStream()
            let task = Task { try await sync.followChanges { feed.yield($0) } }
            action()
            var received: [Result<HealthSnapshot, any Error>] = []
            for await update in updates {
                received.append(update)
                if received.count == count { break }
            }
            task.cancel()
            _ = await task.result
            return received
        }

        let reader = rig.reader
        @Sendable func addActive(_ value: Rational) {
            reader.add(.init(.activeEnergy, value, over: at("2026-12-20", "20:00")...at("2026-12-20", "20:10")))
        }
        // The first session sees no change at all. It still stores where to resume, one anchor per metric.
        let start = await follow(rig.sync, until: allMetrics.count) {}
        #expect(burn(try #require(start.last).get(), "2026-12-20") == 2600)
        #expect(await rig.cache.stored?.anchors.count == allMetrics.count)

        // Two changes arrive while the app is not running, then it starts again.
        addActive(30)
        addActive(20)
        let resumed = await follow(rig.relaunch(), until: 2) {}
        #expect(burn(try #require(resumed.last).get(), "2026-12-20") == 2650)
        // The second relaunch has nothing to catch up with and goes straight to live changes.
        let live = await follow(rig.relaunch(), until: 1) { addActive(50) }
        #expect(burn(try #require(live.last).get(), "2026-12-20") == 2700)
    }

    /// Something arrived after the launch read and before the feed was open. Nobody will ever report it.
    @Test(.timeLimit(.minutes(1))) func openingTheFeedLeavesNoGapBehind() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-17", active: 600)
        rig.reader.wear("2026-05-10", active: 600)
        try await rig.sync.sync(.launch)
        try await rig.sync.sync(.show(DayRange(day: day("2026-05-10"))))
        for iso in ["2026-12-17", "2026-05-10"] {
            rig.reader.add(.init(.activeEnergy, 100, over: at(iso, "20:00")...at(iso, "20:10")))
        }
        rig.clock.now = at("2026-12-21", "09:01")
        let (updates, feed) = AsyncStream<Result<HealthSnapshot, any Error>>.makeStream()
        let task = Task { try await rig.sync.followChanges { feed.yield($0) } }
        var iterator = updates.makeAsyncIterator()
        for _ in allMetrics { _ = await iterator.next() }
        task.cancel()
        _ = await task.result
        #expect(burn(try await rig.sync.imported(), "2026-12-17") == 2700)
        #expect(burn(try await rig.sync.sync(.show(DayRange(day: day("2026-05-10")))), "2026-05-10") == 2700)
    }

    // MARK: Woken by the system

    /// Health started the app without a window. Nobody has opened the diary, so nobody has said which zone it uses.
    @Test func aWakeUpGoesOnWithTheZoneAndTheMetricsOfTheLastRead() async throws {
        let rig = Rig(now: at("2026-12-20", "20:00"), metrics: [.activeEnergy, .restingEnergy], zone: "America/New_York")
        rig.reader.wear("2026-12-20", active: 600)
        rig.reader.add(.init(.steps, 5000, over: at("2026-12-20", "10:00")...at("2026-12-20", "11:00")))
        try await rig.sync.sync(.launch)

        rig.clock.now = at("2026-12-22", "03:00")
        let woken = HealthSync(reader: rig.reader, cache: rig.cache, clock: rig.clock)
        let read = try await woken.wakeUp()
        #expect(read.basis == HealthSnapshot.Basis(zoneID: "America/New_York", metrics: [.activeEnergy, .restingEnergy]))
        #expect(read[day("2026-12-20")]?.limits.contains(.readBeforeDayEnded) == false, "The day that was running is finished now")
        #expect(read[day("2026-12-21")]?.refreshedAt == rig.clock.now)
        #expect(await rig.cache.stored == read, "The next launch starts with it")
        // The diary opens later in the same process, in a new zone.
        await woken.use(HealthSnapshot.Basis(zoneID: "Europe/Kyiv", metrics: [.steps]))
        #expect(try await woken.sync(.launch).basis.zoneID == "Europe/Kyiv")
        #expect(try await woken.wakeUp().basis.zoneID == "Europe/Kyiv")
    }

    @Test func aWakeUpThatCannotReadFailsAndChangesNothing() async throws {
        struct Locked: Error {}
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20")
        let before = try await rig.sync.sync(.launch)
        rig.clock.now = at("2026-12-21", "10:00")
        let woken = HealthSync(reader: rig.reader, cache: rig.cache, clock: rig.clock)
        // The file is closed to the app as well while the phone is locked.
        await rig.cache.setFailure(Locked())
        await #expect(throws: Locked.self) { try await woken.wakeUp() }
        await rig.cache.setFailure(nil)
        rig.reader.failure = .deviceLocked
        await #expect(throws: HealthReadError.deviceLocked) { try await woken.wakeUp() }
        #expect(await rig.cache.stored == before)
        // Nothing was ever read, so there is nothing to go on with.
        let new = HealthSync(reader: FakeHealthReader(), cache: InMemoryHealthCache(), clock: rig.clock)
        await #expect(throws: HealthSync.NothingReadYet.self) { try await new.wakeUp() }
    }

    /// Health reports every metric on its own, and all of them at once when the app was just started.
    @Test(.timeLimit(.minutes(1))) func wakeUpsThatArriveTogetherShareARead() async throws {
        let fake = FakeHealthReader(), clock = TestClock(at("2026-12-21", "09:00"))
        fake.wear("2026-12-20", active: 600)
        let reader = SlowReader(base: fake)
        let sync = HealthSync(reader: reader, cache: InMemoryHealthCache(), clock: clock,
                              basis: HealthSnapshot.Basis(zoneID: "Europe/Kyiv", metrics: allMetrics))
        let first = Task { try await sync.wakeUp() }
        await reader.hasRead.wait()
        // These come while the first read is under way, too late for it.
        clock.now = at("2026-12-21", "09:01")
        fake.add(.init(.activeEnergy, 100, over: at("2026-12-20", "20:00")...at("2026-12-20", "20:30")))
        let others = (0..<5).map { _ in Task { try await sync.wakeUp() } }
        try await Task.sleep(for: .milliseconds(50))
        clock.now = at("2026-12-21", "09:02")
        await reader.mayReturn.open()
        #expect(burn(try await first.value, "2026-12-20") == 2600)
        for other in others { #expect(burn(try await other.value, "2026-12-20") == 2700) }
        #expect(fake.readRanges.count == 2, "One read for the first and one for all the others")
        // The app was started for this one, and the launch has read everything before it could ask.
        clock.now = at("2026-12-21", "10:00")
        try await sync.sync(.launch)
        clock.now = at("2026-12-21", "10:01")
        try await sync.wakeUp(at: at("2026-12-21", "09:59"))
        #expect(fake.readRanges.count == 3)
        try await sync.wakeUp()
        #expect(fake.readRanges.count == 4)
    }

    /// Every wake-up gets its answer, also when nothing could be read. Health gives up on an app that leaves it waiting.
    @Test(.timeLimit(.minutes(1))) func everyWakeUpIsAnswered() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"), metrics: [.steps])
        try await rig.sync.sync(.launch)
        let listening = Task { [sync = rig.sync, reader = rig.reader] in
            await reader.wakeUps(for: [.steps]) { _ = try? await sync.wakeUp() }
        }
        while rig.reader.wokenFor.isEmpty { await Task.yield() }
        rig.reader.add(.init(.steps, 900, over: at("2026-12-21", "08:00")...at("2026-12-21", "08:30")))
        rig.clock.now = at("2026-12-21", "10:00")
        #expect(await rig.reader.wakeApp())
        #expect(await rig.cache.stored?[day("2026-12-21")]?[.steps].value == 900)
        rig.reader.failure = .deviceLocked
        #expect(await rig.reader.wakeApp())
        listening.cancel()
        await listening.value
        #expect(rig.reader.wokenFor.isEmpty)
        #expect(await !rig.reader.wakeApp(), "Nobody listens any more")
    }

    /// Late samples, deletions, a locked phone, relaunches, wake-ups and moves in any order. In the end every day equals
    /// what a new installation would read.
    @Test(arguments: 0..<20) func anyHistoryEndsWithTheTotalsOfAFreshRead(seed: UInt64) async throws {
        var random = ReportRandom(seed: seed)
        func pick(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &random) }
        let first = day("2026-09-20"), reader = FakeHealthReader(), cache = InMemoryHealthCache()
        let clock = TestClock(at("2026-12-10", "12:00"))
        var zone = "Europe/Kyiv", log: [HealthChange] = [], samples: [(id: UUID, metric: HealthMetric)] = []
        func open() -> HealthSync {
            HealthSync(reader: reader, cache: cache, clock: clock, basis: .init(zoneID: zone, metrics: allMetrics))
        }
        func report(_ metric: HealthMetric, _ effects: [HealthChange.Effect]) -> HealthChange {
            log.append(HealthChange(metric, effects, anchor: HealthAnchor(Data(String(log.count + 1).utf8))))
            return log[log.count - 1]
        }
        var sync = open()
        _ = try await sync.sync(.launch)
        for metric in HealthMetric.allCases { _ = try await sync.sync(.change(report(metric, []))) }

        for _ in 0..<60 {
            clock.now = clock.now.addingTimeInterval(Double(pick(1...40_000)))
            let date = kyiv.localDate(of: clock.now).adding(days: -pick(0...75))
            let start = min(kyiv.startOfDay(date).addingTimeInterval(Double(pick(0...86_000))), clock.now.addingTimeInterval(-60))
            let span = start...min(start.addingTimeInterval(Double(pick(60...20_000))), clock.now)
            var change: HealthChange?
            switch pick(0...12) {
            case 0...3:
                let metric = [HealthMetric.activeEnergy, .restingEnergy, .steps, .exerciseMinutes][pick(0...3)]
                let sample = FakeHealthReader.Sample(metric, Rational(pick(1...500)), over: span)
                reader.add(sample)
                samples.append((sample.id, metric))
                change = report(metric, [.added(span)])
            case 4:
                let run = HealthWorkout(start: span.lowerBound, end: span.upperBound, activityCode: 37)
                reader.add(run)
                samples.append((run.id, .workouts))
                change = report(.workouts, [.added(span)])
            case 5, 6:
                guard !samples.isEmpty else { continue }
                let gone = samples.remove(at: pick(0...(samples.count - 1)))
                reader.delete(gone.id)
                change = report(gone.metric, [.deleted(gone.id)])
            case 7: _ = try? await sync.sync(.foreground)
            case 8: _ = try? await sync.wakeUp()
            case 9:
                let from = first.adding(days: pick(0...70))
                _ = try? await sync.sync(.show(DayRange(start: from, end: from.adding(days: pick(1...20)))))
            case 10:
                // Closed and opened again: whatever was not stored is delivered once more.
                sync = open()
                _ = try? await sync.sync(.launch)
                let anchors = await cache.stored?.anchors ?? [:]
                for (index, change) in log.enumerated() {
                    let stored = anchors[change.metric].flatMap { Int(String(decoding: $0.data, as: UTF8.self)) } ?? 0
                    if index >= stored { _ = try? await sync.sync(.change(change)) }
                }
            case 11 where pick(0...3) == 0:
                zone = zone == "Europe/Kyiv" ? "America/New_York" : "Europe/Kyiv"
                await sync.use(.init(zoneID: zone, metrics: allMetrics))
            default: reader.failure = reader.failure == nil ? .deviceLocked : nil
            }
            if let change { _ = try? await sync.sync(.change(change)) }
        }

        reader.failure = nil
        clock.now = clock.now.addingTimeInterval(60)
        let all = DayRange(start: first, end: ReportingCalendar(zoneID: zone).localDate(of: clock.now).adding(days: 1))
        let shown = try await sync.sync(.show(all))
        let fresh = try await HealthSync(
            reader: reader, cache: InMemoryHealthCache(), clock: clock, basis: .init(zoneID: zone, metrics: allMetrics)
        ).sync(.show(all))
        for date in all.days {
            let kept = try #require(shown[date]), new = try #require(fresh[date])
            #expect(HealthMetric.allCases.allSatisfy { kept[$0] == new[$0] } && kept.limits == new.limits, "\(date)")
        }
        let interval = shown.basis.calendar.interval(of: all)
        #expect(Set(shown.workouts.filter { $0.touches(interval) }) == Set(fresh.workouts.filter { $0.touches(interval) }))
    }

    @Test func theSnapshotSurvivesStorage() async throws {
        let rig = Rig(now: at("2026-12-21", "09:00"))
        rig.reader.wear("2026-12-20")
        rig.reader.add(workout("2026-12-20", "18:00", to: "19:30"))
        rig.reader.add(HealthBodyMass(instant: at("2026-12-20", "08:00"), kilograms: "81.4"))
        rig.reader.readableFrom = [.steps: at("2026-12-01", "00:00")]
        let unknown = HealthChange(.steps, [.unknown], anchor: HealthAnchor(Data([1, 2])))
        let snapshot = try await rig.sync.sync(.change(unknown))
        #expect(snapshot.distrustedBefore != nil)
        let data = try RecordCoding.encoder().encode(snapshot)
        #expect(try RecordCoding.decoder().decode(HealthSnapshot.self, from: data) == snapshot)
        // Only the basis is required, so fields can be added and dropped later.
        let basis = String(decoding: try RecordCoding.encoder().encode(snapshot.basis), as: UTF8.self)
        let minimal = try RecordCoding.decoder().decode(HealthSnapshot.self, from: Data(#"{"basis":\#(basis),"later":true}"#.utf8))
        #expect(minimal == HealthSnapshot(basis: snapshot.basis))
    }
}

@Suite struct HealthSyncPlannerTests {
    private let planner = HealthSyncPlanner()
    private let now = at("2026-12-21", "09:00")

    private func snapshot(
        _ days: [ActivityDay] = [], workouts: [HealthWorkout] = [], metrics: Set<HealthMetric> = allMetrics
    ) -> HealthSnapshot {
        var result = HealthSnapshot(basis: HealthSnapshot.Basis(zoneID: "Europe/Kyiv", metrics: metrics))
        for imported in days {
            result.replace(DayRange(day: imported.date), totals: [], workouts: workouts, bodyMass: [],
                           refreshedAt: imported.refreshedAt)
        }
        return result
    }

    private func finished(_ iso: String) -> ActivityDay { importedDay(iso) }
    private func unfinished(_ iso: String) -> ActivityDay { importedDay(iso, readAt: at(iso, "20:00")) }

    private func range(_ from: String, _ to: String) -> DayRange { DayRange(start: day(from), end: day(to).adding(days: 1)) }

    @Test func launchReadsRecentDaysAndUnfinishedOnes() {
        let known = snapshot([unfinished("2026-11-30"), finished("2026-12-01"), finished("2026-12-20")])
        let plan = planner.plan(for: .launch, snapshot: known, now: now)
        #expect(plan.ranges == [range("2026-11-30", "2026-11-30"), range("2026-12-14", "2026-12-21")])
        #expect(!plan.distrustsOtherDays)
    }

    @Test func foregroundReadsLess() {
        let known = snapshot([unfinished("2026-12-10"), finished("2026-12-19")])
        #expect(planner.plan(for: .foreground, snapshot: known, now: now).ranges
            == [range("2026-12-10", "2026-12-10"), range("2026-12-20", "2026-12-21")])
        // An empty snapshot needs the launch window whatever the trigger is.
        #expect(planner.plan(for: .foreground, snapshot: snapshot(), now: now).ranges == [range("2026-12-14", "2026-12-21")])
    }

    @Test func refreshReadsEverythingOnScreenButNotTheFuture() {
        let known = snapshot([finished("2026-12-19")])
        #expect(planner.plan(for: .refresh(range("2026-12-01", "2026-12-31")), snapshot: known, now: now).ranges
            == [range("2026-12-01", "2026-12-21")])
        #expect(planner.plan(for: .refresh(range("2026-11-02", "2026-11-03")), snapshot: known, now: now).ranges
            == [range("2026-11-02", "2026-11-03"), range("2026-12-20", "2026-12-21")])
    }

    @Test func showingARangeReadsOnlyWhatIsMissingOrInDoubt() {
        var known = snapshot([finished("2026-11-02"), unfinished("2026-11-03"), finished("2026-11-05")])
        let shown = HealthSyncTrigger.show(range("2026-11-02", "2026-11-06"))
        #expect(planner.plan(for: shown, snapshot: known, now: now).ranges
            == [range("2026-11-03", "2026-11-04"), range("2026-11-06", "2026-11-06")])
        known.distrustedBefore = now
        #expect(planner.plan(for: shown, snapshot: known, now: now).ranges == [range("2026-11-02", "2026-11-06")])
    }

    @Test func aDatedChangeTouchesItsOwnDays() {
        let known = snapshot([finished("2026-11-02"), finished("2026-11-03"), finished("2026-11-04")])
        func days(_ from: Date, _ to: Date) -> [DayRange] {
            planner.plan(for: .change(HealthChange(.activeEnergy, [.added(from...to)])), snapshot: known, now: now).ranges
        }
        #expect(days(at("2026-11-02", "10:00"), at("2026-11-02", "10:05")) == [range("2026-11-02", "2026-11-02")])
        #expect(days(at("2026-11-02", "23:50"), at("2026-11-03", "00:10")) == [range("2026-11-02", "2026-11-03")])
        // 22:30 UTC is already the next day in Kyiv.
        let utcEvening = Date(timeIntervalSince1970: at("2026-11-04", "00:30").timeIntervalSince1970)
        #expect(days(utcEvening, utcEvening) == [range("2026-11-04", "2026-11-04")])
        // Nobody has looked at March yet, so a bulk import for it costs nothing now.
        #expect(days(at("2026-03-01", "10:00"), at("2026-03-05", "10:00")).isEmpty)
        // A recent day is read even when it is not in the snapshot yet, for example just after midnight.
        #expect(days(now, now) == [range("2026-12-21", "2026-12-21")])
    }

    @Test func aFeedThatStartsTakesNothingForGranted() {
        var known = snapshot([finished("2026-11-02"), finished("2026-12-20")])
        func plan(_ effects: [HealthChange.Effect], _ anchor: HealthAnchor?) -> HealthSyncPlan {
            planner.plan(for: .change(HealthChange(.steps, effects, anchor: anchor)), snapshot: known, now: now)
        }
        let old = HealthAnchor(Data([0])), new = HealthAnchor(Data([1]))
        let yesterday = HealthChange.Effect.added(at("2026-12-20", "10:00")...at("2026-12-20", "10:05"))
        for effects in [[], [yesterday]] {
            let start = plan(effects, new)
            #expect(start.ranges == [range("2026-12-14", "2026-12-21")])
            #expect(start.distrustsOtherDays)
        }
        // The stored anchor could not be used, so the reader starts at the present again.
        known.anchors = [.steps: old]
        #expect(plan([], new).distrustsOtherDays)
        // Everything between the old anchor and this change was delivered. Only its own day is read.
        #expect(plan([yesterday], new).ranges == [range("2026-12-20", "2026-12-20")])
        #expect(!plan([yesterday], new).distrustsOtherDays)
        // A reader that cannot resume never claims to have seen everything.
        #expect(plan([], nil) == HealthSyncPlan())
    }

    @Test func aDisconnectedMetricCausesNoReading() {
        let known = snapshot([finished("2026-12-20")], metrics: [.steps])
        func plan(_ metric: HealthMetric) -> HealthSyncPlan {
            let change = HealthChange(metric, [.unknown], anchor: HealthAnchor(Data([1])))
            return planner.plan(for: .change(change), snapshot: known, now: now)
        }
        #expect(plan(.workouts) == HealthSyncPlan())
        #expect(plan(.steps).distrustsOtherDays)
    }

    @Test func aDeletionUsesRememberedSamplesOrASafeWindow() {
        let run = workout("2026-11-02", "23:30", to: "00:30", endingOn: "2026-11-03")
        let known = snapshot([finished("2026-11-02"), finished("2026-11-03")], workouts: [run])
        let remembered = planner.plan(for: .change(HealthChange(.workouts, [.deleted(run.id)])), snapshot: known, now: now)
        #expect(remembered.ranges == [range("2026-11-02", "2026-11-03")])
        #expect(!remembered.distrustsOtherDays)
        for effect in [HealthChange.Effect.deleted(UUID()), .unknown] {
            let rescan = planner.plan(for: .change(HealthChange(.activeEnergy, [effect])), snapshot: known, now: now)
            #expect(rescan.ranges == [range("2026-10-20", "2026-12-21")])
            #expect(rescan.distrustsOtherDays)
        }
    }
}

@Suite struct FakeHealthReaderTests {
    @Test func totalsFollowTheCalendarDay() async throws {
        let reader = FakeHealthReader()
        // 40 minutes across midnight, a quarter of them before it.
        reader.add(.init(.activeEnergy, 80, over: at("2026-12-20", "23:50")...at("2026-12-21", "00:30")))
        reader.add(.init(.activeEnergy, 5, over: at("2026-12-21", "00:20")...at("2026-12-21", "00:40")))
        reader.add(.init(.steps, 12, over: at("2026-12-21", "00:00")...at("2026-12-21", "00:00")))
        let totals = try await reader.dayTotals(
            of: allMetrics, over: DayRange(start: day("2026-12-20"), end: day("2026-12-22")), in: kyiv
        )
        let active = totals.filter { $0.metric == .activeEnergy }.sorted { $0.date < $1.date }
        #expect(active.map(\.value) == [20, 65])
        #expect(active.map(\.covered) == [600, 2400], "Overlapping samples cover their time once")
        #expect(active[0].lastSample == at("2026-12-21", "00:00") && active[1].firstSample == at("2026-12-21", "00:00"))
        #expect(totals.filter { $0.metric == .steps }.map(\.date) == [day("2026-12-21")])
        #expect(!totals.contains { $0.metric == .restingEnergy }, "A day without samples is left out, not zero")
    }

    @Test(.timeLimit(.minutes(1))) func aFeedWithoutAUsableAnchorStartsAtThePresent() async throws {
        let reader = FakeHealthReader()
        reader.announceUnknownChange(in: .steps)
        let unusable = HealthAnchor(Data("from another version".utf8))
        for anchors in [[:], [HealthMetric.steps: unusable]] {
            var feed = reader.changes(in: [.steps], since: anchors).makeAsyncIterator()
            let first = try #require(try await feed.next())
            #expect(first.effects.isEmpty, "The earlier change is not replayed")
            // What it delivers can be resumed from.
            reader.announceUnknownChange(in: .steps)
            var resumed = reader.changes(in: [.steps], since: [.steps: try #require(first.anchor)]).makeAsyncIterator()
            #expect(try await resumed.next()?.effects == [.unknown])
        }
    }

    @Test(.timeLimit(.minutes(1))) func aBrokenFeedEndsWithItsError() async {
        let reader = FakeHealthReader()
        let feed = reader.changes(in: [.steps], since: [:])
        reader.announceUnknownChange(in: .steps)
        reader.announceUnknownChange(in: .activeEnergy)
        reader.breakFeed(with: .deviceLocked)
        var seen: [HealthChange] = []
        await #expect(throws: HealthReadError.deviceLocked) {
            for try await change in feed { seen.append(change) }
        }
        #expect(seen.map(\.metric) == [.steps, .steps])
        #expect(seen.map(\.effects) == [[], [.unknown]])
        #expect(seen[0].anchor != seen[1].anchor)
    }
}
