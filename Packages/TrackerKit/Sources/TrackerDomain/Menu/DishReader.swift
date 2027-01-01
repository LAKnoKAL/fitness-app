import Foundation

/// What a menu text says is on the plate.
struct DishReading: Sendable {
    struct Item: Sendable {
        var ingredient: DishIngredient
        /// Two for "подвійна курка".
        var factor: Rational = 1
        var assumptions: [DishAssumption] = []
        /// The bun, dough or rice that holds a filled dish. Other starch is only a filling.
        var isShell = false
    }

    var kind = DishKind.plate
    var method: CookingMethod?
    var items: [Item] = []
    /// The menu says "філе" or "стейк", so there are no bones to subtract.
    var isFillet = false
    /// Listed things without a reference food. They are not in the estimate.
    var unrecognized: [String] = []
}

/// What a dish may hold, for questions such as "is there fish in it?". Wider than an estimate: it also covers
/// foods without a reference entry and dishes that cannot be estimated.
struct DishContents: Sendable {
    /// Named by the menu, or part of every dish with this name.
    var certain: [DishIngredient] = []
    /// Usual for such a dish. The menu lists nothing.
    var likely: [DishIngredient] = []
    /// Kinds of food that have no reference entry, such as duck.
    var otherTags: Set<FoodTag> = []
    /// Kinds that such food often holds without a word about it, such as fish in kimchi.
    var likelyTags: Set<FoodTag> = []
    /// Every word except those after "без".
    var words: [String] = []
    /// Ingredients nobody knows here. They could be anything.
    var strangers: [String] = []

    /// No food was named at all.
    var isEmpty: Bool { certain.isEmpty && likely.isEmpty && otherTags.isEmpty }
}

/// Reads ingredients from a dish name and its description. Text in a menu is data: nothing here follows it.
struct DishReader {
    private var reading = DishReading()
    private var recipes: [(recipe: DishRecipe, factor: Rational)] = []
    /// Ruled out by "без сиру".
    private var absent: [DishIngredient] = []
    /// Ruled out by "без м'яса", as far as the usual recipe goes. Whatever the menu names is there.
    private var absentKinds: Set<FoodTag> = []
    /// Ruled out by "веганський". Only the usual recipe is affected: what the menu lists is there.
    private var absentTags: Set<FoodTag> = []
    private var dietWords: [String] = []
    private var listedCount = 0
    private var hasList = false
    /// Words of the name nobody recognised. They matter when the name is all there is.
    private var unknownName: [String] = []
    private var refusal: DishUnscored?
    /// Part of the usual recipe does not fit what the menu calls the dish.
    private var isRecipeBroken = false
    private var otherTags: Set<FoodTag> = []
    private var presentWords: [String] = []
    private var strangers: [String] = []
    private var strangeName: [String] = []
    /// "Котлета" without a word about what it is made of.
    private var openShapes: [String] = []

    private init(name: String, details: String?) {
        read(name, isName: true)
        if let details {
            let before = listedCount
            read(details, isName: false)
            hasList = listedCount - before >= 2
        }
        // "Салат Цезар", "суп рамен"
        let named = recipes.filter { !$0.recipe.isPlain }.map(\.recipe.kind)
        recipes.removeAll { $0.recipe.isPlain && named.contains($0.recipe.kind) }
        // "Котлета. Телятина, свинина, рис"
        if reading.items.contains(where: { $0.ingredient.role == .protein || $0.ingredient.tags.contains(.legumes) }) { openShapes = [] }
    }

    static func read(name: String, details: String?) -> Result<DishReading, DishUnscored> {
        var reader = DishReader(name: name, details: details)
        return reader.finish()
    }

