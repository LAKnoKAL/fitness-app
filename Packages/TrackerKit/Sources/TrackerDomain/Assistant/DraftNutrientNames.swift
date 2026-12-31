import Foundation

extension NutrientID {
    /// Nutrient names in an answer are free text, because the schema has no list for them. Known names in three
    /// languages map to tracked nutrients. Anything else is kept under the name the label used.
    init(draftName: String) {
        var words = TextNormalizer.words(draftName)
        if let first = words.first, ["вітамін", "witamina"].contains(first) {
            words = ["vitamin"] + words.dropFirst().map { Self.latinLetters[$0] ?? $0 }
        }
        self = Self.draftNames[words.joined(separator: " ")]
            ?? .custom(draftName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Vitamin letters typed on a Ukrainian keyboard.
    private static let latinLetters = ["а": "a", "в": "b", "с": "c", "д": "d", "е": "e", "к": "k"]

    private static let draftNames: [String: NutrientID] = {
        let spellings: [(NutrientID, [String])] = [
            (.energy, ["calories", "kcal", "energy value", "енергія", "енергетична цінність", "калорійність",
                       "energia", "wartość energetyczna", "kalorie"]),
            (.protein, ["proteins", "білки", "білок", "białko"]),
            (.fat, ["fats", "total fat", "жири", "жир", "tłuszcz", "tłuszcze"]),
            (.saturatedFat, ["saturates", "saturated", "saturated fats", "of which saturates", "насичені",
                             "насичені жири", "насичені жирні кислоти", "nasycone", "kwasy tłuszczowe nasycone"]),
            (.carbohydrate, ["carbohydrates", "carbs", "total carbohydrate", "total carbohydrates", "вуглеводи",
                             "węglowodany"]),
            (.sugars, ["sugar", "total sugars", "of which sugars", "цукри", "цукор", "cukry"]),
            (.fiber, ["fibre", "dietary fiber", "dietary fibre", "клітковина", "харчові волокна", "błonnik",
                      "błonnik pokarmowy"]),
            (.salt, ["сіль", "sól"]), (.sodiumOnLabel, ["sodium", "натрій", "sód"]),
            (.thiamin, ["thiamin", "thiamine"]), (.riboflavin, ["riboflavin"]), (.niacin, ["niacin"]),
            (.pantothenicAcid, ["pantothenic acid"]), (.biotin, ["biotin"]), (.folate, ["folate"]),
            (.calcium, ["кальцій", "wapń"]), (.iron, ["залізо", "żelazo"]), (.magnesium, ["магній", "magnez"]),
            (.zinc, ["цинк", "cynk"]), (.potassium, ["калій", "potas"]), (.phosphorus, ["фосфор", "fosfor"]),
            (.iodine, ["йод", "jod"]), (.selenium, ["селен", "selen"]),
        ]
        // Both sides go through the same splitting, so "vitamin_b12", "Vitamin B12" and "Вітамін В12" agree.
        func key(_ name: String) -> String { TextNormalizer.words(name).joined(separator: " ") }
        var table: [String: NutrientID] = [:]
        for id in allKnown { table[key(id.rawValue)] = id }
        for (id, names) in spellings { for name in names { table[key(name)] = id } }
        return table
    }()
}
