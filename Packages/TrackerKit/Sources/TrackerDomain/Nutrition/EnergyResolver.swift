/// Where a kcal value came from. Stated energy always wins over anything calculated.
public enum EnergyOrigin: String, Sendable, Hashable, Codable {
    case stated
    case convertedFromKilojoules
    case estimatedFromMacros
    case unknown
}

public enum LabelWarning: Sendable, Hashable, Codable {
    /// Stated kcal and stated kJ disagree.
    case energyUnitsDisagree(kcal: Rational, fromKilojoules: Rational)
    /// Stated energy differs materially from the macro estimate. The stated value is kept.
    case energyDiffersFromMacros(stated: Rational, estimated: Rational)
    case exceedsBasis(NutrientID)
    case macrosExceedBasis
    case partExceedsWhole(part: NutrientID, whole: NutrientID)
    case saltAndSodiumDisagree
    case duplicateValues(NutrientID)
    case unitNotConverted(NutrientID, NutrientUnit, UnitConversion.Reason)
    case negativeValue(NutrientID)
}

public enum EnergyResolver {
    /// Adjustable engineering heuristic, not a nutrition rule: flag only differences above both limits.
    public static let mismatchFraction: Rational = "0.10"
    public static let mismatchPer100: Rational = 20

    /// Rough macro estimate. Returns `nil` unless protein, fat and carbohydrate are all known, and also when fibre is
    /// stated but nobody knows whether the carbohydrate figure contains it.
    ///
    /// Fibre, polyols, erythritol and alcohol are handled separately, after removing the ones the
    /// carbohydrate figure already contains. Sugars and saturated fat are parts of other values and
    /// are never added.
    public static func macroEstimate(
        _ vector: NutrientVector, convention: CarbohydrateConvention
    ) -> Rational? {
        guard let protein = vector[.protein]?.value, let fat = vector[.fat]?.value,
              let carbohydrate = vector[.carbohydrate]?.value else { return nil }
        let erythritol = vector[.erythritol]?.value ?? 0
        // Erythritol is one of the polyols. A label may print only the part or only the total.
        let polyols = max(vector[.polyols]?.value ?? 0, erythritol)
        var digestible = carbohydrate - polyols
        var fiberEnergy: Rational = 0
        if let fiber = vector[.fiber]?.value {
            switch convention {
            case .total:
                digestible -= fiber
                fiberEnergy = fiber * 2
            case .available:
                fiberEnergy = fiber * 2
            case .unknown:
                if !fiber.isZero { return nil }
            }
        }
        return protein * 4 + fat * 9 + max(0, digestible) * 4 + fiberEnergy
            + (polyols - erythritol) * "2.4" + (vector[.alcohol]?.value ?? 0) * 7
    }

    /// Checks a label for contradictions. Never changes a value.
    public static func warnings(
        for vector: NutrientVector, basis: Measure, convention: CarbohydrateConvention, energyOrigin: EnergyOrigin
    ) -> [LabelWarning] {
        var found: [LabelWarning] = []
        if basis.unit == .gram {
            var macroSum: Rational = 0
            for id in [NutrientID.protein, .fat, .carbohydrate, .salt] {
                guard let value = vector[id]?.value else { continue }
                if value > basis.amount { found.append(.exceedsBasis(id)) }
                macroSum += value
            }
            // One gram of tolerance covers ordinary label rounding.
            if macroSum > basis.amount + 1 { found.append(.macrosExceedBasis) }
        }
        for (part, whole) in [(NutrientID.sugars, NutrientID.carbohydrate), (.saturatedFat, .fat)] {
            if let small = vector[part]?.value, let large = vector[whole]?.value, small > large {
                found.append(.partExceedsWhole(part: part, whole: whole))
            }
        }
        if energyOrigin == .stated || energyOrigin == .convertedFromKilojoules, let stated = vector[.energy]?.value {
            // Without a known convention the energy is only in doubt when neither reading of the label explains it.
            let estimates = (convention == .unknown ? [CarbohydrateConvention.total, .available] : [convention])
                .compactMap { macroEstimate(vector, convention: $0) }
            if let closest = estimates.min(by: { ($0 - stated).magnitude < ($1 - stated).magnitude }),
               isMaterial(stated, closest, basis: basis) {
                found.append(.energyDiffersFromMacros(stated: stated, estimated: closest))
            }
        }
        return found
    }

    static func isMaterial(_ a: Rational, _ b: Rational, basis: Measure) -> Bool {
        let difference = (a - b).magnitude
        let isWeighed = basis.unit == .gram || basis.unit == .milliliter
        let absoluteLimit = isWeighed ? mismatchPer100 * basis.amount / 100 : mismatchPer100
        return difference > absoluteLimit && difference > max(a, b) * mismatchFraction
    }
}

/// One value exactly as printed, before conversion.
public struct LabelFact: Sendable, Hashable, Codable {
    public var nutrient: NutrientID
    public var value: Rational?
    public var unit: NutrientUnit
    public var qualifier: NutrientAmount.Qualifier
    public var form: NutrientForm?
    public var visibleText: String?

