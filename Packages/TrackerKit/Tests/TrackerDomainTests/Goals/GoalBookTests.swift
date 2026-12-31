import Foundation
import Testing
@testable import TrackerDomain

@Suite struct GoalBookTests {
    private func week(_ start: Weekday, containing iso: String) -> DayRange {
        ReportingCalendar(zoneID: "Europe/Kyiv", weekStart: start).week(containing: day(iso))
    }

    // MARK: Another first day of the week

    /// A one-off and a goal for the week from Monday 21 December. The Saturday week from the 19th has five of its days.
    @Test func weekGoalsSurviveAnotherFirstDayOfTheWeek() {
        let book = GoalBook(revisions: [
            ReportDiary.goal(.energyIntake, .atMost, 2400),
            ReportDiary.goal(.trainingSessions, .atLeast, 2, period: .week, from: "2026-11-02"),
            ReportDiary.goal(.trainingSessions, .atLeast, 3, period: .week, from: "2026-12-21"),
        ], overrides: [
            GoalOverride(metric: .energyIntake, period: .week, start: day("2026-12-21"), target: GoalTarget(.atMost, 18_000)),
        ])
        func energy(_ range: DayRange) -> Rational? { book.periodTarget(.energyIntake, period: .week, range: range).effective?.value }
        func sessions(_ range: DayRange) -> Rational? { book.periodTarget(.trainingSessions, period: .week, range: range).effective?.value }

        #expect(energy(week(.monday, containing: "2026-12-21")) == 18_000)
        #expect(energy(week(.saturday, containing: "2026-12-21")) == 18_000)
        #expect(energy(week(.saturday, containing: "2026-12-18")) == 16_800, "The week before keeps its daily targets")
        #expect(energy(week(.saturday, containing: "2026-12-26")) == 16_800, "A one-off applies once")
        #expect(sessions(week(.monday, containing: "2026-12-21")) == 3)
        #expect(sessions(week(.saturday, containing: "2026-12-21")) == 3)
        #expect(sessions(week(.saturday, containing: "2026-12-18")) == 2)
    }

    /// Whatever the old and the new first day are, a target moves to the one week that has most of its days.
    @Test func aWeekGoalMovesToTheWeekWithMostOfItsDays() {
        for old in Weekday.allCases {
            let own = week(old, containing: "2026-12-23")
            let book = GoalBook(
                revisions: [ReportDiary.goal(.steps, .atLeast, 1, period: .week, from: own.start.iso)],
                overrides: [GoalOverride(metric: .energyIntake, period: .week, start: own.start, target: GoalTarget(.atMost, 1))]
            )
            for new in Weekday.allCases {
                let calendar = ReportingCalendar(zoneID: "Europe/Kyiv", weekStart: new)
                let weeks = (-3...3).map { calendar.week(containing: day("2026-12-23").adding(days: $0 * 7)) }
                let once = weeks.filter { book.periodTarget(.energyIntake, period: .week, range: $0).explicit != nil }
                #expect(once.count == 1, "\(old) to \(new)")
                #expect(once.allSatisfy { ($0.intersection(own)?.count ?? 0) >= 4 }, "\(old) to \(new)")
                let since = weeks.filter { book.periodTarget(.steps, period: .week, range: $0).explicit != nil }
                #expect(since.first == once.first, "\(old) to \(new): a goal starts with the same week as a one-off")
                #expect(once.first == calendar.range(.week, setFor: own.start), "\(old) to \(new): the screens name that week")
            }
        }
    }

