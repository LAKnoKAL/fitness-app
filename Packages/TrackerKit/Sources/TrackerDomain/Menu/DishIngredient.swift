/// Something the estimate takes for granted. The raw value is stored in `MealComponent.assumptions`.
public enum DishAssumption: String, Sendable, Hashable, Codable, CaseIterable {
    /// Cooking fat the menu does not mention.
    case hiddenOil = "hidden_oil"
    case sauceAmount = "sauce_amount"
    /// The menu says "sauce" and not which one.
    case sauceType = "sauce_type"
    case coatingAmount = "coating_amount"
    /// No weight is printed, so this is an ordinary restaurant amount.
    case typicalPortion = "typical_portion"
    /// The printed weight is split between the ingredients in ordinary proportions.
    case splitOfPrintedWeight = "split_of_printed_weight"
    /// Not named on the menu, but usual for a dish with this name.
    case typicalRecipe = "typical_recipe"
    /// The menu offers a choice. The first option is counted.
    case firstOfOptions = "first_of_options"
    case cutNotStated = "cut_not_stated"
    /// Counted with the values of a similar food.
    case similarFood = "similar_food"
    /// The printed weight of a whole fish includes head and bones.
    case ediblePartOfWhole = "edible_part_of_whole"
    /// Most of a soup is counted as broth without nutrients.
    case brothWithoutNutrients = "broth_without_nutrients"
    /// Millilitres are counted as grams.
    case volumeAsWeight = "volume_as_weight"
}

/// What a component is on the plate, in the order an estimate lists them.
public enum DishPart: String, Sendable, Hashable, Codable, CaseIterable {
    /// A dish known as a whole, not split.
    case whole
    case protein, starch, vegetable
    /// Cheese, nuts, fruit and other additions.
    case extra
    case coating, sauce
    /// Oil or butter that stays in the dish.
    case fat
    case drink
}

/// Grams of one ingredient on one plate: least, usual, most.
struct PlateAmount: Sendable, Hashable {
    var low: Rational, usual: Rational, high: Rational

    init(_ low: Rational, _ usual: Rational, _ high: Rational) {
        self.low = low
        self.usual = usual
        self.high = high
    }

    static func * (amount: PlateAmount, factor: Rational) -> PlateAmount {
        PlateAmount(amount.low * factor, amount.usual * factor, amount.high * factor)
    }

    static func + (a: PlateAmount, b: PlateAmount) -> PlateAmount {
        PlateAmount(a.low + b.low, a.usual + b.usual, a.high + b.high)
    }
}

/// Kinds of food a person can name as a whole: "without fish" covers salmon too.
enum FoodTag: Sendable {
    case chicken, poultry, beef, pork, meat, fish, seafood, egg, dairy, cheese, gluten, nuts, legumes, soy
    case rice, potatoes, bread, vegetables, sauce, oil, alcohol
    /// Protein that makes up a main course on its own.
    case main

    static let flesh: Set<FoodTag> = [.meat, .poultry, .fish, .seafood]
    static let animal = flesh.union([.egg, .dairy, .cheese])
}

/// Ingredient a menu can name, with the reference food that stands for it.
struct DishIngredient: Sendable, Hashable {
    let key: String
    let slug: String
    let role: DishPart
    /// Usual restaurant amount. For vegetables this is the weight of each one within the vegetable part.
    let amount: PlateAmount
    var tags: Set<FoodTag> = []
    /// "Риба" or "сир". It gives way to anything more exact with this tag.
    var genericFor: FoodTag?
    var assumptions: [DishAssumption] = []
    /// Ukrainian and English name, when the reference food only stands in for this one.
    var names: [AppLanguage: String] = [:]
    /// Eaten without cooking fat, or the reference food already contains it.
    var needsNoFat = false
    /// Usually served with head and bones unless the menu says "філе".
    var isServedWhole = false
}
