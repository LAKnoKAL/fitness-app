import Foundation
import Testing
@testable import TrackerDomain

/// Doses planned for the morning, midday or evening. The hours are one setting for the whole diary.
@Suite struct DosePartTests {
    private func plan(_ bench: PillBench, _ parts: [DosePart]) -> SchedulePlan {
        var plan = bench.plan([])
        plan.slots = parts.map { DoseSlot(id: bench.id(), $0, units: 1, hours: bench.preferences.reminders) }
        return plan
    }

    @Test func aPartOfTheDayRingsAtItsHourAndKeepsItsName() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(plan(bench, [.evening, .morning]), for: try bench.product())
        let doses = try bench.doses("2026-12-21")
        #expect(doses.map(\.part) == [.morning, .evening] && doses.map(\.time.text) == ["08:00", "19:00"])
        #expect(try bench.reminders.plan().requests.first?.fireDate == bench.moment("2026-12-21", "08:00"))

        bench.go("2026-12-21", "08:10")
        try bench.apply(try bench.recorder.record(.taken(), for: doses[0].id))
        let dose = try #require(try bench.events().first)
        #expect(dose.planned?.part == .morning && dose.planned?.zoneID == "Europe/Kyiv" && dose.part == nil)
    }

    @Test func newHoursMoveOnlyDosesAheadInOneUndoableStep() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let vitamin = try bench.schedule(plan(bench, [.morning, .evening]), for: try bench.product("Вітамін"))
        let exact = try bench.schedule(bench.plan(["19:00"]), for: try bench.product("Краплі"))
        bench.go("2026-12-21", "12:00")

        let change = try bench.editor.changeHours {
            $0.morning = LocalTime(text: "07:00")!
            $0.evening = LocalTime(text: "21:30")!
        }
        try bench.apply(change)
        // This morning was due at eight and stays there. Tonight and all later days follow the new hours.
        #expect(try bench.currentPlan(vitamin).slots.map(\.time.text).sorted() == ["07:00", "21:30"])
        #expect(try bench.times("2026-12-21") == ["08:00", "19:00", "21:30"])
        #expect(try bench.times("2026-12-22") == ["07:00", "19:00", "21:30"])
        #expect(try bench.revisions(exact).count == 1)
        #expect(try bench.engine.find(Preferences.self, Preferences.recordID)?.value.reminders.evening.text == "21:30")

        _ = try bench.engine.undo(change.operationID)
        try bench.refresh()
        #expect(try bench.times("2026-12-22") == ["08:00", "19:00", "19:00"])
        #expect(try bench.engine.find(Preferences.self, Preferences.recordID) == nil)
    }

    /// Nobody is shown what the new hours do to today, so they may not take a dose of today away.
    @Test func anHourThatIsOverAlreadyLeavesTodaysDoseWhereItWas() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let id = try bench.schedule(plan(bench, [.midday, .evening]), for: try bench.product())
        bench.go("2026-12-21", "18:00")
        try bench.apply(try bench.editor.changeHours { $0.evening = LocalTime(text: "17:00")! })
        #expect(try bench.times("2026-12-21") == ["13:00", "19:00"])
        #expect(try bench.times("2026-12-22") == ["13:00", "17:00"])
        #expect(try bench.reminders.plan().requests.first?.fireDate == bench.moment("2026-12-21", "19:00"))
        #expect(try bench.planner.refresh() == nil)
        // An edit that shows its effect on today may take it away.
        var evening = try bench.currentPlan(id)
        evening.slots.removeFirst()
        let change = try bench.editor.editSchedule(id, to: evening)
        #expect(change.moves.first?.before?.instant == bench.moment("2026-12-21", "19:00") && change.moves.first?.after == nil)
    }

    /// An edit that starts tomorrow is waiting when the hours change. Today still goes on by the old plan.
    @Test func newHoursDoNotStartAnEditEarly() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let id = try bench.schedule(plan(bench, [.morning]), for: try bench.product())
        bench.go("2026-12-21", "12:00")
        try bench.apply(try bench.editor.editSchedule(id, to: plan(bench, [.evening]), startingTomorrow: true).transaction)
        try bench.apply(try bench.editor.changeHours { $0.evening = LocalTime(text: "21:00")! })
        #expect(try bench.times("2026-12-21") == ["08:00"] && bench.times("2026-12-22") == ["21:00"])
        #expect(try bench.planner.refresh() == nil)
    }

    /// The phone is in London, and nobody has said yet whether the doses follow. A new hour or amount is no answer to that.
    @Test func changesOnATripStayOnTheClockOfTheDoses() throws {
        let bench = PillBench("2026-12-20", "06:00")
        var home = plan(bench, [.morning, .midday])
        home.zone = .followLocal
        let id = try bench.schedule(home, for: try bench.product())
        bench.zone = TimeZone(identifier: "Europe/London")!
        bench.go("2026-12-21", "15:00")
        try bench.refresh()
        try bench.apply(try bench.editor.changeHours { $0.midday = LocalTime(text: "14:00")! })
        #expect(try bench.doses("2026-12-22").map(\.instant) == [at("2026-12-22", "08:00"), at("2026-12-22", "14:00")])
        #expect(try bench.planner.travelChange() != nil && bench.planner.refresh() == nil)

        var more = try bench.currentPlan(id)
        more.slots[0].units = 2
        try bench.apply(try bench.editor.editSchedule(id, to: more).transaction)
        #expect(try bench.doses("2026-12-22").map(\.instant) == [at("2026-12-22", "08:00"), at("2026-12-22", "14:00")])
        bench.go("2026-12-23", "09:00")
        try bench.refresh()
        #expect(try bench.doses("2027-01-26").allSatisfy { $0.zoneID == "Europe/Kyiv" })
        // Saying yes moves them with the hour they have now.
        try bench.apply(try #require(try bench.planner.travelChange()).transaction)
        #expect(try bench.doses("2026-12-24").map(\.instant) == [bench.moment("2026-12-24", "08:00"), bench.moment("2026-12-24", "14:00")])
    }

    /// "Always Kyiv time" given up in London is a wish for London time.
    @Test func aPlanSetFreeOnATripFollowsThePhone() throws {
        let bench = PillBench("2026-12-20", "06:00")
        let id = try bench.schedule(plan(bench, [.morning]), for: try bench.product())
        bench.zone = TimeZone(identifier: "Europe/London")!
        bench.go("2026-12-21", "15:00")
        try bench.refresh()
        var free = try bench.currentPlan(id)
        free.zone = .followLocal
        try bench.apply(try bench.editor.editSchedule(id, to: free).transaction)
        #expect(try bench.doses("2026-12-22").map(\.instant) == [bench.moment("2026-12-22", "08:00")])
        #expect(try bench.planner.travelChange() == nil)
    }

    @Test func aStoppedScheduleKeepsTheHoursItHad() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let id = try bench.schedule(plan(bench, [.midday]), for: try bench.product())
        bench.go("2026-12-21", "15:00")
        try bench.apply(try bench.editor.stopSchedule(id))
        try bench.apply(try bench.editor.changeHours { $0.midday = LocalTime(text: "12:00")! })
        #expect(try bench.revisions(id).map { $0.plan.slots.map(\.time.text) } == [["13:00"]])
    }

    @Test func hoursStayInOrderAndAnExactTimeNeverMeetsAPart() throws {
        let bench = PillBench("2026-12-21", "06:00")
        #expect(throws: MedicationError.hoursOutOfOrder) { try bench.editor.changeHours { $0.morning = $0.midday } }
        #expect(throws: MedicationError.nothingToChange) { try bench.editor.changeHours { $0.morning = $0.morning } }
        var both = plan(bench, [.morning])
        both.slots.append(DoseSlot(id: bench.id(), time: LocalTime(text: "09:00")!, units: 1))
        _ = try bench.schedule(both, for: try bench.product())
        #expect(throws: MedicationError.invalidSchedule([.repeatedTime(LocalTime(text: "09:00")!)])) {
            try bench.editor.changeHours { $0.morning = LocalTime(text: "09:00")! }
        }
    }

    @Test func aDoseCanBeRecordedByPartOfTheDayOnly() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(plan(bench, [.evening]), for: try bench.product())
        bench.go("2026-12-22", "10:00")
        let hours = bench.preferences.reminders, yesterday = day("2026-12-21")
        #expect(hours.partsPassed(on: yesterday, by: bench.clock.now, in: bench.calendar) == [.morning, .midday, .evening])
        #expect(hours.partsPassed(on: day("2026-12-22"), by: bench.clock.now, in: bench.calendar) == [.morning])
        // An hour that is still ahead becomes now, so nothing is recorded in the future.
        #expect(hours.moment(of: .evening, on: day("2026-12-22"), now: bench.clock.now, in: bench.calendar) == bench.clock.now)

        let moment = hours.moment(of: .evening, on: yesterday, now: bench.clock.now, in: bench.calendar)
        try bench.apply(try bench.recorder.record(
            .taken(), for: try bench.dose("2026-12-21", "19:00").id, at: moment, part: .evening
        ))
        let dose = try #require(try bench.events().first)
        #expect(dose.part == .evening && dose.instant == bench.moment("2026-12-21", "19:00"))
        // A time given later is exact again.
        try bench.apply(try bench.recorder.correct(dose.id, at: bench.moment("2026-12-21", "20:15")))
        #expect(try bench.events().map(\.part) == [nil])
        #expect(try bench.engine.history(of: DoseEvent.self, dose.id).count == 2)
    }
}
