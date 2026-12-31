import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ImportTests {
    // MARK: Importing the same diary again

    /// S16: goals change midweek, then the export made before that is imported twice.
    @Test func importingAnOlderExportTwiceKeepsGoalsAndMeals() throws {
        let bench = Workbench(now: at("2026-12-21", "20:00"))
        let lunch = Sample.fishMeal(200, "2026-12-21"), dinner = Sample.fishMeal(100, "2026-12-21", "19:00")
        let holiday = GoalOverride(metric: .energyIntake, period: .day, start: day("2026-12-25"),
                                   target: GoalTarget(.atMost, 3100))
        try bench.save(lunch, dinner)
        try bench.save(Sample.goal(2200, from: "2026-12-01"))
        try bench.save(holiday)
        let file = try bench.export().encoded()

        // Wednesday: a new daily target, a corrected lunch, another holiday target and one more meal.
        bench.clock.now = at("2026-12-23", "10:00")
        try bench.save(Sample.goal(2000, from: "2026-12-23"))
        try bench.change(MealEntry.self, lunch.id) {
            $0.components[0].setPortion(EnteredQuantity(150, .gram))
        }
        try bench.change(GoalOverride.self, holiday.id) { $0.target.value = 2800 }
        try bench.save(Sample.fishMeal(300, "2026-12-23"))
        let before = try bench.payloads()

        for _ in 0..<2 {
            let preview = try bench.preview(file)
            #expect(preview.status(of: lunch.id) == .conflict)
            #expect(preview.status(of: holiday.id) == .conflict)
            #expect(preview.statuses == [.identical: 2, .conflict: 2])
            #expect(try preview.transaction() == nil, "By default nothing here is overwritten")
            #expect(try bench.importing(file) == nil)
            #expect(try bench.payloads() == before)
        }
        #expect(try bench.engine.fetch(MealEntry.self).count == 3)
        #expect(try bench.energy(.week, "2026-12-21") == 195 + 130 + 390)
        let goals = try bench.goals
        #expect(goals.dailyTarget(.energyIntake, on: day("2026-12-22"))?.value == 2200)
        #expect(goals.dailyTarget(.energyIntake, on: day("2026-12-24"))?.value == 2000)
        #expect(goals.dailyTarget(.energyIntake, on: day("2026-12-25"))?.value == 2800)
    }

    @Test func aRetryIsRecognisedAndOneUndoRevertsEverything() throws {
        let source = Workbench()
        let shared = Sample.fishMeal(200)
        try source.save(shared, Sample.fishMeal(100, "2026-12-20"))
        try source.save(Sample.goal(2200, from: "2026-12-01"))

        let target = Workbench()
        var mine = shared
        mine.components[0].setPortion(EnteredQuantity(50, .gram))
        try target.save(mine)
        let before = try target.payloads()

        let transaction = try #require(try target.preview(source.export().encoded()).transaction([shared.key: .takeImported]))
        let receipt = try target.engine.apply(transaction)
        #expect(try target.payloads() == source.payloads())
        #expect(try target.engine.apply(transaction).wasReplay, "The answer got lost and the app asked again")
        #expect(try target.engine.fetch(MealEntry.self).count == 2)
        #expect(try target.engine.latestUndoable()?.id == receipt.operation.id)

        try target.engine.undo(receipt.operation.id)
        #expect(try target.payloads() == before)
        #expect(try target.energy(.week, "2026-12-21") == 65)

        // What the undo removed counts as deleted. It returns only when asked for, as a new operation.
        let again = try target.preview(source.export().encoded())
        #expect(again.statuses == [.conflict: 1, .deletedHere: 2])
        #expect(try again.transaction() == nil)
        let everything = Dictionary(uniqueKeysWithValues: again.items.map { ($0.id, ImportChoice.takeImported) })
        let second = try target.engine.apply(#require(try again.transaction(everything)))
        #expect(try !second.wasReplay && target.payloads() == source.payloads())
        try target.engine.undo(second.operation.id)
        #expect(try target.payloads() == before)
    }

    /// Two taps on "Import" plan the same operation, however the two previews were made.
    @Test func theOperationFollowsFromFileAndChoices() throws {
        let source = Workbench(), target = Workbench()
        let first = Sample.fishMeal(200), second = Sample.weight(82, "2026-12-21")
        try source.save(first)
        try source.save(second)
        let file = try source.export().encoded()
        let plain = try #require(try target.preview(file).transaction())
        source.clock.now = at("2026-12-22", "20:00")
        #expect(try target.preview(source.export().encoded()).transaction() == plain, "Exported again, unchanged")
        let partial = try #require(try target.preview(file).transaction([second.key: .keepMine]))
        #expect(partial.operationID != plain.operationID && partial.changes.map(\.key) == [first.key])
    }

    /// After a later edit the same choice is a new decision, not a repetition of the first one.
    @Test func takingTheImportedVersionWorksAgainAfterAnEdit() throws {
        let bench = Workbench()
        let weight = Sample.weight(82, "2026-12-21")
        try bench.save(weight)
        let file = try bench.export().encoded()
        for wrong in [Rational(28), 128] {
            try bench.change(WeightEntry.self, weight.id) { $0.kilograms = wrong }
            #expect(try bench.importing(file, [weight.key: .takeImported])?.wasReplay == false)
            #expect(try bench.engine.find(WeightEntry.self, weight.id)?.value == weight)
        }
    }

    // MARK: Conflicts and deletions

    @Test func aConflictOffersBothVersions() throws {
        let bench = Workbench()
        let meal = Sample.fishMeal(200)
        try bench.save(meal)
        let file = try bench.export().encoded()
        try bench.change(MealEntry.self, meal.id) { $0.components[0].setPortion(EnteredQuantity(150, .gram)) }

        let item = try #require(try bench.preview(file).items.first)
        #expect(item.status == .conflict && item.status.defaultChoice == .keepMine)
        let mine = try RecordCoding.decode(MealEntry.self, from: #require(item.mine))
        #expect(mine.value.totals[.energy].known == 195 && mine.revision == 2)
        #expect(try RecordCoding.decode(MealEntry.self, from: item.imported).value == meal)

        try bench.importing(file, [meal.key: .takeImported])
        #expect(try bench.energy(.day, "2026-12-21") == 260)
        #expect(try bench.engine.history(of: MealEntry.self, meal.id).count == 3, "The replaced version stays in history")
    }

    @Test func anEditAfterThePreviewIsNotOverwritten() throws {
        let bench = Workbench()
        let weight = Sample.weight(82, "2026-12-21")
        try bench.save(weight)
        let file = try bench.export().encoded()
        try bench.change(WeightEntry.self, weight.id) { $0.kilograms = 83 }
        let transaction = try #require(try bench.preview(file).transaction([weight.key: .takeImported]))
        try bench.change(WeightEntry.self, weight.id) { $0.kilograms = 84 }
        #expect(throws: StoreError.conflict(weight.key, expected: 2, actual: 3)) { try bench.engine.apply(transaction) }
        #expect(try bench.engine.find(WeightEntry.self, weight.id)?.value.kilograms == 84)
    }

    @Test func whatWasDeletedHereStaysDeleted() throws {
        let bench = Workbench()
        let weight = Sample.weight(82, "2026-12-21"), meal = Sample.fishMeal(200)
        try bench.save(weight)
        try bench.save(meal)
        let file = try bench.export().encoded()
        try bench.remove(WeightEntry.self, weight.id)
        try bench.commit(try bench.editor.setState(mealID: meal.id, to: .voided))

        let preview = try bench.preview(file)
        #expect(preview.status(of: weight.id) == .deletedHere)
        #expect(preview.status(of: meal.id) == .conflict, "A removed meal is a state the person can still revert")
        #expect(try preview.transaction() == nil)
        try bench.importing(file, [meal.key: .takeImported, weight.key: .takeImported])
        #expect(try bench.engine.find(WeightEntry.self, weight.id)?.value == weight)
        #expect(try bench.energy(.day, "2026-12-21") == 260)
    }

    /// The content decides, not the spelling: an older app version wrote fewer fields.
    @Test func equalContentInAnotherCodingIsIdentical() throws {
        let bench = Workbench()
        let weight = Sample.weight(82, "2026-12-21")
        try bench.save(weight)
        var file = String(decoding: try bench.export().encoded(), as: UTF8.self)
        file = file.replacingOccurrences(of: #""kilograms": "82""#, with: #""kilograms": "82.0""#)
        let text = try JSONText(Data(file.utf8))
        let (_, list) = try #require(text.split(text.root, at: "records"))
        let checksum = SHA256Digest.hexString(text.compact(try #require(text.elements(list)?.first)))
        file = file.replacing(/"checksum": "[0-9a-f]+"/) { _ in "\"checksum\": \"\(checksum)\"" }
        #expect(try bench.preview(Data(file.utf8)).statuses == [.identical: 1])
    }

    // MARK: Look-alikes

    /// The phone was lost, today was typed in again by hand, and then the backup turned up.
    @Test func mealsNotedTwiceAreFoundAndLeftOut() throws {
        let source = Workbench(), target = Workbench()
        let lunch = Sample.fishMeal(200, "2026-12-21", "13:00")
        let coffee = Sample.meal([MealComponent(food: Sample.milk, quantity: EnteredQuantity(200, .milliliter))],
                                 at: at("2026-12-21", "10:00"))
        let secondCoffee = Sample.meal(coffee.components, at: at("2026-12-21", "10:40"))
        let evening = Sample.fishMeal(200, "2026-12-21", "20:30")
        let otherAmount = Sample.fishMeal(150, "2026-12-21", "13:10")
        let yesterday = Sample.fishMeal(200, "2026-12-20", "13:00")
        try source.save(lunch, coffee, secondCoffee, evening, otherAmount, yesterday)

        var typed = Sample.fishMeal(200, "2026-12-21", "13:40")
        typed.components[0] = MealComponent(food: {
            var food = Sample.fish
            food.id = UUID()
            food.name = "риба в ТОМАТНОМУ соусі"
            return food
        }(), quantity: EnteredQuantity(1, .package, fraction: Rational(2, 5)))
        let typedCoffee = Sample.meal(coffee.components, at: at("2026-12-21", "10:35"))
        try target.save(typed, typedCoffee)

        let file = try source.export().encoded()
        let preview = try target.preview(file)
        #expect(preview.status(of: lunch.id) == .possibleDuplicate)
        #expect(preview.items.first { $0.id == lunch.key }?.mine?.key == typed.key)
        // One typed coffee stands for one of the two in the file.
        #expect([coffee, secondCoffee].filter { preview.status(of: $0.id) == .possibleDuplicate }.count == 1)
        for meal in [evening, otherAmount, yesterday] { #expect(preview.status(of: meal.id) == .new) }

        try target.importing(file)
        #expect(try target.engine.fetch(MealEntry.self).count == 6)
        #expect(try target.energy(.week, "2026-12-21") == source.energy(.week, "2026-12-21"))
        // The person may insist that both happened.
        try target.importing(file, [lunch.key: .takeImported])
        #expect(try target.engine.find(MealEntry.self, lunch.id)?.value == lunch)
        #expect(try target.engine.find(MealEntry.self, typed.id)?.value == typed)
    }

    /// Two equal portions that the file itself lists separately are two portions.
    @Test func entriesFromTheFileAreNotTwinsOfEachOther() throws {
        let bench = Workbench()
        let first = Sample.fishMeal(200, "2026-12-21", "13:00"), second = Sample.fishMeal(200, "2026-12-21", "13:20")
        try bench.save(first, second)
        let file = try bench.export().encoded()
        let target = Workbench()
        try target.save(first)
        #expect(try target.preview(file).status(of: second.id) == .new)
    }

    @Test func vagueTimesCompareByMealOrDay() throws {
        func status(_ mine: (String, MealSlot, TimePrecision), _ theirs: (String, MealSlot, TimePrecision)) throws
            -> ImportPreview.Status? {
            func meal(_ value: (String, MealSlot, TimePrecision)) -> MealEntry {
                var meal = Sample.fishMeal(200, "2026-12-21", value.0)
                meal.slot = value.1
                meal.timePrecision = value.2
                return meal
            }
            let source = Workbench(), target = Workbench()
            let imported = meal(theirs)
            try source.save(imported)
            try target.save(meal(mine))
            return try target.preview(source.export().encoded()).status(of: imported.id)
        }
        #expect(try status(("13:00", .lunch, .exact), ("14:30", .lunch, .exact)) == .possibleDuplicate)
        #expect(try status(("13:00", .lunch, .exact), ("14:31", .lunch, .exact)) == .new)
        #expect(try status(("13:00", .lunch, .mealSlot), ("15:50", .lunch, .exact)) == .possibleDuplicate)
        #expect(try status(("13:00", .lunch, .mealSlot), ("13:10", .snack, .exact)) == .new)
        #expect(try status(("08:00", .breakfast, .exact), ("12:00", .lunch, .dayOnly)) == .possibleDuplicate)
    }

    @Test func equalWeightOnTheSameDayIsPossiblyTheSameReading() throws {
        let source = Workbench(), target = Workbench()
        let same = Sample.weight("82.4", "2026-12-21", "07:10"), other = Sample.weight("82.5", "2026-12-20")
        try source.save(same, other)
        try target.save(Sample.weight("82.40", "2026-12-21", "22:00", source: .health), Sample.weight("82.4", "2026-12-20"))
        let preview = try target.preview(source.export().encoded())
        #expect(preview.status(of: same.id) == .possibleDuplicate)
        #expect(preview.status(of: other.id) == .new)
    }

    /// The same shake prepared on two phones: neither the shake nor its half may appear twice.
    @Test func aBatchNotedTwiceIsFoundToo() throws {
        let source = Workbench(), target = Workbench()
        for bench in [source, target] {
            let shake = Sample.shake(createdAt: at("2026-12-21", "19:00"))
            try bench.commit(try bench.editor.createBatch(shake, portions: [Sample.half(of: shake, "2026-12-21", "20:00")]))
        }
        #expect(try target.preview(source.export().encoded()).statuses == [.possibleDuplicate: 2])
        #expect(try target.importing(source.export().encoded()) == nil)
        #expect(try target.energy(.day, "2026-12-21") == 165)
    }

    /// Both phones finished the same shake, at different times. It cannot be eaten one and a half times.
    @Test func portionsOfAFinishedBatchAreLeftOut() throws {
        let shake = Sample.shake(createdAt: at("2026-12-21", "19:00"))
        let first = Sample.half(of: shake, "2026-12-21", "20:00")
        let here = Workbench(), there = Workbench()
        for bench in [here, there] { try bench.commit(try bench.editor.createBatch(shake, portions: [first])) }
        let mine = Sample.half(of: shake, "2026-12-22", "09:00"), elsewhere = Sample.half(of: shake, "2026-12-23", "09:00")
        try here.save(mine)
        try there.save(elsewhere)

        let file = try there.export().encoded()
        let preview = try here.preview(file), item = try #require(preview.items.first { $0.id == elsewhere.key })
        #expect(item.status == .exceedsBatch && item.mine?.key == shake.key)
        #expect(try preview.transaction() == nil)
        #expect(throws: ImportError.exceedsBatch(shake.key), "Insisting does not make the shake any bigger") {
            try preview.transaction([elsewhere.key: .takeImported])
        }
        // Once the half noted here is taken back, there is room for the other one.
        try here.commit(try here.editor.setState(mealID: mine.id, to: .voided))
        try here.importing(file, [elsewhere.key: .takeImported])
        #expect(try here.editor.ledger(for: shake).available == 0)
        // Where half is still left, the other half arrives normally.
        let third = Workbench()
        try third.commit(try third.editor.createBatch(shake, portions: [first]))
        try third.importing(file)
        #expect(try third.editor.ledger(for: shake).available == 0)
        #expect(try third.energy(.week, "2026-12-21") == 330)
    }

    /// The other version of a portion can be the one that does not fit.
    @Test func aBiggerPortionNeedsRoomToo() throws {
        let shake = Sample.shake(createdAt: at("2026-12-21", "19:00")), shared = Sample.half(of: shake, "2026-12-21", "20:00")
        let here = Workbench(), there = Workbench()
        for bench in [here, there] { try bench.commit(try bench.editor.createBatch(shake, portions: [shared])) }
        try there.commit(try there.editor.setPortion(
            mealID: shared.id, componentID: shared.components[0].id, to: EnteredQuantity(1, .batch, fraction: Rational(3, 4))
        ))
        let file = try there.export().encoded()
        try here.save(Sample.half(of: shake, "2026-12-22", "09:00"))
        #expect(throws: ImportError.exceedsBatch(shake.key)) {
            try here.preview(file).transaction([shared.key: .takeImported])
        }
        #expect(try here.importing(file) == nil)
    }

    /// Half was poured away here and drunk on the other phone. The version here counts until the person decides otherwise.
    @Test func whatWasThrownAwayHereIsGone() throws {
        let shake = Sample.shake(createdAt: at("2026-12-21", "19:00")), shared = Sample.half(of: shake, "2026-12-21", "20:00")
        let here = Workbench(), there = Workbench()
        for bench in [here, there] { try bench.commit(try bench.editor.createBatch(shake, portions: [shared])) }
        try here.commit(try here.editor.discard(batchID: shake.id, fraction: Rational(1, 2), reason: .spoiled, expecting: 1))
        let elsewhere = Sample.half(of: shake, "2026-12-22", "09:00")
        try there.commit(try there.editor.add([elsewhere]))

        let file = try there.export().encoded(), preview = try here.preview(file)
        #expect(preview.status(of: elsewhere.id) == .exceedsBatch && preview.status(of: shake.id) == .conflict)
        #expect(try preview.transaction() == nil)
        #expect(throws: ImportError.exceedsBatch(shake.key)) { try preview.transaction([elsewhere.key: .takeImported]) }
        try here.importing(file, [elsewhere.key: .takeImported, shake.key: .takeImported])
        #expect(try here.editor.ledger(for: shake).available == 0)
        #expect(try here.energy(.week, "2026-12-21") == 330)
    }

    /// Some faulty version let the same shake be eaten twice. The rest of that diary is still worth having.
    @Test func anOverdrawnBatchInTheFileDoesNotBlockTheImport() throws {
        let shake = Sample.shake(createdAt: at("2026-12-21", "19:00")), source = Workbench(), target = Workbench()
        let halves = [("2026-12-21", "20:00"), ("2026-12-22", "09:00"), ("2026-12-23", "09:00")].map { Sample.half(of: shake, $0, $1) }
        try source.save(shake)
        for half in halves { try source.save(half) }
        let file = try source.export().encoded()
        #expect(try target.preview(file).status(of: halves[2].id) == .exceedsBatch)
        try target.importing(file)
        #expect(try target.editor.ledger(for: shake).available == 0)
        #expect(try target.engine.fetch(MealEntry.self).count == 2)
    }

    /// Two phones eat from the same pots. Whatever is chosen, the import is refused or no pot gives more than it held.
    @Test func mergingNeverOverdrawsABatch() throws {
        var refused = 0, merged = 0
        for seed in 0..<40 {
            var generator = SeededGenerator(seed: seed)
            let first = Workbench(now: at("2026-12-24", "20:00")), second = Workbench(now: at("2026-12-24", "20:00"))
            let pots = (1...3).map { Sample.shake(createdAt: at("2026-12-2\($0)", "07:00")) }
            for pot in pots { try first.save(pot) }
            for _ in 0..<3 { try first.eatOrCorrect(pots, using: &generator) }
            try second.importing(first.export().encoded())
            for bench in [first, second] {
                for _ in 0..<5 { try bench.eatOrCorrect(pots, using: &generator) }
            }

            let preview = try second.preview(first.export().encoded())
            func overdrawn() throws -> [Batch] {
                try second.engine.fetch(Batch.self).map(\.value).filter { try second.editor.ledger(for: $0).available.isNegative }
            }
            let isAnythingNew = try preview.transaction() != nil
            #expect(isAnythingNew == !preview.accepted().isEmpty, "The default choices always work")
            var choices: [RecordKey: ImportChoice] = [:]
            for item in preview.items { choices[item.id] = Bool.random(using: &generator) ? .takeImported : .keepMine }
            do {
                guard let transaction = try preview.transaction(choices) else { continue }
                try second.engine.apply(transaction)
                merged += 1
            } catch ImportError.exceedsBatch(let batch) {
                refused += 1
                #expect(pots.map(\.key).contains(batch))
            }
            #expect(try overdrawn().isEmpty, "Seed \(seed)")
        }
        #expect(refused > 5 && merged > 5, "\(refused) refused, \(merged) merged")
    }

    // MARK: Days

    /// American labels count the fibre as carbohydrate, and the first version kept the number as it was printed. A day from
    /// then shows here what it showed there.
    @Test func foodFromAnEarlyFileKeepsItsNumbers() throws {
        let archive = try DiaryArchive(reading: Data(EarlyArchive.text.utf8)), target = Workbench(now: at("2026-12-20", "07:00"))
        try target.importing(Data(EarlyArchive.text.utf8))
        let saturday = try #require(try target.ledger(.week, "2026-12-19").days.first { $0.date == day("2026-12-19") })
        #expect(saturday.isMarkedComplete && saturday.totals[.energy].knownValue == "295.5")
        #expect(saturday.totals[.carbohydrate].knownValue == "43.25" && saturday.totals[.fiber].knownValue == "5.05")
        let flakes = try #require(try target.engine.fetch(FoodItem.self).first).value.snapshot
        #expect(flakes.carbohydrateConvention == .total && flakes.nutrients[.totalCarbohydrate] == nil)
        #expect(try target.engine.find(Preferences.self, Preferences.recordID)?.value.profile.goalWeightKilograms == 75)
        // On its way through this version nothing of it is written differently.
        let kinds: Set<RecordKind> = [.meal, .food, .recipe, .batch, .habit, .dayReview, .weight, .goal, .goalOverride, .product, .dose, .stock]
        func payloads(_ archive: DiaryArchive) -> [RecordKey: Data] {
            Dictionary(uniqueKeysWithValues: archive.records.filter { kinds.contains($0.key.kind) }.map { ($0.key, $0.payload) })
        }
        #expect(try payloads(DiaryArchive(reading: target.export().encoded())) == payloads(archive))
        #expect(try target.importing(target.export().encoded()) == nil)
    }

    /// "Fully logged" is a statement about the food of that day. Without it the day would count as 0 kcal.
    @Test func aCompleteDayStaysOutWithoutItsFood() throws {
        let source = Workbench()
        let breakfast = Sample.fishMeal(100, "2026-12-20", "09:00"), lunch = Sample.fishMeal(200, "2026-12-20", "13:00")
        try source.save(breakfast, lunch, Sample.fishMeal(300, "2026-12-20", "19:00", state: .planned))
        // Nothing eaten on Saturday is a real zero, and Friday was never complete.
        try source.save(DayReview(date: day("2026-12-20"), intakeComplete: true), DayReview(date: day("2026-12-19"), intakeComplete: true),
                        DayReview(date: day("2026-12-18"), intakeComplete: false, note: "Гості"))
        let file = try source.export().encoded(), sunday = RecordKey(.dayReview, DayReview.id(for: day("2026-12-20")))
        func complete(_ bench: Workbench) throws -> [String] { try bench.ledger(.week, "2026-12-20").completeDays.map(\.date.iso) }

        for left in [[breakfast.key, lunch.key], [lunch.key]] {
            let target = Workbench(), choices = Dictionary(uniqueKeysWithValues: left.map { ($0, ImportChoice.keepMine) })
            #expect(try target.preview(file).heldBack(choices) == [sunday: .meal])
            try target.importing(file, choices)
            #expect(try complete(target) == ["2026-12-19"])
            #expect(try target.engine.fetch(DayReview.self).count == 2)
            #expect(try target.engine.fetch(DayReview.self).compactMap(\.value.note) == ["Гості"], "A note needs no food")
        }
        // A lunch that was typed in here again stands for the one in the file.
        let target = Workbench()
        try target.save(Sample.fishMeal(200, "2026-12-20", "13:20"))
        #expect(try target.preview(file).status(of: lunch.id) == .possibleDuplicate && target.preview(file).heldBack().isEmpty)
        try target.importing(file)
        #expect(try complete(target) == ["2026-12-19", "2026-12-20"] && target.energy(.day, "2026-12-20") == 390)
    }

    /// The date of a mark is a date in the zone of the file, and so is the food that belongs to it.
    @Test func theFoodOfADayIsFoundInTheZoneOfTheFile() throws {
        var source = Workbench()
        source.calendar = ReportingCalendar(zoneID: "Europe/London")
        let late = Sample.meal([MealComponent(food: Sample.fish, quantity: EnteredQuantity(100, .gram))], at: at("2026-12-20", "23:30", source.calendar))
        try source.save(late)
        try source.save(DayReview(date: day("2026-12-20"), intakeComplete: true))
        #expect(try Workbench().preview(source.export().encoded()).heldBack([late.key: .keepMine]).values.map(\.self) == [.meal])
    }

    /// When two zones meet, one side gets other dates: the diary here when the settings of the file are
    /// taken, the records of the file when they are not.
    @Test func aFileFromAnotherZoneNamesTheRecordsThatChangeTheirDate() throws {
        let london = ReportingCalendar(zoneID: "Europe/London")
        var source = Workbench(), settings = Preferences()
        source.calendar = london
        settings.reportingZoneID = london.zoneID
        try source.save(settings)
        let supper = Sample.fishMeal(100, "2026-12-20", "23:30"), latest = Sample.meal(supper.components, at: at("2026-12-20", "23:30", london))
        try source.save(supper, latest)

        let target = Workbench(), midnight = Sample.fishMeal(200, "2026-12-21", "00:30"), weight = Sample.weight(82, "2026-12-21", "00:45")
        try target.save(Preferences())
        try target.save(midnight, Sample.fishMeal(200, "2026-12-21", "00:40", state: .voided), Sample.fishMeal(200, "2026-12-21"))
        try target.save(weight)
        let preview = try target.preview(source.export().encoded())

        let stays = try #require(preview.zoneChange())
        #expect(stays.zoneID == "Europe/Kyiv" && stays.otherZoneID == "Europe/London" && !stays.isTaken)
        #expect(stays.moves.map(\.id) == [latest.key] && stays.days == [day("2026-12-20"), day("2026-12-21")])
        #expect(preview.zoneChange([latest.key: .keepMine])?.moves == [])

        let taken = try #require(preview.zoneChange([settings.key: .takeImported]))
        #expect(taken.zoneID == "Europe/London" && taken.isTaken && taken.moves.map(\.id) == [midnight.key, weight.key])
        #expect(taken.moves.allSatisfy { $0.from == day("2026-12-21") && $0.to == day("2026-12-20") })
        #expect(try target.preview(target.export().encoded()).zoneChange() == nil)
        // A file with the settings alone moves records too.
        #expect(try target.preview(source.export([.preferences]).encoded()).zoneChange([settings.key: .takeImported])?.moves.count == 2)
    }

    // MARK: Goals

    /// Another diary's goals may fill the days before the first goal here and nothing else.
    @Test func importedGoalsNeverChangeTargetsAlreadySet() throws {
        let source = Workbench(), target = Workbench()
        let early = Sample.goal(2500, from: "2026-11-01"), late = Sample.goal(1800, from: "2026-12-15")
        let weekly = Sample.goal(15_000, from: "2026-11-02", period: .week)
        let steps = Sample.goal(8000, from: "2026-12-15", metric: .steps)
        let party = GoalOverride(metric: .energyIntake, period: .day, start: day("2026-12-24"), target: GoalTarget(.atMost, 4000))
        let walk = GoalOverride(metric: .steps, period: .day, start: day("2026-12-24"), target: GoalTarget(.atLeast, 9000))
        try source.save(early, late, weekly, steps)
        try source.save(party, walk)
        try target.save(Sample.goal(2200, from: "2026-12-01"))

        let file = try source.export().encoded()
        let preview = try target.preview(file)
        for id in [late.id, weekly.id, party.id] {
            #expect(preview.status(of: id) == .changesPlan)
            #expect(preview.items.first { $0.id.id == id }?.mine?.key.kind == .goal, "The goal it would replace is shown")
        }
        for id in [early.id, steps.id, walk.id] { #expect(preview.status(of: id) == .new) }

        let before = try target.goals
        try target.importing(file)
        let after = try target.goals
        for offset in 0..<60 {
            let date = day("2026-12-01").adding(days: offset)
            #expect(after.dailyTarget(.energyIntake, on: date) == before.dailyTarget(.energyIntake, on: date))
        }
        let month = kyiv.month(containing: day("2026-12-01"))
        #expect(after.periodTarget(.energyIntake, period: .month, range: month)
            == before.periodTarget(.energyIntake, period: .month, range: month))
        #expect(after.dailyTarget(.energyIntake, on: day("2026-11-30"))?.value == 2500)
        #expect(after.dailyTarget(.steps, on: day("2026-12-24"))?.value == 9000)
    }

    /// A goal set today during onboarding wins over one from the same day in the backup, so that one changes nothing.
    @Test func anOlderGoalForTheSameStartChangesNothing() throws {
        let source = Workbench(), target = Workbench()
        var backup = Sample.goal(2500, from: "2026-12-21"), current = Sample.goal(2200, from: "2026-12-21")
        backup.createdAt = at("2026-12-21", "08:00")
        current.createdAt = at("2026-12-21", "09:00")
        try source.save(backup)
        try target.save(current)
        #expect(try target.preview(source.export().encoded()).status(of: backup.id) == .new)
        try target.importing(source.export().encoded())
        #expect(try target.goals.dailyTarget(.energyIntake, on: day("2026-12-22"))?.value == 2200)
        // The other way round the imported one would take over.
        #expect(try source.preview(target.export([.goals]).encoded()).status(of: current.id) == .changesPlan)
    }

    // MARK: Problems

    @Test func aDamagedRecordNeedsConsentBeforeTheRestIsImported() throws {
        let source = Workbench(), target = Workbench()
        let good = Sample.weight(82, "2026-12-21")
        try source.save(good)
        // Stored by some faulty version, and noticed only when it is read.
        try source.save(OtherRecord<FoodKind>(text: "x"))
        let preview = try target.preview(source.export().encoded())
        #expect(preview.problems.map(\.reason) == [.undecodable])
        #expect(throws: ImportError.problemsNotAccepted(1)) { try preview.transaction() }
        try target.engine.apply(#require(try preview.transaction(skippingProblems: true)))
        #expect(try target.payloads().keys.map(\.kind) == [.weight])
    }

    /// Whoever adds a record type has to teach the import to check it.
    @Test func everyExportedKindIsChecked() {
        #expect(RecordKind.allCases.filter { ArchiveSection($0) != nil && RecordTypes.byKind[$0] == nil } == [])
    }

    /// Until that happens its records pass through as they are, index and unusual numbers included.
    @Test func aKindWithoutATypeIsLeftAsItIs() throws {
        let bench = Workbench()
        let note = OtherRecord<MessageKind>(text: "Два яйця", instant: at("2026-12-21", "08:00"), owner: UUID(), links: [UUID(), UUID()])
        try bench.save(note)
        let before = try #require(try bench.engine.envelopes(of: .message).first)
        #expect(try RecordTypes.checked(before) == before)
        try bench.change(OtherRecord<MessageKind>.self, note.id) { $0.text = "Три яйця" }
        let after = try #require(try bench.engine.envelopes(of: .message).first)
        #expect(RecordTypes.haveSameContent(before, before) && !RecordTypes.haveSameContent(before, after))
    }
}

private enum FoodKind: OtherKind { static let kind = RecordKind.food }

extension Workbench {
    /// One random change to what was eaten. What the editor would refuse changes nothing.
    fileprivate func eatOrCorrect(_ pots: [Batch], using generator: inout SeededGenerator) throws {
        let share = EnteredQuantity(1, .batch, fraction: Rational(Int.random(in: 1...3, using: &generator), 4))
        let meals = try engine.fetch(MealEntry.self).map(\.value).sorted { $0.instant < $1.instant }
        let change: ChangePreview?
        switch Int.random(in: 0..<6, using: &generator) {
        case 0...3:
            let time = at("2026-12-24", "08:00").addingTimeInterval(Double(Int.random(in: 0..<40_000, using: &generator)))
            let portion = DiaryEditor.component(of: pots.randomElement(using: &generator)!, share)
            change = try? editor.add([Sample.meal([portion], at: time)])
        case 4:
            change = meals.randomElement(using: &generator).flatMap { meal in
                try? editor.setPortion(mealID: meal.id, componentID: meal.components[0].id, to: share)
            }
        default: change = meals.randomElement(using: &generator).flatMap { try? editor.setState(mealID: $0.id, to: .voided) }
        }
        if let change { try commit(change) }
    }
}
