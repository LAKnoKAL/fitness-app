import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ReferenceFoodTests {
    @Test func everyRowLoadsWithItsSource() {
        #expect(ReferenceFoods.all.count == 118)
        #expect(Set(ReferenceFoods.all.map(\.id)).count == 118)
        for food in ReferenceFoods.all {
            #expect(food.snapshot.basis == (food.id == "water" ? .per100ml : .per100g))
            #expect(food.snapshot.source.identifier?.hasPrefix("FDC ") == true)
            #expect(food.snapshot.nutrients[.energy] != nil, "\(food.id) has no energy")
            #expect(food.snapshot.energyOrigin == .stated)
        }
    }

    @Test func missingValuesStayUnknown() throws {
        // FoodData Central returned no fibre for this record, so the app must not show 0 g.
        let shrimp = try #require(ReferenceFoods["shrimp_cooked"])
        #expect(shrimp.snapshot.nutrients[.fiber] == nil)
        #expect(shrimp.snapshot.nutrients[.protein]?.value == 24)
    }

    /// No water has energy or vitamins. Its minerals differ from spring to spring, so they are not zero but unknown.
    @Test func waterCountsNothingItCannotKnow() throws {
        let water = try #require(ReferenceFoods["water"]).snapshot
        #expect([NutrientID.energy, .protein, .fat, .carbohydrate, .sugars, .vitaminC].map { water.nutrients[$0]?.value } == Array(repeating: 0, count: 6))
        #expect([NutrientID.salt, .calcium, .magnesium, .potassium].allSatisfy { water.nutrients[$0] == nil })
    }

    /// FDC 168746 states 29.7 g for one US fluid ounce of beer.
    @Test func densityComesFromThePortionsOfTheRecord() throws {
        let beer = try #require(ReferenceFoods["beer_regular"]).snapshot
        #expect(beer.density == Rational(canonical: "29.7")! / "29.5735295625")
        let milk = try #require(ReferenceFoods["milk_2_percent"]).snapshot
        #expect(milk.density == Rational(canonical: "30.75")! / "29.5735295625")
    }

    /// Oil is the lightest and honey the heaviest. A number outside of that is a slip, such as the weight of a cup.
    @Test func everyLiquidWeighsAsMuchAsALiquidCan() {
        let liquids = ReferenceFoods.all.filter { $0.snapshot.density != nil }
        #expect(liquids.count >= 10)
        for food in liquids {
            #expect(food.snapshot.density.map { $0 > "0.9" && $0 < "1.5" } == true, "\(food.id)")
            #expect(Set(food.snapshot.calibrations.map(\.unit)) == [.tablespoon, .teaspoon], "\(food.id)")
        }
        #expect(ReferenceFoods.all.allSatisfy { $0.snapshot.density != nil || $0.snapshot.calibrations.isEmpty })
    }

    /// What the person weighed counts more than an ordinary spoon.
    @Test func aWeighedSpoonReplacesTheOrdinaryOne() throws {
        let honey = try #require(ReferenceFoods["honey"]).snapshot
        let mine = try #require(honey.answering(.spoonCalibration(.tablespoon, .level), with: 25))
        #expect(MealComponent(food: mine, quantity: EnteredQuantity(1, .tablespoon)).portion.resolved?.amount == 25)
    }

    @Test(arguments: [
        ("гречка", "buckwheat_roasted_cooked"), ("куряча грудка", "chicken_breast_roasted"), ("банан", "banana_raw"),
        ("сібас", "sea_bass_cooked"), ("mleko", "milk_2_percent"), ("rice", "rice_white_cooked"),
    ])
    func everydayWordsFindTheUsualForm(query: String, expected: String) {
        #expect(ReferenceFoods.search(query).prefix(3).contains { $0.id == expected })
    }

    @Test func saltComesFromSodiumOnce() throws {
        let butter = try #require(ReferenceFoods["butter_salted"])
        // 643 mg sodium × 2.5 = 1.6075 g salt.
        #expect(butter.snapshot.nutrients[.salt]?.value == "1.6075")
    }
}

extension Sample {
    static func shakeMeal(at instant: Date) -> MealEntry {
        meal(shake(createdAt: instant).ingredients, at: instant, slot: .dinner, state: .proposed, title: "Протеїновий коктейль")
    }
}

/// "Half this evening, the rest tomorrow", starting from a meal that is already in the diary.
@Suite struct SplitTests {
    @Test func theRestIsPlannedAndIngredientsExistOnce() throws {
        let bench = Workbench()
        let shake = Sample.shakeMeal(at: at("2026-12-21", "19:00"))
        try bench.commit(try bench.editor.add(shake, as: .consumed))
        #expect(try bench.energy(.day, "2026-12-21") == 330)

        let split = PortionSplit(
            eaten: Rational(1, 2), rest: .init(instant: at("2026-12-22", "09:00"), slot: .breakfast)
        )
        let preview = try bench.editor.split(mealID: shake.id, into: split)
        #expect(preview.days.map(\.date) == [day("2026-12-21")])
        #expect(preview.days[0].after[.energy].known == 165)
        try bench.commit(preview)

        #expect(try bench.energy(.day, "2026-12-21") == 165)
        #expect(try bench.energy(.day, "2026-12-22") == nil)
        let batches = try bench.engine.fetch(Batch.self)
        #expect(batches.count == 1)
        #expect(batches[0].value.totals[.energy].known == 330)
        let plan = try #require(try bench.engine.fetch(MealEntry.self).first { $0.value.state == .planned })
        bench.clock.now = at("2026-12-22", "09:30")
        try bench.commit(try bench.editor.confirmPlan(mealID: plan.id))
        #expect(try bench.energy(.day, "2026-12-22") == 165)
        #expect(try bench.editor.ledger(for: batches[0].value).available == 0)
    }

