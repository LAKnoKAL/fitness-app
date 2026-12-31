import Foundation
import Testing
@testable import TrackerDomain

/// Random sequences of everything a person, an alert or the clock can do. Whatever happens, a slot has at most one
/// answer, the package holds what a plain recount says, no dose or alert gets lost, and planning again changes
/// nothing. A seed always gives the same sequence.
@Suite struct DosePropertyTests {
    private enum Step {
        case answer, useAlert, deliverOldAlert, snooze, takeAsNeeded, correct, withdraw, undo, editTime, pause, travel
    }

    private static let mix: [Step] = Array(repeating: .answer, count: 5) + Array(repeating: .useAlert, count: 5)
        + [.withdraw, .withdraw, .travel, .travel, .editTime, .editTime]
        + [.correct, .deliverOldAlert, .snooze, .takeAsNeeded, .undo, .pause]

    @Test(arguments: 1...16)
    func anySequenceKeepsOneAnswerPerSlotAndTheRightStock(seed: UInt64) throws {
        var random = PillBench.Random(seed: seed)
        let bench = PillBench("2026-03-26", "05:00", zone: "Europe/Berlin", seed: seed)
        bench.recordsFromAlerts()
        let product = try bench.product(stock: 500)
        // The clocks change on March 29. The end keeps the number of planned doses small, and the test fast.
        let scheduleID = try bench.schedule(bench.plan(
            ["02:30", "08:00", "23:55"], units: 2, through: "2026-04-05", zone: seed % 2 == 0 ? .followLocal : nil
        ), for: product)

        // Naive book-keeping next to the diary: units each operation took out of the package.
        var used: [UUID: Rational] = [:]
        var operations: [UUID] = [], delivered: [(alert: ReminderResponse, transaction: DiaryTransaction)] = []
        // Edits, trips and their undo. Nothing else may change which doses are planned.
        var planning: Set<UUID> = []
        func apply(_ transaction: DiaryTransaction, units: Rational) throws {
            let receipt = try bench.engine.apply(transaction)
            guard !receipt.wasReplay else { return }
            used[receipt.operation.id] = units
            operations.append(receipt.operation.id)
        }
        func units(in transaction: DiaryTransaction) throws -> Rational {
            try transaction.changes.filter { $0.key.kind == .dose }.compactMap(\.payload)
                .map { try RecordCoding.decoder().decode(DoseEvent.self, from: $0).confirmedUnits }.sum()
        }

        func activeSlots() throws -> Set<DoseSlotKey> {
            Set(try bench.engine.fetch(Occurrence.self).map(\.value).filter { $0.standing == .active }.map(\.slot))
        }

        /// Returns what the preview of a confirmed edit announced.
        func perform(_ step: Step, on dose: Occurrence) throws -> [DoseMove] {
            let recorded = try bench.events().randomElement(using: &random)
            switch step {
            case .answer:
                let answers: [DoseAnswer] = [.taken(), .taken(units: 1), .skipped, .unknown]
                guard let transaction = try bench.recorder.record(
                    answers.randomElement(using: &random)!, for: dose.id
                ) else { break }
                try apply(transaction, units: try units(in: transaction))
                #expect(try bench.engine.apply(transaction).wasReplay, "Tapped twice")
            case .useAlert:
                let action: ReminderAction = [.taken, .skip, .snooze].randomElement(using: &random)!
                guard let alert = try bench.plannedResponse(dose, action) else { break }
                bench.clock.now = max(bench.clock.now, dose.instant)
                guard case .apply(let transaction) = try bench.recorder.respond(
                    to: alert, preferences: bench.preferences.reminders
                ) else { break }
                try apply(transaction, units: try units(in: transaction))
                delivered.append((alert, transaction))
            case .deliverOldAlert:
                guard let old = delivered.randomElement(using: &random) else { break }
                let before = try bench.events()
                #expect(try bench.engine.apply(old.transaction).wasReplay)
                if case .apply(let again) = try bench.recorder.respond(
                    to: old.alert, preferences: bench.preferences.reminders
                ) { #expect(try bench.engine.apply(again).wasReplay) }
                #expect(try bench.events() == before)
            case .snooze:
                guard let transaction = try bench.recorder.snooze(dose.id, until: bench.clock.now + 900) else { break }
                try apply(transaction, units: 0)
            case .takeAsNeeded:
                let units = Rational(Int.random(in: 1...4, using: &random), 2)
                try apply(
                    try bench.recorder.recordAsNeeded(product.id, units: units, operationID: bench.id()), units: units
                )
            case .correct:
                guard let recorded else { break }
                let transaction = try bench.recorder.correct(recorded.id, to: .taken(units: 3))
                try apply(transaction, units: 3 - recorded.confirmedUnits)
            case .withdraw:
                guard let recorded else { break }
                try apply(try bench.recorder.withdraw(recorded.id), units: -recorded.confirmedUnits)
            case .undo:
                guard let target = operations.randomElement(using: &random) else { break }
                let undo = try bench.engine.undo(target)
                used[undo.operation.id] = -used[target, default: 0]
                operations.append(undo.operation.id)
                if planning.contains(target) { planning.insert(undo.operation.id) }
            case .editTime:
                var plan = try bench.currentPlan(scheduleID)
                let index = Int.random(in: plan.slots.indices, using: &random)
                plan.slots[index].time = LocalTime(
                    hour: Int.random(in: 0..<24, using: &random), minute: Int.random(in: 0..<60, using: &random)
                )!
                let change = try bench.editor.editSchedule(scheduleID, to: plan)
                try apply(change.transaction, units: 0)
                planning.insert(change.transaction.operationID)
                return change.moves
            case .pause:
                let now = bench.clock.now
                let isPaused = try #require(try bench.revisions(scheduleID).last).isPaused(at: now)
                try apply(
                    isPaused ? try bench.editor.resumeSchedule(scheduleID)
                        : try bench.editor.pauseSchedule(scheduleID, until: now + 8 * 3600),
                    units: 0
                )
            case .travel:
                let zones = ["Europe/Berlin", "Europe/London", "Asia/Tokyo"]
                bench.zone = TimeZone(identifier: zones.randomElement(using: &random)!)!
                if let change = try bench.planner.travelChange() {
                    try apply(change.transaction, units: 0)
                    planning.insert(change.transaction.operationID)
                }
            }
            return []
        }

        for step in 0..<90 {
            bench.clock.now += Double(Int.random(in: 1...180, using: &random)) * 60
            try bench.refresh()
            let today = bench.calendar.localDate(of: bench.clock.now)
            let near = try bench.engine.fetch(
                Occurrence.self, RecordQuery(days: DayRange(start: today.adding(days: -2), end: today.adding(days: 2)))
            ).map(\.value).sorted { $0.id.uuidString < $1.id.uuidString }
            // Mostly doses that still wait for something, sometimes closed or answered ones.
            let open = near.filter(\.isOpen)
            guard let dose = (Int.random(in: 0..<4, using: &random) > 0 && !open.isEmpty ? open : near)
                .randomElement(using: &random) else { break }
            let action = Self.mix.randomElement(using: &random)!, before = try activeSlots()
            var announced: [DoseMove] = []
            // A refusal with a reason is one of the allowed outcomes. What counts is the state afterwards.
            do { announced = try perform(action, on: dose) } catch is DoseError {
            } catch is MedicationError {
            } catch is StoreError {}

            let events = try bench.events()
            let slots = events.compactMap(\.planned?.slot)
            #expect(Set(slots).count == slots.count, "Two answers for one slot, seed \(seed), step \(step)")
            #expect(try bench.stock(product) == 500 - used.values.reduce(0, +), "Stock, seed \(seed), step \(step)")

            try bench.refresh()
            #expect(try bench.planner.refresh() == nil, "Planning twice, seed \(seed), step \(step)")
            let active = try bench.engine.fetch(Occurrence.self).map(\.value).filter { $0.standing == .active }
            #expect(Set(active.map(\.slot)).count == active.count, "Two doses for one slot, seed \(seed), step \(step)")
            if action != .undo || operations.last.map(planning.contains) != true {
                let expected = before.subtracting(announced.filter { $0.after == nil }.map(\.slot))
                    .union(announced.filter { $0.before == nil }.map(\.slot))
                #expect(Set(active.map(\.slot)) == expected, "Lost or added a dose, seed \(seed), \(action) \(step)")
            }
            // A planned dose and its answer always point at each other.
            let answers = Dictionary(events.compactMap { event in
                event.planned.map { ($0.occurrenceID, event.id) }
            }, uniquingKeysWith: { first, _ in first })
            #expect(active.allSatisfy { $0.doseID == answers[$0.id] }, "Lost answer, seed \(seed), step \(step)")
            #expect(Set(active.compactMap(\.doseID)) == Set(answers.values), "Hidden answer, seed \(seed), step \(step)")
            // Every open dose ahead rings, unless the schedule is paused then.
            let schedule = try #require(try bench.revisions(scheduleID).last), now = bench.clock.now
            let ringing = active.filter { dose in
                let alert = [dose.snoozedUntil, dose.instant].compactMap { $0 }.first { $0 > now }
                return dose.doseID == nil && alert.map { !schedule.isPaused(at: $0) } == true
                    && !schedule.isPaused(at: dose.instant)
            }
            #expect(Set(try bench.reminders.plan().requests.map(\.id)) == Set(ringing.map { ReminderIntent.id(for: $0.id) }),
                    "Alerts, seed \(seed), \(action) \(step)")
        }
        #expect(operations.count > 20, "The run has to do something, or it proves nothing")
    }