    public init(
        _ nutrient: NutrientID, _ value: Rational?, _ unit: NutrientUnit,
        qualifier: NutrientAmount.Qualifier = .equals, form: NutrientForm? = nil, visibleText: String? = nil
    ) {
        self.nutrient = nutrient
        self.value = value
        self.unit = unit
        self.qualifier = qualifier
        self.form = form
        self.visibleText = visibleText
    }
}

/// Raw "sodium" lines are folded into salt so the two never count twice.
extension NutrientID {
    public static let sodiumOnLabel = NutrientID(rawValue: "sodium")
    static let saltPerSodium: Rational = "2.5"
}

public struct NormalizedLabel: Sendable, Hashable {
    public var nutrients: NutrientVector
    public var energyOrigin: EnergyOrigin
    public var warnings: [LabelWarning]
    /// What the carbohydrate figure in `nutrients` means. Store this one, not the convention that was printed: the fibre
    /// may be out of it by now, and taking it out twice would be wrong.
    public var convention: CarbohydrateConvention
}

/// Turns printed facts into canonical nutrients without inventing anything.
public enum LabelNormalizer {
    public static func normalize(
        _ facts: [LabelFact], basis: Measure, convention: CarbohydrateConvention = .unknown,
        allowMacroEnergy: Bool = true
    ) -> NormalizedLabel {
        var vector = NutrientVector()
        var warnings: [LabelWarning] = []
        var statedKcal: Rational?
        var fromKilojoules: Rational?
        var saltFromSodium: NutrientAmount?

        for fact in facts {
            guard let value = fact.value else { continue }
            if value.isNegative {
                warnings.append(.negativeValue(fact.nutrient))
                continue
            }
            if fact.nutrient == .energy {
                switch fact.unit {
                case .kcal: statedKcal = statedKcal ?? value
                case .kJ: fromKilojoules = fromKilojoules ?? value / UnitConverter.kilojoulesPerKilocalorie
                default: warnings.append(.unitNotConverted(.energy, fact.unit, .wrongDimension))
                }
                continue
            }
            if fact.nutrient == .sodiumOnLabel {
                guard let micrograms = fact.unit.micrograms else {
                    warnings.append(.unitNotConverted(.sodiumOnLabel, fact.unit, .wrongDimension))
                    continue
                }
                let salt = value * micrograms / 1_000_000 * NutrientID.saltPerSodium
                saltFromSodium = saltFromSodium ?? NutrientAmount(salt, qualifier: fact.qualifier)
                continue
            }
            switch UnitConverter.convert(value, from: fact.unit, for: fact.nutrient, form: fact.form) {
            case .converted(let canonical):
                if let existing = vector[fact.nutrient] {
                    // The same dose printed twice (25 µg and 1000 IU) counts once.
                    if !Self.agree(existing.value, canonical) { warnings.append(.duplicateValues(fact.nutrient)) }
                } else {
                    vector[fact.nutrient] = NutrientAmount(canonical, qualifier: fact.qualifier)
                }
            case .notConvertible(let reason):
                if vector[fact.nutrient] == nil {
                    warnings.append(.unitNotConverted(fact.nutrient, fact.unit, reason))
                }
            }
        }

        if let salt = saltFromSodium {
            if let stated = vector[.salt] {
                if !agree(stated.value, salt.value) { warnings.append(.saltAndSodiumDisagree) }
            } else {
                vector[.salt] = salt
            }
        }

        var origin = EnergyOrigin.unknown
        if let statedKcal {
            vector[.energy] = NutrientAmount(statedKcal)
            origin = .stated
            if let fromKilojoules, EnergyResolver.isMaterial(statedKcal, fromKilojoules, basis: basis) {
                warnings.append(.energyUnitsDisagree(kcal: statedKcal, fromKilojoules: fromKilojoules))
            }
        } else if let fromKilojoules {
            vector[.energy] = NutrientAmount(fromKilojoules)
            origin = .convertedFromKilojoules
        } else if allowMacroEnergy, let estimate = EnergyResolver.macroEstimate(vector, convention: convention) {
            vector[.energy] = NutrientAmount(estimate, qualifier: .approximate)
            origin = .estimatedFromMacros
        }
        warnings += EnergyResolver.warnings(
            for: vector, basis: basis, convention: convention, energyOrigin: origin
        )
        // One day must not add up two definitions. Checks and the estimate above still looked at the printed figures.
        var convention = convention
        if convention == .total, let total = vector[.carbohydrate], let fiber = vector[.fiber] {
            vector[.totalCarbohydrate] = total
            vector[.carbohydrate] = NutrientAmount(max(0, total.value - fiber.value), qualifier: total.qualifier)
            convention = .available
        }
        return NormalizedLabel(nutrients: vector, energyOrigin: origin, warnings: warnings, convention: convention)
    }

    /// Label rounding tolerance for two statements of the same amount.
    private static func agree(_ a: Rational, _ b: Rational) -> Bool {
        (a - b).magnitude <= max(a, b) * "0.1"
    }
}
