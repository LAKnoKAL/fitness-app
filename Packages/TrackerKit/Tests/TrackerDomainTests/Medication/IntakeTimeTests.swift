import Foundation
import Testing
@testable import TrackerDomain

/// What the dose form offers for "when", and what it records.
@Suite struct IntakeTimeTests {
    private func plan(_ bench: PillBench, _ parts: [DosePart], zone: ScheduleZone? = nil) -> SchedulePlan {
        var plan = bench.plan([], zone: zone)
        plan.slots = parts.map { DoseSlot(id: bench.id(), $0, units: 1, hours: bench.preferences.reminders) }
        return plan
    }

    private func time(_ bench: PillBench, _ dose: Occurrence?, _ recorded: DoseEvent? = nil) -> IntakeTime {
        IntakeTime(planned: dose, recorded: recorded, now: bench.clock.now, phone: bench.zone, preferences: bench.preferences.reminders)
    }

    /// Saves the way the form does.
    private func record(_ bench: PillBench, _ time: IntakeTime, for dose: Occurrence) throws -> DoseEvent {
        let recorder = DoseRecorder(reader: bench.engine, clock: bench.clock, zoneID: time.zoneID(phone: bench.zone))
        let moment = time.moment(at: bench.clock.now)
        if let known = try bench.engine.find(Occurrence.self, dose.id)?.value.doseID {
            try bench.apply(try recorder.correct(known, to: .taken(), at: moment?.instant ?? bench.clock.now, part: moment?.part))
        } else {
            try bench.apply(try recorder.record(.taken(), for: dose.id, at: moment?.instant, part: moment?.part))
        }
        return try #require(try bench.events().last)
    }