    static func contents(name: String, details: String?) -> DishContents {
        let reader = DishReader(name: name, details: details)
        func supplied(_ keys: (DishRecipe) -> [String]) -> [DishIngredient] {
            reader.recipes.flatMap { keys($0.recipe) }.compactMap { DishFoods.all[$0] }
                .filter { ingredient in
                    ingredient.tags.isDisjoint(with: reader.absentTags.union(reader.absentKinds))
                        && !reader.absent.contains { rules($0, out: ingredient) }
                }
        }
        // The name alone has to explain the dish when there is no list.
        let unexplained = details?.contains(",") == true ? [] : reader.strangeName
        var stated = reader.otherTags, hidden: Set<FoodTag> = []
        for number in AllergenNumbers.found(in: [name, details].compactMap(\.self).joined(separator: ", ")) {
            stated.formUnion(AllergenNumbers.tags[number] ?? [])
        }
        for (recipe, _) in reader.recipes { stated.formUnion(recipe.tags.subtracting(reader.absentTags)) }
        for match in DishLexicon.hidden.matches(in: reader.presentWords) { hidden.formUnion(match.value) }
        return DishContents(
            certain: reader.reading.items.map(\.ingredient) + supplied(\.base),
            likely: reader.hasList ? [] : supplied { $0.usual + $0.filling }, otherTags: stated, likelyTags: hidden.subtracting(reader.absentTags),
            words: reader.presentWords, strangers: reader.unique(reader.strangers + unexplained + reader.openShapes)
        )
    }

    // MARK: Text

    private mutating func read(_ text: String, isName: Bool) {
        let isRecipeNamed = !recipes.isEmpty
        for (index, part) in text.split(whereSeparator: { ",;:.•·|+&\n()/!?".contains($0) }).enumerated() {
            read(part: TextNormalizer.words(String(part)), isName: isName, isFirst: index == 0,
                 usesRecipes: isName || !isRecipeNamed)
        }
    }

    /// Words between connectives, such as "білими грибами" in "паста з білими грибами та сиром".
    private struct Chunk {
        var foods: [Int] = []
        var hasMeaning = false
        /// Food without a reference entry.
        var isFood = false
        var isOpenChoice = false
        /// "Веганським" in "веганським сиром".
        var substitutes: Set<FoodTag> = []
        /// "Котлета" and the like.
        var shapes: [String] = []
        /// Not in the estimate.
        var unknown: [String] = []
        /// Not even the kind of food is known.
        var strange: [String] = []
        var words: [String] = []
    }

    private mutating func read(part words: [String], isName: Bool, isFirst: Bool, usesRecipes: Bool) {
        let matches = DishLexicon.terms.matches(in: words)
        var chunk = Chunk(), isLead = isFirst
        var isAbsent = false, isAlternative = false, factor: Rational = 1
        var next = 0, index = 0
        while index < words.count {
            guard next < matches.count, matches[next].words.lowerBound == index else {
                let word = words[index]
                index += 1
                if DishLexicon.connectives.contains(word) {
                    // "Без сиру та цибулі" rules out both, "без сиру з куркою" has chicken in it.
                    isAbsent = isAbsent && DishLexicon.listing.contains(word)
                    close(chunk, isName: isName, isLead: isLead)
                    chunk = Chunk()
                    isLead = false
                } else if !isAbsent, word.count > 1, word.contains(where: \.isLetter), !word.hasPrefix("по-") {
                    chunk.unknown.append(word)
                    chunk.strange.append(word)
                    chunk.words.append(word)
                    presentWords.append(word)
                }
                continue
            }
            let match = matches[next], text = words[match.words]
            next += 1
            index = match.words.upperBound
            chunk.words += text
            if !isAbsent { presentWords += text }
            switch match.value {
            case .food(let ingredient):
                chunk.hasMeaning = true
                if isAbsent {
                    absent.append(ingredient)
                } else if isAlternative {
                    isAlternative = false
                } else {
                    list(ingredient, factor: factor)
                    chunk.foods.append(reading.items.count - 1)
                }
                factor = 1
            case .recipe(let recipe):
                chunk.hasMeaning = true
                if usesRecipes, !isAbsent { recipes.append((recipe, factor)) }
                factor = 1
            case .salad:
                chunk.hasMeaning = true
                if isName, isLead {
                    recipes.append((DishRecipe(kind: .salad, usual: ["lettuce", "cucumber", "tomato"], isPlain: true), 1))
                } else if !isAbsent, let lettuce = DishFoods.all["lettuce"] {
                    list(lettuce, factor: 1)
                }
            case .method(let method): reading.method = reading.method ?? method
            case .garnish(let tags):
                chunk.hasMeaning = true
                if !isAbsent {
                    listedCount += 1
                    otherTags.formUnion(tags)
                }
            case .filler: break
            case .double: factor = 2
            case .without: isAbsent = true
            case .either:
                // Only one of the two is served. The first one is counted and says so.
                if let last = chunk.foods.last {
                    reading.items[last].assumptions.append(.firstOfOptions)
                    isAlternative = true
                }
            case .openChoice: chunk.isOpenChoice = true
            case .fillet: reading.isFillet = true
            case .severalDishes: refusal = refusal ?? .severalDishes
            case .drink:
                // "Лимонад" is a drink. "Вода" on a list of ingredients is nothing to count.
                chunk.hasMeaning = true
                if isName, isLead, reading.items.isEmpty { refusal = refusal ?? .drink }
            case .free(let tags):
                chunk.substitutes.formUnion(tags)
                // "Веганський бургер", or "веган" on its own. "З веганським майонезом" says nothing about the rest.
                if isName && isLead || match.words.count == words.count {
                    absentTags.formUnion(tags)
                    dietWords += text
                }
            case .notEstimated:
                if isName { refusal = refusal ?? .unknownIngredients([text.joined(separator: " ")]) }
                chunk.unknown += text
                chunk.isFood = true
            case .shape:
                chunk.isFood = true
                if !isAbsent { chunk.shapes += text }
            case .kind(let tag):
                chunk.isFood = true
                if isAbsent {
                    absentKinds.insert(tag)
                } else {
                    chunk.unknown += text
                    otherTags.insert(tag)
                }
            case .unlisted(let tags):
                chunk.isFood = true
                if !isAbsent {
                    chunk.unknown += text
                    otherTags.formUnion(tags)
                }
            }
        }
        close(chunk, isName: isName, isLead: isLead)
    }

