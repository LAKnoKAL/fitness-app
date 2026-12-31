import Foundation
import Testing
@testable import TrackerDomain

/// A dish known only by its name, typed or seen on a plate.
@Suite struct DishFoodTests {
    private let id = UUID()

    /// Round values, so the numbers can be checked by hand.
    private func dish(_ name: String, _ amount: Rational? = nil, _ unit: MeasureUnit = .gram) -> (food: FoodSnapshot, assumptions: [String])? {
        DishFixture.estimator.food(named: name, amount: amount.map { Measure($0, unit) }, id: id)
    }

    private func resolve(_ text: String, meals: [MealEntry] = [], language: AppLanguage = .ukrainian) throws -> (component: MealComponent, item: ProposedItem) {
        let context = ConversationContext(
            now: at("2026-12-21", "14:00"), calendar: kyiv, language: language, selectedDay: day("2026-12-21"), background: meals
        )
        return ItemResolver(context: context).resolve(try #require(FoodListReader.read(text).first), id: id)
    }

    // MARK: Composition

    @Test func theWholeDishIsOneFood() throws {
        let (food, assumptions) = try #require(dish("Курка з рисом", 300))
        // 150 g of chicken, 170 g of rice and 10 g of oil shrink to 136, 155 and 9 g.
        #expect(food.basis == Measure(300, .gram) && food.name == "Курка з рисом" && food.state == .asPrepared)
        #expect(food.nutrients[.energy]?.value == 136 * "1.6" + 155 * "1.3" + 9 * "8.84")
        #expect(food.nutrients[.protein]?.value == 136 * "0.3" + 155 * "0.03")
        #expect(assumptions == ["Курка + rice_white_cooked + Олія для приготування", "hidden_oil", "split_of_printed_weight", "cut_not_stated"])
    }

    /// 300 g hold half as much of everything as 600 g, broth included.
    @Test func brothTakesItsPartOfTheWeight() throws {
        let (food, assumptions) = try #require(dish("Борщ", 300)), double = try #require(dish("Борщ", 600)).food
        #expect(food.basis.amount == 300 && double.basis.amount == 600)
        let energy = try #require(food.nutrients[.energy]?.value), twice = try #require(double.nutrients[.energy]?.value)
        #expect((twice / 2 - energy).magnitude <= 5, "Grams are rounded")
        #expect(energy < 300, "Water and vegetables make up most of it")
        #expect(assumptions.contains("broth_without_nutrients") && assumptions.contains("typical_recipe") && assumptions.contains("hidden_oil"))
    }

    @Test func millilitresOfSoupCountAsGrams() throws {
        let (food, assumptions) = try #require(dish("Борщ", 350, .milliliter))
        #expect(food.basis == Measure(350, .milliliter) && assumptions.contains("volume_as_weight"))
        // "Маргарита 200 мл" is no pizza.
        func margarita(_ unit: MeasureUnit) -> FoodSnapshot? { DishEstimator().food(named: "Маргарита", amount: Measure(200, unit), id: id)?.food }
        #expect(margarita(.milliliter) == nil && margarita(.gram) != nil)
    }

    @Test func withoutAnAmountThePortionIsAnOrdinaryOne() throws {
        let (food, assumptions) = try #require(dish("Плов"))
        #expect(food.packaging.servingSize == food.basis && food.basis.amount > 200 && assumptions.contains("typical_portion"))
        let weighed = try #require(dish("Плов", 250))
        #expect(weighed.food.packaging.servingSize == nil && !weighed.assumptions.contains("typical_portion"))
    }

    @Test func namedButterIsNoHiddenOil() throws {
        #expect(try #require(dish("Хліб з маслом", 50)).assumptions == ["bread_white + butter_salted", "split_of_printed_weight"])
    }

    @Test func dairyOfTheUsualRecipeIsPossible() throws {
        #expect(try #require(dish("Борщ", 300)).food.dairy == .possible)
        #expect(try #require(dish("Борщ зі сметаною", 300)).food.dairy == .explicit)
        #expect(try #require(dish("Плов", 300)).food.dairy == .unknown)
    }

    /// What was eaten has no head and bones any more. Only a weight on a menu includes them.
    @Test func aFishIsWeighedAsItWasEaten() throws {
        let assumptions = try #require(dish("Сібас з рисом", 300)).assumptions
        #expect(!assumptions.contains("edible_part_of_whole"))
        #expect(try DishFixture.estimate("Сібас з рисом", grams: 300).assumptions.contains(.ediblePartOfWhole))
    }

    // MARK: Never a known value

    @Test(arguments: ["Борщ", "Курка з рисом", "Омлет", "Смажена картопля", "Салат", "Піца", "Варена ковбаса"])
    func anEstimateHasARangeAndASource(_ name: String) throws {
        for amount in [nil, Measure(250, .gram)] {
            let food = try #require(DishEstimator().food(named: name, amount: amount, id: id)).food
            let energy = try #require(food.nutrients[.energy]?.value), range = try #require(food.energyRange)
            #expect(range.lowerBound <= energy * "0.8" && range.upperBound >= energy * "1.2", "\(name)")
            #expect(food.source.kind == .estimate && food.source.attribution != nil && food.source.identifier == nil)
            #expect(food.nutrients.amounts.values.allSatisfy { $0.qualifier != .equals }, "Every number is shown with an ≈")
        }
    }

    @Test func theRangeIsThatOfThePlates() throws {
        let range = try #require(DishFixture.estimate("Борщ", grams: 300).range(of: .energy)), food = try #require(dish("Борщ", 300)).food
        #expect(food.energyRange == range.low...range.high && range.low < range.usual * "0.8")
    }

    @Test(arguments: [
        // Nobody said what is in it.
        "Сирники", "Млинці з маком", "Каша", "Рагу з полентою", "Сендвіч", "Суші", "Бутерброд", "Котлети з рисом і овочами",
        // One product, and the question is which.
        "Риба", "Сібас", "Рис", "Fish",
        // Drinks are no plates.
        "Кава з молоком", "Чай з молоком і цукром", "Кола", "Пиво", "Смузі",
        // Meat stands for no ingredient, so the recipe would still count its beef.
        "Борщ без м'яса",
        "", "300",
    ])
    func whatCannotBeTakenApartStaysUnknown(_ name: String) {
        #expect(DishEstimator().food(named: name, amount: Measure(200, .gram), id: id) == nil, "\(name)")
    }

    // MARK: In an entry

    @Test func aTypedDishIsEstimatedLast() throws {
        let (component, item) = try resolve("борщ 300 г")
        let range = try #require(component.contributionRange)
        let low = try #require(range.low[.energy]?.value), high = try #require(range.high[.energy]?.value)
        let energy = try #require(component.contribution?[.energy]?.value)
        #expect(low < energy && energy < high && component.food.source.kind == .estimate)
        #expect(item.origin == nil && component.link == nil, "Nothing was found, so there is nothing to link to")
        #expect(component.assumptions.contains("hidden_oil") && component.assumptions.contains { $0.contains("Буряк") && $0.contains(" + ") })
        #expect(try resolve("сирники 200 г").component.contribution?[.energy] == nil)
        #expect(try resolve("pizza 300 g", language: .english).component.assumptions.contains { $0.contains("Pizza dough") })
    }

    /// Values somebody stated count, whatever a dish usually holds.
    @Test func statedCaloriesAreNotEstimated() throws {
        let component = try resolve("борщ 300 г, 180 ккал").component
        #expect(component.contribution?[.energy]?.value == 180 && component.contributionRange == nil && component.food.energyRange == nil)
    }

    @Test func theAmountStaysAQuestion() throws {
        let open = try resolve("борщ").component
        #expect(open.portion.problem == .missing(.amount) && open.contribution == nil && open.contributionRange == nil)
        #expect(!open.food.nutrients.isEmpty && !open.assumptions.contains("typical_portion"))
        // Somebody who speaks of a portion means an ordinary one, and the entry says so.
        let portion = try resolve("порція борщу").component
        #expect(portion.portion.resolved?.amount == portion.food.basis.amount && portion.assumptions.contains("typical_portion"))
        #expect(try resolve("борщ, упаковка 500 г, з'їв половину").component.portion.resolved?.amount == 250)
    }

    @Test func theRangeFollowsTheAmount() throws {
        var component = try resolve("борщ 300 г").component
        let whole = try #require(component.contributionRange?.high[.energy]?.value)
        component.setPortion(EnteredQuantity(150, .gram))
        #expect(component.contributionRange?.high[.energy]?.value == whole / 2)
        // Both are uncertain on a photo: how much it was, and what it held.
        component.setPortion(EnteredQuantity(300, .gram, low: 150, high: 600))
        let range = try #require(component.food.energyRange)
        #expect(component.contributionRange?.low[.energy]?.value == range.lowerBound / 2)
        #expect(component.contributionRange?.high[.energy]?.value == range.upperBound * 2)
        #expect(try resolve("рис 200 г").component.contributionRange == nil, "A known food in a known amount has no range")
    }

    @Test func aPartLeftOverComesOffTheEstimate() throws {
        let whole = try resolve("борщ 300 г").component, eaten = try resolve("борщ 300 г, залишив 100 г").component
        #expect(eaten.contribution?[.energy]?.value == whole.contribution.map { $0[.energy]!.value * Rational(2, 3) })
    }

    /// The next plate is estimated again, with everything that takes for granted. Values the person corrected are used.
    @Test func anEstimateIsNotTheFoodOfNextTime() throws {
        let first = try resolve("борщ 300 г").component
        let again = try resolve("борщ 400 г", meals: [Sample.meal([first], at: at("2026-12-20", "13:00"))])
        #expect(again.item.origin == nil && again.component.assumptions.contains("hidden_oil") && again.component.food.basis.amount == 400)

        let corrected = MealComponent(food: Sample.food("Борщ", [50, 3, 2, 5]), quantity: EnteredQuantity(300, .gram))
        let known = try resolve("борщ 400 г", meals: [Sample.meal([corrected], at: at("2026-12-20", "13:00"))])
        #expect(known.item.origin == .recent && known.component.contribution?[.energy]?.value == 200)
    }

    /// Entries saved before there were estimates have no such field.
    @Test func olderRecordsStillOpen() throws {
        let food = try #require(dish("Борщ", 300)).food
        let encoded = try RecordCoding.encoder().encode(food)
        #expect(try RecordCoding.decoder().decode(FoodSnapshot.self, from: encoded) == food)
        var fields = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(fields.removeValue(forKey: "energyRange") != nil)
        let older = try RecordCoding.decoder().decode(FoodSnapshot.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(older.energyRange == nil && older.nutrients == food.nutrients)
    }
}
