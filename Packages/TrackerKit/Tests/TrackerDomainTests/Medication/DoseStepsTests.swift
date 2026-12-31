import Foundation
import Testing
@testable import TrackerDomain

/// What the sheet of a dose tells about its past.
@Suite struct DoseStepsTests {
    private func summary(_ steps: [DoseStep]) -> [String] {
        steps.map { step in
            let what = switch step.kind {
            case .answered(let dose): dose.status.rawValue + " " + (dose.units?.canonicalText ?? "?")
            case .withdrawn: "withdrawn"
            case .snoozed(let alert): "snoozed to " + kyiv.localTime(of: alert).text
            }
            return kyiv.localTime(of: step.at).text + " " + what
        }
    }

    /// pills-29
    @Test func correctionsAndPutOffAlertsStayVisible() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"], units: 2), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "08:00")
        bench.go("2026-12-21", "08:01")
        try bench.apply(try bench.recorder.snooze(dose.id, until: bench.moment("2026-12-21", "08:16")))
        bench.go("2026-12-21", "08:16")
        try bench.apply(try bench.recorder.snooze(dose.id, until: bench.moment("2026-12-21", "08:31")))
        bench.go("2026-12-21", "08:20")
        try bench.apply(try bench.recorder.record(.taken(), for: dose.id))
        bench.go("2026-12-21", "09:00")
        let event = try #require(try bench.events().first)
        try bench.apply(try bench.recorder.link(event.id, toAppleDose: "a-1"))
        bench.go("2026-12-21", "10:00")
        try bench.apply(try bench.recorder.correct(event.id, to: .taken(units: 1)))
        #expect(summary(try bench.engine.steps(ofDose: event.id, occurrenceID: dose.id)) == [
            "08:01 snoozed to 08:16", "08:16 snoozed to 08:31", "08:20 taken 2", "10:00 partial 1",
        ])

        bench.go("2026-12-21", "11:00")
        try bench.apply(try bench.recorder.withdraw(event.id))
        bench.go("2026-12-21", "11:05")
        try bench.apply(try bench.recorder.record(.skipped, for: dose.id))
        let again = try #require(try bench.events().first)
        #expect(again.id != event.id)
        #expect(summary(try bench.engine.steps(ofDose: again.id, occurrenceID: dose.id)).suffix(2) == ["11:00 withdrawn", "11:05 skipped 0"])
    }

    @Test func anIntakeOutsideThePlanHasItsOwnPast() throws {
        let bench = PillBench("2026-12-21", "12:00")
        let product = try bench.product()
        try bench.apply(try bench.recorder.recordAsNeeded(product.id, units: 1, operationID: UUID()))
        let event = try #require(try bench.events().first)
        #expect(summary(try bench.engine.steps(ofDose: event.id, occurrenceID: nil)) == ["12:00 taken 1"])
        bench.go("2026-12-21", "12:30")
        try bench.apply(try bench.recorder.correct(event.id, note: "після їжі"))
        #expect(summary(try bench.engine.steps(ofDose: event.id, occurrenceID: nil)) == ["12:00 taken 1", "12:30 taken 1"])
    }

    /// pills-26: "as needed" is a permission that only a schedule gives.
    @Test func onlyAnAsNeededScheduleMakesAnIntakeAsNeeded() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let planned = try bench.product("Щодня"), needed = try bench.product("За потреби"), bare = try bench.product("Без розкладу")
        let course = try bench.schedule(bench.plan(["08:00"]), for: planned)
        _ = try bench.schedule(bench.plan([], .asNeeded), for: needed)
        func kind(_ product: MedicationProduct, _ time: String) throws -> UnplannedKind {
            UnplannedKind(
                of: product.id, enteredAt: bench.moment("2026-12-21", time), schedules: try bench.engine.fetch(ScheduleRevision.self).map(\.value)
            )
        }
        #expect(try kind(planned, "09:00") == .offSchedule && kind(needed, "09:00") == .asNeeded && kind(bare, "09:00") == .noSchedule)
        // The doctor ended the course. What was extra before stays extra, and nothing becomes "as needed".
        bench.go("2026-12-21", "10:00")
        try bench.apply(try bench.editor.stopSchedule(course))
        #expect(try kind(planned, "09:00") == .offSchedule && kind(planned, "11:00") == .noSchedule)
    }
}