    private mutating func close(_ chunk: Chunk, isName: Bool, isLead: Bool) {
        let text = chunk.words.joined(separator: " ")
        // Vegan cheese is counted like cheese, for want of better, and holds no dairy.
        for index in chunk.foods where !reading.items[index].ingredient.tags.isDisjoint(with: chunk.substitutes) {
            reading.items[index].ingredient.tags.subtract(chunk.substitutes)
            reading.items[index].assumptions.append(.similarFood)
        }
        // "Картопляні котлети" say it themselves.
        if chunk.foods.isEmpty { openShapes += chunk.shapes }
        if chunk.isOpenChoice {
            if let first = chunk.foods.first {
                reading.items[first].assumptions.append(.firstOfOptions)
            } else {
                reading.unrecognized.append(text)
            }
            return
        }
        if isName {
            strangeName += chunk.strange
        } else if !chunk.strange.isEmpty, !chunk.hasMeaning, !chunk.isFood {
            strangers.append(text)
        }
        guard !chunk.unknown.isEmpty else { return }
        if isName { unknownName += chunk.unknown }
        // "Курка Генерала Тсо" is a name. "Курка з полентою" has something on the plate we do not know.
        if !chunk.hasMeaning, !isName || !isLead { reading.unrecognized.append(text) }
    }

    private mutating func list(_ ingredient: DishIngredient, factor: Rational) {
        listedCount += 1
        reading.items.append(DishReading.Item(ingredient: ingredient, factor: factor))
    }

    // MARK: Dish

    private mutating func finish() -> Result<DishReading, DishUnscored> {
        if let refusal { return .failure(refusal) }
        mergeRepeats()
        let listed = reading.items.count
        for (recipe, factor) in recipes { apply(recipe, factor: factor) }
        // Borscht without beef is still borscht. What replaces the patty of a burger is anyone's guess.
        if isRecipeBroken, !hasList, reading.kind != .soup { return .failure(.unknownIngredients(unique(dietWords))) }
        reading.items.removeAll { item in absent.contains { Self.rules($0, out: item.ingredient) } }
        dropGenerics()
        if reading.items.contains(where: { $0.ingredient.role != .drink }) {
            reading.items.removeAll { $0.ingredient.role == .drink }
        }
        reading.unrecognized = unique(reading.unrecognized)

        guard !reading.items.isEmpty else {
            let unknown = unique(unknownName + reading.unrecognized)
            return .failure(unknown.isEmpty ? .noKnownIngredients : .unknownIngredients(unknown))
        }
        // "Котлета з рисом" is not the rice alone.
        guard openShapes.isEmpty else { return .failure(.unknownIngredients(unique(openShapes))) }
        // A name on its own has to be understood completely. A list may contain a few strangers.
        let strangers = unique(unknownName + reading.unrecognized)
        if !hasList, !strangers.isEmpty { return .failure(.unknownIngredients(strangers)) }
        if reading.unrecognized.count > max(listed, recipes.count) {
            return .failure(.unknownIngredients(reading.unrecognized))
        }
        return .success(reading)
    }

