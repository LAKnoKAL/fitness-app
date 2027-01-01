import Foundation
import Testing
@testable import TrackerDomain

@Suite struct QuantityTests {
    private func amount(_ quantity: EnteredQuantity, _ food: FoodSnapshot,
                        minus deductions: [PortionDeduction] = []) throws -> Rational {
        try QuantityResolver.resolve(quantity, deductions: deductions, for: food).get().amount
    }

    private func problem(_ quantity: EnteredQuantity, _ food: FoodSnapshot,
                         minus deductions: [PortionDeduction] = []) -> PortionProblem? {
        if case .failure(let problem) = QuantityResolver.resolve(quantity, deductions: deductions, for: food) {
            return problem
        }
        return nil
    }

    private let pancakes = Sample.food("Млинці з маком", [394, "6.3", "25.3", "35.3"],
                                       packaging: Packaging(netWeight: 300, pieces: 3))

    @Test func piecesOfAPackAreExact() throws {
        #expect(try amount(EnteredQuantity(2, .piece), pancakes) == 200)
        #expect(try amount(EnteredQuantity(1, .piece), Sample.food("x", [1, 1, 1, 1], packaging: Packaging(netWeight: 100, pieces: 3)))
            == Rational(100, 3))
        #expect(try amount(EnteredQuantity(1, .package, fraction: Rational(2, 3)), pancakes) == 200)
    }

    /// S04: three per pack, no pack weight. Ask; never assume 100 g each.
    @Test func missingPackWeightAsksForIt() {
        let unknownWeight = Sample.food("Млинці", [394, "6.3", "25.3", "35.3"], packaging: Packaging(pieces: 3))
        #expect(problem(EnteredQuantity(2, .piece), unknownWeight) == .missing(.packageNetContent))
        #expect(problem(EnteredQuantity(2, .piece), Sample.food("Яйце", [143, 13, 10, 1])) == .missing(.pieceWeight))
        #expect(problem(EnteredQuantity(1, .serving), unknownWeight) == .missing(.servingSize))
        #expect(problem(EnteredQuantity(1, .package), unknownWeight) == .missing(.packageNetContent))
    }

    /// diary-32: a tin of 185 g holds 130 g of fish. "All of it" counted the liquid as fish.
    @Test func aTinCanBeCountedWithoutItsLiquid() throws {
        var tin = Sample.food("Тунець", [116, 26, 1, 0], packaging: Packaging(netWeight: 185, drainedWeight: 130))
        func eaten() -> Rational? { MealComponent(food: tin, portion: .unknown(for: tin)).withoutLiquid?.portion.resolved?.amount }
        #expect(eaten() == 130)
        // Values for a serving of 65 g: two of them, and not 130.
        tin.basis = Measure(1, .serving)
        tin.packaging.servingSize = Measure(65, .gram)
        #expect(eaten() == 2)
        #expect(Portion.unknown(for: tin).offer == nil, "Nobody saw one serving, so \"all of it\" is the whole tin")
        tin.state = .drained
        #expect(eaten() == nil)
        (tin.state, tin.packaging.drainedWeight) = (.asSold, nil)
        #expect(eaten() == nil)
    }

    /// S07: teaspoons, not tablespoons. The old conversion must not carry over.
    @Test func spoonsNeedTheirOwnCalibration() throws {
        var cocoa = Sample.food("Какао", [350, 20, 12, 50])
        #expect(problem(EnteredQuantity(6, .teaspoon, fill: .largeHeap), cocoa)
            == .missing(.spoonCalibration(.teaspoon, .largeHeap)))
        cocoa.calibrations = [SpoonCalibration(unit: .tablespoon, fill: .largeHeap, equals: Measure(12, .gram), origin: .weighedByUser)]
        #expect(try amount(EnteredQuantity(6, .tablespoon, fill: .largeHeap), cocoa) == 72)
        #expect(problem(EnteredQuantity(6, .teaspoon, fill: .largeHeap), cocoa)
            == .missing(.spoonCalibration(.teaspoon, .largeHeap)))
        #expect(problem(EnteredQuantity(6, .tablespoon, fill: .level), cocoa) != nil, "A heaped spoon says nothing about a level one")
        #expect(try QuantityResolver.resolve(EnteredQuantity(1, .tablespoon, fill: .largeHeap), for: cocoa).get().isEstimate)
    }

    /// Nobody weighed the scoop that is printed on the pack, so it is not called the person's own measure.
    @Test func aSpoonFromTheLabelIsAnEstimateToo() throws {
        var powder = Sample.powder
        powder.calibrations = [
            SpoonCalibration(unit: .scoop, equals: Measure(30, .gram), origin: .label),
            SpoonCalibration(unit: .teaspoon, equals: Measure(4, .gram), origin: .weighedByUser),
        ]
        let scoops = try QuantityResolver.resolve(EnteredQuantity(2, .scoop), for: powder).get()
        #expect(scoops.amount == 60 && scoops.isEstimate && scoops.steps.map(\.basis) == [.labelCalibration])
        let spoons = try QuantityResolver.resolve(EnteredQuantity(2, .teaspoon), for: powder).get()
        #expect(spoons.amount == 8 && spoons.steps.map(\.basis) == [.calibration])
    }

    @Test func volumeAndMassNeedADensity() throws {
        var milk = Sample.food("Молоко", [36, "3.4", "0.2", 5])
        #expect(problem(EnteredQuantity(500, .milliliter), milk) == .missing(.density))
        milk.density = "1.03"
        #expect(try amount(EnteredQuantity(500, .milliliter), milk) == 515)
    }

    @Test func leftoversAndBones() throws {
        let fish = Sample.food("Сібас цілий", [124, "23.6", "2.6", 0])
        let deductions = [
            PortionDeduction(reason: .inedible, quantity: EnteredQuantity(120, .gram)),
            PortionDeduction(reason: .leftover, quantity: EnteredQuantity(30, .gram)),
        ]
        #expect(try amount(EnteredQuantity(350, .gram), fish, minus: deductions) == 200)
        #expect(problem(EnteredQuantity(100, .gram), fish, minus: deductions) == .deductionsExceedServed)
        #expect(problem(EnteredQuantity(0, .gram), fish) == .notPositive)
        #expect(problem(EnteredQuantity(-5, .gram), fish) == .notPositive)
    }

    @Test func rawAndCookedWeightsDoNotMix() throws {
        var rice = Sample.food("Рис сухий", [365, "7.1", "0.7", 80])
        rice.state = .raw
        #expect(problem(EnteredQuantity(300, .gram, state: .cooked), rice) == .missing(.cookedYield))
        rice.cookedYield = 3
        #expect(try amount(EnteredQuantity(300, .gram, state: .cooked), rice) == 100)
        #expect(try amount(EnteredQuantity(100, .gram, state: .raw), rice) == 100)
        #expect(try amount(EnteredQuantity(100, .gram), rice) == 100)
    }

    /// 200 g of cooked buckwheat from the person's own pack once counted as 200 g of the dry grain, 692 kcal and not 184.
    @Test(arguments: [
        (FoodSource.Kind.label, PreparationState.unknown), (.label, .asSold), (.openFoodFacts, .unknown), (.manual, .asSold),
    ])
    func aPackStatesTheValuesOfWhatIsInIt(kind: FoodSource.Kind, state: PreparationState) throws {
        var groats = Sample.food("Гречка", [346, "12.6", "3.3", 62])
        (groats.source, groats.state) = (FoodSource(kind: kind), state)
        let plate = EnteredQuantity(300, .gram, state: .cooked)
        #expect(problem(plate, groats) == .missing(.cookedYield))
        groats.cookedYield = 3
        #expect(try amount(plate, groats) == 100)
        #expect(try amount(EnteredQuantity(100, .gram, state: .raw), groats) == 100)
        #expect(try amount(EnteredQuantity(100, .gram), groats) == 100, "Nobody said that it was weighed after cooking")
        groats.cookedYield = 1
        let ready = try QuantityResolver.resolve(plate, for: groats).get()
        #expect(ready.amount == 300 && !ready.isEstimate, "The values are for the cooked food, says the person")
    }

    /// "2 смажених яйця" from a pack that says 60 g for one. Frying does not change how many there are.
    @Test func aCountStaysTheSameInThePan() throws {
        var eggs = Sample.food("Яйця", [143, 13, 10, 1], packaging: Packaging(netWeight: 600, servingSize: Measure(120, .gram), pieceWeight: 60))
        eggs.source = FoodSource(kind: .label)
        for (quantity, grams) in [(EnteredQuantity(2, .piece, state: .cooked), Rational(120)), (EnteredQuantity(1, .package, state: .cooked), 600),
                                  (EnteredQuantity(1, .serving, state: .cooked), 120)] {
            #expect(try amount(quantity, eggs) == grams)
        }
        eggs.calibrations = [SpoonCalibration(unit: .tablespoon, equals: Measure(15, .gram), origin: .weighedByUser)]
        #expect(problem(EnteredQuantity(3, .tablespoon, state: .cooked), eggs) == .missing(.cookedYield))
        eggs.state = .raw
        #expect(try amount(EnteredQuantity(2, .piece, state: .cooked), eggs) == 120)
        eggs.state = .cooked
        #expect(try amount(EnteredQuantity(2, .piece, state: .raw), eggs) == 120)
    }

    /// Juice with values per 100 ml, "1 шт.": 330 g was answered, and the same question came back for good.
    @Test func anAnsweredQuestionIsNeverAskedAgain() throws {
        var juice = Sample.food("Сік", [45, 0, 0, 11], basis: .per100ml)
        #expect(problem(EnteredQuantity(1, .piece), juice) == .missing(.pieceWeight))
        juice = try #require(juice.answering(.pieceWeight, with: 330))
        #expect(problem(EnteredQuantity(1, .piece), juice) == .missing(.density))

        for basis in [Measure.per100g, .per100ml, Measure(1, .serving), Measure(1, .piece), Measure(1, .package), Measure(1, .batch)] {
            for unit in MeasureUnit.allCases where !(unit == .batch && basis.unit != .batch) && !(unit == .package && basis.unit == .batch) {
                for packaging in [Packaging.none, Packaging(pieces: 6), Packaging(servings: 4)] {
                    var food = Sample.food("x", [100, 1, 1, 1], basis: basis, packaging: packaging), asked: [MissingFact] = []
                    while case .missing(let fact) = problem(EnteredQuantity(1, unit), food), asked.count < 5 {
                        #expect(!asked.contains(fact), "\(unit) with values per \(basis.unit): \(fact) after \(asked)")
                        asked.append(fact)
                        food = try #require(food.answering(fact, with: 2, entered: unit))
                    }
                    #expect(problem(EnteredQuantity(1, unit), food) == nil, "\(unit) with values per \(basis.unit)")
                }
            }
        }
    }

    /// A table, a restaurant or a message gives the values of what is on the plate, and some products are sold ready.
    @Test(arguments: [
        ("Рис", FoodSource.Kind.usda, PreparationState.unknown), ("Плов", .restaurant, .unknown), ("Каша", .manual, .unknown),
        ("Ковбаса варена", .label, .unknown), ("BOILED HAM", .openFoodFacts, .unknown), ("Szynka gotowana", .label, .asSold),
        ("Котлети", .label, .cooked), ("Локшина", .label, .asPrepared),
    ])
    func foodThatIsListedReadyIsNotConverted(name: String, kind: FoodSource.Kind, state: PreparationState) throws {
        var food = Sample.food(name, [200, 10, 10, 15])
        (food.source, food.state) = (FoodSource(kind: kind), state)
        #expect(try amount(EnteredQuantity(300, .gram, state: .cooked), food) == 300)
    }

    /// Rice and chicken with the values of the raw food, weighed after cooking. The leftovers were on the same scale.
    @Test func leftoversOfAWeighedDishAreWeighedTheSameWay() throws {
        var rice = Sample.food("Рис сухий", [365, "7.1", "0.7", 80])
        (rice.state, rice.cookedYield) = (.raw, 3)
        let plate = EnteredQuantity(300, .gram, state: .cooked)
        func left(_ grams: Rational, _ state: PreparationState = .unknown) -> [PortionDeduction] {
            [PortionDeduction(reason: .leftover, quantity: EnteredQuantity(grams, .gram, state: state))]
        }
        #expect(try amount(plate, rice, minus: left(100)) == amount(EnteredQuantity(200, .gram, state: .cooked), rice))
        #expect(try amount(plate, rice, minus: left(300)) == 0)
        #expect(problem(plate, rice, minus: left(301)) == .deductionsExceedServed)
        // Somebody who says "raw" means it.
        #expect(try amount(plate, rice, minus: left(100, .raw)) == 0)

        var chicken = Sample.food("Куряче філе сире", [120, "22.5", "2.6", 0])
        (chicken.state, chicken.cookedYield) = (.raw, "0.75")
        let eaten = MealComponent(
            food: chicken, quantity: EnteredQuantity(200, .gram, state: .cooked), deductions: left(50)
        )
        #expect(eaten.contribution?[.energy]?.value == 240)
    }

    @Test func drainedWeightWins() throws {
        var tuna = Sample.food("Тунець", [116, 26, 1, 0], packaging: Packaging(netWeight: 185, drainedWeight: 130))
        #expect(try amount(EnteredQuantity(1, .package), tuna) == 185)
        tuna.state = .drained
        #expect(try amount(EnteredQuantity(1, .package), tuna) == 130)
    }

    @Test func rangesScaleWithTheSameFactor() throws {
        let resolved = try QuantityResolver.resolve(
            EnteredQuantity(2, .piece, low: Rational(3, 2), high: 3), for: pancakes
        ).get()
        #expect(resolved.low == 150 && resolved.amount == 200 && resolved.high == 300)
        #expect(resolved.isEstimate)
        #expect(resolved.steps.map(\.basis) == [.piecesPerPackage, .packageWeight])
    }
}

