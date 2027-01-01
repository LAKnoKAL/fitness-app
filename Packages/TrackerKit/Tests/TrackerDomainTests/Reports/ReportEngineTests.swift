import Foundation
import Testing
@testable import TrackerDomain

private func range(_ from: String, _ to: String) -> DayRange { DayRange(start: day(from), end: day(to).adding(days: 1)) }

@Suite struct ReportPeriodTests {
    private func prior(_ scope: ReportScope, _ iso: String, now: String, calendar: ReportingCalendar = kyiv) -> DayRange? {
        var diary = ReportDiary(now: at(now, "12:00"))
        diary.calendar = calendar
        return diary.report(scope, iso).priorRange
    }

    @Test func comparisonsUseTheSameNumberOfElapsedDays() {
        // Month to date.
        #expect(prior(.month, "2026-12-21", now: "2026-12-21") == range("2026-11-01", "2026-11-21"))
        #expect(prior(.month, "2026-12-01", now: "2026-12-01") == range("2026-11-01", "2026-11-01"))
        // The previous month is shorter: clipped to its length.
        #expect(prior(.month, "2026-03-30", now: "2026-03-30") == range("2026-02-01", "2026-02-28"))
        #expect(prior(.month, "2026-03-10", now: "2026-12-21") == range("2026-02-01", "2026-02-28"))
        #expect(prior(.month, "2024-03-31", now: "2024-03-31") == range("2024-02-01", "2024-02-29"))
        // The previous month is longer: the same number of days, not the whole month.
        #expect(prior(.month, "2024-02-29", now: "2024-06-01") == range("2024-01-01", "2024-01-29"))
        #expect(prior(.month, "2027-01-05", now: "2027-01-05") == range("2026-12-01", "2026-12-05"))
        // Weeks, single days and the rolling window.
        #expect(prior(.week, "2026-12-23", now: "2026-12-23") == range("2026-12-14", "2026-12-16"))
        #expect(prior(.week, "2026-12-14", now: "2026-12-23") == range("2026-12-07", "2026-12-13"))
        #expect(prior(.day, "2026-03-01", now: "2026-12-23") == range("2026-02-28", "2026-02-28"))
        #expect(prior(.last7Days, "2026-12-23", now: "2026-12-23") == range("2026-12-10", "2026-12-16"))
        #expect(prior(.month, "2027-02-01", now: "2026-12-23") == nil, "Nothing to compare in the future")
    }

    @Test func elapsedDaysIncludeToday() {
        let diary = ReportDiary(now: at("2026-12-23", "07:00"))
        let week = diary.report(.week, "2026-12-23")
        #expect(week.range == range("2026-12-21", "2026-12-27"))
        #expect(week.elapsed == range("2026-12-21", "2026-12-23"))
        #expect(!week.isOver)
        #expect(week.days.count == 7)
        #expect(week.energy.days.count == 3)
        let last = diary.report(.last7Days, "2026-12-23")
        #expect(last.scope == .last7Days && last.scope.period == nil)
        #expect(last.range == range("2026-12-17", "2026-12-23"))
        #expect(!last.isOver, "It ends today")
        #expect(diary.report(.week, "2026-12-16").isOver)
        let future = diary.report(.month, "2027-02-10")
        #expect(future.elapsed.isEmpty && !future.isOver)
        #expect(future.days.allSatisfy { $0.status == .upcoming })
    }

    @Test func theWeekFollowsTheChosenStart() {
        var diary = ReportDiary(now: at("2026-12-30", "12:00"))
        diary.eat(500, on: "2026-12-26")
        diary.eat(700, on: "2026-12-28")
        // Saturday 26 December belongs to the week of Monday 21, or opens a new Saturday week.
        #expect(diary.report(.week, "2026-12-28")[.energyIntake]?.figure.actual == 700)
        diary.calendar = ReportingCalendar(zoneID: "Europe/Kyiv", weekStart: .saturday)
        let week = diary.report(.week, "2026-12-28")
        #expect(week.range == range("2026-12-26", "2027-01-01"))
        #expect(week[.energyIntake]?.figure.actual == 1200)
    }

    @Test func dayStatusesSeparateGapsFromTodayAndTheFuture() {
        var diary = ReportDiary(now: at("2026-12-25", "08:00"))
        diary.eat(2000, on: "2026-12-21")
        diary.markComplete("2026-12-21", "2026-12-22")
        diary.eat(600, on: "2026-12-23")
        diary.eat(900, on: "2026-12-26", state: .planned)
        let week = diary.report(.week, "2026-12-25")
        #expect(week.days.map(\.status) == [.complete, .complete, .partial, .unlogged, .open, .upcoming, .upcoming])
        #expect(week.days(.unlogged) == [day("2026-12-24")])
        #expect(week.days[1].intake.energy == 0, "Marked complete without food")
        // A marked day with an unresolved amount is not complete.
        diary.eat(nil, on: "2026-12-21", at: "19:00")
        #expect(diary.report(.week, "2026-12-25").days[0].status == .partial)
    }

    @Test func theRequiredRangeIsEnough() {
        var random = ReportRandom(seed: 42)
        for scope in ReportScope.allCases {
            for iso in ["2026-12-31", "2026-03-30", "2024-02-29", "2026-10-25"] {
                let diary = ReportDiary.random(around: day(iso), using: &random)
                let needed = diary.engine.requiredRange(scope, containing: day(iso))
                let interval = diary.calendar.interval(of: needed)
                var trimmed = diary
                trimmed.input.meals.removeAll { !interval.contains($0.instant) }
                trimmed.input.weights.removeAll { !interval.contains($0.instant) }
                trimmed.input.workouts.removeAll { !interval.contains($0.start) }
                trimmed.input.activity.removeAll { !needed.contains($0.date) }
                #expect(trimmed.input.meals.count < diary.input.meals.count)
                #expect(trimmed.report(scope, iso) == diary.report(scope, iso), "\(scope) \(iso)")
            }
        }
    }
}

@Suite struct ReportGoalTests {
    /// S16: a goal changed on Thursday leaves Monday to Wednesday and every earlier week alone.
    @Test func changingAGoalMidWeekKeepsEarlierTargets() throws {
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        for offset in 0..<14 { diary.eat(2100, on: day("2026-12-14").adding(days: offset).iso) }
        let old = ReportDiary.goal(.energyIntake, .atMost, 2200)
        diary.input.goals = GoalBook(revisions: [old], overrides: [])
        let previousWeek = diary.report(.week, "2026-12-14")

        let new = ReportDiary.goal(.energyIntake, .atMost, 2000, from: "2026-12-24")
        diary.input.goals = GoalBook(revisions: [old, new], overrides: [])
        #expect(diary.report(.week, "2026-12-14") == previousWeek)
        let week = try #require(diary.report(.week, "2026-12-21")[.energyIntake])
        #expect(week.series.map { $0.target?.value } == [2200, 2200, 2200, 2000, 2000, 2000, 2000])
        #expect(week.target?.rolled?.value == 14_600)
        #expect(week.target?.full.actual == 14_700)
        #expect(week.target?.full.difference == 100)
        // The month sums the same daily targets.
        #expect(diary.report(.month, "2026-12-21")[.energyIntake]?.target?.rolled?.value == Rational(23 * 2200 + 8 * 2000))
    }