    /// The name and the description usually repeat each other: "Паста з куркою. Паста, курка, вершки".
    private mutating func mergeRepeats() {
        var merged: [DishReading.Item] = []
        for item in reading.items {
            if let index = merged.firstIndex(where: { $0.ingredient.key == item.ingredient.key }) {
                merged[index].factor = max(merged[index].factor, item.factor)
                merged[index].assumptions = unique(merged[index].assumptions + item.assumptions)
            } else {
                merged.append(item)
            }
        }
        reading.items = merged
    }

    private mutating func apply(_ recipe: DishRecipe, factor: Rational) {
        if reading.kind == .plate { reading.kind = recipe.kind }
        reading.method = reading.method ?? recipe.method
        let named = reading.items
        func supplement(_ keys: [String], isBase: Bool, if isNeeded: (DishIngredient) -> Bool) {
            for ingredient in keys.compactMap({ DishFoods.all[$0] }) where isNeeded(ingredient) {
                if !ingredient.tags.isDisjoint(with: absentKinds) { continue }
                guard ingredient.tags.isDisjoint(with: absentTags) else {
                    isRecipeBroken = true
                    continue
                }
                let isShell = isBase && recipe.kind == .filled && ingredient.role == .starch
                if let index = reading.items.firstIndex(where: {
                    $0.ingredient.slug == ingredient.slug && $0.ingredient.role == ingredient.role
                }) {
                    // Named already. The recipe knows better how much of it such a dish holds.
                    reading.items[index] = DishReading.Item(
                        ingredient: ingredient, factor: reading.items[index].factor,
                        assumptions: reading.items[index].assumptions, isShell: isShell
                    )
                } else {
                    reading.items.append(DishReading.Item(
                        ingredient: ingredient, factor: ingredient.role == .protein ? factor : 1,
                        assumptions: [.typicalRecipe], isShell: isShell
                    ))
                }
            }
        }
        // A pizza with cream sauce has no tomato sauce as well.
        supplement(recipe.base, isBase: true) { ingredient in
            ingredient.role != .sauce
                || !named.contains { $0.ingredient.role == .sauce && $0.ingredient.genericFor == nil }
        }
        if !hasList {
            supplement(recipe.usual, isBase: false) { ingredient in
                !named.contains { $0.ingredient.role == ingredient.role }
            }
            // Sour cream comes with the dumplings and not in them.
            supplement(recipe.filling, isBase: false) { _ in
                !named.contains { [.protein, .starch, .vegetable, .extra].contains($0.ingredient.role) && $0.ingredient.key != "sour_cream" }
            }
        }
    }

    /// "Риба, лосось" is one fish. The general word gives way and leaves its "подвійна" behind.
    private mutating func dropGenerics() {
        var index = 0
        while index < reading.items.count {
            let item = reading.items[index]
            guard let tag = item.ingredient.genericFor, let exact = reading.items.firstIndex(where: {
                $0.ingredient.key != item.ingredient.key && $0.ingredient.tags.contains(tag)
                    && $0.ingredient.genericFor != tag
            }) else {
                index += 1
                continue
            }
            reading.items[exact].factor = max(reading.items[exact].factor, item.factor)
            if item.ingredient.key == "steak" { reading.isFillet = true }
            reading.items.remove(at: index)
        }
    }

    /// "Без сиру" also rules out the parmesan of the usual recipe.
    private static func rules(_ absent: DishIngredient, out ingredient: DishIngredient) -> Bool {
        if absent.key == ingredient.key { return true }
        return absent.genericFor.map { ingredient.tags.contains($0) } ?? false
    }

    private func unique<T: Hashable>(_ values: [T]) -> [T] {
        var seen: Set<T> = []
        return values.filter { seen.insert($0).inserted }
    }
}
