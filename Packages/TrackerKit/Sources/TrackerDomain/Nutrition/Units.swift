/// Unit a nutrient value was written in. Raw values match `FoodDraft.schema.json`.
public enum NutrientUnit: String, Sendable, Hashable, Codable, CaseIterable {
    case kcal, kJ, g, mg, ug
    case iu = "IU"
    case percentDV = "percent_DV"

    /// Micrograms per unit, for mass units only.
    var micrograms: Rational? {
        switch self {
        case .g: 1_000_000
        case .mg: 1000
        case .ug: 1
        case .kcal, .kJ, .iu, .percentDV: nil
        }
    }
}

/// Unit an amount of food was described in. Raw values match `FoodDraft.schema.json` where it has them.
public enum MeasureUnit: String, Sendable, Hashable, Codable, CaseIterable {
    case gram = "g"
    case milliliter = "ml"
    case piece
    case slice
    case serving
    case package
    case batch = "fraction_of_batch"
    case tablespoon = "tbsp"
    case teaspoon = "tsp"
    case scoop

    /// Spoons and scoops never have a universal weight. They need a label statement or the person's own calibration.
    public var needsCalibration: Bool { self == .tablespoon || self == .teaspoon || self == .scoop }
}

/// Chemical form, needed before some units can be converted.
public enum NutrientForm: String, Sendable, Hashable, Codable, CaseIterable {
    case retinol
    case supplementalBetaCarotene
    case dietaryBetaCarotene
    case naturalVitaminE
    case syntheticVitaminE
    /// The label states a compound (for example magnesium glycinate) rather than the element.
    case compound
    case elemental

    /// Micrograms of beta-carotene that are worth 1 µg of vitamin A (RAE), from the FDA guidance named at the IU factors.
    /// `nil` for everything else.
    var betaCarotenePerVitaminA: Rational? {
        switch self {
        case .supplementalBetaCarotene: 2
        case .dietaryBetaCarotene: 12
        default: nil
        }
    }
}

/// What a weight next to beta-carotene stands for. Labels print either, and one is half or a twelfth of the other.
public enum CaroteneWeight: String, Sendable, Hashable, Codable, CaseIterable {
    /// Of the beta-carotene itself: "beta-carotene 6 mg".
    case substance
    /// Already worked out as vitamin A: "900 µg RAE (as beta-carotene)".
    case vitaminA
}

public enum UnitConversion: Sendable, Hashable {
    case converted(Rational)
    case notConvertible(Reason)

    public enum Reason: String, Sendable, Hashable, Codable {
        /// The unit does not describe this nutrient (grams of energy, kcal of iron).
        case wrongDimension
        /// IU depends on the chemical form, and the label did not say which.
        case formRequired
        /// A percentage needs a stated reference table and jurisdiction.
        case referenceRequired
        /// A compound weight does not reveal the elemental amount.
        case compoundWeight
        /// A weight of beta-carotene that may be worked out as vitamin A already. See `CaroteneWeight`.
        case caroteneWeightRequired
    }

    public var value: Rational? {
        if case .converted(let value) = self { return value }
        return nil
    }
}

public enum UnitConverter {
    public static let kilojoulesPerKilocalorie: Rational = "4.184"

    /// Converts to the nutrient's canonical unit, or explains why that would be a guess.
    public static func convert(
        _ value: Rational, from unit: NutrientUnit, for nutrient: NutrientID, form: NutrientForm? = nil,
        carotene: CaroteneWeight? = nil
    ) -> UnitConversion {
        let target = nutrient.definition.unit
        if form == .compound { return .notConvertible(.compoundWeight) }
        switch unit {
        case .kcal:
            return target == .kcal ? .converted(value) : .notConvertible(.wrongDimension)
        case .kJ:
            return target == .kcal
                ? .converted(value / kilojoulesPerKilocalorie) : .notConvertible(.wrongDimension)
        case .g, .mg, .ug:
            guard let from = unit.micrograms, let to = target.micrograms else {
                return .notConvertible(.wrongDimension)
            }
            let weight = value * from / to
            guard nutrient == .vitaminA, let ratio = form?.betaCarotenePerVitaminA else { return .converted(weight) }
            switch carotene {
            case .vitaminA: return .converted(weight)
            case .substance: return .converted(weight / ratio)
            case nil: return .notConvertible(.caroteneWeightRequired)
            }
        case .iu:
            return convertInternationalUnits(value, for: nutrient, form: form)
        case .percentDV:
            return .notConvertible(.referenceRequired)
        }
    }

    /// 40 IU = 1 µg holds for vitamin D only. Vitamins A and E depend on the form. Factors: FDA, "Converting Units of
    /// Measure for Folate, Niacin, and Vitamins A, D, and E", August 2019, tables 3, 4 and 6.
    private static func convertInternationalUnits(
        _ value: Rational, for nutrient: NutrientID, form: NutrientForm?
    ) -> UnitConversion {
        switch nutrient {
        case .vitaminD:
            return .converted(value / 40)
        case .vitaminA:
            switch form {
            case .retinol, .supplementalBetaCarotene: return .converted(value * "0.3")
            case .dietaryBetaCarotene: return .converted(value * "0.05")
            default: return .notConvertible(.formRequired)
            }
        case .vitaminE:
            switch form {
            case .naturalVitaminE: return .converted(value * "0.67")
            case .syntheticVitaminE: return .converted(value * "0.45")
            default: return .notConvertible(.formRequired)
            }
        default:
            return .notConvertible(.wrongDimension)
        }
    }
}