    /// The week start moves on Wednesday, and then the goal for this very week is changed once more, and again.
    @Test func ofTwoVersionsForOneWeekTheNewerApplies() throws {
        let bench = Workbench(now: at("2026-12-23", "12:00"))
        func version(_ value: Rational?, from iso: String, created: String) -> GoalRevision {
            GoalRevision(metric: .trainingSessions, period: .week, target: value.map { GoalTarget(.atLeast, $0) },
                         effectiveFrom: day(iso), createdAt: at(created, "10:00"))
        }
        let first = version(2, from: "2026-11-02", created: "2026-11-02"), monday = version(3, from: "2026-12-21", created: "2026-12-21")
        let saturday = version(4, from: "2026-12-19", created: "2026-12-23")
        let book = GoalBook(revisions: [saturday, monday, first], overrides: [])
        for (iso, value) in [("2026-12-12", 2), ("2026-12-19", 4), ("2026-12-26", 4)] as [(String, Rational)] {
            #expect(book.revision(for: .trainingSessions, period: .week, on: day(iso))?.target?.value == value, "\(iso)")
        }
        let calendar = ReportingCalendar(zoneID: "Europe/Kyiv", weekStart: .saturday)
        #expect(book.history(of: .trainingSessions, period: .week, in: calendar) == [saturday, first])
        #expect(first.start(in: calendar) == day("2026-10-31") && monday.start(in: calendar) == day("2026-12-19"))

        // Planned for the week of the 28th, moved, planned again for the same week. Taking it back takes both.
        let planned = version(5, from: "2026-12-28", created: "2026-12-22"), again = version(6, from: "2026-12-26", created: "2026-12-23")
        try bench.save(first, monday, planned, again)
        try bench.engine.apply(try #require(try again.cancellation(from: bench.engine, calendar: calendar)))
        let left = GoalBook(revisions: try bench.engine.fetch(GoalRevision.self).map(\.value), overrides: [])
        #expect(left.revision(for: .trainingSessions, period: .week, on: day("2026-12-26")) == monday)
    }

    /// The rule for a moved week start must not touch anybody who never moved it.
    @Test func anUnchangedWeekStartChangesNothing() {
        var random = ReportRandom(seed: 18)
        for start in [Weekday.monday, .saturday, .wednesday] {
            let calendar = ReportingCalendar(zoneID: "Europe/Kyiv", weekStart: start)
            func period(_ period: ReportPeriod, _ offset: Int) -> LocalDate {
                calendar.range(period, containing: day("2026-12-23").adding(days: offset)).start
            }
            for _ in 0..<40 {
                let periods: [ReportPeriod] = [.day, .week, .month]
                let revisions = (0..<6).map { _ in
                    let own = periods.randomElement(using: &random)!
                    return ReportDiary.goal(
                        .steps, .atLeast, Rational(Int.random(in: 1...99, using: &random)), period: own,
                        from: period(own, Int.random(in: -60...60, using: &random)).iso
                    )
                }
                let overrides = (0..<6).map { _ in
                    let own = periods.randomElement(using: &random)!
                    return GoalOverride(
                        metric: .steps, period: own, start: period(own, Int.random(in: -60...60, using: &random)),
                        target: GoalTarget(.atLeast, Rational(Int.random(in: 100...199, using: &random)))
                    )
                }
                let book = GoalBook(revisions: revisions, overrides: overrides)
                for offset in stride(from: -70, through: 70, by: 1) {
                    for own in periods {
                        let first = period(own, offset)
                        // The plain rule: the one-off for exactly this period, otherwise the latest goal that has begun.
                        let once = overrides.last { $0.period == own && $0.start == first }?.target
                        let usual = revisions.filter { $0.period == own && $0.effectiveFrom <= first }
                            .max { ($0.effectiveFrom, $0.createdAt, $0.id.uuidString) < ($1.effectiveFrom, $1.createdAt, $1.id.uuidString) }
                        #expect(book.override(for: .steps, period: own, start: first)?.target == once)
                        #expect(book.revision(for: .steps, period: own, on: first) == usual)
                    }
                }
            }
        }
    }

    // MARK: Changing

    /// 1500 was planned for 1 January and then corrected to 2000. Taking that back leaves the goal of today.
    @Test func cancellingAPlannedChangeDoesNotBringBackTheOneItReplaced() throws {
        let bench = Workbench(now: at("2026-12-28", "10:00"))
        func planned(_ value: Rational, _ time: String, _ metric: GoalMetric = .energyIntake, _ period: ReportPeriod = .day) -> GoalRevision {
            GoalRevision(metric: metric, period: period, target: GoalTarget(.atMost, value), effectiveFrom: day("2027-01-01"),
                         createdAt: at("2026-12-28", time))
        }
        let corrected = planned(2000, "09:05")
        try bench.save(ReportDiary.goal(.energyIntake, .atMost, 2400), planned(1500, "09:00"), corrected)
        try bench.save(planned(8000, "09:00", .steps), planned(60_000, "09:00", .energyIntake, .month))
        func target(_ metric: GoalMetric, _ period: ReportPeriod = .day) throws -> Rational? {
            GoalBook(revisions: try bench.engine.fetch(GoalRevision.self).map(\.value), overrides: [])
                .revision(for: metric, period: period, on: day("2027-01-01"))?.target?.value
        }
        #expect(try target(.energyIntake) == 2000)
        let receipt = try bench.engine.apply(try #require(try corrected.cancellation(from: bench.engine, calendar: kyiv)))
        #expect(try target(.energyIntake) == 2400)
        #expect(try target(.steps) == 8000)
        #expect(try target(.energyIntake, .month) == 60_000)
        #expect(try corrected.cancellation(from: bench.engine, calendar: kyiv) == nil)
        try bench.engine.undo(receipt.operation.id)
        #expect(try target(.energyIntake) == 2000)
    }

    @Test func aNewGoalStartsWithWhatPeopleMeanByItsNumber() {
        for metric in [GoalMetric.nutrient(.protein), .nutrient(.fiber), .nutrient(.vitaminD), .nutrient(.iron), .nutrient(.omega3),
                       .activeEnergy, .steps, .trainingSessions, .trainingMinutes, .adherence(nil), .adherence(UUID())] {
            #expect(metric.usualStyle == .atLeast, "\(metric)")
        }
        for metric in [GoalMetric.energyIntake, .nutrient(.fat), .nutrient(.carbohydrate), .nutrient(.sugars), .nutrient(.salt)] {
            #expect(metric.usualStyle == .atMost, "\(metric)")
        }
        #expect(GoalMetric.weight.usualStyle == .about && GoalMetric.totalBurnReference.usualStyle == .about)
    }

    // MARK: Adding up

    /// Six days with a range and a holiday "at most 3300". Nobody is above the week who stayed inside every day.
    @Test func aHolidayOfAnotherKindOnlyMovesTheEndsItNames() throws {
        let daily = ReportDiary.goal(.energyIntake, .range, 2100, upper: 2400)
        let party = GoalOverride(metric: .energyIntake, period: .day, start: day("2026-12-25"), target: GoalTarget(.atMost, 3300))
        let range = week(.monday, containing: "2026-12-21")
        let usual = GoalBook(revisions: [daily], overrides: []).rolledTarget(.energyIntake, over: range)
        #expect(usual?.target == GoalTarget(.range, 14_700, upper: 16_800))
        let mixed = GoalBook(revisions: [daily], overrides: [party]).rolledTarget(.energyIntake, over: range)
        #expect(mixed?.target == GoalTarget(.range, 12_600, upper: 17_700))
        #expect(mixed?.days == 7)
    }

    @Test func kindsKeepTheirMeaningWhenTheyAreAdded() {
        func sum(_ targets: GoalTarget...) -> GoalTarget? { GoalTarget.total(of: targets) }
        #expect(sum(GoalTarget(.atMost, 2200), GoalTarget(.atMost, 3100)) == GoalTarget(.atMost, 5300))
        #expect(sum(GoalTarget(.about, 2200), GoalTarget(.about, 3100)) == GoalTarget(.about, 5300))
        #expect(sum(GoalTarget(.atMost, 2200), GoalTarget(.about, 3000)) == GoalTarget(.range, 2700, upper: 5500))
        #expect(sum(GoalTarget(.range, 100, upper: 120), GoalTarget(.about, 100)) == GoalTarget(.range, 190, upper: 230))
        #expect(sum(GoalTarget(.atLeast, 150), GoalTarget(.about, 200)) == GoalTarget(.atLeast, 330), "Nothing limits the first day")
        #expect(sum(GoalTarget(.atLeast, 150), GoalTarget(.atMost, 100)) == GoalTarget(.atLeast, 150))
        #expect(sum() == nil)
    }

    /// Days that all meet their target add up to a week that meets its own, whatever kinds are mixed.
    @Test func daysThatMeetTheirTargetsMakeAWeekThatDoes() {
        var random = ReportRandom(seed: 5)
        for _ in 0..<300 {
            let days = (0..<7).map { _ in
                let value = Rational(Int.random(in: 1500...3000, using: &random)), more = Rational(Int.random(in: 0...400, using: &random))
                let target = GoalTarget(GoalTarget.Style.allCases.randomElement(using: &random)!, value, upper: value + more)
                let eaten: Rational = switch target.style {
                case .atMost: value - more
                case .atLeast: value + more
                case .about: value * Rational(Int.random(in: 90...110, using: &random), 100)
                case .range: value + more * Rational(Int.random(in: 0...10, using: &random), 10)
                }
                return (target: target, eaten: eaten)
            }
            #expect(days.allSatisfy { $0.target.status(low: $0.eaten, high: $0.eaten, for: .energyIntake, isOver: true) == .met })
            let eaten = days.map(\.eaten).sum()
            let week = GoalTarget.total(of: days.map(\.target))
            #expect(week?.status(low: eaten, high: eaten, for: .energyIntake, isOver: true) == .met, "\(days)")
        }
    }
}