@Suite struct LabelTests {
    @Test func statedCaloriesWin() {
        // N07: high-fibre product whose macros disagree with the printed energy.
        let label = LabelNormalizer.normalize([
            LabelFact(.energy, "138.2", .kcal), LabelFact(.protein, "9.4", .g),
            LabelFact(.fat, "5.2", .g), LabelFact(.carbohydrate, "27.9", .g),
        ], basis: .per100g)
        #expect(label.nutrients[.energy]?.value == "138.2")
        #expect(label.energyOrigin == .stated)
        #expect(label.warnings.contains { if case .energyDiffersFromMacros = $0 { true } else { false } })
    }

    @Test func kilojoulesConvertOnlyWhenAlone() {
        let both = LabelNormalizer.normalize([LabelFact(.energy, 544, .kJ), LabelFact(.energy, 130, .kcal)], basis: .per100g)
        #expect(both.nutrients[.energy]?.value == 130 && both.warnings.isEmpty)
        let alone = LabelNormalizer.normalize([LabelFact(.energy, 418_400, .kJ)], basis: .per100g)
        #expect(alone.nutrients[.energy]?.value == 100_000 && alone.energyOrigin == .convertedFromKilojoules)
        let wrong = LabelNormalizer.normalize([LabelFact(.energy, 130, .kJ), LabelFact(.energy, 130, .kcal)], basis: .per100g)
        #expect(wrong.warnings.contains { if case .energyUnitsDisagree = $0 { true } else { false } })
    }

