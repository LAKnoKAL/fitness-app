import Foundation
import Testing
@testable import TrackerDomain

/// "Підбери вечерю" without a menu falls back to what this person eats anyway.
@Suite struct MealIdeasTests {
    private func eaten(
        _ name: String, _ energy: Rational?, _ protein: Rational, on iso: String = "2026-12-18", slot: MealSlot = .dinner
    ) -> MealEntry {
        Sample.meal(
            [MealComponent(food: Sample.food(name, [energy, protein, 5, 10]), quantity: EnteredQuantity(100, .gram))],
            at: at(iso, "19:00"), slot: slot, title: name
        )
    }

    private func repeatable(_ meals: [MealEntry]) -> [RepeatableMeal] {
        MealSuggestions.repeatable(from: meals, now: at("2026-12-21", "18:00"))
    }

    private func request(eaten: Rational = 1500, _ change: (inout OrderRequest) -> Void = { _ in }) -> OrderRequest {
        var totals = NutrientTotals()
        totals.add(NutrientVector(energy: eaten, protein: 90, fat: 40, carbohydrate: 120))
        var request = OrderRequest(targets: [.energy: GoalTarget(.about, 2200), .protein: GoalTarget(.atLeast, 150)], eaten: totals)
        change(&request)
        return request
    }

    @Test func theMealThatFitsTheRestOfTheDayComesFirst() throws {
        let ideas = MealSuggestions.ideas(
            from: repeatable([eaten("Піца", 1600, 60), eaten("Сібас з рисом", 620, 48), eaten("Салат", 120, 4)]), for: request()
        )
        #expect(ideas.first?.meal.title == "Сібас з рисом")
        #expect(ideas.first?.energy == 620)
        #expect(ideas.first?.projection.withDish[.energy].known == 2120)
        #expect(ideas.first?.projection.eaten[.energy].known == 1500, "Looking at an idea eats nothing")
    }

    @Test func mealsOfTheAskedSlotArePreferred() {
        let meals = repeatable([eaten("Вівсянка", 500, 40, slot: .breakfast), eaten("Сібас", 600, 45, slot: .dinner)])
        #expect(MealSuggestions.ideas(from: meals, slot: .breakfast, for: request()).map(\.meal.title) == ["Вівсянка"])
        #expect(MealSuggestions.ideas(from: meals, slot: .lunch, for: request()).count == 2, "Nothing was ever eaten for lunch")
        #expect(MealSuggestions.ideas(from: meals, for: request(), limit: 1).count == 1)
    }

    @Test func avoidedAndUnknownFoodIsNotOffered() {
        let meals = repeatable([eaten("Борщ зі сметаною", 500, 40), eaten("Рис з рибою", 520, 40), eaten("Щось", nil, 40)])
        let ideas = MealSuggestions.ideas(from: meals, for: request { $0.preferences.isLactoseIntolerant = true })
        #expect(ideas.map(\.meal.title) == ["Рис з рибою"])
        let withoutFish = MealSuggestions.ideas(from: meals, for: request { $0.preferences.exclusions = ["риба"] })
        #expect(withoutFish.map(\.meal.title) == ["Борщ зі сметаною"])
    }

    @Test func withoutAGoalTheUsualMealsAreStillThere() {
        let meals = repeatable([eaten("Сібас", 600, 45), eaten("Омлет", 400, 30)])
        #expect(MealSuggestions.ideas(from: meals, for: OrderRequest()).count == 2)
        #expect(MealSuggestions.ideas(from: [], for: request()).isEmpty)
    }
}
