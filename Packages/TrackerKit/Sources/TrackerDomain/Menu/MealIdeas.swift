import Foundation

/// A meal from the person's own history that suits the rest of the day.
public struct MealIdea: Sendable, Equatable, Identifiable {
    public let meal: RepeatableMeal
    public let energy: Rational
    /// The day with this meal on top. Looking at an idea plans and logs nothing.
    public let projection: DayProjection
    public let notices: [OrderNotice]
    public var id: UUID { meal.id }
}

extension MealSuggestions {
    /// "Що з'їсти?" without a menu: meals eaten before, judged by the same rules as the dishes of a restaurant.
    ///
    /// Meals usually eaten at `slot` are preferred when there are any. One with an unknown part cannot be compared and
    /// is left out.
    public static func ideas(
        from meals: [RepeatableMeal], slot: MealSlot? = nil, for request: OrderRequest, limit: Int = 3
    ) -> [MealIdea] {
        let known = meals.filter { $0.totals[.energy].completeValue != nil }
        let fitting = known.filter { slot == nil || $0.slot == slot }
        let pool = Dictionary((fitting.isEmpty ? known : fitting).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let advice = MenuRanker().advise(pool.values.map(dish).sorted { $0.id.uuidString < $1.id.uuidString }, for: request)
        let ranked = [advice.recommendation, advice.fallback].compactMap(\.self) + advice.alternatives + advice.outranked.map(\.dish)
        var used: Set<UUID> = []
        return ranked.filter { used.insert($0.id).inserted }.prefix(limit).compactMap { dish in
            guard let meal = pool[dish.id], let energy = meal.totals[.energy].completeValue else { return nil }
            return MealIdea(meal: meal, energy: energy, projection: dish.projection, notices: dish.notices)
        }
    }

    /// A meal in the form the ranking compares. Its values are known, so nothing is estimated.
    private static func dish(_ meal: RepeatableMeal) -> MenuDish {
        let facts = [NutrientID.energy, .protein, .fat, .carbohydrate].compactMap { nutrient in
            meal.totals[nutrient].completeValue.map { LabelFact(nutrient, $0, nutrient.definition.unit) }
        }
        return MenuDish(
            id: meal.id, name: meal.title, details: meal.components.map(\.food.name).joined(separator: ", "),
            nutrition: MenuNutrition(facts: facts)
        )
    }
}

extension RepeatableMeal {
    public var totals: NutrientTotals {
        var totals = NutrientTotals()
        for component in components { totals.add(component.contribution) }
        return totals
    }
}