    @Test func aRunningPeriodShowsElapsedAndFullTargets() throws {
        var diary = ReportDiary(now: at("2026-12-23", "20:00"))
        diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.energyIntake, .atMost, 2200)], overrides: [])
        diary.eat(2300, on: "2026-12-21")
        diary.eat(1900, on: "2026-12-22")
        diary.eat(1000, on: "2026-12-23")
        diary.markComplete("2026-12-21")
        let target = try #require(diary.report(.week, "2026-12-23")[.energyIntake]?.target)
        #expect(target.full.target.value == 15_400 && target.full.days == 7)
        #expect(target.elapsed?.target.value == 6600 && target.elapsed?.days == 3)
        #expect(target.elapsed?.actual == 5200)
        #expect(target.elapsed?.difference == -1400)
        #expect(target.completeDays?.target.value == 2200 && target.completeDays?.actual == 2300)
        #expect(target.completeDays?.difference == 100)
        #expect(target.remaining == 10_200)
        #expect(target.status == .undecided)
    }

    @Test func anIndependentWeeklyTargetIsNeverSplitIntoDays() throws {
        var diary = ReportDiary(now: at("2026-12-23", "20:00"))
        diary.eat(5000, on: "2026-12-21")
        let weekly = ReportDiary.goal(.energyIntake, .atMost, 15_000, period: .week)
        diary.input.goals = GoalBook(revisions: [weekly], overrides: [])
        let alone = try #require(diary.report(.week, "2026-12-23")[.energyIntake]?.target)
        #expect(alone.full.target.value == 15_000)
        #expect(alone.rolled == nil && alone.elapsed == nil && alone.completeDays == nil && alone.explicitDifference == nil)
        #expect(alone.remaining == 10_000)

        // With daily targets as well, both stay visible and the weekly one applies.
        diary.input.goals = GoalBook(revisions: [weekly, ReportDiary.goal(.energyIntake, .atMost, 2200)], overrides: [])
        let both = try #require(diary.report(.week, "2026-12-23")[.energyIntake]?.target)
        #expect(both.full.target.value == 15_000)
        #expect(both.rolled?.value == 15_400)
        #expect(both.explicitDifference == -400)
        #expect(both.elapsed?.target.value == 6600)
        // It belongs to the calendar week. The rolling window and the day know nothing about it.
        #expect(diary.report(.last7Days, "2026-12-23")[.energyIntake]?.target?.full.target.value == 15_400)
        #expect(diary.report(.last7Days, "2026-12-23")[.energyIntake]?.target?.explicit == nil)
        #expect(diary.report(.day, "2026-12-23")[.energyIntake]?.target?.full.target.value == 2200)
        // Once the week is over the whole target has elapsed.
        diary.now = at("2026-12-30", "09:00")
        let finished = try #require(diary.report(.week, "2026-12-23")[.energyIntake]?.target)
        #expect(finished.elapsed == finished.full)
    }

    /// Two days without a target must not be held against the five that had one.
    @Test func aGoalThatStartsMidWeekIsComparedWithItsOwnDays() throws {
        var diary = ReportDiary(now: at("2026-12-30", "09:00"))
        for offset in 0..<7 {
            diary.eat(2000, on: day("2026-12-21").adding(days: offset).iso)
            diary.markComplete(day("2026-12-21").adding(days: offset).iso)
        }
        diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.energyIntake, .atMost, 2200, from: "2026-12-23")], overrides: [])
        let intake = try #require(diary.report(.week, "2026-12-21")[.energyIntake])
        #expect(intake.figure.actual == 14_000)
        #expect(intake.target?.full.actual == 10_000 && intake.target?.full.target.value == 11_000)
        #expect(intake.target?.full.days == 5 && intake.target?.rolledDays == 5)
        #expect(intake.target?.status == .met)
    }

    /// Every combination of style, progress and coverage. Unknown is never met.
    @Test func statusNeverTurnsUnknownIntoMet() throws {
        enum When { case running, over }
        func status(
            _ style: GoalTarget.Style, _ value: Rational, upper: Rational? = nil, eaten: Rational?, complete: Bool,
            _ when: When
        ) throws -> GoalStatus? {
            var diary = ReportDiary(now: when == .running ? at("2026-12-20", "15:00") : at("2026-12-21", "09:00"))
            diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.nutrient(.protein), style, value, upper: upper)], overrides: [])
            if let eaten { diary.eat(1000, protein: eaten, on: "2026-12-20") }
            if complete { diary.markComplete("2026-12-20") }
            return try #require(diary.report(.day, "2026-12-20")[.nutrient(.protein)]?.target).status
        }
        // At most: passing it is certain, staying under it only when the day is complete.
        #expect(try status(.atMost, 100, eaten: 90, complete: false, .running) == .undecided)
        #expect(try status(.atMost, 100, eaten: 90, complete: false, .over) == .unknown)
        #expect(try status(.atMost, 100, eaten: 90, complete: true, .over) == .met)
        #expect(try status(.atMost, 100, eaten: 90, complete: true, .running) == .met, "The person closed the day early")
        #expect(try status(.atMost, 100, eaten: 101, complete: false, .running) == .above)
        #expect(try status(.atMost, 100, eaten: 101, complete: false, .over) == .above)
        // At least: reaching it is certain, missing it only when the day is complete.
        #expect(try status(.atLeast, 100, eaten: 100, complete: false, .running) == .met)
        #expect(try status(.atLeast, 100, eaten: 99, complete: false, .running) == .undecided)
        #expect(try status(.atLeast, 100, eaten: 99, complete: false, .over) == .unknown)
        #expect(try status(.atLeast, 100, eaten: 99, complete: true, .over) == .below)
        // About and range have two ends.
        #expect(try status(.about, 100, eaten: 91, complete: true, .over) == .met)
        #expect(try status(.about, 100, eaten: 89, complete: true, .over) == .below)
        #expect(try status(.about, 100, eaten: 111, complete: false, .running) == .above)
        #expect(try status(.about, 100, eaten: 100, complete: false, .over) == .unknown)
        #expect(try status(.range, 100, upper: 120, eaten: 110, complete: true, .over) == .met)
        #expect(try status(.range, 100, upper: 120, eaten: 110, complete: false, .running) == .undecided)
        #expect(try status(.range, 100, upper: 120, eaten: 121, complete: false, .over) == .above)
        #expect(try status(.range, 100, upper: 120, eaten: 99, complete: true, .over) == .below)
        // Nothing logged.
        #expect(try status(.atMost, 100, eaten: nil, complete: false, .running) == .undecided)
        #expect(try status(.atMost, 100, eaten: nil, complete: false, .over) == .unknown)
        #expect(try status(.atMost, 100, eaten: nil, complete: true, .over) == .met, "A stated fast is a real zero")
    }

    /// energy-6: each day against its own target. A day with gaps is neither met nor missed.
    @Test func daysWithinTheTargetAreCounted() throws {
        var diary = ReportDiary(now: at("2026-12-23", "20:00"))
        diary.input.goals = GoalBook(revisions: [
            ReportDiary.goal(.nutrient(.protein), .atLeast, 100), ReportDiary.goal(.totalBurnReference, .about, 2700),
        ], overrides: [])
        diary.eat(1000, protein: 120, on: "2026-12-21")
        diary.eat(1000, protein: 90, on: "2026-12-22")
        diary.eat(1000, protein: 50, on: "2026-12-23")
        func days(_ metric: ReportMetric = .nutrient(.protein)) throws -> [GoalStatus: Int] {
            try #require(diary.report(.week, "2026-12-23")[metric]?.target).dayStatuses
        }
        #expect(try days() == [.met: 1, .unknown: 1, .undecided: 1])
        diary.markComplete("2026-12-22")
        #expect(try days() == [.met: 1, .below: 1, .undecided: 1])
        // A lower target from the 22nd on, and only for days of its own.
        diary.input.goals = GoalBook(revisions: [
            ReportDiary.goal(.nutrient(.protein), .atLeast, 100), ReportDiary.goal(.nutrient(.protein), .atLeast, 80, from: "2026-12-22"),
            ReportDiary.goal(.totalBurnReference, .about, 2700),
        ], overrides: [])
        #expect(try days() == [.met: 2, .undecided: 1])
        #expect(try days(.totalBurn).isEmpty, "Nobody is meant to reach a planning reference")
    }

    /// Next to a mean stands what the target asks of a day, also when it changed on the way.
    @Test func aTargetCanBeReadPerDay() throws {
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        diary.input.goals = GoalBook(revisions: [
            ReportDiary.goal(.totalBurnReference, .about, 2700), ReportDiary.goal(.totalBurnReference, .about, 2350, from: "2026-12-26"),
        ], overrides: [])
        let target = try #require(diary.report(.week, "2026-12-21")[.totalBurn]?.target)
        #expect(target.full.perDay == GoalTarget(.about, 2600))
        let range = TargetComparison(target: GoalTarget(.range, 12_600, upper: 16_800), days: 7, actual: nil)
        #expect(range.perDay == GoalTarget(.range, 1800, upper: 2400))
    }

    @Test func rangeDifferencesMeasureTheDistanceToTheRange() {
        func difference(_ actual: Rational) -> Rational? {
            TargetComparison(target: GoalTarget(.range, 1900, upper: 2200), days: 1, actual: actual).difference
        }
        #expect(difference(1800) == -100)
        #expect(difference(2000) == 0)
        #expect(difference(2350) == 150)
        // A range typed the wrong way round still means the same span.
        #expect(TargetComparison(target: GoalTarget(.range, 2200, upper: 1900), days: 1, actual: 2000).difference == 0)
    }

    @Test func lessThanValuesKeepALimitOpen() throws {
        var diary = ReportDiary(now: at("2026-12-21", "09:00"))
        var food = ReportDiary.food(500)
        food.nutrients = NutrientVector([.energy: NutrientAmount(500), .salt: NutrientAmount("0.5", qualifier: .lessThan)])
        for _ in 0..<2 {
            diary.input.meals.append(ReportDiary.meal(food, at: at("2026-12-20", "13:00")))
        }
        diary.markComplete("2026-12-20")
        func status(_ limit: Rational) throws -> GoalStatus? {
            diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.nutrient(.salt), .atMost, limit)], overrides: [])
            return try #require(diary.report(.day, "2026-12-20")[.nutrient(.salt)]?.target).status
        }
        #expect(try status(1) == .met)
        #expect(try status("0.9") == .unknown, "Up to one gram may be in there")
    }

    /// A goal that has no line in the report would silently disappear from the app.
    @Test func everyGoalHasItsLine() {
        let goals: [GoalMetric] = [
            .energyIntake, .nutrient(.iodine), .nutrient(.custom("Інозитол")), .activeEnergy, .steps, .trainingSessions,
            .trainingMinutes, .totalBurnReference, .weight, .adherence(nil), .adherence(UUID()),
        ]
        var diary = ReportDiary(now: at("2026-12-23", "20:00"))
        diary.input.goals = GoalBook(revisions: goals.enumerated().map {
            ReportDiary.goal($0.element, .atLeast, Rational($0.offset + 1))
        }, overrides: [])
        for scope in ReportScope.allCases {
            let judged = diary.report(scope, "2026-12-23").metrics.filter { $0.target != nil }
            #expect(Set(judged.compactMap(\.metric.goalMetric)) == Set(goals), "\(scope)")
            #expect(judged.count == goals.count, "\(scope)")
            for line in judged {
                let value = line.target?.full.target.value, goal = line.metric.goalMetric
                let daily = goals.firstIndex { $0 == goal }.map { Rational($0 + 1) }
                let days = goal?.isAdditive == true ? line.series.count : 1
                #expect(value == daily.map { $0 * Rational(days) }, "\(scope) \(line.id)")
            }
        }
    }

    /// One target for one day, and no goal for the other days.
    @Test func aOneOffAloneHasItsLine() throws {
        var diary = ReportDiary(now: at("2026-12-21", "20:00"))
        diary.eat(2000, on: "2026-12-21")
        let once = GoalOverride(metric: .nutrient(.vitaminC), period: .day, start: day("2026-12-21"), target: GoalTarget(.atLeast, 100))
        diary.input.goals = GoalBook(revisions: [], overrides: [once])
        let line = try #require(diary.report(.day, "2026-12-21")[.nutrient(.vitaminC)])
        #expect(line.target?.full.target == once.target)
        #expect(line.figure.actual == nil, "The food does not state it")
        #expect(diary.report(.day, "2026-12-20")[.nutrient(.vitaminC)]?.target == nil)
        #expect(diary.input.goals.metrics == [.nutrient(.vitaminC)])
    }

    /// Whoever stays inside every daily target stays inside the week, also with a holiday of another kind.
    @Test func aHolidayOfAnotherKindDoesNotShrinkTheWeek() throws {
        let daily = ReportDiary.goal(.energyIntake, .range, 2100, upper: 2400)
        let party = GoalOverride(metric: .energyIntake, period: .day, start: day("2026-12-25"), target: GoalTarget(.atMost, 3300))
        var diary = ReportDiary(now: at("2026-12-21", "07:00"))
        diary.input.goals = GoalBook(revisions: [daily], overrides: [])
        #expect(diary.report(.week, "2026-12-21")[.energyIntake]?.target?.remaining == 16_800)
        diary.input.goals = GoalBook(revisions: [daily], overrides: [party])
        #expect(diary.report(.week, "2026-12-21")[.energyIntake]?.target?.remaining == 17_700)

        diary.now = at("2026-12-28", "09:00")
        for offset in 0..<7 {
            let iso = day("2026-12-21").adding(days: offset).iso
            diary.eat(offset == 4 ? 3300 : 2400, on: iso)
            diary.markComplete(iso)
            #expect(diary.report(.day, iso)[.energyIntake]?.target?.status == .met)
        }
        let week = try #require(diary.report(.week, "2026-12-21")[.energyIntake]?.target)
        #expect(week.full.actual == 17_700 && week.status == .met && week.full.difference == 0)
        // A target for the whole week is measured against what the days allow.
        let own = GoalOverride(metric: .energyIntake, period: .week, start: day("2026-12-21"), target: GoalTarget(.atMost, 16_000))
        diary.input.goals = GoalBook(revisions: [daily], overrides: [party, own])
        #expect(diary.report(.week, "2026-12-21")[.energyIntake]?.target?.explicitDifference == -1700)
    }

    @Test func aBurnReferenceIsShownAndNotJudged() throws {
        var diary = ReportDiary(now: at("2026-12-21", "09:00"))
        diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.totalBurnReference, .about, 2700)], overrides: [])
        diary.input.activity = [importedDay("2026-12-20", resting: 2000, active: 600)]
        let target = try #require(diary.report(.day, "2026-12-20")[.totalBurn]?.target)
        #expect(target.full.difference == -100)
        #expect(target.status == nil && target.remaining == nil)
    }

    @Test func summingTargetsMatchesTheGoalBook() {
        var random = ReportRandom(seed: 7)
        let start = day("2026-12-01")
        for _ in 0..<60 {
            let styles: [GoalTarget.Style] = Bool.random(using: &random) ? [.atMost] : GoalTarget.Style.allCases
            let overrides = (0..<Int.random(in: 0...6, using: &random)).map { _ in
                let date = start.adding(days: Int.random(in: 0..<31, using: &random))
                let value = Rational(Int.random(in: 1...99, using: &random), 7)
                let target = GoalTarget(styles.randomElement(using: &random)!, value, upper: 20)
                return GoalOverride(metric: .steps, period: .day, start: date, target: target)
            }
            let first = start.adding(days: Int.random(in: -3...20, using: &random))
            let daily = ReportDiary.goal(.steps, styles.randomElement(using: &random)!, 11, upper: 13, from: first.iso)
            let book = GoalBook(revisions: [daily], overrides: overrides)
            let month = kyiv.month(containing: start)
            let own = GoalTarget.total(of: month.days.compactMap { book.dailyTarget(.steps, on: $0) })
            #expect(own == book.rolledTarget(.steps, over: month)?.target)
        }
    }
}

