import Foundation
import Testing
@testable import TrackerDomain

@Suite struct EnergyStatementTests {
    private let date = "2026-12-20"

    private func intake(
        _ values: [Rational?], complete: Bool, on iso: String = "2026-12-20", at time: String = "13:00"
    ) -> DayIntake {
        let meals = values.map { ReportDiary.meal(ReportDiary.food($0), at: at(iso, time)) }
        return IntakeLedger(range: DayRange(day: day(iso)), calendar: kyiv, meals: meals,
                            reviews: [DayReview(date: day(iso), intakeComplete: complete)]).days[0]
    }

    private func energy(
        _ food: [Rational?], eatenAt time: String = "13:00", complete: Bool = true, _ activity: ActivityDay?,
        now: Date = at("2026-12-21", "09:00"), supplements: NutrientTotal = .empty
    ) -> DayEnergy {
        DayEnergy(intake: intake(food, complete: complete, at: time), supplementEnergy: supplements, activity: activity,
                  now: now, calendar: kyiv)
    }

    /// Resting energy that ends at `to` and lacks `off` hours on the way, like a watch that lay on its charger.
    private func worn(
        resting: Rational, active: Rational, off: Double, to: String, on iso: String = "2026-12-20", readAt: Date? = nil
    ) -> ActivityDay {
        let interval = kyiv.interval(of: day(iso)), last = to == "24:00" ? interval.upperBound : at(iso, to)
        return ActivityDay(date: day(iso), totals: [
            HealthDayTotal(.restingEnergy, on: day(iso), value: resting, firstSample: interval.lowerBound, lastSample: last,
                           covered: last.timeIntervalSince(interval.lowerBound) - off * 3600),
            HealthDayTotal(.activeEnergy, on: day(iso), value: active, firstSample: at(iso, "09:00"), lastSample: last),
        ], refreshedAt: readAt ?? interval.upperBound.addingTimeInterval(8 * 3600), calendar: kyiv)
    }

    @Test func burnIsRestingPlusActiveOnce() {
        let result = energy([2100], importedDay(date, resting: 2000, active: 600, steps: 8100, exercise: 62))
        #expect(result.burn == 2600)
        #expect(result.balance == -500)
        #expect(result.issues.isEmpty)
        #expect(result.burnSoFar == nil, "A whole day needs no partial figure")
    }

