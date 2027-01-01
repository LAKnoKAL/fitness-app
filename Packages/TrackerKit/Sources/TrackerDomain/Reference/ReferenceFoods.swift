import Foundation

/// Generic foods that work offline. Values come from USDA FoodData Central (public domain) and keep
/// their FDC ID, so every number can be traced.
public struct ReferenceFood: Sendable, Hashable, Identifiable {
    public let id: String
    public let snapshot: FoodSnapshot
    /// Display names by language code: "uk", "en", "pl".
    public let names: [String: String]
    public let aliases: [String]
    let searchable: [SearchableName]
    /// Names a person may use, without the USDA description.
    var spoken: [SpokenName] = []

    struct SpokenName: Sendable, Hashable {
        let words: SearchableName
        /// "Молоко 2,5%"
        let percentages: [Rational]
        /// "Рис": one word is enough to mean this food.
        let isPlain: Bool

        init(_ name: String) {
            words = SearchableName(name)
            percentages = name.contains("%") ? NumberScanner.scan(TextNormalizer.normalize(name)).map(\.value) : []
            isPlain = words.words.count == 1 && percentages.isEmpty
        }
    }

    public func name(_ language: AppLanguage) -> String { names[language.rawValue] ?? snapshot.name }
    public var searchNames: [String] { Array(names.values) + aliases }

    /// Copy named in the person's language, ready to embed in a meal.
    public func snapshot(named language: AppLanguage) -> FoodSnapshot {
        var copy = snapshot
        copy.name = name(language)
        return copy
    }
}

public enum ReferenceFoods {
    public static let version = "USDA SR Legacy 2018-04"
    static let attribution = "U.S. Department of Agriculture, FoodData Central"

    public static let all: [ReferenceFood] = load()

    private static let bySlug = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    private static let bySnapshot = Dictionary(all.map { ($0.snapshot.id, $0) }, uniquingKeysWith: { first, _ in first })

    public static subscript(_ slug: String) -> ReferenceFood? { bySlug[slug] }

    /// The generic food a snapshot was copied from. It is also known by names that the entry does not show.
    static func food(of snapshot: FoodSnapshot) -> ReferenceFood? { bySnapshot[snapshot.id] }

    /// Best matches first. An empty query returns nothing.
    public static func search(_ text: String, limit: Int = 20) -> [ReferenceFood] {
        matches(text).prefix(limit).map(\.food)
    }

    /// Foods the words really name: by a one-word name ("рис") or by all words of a longer one ("соєвий соус"). "Соус" and "fish"
    /// alone say too little to choose one, and "sałatka" is not "sałata". Best first, in the order of the table when they fit equally well.
    static func named(_ text: String, fatPercentage: Rational?, threshold: Double) -> [(food: ReferenceFood, score: Double)] {
        let query = SearchableName(text), said = Set(query.words.filter { !$0.isLeftOut }.map(\.stem))
        return all.compactMap { food -> (food: ReferenceFood, score: Double)? in
            let isWritten = fatPercentage.map { stated in food.spoken.contains { $0.percentages.contains(stated) } } ?? false
            if let fatPercentage, !isWritten {
                guard !food.names.values.contains(where: { $0.contains("%") }), let fat = food.snapshot.nutrients[.fat]?.value,
                      (fat - fatPercentage).magnitude <= "0.4" else { return nil }
            }
            // "Молоко 1%" is a name only when somebody says the number.
            let names = food.spoken.filter { name in name.percentages.isEmpty || fatPercentage.map(name.percentages.contains) ?? false }
            let isMeant = names.contains { name in name.isPlain && name.words.words.contains { said.contains($0.stem) } }
            let fits = names.map { NameMatcher.fit(query, $0.words) }.filter { fit in
                fit.score >= threshold && !(query.words.count == 1 && fit.isDerived)
                    && (isMeant || fit.isWholeName || (fatPercentage != nil && fit.isAboutFood))
            }
            return fits.map(\.score).max().map { (food, $0 + (isWritten ? 0.3 : 0)) }
        }.sorted { $0.score > $1.score }
    }

    /// Foods that fit equally well keep the order of the table, where the usual form comes first.
    static func matches(_ text: String, threshold: Double = 0.55) -> [(food: ReferenceFood, score: Double)] {
        NameMatcher.ranked(text, in: all, threshold: threshold, names: \.searchable).map { ($0.value, $0.score) }
    }