@Suite struct ReportSectionTests {
    /// S10 in a report: unknown burn, never zero, and an optional estimate that stays on its own line.
    @Test func noHealthDataLeavesTheModelSeparate() throws {
        var diary = ReportDiary(now: at("2026-12-21", "09:00"))
        diary.eat(2100, on: "2026-12-20")
        diary.markComplete("2026-12-20")
        diary.input.activity = [importedDay("2026-12-20")]
        diary.input.expenditure = .manual(kilocalories: 2500)
        let report = diary.report(.day, "2026-12-20")
        for metric in [ReportMetric.activeEnergy, .restingEnergy, .totalBurn, .balance, .steps, .exerciseMinutes, .trainingSessions] {
            #expect(report[metric]?.figure.actual == nil, "\(metric)")
            #expect(report[metric]?.figure.coverage == .unavailable)
            #expect(report.contributors(to: metric).isEmpty)
        }
        #expect(report.energy.days[0].issues == [.noHealthData])
        #expect(report.modeled.total == 2500)
        #expect(report.modeled.reasons.isEmpty)
        // The same estimate next to real Health data changes no Health figure.
        diary.input.activity = [importedDay("2026-12-20", resting: 2000, active: 600)]
        let measured = diary.report(.day, "2026-12-20")
        #expect(measured[.totalBurn]?.figure.actual == 2600)
        #expect(measured.modeled == report.modeled)
        diary.input.expenditure = .formula(activityFactor: "1.4")
        #expect(diary.report(.day, "2026-12-20").modeled.total == nil)
        #expect(diary.report(.day, "2026-12-20").modeled.reasons.contains(.weightMissing))
        #expect(diary.report(.day, "2026-12-20").energy == measured.energy)
    }

