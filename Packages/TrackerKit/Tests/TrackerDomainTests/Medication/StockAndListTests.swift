import Foundation
import Testing
@testable import TrackerDomain

@Suite struct StockTests {
    private func level(_ bench: PillBench, _ product: MedicationProduct) throws -> StockLevel? {
        StockLevel(product: product, entries: try bench.engine.fetch(StockEntry.self).map(\.value), doses: try bench.events())
    }

    private func add(_ bench: PillBench, _ product: MedicationProduct, _ change: StockEntry.Change, _ units: Rational) throws {
        try bench.apply(try bench.editor.addStock(
            StockEntry(productID: product.id, change: change, units: units, instant: bench.clock.now)
        ))
    }

    @Test func onlyConfirmedDosesSinceTheLatestCountAreSubtracted() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product(stock: 10, threshold: 7), other = try bench.product("Інший", stock: 100)
        _ = try bench.schedule(bench.plan(["08:00", "20:00"], units: 2), for: product)
        _ = try bench.schedule(bench.plan(["08:00"], units: 5), for: other)
        bench.go("2026-12-21", "20:30")
        let doses = try bench.doses("2026-12-21").filter { $0.productID == product.id }
        #expect(try level(bench, product)?.units == 10, "An unlogged dose is unknown and stays in the package")
        try bench.apply(try bench.recorder.record(.taken(), for: doses[0].id, at: at("2026-12-21", "08:00")))
        #expect(try level(bench, product)?.units == 8)
        #expect(try level(bench, product)?.needsRefill == false)
        try bench.apply(try bench.recorder.record(.taken(units: 1), for: doses[1].id))
        #expect(try level(bench, product)?.units == 7)
        #expect(try level(bench, product)?.needsRefill == true, "At the threshold counts as low")
        #expect(try level(bench, other)?.units == 100)

        bench.go("2026-12-21", "21:00")
        try add(bench, product, .refill, 30)
        try add(bench, product, .adjustment, -2)
        #expect(try level(bench, product)?.units == 35)
        // A new count starts over. A dose remembered later but taken before the count changes nothing.
        bench.go("2026-12-21", "21:05")
        try add(bench, product, .count, 33)
        try bench.apply(try bench.recorder.recordAsNeeded(
            product.id, units: 4, at: at("2026-12-21", "12:00"), operationID: UUID()
        ))
        #expect(try level(bench, product)?.units == 33)
        bench.go("2026-12-21", "22:00")
        try bench.apply(try bench.recorder.recordAsNeeded(product.id, units: 34, operationID: UUID()))
        #expect(try level(bench, product)?.needsRecount == true)
    }

    @Test func withoutACountThereIsNoStock() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let untracked = try bench.product()
        #expect(try level(bench, untracked) == nil)
        var tracked = untracked
        tracked.stock = StockTracking(refillThreshold: 5)
        try bench.apply(try bench.editor.save(tracked))
        try add(bench, tracked, .refill, 30)
        #expect(try level(bench, tracked) == nil, "A refill does not say what was in the package before")
        try add(bench, tracked, .count, 0)
        #expect(try level(bench, tracked)?.units == 30, "Entries of the same moment follow the count")
        for (change, units) in [(StockEntry.Change.count, Rational(-1)), (.refill, 0), (.adjustment, 0)] {
            #expect(throws: MedicationError.invalidStock(change)) { try add(bench, tracked, change, units) }
        }
    }

    @Test func daysLeftFollowTheSchedule() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product(stock: 7)
        func outlook() throws -> StockOutlook? {
            try level(bench, product)?.outlook(
                for: product.id, schedules: try bench.engine.fetch(ScheduleRevision.self).map(\.value),
                occurrences: try bench.engine.fetch(Occurrence.self).map(\.value), now: bench.clock.now, deviceZone: bench.zone
            )
        }
        #expect(try outlook() == .unknown, "No schedule, nothing to calculate with")
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"]), for: product)
        // 7 tablets, two a day: the second dose on the 24th is the first one not covered.
        #expect(try outlook() == .lasts(days: 3, runsOut: day("2026-12-24")))
        // A dose taken today is gone from the package and from the plan. The answer stays the same.
        bench.go("2026-12-21", "08:00")
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "08:00").id))
        #expect(try outlook() == .lasts(days: 3, runsOut: day("2026-12-24")))
        // Skipping it instead leaves one more.
        try bench.apply(try bench.recorder.correct(try #require(try bench.events().first).id, to: .skipped))
        #expect(try outlook() == .lasts(days: 4, runsOut: day("2026-12-25")))

        bench.go("2026-12-21", "21:00")
        let pause = try #require(try bench.apply(try bench.editor.pauseSchedule(scheduleID, until: at("2026-12-26", "00:00"))))
        // Tonight's dose is still unanswered, then nothing until the 26th.
        #expect(try outlook() == .lasts(days: 8, runsOut: day("2026-12-29")))
        try bench.engine.undo(pause.operation.id)
        try bench.apply(try bench.editor.pauseSchedule(scheduleID))
        #expect(try outlook() == .unknown)
        try bench.apply(try bench.editor.resumeSchedule(scheduleID))

        var plan = try bench.currentPlan(scheduleID)
        plan.lastDay = day("2026-12-22")
        try bench.apply(try bench.editor.editSchedule(scheduleID, to: plan).transaction)
        #expect(try outlook() == .outlastsSchedule)
        let asNeeded = try bench.schedule(bench.plan([], .asNeeded), for: product)
        #expect(try outlook() == .unknown, "Extra use cannot be predicted")
        try bench.apply(try bench.editor.stopSchedule(asNeeded))
        #expect(try outlook() == .outlastsSchedule)
    }

    /// The last day of the old plan still takes its doses from the package.
    @Test func daysLeftCountTodayWhenTheNewPlanWaitsForTomorrow() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product(stock: 3)
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"]), for: product)
        var plan = try bench.currentPlan(scheduleID)
        plan.slots.removeLast()
        try bench.apply(try bench.editor.editSchedule(scheduleID, to: plan, startingTomorrow: true).transaction)
        let outlook = try level(bench, product)?.outlook(
            for: product.id, schedules: try bench.engine.fetch(ScheduleRevision.self).map(\.value),
            occurrences: try bench.engine.fetch(Occurrence.self).map(\.value), now: bench.clock.now, deviceZone: bench.zone
        )
        // Two today, one tomorrow, none left for the 23rd.
        #expect(outlook == .lasts(days: 2, runsOut: day("2026-12-23")))
    }
}

