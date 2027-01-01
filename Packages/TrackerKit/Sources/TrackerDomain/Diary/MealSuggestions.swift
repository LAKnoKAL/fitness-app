import Foundation

/// A meal eaten before, ready to be copied. A frequent habit is a suggestion: copying always opens review.
public struct RepeatableMeal: Sendable, Equatable, Identifiable {
    /// Built from the foods involved, so the same meal keeps its identity as amounts vary.
    public let id: UUID
    /// What the list calls it.
    public let title: String
    /// A name somebody gave it. A list of its foods is none: it would be wrong as soon as one is taken out.
    let givenTitle: String?
    public let components: [MealComponent]
    public let slot: MealSlot
    public let timesEaten: Int
    public let lastEaten: Date

    /// Fresh entry with new identities.
    public func makeEntry(at instant: Date, slot: MealSlot, zoneID: String, state: MealState = .proposed) -> MealEntry {
        MealEntry(
            title: givenTitle, slot: slot, state: state, instant: instant, zoneID: zoneID, timePrecision: .mealSlot,
            components: components.map { $0.again() }, origin: EntryOrigin(.repeated)
        )
    }
}

extension MealComponent {
    /// This food once more, as last time: the amount that was served, without what is never eaten of it, such as bones.
    ///
    /// What was left over or had spoiled belongs to that one day. An amount nobody stated stays unstated, and one that was
    /// judged from a picture stays judged. And yesterday's shake is not today's shake, so a link to a batch is dropped.
    public func again(id: UUID = UUID()) -> MealComponent {
        let evidence = portion.evidence.source == .visualEstimate ? portion.evidence : QuantityEvidence(.habit)
        return served(id: id, evidence: evidence)
    }

    /// The same for a recipe, where the amount is as certain as it was.
    public func served(id: UUID = UUID()) -> MealComponent { served(id: id, evidence: portion.evidence) }

    private func served(id: UUID, evidence: QuantityEvidence) -> MealComponent {
        let portion = portion.problem == .missing(.amount) ? Portion.unknown(for: food) : Portion(
            portion.entered, deductions: portion.deductions.filter { $0.reason == .inedible || $0.reason == .drained },
            evidence: evidence, for: food
        )
        return MealComponent(
            id: id, food: food, portion: portion, link: link?.batchID == nil ? link : nil, assumptions: assumptions
        )
    }
}

/// The saved products as they are now, for whatever is made once more. A corrected value, another spoon and a new label
/// count from then on. Entries in the diary keep what they had.
struct CurrentProducts {
    private let products: [UUID: FoodSnapshot]

    init(_ library: [FoodItem]) {
        products = Dictionary(library.map { ($0.id, $0.snapshot) }, uniquingKeysWith: { first, _ in first })
    }

    /// `food` as the library has it now. What was answered about it before, such as the weight of a spoon, is not asked
    /// again. A product that was deleted since stays as it was.
    func food(_ id: UUID?, insteadOf food: FoodSnapshot) -> FoodSnapshot {
        id.flatMap { products[$0] }?.completed(by: food) ?? food
    }

    func update(_ components: [MealComponent]) -> [MealComponent] {
        components.map { component in
            var copy = component
            copy.setFood(food(component.link?.foodID, insteadOf: component.food))
            return copy
        }
    }
}

extension MealEntry {
    /// The same meal, made with the products as they are now.
    public func withProducts(from library: [FoodItem]) -> MealEntry {
        var copy = self
        copy.components = CurrentProducts(library).update(components)
        return copy
    }
}

extension Batch {
    /// The same dish, made with the products as they are now.
    public func withProducts(from library: [FoodItem]) -> Batch {
        var copy = self
        copy.ingredients = CurrentProducts(library).update(ingredients)
        return copy
    }
}

extension Recipe {
    /// The same recipe, made with the products as they are now.
    public func withProducts(from library: [FoodItem]) -> Recipe {
        var copy = self
        copy.ingredients = CurrentProducts(library).update(ingredients)
        return copy
    }
}

