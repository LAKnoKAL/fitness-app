import Foundation

/// A food on this phone that fits the words of a message.
public struct FoodMatch: Sendable, Hashable, Identifiable {
    public enum Origin: Sendable, Hashable {
        /// The person confirmed it for the same words before.
        case habit
        case saved(UUID)
        case recipe(UUID)
        /// Eaten in the last weeks.
        case recent
        /// Generic food from the bundled table. A close guess, not the product on the plate.
        case reference
    }

    public let food: FoodSnapshot
    public let origin: Origin
    /// Fills in the amount when the message names none.
    public let usualQuantity: EnteredQuantity?
    let score: Double
    /// A food of this person that has every word. No generic food comes before it, however close its spelling is.
    var isOwn = false

    public var id: UUID { food.id }

    /// Library record to link the entry to.
    var link: ComponentLink? {
        if case .saved(let id) = origin { return .food(id) }
        return nil
    }
}

struct FoodFinder {
    /// Below this, only part of the words fit, and "млинці" is not "млинці з маком".
    static let threshold = 0.78

    let context: ConversationContext

    /// Foods the words name, best first. The person's own foods come before generic ones.
    func matches(_ name: String, fatPercentage: Rational? = nil, limit: Int = 6) -> [FoodMatch] {
        let exact = search(name, fatPercentage: fatPercentage, limit: limit)
        guard exact.isEmpty else { return exact }
        let simple = Self.simplified(name)
        guard simple.name != name, !simple.name.isEmpty else { return [] }
        return search(simple.name, fatPercentage: fatPercentage, limit: limit)
            .filter { match in !simple.leftOut.contains { Self.holds(match.food, $0) } }
    }

    /// What comes closest when nothing fits: the tuna for "тунець в олії", the juices for "сік". Only offered, never chosen.
    func similar(to name: String, limit: Int = 6) -> [FoodMatch] {
        let words = name.split(separator: " ").map(String.init)
        let end = words.dropFirst().firstIndex { FoodWords.accompanying.contains($0.lowercased()) } ?? words.endIndex
        let head = words[..<end].joined(separator: " ")
        let own = context.foods.filter { NameMatcher.score(head, against: $0.snapshot.name) >= Self.threshold }.map { item in
            FoodMatch(food: item.snapshot, origin: .saved(item.id), usualQuantity: item.defaultQuantity, score: 1)
        }
        let generic = ReferenceFoods.matches(head, threshold: Self.threshold).map { food, score in
            FoodMatch(food: food.snapshot(named: context.language), origin: .reference, usualQuantity: nil, score: score)
        }
        return Array((own + generic).prefix(limit))
    }

    // MARK: Words that name no food

    /// "Суп без соусу" is a soup, "мед у чай" is honey and "великий банан" a banana, when nothing carries the full name.
    /// "З молоком" and "в олії" stay: coffee with milk is not black coffee, and tuna in oil is not tuna in water.
    private static func simplified(_ name: String) -> (name: String, leftOut: [String]) {
        var words = name.split(separator: " ").map(String.init), plain = words.map { $0.lowercased() }
        func remove(_ range: Range<Int>) {
            words.removeSubrange(range)
            plain.removeSubrange(range)
        }
        if let purpose = plain.indices.dropFirst().first(where: { index in
            ["до", "для", "for", "to", "do", "dla"].contains(plain[index])
                || (["в", "у", "in", "into"].contains(plain[index]) && plain[(index + 1)...].contains(where: goesInto.contains))
        }) { remove(purpose..<plain.count) }
        // Herbs, spices and lemon are real and too light to matter: "сібас з лимоном".
        for start in plain.indices.dropFirst().reversed() where ["з", "із", "зі", "with", "z", "ze"].contains(plain[start]) {
            let end = plain[(start + 1)...].firstIndex(where: FoodWords.accompanying.contains) ?? plain.count
            if isGarnish(Array(plain[(start + 1)..<end])) { remove(start..<end) }
        }
        let absent = SearchableName.leftOut(in: plain)
        let kept = plain.indices.filter { index in
            !absent.contains(index) && !(index > 0 && FoodWords.without.contains(plain[index]))
                && !(FoodWords.listing.contains(plain[index]) && absent.contains(index - 1)) && !FoodWords.isNeutral(plain[index])
        }
        return (kept.map { words[$0] }.joined(separator: " "), absent.sorted().map { plain[$0] })
    }

    private static func isGarnish(_ words: [String]) -> Bool {
        let words = words.filter { !FoodWords.listing.contains($0) }
        return DishLexicon.terms.coversAll(words) && DishLexicon.terms.matches(in: words).allSatisfy { if case .garnish = $0.value { true } else { false } }
    }

    /// Something is put into these: "мед у чай", "горіхи в салат", "sugar in my coffee".
    private static let goesInto: Set<String> = [
        "чай", "каву", "какао", "кашу", "вівсянку", "суп", "борщ", "салат", "йогурт", "смузі", "тісто", "tea", "coffee", "cocoa", "porridge",
        "oatmeal", "soup", "salad", "yogurt", "smoothie",
    ]