@Suite struct DueListTests {
    private func list(_ bench: PillBench, _ iso: String) throws -> DueList {
        DueList(
            day: day(iso), ledger: try bench.ledger("2026-12-19", "2026-12-24"),
            products: try bench.engine.fetch(MedicationProduct.self).map(\.value), now: bench.clock.now,
            calendar: bench.calendar, preferences: ReminderPreferences()
        )
    }

    @Test func everyStateFollowsTheClockAndTheAnswers() throws {
        let bench = PillBench("2026-12-21", "05:00")
        let product = try bench.product(), paused = try bench.product("На паузі")
        _ = try bench.schedule(bench.plan(["06:00", "07:00", "08:00", "09:00", "10:00", "11:00", "23:55"], units: 2), for: product)
        let pausedID = try bench.schedule(bench.plan(["12:00"]), for: paused)
        try bench.apply(try bench.editor.pauseSchedule(pausedID))
        bench.go("2026-12-21", "10:30")
        let doses = try bench.doses("2026-12-21")
        try bench.apply(try bench.recorder.record(.taken(), for: doses[0].id))
        try bench.apply(try bench.recorder.record(.taken(units: 1), for: doses[1].id))
        try bench.apply(try bench.recorder.record(.skipped, for: doses[2].id))
        #expect(try list(bench, "2026-12-21").items.map(\.state)
            == [.taken, .partial, .skipped, .overdue, .due, .later, .paused, .later])
        #expect(try list(bench, "2026-12-21").next?.entry.occurrence.time.text == "09:00")
        #expect(try list(bench, "2026-12-22").items.first?.state == .later)
        #expect(try list(bench, "2026-12-21").needsReview.isEmpty)

        // Just after midnight the 23:55 dose is still due and shown with the new day.
        bench.go("2026-12-22", "00:05")
        let night = try list(bench, "2026-12-22")
        #expect(night.items.first?.state == .due && night.items.first?.entry.occurrence.slot.date == day("2026-12-21"))
        #expect(night.next?.id == night.items.first?.id)
        #expect(night.needsReview.map(\.entry.occurrence.time.text) == ["09:00", "10:00", "11:00"])