    /// Somebody who charges the watch every day has whole days, and still hours are missing from every sum of them.
    @Test func missingHoursAreAddedUpForThePeriodAndTheOneBefore() throws {
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        for offset in 0..<7 {
            let date = day("2026-12-21").adding(days: offset)
            diary.input.activity.append(importedDay(date.iso, resting: 1900, active: 400, hoursOff: 1.5))
            // The week before had one long charge, and one day that cannot count.
            let before = date.adding(days: -7)
            diary.input.activity.append(importedDay(before.iso, resting: 1900, active: 400, hoursOff: offset == 0 ? 1 : offset == 1 ? 6 : 0))
        }
        // Only two of the seven days have a balance.
        for iso in ["2026-12-22", "2026-12-23"] {
            diary.eat(2000, on: iso)
            diary.markComplete(iso)
        }
        let report = diary.report(.week, "2026-12-21")
        let burn = try #require(report[.totalBurn]), balance = try #require(report[.balance])
        // Ten minutes at the end of every day and five at its start are not recorded either.
        #expect(burn.figure.completeDays == 7 && burn.gap == 7 * (1.5 * 3600 + 15 * 60))
        #expect(balance.figure.completeDays == 2 && balance.gap == 2 * (1.5 * 3600 + 15 * 60))
        #expect(burn.prior?.completeDays == 6 && burn.priorGap == 3600 + 15 * 60, "A day without a burn lacks nothing in the sum")
        #expect(balance.priorGap == 0)
        for metric in [ReportMetric.activeEnergy, .restingEnergy, .steps, .energyIntake] {
            #expect(report[metric]?.gap == 0 && report[metric]?.priorGap == 0, "\(metric)")
        }
    }

