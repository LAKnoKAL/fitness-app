import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// Apple Health next to the diary: which days are read, what the screens may say meanwhile, and what wakes the app.
@MainActor
@Suite(.serialized) struct HealthModelTests {
    private let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv")
    private let energy: Set<HealthMetric> = [.activeEnergy, .restingEnergy, .steps, .exerciseMinutes, .workouts]

    private func day(_ iso: String) -> LocalDate { LocalDate(iso: iso)! }
    private func at(_ iso: String, _ time: String) -> Date { kyiv.instant(on: day(iso), at: LocalTime(text: time)!) }

    /// An open diary next to a Health store of its own. Nothing is connected yet.
    private func open(_ reader: FakeHealthReader, zone: String = "Europe/Kyiv") async throws -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: URL.temporaryDirectory.appending(path: "health-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.clock = FixedTimeSource(at("2026-12-28", "20:00"))
        configuration.usesFakeServices = true
        let app = AppModel(configuration: configuration)
        await app.open()
        try await app.changePreferences { $0.reportingZoneID = zone }
        try await app.health.erase()
        ActivityDemo.reader = reader
        await app.health.start(in: app)
        return app
    }

    private func wait(until isTrue: () -> Bool) async throws {
        for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(isTrue())
    }

    /// Two in the morning in Kyiv is the evening before in New York.
    @Test func aNewZoneCutsTheDaysAnew() async throws {
        let reader = FakeHealthReader()
        reader.add(.init(.activeEnergy, 700, over: at("2026-12-28", "02:00")...at("2026-12-28", "02:30")))
        let app = try await open(reader)
        try await app.health.connectActivity(in: app)
        try await wait { app.health.snapshot?[day("2026-12-28")]?[.activeEnergy].value == 700 }
        try await app.changePreferences { $0.reportingZoneID = "America/New_York" }
        try await wait { app.health.snapshot?[day("2026-12-27")]?[.activeEnergy].value == 700 }
        #expect(app.health.snapshot?[day("2026-12-28")]?[.activeEnergy].value == nil)
    }

    /// The change of zone was missed. Coming back to the app is enough to notice.
    @Test func comingBackNoticesAnotherZone() async throws {
        let reader = FakeHealthReader(), app = try await open(reader)
        try await app.health.connectActivity(in: app)
        try await wait { app.health.snapshot?.basis.zoneID == "Europe/Kyiv" }
        let moved = try await open(FakeHealthReader(), zone: "America/New_York")
        await app.health.becameActive(in: moved)
        try await wait { app.health.snapshot?.basis.zoneID == "America/New_York" }
    }

    /// Weight was connected first. What was read for it says nothing about energy.
    @Test func connectingEnergyIsReadingAndNotNothing() async throws {
        let reader = FakeHealthReader()
        reader.add(HealthBodyMass(instant: at("2026-12-28", "07:00"), kilograms: "83.4"))
        reader.add(.init(.steps, 5000, over: at("2026-12-28", "10:00")...at("2026-12-28", "11:00")))
        let app = try await open(reader)
        try await app.health.setReadsWeight(true, in: app)
        try await wait { app.health.weights.count == 1 }
        try await app.health.connectActivity(in: app)
        #expect(app.health.state == .reading)
        #expect(app.health.weights.count == 1, "The weights stay on screen meanwhile")
        try await wait { if case .ready = app.health.state { true } else { false } }
        // Only an answer without any data says that nothing can be read.
        reader.hiddenMetrics = Set(HealthMetric.allCases)
        await app.health.refresh(DayRange(start: day("2026-12-20"), end: day("2026-12-29")))
        #expect(app.health.state == .nothingReadable)
    }

    /// Reminders and shared pictures come after Health in the same queue.
    @Test func comingBackDoesNotWaitForHealth() async throws {
        let reader = FakeHealthReader(), app = try await open(reader)
        try await app.health.connectActivity(in: app)
        // The first read, and one more for each metric whose feed begins.
        try await wait { reader.readRanges.count == 1 + energy.count }
        let before = reader.readRanges.count
        await app.health.becameActive(in: app)
        #expect(reader.readRanges.count == before)
        try await wait { reader.readRanges.count == before + 1 }
    }

