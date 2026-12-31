import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ScheduleTests {
    private let bench = PillBench("2026-12-21", "06:00")

    private func upcoming(_ recurrence: Recurrence, from first: String = "2026-12-21", through last: String? = nil,
                          count: Int = 3) -> [String] {
        bench.plan(["08:00"], recurrence, from: first, through: last)
            .upcoming(count, after: bench.clock.now, deviceZone: bench.zone).map(\.date.iso)
    }

    @Test func everyRecurrenceFindsItsDays() {
        // 2026-12-21 is a Monday.
        #expect(upcoming(.daily) == ["2026-12-21", "2026-12-22", "2026-12-23"])
        #expect(upcoming(.weekdays([.thursday, .monday])) == ["2026-12-21", "2026-12-24", "2026-12-28"])
        #expect(upcoming(.everyDays(3, anchor: day("2026-12-20"))) == ["2026-12-23", "2026-12-26", "2026-12-29"])
        #expect(upcoming(.everyDays(30, anchor: day("2026-12-25"))) == ["2026-12-25", "2027-01-24", "2027-02-23"])
        #expect(upcoming(.once(day("2026-12-24"))) == ["2026-12-24"])
        #expect(upcoming(.daily, through: "2026-12-22") == ["2026-12-21", "2026-12-22"])
        #expect(upcoming(.daily, from: "2027-02-27") == ["2027-02-27", "2027-02-28", "2027-03-01"])
        #expect(upcoming(.asNeeded) == [])
    }

    /// The jump arithmetic against a plain walk over the calendar.
    @Test func dayArithmeticMatchesAWalkThroughTheCalendar() {
        var random = PillBench.Random(seed: 41)
        for _ in 0..<300 {
            let anchor = day("2027-02-20").adding(days: Int.random(in: 0..<30, using: &random))
            let interval = Int.random(in: 1...12, using: &random)
            let weekdays = Set(Weekday.allCases.filter { _ in Bool.random(using: &random) })
            let options: [(Recurrence, (LocalDate) -> Bool)] = [
                (.daily, { _ in true }),
                (.weekdays(weekdays), { weekdays.contains($0.weekday) }),
                (.everyDays(interval, anchor: anchor), { $0 >= anchor && anchor.days(until: $0) % interval == 0 }),
                (.once(anchor), { $0 == anchor }),
            ]
            let (recurrence, isDoseDay) = options[Int.random(in: 0..<options.count, using: &random)]
            let date = day("2027-02-10").adding(days: Int.random(in: 0..<60, using: &random))
            let ahead = (0..<60).map { date.adding(days: $0) }.first(where: isDoseDay)
            let back = (0..<60).map { date.adding(days: -$0) }.first(where: isDoseDay)
            #expect(recurrence.next(onOrAfter: date) == ahead, "\(recurrence) \(date)")
            #expect(recurrence.last(onOrBefore: date) == back, "\(recurrence) \(date)")
        }
    }

    @Test func everyEightHoursIsFlaggedAndNeverTurnedIntoClockTimes() throws {
        let product = try bench.product()
        let plan = bench.plan(["06:00", "14:00", "22:00"], .everyHours(8))
        #expect(plan.problems == [.elapsedHours(8)])
        #expect(plan.upcoming(after: bench.clock.now, deviceZone: bench.zone) == [])
        #expect(throws: MedicationError.invalidSchedule([.elapsedHours(8)])) {
            _ = try bench.editor.addSchedule(plan, productID: product.id)
        }
        // Even if such a plan got into the store, it would plan nothing.
        var transaction = DiaryTransaction(action: .importData)
        try transaction.create(ScheduleRevision(
            scheduleID: UUID(), revision: 1, productID: product.id, effectiveFrom: bench.clock.now, plan: plan
        ))
        try bench.apply(transaction)
        #expect(try bench.planner.refresh() == nil)
    }

    @Test func schedulesThatCannotBeFollowedAreRefused() {
        func problems(_ change: (inout SchedulePlan) -> Void) -> [ScheduleProblem] {
            var plan = bench.plan(["08:00", "20:00"])
            change(&plan)
            return plan.problems
        }
        let eight = LocalTime(text: "08:00")!
        #expect(problems { _ in } == [])
        #expect(problems { $0.slots = [] } == [.noTimes])
        #expect(problems { $0.slots[1].time = eight } == [.repeatedTime(eight)])
        #expect(problems { $0.slots[0].units = 0 } == [.amountNotPositive(eight)])
        #expect(problems { $0.recurrence = .weekdays([]) } == [.noWeekdays])
        #expect(problems { $0.recurrence = .everyDays(0, anchor: day("2026-12-21")) } == [.invalidInterval(0)])
        #expect(problems { $0.recurrence = .everyDays(.max, anchor: day("2026-12-21")) } == [.invalidInterval(.max)])
        #expect(problems { $0.lastDay = day("2026-12-20") } == [.endsBeforeStart])
        #expect(problems { $0.recurrence = .once(day("2026-12-01")) } == [.neverHappens])
        #expect(problems { $0.zone = .fixed("Mars/Olympus") } == [.unknownZone("Mars/Olympus")])
        #expect(problems { $0.recurrence = .asNeeded } == [.timesNotUsed])
        #expect(problems { $0.recurrence = .asNeeded; $0.slots = [] } == [])
        // An absurd interval from a damaged file plans nothing instead of overflowing.
        #expect(Recurrence.everyDays(.max, anchor: day("2026-12-21")).next(onOrAfter: day("2026-12-25")) == nil)
    }

    @Test func equalSchedulesHaveEqualBytes() throws {
        func text(_ recurrence: Recurrence) throws -> String {
            String(decoding: try RecordCoding.encoder().encode(recurrence), as: UTF8.self)
        }
        #expect(try text(.weekdays([.friday, .monday, .wednesday])) == #"{"type":"weekdays","weekdays":[1,3,5]}"#)
        #expect(try text(.everyDays(3, anchor: day("2026-12-20")))
            == #"{"anchor":"2026-12-20","days":3,"type":"every_days"}"#)
        let all: [Recurrence] = [
            .daily, .weekdays(Set(Weekday.allCases)), .everyDays(2, anchor: day("2026-12-20")), .once(day("2026-12-24")),
            .asNeeded, .everyHours(8),
        ]
        for recurrence in all {
            let data = try RecordCoding.encoder().encode(recurrence)
            #expect(try RecordCoding.decoder().decode(Recurrence.self, from: data) == recurrence)
        }
        #expect(throws: DecodingError.self) {
            try RecordCoding.decoder().decode(Recurrence.self, from: Data(#"{"type":"hourly"}"#.utf8))
        }
    }

    /// Fields that were optional or had a default may be missing, and unknown ones may be present.
    @Test func olderAndNewerPayloadsStillOpen() throws {
        func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
            try RecordCoding.decoder().decode(type, from: Data(json.utf8))
        }
        let id = "11111111-1111-4111-8111-111111111111"
        let product = try decode(MedicationProduct.self, """
        {"id":"\(id)","color":"white","label":{"category":"supplement","name":"Магній","unit":"tablet",
         "panel":{"servingUnits":"2","lines":[{"nutrient":"magnesium","amount":{"value":"300","unit":"mg"}}]}}}
        """)
        #expect(product.label.form == .other && !product.isArchived && product.stock == nil && product.healthLink == nil)
        #expect(product.label.panel?.lines.first?.qualifier == .equals)
        let revision = try decode(ScheduleRevision.self, """
        {"id":"\(id)","scheduleID":"\(id)","productID":"\(id)","revision":1,"effectiveFrom":1766296800000,
         "plan":{"recurrence":{"type":"daily"},"firstDay":"2026-12-21","zone":{"followLocal":{}}}}
        """)
        #expect(revision.pauses == [] && revision.effectiveUntil == nil && revision.plan.slots == [])
        #expect(revision.plan.remindersEnabled)
        let dose = try decode(DoseEvent.self, """
        {"id":"\(id)","productID":"\(id)","status":"taken","instant":1766296800000,"zoneID":"Europe/Kyiv",
         "label":{"category":"medication","name":"А","unit":"tablet"},"recordedAt":1766296800000}
        """)
        #expect(dose.source == .app && dose.units == nil && dose.confirmedUnits == 0 && dose.planned == nil)
    }

    @Test func recordsSurviveARoundTrip() throws {
        let product = try bench.product("Омега-3", category: .supplement, panel: IngredientPanel(servingUnits: 2, lines: [
            IngredientLine(.epa, StatedAmount(180, .mg)),
            IngredientLine(.vitaminD, StatedAmount(25, .ug), restated: StatedAmount(1000, .iu), qualifier: .approximate),
        ]), stock: 60, threshold: 10)
        let scheduleID = try bench.schedule(bench.plan(["08:00"], units: Rational(1, 2), zone: .followLocal), for: product)
        try bench.apply(try bench.editor.pauseSchedule(scheduleID, until: bench.moment("2026-12-24", "00:00")))
        bench.go("2026-12-21", "08:10")
        let dose = try bench.dose("2026-12-21", "08:00")
        try bench.apply(try bench.recorder.record(.taken(), for: dose.id, reason: "після їжі", note: "ok"))
        func check<R: DiaryRecord>(_ type: R.Type) throws {
            let stored = try bench.engine.fetch(type)
            #expect(!stored.isEmpty)
            for item in stored {
                let data = try RecordCoding.encoder().encode(item.value)
                #expect(try RecordCoding.decoder().decode(type, from: data) == item.value)
            }
        }
        try check(MedicationProduct.self)
        try check(ScheduleRevision.self)
        try check(Occurrence.self)
        try check(DoseEvent.self)
        try check(StockEntry.self)
    }
}