    /// A period that begins before the person is of age has an estimate for the later days only.
    @Test func theModelNamesTheDaysItCovers() {
        var diary = ReportDiary(now: at("2027-01-03", "20:00"))
        diary.input.expenditure = .manual(kilocalories: 2500)
        #expect(diary.report(.week, "2027-01-03").modeled.total == 17_500)
        #expect(diary.report(.week, "2027-01-03").modeled.days == 7)
        diary.input.profile.birthYear = 2008
        let series = diary.report(.week, "2027-01-03").modeled
        #expect(series.total == 7500 && series.days == 3)
        #expect(series.dayMean == 2500, "Days without an estimate do not pull it down")
        diary.input.expenditure = .none
        #expect(diary.report(.week, "2027-01-03").modeled.dayMean == nil)
    }

    /// The days a report asks for are enough to know the burn of the period and of the one before.
    @Test func readingTheRequiredRangeCompletesTheReport() async throws {
        let reader = FakeHealthReader()
        for offset in 0..<58 {
            let whole = kyiv.interval(of: day("2026-11-01").adding(days: offset))
            reader.add(.init(.restingEnergy, 2000, over: whole.lowerBound...whole.upperBound))
            reader.add(.init(.activeEnergy, 400, over: whole.lowerBound.addingTimeInterval(36_000)...whole.lowerBound.addingTimeInterval(40_000)))
        }
        let clock = TestClock(at("2026-12-28", "09:00"))
        let sync = HealthSync(reader: reader, cache: InMemoryHealthCache(), clock: clock,
                              basis: .init(zoneID: "Europe/Kyiv", metrics: Set(HealthMetric.allCases)))
        var diary = ReportDiary(now: clock.now)
        diary.input.activity = try await sync.sync(.launch).days
        #expect(diary.report(.month, "2026-12-28")[.totalBurn]?.figure.completeDays == 7)
        let range = diary.engine.requiredRange(.month, containing: day("2026-12-28"))
        diary.input.activity = try await sync.sync(.show(range)).days
        let burn = try #require(diary.report(.month, "2026-12-28")[.totalBurn])
        #expect(burn.figure.completeDays == 27, "Today is still running")
        #expect(burn.prior?.completeDays == 28)
        #expect(burn.change == 0)
    }

    /// S09 from Health to the report: one workout, one deletion, three periods.
    @Test func healthChangesReachEveryPeriodOnce() async throws {
        let reader = FakeHealthReader()
        let date = "2026-12-20"
        let whole = kyiv.interval(of: day(date))
        reader.add(.init(.restingEnergy, 2000, over: whole.lowerBound...whole.upperBound))
        reader.add(.init(.activeEnergy, 400, over: at(date, "09:00")...at(date, "17:00")))
        let extra = FakeHealthReader.Sample(.activeEnergy, 200, over: at(date, "18:00")...at(date, "19:30"))
        reader.add(extra)
        let clock = TestClock(at("2026-12-21", "09:00"))
        let sync = HealthSync(reader: reader, cache: InMemoryHealthCache(), clock: clock,
                              basis: .init(zoneID: "Europe/Kyiv", metrics: Set(HealthMetric.allCases)))
        var diary = ReportDiary(now: clock.now)
        diary.eat(2100, on: date)
        diary.markComplete(date)

        func check(_ trigger: HealthSyncTrigger, burn: Rational, sessions: Rational?) async throws {
            let snapshot = try await sync.sync(trigger)
            diary.input.activity = snapshot.days
            diary.input.workouts = snapshot.workouts
            for scope in [ReportScope.day, .week, .month] {
                let report = diary.report(scope, date)
                #expect(report[.totalBurn]?.figure.actual == burn, "\(scope)")
                #expect(report[.balance]?.figure.actual == 2100 - burn, "\(scope)")
                #expect(report[.trainingSessions]?.figure.actual == sessions, "\(scope)")
            }
        }
        try await check(.launch, burn: 2600, sessions: nil)
        reader.add(HealthWorkout(start: at(date, "18:00"), end: at(date, "19:30"), activityCode: 50, kilocalories: 200))
        try await check(.refresh(DayRange(day: day(date))), burn: 2600, sessions: 1)
        try await check(.foreground, burn: 2600, sessions: 1)
        reader.delete(extra.id)
        try await check(.change(HealthChange(.activeEnergy, [.deleted(extra.id)])), burn: 2400, sessions: 1)
        try await check(.launch, burn: 2400, sessions: 1)
    }

    /// The same day read twice is one day. The newer read wins, whatever order they arrive in.
    @Test func aDayThatArrivesTwiceCountsOnce() {
        let old = importedDay("2026-12-20", resting: 2000, active: 500, readAt: at("2026-12-21", "07:00"))
        let new = importedDay("2026-12-20", resting: 2000, active: 600, readAt: at("2026-12-21", "08:00"))
        for days in [[old, new], [new, old]] {
            var diary = ReportDiary(now: at("2026-12-21", "09:00"))
            diary.input.activity = days
            let report = diary.report(.month, "2026-12-20")
            #expect(report[.totalBurn]?.figure.actual == 2600)
            #expect(report[.totalBurn]?.figure.observedDays == 1)
            #expect(report.contributors(to: .activeEnergy).map(\.value) == [600])
        }
    }