    /// The lock screen is gone, so the reason for the last failure is gone too.
    @Test func comingBackForgetsALockedPhone() async throws {
        let reader = FakeHealthReader(), app = try await open(reader)
        try await app.health.connectActivity(in: app)
        try await wait { app.health.snapshot?.lastRefresh != nil }
        reader.failure = .deviceLocked
        await app.health.refresh(DayRange(day: day("2026-12-28")))
        #expect(app.health.problem == .locked)
        reader.failure = nil
        await app.health.becameActive(in: app)
        #expect(app.health.problem == nil)
    }

    /// The phone was locked while an older day came on screen. Coming back reads only yesterday and today by itself.
    @Test func aDayThatCouldNotBeReadIsReadOnceHealthAnswers() async throws {
        let reader = FakeHealthReader(), old = day("2026-12-08")
        reader.add(.init(.steps, 5000, over: at("2026-12-08", "10:00")...at("2026-12-08", "11:00")))
        reader.add(.init(.steps, 800, over: at("2026-12-28", "10:00")...at("2026-12-28", "11:00")))
        let app = try await open(reader)
        try await app.health.connectActivity(in: app)
        try await wait { if case .ready = app.health.state { true } else { false } }
        reader.failure = .deviceLocked
        await app.health.show(DayRange(day: old))
        #expect(app.health.state(on: old) == .problem(.locked))
        reader.failure = nil
        await app.health.becameActive(in: app)
        try await wait { if case .ready = app.health.state(on: old) { true } else { false } }
        #expect(app.health.snapshot?[old]?[.steps].value == 5000)
    }

    /// "No entries" is an answer. Before Health has given one, the weight screen may not say so.
    @Test func weightsNobodyHasReadAreNotMissing() async throws {
        let reader = FakeHealthReader(), month = WeightPeriod.month.rangeToRead(endingOn: day("2026-12-28"))
        let app = try await open(reader)
        #expect(app.health.unreadWeights(in: month) == nil, "Health is not asked for weights")
        #expect(app.health.connection == tr("health.notConnected"))
        try await app.health.setReadsWeight(true, in: app)
        #expect(app.health.connection == tr("health.weightOnly"))
        try await wait { app.health.snapshot?.lastRefresh != nil }
        #expect(app.health.unreadWeights(in: month) == tr("health.reading"), "So far only a week was read")
        reader.failure = .failed(code: 3)
        await app.health.show(month)
        #expect(app.health.unreadWeights(in: month) == tr("health.notRead"))
        reader.failure = nil
        await app.health.show(month)
        #expect(app.health.unreadWeights(in: month) == nil)
    }

    /// Health wakes the app for what was chosen and for nothing else, and every call gets an answer.
    @Test func healthWakesTheAppForWhatWasChosen() async throws {
        let reader = FakeHealthReader(), app = try await open(reader)
        #expect(reader.wokenFor.isEmpty)
        try await app.health.connectActivity(in: app)
        try await wait { reader.wokenFor == energy }
        #expect(await reader.wakeApp())
        try await app.health.setReadsWeight(true, in: app)
        try await wait { reader.wokenFor == energy.union([.bodyMass]) }
        try await app.health.disconnectActivity(in: app)
        try await wait { reader.wokenFor == [.bodyMass] }
        try await app.health.erase()
        try await wait { reader.wokenFor.isEmpty }
        #expect(await !reader.wakeApp())
    }

    // MARK: Words

    /// 2,380 kcal of a watch that was off for some hours, and what was eaten that day.
    private func words(off hours: Double, until: Date, readAt: Date, eaten: Rational?, at time: Date, now: Date) -> EnergyWords {
        let date = kyiv.localDate(of: until.addingTimeInterval(-1)), start = kyiv.startOfDay(date)
        let read = ActivityDay(date: date, totals: [
            HealthDayTotal(.restingEnergy, on: date, value: 1880, firstSample: start, lastSample: until,
                           covered: until.timeIntervalSince(start) - hours * 3600),
            HealthDayTotal(.activeEnergy, on: date, value: 500),
        ], refreshedAt: readAt, calendar: kyiv)
        let food = FoodSnapshot(
            name: "Їжа", basis: Measure(1, .serving),
            nutrients: NutrientVector(energy: eaten, protein: nil, fat: nil, carbohydrate: nil), source: FoodSource(kind: .manual)
        )
        let meal = MealEntry(
            slot: .lunch, state: .consumed, instant: time, zoneID: kyiv.zoneID,
            components: [MealComponent(food: food, quantity: EnteredQuantity(1, .serving))]
        )
        let intake = IntakeLedger(
            range: DayRange(day: date), calendar: kyiv, meals: [meal], reviews: [DayReview(date: date, intakeComplete: true)]
        ).days[0]
        return EnergyWords(
            energy: DayEnergy(intake: intake, activity: read, now: now, calendar: kyiv), display: Display(preferences: Preferences())
        )
    }

