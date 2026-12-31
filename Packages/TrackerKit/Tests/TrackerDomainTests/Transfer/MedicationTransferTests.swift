import Foundation
import Testing
@testable import TrackerDomain

@Suite struct MedicationTransferTests {
    /// Twenty days of a daily tablet: 16 taken, one skipped, three missed, and two more units taken as needed.
    private func twentyDays(_ bench: Workbench) throws -> (product: MedicationProduct, scheduleID: UUID) {
        let product = try bench.addProduct("Вітамін D", stock: 60)
        let scheduleID = try bench.addSchedule(product, ["08:00"])
        for offset in 0..<20 {
            let date = day("2026-12-01").adding(days: offset)
            bench.clock.now = kyiv.instant(on: date, at: LocalTime(text: "09:00")!)
            try bench.refresh()
            if [5, 6, 7].contains(offset) { continue }
            try bench.answer(offset == 10 ? .skipped : .taken(), date.iso, "08:00")
        }
        try bench.engine.apply(bench.recorder.recordAsNeeded(product.id, units: 2, operationID: UUID()))
        return (product, scheduleID)
    }

    // MARK: Restoring

    /// A missed dose leaves no record of its own. Losing it would turn 16 of 20 into 16 of 17.
    @Test func aRestoredPhoneStillKnowsWhichDosesWereMissed() throws {
        let source = Workbench(now: at("2026-12-01", "06:00"))
        let (product, _) = try twentyDays(source)
        let expected = AdherenceCounts(taken: 16, skipped: 1, unlogged: 3)
        #expect(try source.adherence("2026-12-01", "2026-12-20") == expected)

        // Right away, a few days later and after a month without the app.
        for (today, time) in [("2026-12-20", "09:05"), ("2026-12-23", "07:00"), ("2027-01-25", "12:00")] {
            let target = Workbench(now: at(today, time))
            try target.importing(source.export().encoded())
            #expect(try target.adherence("2026-12-01", "2026-12-20") == expected, "\(today)")
            try target.refresh()
            #expect(try target.adherence("2026-12-01", "2026-12-20") == expected, "\(today)")
            #expect(try target.stock(product) == 60 - 16 - 2)
            #expect(try target.repeatedSlots().isEmpty)
        }
    }

    /// S16: the same export twice, onto a new phone and onto the one it came from.
    @Test func remindersAreTheSameHoweverOftenTheFileIsImported() throws {
        let source = Workbench(now: at("2026-12-01", "06:00"))
        let (_, scheduleID) = try twentyDays(source)
        let file = try source.export().encoded()
        let reminders = try source.reminders()
        #expect(reminders.count > 30)

        let target = Workbench(now: source.clock.now)
        for _ in 0..<2 {
            try target.importing(file, reminding: true)
            try target.refresh()
            #expect(try target.reminders() == reminders)
        }

        // On the first phone the plan has changed since. Neither the old times nor a second set of alerts return.
        source.clock.now = at("2026-12-20", "12:00")
        var plan = try source.plan(scheduleID)
        plan.slots[0].time = LocalTime(text: "21:00")!
        try source.engine.apply(source.pills.editSchedule(scheduleID, to: plan).transaction)
        let changed = try source.reminders()
        #expect(changed != reminders)
        for _ in 0..<2 {
            #expect(try source.preview(file).statuses[.conflict] == 1, "The first version of the schedule has ended here")
            #expect(try source.importing(file) == nil)
            #expect(try source.refresh() == nil)
            #expect(try source.reminders() == changed)
        }
    }

    /// The choices the screen starts with: everything new comes in, and this phone stays silent about it.
    @Test func aRestoreKeepsMissedDosesAndRemindsOnlyWhenAsked() throws {
        let source = Workbench(now: at("2026-12-01", "06:00"))
        let (_, scheduleID) = try twentyDays(source)
        let expected = AdherenceCounts(taken: 16, skipped: 1, unlogged: 3), file = try source.export().encoded()
        #expect(try source.reminders().count > 30)

        let silent = Workbench(now: source.clock.now), ringing = Workbench(now: source.clock.now)
        #expect(try silent.preview(file).startsReminders(at: silent.clock.now))
        try silent.importing(file)
        try ringing.importing(file, reminding: true)
        for bench in [silent, ringing] {
            try bench.refresh()
            #expect(try bench.adherence("2026-12-01", "2026-12-20") == expected)
            #expect(try bench.occurrences("2026-12-21").map(\.time.text) == ["08:00"], "The plan goes on either way")
        }
        #expect(try silent.reminders().isEmpty)
        #expect(try ringing.reminders() == source.reminders())
        // Nothing but the alerts differs from the file, and that is no difference to ask about.
        #expect(try silent.plan(scheduleID).remindersEnabled == false)
        for bench in [silent, ringing] {
            #expect(try bench.preview(file).statuses.keys.map(\.self) == [.identical])
            #expect(try bench.importing(file, reminding: true) == nil)
        }
    }

    /// Missed doses are history: they come with their product and ring for nobody.
    @Test func missedDosesComeInWithoutTheirSchedule() throws {
        let source = Workbench(now: at("2026-12-01", "06:00"))
        let (product, scheduleID) = try twentyDays(source)
        let file = try source.export().encoded(), schedule = RecordKey(.schedule, ScheduleRevision.id(scheduleID: scheduleID, revision: 1))
        let target = Workbench(now: at("2026-12-20", "10:00"))
        let preview = try target.preview(file)
        #expect(preview.items.count { $0.id.kind == .occurrence } == 3, "The missed ones. The plans of recorded doses are part of these")

        try target.importing(file, [schedule: .keepMine], reminding: true)
        #expect(try target.engine.fetch(ScheduleRevision.self).isEmpty)
        for _ in 0..<2 {
            #expect(try target.adherence("2026-12-01", "2026-12-20") == AdherenceCounts(taken: 16, skipped: 1, unlogged: 3))
            #expect(try target.reminders().isEmpty)
            #expect(try target.refresh() == nil, "Nothing is planned for a schedule that is not here")
        }
        // Without the product nobody could say what was missed.
        let other = Workbench(now: at("2026-12-20", "10:00"))
        #expect(try other.importing(file, [product.key: .keepMine]) == nil)
        #expect(try other.preview(file).heldBack([product.key: .keepMine])[schedule] == .product)
    }

    /// The product is here under a schedule of its own. A day on which it was taken, or missed as well, is not missed
    /// once more because the other phone had no answer.
    @Test func aDoseMissedElsewhereIsNotCountedAgain() throws {
        let source = Workbench(now: at("2026-12-18", "06:00")), product = try source.addProduct("Магній")
        let file = try source.export().encoded()
        _ = try source.addSchedule(product, ["08:00"])
        let target = Workbench(now: at("2026-12-18", "06:30"))
        try target.importing(file)
        _ = try target.addSchedule(product, ["19:00"])
        for bench in [source, target] {
            bench.clock.now = at("2026-12-21", "07:00")
            try bench.refresh()
        }
        target.clock.now = at("2026-12-21", "07:10")
        try target.answer(.taken(), "2026-12-18", "19:00")
        let expected = AdherenceCounts(taken: 1, unlogged: 2)
        #expect(try target.adherence("2026-12-18", "2026-12-20") == expected)

        let later = try source.export().encoded(), preview = try target.preview(later)
        let missed = preview.items.filter { $0.id.kind == .occurrence }
        #expect(missed.map(\.status) == [.possibleDuplicate, .possibleDuplicate, .possibleDuplicate])
        #expect(missed.allSatisfy { $0.mine?.key.kind == .occurrence })
        try target.importing(later)
        #expect(try target.adherence("2026-12-18", "2026-12-20") == expected)
        // Whoever insists gets them.
        try target.importing(later, [missed[0].id: .takeImported])
        #expect(try target.adherence("2026-12-18", "2026-12-20") == AdherenceCounts(taken: 1, unlogged: 3))
    }