    @Test func macroFallbackNeedsAllThree() {
        let partial = LabelNormalizer.normalize([LabelFact(.protein, 10, .g), LabelFact(.fat, 5, .g)], basis: .per100g)
        #expect(partial.nutrients[.energy] == nil && partial.energyOrigin == .unknown)
        let full = LabelNormalizer.normalize(
            [LabelFact(.protein, 10, .g), LabelFact(.fat, 5, .g), LabelFact(.carbohydrate, 20, .g)], basis: .per100g
        )
        #expect(full.nutrients[.energy] == NutrientAmount(165, qualifier: .approximate))
    }

    @Test func fibreAndPolyolsFollowTheConvention() {
        var vector = NutrientVector(energy: nil, protein: 0, fat: 0, carbohydrate: 50)
        vector[.fiber] = NutrientAmount(10)
        #expect(EnergyResolver.macroEstimate(vector, convention: .available) == 220)
        #expect(EnergyResolver.macroEstimate(vector, convention: .total) == 180)
        #expect(EnergyResolver.macroEstimate(vector, convention: .unknown) == nil, "The fibre may be counted already")
        vector[.fiber] = nil
        vector[.polyols] = NutrientAmount(30)
        vector[.erythritol] = NutrientAmount(20)
        #expect(EnergyResolver.macroEstimate(vector, convention: .available) == 104)
        vector[.polyols] = nil
        #expect(EnergyResolver.macroEstimate(vector, convention: .available) == 120)
        vector[.sugars] = NutrientAmount(25)
        #expect(EnergyResolver.macroEstimate(vector, convention: .available) == 120, "Sugars are part of carbohydrate")
    }