public enum MealSuggestions {
    /// Eaten meals the way they would be made today, oldest first. A shake that was drunk in two halves is one meal, at
    /// the time of the first half and with all that went into it.
    ///
    /// A dish from a recipe is made from the recipe again, and a pot that was weighed is more than one meal. Their
    /// portions stay portions.
    public static func asMade(_ meals: [MealEntry], batches: [Batch], foods: [FoodItem]) -> [MealEntry] {
        let products = CurrentProducts(foods)
        let single = batches.filter { $0.recipeID == nil && $0.yield.measure.unit == .batch }
        let whole = Dictionary(single.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<UUID> = [], made: [MealEntry] = []
        for var meal in meals.filter({ $0.state == .consumed })
            .sorted(by: { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }) {
            let name = meal.displayName
            meal.components = meal.components.flatMap { part -> [MealComponent] in
                guard let batch = part.link?.batchID.flatMap({ whole[$0] }) else { return [part] }
                meal.title = name
                return seen.insert(batch.id).inserted ? batch.ingredients : []
            }
            meal.components = products.update(meal.components)
            if !meal.components.isEmpty { made.append(meal) }
        }
        return made
    }

    /// Meals ranked by how often and how recently they were eaten. Deterministic for equal input.
    public static func repeatable(from meals: [MealEntry], now: Date, limit: Int = 12) -> [RepeatableMeal] {
        var groups: [String: [MealEntry]] = [:]
        for meal in meals where meal.state == .consumed && !meal.components.isEmpty {
            let isPartOfBatch = meal.components.contains { $0.link?.batchID != nil }
            if isPartOfBatch { continue }
            let signature = meal.components.map { $0.link?.foodID?.uuidString ?? $0.food.name.lowercased() }
                .sorted().joined(separator: "|")
            groups[signature, default: []].append(meal)
        }
        let ranked = groups.map { signature, entries -> (meal: RepeatableMeal, score: Double) in
            let latest = entries.max { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }!
            // A meal loses half its weight every two weeks.
            let score = entries.reduce(0.0) { total, entry in
                let days = max(0, now.timeIntervalSince(entry.instant)) / 86_400
                return total + pow(0.5, days / 14)
            }
            let foods = latest.components.map(\.food.name).joined(separator: ", ")
            return (RepeatableMeal(
                id: StableID.make("repeatable", signature), title: latest.displayName, givenTitle: latest.title == foods ? nil : latest.title,
                components: latest.components.map { $0.again(id: $0.id) }, slot: latest.slot, timesEaten: entries.count,
                lastEaten: latest.instant
            ), score)
        }
        return ranked
            .sorted { ($0.score, $0.meal.lastEaten, $0.meal.id.uuidString) > ($1.score, $1.meal.lastEaten, $1.meal.id.uuidString) }
            .prefix(limit).map(\.meal)
    }

    /// Distinct foods from recent meals, newest first.
    public static func recentComponents(from meals: [MealEntry], limit: Int = 30) -> [MealComponent] {
        var seen: Set<String> = []
        var result: [MealComponent] = []
        for meal in meals.filter({ $0.state == .consumed }).sorted(by: { $0.instant > $1.instant }) {
            for component in meal.components where component.link?.batchID == nil {
                let identity = component.link?.foodID?.uuidString ?? component.food.name.lowercased()
                if seen.insert(identity).inserted { result.append(component) }
                if result.count == limit { return result }
            }
        }
        return result
    }

    /// Recent foods that are no product yet. A food from the table that was saved has no link to its product, so its name
    /// tells.
    public static func unsaved(_ components: [MealComponent], library: [FoodItem]) -> [MealComponent] {
        let saved = Set(library.map(\.id)), codes = Set(library.compactMap(\.snapshot.barcode))
        let names = Set(library.map { name(of: $0.snapshot) })
        return components.filter { component in
            !(component.link?.foodID.map(saved.contains) ?? false) && !(component.food.barcode.map(codes.contains) ?? false)
                && !names.contains(name(of: component.food))
        }
    }

    private static func name(of food: FoodSnapshot) -> [String] { [food.name, food.brand ?? ""].map(TextNormalizer.normalize) }
}
