import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ArchiveTests {
    /// A week with a split shake, a changed goal, a holiday target, weight, a review and a library.
    private func filledDiary() throws -> (bench: Workbench, shake: Batch) {
        let bench = Workbench()
        let shake = Sample.shake(createdAt: at("2026-12-21", "19:00"))
        try bench.commit(try bench.editor.createBatch(shake, portions: [
            Sample.half(of: shake, "2026-12-21", "20:00"),
            Sample.half(of: shake, "2026-12-22", "09:00", state: .planned),
        ]))
        let unusual = MealEntry(
            title: "Обід «в дорозі»\n= 2 порції", slot: .lunch, state: .consumed,
            instant: Date(timeIntervalSince1970: at("2026-10-25", "03:30").timeIntervalSince1970 + 0.123),
            zoneID: "Europe/London",
            timePrecision: .mealSlot, components: [
                MealComponent(
                    food: Sample.fish,
                    quantity: EnteredQuantity(2, .package, fraction: Rational(2, 3), low: Rational(1, 7), high: 3,
                                              state: .cooked, originalText: "2/3 від \"двох\" \\ пачок 🐟"),
                    deductions: [PortionDeduction(reason: .inedible, quantity: EnteredQuantity("33.35", .gram))],
                    evidence: QuantityEvidence(.visualEstimate, note: "a/b\u{7}")
                ),
                MealComponent(food: Sample.fish, portion: .unknown(for: Sample.fish)),
            ],
            note: "e\u{301} é", origin: EntryOrigin(.photo, requestID: UUID(), extractionVersion: "1")
        )
        try bench.commit(try bench.editor.add([unusual]))
        try bench.save(Sample.goal(2200, from: "2026-12-01"), Sample.goal(2000, from: "2026-12-23"))
        try bench.save(GoalOverride(metric: .energyIntake, period: .day, start: day("2026-12-25"),
                                    target: GoalTarget(.atMost, 3100), note: "Різдво"))
        try bench.save(Sample.weight("82.35", "2026-12-21"))
        try bench.save(DayReview(date: day("2026-12-21"), intakeComplete: true))
        try bench.save(FoodItem(snapshot: Sample.milk, aliases: ["молоко"], isFavorite: true))
        try bench.save(#require(FoodHabit(spelling: "мій протеїн", component: shake.ingredients[0], at: at("2026-12-21", "19:00"))))
        try bench.save(Recipe(name: "Сирники", ingredients: shake.ingredients, yield: BatchYield(Measure(600, .gram), isMeasured: true)))
        var preferences = Preferences()
        preferences.weekStart = .saturday
        preferences.expenditure = .manual(kilocalories: 2450)
        try bench.save(preferences)
        return (bench, shake)
    }

    @Test func everythingSurvivesByteForByte() throws {
        let (source, shake) = try filledDiary()
        let file = try source.export().encoded()
        let target = Workbench(now: at("2027-01-10", "12:00"))
        let receipt = try #require(try target.importing(file))
        #expect(receipt.operation.action == .importData && receipt.operation.isUserVisible)

        #expect(try target.payloads() == source.payloads())
        #expect(try target.payloads().count == 13)
        #expect(try target.engine.fetch(MealEntry.self).map(\.value).sorted { $0.instant < $1.instant }
            == source.engine.fetch(MealEntry.self).map(\.value).sorted { $0.instant < $1.instant })
        // The copies behave like the originals: queries, totals, batch shares and targets.
        for period in ReportPeriod.allCases {
            #expect(try target.energy(period, "2026-12-21") == source.energy(period, "2026-12-21"))
        }
        #expect(try target.energy(.day, "2026-12-21") == 165)
        #expect(try target.editor.ledger(for: shake).unreserved == 0)
        #expect(try target.goals == source.goals)
        #expect(try target.engine.fetch(DayReview.self, RecordQuery(days: DayRange(day: day("2026-12-21")))).count == 1)
        // The plan can still be confirmed here, as one record.
        let plan = try #require(try target.engine.fetch(MealEntry.self, RecordQuery(statuses: ["planned"])).first)
        try target.commit(try target.editor.confirmPlan(mealID: plan.id))
        #expect(try target.energy(.week, "2026-12-21") == 330)
    }

    @Test func theFileReadsLikeADiary() throws {
        let (bench, _) = try filledDiary()
        let archive = try bench.export()
        let text = String(decoding: try archive.encoded(), as: UTF8.self)
        #expect(text.contains(#""name": "Протеїновий коктейль""#))
        #expect(text.contains(#""exportedAt": "2026-12-21T18:00:00.000Z""#))
        #expect(text.contains(#""weekStart": "monday""#))
        #expect(text.contains(#""instant": "2026-10-25T00:30:00.123Z""#))
        #expect(text.contains(#""day": "2026-12-23""#))

        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["format", "schemaVersion", "exportedAt", "reportingZone", "weekStart", "sections",
                                     "checksum", "records"])
        let records = try #require(object["records"] as? [[String: Any]])
        #expect(records.count == archive.records.count)
        let first = try #require(records.first)
        #expect(Set(first.keys) == ["kind", "id", "revision", "updatedAt", "payloadVersion", "index", "payload"])
        let payload = try #require(first["payload"] as? [String: Any], "The payload is an object, not coded text")
        #expect(payload["zoneID"] as? String == "Europe/London", "The oldest meal comes first")
    }

    @Test func readingBackGivesTheSameArchive() throws {
        let (bench, _) = try filledDiary()
        let calendar = ReportingCalendar(zoneID: "America/New_York", weekStart: .saturday)
        let archive = try DiaryArchive(exporting: [.food, .weight], from: bench.engine, calendar: calendar, at: bench.clock.now)
        let copy = try DiaryArchive(reading: archive.encoded())
        #expect(copy.exportedAt == bench.clock.now)
        #expect(copy.reportingZoneID == "America/New_York" && copy.weekStart == .saturday)
        #expect(copy.sections == [.food, .weight])
        #expect(copy.checksum == archive.checksum)
        #expect(copy.problems.isEmpty)
        #expect(copy.records.map(\.key) == archive.records.map(\.key))
        for (read, written) in zip(copy.records, archive.records) {
            #expect(read.payload == written.payload && read.index == written.index && read.revision == written.revision)
            #expect(read.payloadVersion == written.payloadVersion && read.updatedAt == written.updatedAt)
        }
        // Text reflowed by an editor is still the same archive.
        let folded = try JSONText(archive.encoded())
        #expect(try DiaryArchive(reading: folded.compact(folded.root)) == copy)
    }

    /// The checksum identifies content, so a second export of the same diary is recognised as the same import.
    @Test func anUnchangedDiaryKeepsItsChecksum() throws {
        let (bench, _) = try filledDiary()
        let first = try bench.export()
        bench.clock.now = at("2026-12-24", "10:00")
        let second = try bench.export()
        #expect(first.checksum == second.checksum && first.exportedAt != second.exportedAt)
        #expect(first.records == second.records)
        try bench.save(Sample.weight(82, "2026-12-24"))
        #expect(try bench.export().checksum != first.checksum)
    }

    // MARK: What stays on the phone

    @Test func draftsAndMessagesAreTheKindsThatAreNeverExported() {
        #expect(Set(RecordKind.allCases.filter { ArchiveSection($0) == nil }) == [.draft, .message])
    }

    @Test func sectionsAreOptIn() throws {
        let (bench, _) = try filledDiary()
        func kinds(_ sections: Set<ArchiveSection>) throws -> Set<RecordKind> {
            Set(try bench.export(sections).records.map(\.key.kind))
        }
        #expect(try kinds([]).isEmpty)
        #expect(try kinds([.food]) == [.meal, .food, .recipe, .batch, .dayReview, .habit])
        #expect(try kinds([.goals]) == [.goal, .goalOverride])
        #expect(try kinds([.weight]) == [.weight])
        #expect(try kinds([.preferences]) == [.preferences])
        #expect(try kinds([.medication]).isEmpty)
        #expect(try DiaryArchive(reading: bench.export([]).encoded()).records.isEmpty)
    }

    @Test func privateAndDeletedRecordsNeverReachTheFile() throws {
        let bench = Workbench()
        let kept = Sample.fishMeal(200)
        try bench.save(kept)
        for (offset, state) in [MealState.draft, .proposed, .voided].enumerated() {
            try bench.save(MealEntry(title: "Секрет \(state)", slot: .snack, state: state,
                                     instant: at("2026-12-2\(offset)", "10:00"), zoneID: "Europe/Kyiv",
                                     components: kept.components))
        }
        try bench.save(OtherRecord<DraftKind>(text: "Секрет чернетки"))
        try bench.save(OtherRecord<MessageKind>(text: "Секрет листування"))
        try bench.save(Sample.weight(90, "2026-12-21", source: .health))
        let measured = Sample.weight(81, "2026-12-20"), deleted = FoodItem(snapshot: Sample.food("Секрет видалений", [1, 1, 1, 1]))
        try bench.save(measured)
        try bench.save(deleted)
        try bench.remove(FoodItem.self, deleted.id)

        let archive = try bench.export()
        #expect(Set(archive.records.map(\.key)) == [kept.key, measured.key])
        #expect(!String(decoding: try archive.encoded(), as: UTF8.self).contains("Секрет"))
    }

    // MARK: Randomised

    @Test(arguments: 0..<12) func randomDiariesRoundTrip(seed: Int) throws {
        var generator = SeededGenerator(seed: seed)
        let source = Workbench(), target = Workbench()
        try RandomDiary.fill(source, using: &generator)
        let file = try source.export().encoded()
        try target.importing(file)
        #expect(try target.payloads() == source.payloads())
        #expect(try target.ledger(.month, "2026-12-15") == source.ledger(.month, "2026-12-15"))
        // Back again: the first diary recognises every record.
        let returned = try source.preview(target.export().encoded())
        #expect(returned.items.allSatisfy { $0.status == .identical })
        #expect(try returned.transaction() == nil)
    }
}