    /// "Preserve total and available carbohydrate separately when both are available."
    @Test func fibreIsTakenOutOfTotalCarbohydrateOnce() {
        func label(_ facts: [LabelFact], _ convention: CarbohydrateConvention) -> NormalizedLabel {
            LabelNormalizer.normalize(facts, basis: .per100g, convention: convention)
        }
        let american = label(
            [LabelFact(.protein, 5, .g), LabelFact(.fat, 2, .g), LabelFact(.carbohydrate, 20, .g), LabelFact(.fiber, 5, .g)], .total
        )
        #expect(american.nutrients[.carbohydrate]?.value == 15 && american.nutrients[.totalCarbohydrate]?.value == 20)
        #expect(american.nutrients[.energy]?.value == 108, "The estimate is the one of the printed figures: 20 + 18 + 60 + 10")
        #expect(american.convention == .available)

        // The stored food goes through the same rules again when it is opened and saved in the form.
        let again = label(american.nutrients.amounts.map { LabelFact($0.key, $0.value.value, $0.key.definition.unit) }, american.convention)
        #expect(again.nutrients[.carbohydrate]?.value == 15 && again.nutrients[.totalCarbohydrate]?.value == 20)

        // Without the fibre nobody knows how much of it is in the figure, so it stays what was printed.
        let short = label([LabelFact(.carbohydrate, 20, .g)], .total)
        #expect(short.nutrients[.carbohydrate]?.value == 20 && short.nutrients[.totalCarbohydrate] == nil && short.convention == .total)
        let european = label([LabelFact(.carbohydrate, 20, .g), LabelFact(.fiber, 5, .g)], .available)
        #expect(european.nutrients[.carbohydrate]?.value == 20 && european.nutrients[.totalCarbohydrate] == nil)
        // A misprint must not make an amount negative.
        #expect(label([LabelFact(.carbohydrate, 3, .g), LabelFact(.fiber, 5, .g)], .total).nutrients[.carbohydrate]?.value == 0)
    }