    private struct Row: Decodable {
        struct Names: Decodable { let uk: String, en: String, pl: String }
        let slug: String, fdcId: Int, description: String, state: String
        let names: Names
        let aliases: [String: [String]]
        /// One of the two is there.
        let per100g: [String: Rational?]?, per100ml: [String: Rational?]?
        /// Weight of one US fluid ounce, from the portions of the same record.
        let gramsPerFluidOunce: Rational?
        /// Grams per millilitre, where no portion is needed to know it.
        let density: Rational?
        /// Only what is poured has one of the two.
        var isLiquid: Bool { gramsPerFluidOunce != nil || density != nil }
    }

    private static let millilitersPerFluidOunce: Rational = "29.5735295625"

    /// What a level spoon of a liquid holds. How much of a powder fits on one differs from food to food and from hand to hand, so
    /// that stays a question. The spoon at hand can be another one, which makes the weight an estimate.
    private static let liquidSpoons = [(MeasureUnit.tablespoon, Rational(15)), (.teaspoon, 5)].map { unit, milliliters in
        SpoonCalibration(unit: unit, equals: Measure(milliliters, .milliliter), origin: .acceptedEstimate)
    }

    private static let columns: [String: (NutrientID, NutrientUnit)] = [
        "energy_kcal": (.energy, .kcal), "protein_g": (.protein, .g), "fat_g": (.fat, .g),
        "carbohydrate_g": (.carbohydrate, .g), "fiber_g": (.fiber, .g), "sugars_g": (.sugars, .g),
        "saturated_fat_g": (.saturatedFat, .g), "sodium_mg": (.sodiumOnLabel, .mg),
        "vitamin_a_rae_ug": (.vitaminA, .ug), "vitamin_c_mg": (.vitaminC, .mg), "vitamin_d_ug": (.vitaminD, .ug),
        "vitamin_e_mg": (.vitaminE, .mg), "vitamin_k_ug": (.vitaminK, .ug), "thiamin_mg": (.thiamin, .mg),
        "riboflavin_mg": (.riboflavin, .mg), "niacin_mg": (.niacin, .mg),
        "pantothenic_acid_mg": (.pantothenicAcid, .mg), "vitamin_b6_mg": (.vitaminB6, .mg),
        "folate_dfe_ug": (.folate, .ug), "vitamin_b12_ug": (.vitaminB12, .ug), "calcium_mg": (.calcium, .mg),
        "iron_mg": (.iron, .mg), "magnesium_mg": (.magnesium, .mg), "zinc_mg": (.zinc, .mg),
        "potassium_mg": (.potassium, .mg), "phosphorus_mg": (.phosphorus, .mg), "selenium_ug": (.selenium, .ug),
        "copper_mg": (.copper, .mg), "epa_g": (.epa, .g), "dha_g": (.dha, .g),
    ]

    private static func load() -> [ReferenceFood] {
        guard let url = Bundle.module.url(forResource: "reference-foods", withExtension: "json"),
              let data = try? Data(contentsOf: url), let rows = try? JSONDecoder().decode([Row].self, from: data) else {
            assertionFailure("Reference foods are missing from the bundle")
            return []
        }
        return rows.map { row in
            let basis: Measure = row.per100g == nil ? .per100ml : .per100g
            let facts = (row.per100g ?? row.per100ml ?? [:]).compactMap { key, value -> LabelFact? in
                guard let value, let (nutrient, unit) = columns[key] else { return nil }
                return LabelFact(nutrient, value, unit)
            }
            // US data: carbohydrate "by difference" includes fibre.
            let label = LabelNormalizer.normalize(facts, basis: basis, convention: .total, allowMacroEnergy: false)
            let snapshot = FoodSnapshot(
                id: StableID.make("reference-food", String(row.fdcId), version), name: row.names.uk,
                basis: basis, nutrients: label.nutrients,
                density: row.density ?? row.gramsPerFluidOunce.map { $0 / millilitersPerFluidOunce },
                calibrations: row.isLiquid ? liquidSpoons : [],
                state: PreparationState(rawValue: row.state) ?? .unknown,
                carbohydrateConvention: label.convention, energyOrigin: label.energyOrigin,
                source: FoodSource(
                    kind: .referenceTable, identifier: "FDC " + String(row.fdcId), market: "US", version: version,
                    attribution: attribution
                )
            )
            let names = ["uk": row.names.uk, "en": row.names.en, "pl": row.names.pl]
            let aliases = row.aliases.values.flatMap { $0 } + [row.description]
            return ReferenceFood(
                id: row.slug, snapshot: snapshot, names: names, aliases: aliases,
                searchable: (Array(names.values) + aliases).map(SearchableName.init),
                spoken: (Array(names.values) + row.aliases.values.flatMap(\.self)).map(ReferenceFood.SpokenName.init)
            )
        }
    }
}
