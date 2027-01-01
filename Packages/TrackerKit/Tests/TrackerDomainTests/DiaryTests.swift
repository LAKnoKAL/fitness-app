import Foundation
import Testing
@testable import TrackerDomain

@Suite struct DiaryTests {
    /// The first demo from START-HERE: 200 g of the 500 g fish pack, edit to 100 g, undo.
    @Test func fishDemo() throws {
        let bench = Workbench()
        let meal = Sample.meal([MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))],
                               at: at("2026-12-21", "13:00"))
        #expect(try bench.energy(.day, "2026-12-21") == nil)
        let logged = try bench.editor.add(meal, as: .consumed)
        #expect(logged.days.map(\.date) == [day("2026-12-21")])
        #expect(try bench.energy(.day, "2026-12-21") == nil, "A preview must not write")
        try bench.commit(logged)
        for period in ReportPeriod.allCases { #expect(try bench.energy(period, "2026-12-21") == 260) }

        let edit = try bench.editor.setPortion(
            mealID: meal.id, componentID: meal.components[0].id, to: EnteredQuantity(100, .gram), expecting: 1
        )
        #expect(edit.days.first?.change(in: .energy) == -130)
        let receipt = try bench.commit(edit)
        for period in ReportPeriod.allCases { #expect(try bench.energy(period, "2026-12-21") == 130) }
        #expect(try bench.engine.latestUndoable()?.id == receipt.operation.id)

        try bench.engine.undo(receipt.operation.id)
        for period in ReportPeriod.allCases { #expect(try bench.energy(period, "2026-12-21") == 260) }
        #expect(try bench.engine.find(MealEntry.self, meal.id)?.value.components == meal.components)
        #expect(try bench.engine.latestUndoable()?.action == .logMeal)
    }

    @Test func onlyConfirmedFoodCounts() throws {
        let bench = Workbench()
        let component = MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))
        for state in [MealState.draft, .proposed, .planned] {
            let meal = Sample.meal([component], at: at("2026-12-21", "13:00"), state: state)
            try bench.commit(try bench.editor.add([meal]))
        }
        #expect(try bench.energy(.day, "2026-12-21") == nil)
        let ledger = try bench.ledger(.day, "2026-12-21")
        #expect(ledger.days[0].planned.count == 1)
        #expect(ledger.days[0].plannedTotals[.energy].known == 260)
        #expect(MealState.voided.canBecome(.consumed) == false)
    }

    /// "Половину випив ввечері, решту доп'ю завтра", then the milk turns out to be a different one.
    @Test func splitShakeAcrossTwoDays() throws {
        let bench = Workbench()
        let batch = Sample.shake(createdAt: at("2026-12-21", "19:00"))
        let half = EnteredQuantity(1, .batch, fraction: Rational(1, 2))
        let tonight = Sample.meal([DiaryEditor.component(of: batch, half)], at: at("2026-12-21", "20:00"), slot: .dinner)
        let tomorrow = Sample.meal([DiaryEditor.component(of: batch, half)], at: at("2026-12-22", "09:00"),
                                   slot: .breakfast, state: .planned)
        try bench.commit(try bench.editor.createBatch(batch, portions: [tonight, tomorrow]))
        #expect(try bench.energy(.day, "2026-12-21") == 165)
        #expect(try bench.energy(.day, "2026-12-22") == nil)
        #expect(try bench.energy(.week, "2026-12-21") == 165)
        #expect(try bench.editor.ledger(for: batch).available == Rational(1, 2))
        #expect(try bench.editor.ledger(for: batch).unreserved == 0)

        bench.clock.now = at("2026-12-22", "09:30")
        try bench.commit(try bench.editor.confirmPlan(mealID: tomorrow.id))
        #expect(try bench.energy(.day, "2026-12-22") == 165)
        #expect(try bench.energy(.week, "2026-12-21") == 330)

        // Correct the milk once: both days change, fractions stay halves.
        var corrected = batch
        corrected.ingredients[1].setFood(Sample.food("Молоко 2%", [50, "3.4", 2, "4.8"], basis: .per100ml))
        let preview = try bench.editor.editBatch(corrected, expecting: 1)
        #expect(preview.days.map(\.date) == [day("2026-12-21"), day("2026-12-22")])
        #expect(preview.days.map { $0.change(in: .energy) } == [35, 35])
        let receipt = try bench.commit(preview)
        #expect(try bench.energy(.week, "2026-12-21") == 400)
        #expect(try bench.editor.ledger(for: corrected).available == 0)
        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.energy(.week, "2026-12-21") == 330)
        #expect(try bench.engine.find(Batch.self, batch.id)?.value == batch)
    }

    /// S18: half is gone, then three quarters are requested.
    @Test func batchCannotBeOverAllocated() throws {
        let bench = Workbench()
        let batch = Sample.shake(createdAt: at("2026-12-21", "19:00"))
        func portion(_ numerator: Int, _ denominator: Int, _ state: MealState) -> MealEntry {
            Sample.meal([DiaryEditor.component(of: batch, EnteredQuantity(1, .batch, fraction: Rational(numerator, denominator)))],
                        at: at("2026-12-21", "20:00"), state: state)
        }
        try bench.commit(try bench.editor.createBatch(batch, portions: [portion(1, 2, .consumed)]))
        #expect(throws: DiaryError.exceedsBatch(batchID: batch.id, requested: Rational(3, 4), available: Rational(1, 2))) {
            _ = try bench.editor.add(portion(3, 4, .proposed), as: .consumed)
        }
        #expect(throws: DiaryError.self) { _ = try bench.editor.add(portion(3, 4, .proposed), as: .planned) }
        try bench.commit(try bench.editor.add(portion(1, 4, .proposed), as: .planned))
        // The rest is there, but a plan holds some of it.
        #expect(throws: DiaryError.reservedByPlan(batchID: batch.id, free: Rational(1, 4))) {
            _ = try bench.editor.add(portion(1, 2, .proposed), as: .planned)
        }
        // Eating into the reservation is allowed and flagged.
        #expect(try bench.editor.add(portion(1, 2, .proposed), as: .consumed).overReserved == Rational(1, 4))
        // Spoiled leftovers count against the whole.
        let discard = try bench.editor.discard(batchID: batch.id, fraction: Rational(1, 2), reason: .spoiled, expecting: 1)
        #expect(discard.overReserved == Rational(1, 4))
        try bench.commit(discard)
        #expect(throws: DiaryError.self) { _ = try bench.editor.add(portion(1, 100, .proposed), as: .consumed) }
        #expect(try bench.energy(.day, "2026-12-21") == 165)
    }

    /// A plate from a photo: 150 to 300 g of fish, fried in oil nobody saw. Half of it is no more certain than the whole.
    @Test func portionsCarryWhatTheWholeTakesForGranted() throws {
        let bench = Workbench()
        let plate = Sample.meal([
            MealComponent(
                food: Sample.fish, quantity: EnteredQuantity(200, .gram, low: 150, high: 300),
                evidence: QuantityEvidence(.visualEstimate), assumptions: ["fryingOil"]
            ),
            MealComponent(food: Sample.powder, quantity: EnteredQuantity(40, .gram), assumptions: ["fryingOil", "portion"]),
        ], at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.add(plate, as: .consumed))
        try bench.commit(try bench.editor.split(
            mealID: plate.id, into: PortionSplit(eaten: Rational(1, 2), rest: .init(instant: at("2026-12-22", "13:00"), slot: .lunch))
        ))
        func portions() throws -> [MealComponent] { try bench.engine.fetch(MealEntry.self).flatMap(\.value.components) }
        for portion in try portions() {
            #expect(portion.contribution?[.energy]?.value == 205 && portion.portion.resolved?.isEstimate == true)
            #expect(portion.contributionRange?.low[.energy]?.value == "172.5" && portion.contributionRange?.high[.energy]?.value == 270)
            #expect(portion.assumptions == ["fryingOil", "portion"])
        }
        // Weighed afterwards: the estimate is gone from every portion, and so are its limits.
        let batch = try #require(try bench.engine.fetch(Batch.self).first)
        var weighed = batch.value
        weighed.ingredients[0] = MealComponent(id: weighed.ingredients[0].id, food: Sample.fish, quantity: EnteredQuantity(250, .gram))
        try bench.commit(try bench.editor.editBatch(weighed, expecting: batch.revision))
        for portion in try portions() {
            #expect(portion.contribution?[.energy]?.value == "237.5" && portion.portion.resolved?.isEstimate == false)
            #expect(portion.contributionRange == nil)
        }
        // Another share, entered by hand, stays part of the same uncertain whole.
        try bench.commit(try bench.editor.editBatch(batch.value, expecting: 2))
        let id = plate.id, part = try #require(try bench.engine.find(MealEntry.self, id)?.value.components.first)
        try bench.commit(try bench.editor.setPortion(mealID: id, componentID: part.id, to: EnteredQuantity(1, .batch, fraction: Rational(1, 4))))
        let quarter = try #require(try bench.engine.find(MealEntry.self, id)?.value.components.first)
        #expect(quarter.contributionRange?.high[.energy]?.value == 135 && quarter.assumptions == ["fryingOil", "portion"])
    }

    /// Both halves went from 165 to 120 when the milk was corrected. The first version of one of them knows the old milk.
    @Test func anOlderVersionOfAPortionComesBackAsPartOfTheBatchAsItIs() throws {
        let bench = Workbench()
        let batch = Sample.shake(createdAt: at("2026-12-21", "18:00"))
        func half(_ time: String) -> MealEntry {
            Sample.meal([DiaryEditor.component(of: batch, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))], at: at("2026-12-21", time))
        }
        let first = half("19:00"), second = half("20:00")
        try bench.commit(try bench.editor.createBatch(batch, portions: [first, second]))
        var corrected = batch
        corrected.ingredients[1].setPortion(EnteredQuantity(250, .milliliter))
        try bench.commit(try bench.editor.editBatch(corrected, expecting: 1))
        let original = try bench.engine.history(of: MealEntry.self, first.id)[0].record.value
        #expect(throws: DiaryError.nothingToChange) { try bench.editor.replace(original, expecting: 2) }

        try bench.commit(try bench.editor.setPortion(
            mealID: first.id, componentID: first.components[0].id, to: EnteredQuantity(1, .batch, fraction: Rational(1, 4))
        ))
        try bench.commit(try bench.editor.replace(original, expecting: 3))
        #expect(try bench.energy(.day, "2026-12-21") == 240, "Two halves are the whole again")
    }

    /// "Борщ 300 г" is estimated from what a borscht usually holds. Half of it, and the pot it is part of, are estimates too.
    @Test func partsOfAnEstimatedDishKeepItsRange() throws {
        let borscht = FoodSnapshot(
            name: "Борщ", basis: Measure(300, .gram), nutrients: NutrientVector(energy: 224, protein: 9, fat: 11, carbohydrate: 21),
            state: .asPrepared, source: FoodSource(kind: .estimate), energyRange: 150...320
        )
        let bread = MealComponent(food: Sample.food("Хліб", [250, 8, 2, 48]), quantity: EnteredQuantity(100, .gram))
        let pot = Batch(name: "Обід", createdAt: at("2026-12-21", "12:00"), zoneID: "Europe/Kyiv", ingredients: [
            MealComponent(food: borscht, quantity: EnteredQuantity(300, .gram), assumptions: ["hidden_oil"]), bread,
        ])
        let half = DiaryEditor.component(of: pot, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))
        #expect(half.contribution?[.energy]?.value == 237 && half.portion.resolved?.isEstimate == true)
        #expect(half.contributionRange?.low[.energy]?.value == 200 && half.contributionRange?.high[.energy]?.value == 285)
        #expect(half.assumptions == ["hidden_oil"])
        // Taken from the weighed pot as a food of its own, without the batch, it still says so.
        #expect(pot.snapshot.energyRange == 400...570 && pot.assumptions == ["hidden_oil"])
        #expect(half.again().contributionRange?.high[.energy]?.value == 285)
        let known = Batch(name: "Хліб", createdAt: at("2026-12-21", "12:00"), zoneID: "Europe/Kyiv", ingredients: [bread])
        #expect(known.snapshot.energyRange == nil && DiaryEditor.component(of: known, EnteredQuantity(1, .batch)).portion.resolved?.isEstimate == false)
    }

    /// "≈ 200 г" from a photo, without limits. Neither the pot it goes into nor the next day turns it into a weighed amount.
    @Test func anAmountJudgedFromAPictureStaysJudged() {
        let seen = MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram), evidence: QuantityEvidence(.visualEstimate))
        #expect(seen.again().portion.evidence.source == .visualEstimate)
        let pot = Batch(name: "Риба", createdAt: at("2026-12-21", "12:00"), zoneID: "Europe/Kyiv", ingredients: [seen])
        let half = DiaryEditor.component(of: pot, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))
        #expect(half.portion.resolved?.isEstimate == true && half.contributionRange == nil)
    }

    /// The weight of the whole was stated for one portion. Correcting an ingredient does not forget it.
    @Test func aWeightStatedForOnePortionSurvivesACorrectionOfTheBatch() throws {
        let bench = Workbench()
        let pot = Batch(name: "Плов", createdAt: at("2026-12-21", "12:00"), zoneID: "Europe/Kyiv", ingredients: [
            MealComponent(food: Sample.fish, quantity: EnteredQuantity(600, .gram)),
        ])
        try bench.commit(try bench.editor.createBatch(pot))
        let weighed = try #require(pot.snapshot.answering(.batchYield, with: 800, entered: .gram))
        let plate = Sample.meal(
            [MealComponent(food: weighed, quantity: EnteredQuantity(200, .gram), link: .batch(pot.id))], at: at("2026-12-21", "13:00")
        )
        try bench.commit(try bench.editor.add(plate, as: .consumed))
        #expect(try bench.energy(.day, "2026-12-21") == 195)
        var corrected = pot
        corrected.ingredients[0].setPortion(EnteredQuantity(400, .gram))
        try bench.commit(try bench.editor.editBatch(corrected, expecting: 1))
        #expect(try bench.energy(.day, "2026-12-21") == 130)
        // A weight that the batch itself had and has no longer is another matter: a share in grams means nothing then.
        corrected.yield = BatchYield(Measure(800, .gram), isMeasured: true)
        try bench.commit(try bench.editor.editBatch(corrected, expecting: 2))
        let other = Sample.meal([DiaryEditor.component(of: corrected, EnteredQuantity(100, .gram))], at: at("2026-12-21", "14:00"))
        try bench.commit(try bench.editor.add(other, as: .consumed))
        corrected.yield = .undivided
        #expect(throws: DiaryError.batchPortionUnresolved(.missing(.batchYield))) { try bench.editor.editBatch(corrected, expecting: 3) }
    }

    @Test func gramsFromAWeighedPot() throws {
        let bench = Workbench()
        let pot = Batch(name: "Плов", createdAt: at("2026-12-21", "12:00"), zoneID: "Europe/Kyiv", ingredients: [
            MealComponent(food: Sample.food("Усі інгредієнти", [900, 90, 24, 81], basis: Measure(1, .serving)),
                          quantity: EnteredQuantity(1, .serving)),
        ], yield: BatchYield(Measure(600, .gram), isMeasured: true))
        let plate = Sample.meal([DiaryEditor.component(of: pot, EnteredQuantity(200, .gram))], at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.createBatch(pot, portions: [plate]))
        #expect(try bench.energy(.day, "2026-12-21") == 300)
        #expect(try bench.editor.ledger(for: pot).available == Rational(2, 3))
        // Correcting the yield keeps the 200 g and changes the share.
        var reweighed = pot
        reweighed.yield = BatchYield(Measure(800, .gram), isMeasured: true)
        try bench.commit(try bench.editor.editBatch(reweighed, expecting: 1))
        #expect(try bench.energy(.day, "2026-12-21") == 225)
    }

    /// S08: "Відміни соус" removes one component once, and undo restores the exact snapshot.
    @Test func removeSauceThenUndo() throws {
        let bench = Workbench()
        let meal = Sample.meal([
            MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram)),
            MealComponent(food: Sample.food("Соус", [300, 1, 30, 5]), quantity: EnteredQuantity(30, .gram)),
        ], at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.add(meal, as: nil ?? .consumed))
        #expect(try bench.energy(.month, "2026-12-01") == 350)
        let removal = try bench.editor.removeComponent(mealID: meal.id, componentID: meal.components[1].id)
        let receipt = try bench.commit(removal)
        #expect(try bench.engine.apply(removal.transaction).wasReplay)
        #expect(try bench.energy(.week, "2026-12-21") == 260)
        #expect(throws: DiaryError.self) {
            _ = try bench.editor.removeComponent(mealID: meal.id, componentID: meal.components[1].id)
        }
        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.engine.find(MealEntry.self, meal.id)?.value.components == meal.components)
    }

    @Test func removingTheLastComponentVoidsTheMeal() throws {
        let bench = Workbench()
        let meal = Sample.meal([MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))],
                               at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.add(meal, as: .consumed))
        try bench.commit(try bench.editor.removeComponent(mealID: meal.id, componentID: meal.components[0].id))
        #expect(try bench.engine.find(MealEntry.self, meal.id)?.value.state == .voided)
        #expect(try bench.energy(.day, "2026-12-21") == nil)
    }

    @Test func movingAPlanKeepsOneRecord() throws {
        let bench = Workbench()
        let plan = Sample.meal([MealComponent(food: Sample.food("Сібас", [124, "23.6", "2.6", 0]),
                                              quantity: EnteredQuantity(180, .gram))],
                               at: at("2026-12-21", "13:00"), state: .planned)
        try bench.commit(try bench.editor.add([plan]))
        try bench.commit(try bench.editor.move(mealID: plan.id, to: at("2026-12-21", "19:00"), slot: .dinner))
        try bench.commit(try bench.editor.confirmPlan(mealID: plan.id))
        let meals = try bench.engine.fetch(MealEntry.self)
        #expect(meals.count == 1)
        #expect(meals[0].value.slot == .dinner && meals[0].value.state == .consumed)
        #expect(try bench.energy(.day, "2026-12-21") == "223.2")
    }

    /// The button "eaten" on tomorrow's plan, tapped today, once counted for tomorrow.
    @Test func aPlanForLaterIsEatenNowWhenItIsConfirmed() throws {
        let bench = Workbench(now: at("2026-12-21", "17:00"))
        func plan(_ iso: String, _ time: String) throws -> UUID {
            let meal = Sample.meal(
                [MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))], at: at(iso, time), state: .planned
            )
            try bench.commit(try bench.editor.add([meal]))
            return meal.id
        }
        func eatenAt(_ id: UUID) throws -> Date? { try bench.engine.find(MealEntry.self, id)?.value.instant }
        let tomorrow = try plan("2026-12-22", "13:00"), lunch = try plan("2026-12-21", "13:00"), state = try plan("2026-12-23", "13:00")
        try bench.commit(try bench.editor.confirmPlan(mealID: tomorrow))
        #expect(try eatenAt(tomorrow) == at("2026-12-21", "17:00"))
        #expect(try bench.energy(.day, "2026-12-21") == 260 && bench.energy(.day, "2026-12-22") == nil)
        try bench.commit(try bench.editor.confirmPlan(mealID: lunch))
        #expect(try eatenAt(lunch) == at("2026-12-21", "13:00"), "What was planned for noon was eaten at noon")
        try bench.commit(try bench.editor.setState(mealID: state, to: .consumed))
        #expect(try eatenAt(state) == at("2026-12-21", "17:00"))
    }

    @Test func halfOfTomorrowsPlanIsEatenNow() throws {
        let bench = Workbench(now: at("2026-12-21", "17:00"))
        let plan = Sample.meal(
            [MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))], at: at("2026-12-22", "13:00"), state: .planned
        )
        try bench.commit(try bench.editor.add([plan]))
        try bench.commit(try bench.editor.split(
            mealID: plan.id, into: PortionSplit(eaten: Rational(1, 2), rest: .init(instant: at("2026-12-22", "13:00"), slot: .lunch))
        ))
        #expect(try bench.energy(.day, "2026-12-21") == 130 && bench.energy(.day, "2026-12-22") == nil)
        #expect(try bench.ledger(.day, "2026-12-22").days[0].plannedTotals[.energy].known == 130)
    }

    @Test func anEatenMealMovedAheadOfNowBecomesAPlan() throws {
        let bench = Workbench(now: at("2026-12-21", "20:00"))
        let meal = Sample.meal([MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))], at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.add(meal, as: .consumed))
        let ahead = try bench.editor.move(mealID: meal.id, to: at("2026-12-23", "13:00"), slot: .lunch)
        #expect(ahead.meals[0].after?.state == .planned && ahead.days.map { $0.change(in: .energy) } == [-260])
        try bench.commit(ahead)
        #expect(try bench.energy(.week, "2026-12-21") == nil)
        // Back in the past it stays a plan. Only the person knows whether it was eaten.
        try bench.commit(try bench.editor.move(mealID: meal.id, to: at("2026-12-20", "13:00"), slot: .lunch))
        #expect(try bench.engine.find(MealEntry.self, meal.id)?.value.state == .planned)
        let earlier = Sample.meal(meal.components, at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.add(earlier, as: .consumed))
        try bench.commit(try bench.editor.move(mealID: earlier.id, to: at("2026-12-20", "19:00"), slot: .dinner))
        #expect(try bench.energy(.day, "2026-12-20") == 260)
    }

    /// Lunch in London, noted by somebody who counts days in Kyiv.
    @Test func entriesKeepTheZoneThePersonWasIn() throws {
        var bench = Workbench(now: at("2026-12-21", "15:00"))
        let abroad = DiaryEditor(reader: bench.engine, calendar: kyiv, clock: bench.clock, zoneID: "Europe/London")
        func zone(_ id: UUID) throws -> String? { try bench.engine.find(MealEntry.self, id)?.value.zoneID }
        let parts = [Sample.fish, Sample.powder].map { MealComponent(food: $0, quantity: EnteredQuantity(100, .gram)) }
        let lunch = MealEntry(slot: .lunch, state: .proposed, instant: bench.clock.now, zoneID: kyiv.zoneID, components: parts)
        try bench.commit(try abroad.add(lunch, as: .consumed))
        // A correction made at home says nothing about where it was eaten.
        try bench.commit(try bench.editor.move(mealID: lunch.id, to: at("2026-12-21", "14:00"), slot: .lunch))
        #expect(try zone(lunch.id) == "Europe/London")
        #expect(try bench.ledger(.day, "2026-12-21").days[0].consumed.map(\.id) == [lunch.id])

        let taken = try abroad.takeAway([parts[0].id], from: lunch.id, to: at("2026-12-21", "19:00"), slot: .dinner)
        let plan = try #require(taken.meals.last?.after)
        #expect(plan.zoneID == "Europe/London")
        try bench.commit(taken)
        try bench.commit(try bench.editor.confirmPlan(mealID: plan.id))
        #expect(try zone(plan.id) == "Europe/Kyiv", "Planned there, eaten here")
        bench.calendar = ReportingCalendar(zoneID: "America/New_York")
        #expect(bench.editor.zoneID == "America/New_York", "Without a zone of the phone, the one of the diary counts")
    }

    @Test func movingAcrossMidnightUpdatesBothDays() throws {
        let bench = Workbench()
        let meal = Sample.meal([MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))],
                               at: at("2026-11-30", "23:59"), slot: .snack)
        try bench.commit(try bench.editor.add(meal, as: .consumed))
        let move = try bench.editor.move(mealID: meal.id, to: at("2026-12-01", "00:00"), slot: .snack)
        #expect(move.days.map { $0.change(in: .energy) } == [-260, 260])
        try bench.commit(move)
        #expect(try bench.energy(.month, "2026-11-30") == nil)
        #expect(try bench.energy(.month, "2026-12-01") == 260)
        #expect(try bench.energy(.week, "2026-12-01") == 260)
    }

    @Test func unknownStaysUnknown() throws {
        let bench = Workbench()
        let onlyCalories = Sample.food("Сирники", [197, nil, nil, nil])
        let mystery = MealComponent(food: Sample.fish, portion: .unknown(for: Sample.fish))
        let meal = Sample.meal([MealComponent(food: onlyCalories, quantity: EnteredQuantity(174, .gram)), mystery],
                               at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.add(meal, as: .consumed))
        let today = try bench.ledger(.day, "2026-12-21").days[0]
        #expect(today.energy == "342.78")
        #expect(today.totals[.energy].coverage == .partial)
        #expect(today.totals[.energy].completeValue == nil)
        #expect(today.totals[.protein].knownValue == nil)
        #expect(today.unresolvedComponents.map(\.id) == [mystery.id])
        // A day with an unresolved amount cannot be averaged even when marked complete.
        var review = DiaryTransaction(action: .reviewDay)
        try review.create(DayReview(date: day("2026-12-21"), intakeComplete: true))
        try bench.engine.apply(review)
        #expect(try bench.ledger(.day, "2026-12-21").completeDayMean == nil)
    }

    @Test func skippedMealIsNotAnUnloggedDay() throws {
        let bench = Workbench()
        try bench.commit(try bench.editor.add([Sample.meal([], at: at("2026-12-21", "09:00"), slot: .breakfast, state: .skipped)]))
        let week = try bench.ledger(.week, "2026-12-21")
        #expect(week[day("2026-12-21")]?.isUnlogged == false)
        #expect(week[day("2026-12-21")]?.energy == nil)
        #expect(week[day("2026-12-22")]?.isUnlogged == true)
        #expect(week[day("2026-12-21")]?.isComplete == false)
    }

    @Test func catalogueUpdateNeverRewritesHistory() throws {
        let bench = Workbench()
        var item = FoodItem(snapshot: Sample.fish)
        var save = DiaryTransaction(action: .saveFood)
        try save.create(item)
        try bench.engine.apply(save)
        let meal = Sample.meal([MealComponent(food: item.snapshot, quantity: EnteredQuantity(200, .gram), link: .food(item.id))],
                               at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.add(meal, as: .consumed))
        item.snapshot = Sample.food("Риба, новий рецепт", [180, 6, 12, 9])
        var update = DiaryTransaction(action: .saveFood)
        try update.update(item, expecting: 1)
        try bench.engine.apply(update)
        #expect(try bench.energy(.day, "2026-12-21") == 260)
        #expect(try bench.engine.fetch(MealEntry.self, RecordQuery(linkedTo: item.id)).count == 1)
    }

    @Test func lateCorrectionCannotOverwriteANewerEdit() throws {
        let bench = Workbench()
        let meal = Sample.meal([MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))],
                               at: at("2026-12-21", "13:00"))
        try bench.commit(try bench.editor.add(meal, as: .consumed))
        let late = try bench.editor.setPortion(mealID: meal.id, componentID: meal.components[0].id,
                                               to: EnteredQuantity(300, .gram), expecting: 1)
        try bench.commit(try bench.editor.setPortion(mealID: meal.id, componentID: meal.components[0].id,
                                                     to: EnteredQuantity(150, .gram), expecting: 1))
        #expect(throws: StoreError.conflict(meal.key, expected: 1, actual: 2)) { try bench.commit(late) }
        #expect(try bench.energy(.day, "2026-12-21") == 195)
    }

    @Test func frequentMealsAreCopiesNotLinks() throws {
        let bench = Workbench()
        var meals: [MealEntry] = []
        for offset in 0..<5 {
            meals.append(Sample.meal([MealComponent(food: Sample.fish, quantity: EnteredQuantity(200, .gram))],
                                     at: at("2026-12-16", "13:00").addingTimeInterval(Double(offset) * 86_400)))
        }
        meals.append(Sample.meal([MealComponent(food: Sample.milk, quantity: EnteredQuantity(250, .milliliter))],
                                 at: at("2026-12-20", "09:00")))
        let ranked = MealSuggestions.repeatable(from: meals.shuffled(), now: bench.clock.now)
        #expect(ranked.map(\.timesEaten) == [5, 1])
        let copy = ranked[0].makeEntry(at: at("2026-12-21", "13:00"), slot: .lunch, zoneID: "Europe/Kyiv")
        #expect(copy.state == .proposed)
        #expect(!meals.contains { $0.id == copy.id || $0.components[0].id == copy.components[0].id })
        #expect(copy.totals[.energy].known == 260)
    }

    /// An amount nobody stated once came back as 1 g, with a complete total and without a question.
    @Test func repeatingAMealKeepsAnUnknownAmountUnknown() throws {
        let mystery = MealComponent(food: Sample.fish, portion: .unknown(for: Sample.fish))
        let meal = Sample.meal([mystery], at: at("2026-12-20", "13:00"))
        let repeated = try #require(MealSuggestions.repeatable(from: [meal], now: at("2026-12-21", "13:00")).first)
        let copy = repeated.makeEntry(at: at("2026-12-21", "13:00"), slot: .lunch, zoneID: "Europe/Kyiv")
        #expect(copy.components[0].portion.problem == .missing(.amount))
        #expect(copy.totals[.energy].coverage == .none)
        let recent = try #require(MealSuggestions.recentComponents(from: [meal]).first).again()
        #expect(recent.id != mystery.id && recent.portion == .unknown(for: Sample.fish))
    }

    /// 300 g were served, 100 g had spoiled. Today nothing has spoiled yet. The bones are there every time.
    @Test func repeatingAMealLeavesYesterdaysLeftoversBehind() throws {
        func off(_ reason: PortionDeduction.Reason, _ grams: Rational) -> PortionDeduction {
            PortionDeduction(reason: reason, quantity: EnteredQuantity(grams, .gram))
        }
        let served = MealComponent(
            food: Sample.fish, quantity: EnteredQuantity(300, .gram),
            deductions: [off(.spoiled, 60), off(.leftover, 40), off(.inedible, 50)], link: .food(UUID()), assumptions: ["oil"]
        )
        let again = served.again()
        #expect(again.portion.deductions == [off(.inedible, 50)] && again.portion.resolved?.amount == 250)
        #expect(again.portion.evidence.source == .habit && again.link == served.link && again.assumptions == ["oil"])
        // The list shows what will be logged, not what was eaten in the end.
        let meal = Sample.meal([served], at: at("2026-12-20", "13:00"))
        let offered = try #require(MealSuggestions.repeatable(from: [meal], now: at("2026-12-21", "13:00")).first)
        #expect(offered.components.map(\.portion.resolved?.amount) == [250] && offered.components.map(\.id) == [served.id])
    }

    /// Half in the evening and half the next morning, every other day. It never appeared among frequent meals.
    @Test func aShakeDrunkInTwoHalvesIsAMealToRepeat() throws {
        var meals: [MealEntry] = [], batches: [Batch] = []
        for day in ["2026-12-14", "2026-12-16", "2026-12-18"] {
            let shake = Sample.shake(createdAt: at(day, "19:00"))
            let half = EnteredQuantity(1, .batch, fraction: Rational(1, 2)), evening = at(day, "20:00")
            batches.append(shake)
            for (moment, slot) in [(evening, MealSlot.snack), (evening.addingTimeInterval(12 * 3600), .breakfast)] {
                meals.append(Sample.meal([DiaryEditor.component(of: shake, half)], at: moment, slot: slot))
            }
        }
        let made = MealSuggestions.asMade(meals.shuffled(), batches: batches, foods: [])
        let offered = try #require(MealSuggestions.repeatable(from: made, now: at("2026-12-21", "12:00")).first)
        #expect(offered.title == "Протеїновий коктейль" && offered.timesEaten == 3 && offered.slot == .snack)
        #expect(offered.components.map(\.portion.resolved?.amount) == [40, 500])
        #expect(offered.components.compactMap { $0.contribution?[.energy]?.value }.sum() == 330)
        #expect(MealSuggestions.recentComponents(from: made).map(\.food.name) == [Sample.powder.name, Sample.milk.name])
    }

    /// A dish from a recipe is made from the recipe again, and a pot that was weighed is more than one meal.
    @Test func onlyWhatWasMadeForOneMealIsRepeatedAsAWhole() {
        var fromRecipe = Sample.shake(createdAt: at("2026-12-18", "19:00")), pot = Sample.shake(createdAt: at("2026-12-18", "19:00"))
        fromRecipe.recipeID = UUID()
        pot.yield = BatchYield(Measure(540, .gram), isMeasured: true)
        let banana = MealComponent(food: Sample.food("Банан", [89, 1, 0, 23]), quantity: EnteredQuantity(100, .gram))
        let meals = [fromRecipe, pot].map { batch in
            Sample.meal([DiaryEditor.component(of: batch, EnteredQuantity(1, .batch)), banana], at: at("2026-12-18", "20:00"))
        }
        let made = MealSuggestions.asMade(meals, batches: [fromRecipe, pot], foods: [])
        #expect(Set(made) == Set(meals))
        #expect(MealSuggestions.repeatable(from: made, now: at("2026-12-21", "12:00")).isEmpty)
        #expect(MealSuggestions.recentComponents(from: made).map(\.food.name) == ["Банан"])
    }

    /// The scoop was corrected and the label brought up to date. Doing the same once more uses that, and the diary keeps
    /// what it has.
    @Test func repeatingAMealUsesTheProductAsItIsNow() throws {
        let old = try #require(Sample.powder.answering(.spoonCalibration(.scoop, .level), with: 30)), id = UUID()
        var now = try #require(old.answering(.spoonCalibration(.scoop, .level), with: 32))
        now.nutrients[.energy] = NutrientAmount(400)
        let unstated = MealComponent(food: old, portion: .unknown(for: old), link: .food(id))
        let meal = Sample.meal(
            [MealComponent(food: old, quantity: EnteredQuantity(2, .scoop), link: .food(id)), unstated], at: at("2026-12-20", "09:00")
        )
        let library = [FoodItem(id: id, snapshot: now)]
        for current in [MealSuggestions.asMade([meal], batches: [], foods: library)[0], meal.withProducts(from: library)] {
            #expect(current.components[0].portion.resolved?.amount == 64)
            #expect(current.components[0].contribution?[.energy]?.value == 256)
            #expect(current.components[1].portion.problem == .missing(.amount))
        }
        #expect(meal.withProducts(from: []) == meal, "A product that was deleted since")
    }

    @Test func aPortionOfYesterdaysShakeIsNoPartOfItWhenRepeated() {
        let batch = Sample.shake(createdAt: at("2026-12-20", "18:00"))
        let half = DiaryEditor.component(of: batch, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))
        #expect(half.again().link == nil && half.again().contribution?[.energy]?.value == 165)
    }

    @Test func foodLoggedForASkippedMealTakesTheMarkAway() throws {
        let bench = Workbench(now: at("2026-12-21", "14:00"))
        try bench.confirm(try bench.reply(to: "не снідав"))
        let entry = try #require(try bench.reply(to: "на сніданок гречка 200 г").entries().first)
        let receipt = try bench.commit(try bench.editor.add(entry.meal, as: .consumed))
        #expect(try bench.engine.fetch(MealEntry.self).map(\.value.state).filter { $0 != .voided } == [.consumed])
        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self).map(\.value.state) == [.skipped])
    }

    @Test func aPlanAndAnotherMealLeaveTheMark() throws {
        let bench = Workbench(now: at("2026-12-21", "14:00"))
        try bench.confirm(try bench.reply(to: "не снідав"))
        let entry = try #require(try bench.reply(to: "на обід гречка 200 г").entries().first)
        try bench.commit(try bench.editor.add(entry.meal, as: .consumed))
        #expect(try bench.engine.fetch(MealEntry.self).filter { $0.value.state == .skipped }.count == 1)
    }

    /// Coffee with calories only. The review once said that it has no protein, right after promising that the rest is unknown.
    @Test func whatNobodyKnowsIsNoChangeOfZero() throws {
        let bench = Workbench()
        let coffee = Sample.meal(
            [MealComponent(food: Sample.food("Кава", [120, nil, nil, nil], basis: Measure(1, .serving)), quantity: EnteredQuantity(1, .serving))],
            at: at("2026-12-21", "09:00")
        )
        let day = try #require(try bench.editor.add(coffee, as: .consumed).days.first)
        #expect(day.change(in: .energy) == 120 && day.change(in: .protein) == nil)
        let open = Sample.meal([MealComponent(food: Sample.fish, portion: .unknown(for: Sample.fish))], at: at("2026-12-21", "10:00"))
        #expect(try bench.editor.add(open, as: .consumed).days.first?.change(in: .energy) == nil)
        let water = Sample.meal([MealComponent(food: Sample.food("Вода", [0, 0, 0, 0]), quantity: EnteredQuantity(200, .gram))], at: at("2026-12-21", "11:00"))
        #expect(try bench.editor.add(water, as: .consumed).days.first?.change(in: .energy) == 0, "A real zero is one")
    }

    /// "Вівсянка, Банан" from the list, without the banana.
    @Test func aRepeatedMealIsNamedAfterWhatIsInIt() throws {
        func meal(_ title: String?) -> MealEntry {
            Sample.meal(
                ["Вівсянка", "Банан"].map { MealComponent(food: Sample.food($0, [89, 1, 0, 23]), quantity: EnteredQuantity(100, .gram)) },
                at: at("2026-12-20", "09:00"), slot: .breakfast, title: title
            )
        }
        func repeated(_ meal: MealEntry) throws -> MealEntry {
            let offered = try #require(MealSuggestions.repeatable(from: [meal], now: at("2026-12-21", "09:00")).first)
            #expect(offered.title == meal.displayName)
            var entry = offered.makeEntry(at: at("2026-12-21", "20:00"), slot: .dinner, zoneID: "Europe/Kyiv")
            #expect(entry.timePrecision == .mealSlot, "Nobody stated an hour")
            entry.components.removeLast()
            return entry
        }
        #expect(try repeated(meal(nil)).displayName == "Вівсянка")
        // Meals that were repeated by an earlier version carry the list of their foods as a title.
        #expect(try repeated(meal("Вівсянка, Банан")).displayName == "Вівсянка")
        #expect(try repeated(meal("Сніданок чемпіона")).displayName == "Сніданок чемпіона")
    }

    /// 300 g from a pot of 900 g, and a third of it had spoiled. It does not go back into the pot.
    @Test(arguments: [(PortionDeduction.Reason.spoiled, Rational(2, 3)), (.inedible, Rational(2, 3)), (.leftover, Rational(7, 9))])
    func whatLeftTheDishIsNotInItAnyMore(reason: PortionDeduction.Reason, left: Rational) throws {
        let bench = Workbench()
        let pot = Batch(name: "Плов", createdAt: at("2026-12-21", "12:00"), zoneID: "Europe/Kyiv", ingredients: [
            MealComponent(food: Sample.food("Усе разом", [900, 90, 24, 81], basis: Measure(1, .serving)), quantity: EnteredQuantity(1, .serving)),
        ], yield: BatchYield(Measure(900, .gram), isMeasured: true))
        var part = DiaryEditor.component(of: pot, EnteredQuantity(300, .gram))
        part.setPortion(EnteredQuantity(300, .gram), deductions: [PortionDeduction(reason: reason, quantity: EnteredQuantity(100, .gram))])
        try bench.commit(try bench.editor.createBatch(pot, portions: [Sample.meal([part], at: at("2026-12-21", "13:00"))]))
        #expect(try bench.editor.ledger(for: pot).available == left)
        #expect(try bench.energy(.day, "2026-12-21") == 200)
    }

    /// Saved with 60 kcal by mistake, eaten, and corrected to 96. What the old entry knew about the spoon is not lost.
    @Test func aCorrectedProductIsUsedByEverythingThatIsMadeAgain() throws {
        let wrong = Sample.food("Йогурт", [60, 4, 3, 5]), id = UUID()
        var right = wrong
        (right.id, right.nutrients[.energy]) = (UUID(), NutrientAmount(96))
        let library = [FoodItem(id: id, snapshot: right)]
        let eaten = MealComponent(
            food: try #require(wrong.answering(.spoonCalibration(.tablespoon, .heaped), with: 25)),
            quantity: EnteredQuantity(200, .gram), deductions: [PortionDeduction(reason: .leftover, quantity: EnteredQuantity(50, .gram))],
            link: .food(id)
        )
        let meals = MealSuggestions.asMade([Sample.meal([eaten], at: at("2026-12-20", "09:00"))], batches: [], foods: library)
        let recipe = Recipe(name: "Десерт", ingredients: [eaten]).withProducts(from: library)
        let offered = try #require(MealSuggestions.repeatable(from: meals, now: at("2026-12-21", "09:00")).first)
        for part in [offered.components[0], recipe.makeBatch(at: at("2026-12-21", "09:00"), zoneID: "Europe/Kyiv").ingredients[0]] {
            #expect(part.contribution?[.energy]?.value == 192, "The whole portion with the corrected value")
            #expect(Portion(EnteredQuantity(1, .tablespoon, fill: .heaped), for: part.food).resolved?.amount == 25)
        }
        #expect(MealSuggestions.recentComponents(from: meals).first?.food.nutrients == right.nutrients)
    }

    /// "Гречка варена" from the table was saved as a product. The entry from before has no link to it.
    @Test func aRecentFoodThatWasSavedIsNotOfferedForSavingAgain() {
        func part(_ name: String, barcode: String? = nil) -> MealComponent {
            var food = Sample.food(name, [92, 3, 1, 20])
            food.barcode = barcode
            return MealComponent(food: food, quantity: EnteredQuantity(100, .gram))
        }
        var pack = Sample.food("Йогурт полуничний", [80, 3, 2, 12])
        pack.barcode = "4820000000017"
        let library = [FoodItem(snapshot: Sample.food("гречка варена", [92, 3, 1, 20])), FoodItem(snapshot: pack)]
        let recent = [part("Гречка варена"), part("Рис"), part("Йогурт", barcode: "4820000000017")]
        #expect(MealSuggestions.unsaved(recent, library: library).map(\.food.name) == ["Рис"])
    }
}