    @Test func undoBringsBackTheOriginalMeal() throws {
        let bench = Workbench()
        let shake = Sample.shakeMeal(at: at("2026-12-21", "19:00"))
        try bench.commit(try bench.editor.add(shake, as: .consumed))
        let saved = try #require(try bench.engine.find(MealEntry.self, shake.id)?.value)
        let receipt = try bench.engine.apply(
            try bench.editor.split(mealID: shake.id, into: PortionSplit(eaten: Rational(1, 3))).transaction
        )
        #expect(try bench.energy(.day, "2026-12-21") == 110)
        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.engine.find(MealEntry.self, shake.id)?.value == saved)
        #expect(try bench.engine.fetch(Batch.self).isEmpty)
    }

    @Test(arguments: [Rational(0), Rational(5, 4), Rational(-1, 2)])
    func impossibleSharesAreRefused(share: Rational) throws {
        let bench = Workbench()
        let shake = Sample.shakeMeal(at: at("2026-12-21", "19:00"))
        try bench.commit(try bench.editor.add(shake, as: .consumed))
        #expect(throws: DiaryError.invalidAmount) {
            try bench.editor.split(mealID: shake.id, into: PortionSplit(eaten: share))
        }
    }
}

@Suite struct FoodAnswerTests {
    @Test func oneAnswerConnectsPiecesToGrams() throws {
        let pancakes = FoodSnapshot(
            name: "Млинці", nutrients: NutrientVector(energy: 394, protein: nil, fat: nil, carbohydrate: nil),
            packaging: Packaging(pieces: 3)
        )
        var component = MealComponent(food: pancakes, quantity: EnteredQuantity(2, .piece))
        #expect(component.portion.problem == .missing(.packageNetContent))
        #expect(component.contribution == nil)
        let answered = try #require(pancakes.answering(.packageNetContent, with: 300))
        component.setFood(answered)
        #expect(component.contribution?[.energy]?.value == 788)
        #expect(answered.id != pancakes.id)
    }

    /// "Коктейль 500 мл": the size of the whole drink is asked for in millilitres, and one answer is enough.
    @Test(arguments: [MeasureUnit.batch, .package])
    func theWholeIsAskedForInTheUnitThePersonUsed(_ basis: MeasureUnit) throws {
        let shake = FoodSnapshot(
            name: "Коктейль", basis: Measure(1, basis), nutrients: NutrientVector(energy: 600, protein: nil, fat: nil, carbohydrate: nil)
        )
        var component = MealComponent(food: shake, quantity: EnteredQuantity(500, .milliliter))
        guard case .missing(let fact) = component.portion.problem else {
            Issue.record("Expected a missing fact")
            return
        }
        #expect(shake.answerUnit(for: fact, entered: .milliliter) == .milliliter)
        #expect(shake.answerUnit(for: fact, entered: .gram) == .gram)
        component.setFood(try #require(shake.answering(fact, with: 1000, entered: .milliliter)))
        #expect(component.contribution?[.energy]?.value == 300)
    }

    @Test func spoonAnswersBelongToOneSpoonAndFill() throws {
        let powder = FoodSnapshot(
            name: "Протеїн", nutrients: NutrientVector(energy: 375, protein: 72, fat: nil, carbohydrate: nil)
        )
        let answered = try #require(powder.answering(.spoonCalibration(.teaspoon, .heaped), with: 7))
        let heaped = EnteredQuantity(6, .teaspoon, fill: .heaped), level = EnteredQuantity(6, .teaspoon, fill: .level)
        #expect(MealComponent(food: answered, quantity: heaped).contribution?[.energy]?.value == "157.5")
        #expect(MealComponent(food: answered, quantity: level).portion.problem == .missing(.spoonCalibration(.teaspoon, .level)))
        #expect(MealComponent(food: answered, quantity: EnteredQuantity(1, .tablespoon)).contribution == nil)
    }

    @Test func onlyConnectedUnitsAreOffered() {
        let plain = FoodSnapshot(name: "Рис", nutrients: NutrientVector(energy: 130, protein: nil, fat: nil, carbohydrate: nil))
        #expect(plain.convertibleUnits == [.gram])
        var packed = plain
        packed.packaging = Packaging(netWeight: 500, pieces: 5)
        #expect(packed.convertibleUnits == [.gram, .piece, .package])
    }

    @Test func uselessAnswersAreIgnored() {
        let plain = FoodSnapshot(name: "Рис", nutrients: NutrientVector(energy: 130, protein: nil, fat: nil, carbohydrate: nil))
        #expect(plain.answering(.pieceWeight, with: 0) == nil)
        #expect(plain.answering(.amount, with: 100) == nil)
    }
}
