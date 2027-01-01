import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// The form of the first start. "Продовжити без цілей" may only stand there when nothing would be stored.
@MainActor
@Suite struct StartingValuesTests {
    private let calendar = ReportingCalendar(zoneID: "Europe/Kyiv"), wednesday = LocalDate(iso: "2026-12-30")!

    private func goals(_ values: StartingValues) -> [GoalRevision] {
        values.goals(today: wednesday, now: Date(timeIntervalSince1970: 1_798_000_000), calendar: calendar, from: .user)
    }

    @Test func anyValueCountsAndNotOnlyFood() {
        var values = StartingValues()
        #expect(!values.storesSomething && goals(values).isEmpty)
        values.steps = 8000
        #expect(values.storesSomething && goals(values).map(\.metric) == [.steps])
        var body = StartingValues()
        body.profile.heightCentimeters = 180
        #expect(body.storesSomething && goals(body).isEmpty)
        var estimate = StartingValues()
        estimate.activityFactor = "1.2"
        #expect(estimate.storesSomething)
    }

    @Test func workoutsAreGoalsOfTheWholeWeek() throws {
        var values = StartingValues()
        (values.trainings, values.trainingMinutes, values.energy) = (3, 45, 0)
        let goals = goals(values)
        #expect(goals.map(\.metric) == [.trainingSessions, .trainingMinutes], "Zero calories are no goal")
        #expect(goals.allSatisfy { $0.effectiveFrom.iso == "2026-12-28" && $0.period == .week })
        #expect(goals.last?.target == GoalTarget(.atLeast, 135))
    }
}
