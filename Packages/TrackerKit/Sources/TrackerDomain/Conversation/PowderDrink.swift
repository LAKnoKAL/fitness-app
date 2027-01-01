import Foundation

/// "Випив протеїн" leaves out what it was mixed with, and half a litre of milk is more than the powder itself.
enum PowderDrink {
    /// The powder among these foods, unless a liquid is there or named as well.
    static func powder(in components: [MealComponent], saying words: [String]) -> MealComponent? {
        let isLiquidNamed = words.contains { word in liquids.contains { FoodRelation.isSameKind($0, word) } }
        guard !isLiquidNamed, !components.contains(where: { $0.food.basis.unit == .milliliter || $0.portion.entered.unit == .milliliter })
        else { return nil }
        return components.first { component in
            let food = component.food, head = FoodRelation.head(of: food.name)
            // A finished drink is no powder: "протеїновий коктейль", or anything with values per 100 ml.
            guard food.basis.unit == .gram, FoodRelation.isSameKind("порошок", head),
                  !NameMatcher.keywords(head).contains(where: { word in ready.contains(where: word.hasPrefix) }) else { return false }
            return food.nutrients[.protein].map { $0.value * 100 / food.basis.amount >= 40 } ?? true
        }
    }

    private static let liquids = ["вода", "молоко", "кефір", "йогурт", "сік", "кава"]
    private static let ready = ["коктейл", "шейк", "напій", "напо", "батончик", "shake", "drink", "bar", "koktajl", "napój", "napoj", "baton"]

    /// "З молоком 300 мл", "на воді". `nil` when the words name no liquid.
    static func liquid(in text: String) -> ConversationMessage.Liquid? {
        let words = NameMatcher.keywords(text)
        func names(_ liquid: String) -> Bool { words.contains { FoodRelation.isSameKind(liquid, $0) } }
        if names("вода") { return .water }
        return liquids.contains(where: names) || QuantityParser.parse(text).mentions.contains { $0.quantity.unit == .milliliter }
            ? .named(text) : nil
    }

    /// Milk the person has, or the usual one.
    static func milk(in context: ConversationContext) -> [FoodSnapshot] {
        // A cocoa that was finished in two halves is still milk and cocoa.
        let made = MealSuggestions.asMade(
            context.meals.map(\.value) + context.background, batches: context.batches.map(\.value), foods: context.foods
        )
        let eaten = MealSuggestions.recentComponents(from: made, limit: 200).map(\.food)
        var seen: Set<String> = []
        let own = (context.foods.map(\.snapshot) + eaten).filter {
            FoodRelation.isSameKind("молоко", FoodRelation.head(of: $0.name)) && seen.insert($0.name.lowercased()).inserted
        }
        return own.isEmpty ? FoodFinder(context: context).matches("молоко", limit: 1).map(\.food) : Array(own.prefix(2))
    }

    /// A liquid nobody has named yet. The review asks for the product.
    static func unknown(id: UUID, _ language: AppLanguage) -> MealComponent {
        let name = switch language {
        case .ukrainian: "Рідина"
        case .english: "Liquid"
        }
        let food = FoodSnapshot(
            id: StableID.make("named-food", id.uuidString), name: name, basis: .per100ml, nutrients: NutrientVector(), energyOrigin: .unknown
        )
        return MealComponent(id: id, food: food, portion: .unknown(for: food))
    }
}