    /// Two phones go their own way after one backup. One takes over the other's file, plans ahead with it for a while and
    /// undoes the import. Its plan is then the one of a twin that never saw the file.
    @Test func undoingAnImportGivesThePlanBack() throws {
        var broughtDoses = 0
        for seed: UInt64 in 1...16 {
            let untouched = try plan(seed, importing: false).after, undone = try plan(seed, importing: true)
            #expect(undone.after == untouched, "Seed \(seed)")
            if undone.broughtDoses > 0 { broughtDoses += 1 }
        }
        #expect(broughtDoses > 8, "Only \(broughtDoses) files changed the plan, which proves little")
    }

    private func plan(_ seed: UInt64, importing: Bool) throws -> (after: Set<Occurrence>, broughtDoses: Int) {
        var random = PillBench.Random(seed: seed), broughtDoses = 0
        let first = PillBench("2026-12-10", "06:00", seed: seed), second = PillBench("2026-12-10", "06:00", seed: seed + 100)
        let product = try first.product()
        _ = try first.schedule(first.plan(["08:00", "20:00"]), for: product)
        _ = try second.importEverything(from: first)
        for bench in [first, second] { for _ in 0..<8 { try live(on: bench, with: product, using: &random) } }
        first.clock.now = max(first.clock.now, second.clock.now)
        second.clock.now = first.clock.now
        for bench in [first, second] { try bench.refresh() }
        func active() throws -> Set<Occurrence> {
            Set(try second.engine.fetch(Occurrence.self).map(\.value).filter { $0.standing == .active })
        }

        let before = try active(), imported = importing ? try second.importEverything(from: first) : nil
        for _ in 0..<2 {
            try second.refresh()
            second.clock.now += Double(Int.random(in: 0...20, using: &random)) * 3600
        }
        if let imported {
            try second.refresh()
            broughtDoses = try active().subtracting(before).count
            // From the day after tomorrow on even an edit that waited is in force, and only its doses may be open.
            let running = ScheduleRevision.latest(in: try second.engine.fetch(ScheduleRevision.self).map(\.value))
            let soon = second.calendar.localDate(of: second.clock.now).adding(days: 1)
            #expect(try active().filter { $0.isOpen && $0.slot.date > soon }.allSatisfy {
                running[$0.slot.scheduleID]?.plan.slot($0.slot.slotID, on: $0.slot.date) != nil
            }, "Doses nobody asks for, seed \(seed)")
            try second.engine.undo(imported)
            for operation in try second.engine.planningToTakeBack() { try second.engine.undo(operation) }
        }
        try second.refresh()
        #expect(try second.planner.refresh() == nil, "Planning twice, seed \(seed)")
        #expect(try second.engine.planningToTakeBack().isEmpty)
        return (try active(), broughtDoses)
    }

    private func live(on bench: PillBench, with product: MedicationProduct, using random: inout PillBench.Random) throws {
        bench.clock.now += Double(Int.random(in: 1...30, using: &random)) * 3600
        try bench.refresh()
        let running = ScheduleRevision.running(in: try bench.engine.fetch(ScheduleRevision.self).map(\.value), at: bench.clock.now)
            .sorted { $0.scheduleID.uuidString < $1.scheduleID.uuidString }
        let near = try bench.engine.fetch(Occurrence.self).map(\.value)
            .filter { $0.isOpen && abs($0.instant.timeIntervalSince(bench.clock.now)) < 24 * 3600 }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        do {
            switch Int.random(in: 0..<8, using: &random) {
            case 0...2:
                if let dose = near.randomElement(using: &random) { try bench.apply(try bench.recorder.record(.taken(), for: dose.id)) }
            case 3:
                let answers = try bench.events()
                if let answer = answers.randomElement(using: &random) { try bench.apply(try bench.recorder.withdraw(answer.id)) }
            case 4...5:
                guard let schedule = running.randomElement(using: &random) else { return }
                var plan = schedule.plan
                let time = LocalTime(hour: Int.random(in: 6...22, using: &random), minute: 30)!
                switch Int.random(in: 0..<5, using: &random) {
                case 0: plan.recurrence = plan.recurrence == .daily ? .weekdays([.monday, .wednesday, .saturday]) : .daily
                case 1 where plan.slots.count > 1: plan.slots.removeLast()
                case 2: plan.slots.append(DoseSlot(id: bench.id(), time: time, units: 1))
                default: (plan.slots[0].time, plan.slots[0].units) = (time, plan.slots[0].units + 1)
                }
                try bench.apply(try bench.editor.editSchedule(
                    schedule.scheduleID, to: plan, startingTomorrow: Bool.random(using: &random)
                ).transaction)
            case 6:
                guard let schedule = running.randomElement(using: &random) else { return }
                try bench.apply(try bench.editor.stopSchedule(schedule.scheduleID))
            default: _ = try bench.schedule(bench.plan(["12:00"], through: "2026-12-20"), for: product)
            }
        } catch is MedicationError {} catch is DoseError {}
    }
}