    /// Where the schedule is known, the diary knows itself what was due. It was stopped here, long before the other
    /// phone went on without answers.
    @Test func aStoppedScheduleHereHasNothingMissedLater() throws {
        let (first, second, _) = try twoPhones()
        let scheduleID = try #require(try second.engine.fetch(ScheduleRevision.self).first).value.scheduleID
        second.clock.now = at("2026-12-21", "07:30")
        try second.engine.apply(second.pills.stopSchedule(scheduleID))
        for bench in [first, second] {
            bench.clock.now = at("2027-02-10", "07:00")
            try bench.refresh()
        }
        #expect(try first.adherence("2026-12-21", "2027-02-09").unlogged == 51)
        let preview = try second.preview(first.export().encoded())
        #expect(!preview.items.contains { $0.id.kind == .occurrence })
        try second.importing(first.export().encoded())
        #expect(try second.adherence("2026-12-21", "2027-02-09") == AdherenceCounts())
    }

    /// The same after the import was taken back once: whoever brings everything back gets the missed doses too.
    @Test func missedDosesReturnWithAnImportThatWasUndone() throws {
        let source = Workbench(now: at("2026-12-01", "06:00"))
        _ = try twentyDays(source)
        let file = try source.export().encoded(), target = Workbench(now: source.clock.now)
        let receipt = try #require(try target.importing(file))
        try target.engine.undo(receipt.operation.id)
        #expect(try target.importing(file) == nil, "What was taken back stays away until somebody asks for it")
        for withSchedule in [true, false] {
            let again = try target.preview(file)
            #expect(again.statuses.keys.map(\.self) == [.deletedHere])
            let choices = Dictionary(uniqueKeysWithValues: again.items.map { ($0.id, ImportChoice.takeImported) })
                .merging(again.items.filter { $0.id.kind == .schedule }.map { ($0.id, withSchedule ? .takeImported : .keepMine) }) { $1 }
            let second = try #require(try target.importing(file, choices))
            #expect(try target.adherence("2026-12-01", "2026-12-20") == AdherenceCounts(taken: 16, skipped: 1, unlogged: 3))
            try target.engine.undo(second.operation.id)
        }
    }

    /// During a pause nothing was missed. The pause is written in the schedule, which may stay out.
    @Test func aPausedDoseIsNotMissedWithoutItsSchedule() throws {
        let source = Workbench(now: at("2026-12-20", "06:00")), product = try source.addProduct("Магній")
        let scheduleID = try source.addSchedule(product, ["08:00"])
        source.clock.now = at("2026-12-20", "09:00")
        try source.engine.apply(source.pills.pauseSchedule(scheduleID))
        source.clock.now = at("2026-12-23", "09:00")
        try source.engine.apply(source.pills.resumeSchedule(scheduleID))
        source.clock.now = at("2026-12-24", "09:00")
        try source.refresh()
        let expected = AdherenceCounts(unlogged: 2)
        #expect(try source.adherence("2026-12-20", "2026-12-24") == expected, "The first and the last day")

        let file = try source.export().encoded(), schedule = RecordKey(.schedule, ScheduleRevision.id(scheduleID: scheduleID, revision: 1))
        for choices in [[:], [schedule: ImportChoice.keepMine]] {
            let target = Workbench(now: source.clock.now)
            try target.importing(file, choices)
            #expect(try target.adherence("2026-12-20", "2026-12-24") == expected)
        }
    }

    /// A schedule that began weeks ago would show every dose since then as missed, and the package as full as it was.
    @Test func scheduleAndStockStayOutTogetherWithTheirDoses() throws {
        let source = Workbench(now: at("2026-12-01", "06:00"))
        _ = try twentyDays(source)
        let file = try source.export().encoded(), target = Workbench(now: source.clock.now)
        let preview = try target.preview(file)
        let doses = preview.items.map(\.id).filter { $0.kind == .dose || $0.kind == .occurrence }
        let choices = Dictionary(uniqueKeysWithValues: doses.map { ($0, ImportChoice.keepMine) })
        #expect(preview.accepted(choices).map(\.id.kind) == [.product])
        #expect(Set(preview.heldBack(choices).keys.map(\.kind)) == [.schedule, .stock])
        #expect(preview.heldBack(choices).values.allSatisfy { $0 == .dose })
        try target.importing(file, choices)
        try target.refresh()
        #expect(try target.adherence("2026-12-01", "2026-12-20") == AdherenceCounts())
        // A package counted after the last dose says what it says without them.
        let product = try #require(try source.engine.fetch(MedicationProduct.self).first?.value)
        source.clock.now = at("2026-12-20", "10:00")
        try source.engine.apply(source.pills.addStock(StockEntry(productID: product.id, change: .count, units: 41, instant: source.clock.now)))
        try target.importing(source.export().encoded(), choices)
        #expect(try target.stock(product) == 41)
    }