        // An hour later it is unlogged, never "skipped".
        bench.go("2026-12-22", "01:00")
        #expect(try list(bench, "2026-12-22").items.first?.entry.occurrence.slot.date == day("2026-12-22"))
        #expect(try list(bench, "2026-12-22").needsReview.count == 4)
        #expect(try list(bench, "2026-12-21").items.last?.state == .unlogged)
        #expect(try bench.adherence("2026-12-21").combined
            == AdherenceCounts(taken: 1, partial: 1, skipped: 1, unlogged: 4))

        // Closing one as unknown ends the question and changes no count.
        try bench.apply(try bench.recorder.record(.unknown, for: doses[3].id))
        #expect(try list(bench, "2026-12-22").needsReview.count == 3)
        #expect(try bench.adherence("2026-12-21").combined.unlogged == 4)
        #expect(try bench.ledger("2026-12-21", "2026-12-21").unanswered(
            on: DayRange(day: day("2026-12-21")), by: bench.clock.now
        ).count == 4)
    }

    /// Whoever looks whether the tap worked has to find the row, whatever day the dose was planned for.
    @Test func whatIsRecordedTodayStandsInTheListOfToday() throws {
        let late = PillBench("2026-12-21", "05:00")
        _ = try late.schedule(late.plan(["23:30"]), for: try late.product())
        late.go("2026-12-22", "00:05")
        try late.apply(try late.recorder.record(.taken(), for: try late.dose("2026-12-21", "23:30").id))
        #expect(try list(late, "2026-12-22").items.map(\.state) == [.taken, .later])

        // Tomorrow's dose, recorded tonight. The next day it stands under its own date.
        let early = PillBench("2026-12-20", "06:00")
        let product = try early.product()
        _ = try early.schedule(early.plan(["08:00"]), for: product)
        early.go("2026-12-21", "22:10")
        try early.apply(try early.recorder.record(.taken(), for: try early.dose("2026-12-22", "08:00").id))
        #expect(try list(early, "2026-12-21").items.map(\.state) == [.overdue, .taken])
        early.go("2026-12-22", "09:00")
        #expect(try list(early, "2026-12-22").items.map(\.state) == [.taken])

        // A new package does not rename what was taken from the old one.
        var renamed = product
        (renamed.label.name, renamed.label.unit) = ("Препарат Форте", .milliliter)
        try early.apply(try early.editor.save(renamed))
        #expect(try list(early, "2026-12-22").items.map(\.label) == [product.label])
        #expect(try list(early, "2026-12-23").items.map(\.label) == [renamed.label])
    }

    /// The phone can be anywhere, and the plan can follow it or stay at home. Every dose that waits for an answer is in
    /// one place of the list at every moment of the day, and "later today" ends when the day of the phone does.
    @Test(arguments: ["Europe/Kyiv", "Europe/Warsaw", "America/New_York", "America/Los_Angeles", "Asia/Tokyo"], [true, false])
    func noDoseHidesWhereverThePhoneIs(phone: String, followsPhone: Bool) throws {
        let bench = PillBench("2026-12-19", "00:10", zone: phone)
        _ = try bench.schedule(
            bench.plan(["06:00", "14:00", "21:00", "23:30"], zone: followsPhone ? .followLocal : .fixed("Europe/Kyiv")),
            for: try bench.product()
        )
        for minute in stride(from: 0, to: 1440, by: 30) {
            bench.clock.now = bench.moment("2026-12-21", "00:00").addingTimeInterval(Double(minute) * 60)
            let now = bench.clock.now, today = bench.calendar.localDate(of: now)
            let list = try list(bench, today.iso), planned = try bench.ledger("2026-12-19", "2026-12-24").entries
            let waiting = list.items.filter { [.due, .overdue].contains($0.state) } + list.needsReview
            let open = planned.filter { $0.occurrence.instant <= now }
            #expect(waiting.count == open.count, "\(phone) at \(bench.calendar.localTime(of: now))")
            #expect(Set(waiting.map(\.id)) == Set(open.map(\.id)))
            #expect(list.items.allSatisfy { $0.state != .unlogged }, "Not answered is not recorded")
            let later = list.items.filter { $0.state == .later }.map(\.id)
            let ahead = planned.filter { $0.occurrence.instant > now && bench.calendar.localDate(of: $0.occurrence.instant) == today }
            #expect(later == ahead.map(\.id))
        }
    }

    @Test func aSnoozedDoseIsDueForTheUsualTimeAfterItsLastAlert() throws {
        let bench = PillBench("2026-12-21", "05:00")
        _ = try bench.schedule(bench.plan(["23:30"]), for: try bench.product())
        bench.go("2026-12-21", "23:40")
        let dose = try bench.dose("2026-12-21", "23:30")
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-22", "00:40")))
        #expect(try list(bench, "2026-12-21").items.map(\.state) == [.due])
        #expect(try list(bench, "2026-12-21").items.first?.snoozedUntil == at("2026-12-22", "00:40"))
        // The alert is still ahead, so the dose stays due although its own hour is over.
        bench.go("2026-12-22", "00:35")
        #expect(try list(bench, "2026-12-22").items.first?.id == dose.id)
        #expect(try list(bench, "2026-12-22").next?.state == .due)
        #expect(try list(bench, "2026-12-22").needsReview.isEmpty)
        // The alert has just rung. Whoever opens the app now has to find the dose.
        bench.go("2026-12-22", "00:41")
        #expect(try list(bench, "2026-12-22").items.first?.id == dose.id)
        #expect(try list(bench, "2026-12-22").needsReview.isEmpty)
        bench.go("2026-12-22", "01:40")
        #expect(try list(bench, "2026-12-22").items.first?.id != dose.id)
        #expect(try list(bench, "2026-12-22").needsReview.map(\.id) == [dose.id])
    }

    @Test func dosesOfOneHourKeepTheirOrder() throws {
        let bench = PillBench("2026-12-21", "05:00")
        for name in ["Цинк", "Аспірин", "Магній", "Вітамін D"] {
            _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product(name))
        }
        for iso in ["2026-12-21", "2026-12-22", "2026-12-23"] {
            #expect(try list(bench, iso).items.map(\.product.label.name) == ["Аспірин", "Вітамін D", "Магній", "Цинк"])
        }
    }

    @Test func adherenceAddsCountsAndNeverAveragesPercentages() throws {
        let bench = PillBench("2026-12-21", "05:00")
        let often = try bench.product("Часто"), rarely = try bench.product("Рідко", category: .supplement)
        _ = try bench.schedule(bench.plan(["06:00", "07:00", "08:00", "09:00"]), for: often)
        _ = try bench.schedule(bench.plan(["10:00"]), for: rarely)
        bench.go("2026-12-21", "12:00")
        let doses = try bench.doses("2026-12-21")
        try bench.apply(try bench.recorder.record(.taken(), for: doses[0].id))
        try bench.apply(try bench.recorder.record(.taken(), for: doses[4].id))
        let report = try bench.adherence("2026-12-21", "2026-12-27")
        #expect(report.products[often.id]?.counts.ratio == Rational(1, 4))
        #expect(report.products[rarely.id]?.counts.ratio == 1)
        #expect(report.combined.ratio == Rational(2, 5))
        let products = [often, rarely]
        #expect(report.counts(for: .medication, among: products) == AdherenceCounts(taken: 1, unlogged: 3))
        #expect(report.counts(for: .supplement, among: products) == AdherenceCounts(taken: 1))
        #expect(report.counts(for: .supplement, among: [often]).ratio == nil)
        #expect(try bench.adherence("2026-12-21", cutoff: at("2026-12-21", "07:30")).combined
            == AdherenceCounts(taken: 1, unlogged: 1))
        #expect(try bench.adherence("2026-12-22", "2026-12-27").combined.ratio == nil)
    }

    /// Reports take the counts per day, and their sum is the count of the whole range.
    @Test func dailyCountsAddUpToTheRange() throws {
        let bench = PillBench("2026-12-20", "05:00")
        let product = try bench.product(), asNeeded = try bench.product("За потреби")
        _ = try bench.schedule(bench.plan(["06:00", "23:55"]), for: product)
        bench.go("2026-12-21", "00:05")
        let doses = try bench.doses("2026-12-20")
        try bench.apply(try bench.recorder.record(.skipped, for: doses[0].id))
        try bench.apply(try bench.recorder.record(.taken(), for: doses[1].id))
        try bench.apply(try bench.recorder.recordAsNeeded(asNeeded.id, units: 1, operationID: UUID()))
        bench.go("2026-12-21", "12:00")
        let report = try bench.adherence("2026-12-19", "2026-12-23")
        #expect(report.daily == [product.id: [
            day("2026-12-20"): AdherenceCounts(taken: 1, skipped: 1), day("2026-12-21"): AdherenceCounts(unlogged: 1),
        ]])
        #expect(report.combined == AdherenceCounts(taken: 1, skipped: 1, unlogged: 1))
    }

    /// A file from elsewhere can hold two answers for one slot. They still count as one dose.
    @Test func twoImportedAnswersToOneSlotCountOnce() throws {
        let bench = PillBench("2026-12-21", "05:00")
        let product = try bench.product(stock: 10)
        _ = try bench.schedule(bench.plan(["06:00"]), for: product)
        bench.go("2026-12-21", "06:10")
        let dose = try bench.dose("2026-12-21", "06:00")
        try bench.apply(try bench.recorder.record(.taken(), for: dose.id))
        let first = try #require(try bench.events().first)
        let copy = DoseEvent(
            id: UUID(), productID: product.id, planned: first.planned, status: .taken, instant: first.instant,
            zoneID: first.zoneID, units: 1, source: .imported, label: first.label,
            recordedAt: first.recordedAt.addingTimeInterval(60)
        )
        let ledger = DoseLedger(
            occurrences: try bench.doses("2026-12-21"), doses: [copy, first],
            schedules: try bench.engine.fetch(ScheduleRevision.self).map(\.value)
        )
        #expect(ledger.doses == [first], "The answer the occurrence points to wins")
    }
}