    @Test func impossibleValuesAreFlagged() {
        let label = LabelNormalizer.normalize([
            LabelFact(.protein, 120, .g), LabelFact(.fat, 5, .g), LabelFact(.saturatedFat, 9, .g),
            LabelFact(.carbohydrate, 10, .g), LabelFact(.sugars, 30, .g), LabelFact(.fiber, -1, .g),
        ], basis: .per100g)
        #expect(label.warnings.contains(.exceedsBasis(.protein)))
        #expect(label.warnings.contains(.macrosExceedBasis))
        #expect(label.warnings.contains(.partExceedsWhole(part: .sugars, whole: .carbohydrate)))
        #expect(label.warnings.contains(.partExceedsWhole(part: .saturatedFat, whole: .fat)))
        #expect(label.warnings.contains(.negativeValue(.fiber)) && label.nutrients[.fiber] == nil)
    }

    @Test func saltAndSodiumCountOnce() {
        let sodium = LabelNormalizer.normalize([LabelFact(.sodiumOnLabel, 400, .mg)], basis: .per100g)
        #expect(sodium.nutrients[.salt]?.value == 1)
        let both = LabelNormalizer.normalize([LabelFact(.salt, 1, .g), LabelFact(.sodiumOnLabel, "0.4", .g)], basis: .per100g)
        #expect(both.nutrients[.salt]?.value == 1 && both.warnings.isEmpty)
        #expect(both.nutrients.amounts.count == 1)
    }

    /// S14: 25 µg and 1000 IU are the same dose; vitamin A and compound magnesium are not convertible.
    @Test func dualUnitsAndForms() {
        let label = LabelNormalizer.normalize([
            LabelFact(.vitaminD, 25, .ug), LabelFact(.vitaminD, 1000, .iu),
            LabelFact(.vitaminA, 5000, .iu), LabelFact(.magnesium, 1000, .mg, form: .compound),
        ], basis: Measure(1, .serving))
        #expect(label.nutrients[.vitaminD]?.value == 25)
        #expect(label.nutrients[.vitaminA] == nil && label.nutrients[.magnesium] == nil)
        #expect(label.warnings.contains(.unitNotConverted(.vitaminA, .iu, .formRequired)))
        #expect(label.warnings.contains(.unitNotConverted(.magnesium, .mg, .compoundWeight)))
        #expect(UnitConverter.convert(1000, from: .iu, for: .vitaminA, form: .retinol).value == 300)
        #expect(UnitConverter.convert(1000, from: .iu, for: .vitaminC).value == nil)
        #expect(UnitConverter.convert(50, from: .percentDV, for: .iron).value == nil)
    }

    @Test func lessThanStaysABound() {
        var totals = NutrientTotals()
        totals.add(NutrientVector([.sugars: NutrientAmount("0.5", qualifier: .lessThan)]))
        totals.add(NutrientVector([.sugars: NutrientAmount(3)]))
        #expect(totals[.sugars].known == 3 && totals[.sugars].upToExtra == "0.5")
        #expect(totals[.sugars].coverage == .complete)
        #expect(totals.vector[.sugars]?.qualifier == .approximate)
    }

    @Test func partialIngredientsStayPartialThroughABatch() {
        var totals = NutrientTotals()
        totals.add(NutrientVector([.iron: NutrientAmount(2)]))
        totals.add(NutrientVector([.energy: NutrientAmount(100)]))
        let vector = totals.vector
        #expect(vector[.iron]?.isPartial == true)
        var day = NutrientTotals()
        day.add(vector.scaled(by: Rational(1, 2)))
        #expect(day[.iron].known == 1 && day[.iron].coverage == .partial && day[.iron].completeValue == nil)
    }
}
