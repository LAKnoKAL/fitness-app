import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// The form for the values of a food, for a saved product and for one entry.
@MainActor
@Suite struct FoodFormTests {
    private func food(
        kcal: Rational = 375, calibrations: [SpoonCalibration] = [], kind: FoodSource.Kind = .label, energyRange: ClosedRange<Rational>? = nil
    ) -> FoodSnapshot {
        FoodSnapshot(
            name: "Протеїн", nutrients: NutrientVector(energy: kcal, protein: 72, fat: 6, carbohydrate: 6), calibrations: calibrations,
            source: FoodSource(kind: kind), energyRange: energyRange
        )
    }

    // MARK: My measures

    /// A scoop printed on the pack is 30 g. The person's own weighing makes it 32 g.
    @Test func aCorrectedMeasureIsThePersonsOwn() throws {
        let printed = SpoonCalibration(unit: .scoop, equals: Measure(30, .gram), origin: .label)
        let spoon = SpoonCalibration(unit: .teaspoon, fill: .heaped, equals: Measure(4, .gram), origin: .weighedByUser)
        var form = FoodDraftForm(food(calibrations: [printed, spoon]))
        #expect(form.snapshot?.calibrations == [printed, spoon], "Looking at them changes nothing")
        form.spoons[0].amount = 32
        form.spoons[1].amount = nil
        form.spoons.append(.init(unit: .tablespoon, fill: .level, contentUnit: .gram))
        (form.density, form.cookedYield) = ("0.4", 1)
        let saved = try #require(form.snapshot)
        #expect(saved.calibrations == [SpoonCalibration(unit: .scoop, equals: Measure(32, .gram), origin: .weighedByUser)])
        #expect(saved.density == "0.4" && saved.cookedYield == 1)
    }

    // MARK: Estimates

    /// "Борщ" with 150 to 320 kcal, opened to look at its values and closed again.
    @Test func anEstimateStaysOneUntilSomebodyTypesOtherValues() throws {
        var form = FoodDraftForm(food(kind: .estimate, energyRange: 300...450))
        form.brand = "Мамин"
        form.netContent = 500
        #expect(form.snapshot?.source.kind == .estimate && form.snapshot?.energyRange == 300...450)
        form.energy = 400
        #expect(form.snapshot?.source.kind == .manual && form.snapshot?.energyRange == nil)
    }

    // MARK: Warnings

    /// "Вітамін A (бета-каротин) 120 мкг" on a juice. The screen once showed the name of a missing text.
    @Test func everyValueThatIsLeftOutSaysWhy() {
        let reasons: [UnitConversion.Reason] = [
            .wrongDimension, .formRequired, .compoundWeight, .referenceRequired, .caroteneWeightRequired,
        ]
        let texts = reasons.map {
            WarningText.text(for: .unitNotConverted(.vitaminA, .ug, $0), display: Display(preferences: Preferences()))
        }
        #expect(Set(texts).count == reasons.count && !texts.contains { $0.contains("⟦") })
    }

    // MARK: Values

    /// Fat "<0,5 г" was a misread 3. The sign once stayed, and the day counted no fat at all.
    @Test func aTypedValueIsExact() throws {
        var printed = food()
        printed.nutrients[.fat] = NutrientAmount("0.5", qualifier: .lessThan)
        var form = FoodDraftForm(printed)
        #expect(form.sign(.fat) == "<" && form.snapshot?.nutrients[.fat]?.qualifier == .lessThan)
        form[.fat] = 3
        #expect(form.sign(.fat) == nil && form.snapshot?.nutrients[.fat] == NutrientAmount(3))
        form = FoodDraftForm(printed)
        form[.fat] = nil
        form[.fat] = "0.5"
        #expect(form.snapshot?.nutrients[.fat] == NutrientAmount("0.5"), "Typed again, the same number is exact")
    }

    /// A sauce of which only the calories are known makes the protein of the dish a part of the truth.
    @Test func lookingAtValuesChangesNothing() throws {
        var dish = food(kind: .recipe)
        dish.nutrients[.energy] = NutrientAmount(500, qualifier: .approximate)
        dish.nutrients[.protein] = NutrientAmount(20, isPartial: true)
        var form = FoodDraftForm(dish)
        #expect(form.snapshot == dish)
        form[.fat] = 9
        let edited = try #require(form.snapshot?.nutrients)
        #expect(edited[.energy] == dish.nutrients[.energy] && edited[.protein] == dish.nutrients[.protein] && edited[.fat] == NutrientAmount(9))
    }

    /// The table says 2.22 g with fibre for the cheese. The pack says 0,1 g.
    @Test func carbohydratesWithFibreFollowTheCorrectedOnes() throws {
        var form = FoodDraftForm(try #require(ReferenceFoods["gouda"]).snapshot(named: .ukrainian))
        form[.carbohydrate] = "0.1"
        #expect(form.snapshot?.nutrients[.totalCarbohydrate]?.value == "0.1")
        form[.fiber] = nil
        #expect(form.snapshot?.nutrients[.totalCarbohydrate] == nil)
    }

    @Test(arguments: [(",5", Rational(1, 2)), (".5", Rational(1, 2)), ("12,", 12), ("0,", 0), ("0,3", Rational(3, 10))])
    func aNumberIsReadWhileItIsTyped(text: String, value: Rational) {
        #expect(DecimalField.parse(text) == value)
        #expect(DecimalField.parse(",") == nil && DecimalField.parse("") == nil)
    }
}