    @Test func workoutsCountOnTheirStartAndSplitTheirMinutes() throws {
        var diary = ReportDiary(now: at("2027-01-10", "09:00"))
        let party = HealthWorkout(start: at("2026-12-31", "23:15"), end: at("2027-01-01", "00:45"), activityCode: 77)
        // Ninety minutes on the clock, a third of them paused.
        let paused = HealthWorkout(start: at("2026-12-30", "18:00"), end: at("2026-12-30", "19:30"), activityCode: 50, recordedTime: 3600)
        diary.input.workouts = [party, paused]
        diary.input.activity = ["2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02"].map { importedDay($0, resting: 2000) }
        func figure(_ metric: ReportMetric, _ scope: ReportScope, _ iso: String) -> Rational? {
            diary.report(scope, iso)[metric]?.figure.actual
        }
        #expect(figure(.trainingSessions, .day, "2026-12-31") == 1)
        #expect(figure(.trainingSessions, .day, "2027-01-01") == 0)
        #expect(figure(.trainingMinutes, .day, "2026-12-31") == 45)
        #expect(figure(.trainingMinutes, .day, "2027-01-01") == 45)
        #expect(figure(.trainingSessions, .month, "2026-12-01") == 2)
        #expect(figure(.trainingMinutes, .month, "2026-12-01") == 105)
        #expect(figure(.trainingSessions, .month, "2027-01-01") == 0)
        #expect(figure(.trainingMinutes, .month, "2027-01-01") == 45)
        #expect(figure(.trainingMinutes, .week, "2027-01-01") == 150)
        let january = diary.report(.month, "2027-01-01")
        #expect(january.workouts == [party], "It reaches into January, so January shows it")
        #expect(january.contributors(to: .trainingSessions).isEmpty)
        #expect(january.contributors(to: .trainingMinutes).map(\.value) == [45])
        let week = diary.report(.week, "2027-01-01").contributors(to: .trainingMinutes)
        #expect(week.map(\.source) == [.workout(paused.id), .workout(party.id), .workout(party.id)])
        #expect(Set(week.map(\.id)).count == 3)
    }

    @Test func noWorkoutsIsZeroOnlyWhenWorkoutsAreReadable() {
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        diary.input.activity = (0..<7).map { importedDay(day("2026-12-21").adding(days: $0).iso, resting: 2000, active: 400) }
        #expect(diary.report(.week, "2026-12-21")[.trainingSessions]?.figure.actual == nil)
        // One workout in October proves that Health lets us read them.
        diary.input.workouts = [HealthWorkout(start: at("2026-10-05", "18:00"), end: at("2026-10-05", "19:00"), activityCode: 50)]
        let sessions = diary.report(.week, "2026-12-21")[.trainingSessions]
        #expect(sessions?.figure.actual == 0)
        #expect(sessions?.figure.coverage == .usable)
        // A day nobody read is still unknown.
        #expect(diary.report(.week, "2026-12-14")[.trainingSessions]?.figure.actual == nil)
        // So is a day that was read and about which Health has nothing at all.
        diary.input.activity = [ActivityDay(date: day("2026-06-10"), totals: [], refreshedAt: at("2026-12-28", "09:00"), calendar: kyiv)]
        #expect(diary.report(.day, "2026-06-10")[.trainingSessions]?.figure.actual == nil)
        #expect(diary.report(.day, "2026-06-10")[.trainingMinutes]?.figure.actual == nil)
        // So is a day before the history that Health shares.
        diary.input.activity = [ActivityDay(
            date: day("2026-12-21"), totals: [], refreshedAt: at("2026-12-28", "09:00"), calendar: kyiv,
            readableFrom: [.workouts: at("2026-12-25", "00:00")]
        )]
        #expect(diary.report(.day, "2026-12-21")[.trainingSessions]?.figure.actual == nil)
    }

    /// A day nobody read can hide a workout, so a week that was hardly read is no week without training.
    @Test func trainingIsComparedOnlyWhenBothPeriodsWereRead() {
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        func read(_ offsets: Range<Int>) -> [ActivityDay] {
            offsets.map { importedDay(day("2026-12-21").adding(days: $0).iso, resting: 2000, active: 400) }
        }
        diary.input.workouts = ["2026-12-21", "2026-12-23", "2026-12-25"].map {
            HealthWorkout(start: at($0, "18:00"), end: at($0, "19:30"), activityCode: 50)
        }
        diary.input.activity = read(-1..<7)
        let hardly = diary.report(.week, "2026-12-21")
        #expect(hardly[.trainingSessions]?.prior?.observedDays == 1)
        #expect(hardly[.trainingSessions]?.change == nil && hardly[.trainingMinutes]?.change == nil)

        diary.input.activity = read(-7..<7)
        let week = diary.report(.week, "2026-12-21")
        #expect(week[.trainingSessions]?.change == 3 && week[.trainingMinutes]?.change == 270)
        // Today is always read before it is over. That is no reason to say nothing all week.
        diary.now = at("2026-12-23", "20:00")
        diary.input.activity = read(-7..<2) + [importedDay("2026-12-23", resting: 1600, active: 300, to: "19:55", readAt: diary.now)]
        #expect(diary.report(.week, "2026-12-23")[.trainingSessions]?.change == 2)

        // Only the history since Friday is shared. Nothing can be said about the days before it.
        diary.now = at("2026-12-28", "09:00")
        diary.input.activity = (-7..<7).map { offset in
            let date = day("2026-12-21").adding(days: offset)
            return ActivityDay(
                date: date, totals: [HealthDayTotal(.steps, on: date, value: 5000)], refreshedAt: diary.now, calendar: kyiv,
                readableFrom: [.workouts: at("2026-12-18", "00:00")]
            )
        }
        #expect(diary.report(.week, "2026-12-21")[.trainingSessions]?.change == nil)
    }

    /// March has three days more than February. Whoever trains every day in both does not train more.
    @Test func trainingInMonthsOfDifferentLengthIsComparedAtOnePace() {
        var diary = ReportDiary(now: at("2026-04-10", "09:00"))
        for offset in 0..<59 {
            let iso = day("2026-02-01").adding(days: offset).iso
            diary.input.activity.append(importedDay(iso, resting: 2000, active: 400))
            diary.input.workouts.append(HealthWorkout(start: at(iso, "18:00"), end: at(iso, "19:00"), activityCode: 50))
        }
        let march = diary.report(.month, "2026-03-10")
        #expect(march[.trainingSessions]?.figure.actual == 31 && march[.trainingSessions]?.prior?.actual == 28)
        #expect(march[.trainingSessions]?.change == 0 && march[.trainingMinutes]?.change == 0)
        // Month to date has the same number of days on both sides.
        diary.now = at("2026-03-10", "21:00")
        diary.input.workouts.removeAll { $0.start > diary.now || $0.start == at("2026-03-04", "18:00") }
        #expect(diary.report(.month, "2026-03-10")[.trainingSessions]?.change == -1)
    }