/// Valid but odd diary content.
enum RandomDiary {
    static func fill(_ bench: Workbench, using generator: inout SeededGenerator) throws {
        for _ in 0..<Int.random(in: 1...5, using: &generator) {
            try bench.save(meal([component(using: &generator), component(using: &generator)], using: &generator))
        }
        for _ in 0..<Int.random(in: 0...2, using: &generator) {
            let batch = Batch(name: text(using: &generator), createdAt: instant(using: &generator), zoneID: "Asia/Tokyo",
                              ingredients: [component(using: &generator)],
                              yield: BatchYield(Measure(number(using: &generator), .gram), isMeasured: true))
            let share = EnteredQuantity(1, .batch, fraction: Rational(1, Int.random(in: 2...9, using: &generator)))
            try bench.save(batch)
            try bench.save(meal([DiaryEditor.component(of: batch, share)], using: &generator))
        }
        for offset in 0..<Int.random(in: 0...5, using: &generator) {
            let date = day("2026-12-01").adding(days: offset * 3)
            try bench.save(DayReview(date: date, intakeComplete: Bool.random(using: &generator), note: text(using: &generator)))
            try bench.save(WeightEntry(kilograms: 70 + Rational(offset, 7), instant: instant(using: &generator),
                                       zoneID: "Europe/Kyiv"))
            try bench.save(GoalRevision(
                metric: [.energyIntake, .steps, .nutrient(.custom(text(using: &generator)))].randomElement(using: &generator)!,
                period: ReportPeriod.allCases.randomElement(using: &generator)!,
                target: Bool.random(using: &generator) ? GoalTarget(.range, 1, upper: number(using: &generator) + 1) : nil,
                effectiveFrom: date, createdAt: instant(using: &generator)
            ))
        }
    }

