import Foundation
import Testing
@testable import TrackerDomain

@Suite struct DoseRecorderTests {
    private let vitaminD = IngredientPanel(servingUnits: 1, lines: [IngredientLine(.vitaminD, StatedAmount(25, .ug))])

    /// S13: two tablets planned for 23:55 are taken at 00:05, and the action arrives twice.
    @Test func midnightDoseCountsOnThePlannedDateAndFeedsTheActualOne() throws {
        let bench = PillBench("2026-12-21", "12:00")
        let product = try bench.product("Вітамін D", category: .supplement, panel: vitaminD, stock: 60)
        _ = try bench.schedule(bench.plan(["23:55"], units: 2), for: product)
        let dose = try bench.dose("2026-12-21", "23:55")
        bench.recordsFromAlerts()
        let response = try bench.response(dose, .taken)

        bench.go("2026-12-22", "00:05")
        guard case .apply(let first) = try bench.press(response) else {
            Issue.record("The first tap must record the dose")
            return
        }
        #expect(try bench.press(response) == .nothing)
        #expect(try bench.engine.apply(first).wasReplay)
        #expect(try bench.recorder.record(.taken(), for: dose.id) == nil)
        #expect(try bench.events().count == 1)
        let event = try #require(try bench.events().first)
        #expect(event.status == .taken && event.units == 2 && event.source == .notification)
        #expect(event.instant == at("2026-12-22", "00:05") && event.planned?.instant == at("2026-12-21", "23:55"))
        #expect(try bench.stock(product) == 58)

        bench.go("2026-12-22", "12:00")
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(taken: 1))
        #expect(try bench.adherence("2026-12-22").combined == AdherenceCounts())
        #expect(try bench.adherence("2026-12-21", "2026-12-22").combined == AdherenceCounts(taken: 1))
        #expect(try bench.intake("2026-12-21")[.vitaminD].supplements.knownValue == nil)
        #expect(try bench.intake("2026-12-22")[.vitaminD].supplements.knownValue == 50)
        #expect(try bench.supplements("2026-12-21", "2026-12-22").days.mapValues { $0[.vitaminD]?.known }
            == [day("2026-12-22"): 50])

        // The same dose in Apple Health is linked once and adds nothing.
        let link = try #require(try bench.recorder.link(event.id, toAppleDose: "apple-1"))
        try bench.apply(link)
        #expect(try bench.recorder.link(event.id, toAppleDose: "apple-1") == nil)
        #expect(throws: DoseError.alreadyLinked(event.id)) {
            _ = try bench.recorder.link(event.id, toAppleDose: "apple-2")
        }
        #expect(try bench.stock(product) == 58)
        #expect(try bench.events().count == 1)

        try bench.engine.undo(link.operationID)
        let undo = try bench.engine.undo(first.operationID)
        #expect(try bench.stock(product) == 60)
        #expect(throws: StoreError.alreadyUndone(first.operationID)) { try bench.engine.undo(first.operationID) }
        #expect(try bench.stock(product) == 60)
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(unlogged: 1))
        #expect(try bench.intake("2026-12-22")[.vitaminD].supplements.knownValue == nil)

        // A third delivery of the old action after the undo is still the same action.
        #expect(try bench.engine.apply(first).wasReplay)
        try bench.press(response)
        #expect(try bench.stock(product) == 60)
        // Redo works as long as nothing else answered the dose.
        try bench.engine.undo(undo.operation.id)
        #expect(try bench.stock(product) == 58)
    }

    @Test func afterAnUndoTheDoseCanBeAnsweredAgainButTheOldAnswerCannotReturn() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product(stock: 10)
        _ = try bench.schedule(bench.plan(["08:00"]), for: product)
        bench.go("2026-12-21", "08:00")
        let dose = try bench.dose("2026-12-21", "08:00")
        for _ in 0..<3 {
            let receipt = try #require(try bench.apply(try bench.recorder.record(.taken(), for: dose.id)))
            #expect(receipt.wasReplay == false)
            #expect(try bench.stock(product) == 9)
            try bench.engine.undo(receipt.operation.id)
            #expect(try bench.stock(product) == 10)
        }
        let taken = try #require(try bench.apply(try bench.recorder.record(.taken(), for: dose.id)))
        let undo = try bench.engine.undo(taken.operation.id)
        try bench.apply(try bench.recorder.record(.skipped, for: dose.id))
        #expect(throws: StoreError.self) { try bench.engine.undo(undo.operation.id) }
        #expect(try bench.events().map(\.status) == [.skipped])
        #expect(try bench.stock(product) == 10)
    }

    /// Two answers prepared from the same screen state: only one can be saved.
    @Test func simultaneousAnswersCannotBothBeSaved() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        bench.go("2026-12-21", "08:00")
        let dose = try bench.dose("2026-12-21", "08:00")
        let taken = try #require(try bench.recorder.record(.taken(), for: dose.id))
        let skipped = try #require(try bench.recorder.record(.skipped, for: dose.id))
        #expect(taken.operationID == (try #require(try bench.recorder.record(.taken(), for: dose.id))).operationID)
        try bench.apply(taken)
        #expect(throws: StoreError.self) { try bench.apply(skipped) }
        #expect(try bench.events().map(\.status) == [.taken])
    }

    @Test func amountAndTimeDecideWhatWasRecorded() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product(stock: 20)
        _ = try bench.schedule(bench.plan(["08:00", "12:00", "16:00", "20:00"], units: 2), for: product)
        bench.go("2026-12-21", "17:00")
        let doses = try bench.doses("2026-12-21")
        let recorder = bench.recorder
        try bench.apply(try recorder.record(.taken(units: Rational(1, 2)), for: doses[0].id, at: at("2026-12-21", "09:10")))
        try bench.apply(try recorder.record(.taken(units: 3), for: doses[1].id, reason: "порада лікаря"))
        // Early, late and in another order are all records like any other.
        try bench.apply(try recorder.record(.taken(), for: doses[3].id))
        #expect(throws: DoseError.amountNotPositive) { _ = try recorder.record(.taken(units: 0), for: doses[2].id) }
        #expect(throws: DoseError.timeInFuture) {
            _ = try recorder.record(.taken(), for: doses[2].id, at: at("2026-12-21", "17:01"))
        }
        try bench.apply(try recorder.record(.unknown, for: doses[2].id))
        #expect(try bench.stock(product) == 20 - Rational(11, 2))

        let events = Dictionary(uniqueKeysWithValues: try bench.events().map { ($0.planned!.occurrenceID, $0) })
        #expect(doses.map { events[$0.id]?.status } == [.partial, .taken, .closedUnlogged, .taken])
        #expect(doses.map { events[$0.id]?.units } == [Rational(1, 2), 3, nil, 2])
        #expect(events[doses[0].id]?.instant == at("2026-12-21", "09:10"))
        #expect(events[doses[1].id]?.reason == "порада лікаря")

        // The evening dose is recorded but not due yet.
        let report = try bench.adherence("2026-12-21")
        #expect(report.combined == AdherenceCounts(taken: 1, partial: 1, unlogged: 1))
        #expect(report.combined.ratio == Rational(1, 3))
        #expect(report.products[product.id]?.offSchedule.map(\.units) == [1])
        bench.go("2026-12-21", "21:00")
        #expect(try bench.adherence("2026-12-21").combined.taken == 2)
    }

    @Test func aDoseAheadCannotBeClosedAsUnknown() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "08:00")
        #expect(throws: DoseError.notDueYet(dose.id)) { _ = try bench.recorder.record(.unknown, for: dose.id) }
        let missing = UUID()
        #expect(throws: DoseError.unknownOccurrence(missing)) { _ = try bench.recorder.record(.taken(), for: missing) }
    }

    @Test func correctionsMoveStockAndNutrientsOnce() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product("Вітамін D", category: .supplement, panel: vitaminD, stock: 30)
        _ = try bench.schedule(bench.plan(["08:00"], units: 2), for: product)
        bench.go("2026-12-22", "09:00")
        let dose = try bench.dose("2026-12-21", "08:00")
        try bench.apply(try bench.recorder.record(.taken(), for: dose.id, at: at("2026-12-21", "08:30")))
        let event = try #require(try bench.events().first)
        func state() throws -> [Rational?] {
            [try bench.stock(product), try bench.intake("2026-12-21")[.vitaminD].supplements.knownValue,
             try bench.intake("2026-12-22")[.vitaminD].supplements.knownValue]
        }
        #expect(try state() == [28, 50, nil])
        try bench.apply(try bench.recorder.correct(event.id, to: .taken(units: 1), expecting: 1))
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(partial: 1))
        #expect(try state() == [29, 25, nil])
        let moved = try #require(try bench.apply(try bench.recorder.correct(event.id, at: at("2026-12-22", "00:20"))))
        #expect(try state() == [29, nil, 25])
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(partial: 1))
        #expect(throws: StoreError.conflict(event.key, expected: 1, actual: 3)) {
            _ = try bench.recorder.correct(event.id, to: .skipped, expecting: 1)
        }
        #expect(throws: DoseError.nothingToChange) { _ = try bench.recorder.correct(event.id, to: .taken(units: 1)) }
        try bench.engine.undo(moved.operation.id)
        #expect(try state() == [29, 25, nil])
        try bench.apply(try bench.recorder.correct(event.id, to: .skipped, reason: "нудота"))
        #expect(try state() == [30, nil, nil])
        #expect(try bench.events().first?.units == 0)
        #expect(try bench.engine.history(of: DoseEvent.self, event.id).map(\.record.value.status)
            == [.taken, .partial, .partial, .partial, .skipped])

        // Taking an old answer back frees the dose and can itself be undone.
        let withdrawn = try #require(try bench.apply(try bench.recorder.withdraw(event.id)))
        #expect(try bench.events().isEmpty && withdrawn.operation.action == .withdrawDose)
        #expect(try bench.recorder.prompt(for: dose.id).recorded == nil)
        try bench.engine.undo(withdrawn.operation.id)
        #expect(try bench.recorder.prompt(for: dose.id).recorded?.status == .skipped)
        #expect(try bench.recorder.record(.taken(), for: dose.id) == nil)
    }

    /// Answered in Bangkok with "I don't remember" and then as taken yesterday evening, by the clock of the plan. Midnight
    /// in Bangkok would make it today.
    @Test func aCorrectedTimeBringsItsOwnClock() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["19:00"]), for: try bench.product())
        bench.go("2026-12-22", "03:00")
        let dose = try bench.dose("2026-12-21", "19:00")
        let abroad = DoseRecorder(reader: bench.engine, clock: bench.clock, zoneID: "Asia/Bangkok")
        try bench.apply(try abroad.record(.unknown, for: dose.id))
        let event = try #require(try bench.events().first)
        try bench.apply(try bench.recorder.correct(event.id, to: .taken(), at: dose.instant, part: .evening))
        #expect(try bench.events().first?.zoneID == "Europe/Kyiv")
        // An amount alone says nothing about the time.
        try bench.apply(try abroad.correct(event.id, to: .taken(units: 2)))
        #expect(try bench.events().first?.zoneID == "Europe/Kyiv")
    }

    /// Two extra capsules, then the product is counted in drops. A sum of both would be a sum of nothing.
    @Test func extraDosesOfDifferentUnitsAreNotAddedUp() throws {
        let bench = PillBench("2026-12-21", "06:00")
        var product = try bench.product()
        try bench.apply(try bench.recorder.recordAsNeeded(product.id, units: 2, operationID: bench.id()))
        product.label.unit = .drop
        try bench.apply(try bench.editor.save(product))
        bench.go("2026-12-21", "07:00")
        for units: Rational in [3, 4] {
            try bench.apply(try bench.recorder.recordAsNeeded(product.id, units: units, operationID: bench.id()))
        }
        let extra = try #require(try bench.adherence("2026-12-21").products[product.id]).offSchedule
        #expect(extra.map(\.label.unit) == [.tablet, .drop] && extra.map(\.units) == [2, 7])
    }

    @Test func aNewLabelLeavesRecordedDosesAlone() throws {
        let bench = PillBench("2026-12-21", "06:00")
        var product = try bench.product("Вітамін D", category: .supplement, panel: vitaminD)
        _ = try bench.schedule(bench.plan(["08:00"]), for: product)
        bench.go("2026-12-21", "08:00")
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "08:00").id))
        product.label.panel?.lines[0].amount.value = 50
        product.label.name = "Вітамін D3"
        try bench.apply(try bench.editor.save(product, expecting: 1))
        #expect(try bench.intake("2026-12-21")[.vitaminD].supplements.knownValue == 25)
        #expect(try bench.events().first?.label.name == "Вітамін D")
        bench.go("2026-12-22", "08:00")
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-22", "08:00").id))
        #expect(try bench.intake("2026-12-22")[.vitaminD].supplements.knownValue == 50)
    }

    @Test func asNeededDosesAreSavedOncePerForm() throws {
        let bench = PillBench("2026-12-21", "10:00")
        let product = try bench.product(stock: 10)
        let form = UUID()
        for _ in 0..<2 { try bench.apply(try bench.recorder.recordAsNeeded(product.id, units: 1, operationID: form)) }
        #expect(try bench.events().count == 1)
        #expect(try bench.stock(product) == 9)
        let report = try bench.adherence("2026-12-21")
        #expect(report.combined.ratio == nil)
        #expect(report.products[product.id]?.offSchedule.map(\.units) == [1])
        let event = try #require(try bench.events().first)
        #expect(throws: DoseError.notPlanned(event.id)) { _ = try bench.recorder.correct(event.id, to: .skipped) }
        try bench.apply(try bench.recorder.withdraw(event.id))
        #expect(try bench.stock(product) == 10)
        #expect(throws: DoseError.amountNotPositive) {
            _ = try bench.recorder.recordAsNeeded(product.id, units: -1, operationID: UUID())
        }
    }

    @Test func thePromptShowsTheLastConfirmedIntake() throws {
        let bench = PillBench("2026-10-01", "06:00")
        let product = try bench.product(), other = try bench.product("Інший")
        _ = try bench.schedule(bench.plan(["08:00", "20:00"], units: 2), for: product)
        bench.go("2026-10-01", "08:00")
        let morning = try bench.dose("2026-10-01", "08:00"), evening = try bench.dose("2026-10-01", "20:00")
        #expect(try bench.recorder.prompt(for: morning.id).lastIntake == nil)
        try bench.apply(try bench.recorder.record(.taken(units: 1), for: morning.id))
        bench.go("2026-10-01", "19:00")
        try bench.apply(try bench.recorder.recordAsNeeded(other.id, units: 1, operationID: UUID()))
        try bench.apply(try bench.recorder.record(.skipped, for: evening.id))

        bench.go("2026-10-02", "08:00")
        let prompt = try bench.recorder.prompt(for: try bench.dose("2026-10-02", "08:00").id)
        #expect(prompt.product.id == product.id && prompt.requestedUnits == 2)
        #expect(prompt.plannedAt == at("2026-10-02", "08:00"))
        // A skip and another product are not intakes of this one.
        #expect(prompt.lastIntake?.instant == at("2026-10-01", "08:00") && prompt.lastIntake?.units == 1)
        #expect(try bench.recorder.prompt(for: morning.id).recorded?.status == .partial)
        // Months later the last intake is still found, and no amount is suggested.
        bench.go("2027-02-01", "08:00")
        let asNeeded = try bench.recorder.promptAsNeeded(product.id)
        #expect(asNeeded.lastIntake?.instant == at("2026-10-01", "08:00"))
        #expect(asNeeded.requestedUnits == nil && asNeeded.occurrence == nil)
    }

    @Test func snoozeMovesTheAlertAndNothingElse() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product(stock: 5)
        _ = try bench.schedule(bench.plan(["08:00"]), for: product)
        let dose = try bench.dose("2026-12-21", "08:00")
        #expect(throws: DoseError.snoozeNotLater) { _ = try bench.recorder.snooze(dose.id, until: at("2026-12-21", "07:00")) }
        bench.go("2026-12-21", "08:01")
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-21", "08:16")))
        let snoozed = try bench.dose("2026-12-21", "08:00")
        #expect(snoozed.instant == dose.instant && snoozed.snoozedUntil == at("2026-12-21", "08:16") && snoozed.isOpen)
        #expect(try bench.events().isEmpty && bench.stock(product) == 5)
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(unlogged: 1))
        try bench.apply(try bench.recorder.record(.taken(), for: dose.id))
        #expect(try bench.recorder.snooze(dose.id, until: at("2026-12-21", "09:00")) == nil)
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(taken: 1))
    }

    /// Last evening's alert is still on the lock screen in the morning. Another one would be a call to catch up.
    @Test func aDoseFromAFinishedDayCannotBePutOff() throws {
        let bench = PillBench("2026-12-21", "12:00")
        _ = try bench.schedule(bench.plan(["21:00"]), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "21:00"), lateTap = try bench.response(dose, .snooze)
        bench.go("2026-12-22", "08:00")
        #expect(try bench.press(lateTap) == .refused(.tooLateToSnooze(dose.id)))
        #expect(throws: DoseError.tooLateToSnooze(dose.id)) {
            _ = try bench.recorder.snooze(dose.id, until: at("2026-12-22", "08:15"))
        }
        #expect(try bench.dose("2026-12-21", "21:00") == dose)
        #expect(try bench.reminders.plan().requests.first?.fireDate == at("2026-12-22", "21:00"))
        // What really happened can still be recorded.
        try bench.apply(try bench.recorder.record(.taken(), for: dose.id, at: at("2026-12-21", "21:20")))
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(taken: 1))
    }

    /// Whoever goes to bed after midnight still lives in the evening before. The morning of that day is over by then.
    @Test(arguments: [
        ("23:00", "00:05", true), ("22:00", "00:01", true), ("23:30", "00:35", true), ("19:00", "00:30", true),
        ("19:00", "01:30", false), ("23:30", "05:45", false), ("08:00", "00:05", false),
    ])
    func theNightStillBelongsToTheEvening(planned: String, pressed: String, works: Bool) throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan([planned]), for: try bench.product())
        let dose = try bench.dose("2026-12-21", planned), snooze = try bench.response(dose, .snooze)
        bench.go("2026-12-22", pressed)
        guard works else {
            #expect(try bench.press(snooze) == .refused(.tooLateToSnooze(dose.id)))
            return
        }
        try bench.press(snooze)
        #expect(try bench.reminders.plan().requests.first?.fireDate == bench.clock.now.addingTimeInterval(15 * 60))
    }

    @Test func aLateDoseCanBePutOffAcrossMidnightButNotForADay() throws {
        let bench = PillBench("2026-12-21", "12:00")
        _ = try bench.schedule(bench.plan(["23:30"]), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "23:30")
        bench.go("2026-12-21", "23:35")
        #expect(throws: DoseError.tooLateToSnooze(dose.id)) {
            _ = try bench.recorder.snooze(dose.id, until: at("2026-12-22", "23:30"))
        }
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-22", "00:50")))
        // The second alert rang at 00:50 and has the usual hour as well.
        bench.go("2026-12-22", "01:45")
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-22", "02:00")))
        #expect(try bench.reminders.plan().requests.first?.fireDate == at("2026-12-22", "02:00"))
        // Later in the night only the last alert counts.
        bench.go("2026-12-22", "05:15")
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-22", "05:30")))
        bench.go("2026-12-22", "06:00")
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-22", "06:10")))
        bench.go("2026-12-22", "07:15")
        #expect(throws: DoseError.tooLateToSnooze(dose.id)) {
            _ = try bench.recorder.snooze(dose.id, until: at("2026-12-22", "07:30"))
        }
        // Someone who allows two hours instead of one still has time.
        var preferences = Preferences()
        preferences.reminders.overdueAfterMinutes = 120
        var transaction = DiaryTransaction(action: .savePreferences)
        try transaction.create(preferences)
        try bench.apply(transaction)
        #expect(try bench.recorder.snooze(dose.id, until: at("2026-12-22", "07:30")) != nil)
    }

    @Test func noTransactionNamesAMedication() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let secret = "Секретний препарат"
        var product = try bench.product(secret, stock: 10)
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: product)
        bench.go("2026-12-21", "09:00")
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "08:00").id))
        product.directions = secret
        try bench.apply(try bench.editor.save(product))
        try bench.apply(try bench.editor.pauseSchedule(scheduleID))
        try bench.apply(try bench.editor.link(product.id, toAppleMedication: "apple"))
        try bench.apply(try bench.editor.archive(product.id))
        let entries = try bench.engine.operations(limit: 100)
        #expect(entries.count == 8)
        #expect(entries.allSatisfy { $0.subject == nil })
    }
}