    /// Two products with 1 of 1 and 1 of 9 are 2 of 10, not the mean of 100 % and 11 %.
    @Test func adherenceAddsCountsAndNeverAveragesPercentages() throws {
        let vitamin = UUID(), tablet = UUID()
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        diary.input.adherence = [
            vitamin: [day("2026-12-21"): AdherenceCounts(taken: 1)],
            tablet: [
                day("2026-12-21"): AdherenceCounts(taken: 1, skipped: 2),
                day("2026-12-22"): AdherenceCounts(partial: 1, skipped: 2),
                day("2026-12-23"): AdherenceCounts(unlogged: 3),
                day("2026-12-14"): AdherenceCounts(taken: 1, skipped: 1),
            ],
        ]
        let week = diary.report(.week, "2026-12-21")
        let all = try #require(week[.adherence(nil)])
        #expect(all.figure.actual == Rational(2, 10))
        #expect(all.figure.doses == AdherenceCounts(taken: 2, partial: 1, skipped: 4, unlogged: 3))
        #expect(all.figure.coverage == .partial, "Unlogged doses are unknown")
        #expect(all.figure.completeDayMean == nil)
        #expect(all.prior?.doses == AdherenceCounts(taken: 1, skipped: 1))
        #expect(all.change == Rational(2, 10) - Rational(1, 2))
        #expect(week[.adherence(vitamin)]?.figure.actual == 1)
        #expect(week[.adherence(vitamin)]?.prior?.actual == nil, "Nothing was due. That is N/A, not zero")
        #expect(week[.adherence(vitamin)]?.change == nil)
        #expect(week.contributors(to: .adherence(tablet)).map(\.date.iso) == ["2026-12-21", "2026-12-22", "2026-12-23"])
        #expect(week.contributors(to: .adherence(nil)).count == 4)
        #expect(diary.report(.day, "2026-12-27")[.adherence(nil)]?.figure.actual == nil)
        #expect(ReportDiary(now: diary.now).report(.week, "2026-12-21")[.adherence(nil)] == nil, "No products, no line")
    }

