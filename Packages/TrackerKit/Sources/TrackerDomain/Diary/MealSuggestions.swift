import Foundation

/// A meal eaten before, ready to be copied. A frequent habit is a suggestion: copying always opens review.
public struct RepeatableMeal: Sendable, Equatable, Identifiable {
    /// Built from the foods involved, so the same meal keeps its identity as amounts vary.
    public let id: UUID
    public let title: String
    public let components: [MealComponent]
    public let slot: MealSlot
    public let timesEaten: Int
    public let lastEaten: Date

    /// Fresh entry with new identities.
    public func makeEntry(at instant: Date, slot: MealSlot, zoneID: String, state: MealState = .proposed) -> MealEntry {
        MealEntry(
            title: title, slot: slot, state: state, instant: instant, zoneID: zoneID, components: components.map { $0.again() },
            origin: EntryOrigin(.repeated)
        )
    }
}

extension MealComponent {
    /// This food once more, as last time: the amount that was served, without what is never eaten of it, such as bones.
    ///
    /// What was left over or had spoiled belongs to that one day. An amount nobody stated stays unstated, and one that was
    /// judged from a picture stays judged. And yesterday's shake is not today's shake, so a link to a batch is dropped.
    public func again(id: UUID = UUID()) -> MealComponent {
        let portion = portion.problem == .missing(.amount) ? Portion.unknown(for: food) : Portion(
            portion.entered, deductions: portion.deductions.filter { $0.reason == .inedible || $0.reason == .drained },
            evidence: portion.evidence.source == .visualEstimate ? portion.evidence : QuantityEvidence(.habit), for: food
        )
        return MealComponent(
            id: id, food: food, portion: portion, link: link?.batchID == nil ? link : nil, assumptions: assumptions
        )
    }
}

extension MealEntry {
    /// The same meal with its products as the library has them now, for making it once more. A spoon that was corrected
    /// and a new label count from then on. Entries in the diary keep what they had.
    public func withProducts(from library: [FoodItem]) -> MealEntry {
        withProducts(Dictionary(library.map { ($0.id, $0.snapshot) }, uniquingKeysWith: { first, _ in first }))
    }

    fileprivate func withProducts(_ products: [UUID: FoodSnapshot]) -> MealEntry {
        var copy = self
        for index in components.indices {
            if let food = components[index].link?.foodID.flatMap({ products[$0] }) { copy.components[index].setFood(food) }
        }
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
        let products = Dictionary(foods.map { ($0.id, $0.snapshot) }, uniquingKeysWith: { first, _ in first })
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
            if !meal.components.isEmpty { made.append(meal.withProducts(products)) }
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
            return (RepeatableMeal(
                id: StableID.make("repeatable", signature), title: latest.displayName,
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
}