    @Test func missingHoursAreSaidNextToTheBurn() {
        let end = at("2026-12-28", "00:00"), now = at("2026-12-28", "20:00")
        func yesterday(off hours: Double, eaten: Rational) -> EnergyWords {
            words(off: hours, until: end, readAt: now, eaten: eaten, at: at("2026-12-27", "13:00"), now: now)
        }
        let whole = yesterday(off: 0, eaten: 2300), charged = yesterday(off: 1.5, eaten: 2300)
        #expect(whole.gap == nil && !whole.burnValue.contains("≥") && !whole.balanceValue.contains("≤"))
        #expect(charged.gap == tr("energy.gap", charged.display.number("1.5", places: 1)))
        #expect(charged.burnValue.hasPrefix("≥") && charged.balanceValue.hasPrefix("≤"))
        #expect(charged.balanceMeaning == tr("energy.deficit"))
        // The missing hours could turn a surplus into none, and a balance of zero is a deficit already.
        #expect(yesterday(off: 0, eaten: 2400).balanceMeaning == tr("energy.surplus"))
        #expect(yesterday(off: 1.5, eaten: 2400).balanceMeaning == tr("energy.surplusRecorded"))
        #expect(yesterday(off: 1.5, eaten: 2380).balanceMeaning == tr("energy.deficit"))
        #expect(yesterday(off: 0.5, eaten: 2300).gap == tr("energy.gapHalfHour"))
    }

    /// Read at 19:35, but the last sample of the watch ended at 17:40.
    @Test func theTimeInTheTitleIsTheTimeOfTheData() {
        func today(eatenAt time: String, _ eaten: Rational? = 1900) -> EnergyWords {
            words(
                off: 0, until: at("2026-12-28", "17:40"), readAt: at("2026-12-28", "19:35"), eaten: eaten, at: at("2026-12-28", time),
                now: at("2026-12-28", "19:36")
            )
        }
        let lunch = today(eatenAt: "13:00"), dinner = today(eatenAt: "19:20")
        #expect(lunch.burnTitle == tr("energy.burnedBy", "17:40") && lunch.balanceTitle == tr("energy.balanceBy", "17:40"))
        #expect(lunch.balance == -480)
        #expect(dinner.balance == nil && dinner.balanceValue == tr("energy.unknown"))
        #expect(dinner.shortReason == tr("energy.short.ateSince", "17:40"))
        // No later sample helps when the calories of the lunch are not known.
        #expect(today(eatenAt: "13:00", nil).shortReason == tr("energy.short.unresolvedFood"))
    }

    // MARK: Weight

    /// health-4: "from 70 to 75 kg" was drawn as one line at 70, and somebody at 73 looked three kilograms off.
    @Test func aWeightGoalWithTwoEndsShowsBoth() {
        let days = (22...28).map { day("2026-12-\($0)") }
        let entries = days.map { WeightEntry(kilograms: 73, instant: kyiv.instant(on: $0, at: .noon), zoneID: kyiv.zoneID) }
        func lines(_ goal: GoalTarget?) -> [Double] {
            let content = WeightContent(items: [], trend: WeightTrend(entries: entries, calendar: kyiv), goal: goal)
            return WeightPlot(content, over: WeightPeriod.month.range(endingOn: days[6]), unit: .metric).goalHeights
        }
        #expect(lines(GoalTarget(.range, 70, upper: 75)) == [70, 75])
        #expect(lines(GoalTarget(.about, 72)) == [72])
        #expect(lines(GoalTarget(.atMost, 40)).isEmpty && lines(nil).isEmpty, "Too far away to draw")
    }

    /// The mean of the first day on the chart is as good as that of the last one.
    @Test func theFirstDaysOfTheChartHaveTheirWholeWeek() {
        for period in WeightPeriod.allCases {
            let drawn = period.range(endingOn: day("2026-12-28")), read = period.rangeToRead(endingOn: day("2026-12-28"))
            #expect(drawn.count == period.rawValue && drawn.last == day("2026-12-28"))
            #expect(read.start.days(until: drawn.start) == WeightTrend.windowDays - 1 && read.end == drawn.end)
        }
    }
}
