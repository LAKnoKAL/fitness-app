/// Whose label rules a percentage follows. "100 % NRV" and "100 % DV" are different amounts.
public enum LabelJurisdiction: String, Sendable, Hashable, Codable, CaseIterable {
    case europeanUnion = "EU"
    case unitedStates = "US"
}

/// One row of a bundled reference table.
public struct NutrientReferenceValue: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// The amount that "100 %" means on a label. It is not a recommendation for one person, and an
        /// upper limit of any kind is never bundled.
        case labelReference
    }

    public let nutrient: NutrientID
    public let value: Rational
    /// Always the canonical unit of `nutrient`.
    public let unit: NutrientUnit
    public let kind: Kind
    public let jurisdiction: LabelJurisdiction
    /// Legal text and consolidation the row was taken from.
    public let version: String

    public var id: String { jurisdiction.rawValue + ":" + nutrient.rawValue }

    /// An amount as a share of this value: 1 is 100 %.
    public func share(of amount: Rational) -> Rational { amount / value }
}

/// Label reference values. A percentage means nothing without a stated jurisdiction, so nothing here has a
/// default one.
public enum NutrientReference {
    /// In the order of the legal text.
    public static func table(_ jurisdiction: LabelJurisdiction) -> [NutrientReferenceValue] {
        tables[jurisdiction] ?? []
    }

    public static func value(for nutrient: NutrientID, in jurisdiction: LabelJurisdiction) -> NutrientReferenceValue? {
        index[jurisdiction]?[nutrient]
    }

    /// Amount in the canonical unit behind a percentage, or `nil` when the table has no such nutrient.
    /// The EU row is folic acid and the US row is folate in DFE; neither stands in for the other.
    public static func amount(
        percent: Rational, of nutrient: NutrientID, in jurisdiction: LabelJurisdiction
    ) -> Rational? {
        value(for: nutrient, in: jurisdiction).map { $0.value * percent / 100 }
    }

    /// Regulation (EU) No 1169/2011, Annex XIII, Part A.1. Read on EUR-Lex on 2026-12-27.
    private static let european: [(NutrientID, Rational)] = [
        (.vitaminA, 800), (.vitaminD, 5), (.vitaminE, 12), (.vitaminK, 75), (.vitaminC, 80), (.thiamin, "1.1"),
        (.riboflavin, "1.4"), (.niacin, 16), (.vitaminB6, "1.4"), (.folicAcid, 200), (.vitaminB12, "2.5"),
        (.biotin, 50), (.pantothenicAcid, 6), (.potassium, 2000), (.chloride, 800), (.calcium, 800),
        (.phosphorus, 700), (.magnesium, 375), (.iron, 14), (.zinc, 10), (.copper, 1), (.manganese, 2),
        (.selenium, 55), (.chromium, 40), (.molybdenum, 50), (.iodine, 150),
    ]

    /// 21 CFR 101.9(c)(8)(iv), adults and children of four years and older. Compared with the FDA's table of Daily
    /// Values (page of 2024-03-05) on 2026-12-28.
    private static let american: [(NutrientID, Rational)] = [
        (.vitaminA, 900), (.vitaminC, 90), (.calcium, 1300), (.iron, 18), (.vitaminD, 20), (.vitaminE, 15),
        (.vitaminK, 120), (.thiamin, "1.2"), (.riboflavin, "1.3"), (.niacin, 16), (.vitaminB6, "1.7"),
        (.folate, 400), (.vitaminB12, "2.4"), (.biotin, 30), (.pantothenicAcid, 5), (.phosphorus, 1250),
        (.iodine, 150), (.magnesium, 420), (.zinc, 11), (.selenium, 55), (.copper, "0.9"), (.manganese, "2.3"),
        (.chromium, 35), (.molybdenum, 45), (.chloride, 2300), (.potassium, 4700),
    ]

    private static let tables: [LabelJurisdiction: [NutrientReferenceValue]] = [
        .europeanUnion: rows(european, .europeanUnion, version: "Regulation (EU) 1169/2011 Annex XIII, consolidated 2025-04-01"),
        .unitedStates: rows(american, .unitedStates, version: "21 CFR 101.9(c)(8)(iv)"),
    ]

    private static let index = tables.mapValues { rows in
        Dictionary(rows.map { ($0.nutrient, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func rows(
        _ values: [(NutrientID, Rational)], _ jurisdiction: LabelJurisdiction, version: String
    ) -> [NutrientReferenceValue] {
        values.map { nutrient, value in
            NutrientReferenceValue(
                nutrient: nutrient, value: value, unit: nutrient.definition.unit, kind: .labelReference,
                jurisdiction: jurisdiction, version: version
            )
        }
    }
}

/// An upper amount the person typed in, for example from their clinician or a package leaflet.
/// It only warns. It is never a target, never part of a goal and never suggested by the app.
public struct PersonalUpperReference: Sendable, Hashable, Codable, Identifiable {
    /// Some limits cover everything, others only what comes from supplements and medication.
    public enum Scope: String, Sendable, Hashable, Codable, CaseIterable { case total, supplementsOnly }

    public enum Comparison: Sendable, Hashable {
        case above(by: Rational)
        case notAbove
        /// Below so far, but something in scope has no known amount.
        case unknown
    }

    public var nutrient: NutrientID
    /// Canonical unit of `nutrient`.
    public var value: Rational
    public var scope: Scope
    /// Where the person got the number.
    public var note: String?

    public var id: String { nutrient.rawValue + ":" + scope.rawValue }

    public init(nutrient: NutrientID, value: Rational, scope: Scope, note: String? = nil) {
        self.nutrient = nutrient
        self.value = value
        self.scope = scope
        self.note = note
    }

    /// Upper amounts are per day, so `intake` should cover one day.
    public func comparison(with intake: NutrientIntake) -> Comparison {
        let amount = scope == .total ? intake[nutrient].combined : intake[nutrient].supplements
        // Unknown contributions can only add, so a known excess stays an excess.
        if amount.known > value { return .above(by: amount.known - value) }
        return amount.unknownCount == 0 && amount.known + amount.upToExtra <= value ? .notAbove : .unknown
    }
}
