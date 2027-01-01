import Foundation
import Testing
@testable import TrackerDomain

@Suite struct OccurrencePlannerTests {
    // MARK: Horizon

    @Test func plansAheadOnceAndThenOnlyWhatIsNew() throws {
        let bench = PillBench("2026-12-21", "09:00")
        let product = try bench.product()
        _ = try bench.schedule(bench.plan(["08:00", "20:00"]), for: product)
        // Today's 08:00 was over before the schedule existed.
        #expect(try bench.times("2026-12-21") == ["20:00"])
        #expect(try bench.times("2026-12-22") == ["08:00", "20:00"])
        #expect(try bench.engine.fetch(Occurrence.self).count == 1 + 35 * 2)
        #expect(try bench.planner.refresh() == nil)

        bench.go("2026-12-22", "09:00")
        let transaction = try #require(try bench.planner.refresh())
        #expect(transaction.changes.count == 2)
        #expect(transaction.isUserVisible == false && transaction.subject == nil)
        try bench.apply(transaction)
        #expect(try bench.planner.refresh() == nil)
    }

    @Test func aRareDoseIsPlannedBeyondTheHorizon() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["10:00"], .everyDays(90, anchor: day("2026-12-21"))), for: try bench.product())
        #expect(try bench.engine.fetch(Occurrence.self).map(\.value.slot.date).sorted()
            == [day("2026-12-21"), day("2027-03-21")])
        bench.go("2027-01-15", "12:00")
        try bench.refresh()
        #expect(try bench.engine.fetch(Occurrence.self).map(\.value.slot.date).sorted()
            == [day("2026-12-21"), day("2027-03-21"), day("2027-06-19")])
        #expect(try bench.planner.refresh() == nil)
    }

    /// Nobody opened the app from January to June. Those days are unlogged, not missing.
    @Test func monthsWithoutTheAppAreFilledIn() throws {
        let bench = PillBench("2026-01-10", "06:00")
        let product = try bench.product()
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: product)
        bench.go("2026-02-01", "12:00")
        try bench.apply(try bench.editor.editSchedule(scheduleID, to: {
            var plan = try bench.currentPlan(scheduleID)
            plan.slots[0].time = LocalTime(text: "09:00")!
            return plan
        }()).transaction)

        bench.go("2026-06-10", "12:00")
        try bench.refresh()
        let days = DayRange(start: day("2026-01-10"), end: day("2026-06-11"))
        let planned = try bench.ledger("2026-01-10", "2026-06-10").entries.map(\.occurrence.slot.date)
        #expect(planned == days.days)
        #expect(try bench.times("2026-01-31") == ["08:00"])
        #expect(try bench.times("2026-02-01") == ["08:00"])
        #expect(try bench.times("2026-04-15") == ["09:00"])
        let counts = try bench.adherence("2026-01-10", "2026-06-10").combined
        #expect(counts == AdherenceCounts(unlogged: days.count))
        #expect(try bench.planner.refresh() == nil)
    }

    @Test func anEndedScheduleIsFilledUpToItsLastDay() throws {
        let bench = PillBench("2026-01-10", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"], through: "2026-03-20"), for: try bench.product())
        bench.go("2026-06-10", "12:00")
        try bench.refresh()
        #expect(try bench.engine.fetch(Occurrence.self).count == 70)
        #expect(try bench.times("2026-03-20") == ["08:00"])
        #expect(try bench.times("2026-03-21") == [])
        #expect(try bench.planner.refresh() == nil)
    }

    // MARK: Editing

    private func edit(
        _ bench: PillBench, _ scheduleID: UUID, _ change: (inout SchedulePlan) -> Void
    ) throws -> PlanChange {
        var plan = try bench.currentPlan(scheduleID)
        change(&plan)
        return try bench.editor.editSchedule(scheduleID, to: plan)
    }

    @Test(arguments: [true, false])
    func editingAtNoonNeverAddsASecondMorningDose(isMorningTaken: Bool) throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"]), for: try bench.product())
        let morning = try bench.dose("2026-12-21", "08:00"), evening = try bench.dose("2026-12-21", "20:00")
        bench.go("2026-12-21", "08:05")
        if isMorningTaken { try bench.apply(try bench.recorder.record(.taken(), for: morning.id)) }
        let before = try bench.dose("2026-12-21", "08:00")

        bench.go("2026-12-21", "12:00")
        let change = try edit(bench, scheduleID) {
            $0.slots[0].time = LocalTime(text: "14:00")!
            $0.slots[1].time = LocalTime(text: "21:00")!
        }
        // The preview shows tonight's move and leaves the morning out.
        #expect(change.moves.first?.before?.id == evening.id)
        #expect(change.moves.first?.after?.instant == at("2026-12-21", "21:00"))
        #expect(change.moves.allSatisfy { $0.slot != morning.slot })
        #expect(change.upcoming.map(\.instant).prefix(3)
            == [at("2026-12-21", "21:00"), at("2026-12-22", "14:00"), at("2026-12-22", "21:00")])
        #expect(try bench.times("2026-12-21") == ["08:00", "20:00"], "A preview must not write")

        try bench.apply(change.transaction)
        #expect(try bench.times("2026-12-21") == ["08:00", "21:00"])
        #expect(try bench.dose("2026-12-21", "08:00") == before)
        #expect(try bench.times("2026-12-22") == ["14:00", "21:00"])
        #expect(try bench.engine.find(Occurrence.self, evening.id)?.value.standing == .superseded)
        #expect(try bench.planner.refresh() == nil)
    }

    @Test func aDoseTakenEarlyKeepsItsPlaceWhenTheTimeChanges() throws {
        let bench = PillBench("2026-12-21", "12:00")
        let scheduleID = try bench.schedule(bench.plan(["21:00"]), for: try bench.product())
        bench.go("2026-12-21", "20:30")
        let tonight = try bench.dose("2026-12-21", "21:00")
        let taken = try #require(try bench.apply(try bench.recorder.record(.taken(), for: tonight.id)))
        bench.go("2026-12-21", "20:45")
        try bench.apply(try edit(bench, scheduleID) { $0.slots[0].time = LocalTime(text: "22:00")! }.transaction)
        #expect(try bench.times("2026-12-21") == ["21:00"])
        #expect(try bench.times("2026-12-22") == ["22:00"])

        // Without the answer the old time has no claim any more, and the new plan takes over.
        try bench.engine.undo(taken.operation.id)
        try bench.refresh()
        #expect(try bench.times("2026-12-21") == ["22:00"])
    }

    /// Tonight's dose was ticked off by mistake, and then the schedule moved to the morning. That preview had no
    /// reason to mention tonight, so taking the tick back must not lose the dose.
    @Test(arguments: [false, true])
    func takingAnEarlyAnswerBackAfterAnEditKeepsTheDose(byUndo: Bool) throws {
        let bench = PillBench("2026-12-20", "12:00")
        let scheduleID = try bench.schedule(bench.plan(["21:00"]), for: try bench.product())
        bench.go("2026-12-21", "20:00")
        try bench.refresh()
        let tonight = try bench.dose("2026-12-21", "21:00")
        let taken = try #require(try bench.apply(try bench.recorder.record(.taken(), for: tonight.id)))
        bench.go("2026-12-21", "20:10")
        let change = try edit(bench, scheduleID) { $0.slots[0].time = LocalTime(text: "09:00")! }
        #expect(change.moves.allSatisfy { $0.slot != tonight.slot })
        try bench.apply(change.transaction)

        func takeBack() throws {
            if byUndo {
                try bench.engine.undo(taken.operation.id)
            } else {
                try bench.apply(try bench.recorder.withdraw(try #require(try bench.events().first).id))
            }
        }
        func nextAlert() throws -> Date? { try bench.reminders.plan().requests.first?.fireDate }
        bench.go("2026-12-21", "20:20")
        try takeBack()
        #expect(try bench.planner.refresh() == nil)
        #expect(try bench.times("2026-12-21") == ["21:00"])
        #expect(try bench.times("2026-12-22") == ["09:00"])
        #expect(try nextAlert() == at("2026-12-21", "21:00"))

        // It follows the schedule like every other dose ahead.
        try bench.apply(try bench.editor.pauseSchedule(scheduleID, until: at("2026-12-22", "06:00")))
        #expect(try nextAlert() == at("2026-12-22", "09:00"))
        #expect(try bench.ledger("2026-12-21", "2026-12-21").entries.last?.isPaused == true)
        try bench.apply(try bench.editor.resumeSchedule(scheduleID))
        #expect(try nextAlert() == at("2026-12-21", "21:00"))
        // The next edit shows that tonight disappears, so now it may.
        let second = try edit(bench, scheduleID) { $0.slots[0].time = LocalTime(text: "10:00")! }
        #expect(second.moves.first?.before?.id == tonight.id && second.moves.first?.after == nil)
        try bench.apply(second.transaction)
        #expect(try bench.times("2026-12-21") == [])
    }

    @Test func takingAnEarlyAnswerBackDoesNotReviveAStoppedSchedule() throws {
        let bench = PillBench("2026-12-21", "12:00")
        let scheduleID = try bench.schedule(bench.plan(["21:00"]), for: try bench.product())
        let tonight = try bench.dose("2026-12-21", "21:00")
        let taken = try #require(try bench.apply(try bench.recorder.record(.taken(), for: tonight.id)))
        bench.go("2026-12-21", "12:30")
        try bench.apply(try bench.editor.stopSchedule(scheduleID))
        try bench.engine.undo(taken.operation.id)
        try bench.refresh()
        #expect(try bench.engine.find(Occurrence.self, tonight.id)?.value.standing == .cancelled)
        #expect(try bench.reminders.plan().requests.isEmpty)
    }

    @Test func aDoseThatDisappearsTodayIsShownBeforeConfirming() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["21:00"]), for: try bench.product())
        bench.go("2026-12-21", "12:00")
        let change = try edit(bench, scheduleID) { $0.slots[0].time = LocalTime(text: "11:00")! }
        let gone = change.moves.filter { $0.after == nil }
        #expect(gone.map(\.before?.instant) == [at("2026-12-21", "21:00")])
        #expect(change.upcoming.first?.instant == at("2026-12-22", "11:00"))
    }

    private func slot(_ bench: PillBench, _ time: String, units: Rational = 1) -> DoseSlot {
        DoseSlot(id: bench.id(), time: LocalTime(text: time)!, units: units)
    }

    /// The morning is taken, and the person moves the schedule to the evening. That is a second dose for today, so the
    /// change says what today holds already, and it can start tomorrow.
    @Test func anEditCanLeaveTodayAlone() throws {
        let bench = PillBench("2026-12-20", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00", "13:00"]), for: try bench.product())
        bench.go("2026-12-21", "08:05")
        try bench.refresh()
        let morning = try bench.dose("2026-12-21", "08:00")
        try bench.apply(try bench.recorder.record(.taken(), for: morning.id))
        bench.go("2026-12-21", "12:00")
        var plan = try bench.currentPlan(scheduleID)
        plan.slots = [slot(bench, "20:00")]

        let today = try bench.editor.editSchedule(scheduleID, to: plan)
        #expect(today.kept.map(\.id) == [morning.id] && today.kept.first?.doseID != nil)
        #expect(today.moves.prefix(2).map { $0.before?.time.text ?? "" } == ["13:00", ""])
        #expect(today.upcoming.first?.instant == at("2026-12-21", "20:00"))

        let tomorrow = try bench.editor.editSchedule(scheduleID, to: plan, startingTomorrow: true)
        #expect(tomorrow.moves.allSatisfy { $0.slot.date > day("2026-12-21") })
        #expect(tomorrow.upcoming.prefix(2).map(\.instant) == [at("2026-12-21", "13:00"), at("2026-12-22", "20:00")])
        let receipt = try #require(try bench.apply(tomorrow.transaction))
        #expect(try bench.times("2026-12-21") == ["08:00", "13:00"])
        #expect(try bench.times("2026-12-22") == ["20:00"])
        #expect(try bench.planner.refresh() == nil)
        #expect(try bench.reminders.plan().requests.prefix(2).map(\.fireDate) == [at("2026-12-21", "13:00"), at("2026-12-22", "20:00")])
        #expect(ScheduleRevision.running(in: try bench.revisions(scheduleID), at: bench.clock.now).map(\.revision) == [2])

        // The day after, yesterday is still what it was.
        bench.go("2026-12-22", "09:00")
        #expect(try bench.refresh() != nil, "The horizon moved by a day")
        #expect(try bench.times("2026-12-21") == ["08:00", "13:00"] && bench.times("2026-12-22") == ["20:00"])
        _ = try bench.engine.undo(receipt.operation.id)
        try bench.refresh()
        #expect(try bench.times("2026-12-22") == ["08:00", "13:00"])
    }

    /// "Tomorrow" may not begin before today is over, whatever clock the new plan or the doses of today go by.
    @Test func anEditFromTomorrowLeavesTodayAloneAbroad() throws {
        let newYork = PillBench("2026-12-20", "06:00", zone: "America/New_York")
        let first = try newYork.schedule(newYork.plan(["08:00", "19:00"], zone: .followLocal), for: try newYork.product())
        newYork.go("2026-12-21", "12:30")
        try newYork.refresh()
        var plan = try newYork.currentPlan(first)
        plan.zone = .fixed("Europe/Kyiv")
        try newYork.apply(try newYork.editor.editSchedule(first, to: plan, startingTomorrow: true).transaction)
        #expect(try newYork.times("2026-12-21") == ["08:00", "19:00"])
        #expect(try newYork.dose("2026-12-22", "08:00").instant == at("2026-12-22", "08:00") && newYork.planner.refresh() == nil)

        // Tonight's dose still goes by Kyiv, which is two at night in Tokyo.
        let tokyo = PillBench("2026-12-20", "06:00")
        let second = try tokyo.schedule(tokyo.plan(["08:00", "19:00"], zone: .followLocal), for: try tokyo.product())
        tokyo.zone = TimeZone(identifier: "Asia/Tokyo")!
        tokyo.go("2026-12-21", "12:00")
        try tokyo.refresh()
        plan = try tokyo.currentPlan(second)
        plan.slots[1].units = 2
        try tokyo.apply(try tokyo.editor.editSchedule(second, to: plan, startingTomorrow: true).transaction)
        #expect(try tokyo.doses("2026-12-21").map(\.units) == [1, 1] && tokyo.doses("2026-12-22").map(\.units) == [1, 2])
        #expect(try tokyo.planner.refresh() == nil)
    }

    /// Changed its mind on the same day: a second edit replaces the one that was waiting for tomorrow.
    @Test func aSecondEditReplacesOneThatHasNotStarted() throws {
        let bench = PillBench("2026-12-20", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"]), for: try bench.product())
        bench.go("2026-12-21", "12:00")
        try bench.refresh()
        func edit(_ times: [String], startingTomorrow: Bool) throws {
            var plan = try bench.currentPlan(scheduleID)
            plan.slots = times.map { slot(bench, $0) }
            try bench.apply(try bench.editor.editSchedule(scheduleID, to: plan, startingTomorrow: startingTomorrow).transaction)
            #expect(try bench.planner.refresh() == nil)
        }
        try edit(["10:00"], startingTomorrow: true)
        try edit(["11:00"], startingTomorrow: true)
        #expect(try bench.times("2026-12-21") == ["08:00", "20:00"] && bench.times("2026-12-22") == ["11:00"])
        try edit(["21:00"], startingTomorrow: false)
        #expect(try bench.times("2026-12-21") == ["08:00", "21:00"] && bench.times("2026-12-22") == ["21:00"])
        try bench.apply(try bench.editor.stopSchedule(scheduleID))
        #expect(try bench.times("2026-12-21") == ["08:00"] && bench.times("2026-12-22") == [])
    }

    /// "Once, today, in the morning" saved at noon would be a dose that never comes, and nothing would say so.
    @Test func aScheduleThatWouldPlanNothingIsRefused() throws {
        let bench = PillBench("2026-12-21", "10:00")
        let product = try bench.product()
        for plan in [
            bench.plan(["08:00"], .once(day("2026-12-21"))), bench.plan(["08:00", "09:30"], through: "2026-12-21"),
        ] {
            #expect(plan.problems.isEmpty)
            #expect(throws: MedicationError.invalidSchedule([.neverHappens])) {
                _ = try bench.editor.addSchedule(plan, productID: product.id)
            }
        }
        _ = try bench.schedule(bench.plan([], .asNeeded), for: product)
        let once = try bench.schedule(bench.plan(["20:00"], .once(day("2026-12-22"))), for: product)
        #expect(throws: MedicationError.invalidSchedule([.neverHappens])) {
            _ = try edit(bench, once) { ($0.recurrence, $0.slots[0].time) = (.once(day("2026-12-21")), LocalTime(text: "08:00")!) }
        }
        // Taken early, so the hour is not over. Another time would ask for a second dose.
        let tonight = try bench.schedule(bench.plan(["19:00"], .once(day("2026-12-21"))), for: product)
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "19:00").id))
        #expect(throws: MedicationError.alreadyRecorded) { _ = try edit(bench, tonight) { $0.slots[0].units = 2 } }
        #expect(try edit(bench, tonight) { $0.recurrence = .once(day("2026-12-24")) }.upcoming.count == 1)
        // Ending a course today is a wish that can be followed, and the change shows what goes.
        let course = try bench.schedule(bench.plan(["08:00"]), for: product)
        let end = try edit(bench, course) { $0.lastDay = day("2026-12-21") }
        #expect(end.upcoming.isEmpty && end.moves.count == 35 && end.moves.allSatisfy { $0.after == nil })
    }

    /// The banner reads the action, so a stop may not call itself a saved schedule.
    @Test func everyStepNamesItself() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product()
        let created = try bench.editor.addSchedule(bench.plan(["08:00"]), productID: product.id).transaction
        try bench.apply(created)
        let scheduleID = try #require(try bench.engine.fetch(ScheduleRevision.self).first?.value.scheduleID)
        var actions = [created.action]
        for step in [
            { try $0.pauseSchedule(scheduleID) }, { try $0.resumeSchedule(scheduleID) }, { try $0.stopSchedule(scheduleID) },
            { try $0.link(product.id, toAppleMedication: "apple") }, { try $0.declineAppleDose("dose", productID: product.id) },
            { try $0.link(product.id, toAppleMedication: nil) },
        ] as [(MedicationEditor) throws -> DiaryTransaction] {
            let transaction = try step(bench.editor)
            try bench.apply(transaction)
            actions.append(transaction.action)
        }
        #expect(actions == [
            .saveSchedule, .pauseSchedule, .resumeSchedule, .stopSchedule, .linkHealthMedication, .declineHealthDose,
            .unlinkHealthMedication,
        ])
    }

    @Test func undoingAnEditBringsTheOldPlanBackExactly() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"]), for: try bench.product())
        let before = try bench.engine.fetch(Occurrence.self).map(\.value).filter { $0.standing == .active }
        func change(_ time: String) throws -> TransactionReceipt? {
            try bench.apply(try edit(bench, scheduleID) { $0.slots[1].time = LocalTime(text: time)! }.transaction)
        }
        let receipt = try #require(try change("22:00"))
        #expect(try bench.times("2026-12-21") == ["08:00", "22:00"])
        try bench.engine.undo(receipt.operation.id)
        let after = try bench.engine.fetch(Occurrence.self).map(\.value).filter { $0.standing == .active }
        #expect(Set(after) == Set(before))
        #expect(try bench.planner.refresh() == nil)

        // The undone version used up its number, so the next edit gets a new one.
        _ = try change("23:00")
        #expect(try bench.revisions(scheduleID).map(\.revision) == [1, 3])
        #expect(try bench.times("2026-12-21") == ["08:00", "23:00"])
        #expect(throws: MedicationError.nothingToChange) { _ = try edit(bench, scheduleID) { _ in } }
        let running = ScheduleRevision.running(in: try bench.revisions(scheduleID), at: bench.clock.now)
        #expect(running.map(\.revision) == [3])
        bench.go("2026-12-21", "07:00")
        try bench.apply(try bench.editor.stopSchedule(scheduleID))
        #expect(ScheduleRevision.running(in: try bench.revisions(scheduleID), at: bench.clock.now).isEmpty)
    }

    /// The next day's planning went on with the time the edit had added. Undoing the edit takes that dose away too.
    @Test func undoingAnAddedTimeClearsDosesPlannedLater() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        let evening = DoseSlot(id: bench.id(), time: LocalTime(text: "20:00")!, units: 1)
        let change = try edit(bench, scheduleID) { $0.slots.append(evening) }
        let receipt = try #require(try bench.apply(change.transaction))
        bench.go("2026-12-22", "06:00")
        try bench.refresh()
        #expect(try bench.times("2027-01-26") == ["08:00", "20:00"])
        try bench.engine.undo(receipt.operation.id)
        try bench.refresh()
        #expect(try bench.times("2027-01-26") == ["08:00"])
        #expect(try bench.times("2026-12-22") == ["08:00"])
        #expect(try bench.planner.refresh() == nil)
    }

    @Test func undoingANewScheduleClearsDosesPlannedLater() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product()
        let created = try #require(try bench.apply(
            try bench.editor.addSchedule(bench.plan(["08:00"]), productID: product.id).transaction
        ))
        bench.go("2026-12-23", "06:00")
        try bench.refresh()
        let undo = try bench.engine.undo(created.operation.id)
        #expect(try bench.engine.fetch(Occurrence.self).filter { $0.value.standing == .active }.count == 2)
        try bench.refresh()
        #expect(try bench.engine.fetch(Occurrence.self).allSatisfy { $0.value.standing == .cancelled })
        // Redo: the doses closed in between open again.
        try bench.engine.undo(undo.operation.id)
        try bench.refresh()
        #expect(try bench.engine.fetch(Occurrence.self).filter { $0.value.standing == .active }.count == 38)
        #expect(try bench.planner.refresh() == nil)
    }

    // MARK: Undoing an import

    /// Doses are planned after every change in an operation of its own, which undoing the import does not touch.
    @Test func undoingAnImportedScheduleLeavesNoDoseBehind() throws {
        let other = PillBench("2026-11-20", "06:00")
        _ = try other.schedule(other.plan(["08:00", "20:00"]), for: try other.product())
        _ = try other.schedule(other.plan(["12:00"], through: "2026-11-30"), for: try other.product("Курс"))
        let bench = PillBench("2026-12-23", "21:00")
        let imported = try #require(try bench.importEverything(from: other))
        try bench.refresh()
        #expect(try bench.adherence("2026-11-20", "2026-12-23").combined == AdherenceCounts(unlogged: 34 * 2 + 11))
        let planned = try Set(bench.engine.fetch(Occurrence.self).map(\.value).filter { $0.standing == .active })

        let undo = try bench.engine.undo(imported)
        try bench.refresh()
        #expect(try bench.engine.fetch(Occurrence.self).allSatisfy { $0.value.standing == .cancelled })
        #expect(try bench.adherence("2026-11-20", "2026-12-23").combined == AdherenceCounts())
        #expect(try bench.reminders.plan().requests.isEmpty)
        #expect(try bench.planner.refresh() == nil)

        // Taking the undo back opens the same doses again.
        try bench.engine.undo(undo.operation.id)
        try bench.refresh()
        #expect(try Set(bench.engine.fetch(Occurrence.self).map(\.value).filter { $0.standing == .active }) == planned)
        #expect(try bench.planner.refresh() == nil)
    }

    /// Both phones plan one tablet at noon. The file moves it to the morning and doubles it.
    @Test(arguments: [false, true])
    func undoingAnImportGivesTheDayBackToThePlanHere(isAnswered: Bool) throws {
        let other = PillBench("2026-12-20", "06:00")
        let scheduleID = try other.schedule(other.plan(["12:00"]), for: try other.product())
        let bench = PillBench("2026-12-20", "07:00")
        _ = try bench.importEverything(from: other)
        try bench.refresh()
        other.go("2026-12-20", "13:00")
        try other.apply(try edit(other, scheduleID) {
            $0.slots[0].time = LocalTime(text: "08:00")!
            $0.slots[0].units = 2
        }.transaction)

        bench.go("2026-12-23", "09:00")
        try bench.refresh()
        let before = try bench.doses("2026-12-23")
        let imported = try #require(try bench.importEverything(from: other))
        try bench.refresh()
        let morning = try #require(try bench.doses("2026-12-23").first)
        #expect(morning.time.text == "08:00" && morning.units == 2)
        if isAnswered { try bench.apply(try bench.recorder.record(.taken(), for: morning.id)) }

        try bench.engine.undo(imported)
        try bench.refresh()
        // What was swallowed stays recorded, and the slot has no second dose that day.
        #expect(try bench.doses("2026-12-23").map(\.id) == (isAnswered ? [morning.id] : before.map(\.id)))
        if !isAnswered {
            #expect(try bench.doses("2026-12-23") == before)
            #expect(throws: DoseError.superseded(morning.id, replacement: before[0].id)) {
                _ = try bench.recorder.record(.taken(), for: morning.id)
            }
        }
        #expect(try bench.times("2026-12-24") == ["12:00"])
        #expect(try bench.planner.refresh() == nil)
    }

    // MARK: A newer version from another phone

    /// Planned here on the 10th, changed on the other phone on the 20th at noon, imported here later. What the new version
    /// no longer asks for may not go on ringing next to what it brings.
    private func imported(
        on iso: String = "2026-12-21", startingTomorrow: Bool = false, _ change: (PillBench, inout SchedulePlan) -> Void
    ) throws -> PillBench {
        let other = PillBench("2026-12-10", "06:00"), bench = PillBench("2026-12-10", "06:00")
        let scheduleID = try other.schedule(other.plan(["08:00"]), for: try other.product())
        _ = try bench.importEverything(from: other)
        try bench.refresh()
        other.go("2026-12-20", "12:00")
        try other.refresh()
        var plan = try other.currentPlan(scheduleID)
        change(other, &plan)
        try other.apply(try other.editor.editSchedule(scheduleID, to: plan, startingTomorrow: startingTomorrow).transaction)
        bench.go(iso, "09:00")
        try bench.refresh()
        _ = try bench.importEverything(from: other)
        try bench.refresh()
        #expect(try bench.planner.refresh() == nil)
        return bench
    }

    @Test func anImportedVersionEndsTheDosesItNoLongerAsksFor() throws {
        let evening = try imported { $1.slots = [slot($0, "19:00")] }
        #expect(try evening.times("2026-12-20") == ["08:00", "19:00"])
        for iso in ["2026-12-21", "2026-12-22", "2027-01-20"] { #expect(try evening.times(iso) == ["19:00"], "\(iso)") }
        #expect(try evening.reminders.plan().requests.prefix(2).map(\.fireDate) == [at("2026-12-21", "19:00"), at("2026-12-22", "19:00")])

        let threeDays = try imported { $1.recurrence = .weekdays([.monday, .wednesday, .friday]) }
        #expect(try threeDays.times("2026-12-21") == ["08:00"] && threeDays.times("2026-12-22") == [] && threeDays.times("2026-12-23") == ["08:00"])

        let course = try imported { $1.lastDay = day("2026-12-24") }
        #expect(try course.times("2026-12-24") == ["08:00"] && course.times("2026-12-25") == [])

        // The new version took over at midnight, so the 21st is all its own.
        let tomorrow = try imported(startingTomorrow: true) { $1.slots = [slot($0, "19:00")] }
        #expect(try tomorrow.times("2026-12-20") == ["08:00"] && tomorrow.times("2026-12-21") == ["19:00"])
    }

    /// A week passed before the import. The old version was over all that time, so its doses were not missed.
    @Test func dosesOfAVersionThatWasOverAreNotMissed() throws {
        let bench = try imported(on: "2026-12-28") { $1.slots = [slot($0, "19:00")] }
        #expect(try bench.times("2026-12-22") == ["19:00"] && bench.times("2026-12-28") == ["19:00"])
        #expect(try bench.adherence("2026-12-21", "2026-12-28").combined == AdherenceCounts(unlogged: 7))
    }

    /// "Add schedule" was undone here by mistake, and the backup from before brings it back. Its alerts have to come back too.
    @Test func aScheduleFromABackupIsPlannedAgain() throws {
        let bench = PillBench("2026-12-21", "06:00"), backup = PillBench("2026-12-21", "06:00")
        let product = try bench.product()
        let added = try bench.editor.addSchedule(bench.plan(["08:00", "20:00"]), productID: product.id).transaction
        try bench.apply(added)
        _ = try backup.importEverything(from: bench)
        let alerts = try bench.reminders.plan().requests
        try bench.engine.undo(added.operationID)
        try bench.refresh()
        #expect(try bench.reminders.plan().requests.isEmpty)
        _ = try bench.importEverything(from: backup)
        try bench.refresh()
        #expect(try bench.reminders.plan().requests == alerts)
    }

    /// The versions of its schedule still exist, so what was missed is history.
    @Test func missedDosesOfAnArchivedProductStay() throws {
        let bench = PillBench("2026-12-19", "06:00")
        let product = try bench.product()
        _ = try bench.schedule(bench.plan(["08:00", "20:00"]), for: product)
        bench.go("2026-12-21", "12:00")
        try bench.apply(try bench.editor.archive(product.id))
        for iso in ["2026-12-21", "2026-12-22", "2027-01-20"] {
            bench.go(iso, "12:30")
            #expect(try bench.planner.refresh() == nil)
        }
        #expect(try bench.adherence("2026-12-19", "2027-01-20").combined == AdherenceCounts(unlogged: 5))
    }

    // MARK: Stopping and pausing

    @Test func stoppingCancelsOnlyWhatIsAhead() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product()
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"]), for: product)
        bench.go("2026-12-21", "12:00")
        let evening = try bench.dose("2026-12-21", "20:00")
        let receipt = try #require(try bench.apply(try bench.editor.stopSchedule(scheduleID)))
        #expect(try bench.times("2026-12-21") == ["08:00"])
        #expect(try bench.times("2026-12-22") == [])
        #expect(throws: DoseError.cancelled(evening.id)) { _ = try bench.recorder.record(.taken(), for: evening.id) }
        #expect(throws: MedicationError.nothingToChange) { _ = try bench.editor.stopSchedule(scheduleID) }
        #expect(try bench.planner.refresh() == nil)
        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.times("2026-12-21") == ["08:00", "20:00"])
        #expect(try bench.planner.refresh() == nil)

        try bench.apply(try bench.editor.archive(product.id))
        #expect(try bench.engine.find(MedicationProduct.self, product.id)?.value.isArchived == true)
        #expect(try bench.times("2026-12-22") == [])
        bench.go("2026-12-23", "12:00")
        #expect(try bench.adherence("2026-12-21", "2026-12-23").combined == AdherenceCounts(unlogged: 1))
    }

    @Test func nothingIsPlannedForAProductThatIsGoneOrPutAway() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = MedicationProduct(label: ProductLabel(category: .medication, name: "Помилка", unit: .tablet))
        let added = try bench.engine.apply(try bench.editor.save(product))
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"]), for: product)
        bench.go("2026-12-21", "12:00")
        // Undoing only the product leaves its schedule behind.
        let undo = try bench.engine.undo(added.operation.id)
        try bench.refresh()
        #expect(try bench.times("2026-12-21") == ["08:00"])
        #expect(try bench.times("2026-12-22") == [])
        #expect(try bench.reminders.plan().requests == [])
        #expect(try bench.planner.refresh() == nil)
        try bench.engine.undo(undo.operation.id)
        try bench.refresh()
        #expect(try bench.times("2026-12-22") == ["08:00", "20:00"])

        try bench.apply(try bench.editor.archive(product.id))
        #expect(throws: MedicationError.archivedProduct(product.id)) {
            _ = try bench.editor.addSchedule(bench.plan(["09:00"]), productID: product.id)
        }
        #expect(throws: MedicationError.archivedProduct(product.id)) {
            _ = try bench.editor.editSchedule(scheduleID, to: bench.plan(["09:00"]))
        }
        #expect(throws: MedicationError.nothingToChange) { _ = try bench.editor.archive(product.id) }
        let unknown = UUID()
        #expect(throws: MedicationError.unknownProduct(unknown)) {
            _ = try bench.editor.addSchedule(bench.plan(["09:00"]), productID: unknown)
        }
    }

    /// An every-90-days plan reached far ahead before it became a daily one. Its closed doses must not hide that
    /// the daily ones after the horizon were never planned.
    @Test func closedDosesOfAnEarlierPlanDoNotHideAGap() throws {
        let bench = PillBench("2026-01-01", "06:00")
        let scheduleID = try bench.schedule(
            bench.plan(["08:00"], .everyDays(90, anchor: day("2026-01-01"))), for: try bench.product()
        )
        try bench.apply(try edit(bench, scheduleID) { $0.recurrence = .daily }.transaction)
        bench.go("2026-04-04", "12:00")
        #expect(try bench.stored("2026-04-01").map(\.standing) == [.superseded])
        try bench.refresh()
        #expect(try bench.adherence("2026-01-01", "2026-04-04").combined == AdherenceCounts(unlogged: 94))
    }

    @Test func pausedDosesStayVisibleButDoNotCount() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product(stock: 30)
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: product)
        bench.go("2026-12-21", "12:00")
        try bench.apply(try bench.editor.pauseSchedule(scheduleID))
        #expect(throws: MedicationError.nothingToChange) { _ = try bench.editor.pauseSchedule(scheduleID) }
        // An edit in between does not end the pause, and its preview promises no dose.
        let more = try edit(bench, scheduleID) { $0.slots[0].units = 2 }
        #expect(more.upcoming.isEmpty)
        try bench.apply(more.transaction)
        bench.go("2026-12-23", "09:00")
        let list = DueList(
            day: day("2026-12-23"), ledger: try bench.ledger("2026-12-20", "2026-12-24"), products: [product],
            now: bench.clock.now, calendar: bench.calendar, preferences: ReminderPreferences()
        )
        #expect(list.items.map(\.state) == [.paused])
        #expect(list.next == nil)
        #expect(list.needsReview.map(\.entry.occurrence.slot.date) == [day("2026-12-21")])

        // Taken anyway: a real intake, next to the counts and not in them.
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-23", "08:00").id))
        bench.go("2026-12-23", "12:00")
        try bench.apply(try bench.editor.resumeSchedule(scheduleID))
        bench.go("2026-12-24", "09:00")
        let report = try bench.adherence("2026-12-21", "2026-12-24")
        #expect(report.combined == AdherenceCounts(unlogged: 2))
        #expect(report.products[product.id]?.offSchedule.map(\.units) == [2])
        #expect(try bench.stock(product) == 28)
        // Another edit does not forget a pause that is over.
        try bench.apply(try edit(bench, scheduleID) { $0.slots[0].units = 1 }.transaction)
        #expect(try bench.adherence("2026-12-21", "2026-12-24").combined == AdherenceCounts(unlogged: 2))
    }

    // MARK: Clock changes and travel (S11)

    @Test func aSkippedHourUsesTheNextValidTimeAndARepeatedOneRingsOnce() throws {
        let bench = PillBench("2026-03-27", "12:00", zone: "Europe/Berlin")
        _ = try bench.schedule(bench.plan(["02:30"]), for: try bench.product())
        let gap = try bench.dose("2026-03-29", "02:30")
        #expect(gap.adjustment == .movedPastGap)
        #expect(bench.calendar.localTime(of: gap.instant).text == "03:00")
        #expect(try bench.doses("2026-03-29").count == 1)
        #expect(try bench.dose("2026-03-28", "02:30").adjustment == .none)

        bench.go("2026-10-20", "12:00")
        try bench.refresh()
        #expect(try bench.doses("2026-10-25").count == 1)
        let fold = try bench.dose("2026-10-25", "02:30")
        #expect(fold.adjustment == .firstOfRepeated)
        #expect(bench.zone.secondsFromGMT(for: fold.instant) == 7200)

        // An hour later the clock shows 02:30 again. The dose is answered and stays answered.
        bench.clock.now = fold.instant
        try bench.apply(try bench.recorder.record(.taken(), for: fold.id))
        bench.clock.now = fold.instant.addingTimeInterval(3600)
        #expect(bench.calendar.localTime(of: bench.clock.now).text == "02:30")
        try bench.refresh()
        #expect(try bench.recorder.record(.taken(), for: fold.id) == nil)
        #expect(try bench.events().count == 1)
        #expect(try bench.adherence("2026-10-25").combined == AdherenceCounts(taken: 1))
    }

    @Test func travelMovesOnlyOpenDosesAheadAndOnlyAfterConfirmation() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product()
        _ = try bench.schedule(bench.plan(["08:00", "10:00", "20:00", "21:00"], zone: .followLocal), for: product)
        let home = try bench.schedule(bench.plan(["22:00"], zone: .fixed("Europe/Kyiv")), for: product)
        bench.go("2026-12-21", "08:05")
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "08:00").id))
        bench.go("2026-12-21", "12:00")
        // Taken early, so it is answered although its time still lies ahead.
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "20:00").id))
        let before = try bench.doses("2026-12-21")
        #expect(try bench.planner.travelChange() == nil)

        // Landed in London: the phone says 10:00, and 08:00 and 21:00 lie ahead once more.
        bench.zone = TimeZone(identifier: "Europe/London")!
        let london = bench.calendar
        #expect(london.localTime(of: bench.clock.now).text == "10:00")
        let change = try #require(try bench.planner.travelChange())
        let tonight = try #require(change.moves.first)
        #expect(tonight.before?.instant == at("2026-12-21", "21:00"))
        #expect(tonight.after?.instant == at("2026-12-21", "21:00", london))
        #expect(tonight.after?.id == tonight.before?.id)
        #expect(change.moves.allSatisfy { $0.slot.scheduleID != home && ($0.before?.instant ?? .distantPast) > bench.clock.now })
        #expect(change.upcoming.first?.instant == at("2026-12-21", "21:00", london))

        // Nothing moves until it is confirmed, not even at the far end of the plan.
        #expect(try bench.planner.refresh() == nil)
        #expect(try bench.doses("2026-12-21") == before)
        bench.clock.now = at("2026-12-22", "12:00", london)
        try bench.refresh()
        #expect(try bench.doses("2027-01-26").map(\.zoneID) == Array(repeating: "Europe/Kyiv", count: 5))

        bench.clock.now = at("2026-12-21", "10:00", london)
        let receipt = try #require(try bench.apply(try bench.planner.travelChange()?.transaction))
        let after = try bench.doses("2026-12-21")
        #expect(after.map(\.time.text) == ["08:00", "10:00", "20:00", "22:00", "21:00"])
        #expect(after.map(\.zoneID) == Array(repeating: "Europe/Kyiv", count: 4) + ["Europe/London"])
        #expect(after.prefix(3) == before.prefix(3), "Answered and past doses keep their time")
        #expect(try bench.dose("2026-12-22", "08:00").instant == at("2026-12-22", "08:00", london))
        #expect(try bench.planner.travelChange() == nil)
        #expect(try bench.planner.refresh() == nil)

        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.doses("2026-12-21") == before)
        #expect(try bench.planner.travelChange() != nil)
    }

    /// 20:30 in Tokyo is before the edit was made in Berlin. The closed version of the plan must not claim
    /// tonight's dose because of that.
    @Test func travelAfterAnEditLosesNoDose() throws {
        let bench = PillBench("2026-12-20", "06:00", zone: "Europe/Berlin")
        let scheduleID = try bench.schedule(bench.plan(["20:30"], zone: .followLocal), for: try bench.product())
        bench.go("2026-12-21", "13:00")
        try bench.apply(try edit(bench, scheduleID) { $0.slots[0].units = 2 }.transaction)
        let tonight = try bench.dose("2026-12-21", "20:30")
        #expect(tonight.units == 2)
        bench.zone = TimeZone(identifier: "Asia/Tokyo")!
        bench.clock.now += 3600
        for _ in 0..<2 {
            try bench.refresh()
            #expect(try bench.doses("2026-12-21") == [tonight])
        }
        try bench.apply(try bench.planner.travelChange()?.transaction)
        try bench.refresh()
        #expect(try bench.doses("2026-12-21").map(\.id) == [tonight.id])
        #expect(try bench.planner.refresh() == nil)
    }

    /// Tonight's dose was given up when the time moved to the morning. Coming back months later in another zone
    /// must not turn it into a missed one.
    @Test func aDoseThatWasGivenUpStaysGivenUp() throws {
        let bench = PillBench("2026-01-10", "06:00", zone: "Europe/Berlin")
        let scheduleID = try bench.schedule(bench.plan(["20:30"], zone: .followLocal), for: try bench.product())
        bench.go("2026-01-20", "13:00")
        let change = try edit(bench, scheduleID) { $0.slots[0].time = LocalTime(text: "09:00")! }
        #expect(change.moves.first?.after == nil)
        try bench.apply(change.transaction)
        bench.zone = TimeZone(identifier: "Asia/Tokyo")!
        bench.go("2026-05-01", "12:00")
        try bench.refresh()
        #expect(try bench.times("2026-01-19") == ["20:30"])
        #expect(try bench.times("2026-01-20") == [])
        #expect(try bench.times("2026-01-21") == ["09:00"])
        #expect(try bench.times("2026-04-20") == ["09:00"])
    }

    /// The plan was made at 11:00, so its first 09:00 dose is tomorrow. In New York 09:00 comes round again today,
    /// but nobody agreed to a dose today.
    @Test func travelAddsNoDoseOnTheFirstDay() throws {
        let bench = PillBench("2026-12-21", "11:00", zone: "Europe/Berlin")
        _ = try bench.schedule(bench.plan(["09:00"], zone: .followLocal), for: try bench.product())
        bench.zone = TimeZone(identifier: "America/New_York")!
        bench.clock.now += 7 * 3600
        try bench.apply(try bench.planner.travelChange()?.transaction)
        try bench.refresh()
        #expect(try bench.times("2026-12-21") == [])
        #expect(try bench.dose("2026-12-22", "09:00").instant == bench.moment("2026-12-22", "09:00"))
        for iso in ["2026-12-22", "2026-12-23", "2026-12-24"] {
            bench.go(iso, "12:00")
            try bench.refresh()
            #expect(try bench.times("2026-12-21") == [], "\(iso)")
        }
    }

    /// The first thing someone does after months away is to change the plan. The months still get filled in.
    @Test(arguments: [true, false])
    func anEditRightAfterALongAbsenceFillsTheGap(isStopped: Bool) throws {
        let bench = PillBench("2026-01-10", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        bench.go("2026-06-10", "12:00")
        if isStopped {
            try bench.apply(try bench.editor.stopSchedule(scheduleID))
        } else {
            try bench.apply(try edit(bench, scheduleID) { $0.slots[0].units = 2 }.transaction)
        }
        #expect(try bench.adherence("2026-01-10", "2026-06-10").combined == AdherenceCounts(unlogged: 152))
        #expect(try bench.planner.refresh() == nil)
    }

    /// On the way east the local hour of a dose can be over when the move is confirmed. The dose stays at the moment it
    /// had, or it would never ring.
    @Test(arguments: [
        ("Europe/London", "Europe/Kyiv", "09:00", ["10:00", "20:00"]),
        ("America/New_York", "Europe/Kyiv", "10:00", ["15:00", "20:00"]),
        ("Europe/Kyiv", "Asia/Tokyo", "12:00", ["15:00", "20:00"]),
    ])
    func aTripEastLosesNoAlertOfToday(from home: String, to there: String, landing: String, rings: [String]) throws {
        let bench = PillBench("2026-12-19", "06:00", zone: home)
        _ = try bench.schedule(bench.plan(["08:00", "20:00"], zone: .followLocal), for: try bench.product())
        bench.zone = TimeZone(identifier: there)!
        bench.go("2026-12-21", landing)
        try bench.refresh()
        let change = try #require(try bench.planner.travelChange())
        #expect(change.kept.map { bench.calendar.localTime(of: $0.instant).text } == [rings[0]])
        #expect(change.moves.allSatisfy { ($0.after?.instant ?? .distantPast) > bench.clock.now })
        try bench.apply(change.transaction)

        let today = try bench.reminders.plan().requests.prefix { $0.fireDate < bench.moment("2026-12-22", "00:00") }
        #expect(today.map { bench.calendar.localTime(of: $0.fireDate).text } == rings)
        #expect(try bench.dose("2026-12-22", "08:00").instant == bench.moment("2026-12-22", "08:00"))
        // Nothing is left to ask, and the far end of the plan follows the new clock.
        #expect(try bench.planner.travelChange() == nil)
        #expect(try bench.planner.refresh() == nil)
        bench.go("2026-12-21", "23:00")
        try bench.refresh()
        bench.go("2026-12-22", "06:00")
        try bench.refresh()
        #expect(try bench.dose("2027-01-26", "08:00").zoneID == there)
    }

    /// Kyiv and Bucharest always show the same time, so there is nothing to ask.
    @Test func aZoneWithTheSameClockNeedsNoConfirmation() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"], zone: .followLocal), for: try bench.product())
        bench.zone = TimeZone(identifier: "Europe/Bucharest")!
        #expect(try bench.planner.travelChange() == nil)
        bench.go("2026-12-22", "06:00")
        try bench.refresh()
        #expect(try bench.dose("2027-01-26", "08:00").zoneID == "Europe/Bucharest")
        #expect(try bench.dose("2027-01-25", "08:00").zoneID == "Europe/Kyiv")
    }
}
