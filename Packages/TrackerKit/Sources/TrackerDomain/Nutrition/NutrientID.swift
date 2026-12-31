/// Identifier of a tracked nutrient. Unknown names are allowed as `custom` so a label is never truncated.
public struct NutrientID: RawRepresentable, Sendable, Hashable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static func custom(_ name: String) -> NutrientID { NutrientID(rawValue: "custom:" + name) }

    public var customName: String? {
        rawValue.hasPrefix("custom:") ? String(rawValue.dropFirst("custom:".count)) : nil
    }

    public static let energy = NutrientID(rawValue: "energy")
    public static let protein = NutrientID(rawValue: "protein")
    public static let fat = NutrientID(rawValue: "fat")
    /// Without fibre, as on European and Ukrainian labels.
    public static let carbohydrate = NutrientID(rawValue: "carbohydrate")
    /// With fibre, as in the USDA tables and on American labels. Kept next to the other one and never added to it.
    public static let totalCarbohydrate = NutrientID(rawValue: "carbohydrate_total")
    public static let fiber = NutrientID(rawValue: "fiber")
    public static let sugars = NutrientID(rawValue: "sugars")
    public static let saturatedFat = NutrientID(rawValue: "saturated_fat")
    /// Salt equivalent in grams. Sodium is shown as salt / 2.5, never stored as a second amount.
    public static let salt = NutrientID(rawValue: "salt")
    public static let polyols = NutrientID(rawValue: "polyols")
    public static let erythritol = NutrientID(rawValue: "erythritol")
    public static let alcohol = NutrientID(rawValue: "alcohol")

    /// µg RAE.
    public static let vitaminA = NutrientID(rawValue: "vitamin_a")
    public static let vitaminC = NutrientID(rawValue: "vitamin_c")
    public static let vitaminD = NutrientID(rawValue: "vitamin_d")
    /// mg alpha-tocopherol.
    public static let vitaminE = NutrientID(rawValue: "vitamin_e")
    public static let vitaminK = NutrientID(rawValue: "vitamin_k")
    public static let thiamin = NutrientID(rawValue: "vitamin_b1")
    public static let riboflavin = NutrientID(rawValue: "vitamin_b2")
    public static let niacin = NutrientID(rawValue: "vitamin_b3")
    public static let pantothenicAcid = NutrientID(rawValue: "vitamin_b5")
    public static let vitaminB6 = NutrientID(rawValue: "vitamin_b6")
    public static let biotin = NutrientID(rawValue: "vitamin_b7")
    /// µg dietary folate equivalents. Folic acid stays separate because the factor depends on how it is taken.
    public static let folate = NutrientID(rawValue: "folate_dfe")
    public static let folicAcid = NutrientID(rawValue: "folic_acid")
    public static let vitaminB12 = NutrientID(rawValue: "vitamin_b12")

    public static let calcium = NutrientID(rawValue: "calcium")
    public static let iron = NutrientID(rawValue: "iron")
    public static let magnesium = NutrientID(rawValue: "magnesium")
    public static let zinc = NutrientID(rawValue: "zinc")
    public static let potassium = NutrientID(rawValue: "potassium")
    public static let phosphorus = NutrientID(rawValue: "phosphorus")
    public static let iodine = NutrientID(rawValue: "iodine")
    public static let selenium = NutrientID(rawValue: "selenium")
    public static let copper = NutrientID(rawValue: "copper")
    public static let manganese = NutrientID(rawValue: "manganese")
    public static let chromium = NutrientID(rawValue: "chromium")
    public static let molybdenum = NutrientID(rawValue: "molybdenum")
    public static let chloride = NutrientID(rawValue: "chloride")

    /// Total oil in a capsule. It overlaps omega-3, EPA and DHA, so these four are never added together.
    public static let fishOil = NutrientID(rawValue: "fish_oil")
    public static let omega3 = NutrientID(rawValue: "omega_3")
    public static let epa = NutrientID(rawValue: "epa")
    public static let dha = NutrientID(rawValue: "dha")

    public static let macros: [NutrientID] = [.protein, .fat, .carbohydrate]
    public static let labelCore: [NutrientID] = [
        .energy, .protein, .fat, .saturatedFat, .carbohydrate, .sugars, .fiber, .salt,
    ]
    public static let vitamins: [NutrientID] = [
        .vitaminA, .vitaminC, .vitaminD, .vitaminE, .vitaminK, .thiamin, .riboflavin, .niacin,
        .pantothenicAcid, .vitaminB6, .biotin, .folate, .folicAcid, .vitaminB12,
    ]
    public static let minerals: [NutrientID] = [
        .calcium, .iron, .magnesium, .zinc, .potassium, .phosphorus, .iodine, .selenium,
        .copper, .manganese, .chromium, .molybdenum, .chloride,
    ]
    public static let fattyAcids: [NutrientID] = [.fishOil, .omega3, .epa, .dha]
    public static let allKnown: [NutrientID] =
        labelCore + [.totalCarbohydrate, .polyols, .erythritol, .alcohol] + vitamins + minerals + fattyAcids

    public var definition: NutrientDefinition {
        NutrientDefinition.known[self] ?? NutrientDefinition(id: self, unit: .mg, group: .other, displayPlaces: 1)
    }
}

extension NutrientID: Codable, CodingKeyRepresentable {
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var codingKey: CodingKey { Key(stringValue: rawValue) }
    public init?<T: CodingKey>(codingKey: T) { self.init(rawValue: codingKey.stringValue) }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct NutrientDefinition: Sendable, Hashable {
    public enum Group: String, Sendable, Hashable, CaseIterable {
        case energy, macro, vitamin, mineral, fattyAcid, other
    }

    public let id: NutrientID
    /// Unit every stored value of this nutrient uses.
    public let unit: NutrientUnit
    public let group: Group
    /// Decimal places for display. Calculations never use the rounded value.
    public let displayPlaces: Int

    static let known: [NutrientID: NutrientDefinition] = {
        var table: [NutrientID: NutrientDefinition] = [:]
        func add(_ ids: [NutrientID], _ unit: NutrientUnit, _ group: Group, _ places: Int) {
            for id in ids { table[id] = NutrientDefinition(id: id, unit: unit, group: group, displayPlaces: places) }
        }
        add([.energy], .kcal, .energy, 0)
        add([.protein, .fat, .carbohydrate, .totalCarbohydrate, .fiber, .sugars, .saturatedFat, .polyols, .erythritol, .alcohol],
            .g, .macro, 1)
        add([.salt], .g, .macro, 2)
        add([.vitaminA, .vitaminD, .vitaminK, .biotin, .folate, .folicAcid, .vitaminB12], .ug, .vitamin, 1)
        add([.vitaminC, .vitaminE, .thiamin, .riboflavin, .niacin, .pantothenicAcid, .vitaminB6], .mg, .vitamin, 1)
        add([.calcium, .iron, .magnesium, .zinc, .potassium, .phosphorus, .copper, .manganese, .chloride],
            .mg, .mineral, 1)
        add([.iodine, .selenium, .chromium, .molybdenum], .ug, .mineral, 1)
        add([.fishOil, .omega3, .epa, .dha], .mg, .fattyAcid, 0)
        return table
    }()
}