    private static func meal(_ components: [MealComponent], using generator: inout SeededGenerator) -> MealEntry {
        MealEntry(
            title: Bool.random(using: &generator) ? text(using: &generator) : nil,
            slot: MealSlot.allCases.randomElement(using: &generator)!,
            state: [.consumed, .planned, .skipped].randomElement(using: &generator)!,
            instant: instant(using: &generator), zoneID: ["Europe/Kyiv", "America/St_Johns"].randomElement(using: &generator)!,
            components: components, note: text(using: &generator), confirmedAt: instant(using: &generator)
        )
    }

    private static func component(using generator: inout SeededGenerator) -> MealComponent {
        var nutrients = NutrientVector()
        for id in NutrientID.allKnown where Int.random(in: 0..<4, using: &generator) == 0 {
            nutrients[id] = NutrientAmount(number(using: &generator), qualifier: .lessThan, isPartial: true)
        }
        nutrients[.custom(text(using: &generator))] = NutrientAmount(number(using: &generator))
        let food = FoodSnapshot(
            name: text(using: &generator), brand: text(using: &generator), nutrients: nutrients,
            packaging: Packaging(netWeight: number(using: &generator), pieces: 7),
            source: FoodSource(kind: .label, identifier: text(using: &generator), accessedOn: day("2026-11-30")),
            originalFacts: [LabelFact(.energy, number(using: &generator), .kJ, visibleText: text(using: &generator))]
        )
        let unit: MeasureUnit = [.gram, .package, .piece, .teaspoon].randomElement(using: &generator)!
        return MealComponent(food: food, quantity: EnteredQuantity(
            number(using: &generator), unit, fraction: Rational(1, Int.random(in: 1...9, using: &generator)),
            originalText: text(using: &generator)
        ))
    }

    private static func number(using generator: inout SeededGenerator) -> Rational {
        Rational(Int.random(in: 1...999_999, using: &generator), Int.random(in: 1...999, using: &generator))
    }

    private static func instant(using generator: inout SeededGenerator) -> Date {
        at("2026-12-01", "00:00").addingTimeInterval(Double(Int.random(in: 0..<2_600_000_000, using: &generator)) / 1000)
    }

    private static func text(using generator: inout SeededGenerator) -> String {
        let pieces = ["Ї", "жа", " ", "\"", "\\", "/", "\n", "\r\n", "\t", "{", "}", "[", ",", ":", "=1+1", "🥟", "e\u{301}",
                      "\u{0}", "\u{1F}", "\u{2028}", "\u{7F}", "null", "-5"]
        return (0..<Int.random(in: 0...8, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
    }
}
