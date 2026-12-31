import Foundation
import Testing
@testable import TrackerDomain

/// "Add randomized unit conversion tests." The factors are written down here a second time, by hand.
@Suite struct UnitConversionTests {
    private let table: [(nutrient: NutrientID, unit: NutrientUnit, form: NutrientForm?, factor: Rational)] = [
        (.energy, .kcal, nil, 1), (.energy, .kJ, nil, Rational(125, 523)),
        (.protein, .g, nil, 1), (.protein, .mg, nil, Rational(1, 1000)),
        (.vitaminC, .g, nil, 1000), (.vitaminC, .mg, nil, 1), (.vitaminC, .ug, nil, Rational(1, 1000)),
        (.vitaminD, .mg, nil, 1000), (.vitaminD, .ug, nil, 1), (.vitaminD, .iu, nil, Rational(1, 40)),
        (.vitaminA, .iu, .retinol, Rational(3, 10)), (.vitaminA, .iu, .supplementalBetaCarotene, Rational(3, 10)),
        (.vitaminA, .iu, .dietaryBetaCarotene, Rational(1, 20)),
        (.vitaminE, .iu, .naturalVitaminE, Rational(67, 100)), (.vitaminE, .iu, .syntheticVitaminE, Rational(45, 100)),
    ]

    @Test func everyFactorHoldsForAnyAmount() {
        var random = SeededGenerator(seed: 17)
        for row in table {
            for _ in 0..<200 {
                let value = Rational(Int.random(in: 1...99_999, using: &random), 100)
                #expect(
                    UnitConverter.convert(value, from: row.unit, for: row.nutrient, form: row.form).value == value * row.factor,
                    "\(value.canonicalText) \(row.unit) \(row.nutrient.rawValue)"
                )
            }
        }
    }

    /// Without the form, or for a compound, a number would be a guess. A unit of another kind says nothing at all.
    @Test func nothingIsGuessed() {
        for value: Rational in [1, "0.25", 5000] {
            for nutrient in [NutrientID.vitaminA, .vitaminE] {
                #expect(UnitConverter.convert(value, from: .iu, for: nutrient) == .notConvertible(.formRequired))
            }
            for nutrient in [NutrientID.magnesium, .iron, .vitaminD] {
                #expect(UnitConverter.convert(value, from: .mg, for: nutrient, form: .compound) == .notConvertible(.compoundWeight))
            }
            #expect(UnitConverter.convert(value, from: .iu, for: .iron).value == nil)
            #expect(UnitConverter.convert(value, from: .kcal, for: .iron).value == nil)
            #expect(UnitConverter.convert(value, from: .g, for: .energy).value == nil)
        }
    }
}
