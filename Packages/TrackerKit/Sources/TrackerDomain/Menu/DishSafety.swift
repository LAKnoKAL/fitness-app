import Foundation

/// Something to tell the person before they order. None of these is a promise that a dish is safe.
public enum OrderNotice: Sendable, Hashable {
    /// Dairy is common in something the menu names. Carries those words.
    case mayContainDairy([String])
    /// The menu lists ingredients and no dairy among them. That is not proof.
    case dairyNotListed
    /// The menu does not say what is in the dish.
    case dairyUnknown
    /// The menu calls it lactose-free. The milk protein is still there.
    case statedLactoseFree
    /// The menu states that there is no dairy.
    case statedDairyFree
    /// The menu is too vague to rule out something the person avoids. Carries their words.
    case mayContain(String)
    /// Ingredients the app does not know. They could hold anything the person avoids. Carries those words.
    case unrecognized([String])
}

/// Why a dish is not offered.
public enum SetAsideReason: Sendable, Hashable {
    case soldOut
    /// Carries the words of the menu that say so.
    case containsDairy([String])
    /// Contains something the person asked to avoid. Carries their words.
    case excluded(String)
    case drink
}

/// Whether a dish suits what the person cannot or does not want to eat.
struct DishSafety: Sendable {
    private(set) var conflict: SetAsideReason?
    private(set) var isUncertain = false
    private(set) var notices: [OrderNotice] = []

    init(_ dish: MenuDish, estimate: DishEstimate?, preferences: DietPreferences, exclusions: [DishExclusion]) {
        let contents = DishReader.contents(name: dish.name, details: dish.details)
        let foods = exclusions.filter { !$0.isLactose }
        for exclusion in foods {
            switch exclusion.presence(in: contents) {
            case .certain: conflict = conflict ?? .excluded(exclusion.text)
            case .possible:
                isUncertain = true
                notices.append(.mayContain(exclusion.text))
            case .none: break
            }
        }
        // "Молочне" on the list of things to avoid asks for the same care as an allergy.
        let avoidsMilk = preferences.hasMilkAllergy || exclusions.contains(where: \.isDairy)
        let avoidsDairy = avoidsMilk || preferences.isLactoseIntolerant || exclusions.contains(where: \.isLactose)
        // A stranger on the list could be anything. Without a list and without a word the app knows, all of it is a stranger.
        let strangers = contents.strangers.isEmpty && contents.isEmpty ? [dish.name] : contents.strangers
        if avoidsDairy { checkDairy(dish, estimate: estimate, isAllergy: avoidsMilk, knowsAll: strangers.isEmpty) }
        let isStated = dish.dairy.isStatedDairyFree || dish.dairy.status == .lactoseFree && !avoidsMilk
        if !strangers.isEmpty, !foods.isEmpty || avoidsDairy && !isStated && dish.dairy.status == .notListed {
            isUncertain = true
            notices.append(.unrecognized(strangers))
        }
    }

    private mutating func checkDairy(_ dish: MenuDish, estimate: DishEstimate?, isAllergy: Bool, knowsAll: Bool) {
        switch dish.dairy.status {
        case .explicit:
            conflict = conflict ?? .containsDairy(dish.dairy.hints)
        case _ where isAllergy && !dish.dairy.lactoseFreeItems.isEmpty:
            // Lactose-free milk is still milk.
            conflict = conflict ?? .containsDairy(dish.dairy.lactoseFreeItems)
        case .lactoseFree where isAllergy:
            conflict = conflict ?? .containsDairy(dish.dairy.hints)
        case .lactoseFree:
            notices.append(.statedLactoseFree)
        case .possible:
            isUncertain = true
            notices.append(.mayContainDairy(dish.dairy.hints))
        case .notListed where dish.dairy.isStatedDairyFree:
            notices.append(.statedDairyFree)
        case .notListed, .unknown:
            // The usual recipe can hold dairy the menu does not mention, such as the sour cream in borscht.
            let usual = (estimate?.components ?? []).filter { $0.food.dairy == .explicit }.map(\.food.name)
            if !usual.isEmpty {
                isUncertain = true
                notices.append(.mayContainDairy(usual))
            } else if dish.dairy.status == .unknown {
                isUncertain = true
                notices.append(.dairyUnknown)
            } else if knowsAll {
                // Good enough to rank ahead for an intolerance. With an allergy only a clear statement counts.
                isUncertain = isUncertain || isAllergy
                notices.append(.dairyNotListed)
            }
        }
    }
}

/// One thing a person avoids, in their own words: "риба", "цибуля", "seafood".
struct DishExclusion: Sendable {
    enum Presence { case none, possible, certain }

    let text: String
    private var tags: Set<FoodTag> = []
    private var ingredients: [DishIngredient] = []
    private let stems: Set<String>
    /// "Лактоза": lactose-free dairy is fine.
    let isLactose: Bool
    var isDairy: Bool { tags.contains(.dairy) }
    /// The app knows which dishes to look for. "Подвійної курки" is one dish, not a kind of food.
    let isKnown: Bool

    /// `nil` for a text without words.
    init?(_ text: String) {
        // "Без риби" and "риба" ask for the same thing.
        let words = NameMatcher.keywords(text).filter { !["without", "no", "bez"].contains($0) }
        guard !words.isEmpty else { return nil }
        self.text = text
        stems = Set(words.map(NameMatcher.stem))
        isLactose = DishLexicon.lactose.coversAll(words)
        let categories = DishLexicon.categories.matches(in: words)
        let foods = DishLexicon.terms.matches(in: words).filter { match in
            switch match.value {
            case .food, .kind: true
            default: false
            }
        }
        isKnown = isLactose || DishLexicon.categories.coversAll(words) || foods.map(\.words.count).reduce(0, +) == words.count
        guard categories.isEmpty else {
            tags = categories.reduce(into: []) { $0.formUnion($1.value) }
            return
        }
        for ingredient in DishReader.contents(name: words.joined(separator: " "), details: nil).certain {
            if let tag = ingredient.genericFor, tag != .main {
                tags.insert(tag)
            } else {
                ingredients.append(ingredient)
            }
        }
    }

    func presence(in contents: DishContents) -> Presence {
        if contents.certain.contains(where: covers) || !contents.otherTags.isDisjoint(with: tags) { return .certain }
        if !stems.isEmpty, stems.isSubset(of: Set(contents.words.map(NameMatcher.stem))) { return .certain }
        if contents.likely.contains(where: covers) || !contents.likelyTags.isDisjoint(with: tags) { return .possible }
        // "Риба" on the menu may be the salmon this person avoids.
        let isVague = contents.certain.contains { named in
            named.genericFor.map { tag in ingredients.contains { $0.tags.contains(tag) } } ?? false
        }
        return isVague ? .possible : .none
    }

    /// True for the ingredient itself, and for everything of the kind that was named.
    func covers(_ ingredient: DishIngredient) -> Bool {
        !ingredient.tags.isDisjoint(with: tags) || ingredients.contains { $0.key == ingredient.key }
    }
}
