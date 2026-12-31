import Foundation
import Testing
@testable import TrackerDomain

/// The supplied numeric cases, run through the report engine and not through its parts.
@Suite struct ReportAcceptanceTests {
    let fixtures: Acceptance

    init() throws { fixtures = try Acceptance.load() }

    /// E01 to E05: one day with food, Health totals and a workout that is already inside active energy.
    @Test func energyCases() throws {
        #expect(fixtures.energy.count == 5)
        for row in fixtures.energy {
            let date = "2026-12-20"
            // A case that is not usable is a day that is still running.
            var diary = ReportDiary(now: row.usable ? at("2026-12-21", "09:00") : at(date, "15:00"))
            diary.eat(row.intake, on: date)
            diary.markComplete(date)
            diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.energyIntake, .atMost, row.target)], overrides: [])
            diary.input.activity = [importedDay(
                date, resting: row.rest, active: row.active, steps: row.steps, to: row.usable ? "23:50" : "14:50",
                readAt: row.usable ? nil : at(date, "15:00")
            )]
            if row.workout_included.isPositive {
                diary.input.workouts = [HealthWorkout(start: at(date, "10:00"), end: at(date, "11:30"), activityCode: 50,
                                                      kilocalories: row.workout_included)]
            }
            let report = diary.report(.day, date)
            #expect(report[.totalBurn]?.figure.actual == row.burn, "\(row.id) burn")
            #expect(report[.balance]?.figure.actual == row.balance, "\(row.id) balance")
            #expect(report[.energyIntake]?.target?.remaining == row.remaining, "\(row.id) remaining")
            #expect(report[.activeEnergy]?.figure.actual == row.active, "\(row.id) active stays visible")
            #expect(report[.restingEnergy]?.figure.actual == row.rest, "\(row.id) resting")
            #expect(report[.steps]?.figure.actual == row.steps, "\(row.id) steps")
            #expect(report.energy.days[0].issues.isEmpty == (row.balance != nil), "\(row.id) reasons")

            // Taking the workout and the steps away changes nothing about energy or the budget.
            diary.input.workouts = []
            diary.input.activity = [importedDay(
                date, resting: row.rest, active: row.active, to: row.usable ? "23:50" : "14:50",
                readAt: row.usable ? nil : at(date, "15:00")
            )]
            let bare = diary.report(.day, date)
            #expect(bare.energy.days == report.energy.days, "\(row.id) context is never added")
            #expect(bare[.energyIntake] == report[.energyIntake], "\(row.id) the budget ignores exercise")
        }
    }

    /// R01 and R02, as the first days of an otherwise empty week.
    @Test func reportCases() throws {
        #expect(fixtures.reports.count == 2)
        for row in fixtures.reports {
            let start = day("2026-12-14")
            var diary = ReportDiary(now: at("2026-12-22", "09:00"))
            for (offset, value) in row.intake.enumerated() {
                let iso = start.adding(days: offset).iso
                if let value { diary.eat(value, on: iso) }
                if row.complete[offset] { diary.markComplete(iso) }
                if let burn = row.burn[offset] {
                    diary.input.activity.append(importedDay(iso, resting: burn - 500, active: 500))
                }
            }
            let week = diary.report(.week, start.iso)
            let intake = try #require(week[.energyIntake]?.figure)
            #expect(intake.actual == row.actual, "\(row.id) actual")
            #expect(intake.completeDayMean == row.complete_mean, "\(row.id) mean of complete days")
            #expect(intake.completeDays == row.complete.filter { $0 }.count)
            #expect(intake.observedDays == row.intake.compactMap { $0 }.count)
            let balance = try #require(week[.balance]?.figure)
            #expect(balance.actual == row.balance, "\(row.id) balance")
            #expect(balance.completeDays == row.paired, "\(row.id) matched days")
            #expect(week[.totalBurn]?.figure.actual == row.burn.compactMap { $0 }.sum())
            #expect(week.days(.unlogged).count == 7 - intake.observedDays, "\(row.id) gaps")
            let matched = week.energy.days.filter { $0.balance != nil }.map(\.date)
            #expect(week.contributors(to: .balance).map(\.source) == matched.map { .day($0) })
        }
    }

    /// G01 to G03: rolled daily targets, a holiday, and an independent period target.
    @Test func goalCases() throws {
        for row in fixtures.goals {
            let start = [7: day("2026-12-21"), 29: day("2024-02-01"), 31: day("2026-12-01")][row.days]!
            let scope: ReportScope = row.days == 7 ? .week : .month
            var overrides = row.special.map { number, value in
                GoalOverride(metric: .energyIntake, period: .day, start: start.adding(days: Int(number)! - 1),
                             target: GoalTarget(.atMost, value))
            }
            if let explicit = row.override {
                let target = GoalTarget(.atMost, explicit)
                overrides.append(GoalOverride(metric: .energyIntake, period: .month, start: start, target: target))
            }
            var diary = ReportDiary(now: at("2027-02-01", "09:00"))
            diary.input.goals = GoalBook(revisions: [ReportDiary.goal(.energyIntake, .atMost, row.daily)], overrides: overrides)
            let report = diary.report(scope, start.iso)
            #expect(report.range.count == row.days)
            let target = try #require(report[.energyIntake]?.target)
            #expect(target.rolled?.value == row.rolled, "\(row.id) rolled")
            #expect(target.full.target.value == row.effective, "\(row.id) effective")
            #expect(target.explicit?.value == row.override)
            #expect(target.explicitDifference == row.override.map { $0 - row.rolled }, "\(row.id) the difference is shown")
            #expect(target.status == .unknown, "Nothing was logged, so nothing was met")
        }
    }
}