    /// "Кола без цукру" is not the cola with sugar. What counts as little follows Regulation (EC) 1924/2006: 5 g of sugars and
    /// 3 g of fat in 100 g.
    private static func holds(_ food: FoodSnapshot, _ word: String) -> Bool {
        let stem = SearchableName.Word(word).stem
        let names = [food.name] + (ReferenceFoods.food(of: food)?.searchNames ?? [])
        if names.contains(where: { SearchableName($0).words.contains { !$0.isLeftOut && $0.stem == stem } }) { return true }
        let limits: [(words: Set<String>, nutrient: NutrientID, limit: Rational)] = [
            (["цукру", "sugar", "cukru"], .sugars, 5), (["жиру", "fat", "tłuszczu"], .fat, 3),
        ]
        return limits.contains { row in
            row.words.contains(word) && food.nutrients[row.nutrient].map { $0.value * 100 > row.limit * food.basis.amount } ?? false
        }
    }

    // MARK: Search

    private func search(_ name: String, fatPercentage: Rational?, limit: Int) -> [FoodMatch] {
        let query = SearchableName(name)
        guard !query.words.isEmpty else { return [] }
        var found: [FoodMatch] = []
        func consider(_ food: FoodSnapshot, _ names: [String], _ origin: FoodMatch.Origin, bonus: Double, usual: EnteredQuantity? = nil) {
            let fits = names.map { NameMatcher.fit(query, SearchableName($0)) }.filter { $0.score >= Self.threshold && $0.isAboutFood }
            guard let best = fits.max(by: { $0.score < $1.score }) else { return }
            found.append(FoodMatch(food: food, origin: origin, usualQuantity: usual, score: best.score + bonus, isOwn: best.hasEveryWord))
        }

        // The person may have corrected a product since they last ate it.
        let products = CurrentProducts(context.foods), phrase = FoodHabit.phrase(name)
        for habit in context.habits where habit.phrase == phrase || FoodHabit.phrase(habit.spelling) == phrase {
            // "Кава з молоком" and "кава без молока" are the same words to a habit.
            guard SearchableName(habit.spelling).words.filter(\.isLeftOut).map(\.stem) == query.words.filter(\.isLeftOut).map(\.stem) else { continue }
            found.append(FoodMatch(
                food: products.food(habit.foodID, insteadOf: habit.food), origin: habit.foodID.map(FoodMatch.Origin.saved) ?? .habit,
                usualQuantity: habit.usualQuantity, score: habit.isRecurring ? 1.5 : 1.25, isOwn: true
            ))
        }
        for item in context.foods {
            let food = item.snapshot
            consider(food, [food.name, [food.brand, food.name].compactMap { $0 }.joined(separator: " ")] + item.aliases,
                     .saved(item.id), bonus: item.isFavorite ? 0.25 : 0.2, usual: item.defaultQuantity)
        }
        for recipe in context.recipes.map({ $0.withProducts(from: context.foods) }) {
            let batch = recipe.makeBatch(id: recipe.id, at: context.now, zoneID: context.calendar.zoneID)
            consider(batch.snapshot, [recipe.name], .recipe(recipe.id), bonus: 0.18)
        }
        let eaten = MealSuggestions.asMade(
            context.meals.map(\.value) + context.background, batches: context.batches.map(\.value), foods: context.foods
        )
        let recent = MealSuggestions.recentComponents(from: eaten, limit: 200)
        // What was only estimated last time is estimated again, with everything it takes for granted.
        for component in recent where component.food.source.kind != .estimate && !component.food.nutrients.isEmpty {
            let origin = component.link?.foodID.map(FoodMatch.Origin.saved) ?? .recent
            consider(component.food, [component.food.name], origin, bonus: 0.15)
        }
        if let fatPercentage { found = found.compactMap { Self.matching($0, fatPercentage) } }
        for (reference, score) in ReferenceFoods.named(name, fatPercentage: fatPercentage, threshold: Self.threshold).prefix(8) {
            found.append(FoodMatch(
                food: reference.snapshot(named: context.language), origin: .reference, usualQuantity: nil, score: score
            ))
        }

        // Equal scores keep the order they were found in: own foods first, then the usual form of a generic one.
        var seen: Set<String> = []
        return Array(
            found.enumerated().sorted { a, b in
                a.element.isOwn != b.element.isOwn ? a.element.isOwn : (a.element.score, -a.offset) > (b.element.score, -b.offset)
            }
            .map(\.element).filter { seen.insert($0.food.name.lowercased() + ($0.food.brand ?? "")).inserted }.prefix(limit)
        )
    }

    /// "Молоко 0,2%" is not 2.5 % milk. The number decides through the label name or the fat in 100 g.
    private static func matching(_ match: FoodMatch, _ percentage: Rational) -> FoodMatch? {
        let written = NumberScanner.scan(match.food.name).map(\.value)
        if written.contains(percentage) {
            return FoodMatch(
                food: match.food, origin: match.origin, usualQuantity: match.usualQuantity, score: match.score + 0.3, isOwn: match.isOwn
            )
        }
        guard written.isEmpty, match.food.basis.amount == 100, let fat = match.food.nutrients[.fat]?.value,
              (fat - percentage).magnitude <= "0.4" else { return nil }
        return match
    }
}