    @Test func aDoseOfTodayIsTakenNowAndOnlyPartsThatHaveComeAreOffered() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(plan(bench, [.morning, .evening]), for: try bench.product())
        let morning = try bench.dose("2026-12-21", "08:00"), evening = try bench.dose("2026-12-21", "19:00")
        #expect(time(bench, morning).choices(at: bench.clock.now) == [.now], "Taken early, two hours before its time")
        bench.go("2026-12-21", "14:20")
        var chosen = time(bench, morning)
        #expect(chosen.choice == .now && chosen.moment(at: bench.clock.now) == nil && !chosen.asksForDay(at: bench.clock.now))
        #expect(chosen.choices(at: bench.clock.now) == [.now, .part(.morning), .part(.midday)])
        chosen.choice = .part(.midday)
        #expect(!chosen.asksForDay(at: bench.clock.now), "A dose of today needs no date")
        let dose = try record(bench, chosen, for: morning)
        #expect(dose.part == .midday && dose.instant == bench.moment("2026-12-21", "13:00"))
        #expect(time(bench, evening).choice == .now)
    }

    /// pills-14
    @Test func aDoseFromADayThatIsOverStartsAsPlanned() throws {
        let bench = PillBench("2026-12-20", "06:00")
        _ = try bench.schedule(plan(bench, [.evening]), for: try bench.product())
        let dose = try bench.dose("2026-12-20", "19:00")
        bench.go("2026-12-21", "07:30")
        let chosen = time(bench, dose)
        #expect(chosen.choice == .part(.evening) && chosen.day == day("2026-12-20") && chosen.asksForDay(at: bench.clock.now))
        #expect(chosen.choices(at: bench.clock.now) == [.now, .part(.morning), .part(.midday), .part(.evening)])
        let event = try record(bench, chosen, for: dose)
        #expect(event.instant == bench.moment("2026-12-20", "19:00") && event.part == .evening)
        #expect(try bench.events().count == 1)
    }

    /// An alert of 23:30 answered ten minutes after midnight is still an answer of this evening.
    @Test func shortlyAfterMidnightTheEveningIsNotOver() throws {
        let bench = PillBench("2026-12-20", "06:00")
        bench.preferences.reminders.evening = LocalTime(text: "23:30")!
        _ = try bench.schedule(plan(bench, [.evening]), for: try bench.product())
        let dose = try bench.dose("2026-12-20", "23:30")
        bench.go("2026-12-21", "00:10")
        var chosen = time(bench, dose)
        #expect(chosen.choice == .now)
        // dose-4: taken at 23:35 and recorded now, it belongs to the evening.
        #expect(chosen.choices(at: bench.clock.now) == [.now, .part(.morning), .part(.midday), .part(.evening)])
        chosen.choice = .part(.evening)
        #expect(chosen.asksForDay(at: bench.clock.now) && chosen.moment(at: bench.clock.now)?.instant == bench.moment("2026-12-20", "23:30"))
        bench.go("2026-12-21", "01:10")
        #expect(time(bench, dose).choice == .part(.evening))
    }

    /// pills-15: the moment somebody said "don't remember" is not the moment of the intake.
    @Test(arguments: [DoseAnswer.unknown, .skipped])
    func anAnswerThatBecomesTakenStartsAsPlanned(_ first: DoseAnswer) throws {
        let bench = PillBench("2026-12-20", "06:00")
        let panel = IngredientPanel(servingUnits: 1, lines: [IngredientLine(.vitaminD, StatedAmount(25, .ug))])
        _ = try bench.schedule(plan(bench, [.evening]), for: try bench.product(category: .supplement, panel: panel))
        let dose = try bench.dose("2026-12-20", "19:00")
        bench.go("2026-12-21", "09:00")
        try bench.apply(try bench.recorder.record(first, for: dose.id))
        bench.go("2026-12-21", "10:00")
        let chosen = time(bench, dose, try bench.events().first)
        #expect(chosen.choice == .part(.evening) && chosen.day == day("2026-12-20") && chosen.hasChanged(at: bench.clock.now))
        _ = try record(bench, chosen, for: dose)
        #expect(try bench.supplements("2026-12-20")[.vitaminD].known == 25)
        #expect(try bench.supplements("2026-12-21")[.vitaminD].known == 0)
    }

    @Test func aCorrectionKeepsTheRecordedMomentUntilSomebodyChangesIt() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(plan(bench, [.morning]), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "08:00")
        bench.go("2026-12-21", "08:05")
        try bench.apply(try bench.recorder.record(.taken(), for: dose.id))
        bench.go("2026-12-21", "14:00")
        var chosen = time(bench, dose, try bench.events().first)
        let tap = bench.moment("2026-12-21", "08:05")
        #expect(chosen.choice == .known(tap) && !chosen.hasChanged(at: bench.clock.now))
        #expect(chosen.choices(at: bench.clock.now) == [.now, .known(tap), .part(.morning), .part(.midday)])
        chosen.choice = .part(.midday)
        #expect(chosen.hasChanged(at: bench.clock.now))
        #expect(try record(bench, chosen, for: dose).part == .midday)

        // The part stays the moment it was, also after the hours have moved.
        bench.preferences.reminders.midday = LocalTime(text: "12:00")!
        bench.go("2026-12-22", "10:00")
        let later = time(bench, dose, try bench.events().first)
        #expect(later.choice == .part(.midday) && !later.hasChanged(at: bench.clock.now))
        #expect(!later.choices(at: bench.clock.now).contains(.now), "Yesterday's intake did not happen today")
    }

    @Test func anotherDayKeepsThePartWhereItCan() throws {
        let bench = PillBench("2026-12-21", "14:00")
        var chosen = time(bench, nil)
        #expect(chosen.choice == .now && chosen.day == day("2026-12-21") && !chosen.asksForDay(at: bench.clock.now))
        chosen.choice = .part(.morning)
        #expect(chosen.asksForDay(at: bench.clock.now), "Outside the plan nobody knows the day")
        chosen.move(to: day("2026-12-19"), now: bench.clock.now)
        #expect(chosen.choice == .part(.morning))
        #expect(chosen.moment(at: bench.clock.now)?.instant == bench.moment("2026-12-19", "08:00"))
        chosen.choice = .part(.evening)
        chosen.move(to: day("2026-12-21"), now: bench.clock.now)
        #expect(chosen.choice == .part(.midday), "The evening of today is still ahead")
        chosen.move(to: day("2026-12-25"), now: bench.clock.now)
        #expect(chosen.day == day("2026-12-21"), "Nothing was taken in the future")

        // An exact moment belongs to its day. On another one only the part of the day is left of it.
        let product = try bench.product()
        try bench.apply(try bench.recorder.recordAsNeeded(product.id, units: 1, at: bench.moment("2026-12-20", "15:20"), operationID: UUID()))
        var moved = time(bench, nil, try bench.events().first)
        moved.move(to: day("2026-12-18"), now: bench.clock.now)
        #expect(moved.choice == .part(.midday) && moved.hasChanged(at: bench.clock.now))
    }

    /// words-14. Before the first hour nothing of today can be chosen, and choosing it took the day and the part away.
    @Test func todayIsNoChoiceBeforeItsFirstHour() throws {
        let bench = PillBench("2026-12-20", "06:00")
        _ = try bench.schedule(plan(bench, [.evening]), for: try bench.product())
        let dose = try bench.dose("2026-12-20", "19:00")
        bench.go("2026-12-21", "07:30")
        var chosen = time(bench, dose)
        #expect(chosen.lastDay(at: bench.clock.now) == day("2026-12-20"))
        chosen.move(to: day("2026-12-21"), now: bench.clock.now)
        #expect(chosen.day == day("2026-12-20") && chosen.choice == .part(.evening) && chosen.asksForDay(at: bench.clock.now))
        // A wrong record can still become "now".
        let event = try record(bench, chosen, for: dose)
        #expect(time(bench, dose, event).choices(at: bench.clock.now).first == .now)
        bench.go("2026-12-21", "08:30")
        #expect(chosen.lastDay(at: bench.clock.now) == day("2026-12-21"))
        #expect(!time(bench, dose, event).choices(at: bench.clock.now).contains(.now))
    }

    /// dose-5. Before an early train the tablet of the morning was swallowed the evening before.
    @Test func aCorrectionCanMoveADoseOfTodayToTheEveningBefore() throws {
        let bench = PillBench("2026-12-20", "06:00")
        let panel = IngredientPanel(servingUnits: 1, lines: [IngredientLine(.vitaminD, StatedAmount(25, .ug))])
        _ = try bench.schedule(plan(bench, [.morning]), for: try bench.product(category: .supplement, panel: panel))
        let dose = try bench.dose("2026-12-21", "08:00")
        bench.go("2026-12-21", "12:00")
        var chosen = time(bench, dose, try record(bench, time(bench, dose), for: dose))
        #expect(chosen.asksForDay(at: bench.clock.now))
        chosen.move(to: day("2026-12-20"), now: bench.clock.now)
        chosen.choice = .part(.evening)
        #expect(try record(bench, chosen, for: dose).instant == bench.moment("2026-12-20", "19:00"))
        #expect(try bench.supplements("2026-12-20")[.vitaminD].known == 25)
    }

    /// At six in the morning "in the evening" means yesterday.
    @Test func beforeTheFirstHourAnIntakeOutsideThePlanBelongsToYesterday() throws {
        let bench = PillBench("2026-12-21", "06:10")
        var chosen = time(bench, nil)
        #expect(chosen.choice == .now && chosen.moment(at: bench.clock.now) == nil)
        #expect(chosen.choices(at: bench.clock.now) == [.now, .part(.morning), .part(.midday), .part(.evening)])
        chosen.choice = .part(.evening)
        #expect(chosen.moment(at: bench.clock.now)?.instant == bench.moment("2026-12-20", "19:00"))
    }

    /// dose-6. Answered in Bangkok with "don't remember" and corrected, yesterday evening in Kyiv stays yesterday evening.
    @Test func aCorrectionFarAwayBelongsToTheClockOfThePlan() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(plan(bench, [.evening], zone: .fixed("Europe/Kyiv")), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "19:00")
        bench.zone = TimeZone(identifier: "Asia/Bangkok")!
        bench.clock.now = at("2026-12-22", "03:00")
        try bench.apply(try bench.recorder.record(.unknown, for: dose.id))
        let event = try record(bench, time(bench, dose, try bench.events().first), for: dose)
        #expect(event.part == .evening && event.instant == at("2026-12-21", "19:00") && event.zoneID == "Europe/Kyiv")
    }

    /// Only an imported schedule has clock times. Its past dose starts with that time, not with the nearest part.
    @Test func aPlanWithAClockTimeKeepsIt() throws {
        let bench = PillBench("2026-12-20", "06:00")
        _ = try bench.schedule(bench.plan(["20:30"]), for: try bench.product())
        let dose = try bench.dose("2026-12-20", "20:30")
        bench.go("2026-12-21", "09:00")
        let chosen = time(bench, dose)
        #expect(chosen.choice == .known(dose.instant))
        #expect(chosen.choices(at: bench.clock.now) == [.now, .known(dose.instant), .part(.morning), .part(.midday), .part(.evening)])
        let event = try record(bench, chosen, for: dose)
        #expect(event.instant == dose.instant && event.part == nil)
    }

    /// Yesterday evening in Kyiv, recorded after a flight to New York, stays that evening on the same date.
    @Test func thePartOfADayBelongsToTheClockOfThePlan() throws {
        let bench = PillBench("2026-12-20", "06:00")
        _ = try bench.schedule(plan(bench, [.evening], zone: .fixed("Europe/Kyiv")), for: try bench.product())
        let dose = try bench.dose("2026-12-20", "19:00")
        bench.zone = TimeZone(identifier: "America/New_York")!
        bench.clock.now = at("2026-12-21", "16:00")
        let chosen = time(bench, dose)
        #expect(chosen.choice == .part(.evening) && chosen.zoneID(phone: bench.zone) == "Europe/Kyiv")
        let event = try record(bench, chosen, for: dose)
        #expect(event.instant == at("2026-12-20", "19:00") && event.zoneID == "Europe/Kyiv")
        var tapped = chosen
        tapped.choice = .now
        #expect(tapped.zoneID(phone: bench.zone) == "America/New_York")
    }
}