    @Test func everyReasonIsNamed() {
        let usable = importedDay(date, resting: 2000, active: 600)
        func issues(_ food: [Rational?], _ complete: Bool, _ activity: ActivityDay?) -> [EnergyIssue] {
            energy(food, complete: complete, activity).issues
        }
        #expect(issues([2100], true, nil) == [.noHealthData])
        #expect(issues([2100], true, importedDay(date)) == [.noHealthData])
        #expect(issues([2100], true, importedDay(date, active: 500)) == [.restingMissing])
        #expect(issues([2100], true, importedDay(date, resting: 2000)) == [.activeMissing])
        #expect(issues([2100], true, importedDay(date, resting: 900, active: 300, from: "09:00")) == [.restingGaps])
        #expect(issues([2100], true, importedDay(date, resting: 1900, active: 500, readAt: at(date, "23:30")))
            == [.needsRefresh])
        func shared(from metric: HealthMetric) -> ActivityDay {
            ActivityDay(date: day(date), totals: [
                HealthDayTotal(.restingEnergy, on: day(date), value: 2000, firstSample: at(date, "00:05"), lastSample: at(date, "23:50")),
                HealthDayTotal(.activeEnergy, on: day(date), value: 600),
            ], refreshedAt: at("2026-12-21", "08:00"), calendar: kyiv, readableFrom: [metric: at(date, "12:00")])
        }
        #expect(issues([2100], true, shared(from: .activeEnergy)) == [.historyLimited])
        #expect(issues([2100], true, shared(from: .steps)) == [], "A limit on steps says nothing about energy")
        #expect(issues([2100], false, usable) == [.intakeIncomplete])
        #expect(issues([], false, usable) == [.intakeIncomplete])
        #expect(issues([2100, nil], true, usable) == [.unresolvedFood])
        #expect(issues([nil], false, nil) == [.noHealthData, .intakeIncomplete, .unresolvedFood])
        #expect(issues([], true, usable) == [], "Marked complete without food is a real zero")
        #expect(energy([], usable).balance == -2600)
    }

    @Test func aRunningDayHasOnlyPartialFigures() {
        let noon = at(date, "12:00"), later = at(date, "12:20")
        let morning = importedDay(date, resting: 820, active: 140, to: "11:50", readAt: noon)
        let result = energy([600], eatenAt: "08:00", complete: false, morning, now: later)
        #expect(result.burn == nil && result.balance == nil)
        #expect(result.issues == [.dayRunning, .intakeIncomplete])
        #expect(result.burnSoFar == 960)
        #expect(result.balanceSoFar == -360)
        #expect(result.refreshedAt == noon)
        #expect(energy([600, nil], eatenAt: "08:00", complete: false, morning, now: later).balanceSoFar == nil)
        #expect(energy([], complete: false, morning, now: later).balanceSoFar == nil)
        // Watch put on at eight: breakfast must not be set against half a morning.
        let late = importedDay(date, resting: 300, active: 90, from: "08:00", to: "11:50", readAt: noon)
        #expect(energy([600], eatenAt: "09:00", complete: false, late, now: later).balanceSoFar == nil)
        #expect(energy([600], eatenAt: "09:00", complete: false, late, now: later).burnSoFar == 390)
        #expect(energy([600], eatenAt: "09:00", complete: false, late, now: later).gap == 28_800)
    }

    /// Read at 19:35, but the last sample ended at 17:40. What was burned since is not there yet.
    @Test func eatenAndBurnedSoFarCoverTheSameHours() {
        let read = worn(resting: 1470, active: 300, off: 0, to: "17:40", readAt: at(date, "19:35"))
        func now(_ time: String, eatenAt meal: String) -> DayEnergy {
            energy([1900], eatenAt: meal, complete: false, read, now: at(date, time))
        }
        let beforeDinner = now("19:36", eatenAt: "13:00")
        #expect(beforeDinner.recordedUntil == at(date, "17:40"), "The time of the data, not of the read")
        #expect(beforeDinner.balanceSoFar == 130 && !beforeDinner.ateSince)
        #expect(now("19:36", eatenAt: "17:40").balanceSoFar == 130)
        let afterDinner = now("19:36", eatenAt: "19:20")
        #expect(afterDinner.balanceSoFar == nil && afterDinner.ateSince)
        #expect(afterDinner.burnSoFar == 1770, "The burn itself is as good as before")
        // Hours later both sides still end at 17:40.
        #expect(now("22:30", eatenAt: "13:00").balanceSoFar == 130)
        #expect(now("22:30", eatenAt: "22:10").balanceSoFar == nil)
    }

    /// Dinner is stored at seven whenever it was eaten. The moment it was logged shows that it came later.
    @Test func aDinnerLoggedAfterTheLastSampleIsNotSetAgainstTheBurn() {
        let read = worn(resting: 1600, active: 250, off: 0, to: "19:10", readAt: at(date, "20:05")), now = at(date, "20:10")
        func result(_ slot: MealSlot, loggedAt logged: String, precision: TimePrecision = .mealSlot) -> DayEnergy {
            var dinner = ReportDiary.meal(
                ReportDiary.food(800), at: slot.instant(on: day(date), isPlan: false, now: at(date, logged), in: kyiv)
            )
            dinner.timePrecision = precision
            dinner.confirmedAt = at(date, logged)
            let lunch = ReportDiary.meal(ReportDiary.food(1500), at: at(date, "13:00"))
            let intake = IntakeLedger(range: DayRange(day: day(date)), calendar: kyiv, meals: [lunch, dinner], reviews: []).days[0]
            return DayEnergy(intake: intake, activity: read, now: now, calendar: kyiv)
        }
        for slot in MealSlot.allCases {
            #expect(result(slot, loggedAt: "20:00").ateSince, "\(slot)")
            #expect(result(slot, loggedAt: "20:00").balanceSoFar == nil, "\(slot)")
        }
        #expect(result(.dinner, loggedAt: "19:05").balanceSoFar == 450)
        #expect(result(.snack, loggedAt: "20:00", precision: .exact).balanceSoFar == 450, "An hour that somebody stated is believed")
    }

    /// An omega-3 capsule with 9 kcal and no breakfast logged yet. Food nobody logged is not zero.
    @Test func aCapsuleAloneIsNoBalance() {
        let morning = worn(resting: 833, active: 60, off: 0, to: "10:00", readAt: at(date, "10:10")), now = at(date, "10:20")
        let capsule = NutrientTotal(known: 9, knownCount: 1, unknownCount: 0)
        let before = energy([], complete: false, morning, now: now, supplements: capsule)
        #expect(before.intake == 9 && before.burnSoFar == 893 && before.balanceSoFar == nil)
        #expect(energy([300], eatenAt: "08:30", complete: false, morning, now: now, supplements: capsule).balanceSoFar == -584)
    }

    /// The watch stops at 17:40 and the phone records a run until 19:00. By 17:40 those calories were not burned yet.
    @Test func theBurnSoFarReachesToTheLastSampleOfEitherPart() {
        func read(_ watch: String, resting: Rational, active: Rational, to phone: String) -> DayEnergy {
            let day = day(date), start = kyiv.startOfDay(day)
            let activity = ActivityDay(date: day, totals: [
                HealthDayTotal(.restingEnergy, on: day, value: resting, firstSample: start, lastSample: at(date, watch),
                               covered: at(date, watch).timeIntervalSince(start)),
                HealthDayTotal(.activeEnergy, on: day, value: active, lastSample: at(date, phone)),
            ], refreshedAt: at(date, "19:35"), calendar: kyiv)
            return energy([1900], complete: false, activity, now: at(date, "19:36"))
        }
        let run = read("17:40", resting: 1470, active: 900, to: "19:00")
        #expect(run.recordedUntil == at(date, "19:00"))
        #expect(run.burnSoFar == 2370 && run.balanceSoFar == -470 && run.gap == 4800, "At least that much by seven")
        let ride = read("00:10", resting: 14, active: 800, to: "13:00")
        #expect(ride.burnSoFar == 814 && ride.gap == 46_200)
        #expect(ride.balanceSoFar == nil && ride.issues.contains(.restingGaps))
        #expect(read("17:40", resting: 1470, active: 300, to: "17:50").gap == nil, "Both parts never end in the same second")
        #expect(read("17:40", resting: 1470, active: 300, to: "15:00").recordedUntil == at(date, "17:40"))
    }

    /// The watch lay on its charger for an hour at noon and again from 22:03 on.
    @Test func aDayThatLacksAlmostThreeHoursIsNotWhole() {
        let result = energy([2300], worn(resting: 1750, active: 500, off: 1, to: "22:03"))
        #expect(result.burn == nil && result.balance == nil)
        #expect(result.issues == [.restingGaps])
        #expect(result.burnSoFar == 2250)
        #expect(result.gap == 10_620)
    }

    @Test func aGapInAWholeDayIsNamed() {
        let charged = energy([2300], worn(resting: 1880, active: 500, off: 1.5, to: "24:00"))
        #expect(charged.burn == 2380 && charged.balance == -80, "One charge does not cost the day its figures")
        #expect(charged.gap == 5400)
        #expect(energy([2300], worn(resting: 1960, active: 500, off: 0.5, to: "24:00")).gap == 1800)
        #expect(energy([2300], worn(resting: 1990, active: 500, off: 0.4, to: "24:00")).gap == nil)
        #expect(energy([2300], importedDay(date, active: 500)).gap == nil, "There is no burn that could lack something")
        #expect(energy([2300], nil).gap == nil)
    }

    @Test func aPatchyPastDayShowsWhatWasRecordedAndNoBalance() {
        let result = energy([2100], importedDay(date, resting: 900, active: 300, from: "09:00"))
        #expect(result.burn == nil && result.balance == nil && result.balanceSoFar == nil)
        #expect(result.burnSoFar == 1200)
    }

    /// A clock set back must not turn the running day into a finished one.
    @Test func aDayThatIsNotOverIsNeverWhole() {
        let result = energy([2100], importedDay(date, resting: 2000, active: 600), now: at(date, "22:00"))
        #expect(result.burn == nil && result.balance == nil)
        #expect(result.issues == [.dayRunning])
    }

    @Test func declaredSupplementCaloriesCountOnce() {
        let usable = importedDay(date, resting: 2000, active: 600)
        let declared = NutrientTotal(known: 10, knownCount: 1, unknownCount: 0)
        #expect(energy([2100], usable, supplements: declared).intake == 2110)
        #expect(energy([2100], usable, supplements: declared).balance == -490)
        // A tablet without declared calories is not unresolved food.
        let silent = NutrientTotal(known: 0, knownCount: 0, unknownCount: 2)
        #expect(energy([2100], usable, supplements: silent).balance == -500)
        #expect(energy([], complete: false, usable, supplements: silent).intake == nil)
    }

    @Test func aRangeAddsOnlyMatchedDays() {
        let days = [
            DayEnergy(intake: intake([2000], complete: true, on: "2026-12-14"),
                      activity: importedDay("2026-12-14", resting: 2000, active: 500), now: at("2026-12-21", "09:00"), calendar: kyiv),
            DayEnergy(intake: intake([5000], complete: false, on: "2026-12-15"),
                      activity: importedDay("2026-12-15", resting: 2000, active: 700), now: at("2026-12-21", "09:00"), calendar: kyiv),
            DayEnergy(intake: intake([2100], complete: true, on: "2026-12-16"),
                      activity: importedDay("2026-12-16", active: 400), now: at("2026-12-21", "09:00"), calendar: kyiv),
        ]
        let week = EnergyStatement(days: days)
        #expect(week.active.actual == 1600)
        #expect(week.active.completeDays == 3, "Active energy needs no resting energy to count")
        #expect(week.resting.actual == 4000)
        #expect(week.burn.actual == 5200)
        #expect(week.burn.completeDays == 2)
        #expect(week.balance.actual == -500)
        #expect(week.balance.completeDays == 1)
        #expect(week.issues == [.intakeIncomplete: 1, .restingMissing: 1])
        #expect(week.gap == 0)
    }

    @Test func aRangeAddsUpTheGapsOfTheDaysItCounts() {
        func burned(_ iso: String, off: Double, isLogged: Bool = true) -> DayEnergy {
            DayEnergy(intake: intake([2000], complete: isLogged, on: iso), activity: worn(resting: 1900, active: 500, off: off, to: "24:00", on: iso),
                      now: at("2026-12-21", "09:00"), calendar: kyiv)
        }
        let week = EnergyStatement(days: [
            burned("2026-12-14", off: 1), burned("2026-12-15", off: 1.5, isLogged: false), burned("2026-12-16", off: 9),
        ])
        #expect(week.burn.completeDays == 2)
        #expect(week.gap == 2.5 * 3600, "The third day is no part of the burn")
        #expect(week.balance.completeDays == 1)
        #expect(week.balanceGap == 3600, "Only the first day has a balance")
        #expect(EnergyStatement(days: []).balanceGap == 0)
    }

    /// Somebody with an iPhone only has a goal of 10,000 steps, walked 8,100 yesterday and the same every day before.
    @Test func aStepGoalNeedsNoWatch() throws {
        var diary = ReportDiary(now: at("2026-12-28", "20:00"))
        diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.steps, .atLeast, 10_000)], overrides: [])
        diary.input.activity = DayRange(start: day("2026-12-14"), end: day("2026-12-28")).days.map {
            importedDay($0.iso, active: 430, steps: 8100)
        }
        let yesterday = try #require(diary.report(.day, "2026-12-27")[.steps])
        #expect(yesterday.target?.status == .below)
        let week = diary.report(.week, "2026-12-27")
        #expect(week[.steps]?.figure.completeDayMean == 8100 && week[.steps]?.figure.completeDays == 7)
        #expect(week[.steps]?.change == 0)
        #expect(week[.totalBurn]?.figure.actual == nil)
    }

    /// A balance exists exactly when nothing speaks against it, whatever the inputs look like.
    @Test func balanceExistsExactlyWithoutIssues() {
        var generator = SystemRandomNumberGenerator()
        var balanced = 0
        for _ in 0..<600 {
            func maybe(_ value: Rational) -> Rational? { Int.random(in: 0..<5, using: &generator) == 0 ? nil : value }
            let food = (0..<Int.random(in: 0...3, using: &generator)).map { _ in maybe(700) }
            let readAt = [at(date, "15:00"), at("2026-12-21", "08:00")].randomElement(using: &generator)!
            let activity: ActivityDay? = Int.random(in: 0..<6, using: &generator) == 0 ? nil : importedDay(
                date, resting: maybe(2000), active: maybe(500),
                from: ["00:05", "00:05", "06:00"].randomElement(using: &generator)!, readAt: readAt
            )
            let now = [at(date, "15:30"), at("2026-12-21", "09:00")].randomElement(using: &generator)!
            let result = energy(food, complete: Bool.random(using: &generator), activity, now: now)
            #expect((result.balance != nil) == result.issues.isEmpty, "\(result.issues)")
            if result.balance != nil { balanced += 1 }
            if let burn = result.burn {
                #expect(burn == 2500)
                #expect(result.burnSoFar == nil)
            }
            let healthIssues: Set<EnergyIssue> = [.intakeIncomplete, .unresolvedFood]
            #expect((result.burn == nil) == !Set(result.issues).isSubset(of: healthIssues), "\(result.issues)")
        }
        #expect(balanced > 0, "The generator has to reach the interesting case")
    }
}