    /// A dose that was deleted here on purpose is no gap. The package counts without it.
    @Test func aDoseDeletedHereDoesNotHoldTheStockBack() throws {
        let source = Workbench(now: at("2026-12-20", "08:00"))
        let product = try source.addProduct("Магній", stock: 30)
        source.clock.now = at("2026-12-20", "12:00")
        let recorder = DoseRecorder(reader: source.engine, clock: source.clock, zoneID: "Europe/Kyiv")
        try source.engine.apply(recorder.recordAsNeeded(product.id, units: 1, operationID: UUID()))
        let file = try source.export().encoded(), target = Workbench(now: source.clock.now)
        let stock = try #require(try target.preview(file).items.first { $0.id.kind == .stock })
        try target.importing(file, [stock.id: .keepMine])
        try target.remove(DoseEvent.self, #require(try target.doses().first).id)
        try target.importing(file)
        #expect(try target.stock(product) == 30)
        #expect(try target.doses().isEmpty)
    }

    // MARK: Reminders of this phone

    /// The other phone moved a schedule that rings here too. Taking the new time must not switch the alerts off.
    @Test func aScheduleThatRingsHereGoesOnRinging() throws {
        let (first, second, _) = try twoPhones()
        try first.moveSchedule(to: "10:00")
        let file = try first.export().encoded(), preview = try second.preview(file)
        let choices = Dictionary(uniqueKeysWithValues: preview.items.map { ($0.id, ImportChoice.takeImported) })
        #expect(!preview.startsReminders(choices, at: second.clock.now), "They ring already, so there is nothing to ask")
        try second.importing(file, choices)
        try second.refresh()
        #expect(try second.reminders().first?.fireDate == at("2026-12-21", "10:00"))
    }

    /// "Ранок" is one hour on a phone. Schedules from another phone follow the hour that is set here.
    @Test func partsOfTheDayFollowTheHoursOfThisPhone() throws {
        let source = Workbench(now: at("2026-12-18", "06:00"))
        try source.setHours(morning: "07:00", evening: "21:00")
        let product = try source.addProduct("Магній", stock: 30)
        let scheduleID = try source.addSchedule(product, [.morning, .evening])
        for date in ["2026-12-18", "2026-12-19"] {
            source.clock.now = at(date, "21:30")
            try source.refresh()
            try source.answer(.taken(), date, "07:00")
        }
        let file = try source.export().encoded(), expected = try source.adherence("2026-12-18", "2026-12-19")
        #expect(expected == AdherenceCounts(taken: 2, unlogged: 2))

        let target = Workbench(now: at("2026-12-20", "06:30"))
        try target.save(Preferences())
        let hours = try target.preview(file).changedHours(at: target.clock.now)
        #expect(hours.map { [$0.part.rawValue, $0.inFile.text, $0.here.text] } == [["morning", "07:00", "08:00"], ["evening", "21:00", "19:00"]])
        let before = try target.payloads()
        let receipt = try #require(try target.importing(file, reminding: true))
        try target.refresh()
        #expect(try target.occurrences("2026-12-19").map(\.time.text) == ["07:00", "21:00"], "What was planned stays as it was")
        #expect(try target.occurrences("2026-12-20").filter { $0.standing == .active }.map(\.time.text) == ["08:00", "19:00"])
        #expect(try target.reminders().first?.fireDate == at("2026-12-20", "08:00"))
        #expect(try target.adherence("2026-12-18", "2026-12-19") == expected && target.stock(product) == 28)
        #expect(try target.plan(scheduleID).slots.map(\.part) == [.morning, .evening])

        // The second time the file changes nothing, and nothing rings twice.
        #expect(try target.importing(file, reminding: true) == nil)
        #expect(try target.repeatedSlots().isEmpty && target.refresh() == nil)
        let planned = try #require(try target.engine.operations(limit: 1).first { $0.action == .planOccurrences })
        try target.engine.undo(planned.id)
        try target.engine.undo(receipt.operation.id)
        #expect(try target.payloads() == before)
    }

    /// The other phone doubles the dose of the evening from tomorrow on. That the evening has another hour here must not
    /// bring it forward.
    @Test func aChangeThatStartsTomorrowStillDoes() throws {
        let source = Workbench(now: at("2026-12-19", "06:00"))
        try source.setHours(morning: "07:00", evening: "21:00")
        let scheduleID = try source.addSchedule(source.addProduct("Магній"), [.evening])
        source.clock.now = at("2026-12-20", "10:00")
        var plan = try source.plan(scheduleID)
        plan.slots[0].units = 2
        try source.engine.apply(source.pills.editSchedule(scheduleID, to: plan, startingTomorrow: true).transaction)

        let target = Workbench(now: at("2026-12-20", "12:00"))
        try target.save(Preferences())
        try target.importing(source.export().encoded(), reminding: true)
        try target.refresh()
        func doses(_ iso: String) throws -> [String] {
            try target.occurrences(iso).filter { $0.standing == .active }.map { "\($0.time.text) × \($0.units)" }
        }
        #expect(try doses("2026-12-20") == ["21:00 × 1"] && doses("2026-12-21") == ["19:00 × 2"])
        #expect(try target.repeatedSlots().isEmpty)
    }

    /// The version that gives way tomorrow still rings tonight. Next to a schedule here that needs a decision, one for both.
    @Test func aVersionThatEndsTomorrowIsNotHistoryYet() throws {
        let source = Workbench(now: at("2026-12-19", "06:00")), target = Workbench(now: at("2026-12-20", "12:00"))
        let scheduleID = try source.addSchedule(source.addProduct("Магній"), [.evening])
        source.clock.now = at("2026-12-20", "10:00")
        var plan = try source.plan(scheduleID)
        plan.slots[0].units = 2
        try source.engine.apply(source.pills.editSchedule(scheduleID, to: plan, startingTomorrow: true).transaction)
        _ = try target.addSchedule(target.addProduct("Магній"), [.evening])
        let schedules = try target.preview(source.export().encoded()).items.filter { $0.id.kind == .schedule }
        #expect(schedules.map(\.status) == [.changesPlan])
        try target.importing(source.export().encoded())
        #expect(try target.engine.fetch(ScheduleRevision.self).count == 1, "Neither of the two comes in unasked")
    }

    /// Clock times from before the parts of the day stay what they are, on a phone with other hours too.
    @Test func aFileWithClockTimesOnlyIsStillRead() throws {
        let file = Data(EarlyArchive.text.utf8), archive = try DiaryArchive(reading: file)
        #expect(archive.problems.isEmpty && Set(archive.records.map(\.key.kind)).count == 15)
        #expect(try archive.records.decoded(Preferences.self).first?.value.reminders.evening == ReminderPreferences().evening)

        let target = Workbench(now: at("2026-12-20", "07:00"))
        try target.setHours(morning: "07:30", evening: "20:00")
        #expect(try target.preview(file).changedHours(at: target.clock.now).isEmpty)
        try target.importing(file, reminding: true)
        try target.refresh()
        let slots = try #require(try target.engine.fetch(ScheduleRevision.self).first).value.plan.slots
        #expect(slots.map(\.time.text) == ["08:00", "21:30"] && slots.allSatisfy { $0.part == nil })
        #expect(try target.adherence("2026-12-19", "2026-12-19") == AdherenceCounts(taken: 1, unlogged: 1))
        #expect(try target.stock(#require(try target.engine.fetch(MedicationProduct.self).first?.value)) == 29)
        #expect(try target.reminders().prefix(2).map(\.fireDate) == [at("2026-12-20", "08:00"), at("2026-12-20", "21:30")])
        #expect(try target.importing(file, reminding: true) == nil, "The same file again changes nothing")
    }

    /// The first start stores settings before anything can be imported, so by default these stay. The evening of the file
    /// then rings at the hour that the settings here show, and moving the morning later moves nothing else.
    @Test func importedPlansRingWhenTheSettingsSay() throws {
        let source = Workbench(now: at("2026-12-20", "06:00")), target = Workbench(now: at("2026-12-21", "06:00"))
        let scheduleID = try source.addSchedule(source.addProduct("Магній"), [.evening])
        try source.setHours(morning: "08:00", evening: "21:30")
        try target.save(Preferences())
        try target.importing(source.export().encoded(), reminding: true)
        try target.refresh()
        let evening = try #require(try target.engine.find(Preferences.self, Preferences.recordID)).value.reminders.evening
        #expect(try target.occurrences("2026-12-21").filter { $0.standing == .active }.map(\.time) == [evening])
        try target.setHours(morning: "07:00", evening: evening.text)
        try target.refresh()
        #expect(try target.plan(scheduleID).slots.map(\.time) == [evening])
    }

    /// Settings from the file bring its hours along, also for schedules that were here before.
    @Test func hoursTakenFromTheFileMoveTheSchedulesHere() throws {
        let source = Workbench(now: at("2026-12-20", "06:00")), target = Workbench(now: at("2026-12-20", "06:00"))
        try source.setHours(morning: "07:00", evening: "21:00")
        let mine = try target.addSchedule(target.addProduct("Магній"), [.morning])
        let theirs = try source.addSchedule(source.addProduct("Залізо"), [.evening])
        try target.save(Preferences())
        target.clock.now = at("2026-12-20", "12:00")

        let file = try source.export().encoded(), settings = RecordKey(.preferences, Preferences.recordID)
        #expect(try target.preview(file).changedHours(at: target.clock.now).map(\.part) == [.evening])
        #expect(try target.preview(file).changedHours([settings: .takeImported], at: target.clock.now).isEmpty)
        let receipt = try #require(try target.importing(file, [settings: .takeImported], reminding: true))
        try target.refresh()
        #expect(try target.plan(mine).slots.map(\.time.text) == ["07:00"] && target.plan(theirs).slots.map(\.time.text) == ["21:00"])
        #expect(try target.occurrences("2026-12-20").filter { $0.standing == .active }.map(\.time.text) == ["08:00", "21:00"], "Eight has passed")
        #expect(try target.occurrences("2026-12-21").filter { $0.standing == .active }.map(\.time.text) == ["07:00", "21:00"])
        #expect(try target.repeatedSlots().isEmpty)
        let changes = try #require(try target.engine.operation(receipt.operation.id))
        #expect(changes.touches.count { $0.key.kind == .schedule } == 3, "One undo takes the new version here back as well")
    }

    /// Parts of the day, the zone of the plan and the hours survive the way through a file.
    @Test func partsOfTheDayTravelWithTheDiary() throws {
        let source = Workbench(now: at("2026-12-20", "06:00"))
        try source.setHours(morning: "07:00", evening: "21:00")
        let product = try source.addProduct("Магній")
        _ = try source.addSchedule(product, [.morning, .evening])
        source.clock.now = at("2026-12-20", "09:00")
        let morning = try #require(try source.occurrences("2026-12-20").first)
        try source.engine.apply(#require(try source.recorder.record(.taken(), for: morning.id, at: at("2026-12-20", "07:00"), part: .morning)))
        let archive = try DiaryArchive(reading: source.export().encoded())
        #expect(archive.problems.isEmpty)
        let dose = try #require(try archive.records.decoded(DoseEvent.self).first?.value)
        #expect(dose.part == .morning && dose.planned?.part == .morning && dose.planned?.zoneID == "Europe/Kyiv")
        #expect(try archive.records.decoded(Occurrence.self).map(\.value.part) == [.morning])
        #expect(try archive.records.decoded(ScheduleRevision.self).first?.value.plan.slots.map(\.part) == [.morning, .evening])
        #expect(try archive.records.decoded(Preferences.self).first?.value.reminders.evening.text == "21:00")
        let target = Workbench(now: source.clock.now)
        try target.importing(archive.encoded(), reminding: true)
        #expect(try target.payloads().filter { $0.key.kind != .occurrence } == source.payloads().filter { $0.key.kind != .occurrence })
    }

    /// Eighteen recorded doses, one of them as needed, and three without an answer: twenty-one things to
    /// count, before the export and in the review of the import.
    @Test func aDoseAndItsPlanCountOnce() throws {
        let source = Workbench(now: at("2026-12-01", "06:00"))
        _ = try twentyDays(source)
        let archive = try source.export()
        func doses(_ keys: [RecordKey]) -> Int { keys.count { $0.kind == .dose || $0.kind == .occurrence } }
        #expect(doses(archive.records.map(\.key)) == 18 + 20)
        #expect(doses(archive.entries.map(\.key)) == 18 + 3)
        let preview = try Workbench(now: source.clock.now).preview(archive.encoded())
        #expect(preview.accepted().count == archive.entries.count)
    }

    @Test func onlyHistoryOfThePlanReachesTheFile() throws {
        let bench = Workbench(now: at("2026-12-20", "06:00"))
        let product = try bench.addProduct("Магній")
        let scheduleID = try bench.addSchedule(product, ["08:00", "12:00", "20:00"])
        bench.clock.now = at("2026-12-20", "08:30")
        try bench.answer(.taken(), "2026-12-20", "08:00")
        try bench.answer(.taken(), "2026-12-20", "20:00")
        bench.clock.now = at("2026-12-20", "13:00")
        let planned = try bench.engine.fetch(Occurrence.self).count
        #expect(planned > 100)

        let archive = try bench.export()
        let times = try archive.records.decoded(Occurrence.self).map(\.value.time.text)
        #expect(times == ["08:00", "12:00", "20:00"], "Taken, missed and taken early. Nothing that lies ahead")
        #expect(try DiaryArchive(reading: archive.encoded()).problems.isEmpty)

        // A closed version of the plan is not a missed dose.
        var plan = try bench.plan(scheduleID)
        plan.slots[1].time = LocalTime(text: "14:00")!
        try bench.engine.apply(bench.pills.editSchedule(scheduleID, to: plan).transaction)
        bench.clock.now = at("2026-12-21", "13:00")
        let later = try bench.export().records.decoded(Occurrence.self).map(\.value)
        #expect(later.map(\.time.text) == ["08:00", "12:00", "20:00", "08:00"])
        #expect(later.allSatisfy { $0.standing == .active })
    }

    /// A pending dose smuggled into a file would plan alerts nobody asked for.
    @Test func aFileCannotBringPendingDoses() throws {
        let source = Workbench(now: at("2026-12-20", "06:00"))
        let product = try source.addProduct("Магній")
        _ = try source.addSchedule(product, ["08:00"])
        let archive = try source.export()
        let pending = try #require(try source.engine.envelopes(of: .occurrence).first)
        let file = try TransferFile.adding(pending, to: archive)
        let read = try DiaryArchive(reading: file)
        #expect(read.problems.map(\.reason) == [.notAccepted] && read.problems[0].recordID == pending.key.id)
        #expect(read.records.map(\.key) == archive.records.map(\.key))
    }

    // MARK: Merging two phones

    /// One phone says taken, the other one skipped. It is one dose whichever answer is kept.
    @Test func oneSlotKeepsOneAnswer() throws {
        let (first, second, product) = try twoPhones()
        try second.answer(.skipped, "2026-12-21", "08:00")
        // Answered, taken back and answered again, which gives the last answer an identity of its own.
        try first.answer(.taken(), "2026-12-21", "08:00")
        try first.engine.apply(first.recorder.withdraw(#require(try first.doses().first).id))
        try first.answer(.taken(units: 2), "2026-12-21", "08:00")
        let imported = try #require(try first.doses().first), mine = try #require(try second.doses().first)
        #expect(imported.id != mine.id)

        let file = try first.export().encoded()
        let item = try #require(try second.preview(file).items.first { $0.id == imported.key })
        #expect(item.status == .conflict && item.mine?.key == mine.key)
        #expect(try second.importing(file) == nil)
        #expect(try second.adherence("2026-12-21", "2026-12-21") == AdherenceCounts(skipped: 1))

        let before = try second.payloads()
        let receipt = try #require(try second.importing(file, [imported.key: .takeImported]))
        #expect(try second.doses() == [imported])
        #expect(try second.adherence("2026-12-21", "2026-12-21") == AdherenceCounts(taken: 1))
        #expect(try second.stock(product) == 28)
        #expect(try second.recorder.record(.taken(), for: #require(imported.planned).occurrenceID) == nil, "It is answered")
        #expect(try second.importing(file) == nil)
        try second.engine.undo(receipt.operation.id)
        #expect(try second.payloads() == before)
    }

    /// The dose was taken by the old plan on one phone after the other one had moved the same slot, and maybe
    /// answered it there.
    @Test(arguments: [false, true]) func anAnswerToAnEarlierPlanReplacesTheSlotHere(isAnsweredHere: Bool) throws {
        let (first, second, _) = try twoPhones()
        try second.moveSchedule(to: "10:00")
        try first.answer(.taken(), "2026-12-21", "08:00")
        if isAnsweredHere { try second.answer(.taken(), "2026-12-21", "10:00") }

        let before = try second.payloads()
        let file = try first.export().encoded(), theirs = try #require(try first.doses().first)
        #expect(try second.preview(file).status(of: theirs.id) == (isAnsweredHere ? .conflict : .new))
        let receipt = try #require(try second.importing(file, [theirs.key: .takeImported]))
        #expect(try second.doses() == [theirs])
        #expect(try second.repeatedSlots().isEmpty)
        #expect(try second.occurrences("2026-12-21").filter { $0.standing == .active }.map(\.time.text) == ["08:00"])
        #expect(try second.refresh() == nil, "The planner agrees with what the import left behind")
        #expect(try second.adherence("2026-12-21", "2026-12-21") == AdherenceCounts(taken: 1))
        #expect(try second.occurrences("2026-12-22").filter { $0.standing == .active }.map(\.time.text) == ["10:00"])
        try second.engine.undo(receipt.operation.id)
        #expect(try second.payloads() == before)
    }

    /// Taking the imported answer back opens the slot again, at the time that applies here and with its alert.
    @Test func withdrawingAnImportedAnswerReopensThePlanHere() throws {
        let (first, second, _) = try twoPhones()
        try second.moveSchedule(to: "10:00")
        let reminders = try second.reminders()
        try second.answer(.taken(), "2026-12-21", "10:00")
        try first.answer(.taken(), "2026-12-21", "08:00")
        let theirs = try #require(try first.doses().first)
        try second.importing(first.export().encoded(), [theirs.key: .takeImported])
        #expect(try second.reminders().count == reminders.count - 1)

        try second.engine.apply(second.recorder.withdraw(theirs.id))
        try second.refresh()
        #expect(try second.occurrences("2026-12-21").filter(\.isOpen).map(\.time.text) == ["10:00"])
        #expect(try second.reminders() == reminders)
    }

    /// One phone missed the dose at 08:00, the other one had moved it and missed it at 10:00. One dose was missed.
    @Test func aDoseMissedOnBothPhonesIsMissedOnce() throws {
        let (first, second, _) = try twoPhones()
        try first.moveSchedule(to: "10:00")
        for bench in [first, second] {
            bench.clock.now = at("2026-12-22", "07:00")
            try bench.refresh()
        }
        let file = try first.export().encoded(), preview = try second.preview(file)
        let moved = try #require(preview.items.first { $0.status == .changesPlan })
        try second.importing(file, [moved.id: .takeImported])
        try second.refresh()
        #expect(try second.repeatedSlots().isEmpty)
        #expect(try second.adherence("2026-12-21", "2026-12-21") == AdherenceCounts(unlogged: 1))
        #expect(try second.occurrences("2026-12-22").filter(\.isOpen).map(\.time.text) == ["10:00"], "The new time applies now")
    }

    /// Two phones go their own way after one backup: doses answered, taken back and corrected, times moved, the
    /// schedule stopped. Whatever happened and whatever is chosen, a slot ends up with one planned dose and one answer.
    @Test func mergingNeverDoublesADose() throws {
        var replacedAnswers = 0, replacedPlans = 0
        for seed in 0..<24 {
            var generator = SeededGenerator(seed: seed)
            let (first, second, product) = try twoPhones()
            for bench in [first, second] {
                for _ in 0..<12 { try bench.liveAFewHours(with: product, using: &generator) }
            }
            let now = max(first.clock.now, second.clock.now)
            for bench in [first, second] {
                bench.clock.now = now
                try bench.refresh()
                #expect(try bench.hasOneAnswerPerSlot(), "Seed \(seed) starts with a broken plan")
            }

            let file = try first.export().encoded(), preview = try second.preview(file)
            var choices: [RecordKey: ImportChoice] = [:]
            for item in preview.items where item.status != .deletedHere {
                choices[item.id] = Int.random(in: 0..<4, using: &generator) == 0 ? .keepMine : .takeImported
            }
            let before = try second.payloads()
            guard let transaction = try preview.transaction(choices) else { continue }
            for change in preview.accepted(choices).flatMap(\.writes) {
                if case .remove = change { replacedAnswers += 1 }
                if case .update = change { replacedPlans += 1 }
            }
            try second.engine.apply(transaction)
            #expect(try second.hasOneAnswerPerSlot(), "Seed \(seed) after the import")
            let refreshed = try second.refresh()
            #expect(try second.hasOneAnswerPerSlot(), "Seed \(seed) after planning ahead")
            #expect(try second.refresh() == nil, "Seed \(seed)")

            if let refreshed { try second.engine.undo(refreshed.operation.id) }
            try second.engine.undo(transaction.operationID)
            #expect(try second.payloads() == before, "Seed \(seed)")
        }
        #expect(replacedAnswers > 5 && replacedPlans > 5, "The phones hardly disagreed: \(replacedAnswers), \(replacedPlans)")
    }

    /// The backup turns up after the tablets were set up again by hand on the new phone.
    @Test func aProductSetUpAgainIsNotRemindedAboutTwice() throws {
        let source = Workbench(now: at("2026-12-01", "06:00")), target = Workbench(now: at("2026-12-20", "06:00"))
        let (old, _) = try twentyDays(source)
        let again = try target.addProduct("  вітамін  D ")
        _ = try target.addSchedule(again, ["08:00"])
        target.clock.now = at("2026-12-20", "09:20")
        try target.answer(.taken(), "2026-12-20", "08:00")
        let other = try target.addProduct("Вітамін D3")

        let file = try source.export().encoded()
        let preview = try target.preview(file)
        #expect(preview.items.first { $0.id == old.key }?.mine?.key == again.key)
        #expect(preview.items.filter { $0.id.kind == .schedule }.map(\.status) == [.changesPlan])
        #expect(preview.items.filter { $0.id.kind == .dose && $0.status == .possibleDuplicate }.count == 1, "Today's tablet")
        // By default everything of that product stays out, not only the product itself.
        let reminders = try target.reminders()
        #expect(try preview.transaction() == nil)

        // The history can come along without a second set of alerts.
        try target.importing(file, [old.key: .takeImported])
        try target.refresh()
        #expect(try target.reminders() == reminders)
        #expect(try target.doses().count { $0.productID == old.id } == 17)
        #expect(try target.engine.fetch(MedicationProduct.self).count == 3 && other.id != old.id)
        // Two sets only when asked for.
        let schedule = try #require(preview.items.first { $0.id.kind == .schedule })
        try target.importing(file, [schedule.id: .takeImported], reminding: true)
        try target.refresh()
        #expect(try target.reminders().count > reminders.count)
    }

    /// "In the morning" is written down at the usual hour, which can be a few hours off. Two exact times can not.
    @Test func aDoseNotedByPartOfTheDayMeetsItsExactTwin() throws {
        func status(_ mine: (String, DosePart?), _ theirs: (String, DosePart?)) throws -> ImportPreview.Status? {
            let source = Workbench(now: at("2026-12-20", "06:00")), target = Workbench(now: at("2026-12-20", "06:00"))
            for (bench, dose) in [(source, theirs), (target, mine)] {
                let product = try bench.addProduct("Магній")
                bench.clock.now = at("2026-12-20", "23:00")
                try bench.engine.apply(bench.recorder.recordAsNeeded(
                    product.id, units: 1, at: at("2026-12-20", dose.0), part: dose.1, operationID: UUID()
                ))
            }
            return try target.preview(source.export().encoded()).status(of: #require(try source.doses().first).id)
        }
        #expect(try status(("08:00", .morning), ("10:40", nil)) == .possibleDuplicate)
        #expect(try status(("10:40", nil), ("08:00", .morning)) == .possibleDuplicate)
        #expect(try status(("08:00", nil), ("10:40", nil)) == .new)
        #expect(try status(("08:00", .morning), ("13:10", nil)) == .new)
        // Two hours apart on one phone, and still two different parts of the day.
        #expect(try status(("11:00", .morning), ("13:00", .midday)) == .new)
        #expect(try status(("07:00", .morning), ("11:00", .morning)) == .possibleDuplicate)
    }

    @Test func lookAlikeProductsShareNameAndStrengthOrTheirAppleMedication() throws {
        func status(_ mine: MedicationProduct, _ theirs: MedicationProduct) throws -> ImportPreview.Status? {
            let source = Workbench(), target = Workbench()
            try source.save(theirs)
            try target.save(mine)
            return try target.preview(source.export([.medication]).encoded()).status(of: theirs.id)
        }
        func product(_ name: String, _ milligrams: Rational? = nil, _ others: Rational..., apple: String? = nil) -> MedicationProduct {
            let strength = milligrams.map { ProductStrength($0, others: others, "mg") }
            let label = ProductLabel(category: .medication, name: name, strength: strength, unit: .tablet)
            return MedicationProduct(label: label, healthLink: apple.map { AppleHealthLink(medicationID: $0) })
        }
        #expect(try status(product("Магній B6", 50), product("магн\u{69}й  b6", 50)) == .possibleDuplicate, "With a Latin i")
        #expect(try status(product("Магній", 50), product("Магній")) == .possibleDuplicate)
        #expect(try status(product("Магній", 50), product("Магній", 100)) == .new, "Another strength is another product")
        #expect(try status(product("Магній"), product("Залізо")) == .new)
        #expect(try status(product("Препарат", 875, 125), product("Препарат", 875)) == .possibleDuplicate, "Older files know the first number only")
        #expect(try status(product("Препарат", 875, 125), product("Препарат", 875, "62.5")) == .new)
        #expect(try status(product("Магній", apple: "m1"), product("Magnesium", 50, apple: "m1")) == .possibleDuplicate)
        #expect(try status(product("Магній", apple: "m1"), product("Magnesium", apple: "m2")) == .new)
    }

    @Test func aStoppedScheduleStaysStopped() throws {
        let bench = Workbench(now: at("2026-12-20", "06:00"))
        let product = try bench.addProduct("Антибіотик")
        let scheduleID = try bench.addSchedule(product, ["08:00"])
        let file = try bench.export().encoded()
        bench.clock.now = at("2026-12-20", "09:00")
        try bench.engine.apply(bench.pills.stopSchedule(scheduleID))
        #expect(try bench.importing(file) == nil)
        try bench.refresh()
        #expect(try bench.reminders().isEmpty)

        // A phone that never had this version is asked as well.
        let other = Workbench(now: at("2026-12-20", "06:30"))
        try other.importing(file)
        other.clock.now = at("2026-12-20", "10:00")
        try other.engine.apply(other.pills.stopSchedule(scheduleID))
        bench.clock.now = at("2026-12-21", "10:00")
        try bench.engine.apply(bench.pills.editSchedule(scheduleID, to: bench.plan(scheduleID)).transaction)
        let restarted = ScheduleRevision.id(scheduleID: scheduleID, revision: 2)
        #expect(try other.preview(bench.export().encoded()).status(of: restarted) == .changesPlan)
    }

    /// The plan changed twice on the other phone. Its second version has ended, and without the third it would end the
    /// schedule that rings here. So the three are one question, and nobody touched it.
    @Test func anImportNeverEndsTheScheduleHereByItself() throws {
        let (first, second, _) = try twoPhones()
        try first.moveSchedule(to: "10:00")
        first.clock.now = at("2026-12-21", "07:30")
        try first.moveSchedule(to: "11:00")
        second.clock.now = at("2026-12-21", "07:40")
        let file = try first.export().encoded(), alerts = try second.reminders()
        #expect(alerts.count > 30)
        let schedules = try second.preview(file).items.filter { $0.id.kind == .schedule }
        #expect(schedules.map(\.status) == [.changesPlan])
        try second.importing(file, reminding: true)
        try second.refresh()
        #expect(try second.reminders() == alerts)

        // Taken from the file it is the plan of the other phone, with everything that led to it.
        try second.importing(file, [schedules[0].id: .takeImported], reminding: true)
        try second.refresh()
        #expect(try second.engine.fetch(ScheduleRevision.self).map(\.value.revision).sorted() == [1, 2, 3])
        #expect(try second.reminders().first?.fireDate == at("2026-12-21", "11:00"))
        #expect(try second.reminders().map(\.fireDate) == first.reminders().map(\.fireDate))
    }

    /// Whatever the two phones did to the schedule, an import that nobody touched leaves the plan that runs here alone.
    @Test func anUntouchedImportKeepsThePlanHere() throws {
        var differing = 0
        for seed in 0..<40 {
            var generator = SeededGenerator(seed: seed)
            let (first, second, product) = try twoPhones()
            for bench in [first, second] {
                for _ in 0..<10 { try bench.liveAFewHours(with: product, using: &generator) }
            }
            second.clock.now = max(first.clock.now, second.clock.now)
            func running() throws -> [ScheduleRevision] {
                ScheduleRevision.running(in: try second.engine.fetch(ScheduleRevision.self).map(\.value), at: second.clock.now)
            }
            let before = try running(), file = try first.export().encoded()
            if try second.preview(file).statuses[.changesPlan] != nil { differing += 1 }
            try second.importing(file, reminding: seed.isMultiple(of: 2))
            #expect(try running() == before, "Seed \(seed)")
        }
        #expect(differing > 10, "The phones hardly disagreed: \(differing)")
    }

    /// On the other phone it was changed and stopped, perhaps because this one reminds now.
    @Test func aScheduleStoppedElsewhereGoesOnHere() throws {
        for isChangedFirst in [false, true] {
            let (first, second, _) = try twoPhones()
            let scheduleID = try #require(try first.engine.fetch(ScheduleRevision.self).first).value.scheduleID
            if isChangedFirst { try first.moveSchedule(to: "10:00") }
            first.clock.now = at("2026-12-21", "07:30")
            try first.engine.apply(first.pills.stopSchedule(scheduleID))
            second.clock.now = at("2026-12-21", "07:40")
            let file = try first.export().encoded(), alerts = try second.reminders()
            let schedules = try second.preview(file).items.filter { $0.id.kind == .schedule }
            #expect(schedules.map(\.status) == [isChangedFirst ? .changesPlan : .conflict])
            try second.importing(file, reminding: true)
            try second.refresh()
            #expect(try second.reminders() == alerts)
            // Whoever picks the version of the file stops it here too.
            try second.importing(file, [schedules[0].id: .takeImported], reminding: true)
            try second.refresh()
            #expect(try second.reminders().isEmpty)
        }
    }

    /// The other phone replaced the schedule by a new one. Next to the old one, which still rings here, the new one would
    /// remind about the same tablet twice.
    @Test func aReplacementDoesNotRingNextToTheOneItReplaced() throws {
        let (first, second, product) = try twoPhones()
        try first.engine.apply(first.pills.stopSchedule(#require(try first.engine.fetch(ScheduleRevision.self).first).value.scheduleID))
        let next = try first.addSchedule(product, ["10:00"])
        let file = try first.export().encoded(), alerts = try second.reminders()
        #expect(try second.preview(file).status(of: ScheduleRevision.id(scheduleID: next, revision: 1)) == .changesPlan)
        try second.importing(file, reminding: true)
        try second.refresh()
        #expect(try second.reminders() == alerts)
    }

    /// Taking an import back deletes its schedules. A later version of one is no reason to bring it back unasked.
    @Test func aNewerVersionDoesNotReviveADeletedSchedule() throws {
        let first = Workbench(now: at("2026-12-21", "06:00")), second = Workbench(now: at("2026-12-21", "06:00"))
        _ = try first.addSchedule(first.addProduct("Магній"), ["08:00"])
        let receipt = try #require(try second.importing(first.export().encoded(), reminding: true))
        try second.engine.undo(receipt.operation.id)
        for bench in [first, second] { bench.clock.now = at("2026-12-21", "07:00") }
        try first.moveSchedule(to: "10:00")
        let file = try first.export().encoded(), schedules = try second.preview(file).items.filter { $0.id.kind == .schedule }
        #expect(schedules.map(\.status) == [.deletedHere])
        #expect(try second.importing(file, reminding: true) == nil)
        let everything = Dictionary(uniqueKeysWithValues: try second.preview(file).items.map { ($0.id, ImportChoice.takeImported) })
        try second.importing(file, everything, reminding: true)
        try second.refresh()
        #expect(try second.reminders().map(\.fireDate) == first.reminders().map(\.fireDate))
    }

    /// A schedule that was stopped or has run out cannot remind any more, so it arrives without a question.
    @Test func historyOfAScheduleNeedsNoQuestion() throws {
        let (first, second, product) = try twoPhones()
        let stopped = try first.addSchedule(product, ["07:00"])
        let finished = try first.addSchedule(product, ["12:00"], through: "2026-12-21")
        let running = try first.addSchedule(product, ["22:00"])
        first.clock.now = at("2026-12-22", "07:30")
        try first.engine.apply(first.pills.stopSchedule(stopped))
        let file = try first.export().encoded()
        func status(of scheduleID: UUID) throws -> ImportPreview.Status? {
            try second.preview(file).status(of: ScheduleRevision.id(scheduleID: scheduleID, revision: 1))
        }
        for schedule in [stopped, finished, running] {
            #expect(try status(of: schedule) == .new, "The one running here is in the file too, so these are additions")
        }
        // This one was set up here by hand. The file knows nothing about it, so both could remind for one dose.
        _ = try second.addSchedule(product, ["22:30"])
        #expect(try status(of: running) == .changesPlan)
        #expect(try status(of: stopped) == .new)
        #expect(try status(of: finished) == .new)
    }

    // MARK: Checks

    @Test func impossibleMedicationIsRefused() throws {
        func field<R: PlausibilityChecked>(_ record: R) -> String? { record.impossibleField }
        let product = MedicationProduct(label: ProductLabel(category: .supplement, name: "D3", unit: .drop))
        #expect(field(product) == nil)
        var negative = product
        negative.label.panel = IngredientPanel(servingUnits: 1, lines: [IngredientLine(.vitaminD, StatedAmount(-25, .ug))])
        #expect(field(negative) == "label")

        func schedule(_ plan: SchedulePlan, until end: Date? = nil) -> ScheduleRevision {
            ScheduleRevision(scheduleID: UUID(), revision: 1, productID: product.id, effectiveFrom: at("2026-12-01", "08:00"),
                             effectiveUntil: end, plan: plan)
        }
        let slot = DoseSlot(time: LocalTime(text: "08:00")!, units: 1)
        let good = SchedulePlan(recurrence: .daily, slots: [slot], firstDay: day("2026-12-01"), zone: .followLocal)
        #expect(field(schedule(good)) == nil)
        #expect(field(schedule(good, until: .distantFuture)) == "effectiveUntil")
        for edit in [
            { $0.slots = [] }, { $0.slots[0].units = -1 }, { $0.zone = .fixed("Mars/Base") },
            { $0.recurrence = .everyDays(0, anchor: day("2026-12-01")) }, { $0.recurrence = .everyHours(8) },
            { $0.recurrence = .everyDays(2, anchor: day("0001-01-01")) }, { $0.lastDay = day("9999-12-31") },
        ] as [(inout SchedulePlan) -> Void] {
            var plan = good
            edit(&plan)
            #expect(field(schedule(plan)) == "plan")
        }
        #expect(field(StockEntry(productID: product.id, change: .refill, units: -3, instant: at("2026-12-01", "08:00"))) == "units")

        let bench = Workbench(now: at("2026-12-20", "06:00"))
        let tablets = try bench.addProduct("Магній")
        _ = try bench.addSchedule(tablets, ["08:00"])
        var occurrence = try #require(try bench.occurrences("2026-12-20").first)
        try bench.answer(.taken(), "2026-12-20", "08:00")
        var dose = try #require(try bench.doses().first)
        #expect(field(occurrence) == nil && field(dose) == nil)
        occurrence.snoozedUntil = .distantFuture
        #expect(field(occurrence) == "snoozedUntil")
        dose.units = -1
        #expect(field(dose) == "units")
    }

    @Test(arguments: 0..<8) func randomPlansRoundTrip(seed: Int) throws {
        var generator = SeededGenerator(seed: seed)
        let source = Workbench(now: at("2026-12-01", "05:00"))
        var products: [MedicationProduct] = []
        for number in 0..<Int.random(in: 1...3, using: &generator) {
            let product = try source.addProduct("Препарат \(number)", stock: Rational(Int.random(in: 10...90, using: &generator), 2))
            let times = ["06:30", "08:00", "13:15", "21:45"].filter { _ in Bool.random(using: &generator) }
            if !times.isEmpty { _ = try source.addSchedule(product, times) }
            products.append(product)
        }
        for offset in 0..<Int.random(in: 3...12, using: &generator) {
            source.clock.now = kyiv.instant(on: day("2026-12-01").adding(days: offset), at: LocalTime(text: "22:00")!)
            try source.refresh()
            for occurrence in try source.occurrences(day("2026-12-01").adding(days: offset).iso) {
                let answer: DoseAnswer? = [nil, .skipped, .unknown, .taken(), .taken(units: Rational(1, 3))].randomElement(using: &generator)!
                if let answer { try source.engine.apply(#require(try source.recorder.record(answer, for: occurrence.id))) }
            }
        }
        let target = Workbench(now: source.clock.now)
        let file = try source.export().encoded()
        try target.importing(file, reminding: true)
        try target.refresh()
        #expect(try target.adherence("2026-12-01", "2026-12-20") == source.adherence("2026-12-01", "2026-12-20"))
        #expect(try target.reminders() == source.reminders())
        for product in products { #expect(try target.stock(product) == source.stock(product)) }
        let original = try source.payloads()
        #expect(try target.payloads().allSatisfy { original[$0.key] == $0.value }, "Also the doses planned again")
        #expect(try target.importing(file) == nil)
    }

    /// Two phones that both restored the same backup this morning. Both remind.
    private func twoPhones() throws -> (first: Workbench, second: Workbench, product: MedicationProduct) {
        let first = Workbench(now: at("2026-12-21", "06:00")), second = Workbench(now: at("2026-12-21", "06:00"))
        let product = try first.addProduct("Магній", stock: 30)
        _ = try first.addSchedule(product, ["08:00"])
        try second.importing(first.export().encoded(), reminding: true)
        try second.refresh()
        for bench in [first, second] { bench.clock.now = at("2026-12-21", "07:00") }
        return (first, second, product)
    }
}

/// Files that this app would not write.
private enum TransferFile {
    static func adding(_ record: RecordEnvelope, to archive: DiaryArchive) throws -> Data {
        let text = try JSONText(archive.encoded())
        let (header, list) = try #require(text.split(text.root, at: "records"))
        let extra = JSONText.merged(
            try ArchiveCoding.encoder().encode(ArchiveCoding.Record(record)), JSONText.object("payload", record.payload)
        )
        let records = try #require(text.elements(list)).map(text.compact) + [extra]
        let checksum = SHA256Digest.hexString(Data(records.joined(separator: Data("\n".utf8))))
        let signed = String(decoding: header, as: UTF8.self).replacingOccurrences(of: archive.checksum, with: checksum)
        return JSONText.merged(Data(signed.utf8), JSONText.object("records", JSONText.array(records)))
    }
}

extension Workbench {
    fileprivate var pills: MedicationEditor { MedicationEditor(reader: engine, clock: clock, deviceZone: calendar.zone) }
    fileprivate var recorder: DoseRecorder { DoseRecorder(reader: engine, clock: clock, zoneID: calendar.zoneID) }

    fileprivate func addProduct(_ name: String, stock: Rational? = nil) throws -> MedicationProduct {
        let product = MedicationProduct(label: ProductLabel(category: .supplement, name: name, unit: .tablet),
                                        stock: stock.map { _ in StockTracking() })
        try engine.apply(pills.save(product))
        if let stock {
            try engine.apply(pills.addStock(StockEntry(productID: product.id, change: .count, units: stock, instant: clock.now)))
        }
        return product
    }

    fileprivate func addSchedule(_ product: MedicationProduct, _ times: [String], through last: String? = nil) throws -> UUID {
        try addSchedule(product, times.map { DoseSlot(time: LocalTime(text: $0)!, units: 1) }, through: last)
    }

    fileprivate func addSchedule(_ product: MedicationProduct, _ parts: [DosePart]) throws -> UUID {
        let hours = try engine.find(Preferences.self, Preferences.recordID)?.value.reminders ?? ReminderPreferences()
        return try addSchedule(product, parts.map { DoseSlot($0, units: 1, hours: hours) })
    }

    private func addSchedule(_ product: MedicationProduct, _ slots: [DoseSlot], through last: String? = nil) throws -> UUID {
        let id = UUID()
        let plan = SchedulePlan(
            recurrence: .daily, slots: slots, firstDay: calendar.localDate(of: clock.now), lastDay: last.map(day), zone: .fixed(calendar.zoneID)
        )
        try engine.apply(pills.addSchedule(plan, productID: product.id, scheduleID: id).transaction)
        return id
    }

    fileprivate func setHours(morning: String, evening: String) throws {
        try engine.apply(pills.changeHours {
            $0.morning = LocalTime(text: morning)!
            $0.evening = LocalTime(text: evening)!
        })
    }

    /// Moves the first dose of the only schedule.
    fileprivate func moveSchedule(to time: String) throws {
        let scheduleID = try #require(try engine.fetch(ScheduleRevision.self).first).value.scheduleID
        var plan = try plan(scheduleID)
        plan.slots[0].time = LocalTime(text: time)!
        try engine.apply(pills.editSchedule(scheduleID, to: plan).transaction)
    }

    fileprivate func plan(_ scheduleID: UUID) throws -> SchedulePlan {
        try #require(try engine.fetch(ScheduleRevision.self, RecordQuery(linkedTo: scheduleID)).map(\.value)
            .max { $0.revision < $1.revision }).plan
    }

    @discardableResult
    fileprivate func refresh() throws -> TransactionReceipt? {
        try OccurrencePlanner(reader: engine, clock: clock, deviceZone: calendar.zone).refresh().map { try engine.apply($0) }
    }

    fileprivate func reminders() throws -> [ReminderRequest] {
        try ReminderPlanner(reader: engine, clock: clock, deviceZone: calendar.zone, preferences: Preferences()).plan().requests
    }

    fileprivate func occurrences(_ iso: String) throws -> [Occurrence] {
        try engine.fetch(Occurrence.self, RecordQuery(days: DayRange(day: day(iso)))).map(\.value).sorted { $0.instant < $1.instant }
    }

    fileprivate func answer(_ answer: DoseAnswer, _ iso: String, _ time: String) throws {
        let occurrence = try #require(try occurrences(iso).first { $0.time.text == time && $0.isOpen })
        try engine.apply(#require(try recorder.record(answer, for: occurrence.id)))
    }

    fileprivate func doses() throws -> [DoseEvent] { try engine.fetch(DoseEvent.self).map(\.value) }

    fileprivate func adherence(_ first: String, _ last: String) throws -> AdherenceCounts {
        let range = DayRange(start: day(first), end: day(last).adding(days: 1))
        let ledger = try DoseLedger.load(range, calendar: calendar, from: engine)
        return AdherenceReport(ledger: ledger, range: range, cutoff: calendar.interval(of: range).upperBound, calendar: calendar).combined
    }

    fileprivate func stock(_ product: MedicationProduct) throws -> Rational? {
        StockLevel(product: product, entries: try engine.fetch(StockEntry.self).map(\.value), doses: try doses())?.units
    }

    /// One random thing a person could do. What the app would refuse changes nothing.
    fileprivate func liveAFewHours(with product: MedicationProduct, using generator: inout SeededGenerator) throws {
        clock.now += Double(Int.random(in: 1...9, using: &generator)) * 3600
        try refresh()
        let near = try engine.fetch(Occurrence.self).map(\.value)
            .filter { $0.isOpen && abs($0.instant.timeIntervalSince(clock.now)) < 36 * 3600 }.sorted { $0.instant < $1.instant }
        let doses = try doses().sorted { $0.instant < $1.instant }
        let schedules = try engine.fetch(ScheduleRevision.self).map(\.value).sorted { $0.effectiveFrom < $1.effectiveFrom }
        let change: DiaryTransaction?
        switch Int.random(in: 0..<10, using: &generator) {
        case 0...4:
            let answer = [DoseAnswer.taken(), .taken(units: Rational(1, 2)), .skipped, .unknown].randomElement(using: &generator)!
            change = near.randomElement(using: &generator).flatMap { try? recorder.record(answer, for: $0.id) }
        case 5: change = doses.randomElement(using: &generator).flatMap { try? recorder.withdraw($0.id) }
        case 6: change = doses.randomElement(using: &generator).flatMap { try? recorder.correct($0.id, to: .taken(units: 2)) }
        case 7: change = try recorder.recordAsNeeded(product.id, units: 1, operationID: UUID())
        case 8:
            change = schedules.last.flatMap { latest in
                var plan = latest.plan
                plan.slots[0].time = LocalTime(hour: Int.random(in: 6...22, using: &generator), minute: 0)!
                return try? pills.editSchedule(latest.scheduleID, to: plan).transaction
            }
        default: change = Bool.random(using: &generator) ? nil : schedules.last.flatMap { try? pills.stopSchedule($0.scheduleID) }
        }
        if let change { try engine.apply(change) }
    }

    /// Every planned dose in force has a slot of its own, and every answer belongs to the one it was given for.
    fileprivate func hasOneAnswerPerSlot() throws -> Bool {
        let occurrences = Dictionary(uniqueKeysWithValues: try engine.fetch(Occurrence.self).map { ($0.id, $0.value) })
        let planned = try doses().compactMap { dose in dose.planned.map { (dose.id, $0) } }
        return try repeatedSlots().isEmpty && Set(planned.map(\.1.slot)).count == planned.count && planned.allSatisfy { id, plan in
            occurrences[plan.occurrenceID].map { $0.standing == .active && $0.doseID == id } ?? false
        }
    }

    /// Slots with more than one dose in force. There must never be any.
    fileprivate func repeatedSlots() throws -> [DoseSlotKey] {
        Dictionary(grouping: try engine.fetch(Occurrence.self).map(\.value).filter { $0.standing == .active }, by: \.slot)
            .filter { $0.value.count > 1 }.map(\.key)
    }
}