    @Test func adherenceGoalsRespectUnloggedDoses() throws {
        let product = UUID()
        func status(_ counts: AdherenceCounts, now: String = "2026-12-28") throws -> GoalStatus? {
            var diary = ReportDiary(now: at(now, "09:00"))
            diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.adherence(product), .atLeast, "0.8")], overrides: [])
            diary.input.adherence = [product: [day("2026-12-21"): counts]]
            return try #require(diary.report(.week, "2026-12-21")[.adherence(product)]?.target).status
        }
        #expect(try status(AdherenceCounts(taken: 8, skipped: 2)) == .met)
        #expect(try status(AdherenceCounts(taken: 7, unlogged: 3)) == .unknown, "The missing ones may have been taken")
        #expect(try status(AdherenceCounts(taken: 7, skipped: 3)) == .below)
        #expect(try status(AdherenceCounts(taken: 5, skipped: 3, unlogged: 2)) == .below, "Too few even if both were taken")
        #expect(try status(AdherenceCounts()) == .unknown)
        #expect(try status(AdherenceCounts(taken: 8, skipped: 2), now: "2026-12-22") == .undecided)
    }

    @Test func weightIsATrendAndNeverASum() throws {
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        for offset in 0..<7 { diary.weigh(81, on: day("2026-12-14").adding(days: offset).iso) }
        for offset in [0, 2, 4, 6] { diary.weigh(80, on: day("2026-12-21").adding(days: offset).iso) }
        diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.weight, .atMost, 78)], overrides: [])
        let week = diary.report(.week, "2026-12-21")
        let weight = try #require(week[.weight])
        #expect(weight.figure.actual == 80)
        #expect(weight.figure.observedDays == 4)
        #expect(weight.figure.completeDayMean == nil)
        #expect(weight.series.map(\.value) == [80, nil, 80, nil, 80, nil, 80])
        #expect(weight.prior?.actual == 81)
        #expect(weight.change == -1)
        #expect(week.weight.observations.count == 4)
        #expect(week.weight.trend.map(\.observedDays) == [7, 6, 6, 5, 5, 4, 4])
        #expect(week.weight.start.mean == 81 && week.weight.end.mean == 80)
        #expect(week.weight.change?.direction == .down)
        #expect(week.weight.change == week.weight.recentChange)
        #expect(weight.target?.full.difference == 2)
        #expect(weight.target?.status == .above)
        #expect(weight.target?.rolled == nil && weight.target?.elapsed == nil)
        #expect(week.contributors(to: .weight).count == 4)
        // Windows of neighbouring days overlap, so a day is not compared with yesterday.
        #expect(diary.report(.day, "2026-12-27")[.weight]?.change == nil)
        #expect(diary.report(.day, "2026-12-27").weight.recentChange?.kilograms == -1)
        // Three weighings are too few for a trend. The measurements themselves stay visible.
        let sparse = diary.report(.week, "2026-12-28")
        #expect(sparse[.weight]?.figure.actual == nil || sparse.weight.end.observedDays >= 4)
        var few = ReportDiary(now: diary.now)
        few.weigh(80, on: "2026-12-21")
        #expect(few.report(.week, "2026-12-21")[.weight]?.figure.actual == nil)
        #expect(few.report(.week, "2026-12-21").weight.observations.map(\.kilograms) == [80])
    }

    /// Weighed on the first ten days of the month and on the last eight.
    @Test func everyMeasuredDayLeadsToItsRecord() throws {
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        for offset in Array(0..<10) + Array(20..<28) { diary.weigh(80, on: day("2026-12-01").adding(days: offset).iso) }
        let month = diary.report(.month, "2026-12-28")
        let measured = try #require(month[.weight]).series.filter { $0.value != nil }.map(\.date)
        #expect(measured.count == 18)
        #expect(month.contributors(to: .weight).map(\.date) == measured)
        #expect(month.weight.observations.count == 18 && month.weight.end.observedDays == 7)
        // The mean of a week that has just begun reaches back before it, and so do its records.
        #expect(diary.report(.week, "2026-12-28").contributors(to: .weight).map(\.date.iso).first == "2026-12-22")
        // A day shows the days behind its mean, as before.
        #expect(diary.report(.day, "2026-12-10").contributors(to: .weight).count == 7)
    }

    /// 120 kcal of a supplement every day and food on three of them. The other four days say nothing about food.
    @Test func aSupplementIsNoRecordOfFood() throws {
        var diary = ReportDiary(now: at("2026-12-28", "09:00"))
        for iso in ["2026-12-21", "2026-12-22", "2026-12-23"] { diary.eat(2000, protein: 100, on: iso) }
        func amount(_ value: Rational) -> NutrientTotal { NutrientTotal(known: value, knownCount: 1, unknownCount: 0) }
        for offset in 0..<7 {
            diary.input.supplements[day("2026-12-21").adding(days: offset)] = [
                .energy: amount(120), .protein: amount(20), .vitaminD: amount(25),
            ]
        }
        let week = diary.report(.week, "2026-12-21")
        let energy = try #require(week[.energyIntake]?.figure), protein = try #require(week[.nutrient(.protein)]?.figure)
        #expect(energy.actual == 6840 && protein.actual == 440, "What was taken stays in the total")
        #expect(energy.observedDays == 3 && energy.observedDayMean == 2120)
        #expect(protein.observedDays == 3 && protein.observedDayMean == 120)
        #expect(week.contributors(to: .energyIntake).compactMap(\.value).sum() == energy.actual)
        // Vitamins come from supplements, so there a tablet is a record.
        #expect(week[.nutrient(.vitaminD)]?.figure.observedDays == 7)
        #expect(week[.nutrient(.vitaminD)]?.figure.observedDayMean == 25)
        // A day marked complete without food is a stated fast and not a gap.
        diary.markComplete("2026-12-24")
        let marked = try #require(diary.report(.week, "2026-12-21")[.energyIntake]?.figure)
        #expect(marked.observedDays == 4 && marked.completeDays == 1 && marked.completeDayMean == 120)
    }

    @Test func supplementsJoinFoodWithHonestCoverage() throws {
        var diary = ReportDiary(now: at("2026-12-21", "09:00"))
        var food = ReportDiary.food(500)
        food.nutrients[.vitaminD] = NutrientAmount(3)
        diary.input.meals = [ReportDiary.meal(food, at: at("2026-12-20", "13:00"))]
        diary.markComplete("2026-12-20")
        diary.input.supplements = [day("2026-12-20"): [
            .vitaminD: NutrientTotal(known: 20, knownCount: 2, unknownCount: 0),
            .energy: NutrientTotal(known: 10, knownCount: 1, unknownCount: 1),
        ]]
        let report = diary.report(.day, "2026-12-20")
        let vitamin = try #require(report[.nutrient(.vitaminD)])
        #expect(vitamin.figure.actual == 23)
        #expect(vitamin.figure.coverage == .usable)
        #expect(vitamin.sources?.food.known == 3 && vitamin.sources?.supplements.known == 20)
        #expect(report.contributors(to: .nutrient(.vitaminD)).map(\.value) == [3, 20])
        #expect(report[.energyIntake]?.figure.actual == 510)
        #expect(report[.energyIntake]?.figure.coverage == .usable, "A tablet without declared calories blocks nothing")

        // Food that does not state the vitamin leaves a known part, marked partial.
        diary.eat(300, on: "2026-12-20", at: "19:00")
        let partial = try #require(diary.report(.day, "2026-12-20")[.nutrient(.vitaminD)])
        #expect(partial.figure.actual == 23)
        #expect(partial.figure.coverage == .partial)
        #expect(partial.figure.completeDayMean == nil && partial.figure.observedDayMean == 23)
        #expect(diary.report(.day, "2026-12-20").contributors(to: .nutrient(.vitaminD)).map(\.value) == [3, nil, 20],
                "The entry that explains the gap is listed")
    }

    @Test func plansStayBelowTheLine() throws {
        var diary = ReportDiary(now: at("2026-12-23", "12:00"))
        diary.eat(600, on: "2026-12-23")
        diary.eat(800, on: "2026-12-23", at: "19:00", state: .planned)
        diary.eat(900, on: "2026-12-24", state: .planned)
        diary.eat(400, on: "2026-12-23", state: .proposed)
        diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.energyIntake, .atMost, 2200)], overrides: [])
        let today = try #require(diary.report(.day, "2026-12-23")[.energyIntake])
        #expect(today.figure.actual == 600)
        #expect(today.sources?.planned.known == 800)
        #expect(today.target?.remaining == 1600)
        let week = try #require(diary.report(.week, "2026-12-23")[.energyIntake])
        #expect(week.figure.actual == 600)
        #expect(week.sources?.planned.known == 1700)
        #expect(diary.report(.week, "2026-12-23").contributors(to: .energyIntake).count == 1)
        // Nothing eaten yet today leaves the whole budget. A past day without entries leaves an unknown.
        let empty = ReportDiary(now: diary.now)
        var budget = empty
        budget.input.goals = diary.input.goals
        #expect(budget.report(.day, "2026-12-23")[.energyIntake]?.target?.remaining == 2200)
        #expect(budget.report(.day, "2026-12-22")[.energyIntake]?.target?.remaining == nil)
    }

    @Test func comparisonsDiscloseCoverageAndCompareOnlyMeans() throws {
        var diary = ReportDiary(now: at("2026-12-23", "20:00"))
        let eaten: [(String, Rational)] = [
            ("2026-12-14", 2000), ("2026-12-15", 2200), ("2026-12-16", 700), ("2026-12-21", 1900), ("2026-12-22", 2000),
        ]
        for (iso, value) in eaten { diary.eat(value, on: iso) }
        diary.eat(9000, on: "2026-12-17")
        diary.markComplete("2026-12-14", "2026-12-15", "2026-12-17", "2026-12-21")
        let intake = try #require(diary.report(.week, "2026-12-23")[.energyIntake])
        #expect(intake.prior?.actual == 4900, "Thursday of last week is outside the comparison")
        #expect(intake.prior?.days == 3 && intake.prior?.completeDays == 2)
        #expect(intake.figure.completeDays == 1)
        #expect(intake.figure.completeDayMean == 1900 && intake.prior?.completeDayMean == 2100)
        #expect(intake.change == -200)
        // Without a complete day on one side there is nothing fair to say.
        diary.input.reviews.removeAll { $0.date == day("2026-12-21") }
        #expect(diary.report(.week, "2026-12-23")[.energyIntake]?.change == nil)
    }

    @Test func metricsKeepAStableOrder() {
        let product = UUID()
        var diary = ReportDiary(now: at("2026-12-23", "20:00"))
        #expect(diary.report(.day, "2026-12-23").metrics.map(\.metric).prefix(4)
            == [.energyIntake, .nutrient(.protein), .nutrient(.fat), .nutrient(.carbohydrate)])
        diary.input.supplements = [day("2026-12-23"): [
            .custom("Інозитол"): NutrientTotal(known: 1, knownCount: 1, unknownCount: 0),
            .zinc: NutrientTotal(known: 10, knownCount: 1, unknownCount: 0),
        ]]
        diary.input.goals = GoalBook(revisions: [
            ReportDiary.goal(.nutrient(.fiber), .atLeast, 30), ReportDiary.goal(.adherence(product), .atLeast, 1),
        ], overrides: [])
        let metrics = diary.report(.day, "2026-12-23").metrics.map(\.metric)
        #expect(Array(metrics.prefix(7)) == [.energyIntake, .nutrient(.protein), .nutrient(.fat), .nutrient(.carbohydrate),
                                             .nutrient(.fiber), .nutrient(.zinc), .nutrient(.custom("Інозитол"))])
        #expect(Array(metrics.suffix(3)) == [.weight, .adherence(nil), .adherence(product)])
        #expect(Set(metrics.map(\.id)).count == metrics.count)
    }
}
