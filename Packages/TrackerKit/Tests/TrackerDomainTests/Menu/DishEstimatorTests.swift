import Foundation
import Testing
@testable import TrackerDomain

/// A small food table with round values, so the expected numbers can be checked by hand.
enum DishFixture {
    static let foods: [ReferenceFood] = [
        ("chicken_breast_roasted", 160, 30, 4, 0), ("beef_sirloin_steak_broiled", 210, 30, 10, 0),
        ("ground_beef_80_20_cooked", 270, 26, 18, 0), ("salmon_atlantic_farmed_cooked", 210, 22, 12, 0),
        ("sea_bass_cooked", 120, 24, 2, 0), ("cod_cooked", 100, 23, 1, 0), ("bacon_cooked", 470, 34, 35, 2),
        ("rice_white_cooked", 130, 3, 0, 28), ("buckwheat_roasted_cooked", 90, 3, 1, 20), ("pasta_cooked", 160, 6, 1, 31),
        ("potatoes_boiled", 86, 2, 0, 20), ("potatoes_mashed", 110, 2, 4, 17), ("bread_white", 270, 9, 3, 50),
        ("bread_white_toasted", 290, 9, 4, 55), ("tomato_raw", 18, 1, 0, 4), ("lettuce_raw", 15, 1, 0, 3),
        ("cucumber_raw", 15, 1, 0, 4), ("carrot_raw", 40, 1, 0, 10), ("onion_raw", 40, 1, 0, 9), ("cabbage_raw", 25, 1, 0, 6),
        ("beets_cooked", 44, 2, 0, 10), ("avocado_raw", 160, 2, 15, 9), ("parmesan", 390, 36, 25, 3), ("gouda", 356, 25, 27, 2),
        ("heavy_cream", 340, 3, 36, 3), ("sour_cream", 200, 2, 19, 5), ("cream_cheese", 350, 6, 34, 5), ("butter_salted", 717, 1, 81, 0),
        ("teriyaki_sauce", 90, 6, 0, 16), ("mayonnaise", 680, 1, 75, 1), ("olive_oil", 884, 0, 100, 0),
        ("sunflower_oil", 884, 0, 100, 0), ("cola", 42, 0, 0, 10), ("milk_2_percent", 50, 3, 2, 5),
        ("tofu_firm", 145, 16, 9, 3),
    ].map { (slug: String, kcal: Rational, protein: Rational, fat: Rational, carbohydrate: Rational) in
        ReferenceFood(
            id: slug,
            snapshot: FoodSnapshot(
                id: StableID.make("fixture-food", slug), name: slug,
                nutrients: NutrientVector(energy: kcal, protein: protein, fat: fat, carbohydrate: carbohydrate),
                state: .cooked, source: FoodSource(kind: .referenceTable, identifier: slug)
            ),
            names: ["uk": slug, "en": slug], aliases: [], searchable: []
        )
    }

    static let estimator = DishEstimator(foods: foods)

    static func dish(
        _ name: String, _ details: String? = nil, grams: Rational? = nil, price: Rational? = 200, _ edit: (inout MenuDish) -> Void = { _ in }
    ) -> MenuDish {
        var dish = MenuDish(
            name: name, details: details, portion: grams.map { MenuPortion([$0], .gram) }, price: price.map { MenuPrice($0, .uah) }
        )
        edit(&dish)
        return dish
    }

    static func estimate(_ name: String, _ details: String? = nil, grams: Rational? = nil) throws -> DishEstimate {
        try estimator.estimate(dish(name, details, grams: grams)).get()
    }
}

extension DishEstimate {
    /// Component made from a reference food of the fixture table.
    func component(_ slug: String) -> MealComponent? { components.first { $0.food.source.identifier == slug } }
    func amount(_ slug: String) -> Rational? { component(slug)?.portion.entered.value }
}

@Suite struct DishEstimatorTests {
    // MARK: Tables

    @Test func everyIngredientHasABundledReferenceFood() {
        let slugs = Set(ReferenceFoods.all.map(\.id))
        let missing = (DishFoods.rows.map(\.ingredient) + [DishFoods.hiddenOil]).map(\.slug).filter { !slugs.contains($0) }
        #expect(missing.isEmpty, "\(missing)")
    }

    @Test func noPhraseHasTwoMeanings() {
        let phrases = (DishFoods.rows.map(\.words) + DishLexicon.recipes.map(\.words) + DishLexicon.words.map(\.patterns))
            .flatMap { $0.split(separator: ",") }
        let repeated = Dictionary(grouping: phrases, by: { $0 }).filter { $0.value.count > 1 }.keys
        #expect(repeated.isEmpty, "\(repeated.sorted())")
        // Patterns are compared with normalised words, so they have to be written that way.
        let unusable = phrases.filter { TextNormalizer.words(String($0).replacingOccurrences(of: "*", with: ""))
            .joined(separator: " ") != $0.replacingOccurrences(of: "*", with: "") }
        #expect(unusable.isEmpty, "\(unusable)")
    }

    @Test func recipesNameKnownIngredients() {
        let unknown = DishLexicon.recipes.flatMap { $0.recipe.base + $0.recipe.usual }.filter { DishFoods.all[$0] == nil }
        #expect(unknown.isEmpty, "\(unknown)")
        for row in DishFoods.rows {
            let amount = row.ingredient.amount
            #expect(amount.low.isPositive && amount.low <= amount.usual && amount.usual <= amount.high, "\(row.ingredient.key)")
        }
    }

    // MARK: Splitting a plate

    @Test func glassChickenIsSplitIntoItsParts() throws {
        let estimate = try DishFixture.estimate("Скляна курка", "Хрустка курка в солодко-гострому соусі, кунжут", grams: 350)
        // Usual amounts 150 chicken, 25 coating, 40 sauce, 15 oil make 230 g. Scaled to 350 g.
        #expect(estimate.basis == .ingredients)
        #expect(estimate.usual.amounts == [228, 38, 61, 23])
        #expect(estimate.parts == [.protein, .coating, .sauce, .fat])
        #expect(estimate.components.map(\.food.source.identifier) == [
            "chicken_breast_roasted", "bread_white_toasted", "teriyaki_sauce", "sunflower_oil",
        ])
        #expect(estimate.components.map(\.food.name) == ["Курка", "Паніровка", "Кисло-солодкий соус", "Олія для приготування"])
        // 228 × 1.6 + 38 × 2.9 + 61 × 0.9 + 23 × 8.84
        #expect(estimate.usual.totals[.energy].completeValue == "733.22")
        let codes = estimate.components.map { Set($0.assumptions) }
        #expect(codes[0].contains("cut_not_stated") && codes[1].contains("coating_amount"))
        #expect(codes[2].contains("sauce_amount") && codes[3].contains("hidden_oil"))
        #expect(codes.allSatisfy { $0.contains("split_of_printed_weight") && !$0.contains("typical_portion") })
        #expect(estimate.components.allSatisfy { $0.food.state == .cooked && $0.portion.evidence.source == .menu })
        #expect(estimate.mainSource(of: .protein)?.food.name == "Курка")
    }

    @Test func threePlatesOfOneDishWeighTheSame() throws {
        let estimate = try DishFixture.estimate("Скляна курка", "Хрустка курка в солодко-гострому соусі", grams: 350)
        for plate in [estimate.lightest, estimate.usual, estimate.richest] {
            #expect(plate.amounts.sum() == 350)
        }
        let energy = try #require(estimate.range(of: .energy))
        #expect(energy.low < energy.usual && energy.usual < energy.high)
        #expect(energy.low == estimate.lightest.totals[.energy].completeValue)
        #expect(energy.high == estimate.richest.totals[.energy].completeValue)
        // The richest plate has more oil and coating, and therefore less sauce or chicken.
        #expect(estimate.richest.amounts[3] > estimate.lightest.amounts[3])
        #expect(estimate.richest.amounts[2] < estimate.lightest.amounts[2])
    }

    @Test func withoutAWeightTheAmountsAreOrdinaryPortions() throws {
        let estimate = try DishFixture.estimate("Рис з куркою")
        let chicken = try #require(estimate.component("chicken_breast_roasted")?.portion)
        #expect(chicken.entered.value == 150 && chicken.entered.low == 110 && chicken.entered.high == 200)
        #expect(chicken.evidence.source == .unknown)
        #expect(estimate.assumptions.contains(.typicalPortion) && !estimate.assumptions.contains(.splitOfPrintedWeight))
        #expect(estimate.lightest.amounts.sum() < estimate.usual.amounts.sum())
    }

    /// Whatever is on the menu, a plate never weighs more or less than printed, and no limit is crossed.
    @Test(arguments: 0..<150)
    func anyPlateStaysCoherent(seed: Int) throws {
        var random = SeededRandom(UInt64(seed))
        let parts = ["курка", "яловичина", "лосось", "бекон", "рис", "гречка", "картопля", "томати", "морква", "огірок", "авокадо",
                     "пармезан", "соус", "вершки", "майонез", "оливкова олія"].shuffled(using: &random).prefix(Int.random(in: 1...8, using: &random))
        let name = [parts[0], "Салат", "Суп", "Бургер"][Int.random(in: 0..<4, using: &random)]
        let weight = Rational(Int.random(in: 30...1800, using: &random), Int.random(in: 1...3, using: &random))
        let estimate = try DishFixture.estimator.estimate(
            DishFixture.dish(name, parts.joined(separator: ", "), grams: weight)
        ).get()

        for plate in [estimate.lightest, estimate.usual, estimate.richest] {
            #expect(plate.amounts.sum() + plate.withoutNutrients == weight)
            for (component, amount) in zip(estimate.components, plate.amounts) {
                let entered = component.portion.entered
                let low = try #require(entered.low), high = try #require(entered.high)
                #expect(low <= amount && amount <= high, "\(component.food.name)")
            }
        }
        for nutrient in [NutrientID.energy, .protein, .fat, .carbohydrate] {
            let range = try #require(estimate.range(of: nutrient))
            #expect(!range.low.isNegative && range.low <= range.usual && range.usual <= range.high)
            for plate in [estimate.lightest, estimate.richest] {
                let value = try #require(plate.totals[nutrient].completeValue)
                // Whole grams move an end by less than a gram of each part.
                let slack = Rational(estimate.components.count) * (nutrient == .energy ? "8.84" : 1)
                #expect(range.low - slack <= value && value <= range.high + slack)
            }
        }
        #expect(estimate.components.allSatisfy { $0.contribution != nil })
        #expect(Set(estimate.components.map(\.id)).count == estimate.components.count)
    }

    /// What the reader puts on the plate for a name alone.
    private func parts(_ name: String) throws -> Set<String> { Set(try DishReader.read(name: name, details: nil).get().items.map(\.ingredient.key)) }

    @Test func aNamedFillingReplacesTheUsualOne() throws {
        #expect(try parts("Вареники") == ["dumpling_dough", "potatoes"])
        #expect(try parts("Вареники зі сметаною") == ["dumpling_dough", "potatoes", "sour_cream"])
        for name in ["Вареники з капустою", "Вареники з сиром", "Вареники з грибами", "Пельмені з куркою"] {
            #expect(try parts(name).isDisjoint(with: ["potatoes", "ground_beef"]), "\(name)")
            #expect(try parts(name).count == 2, "\(name)")
        }
        #expect(try parts("Вареники з картоплею та грибами").contains("potatoes"))
        #expect(try parts("Varenyky") == parts("Вареники") && parts("Pelmeni") == parts("Пельмені"))
        // A burger with chicken still has its salad and sauce.
        #expect(try parts("Бургер з куркою") == ["bread", "chicken", "lettuce", "tomato", "creamy_dressing"])
    }

    /// "Салат" and "суп" explain only a dish without a name of its own.
    @Test func aNamedSaladOrSoupIsNotAPlainOne() throws {
        #expect(try parts("Салат Цезар з куркою") == parts("Цезар з куркою"))
        #expect(try parts("Салат Цезар з куркою").isDisjoint(with: ["cucumber", "tomato"]))
        #expect(try parts("Салат Олів'є") == parts("Олів'є"))
        #expect(try parts("Суп рамен з куркою") == parts("Рамен з куркою"))
        #expect(try parts("Суп борщ") == parts("Борщ") && parts("Borscht") == parts("Борщ"))
        #expect(try parts("Салат з куркою").isSuperset(of: ["cucumber", "tomato"]))
    }

    /// "Котлета з рисом" is not the rice alone.
    @Test func aCutletNeedsItsMeat() throws {
        for name in ["Котлета з рисом і овочами", "Тефтелі з гречкою", "Meatballs with rice"] {
            guard case .failure(.unknownIngredients(let words)) = DishReader.read(name: name, details: nil) else {
                Issue.record("\(name) was taken for its side dish")
                continue
            }
            #expect(words.count == 1, "\(name)")
            #expect(DishReader.contents(name: name, details: nil).strangers == words, "\(name)")
        }
        for (name, details) in [
            ("Котлета з рисом", "телятина, рис, морква"), ("Картопляні котлети зі сметаною", nil), ("Рулет з куркою", nil), ("Котлета з нуту", nil),
            ("Котлета по-київськи з рисом", nil),
        ] {
            #expect((try? DishReader.read(name: name, details: details).get()) != nil, "\(name)")
        }
    }

    @Test func adjectivesOfMeatInEveryForm() throws {
        for name in ["Яловичі котлети з рисом", "Яловича котлета з рисом", "Котлети яловичі з рисом"] {
            #expect(try parts(name) == parts("Котлета з яловичини з рисом"), "\(name)")
        }
        #expect(DishReader.contents(name: "Телячі щічки", details: nil).certain.contains { $0.tags.contains(.beef) })
    }

    // MARK: Known as a whole

    @Test func printedNutritionReplacesTheEstimate() throws {
        let printed = DishFixture.dish("Скляна курка", "Хрустка курка в солодко-гострому соусі", grams: 350) {
            $0.nutrition = MenuNutrition(facts: [LabelFact(.energy, 640, .kcal), LabelFact(.protein, 41, .g)])
        }
        let estimate = try DishFixture.estimator.estimate(printed).get()
        #expect(estimate.basis == .printed && estimate.components.count == 1 && estimate.parts == [.whole])
        #expect(estimate.range(of: .energy) == DishRange(low: 640, usual: 640, high: 640))
        #expect(estimate.range(of: .protein)?.usual == 41)
        #expect(estimate.range(of: .fat) == nil, "Not printed, so not known")
        #expect(estimate.assumptions.isEmpty)
        // Half the plate can still be entered in grams.
        var component = estimate.components[0]
        component.setPortion(EnteredQuantity(175, .gram))
        #expect(component.contribution?[.energy]?.value == 320)
    }

    @Test func printedNutritionPer100gNeedsTheWeight() throws {
        let per100 = MenuNutrition(facts: [
            LabelFact(.energy, 210, .kcal), LabelFact(.protein, 12, .g), LabelFact(.fat, 8, .g), LabelFact(.carbohydrate, 22, .g),
        ], basis: .per100g)
        let weighed = DishFixture.dish("Скляна курка", grams: 350) { $0.nutrition = per100 }
        #expect(try DishFixture.estimator.estimate(weighed).get().range(of: .energy)?.usual == 735)
        let unweighed = DishFixture.dish("Скляна курка") { $0.nutrition = per100 }
        #expect(DishFixture.estimator.estimate(unweighed) == .failure(.weightNotStated))
        let volume = DishFixture.dish("Скляна курка") {
            $0.nutrition = per100
            $0.portion = MenuPortion([350], .milliliter)
        }
        #expect(DishFixture.estimator.estimate(volume) == .failure(.weightNotStated), "Millilitres are not grams")
    }

    @Test func printedProteinAloneIsNotEnough() throws {
        let dish = DishFixture.dish("Рис з куркою", grams: 350) { $0.nutrition = MenuNutrition(facts: [LabelFact(.protein, 41, .g)]) }
        #expect(try DishFixture.estimator.estimate(dish).get().basis == .ingredients)
    }

    @Test func aRecordOfTheSameDishReplacesTheEstimate() throws {
        func record(_ name: String, _ basis: Measure = Measure(1, .serving), _ kind: FoodSource.Kind = .restaurant, kcal: Rational = 700) -> FoodSnapshot {
            FoodSnapshot(name: name, basis: basis, nutrients: NutrientVector(energy: kcal, protein: 45, fat: 30, carbohydrate: 50),
                         source: FoodSource(kind: kind))
        }
        let dish = DishFixture.dish("Скляна курка", "курка, соус", grams: 350)
        let exact = DishEstimator(foods: DishFixture.foods, records: [record("скляна КУРКА", .per100g, .manual, kcal: 200), record("Скляна курка")])
        let estimate = try exact.estimate(dish).get()
        #expect(estimate.basis == .record && estimate.range(of: .energy)?.usual == 700, "200 × 3.5: the person's own record comes first")
        #expect(estimate.components.count == 1)
        // Values per 100 g and no printed weight: the ingredients say more.
        let perHundred = DishEstimator(foods: DishFixture.foods, records: [record("Скляна курка", .per100g, .manual, kcal: 200)])
        #expect(try perHundred.estimate(DishFixture.dish("Скляна курка", "курка, соус")).get().basis == .ingredients)
        // A similar name is another dish.
        let similar = DishEstimator(foods: DishFixture.foods, records: [record("Скляна курка з рисом"), record("Курка")])
        #expect(try similar.estimate(dish).get().basis == .ingredients)
    }

    @Test func onlyFinishedFoodWithKnownValuesIsARecord() {
        func food(_ name: String, _ kind: FoodSource.Kind, _ state: PreparationState, _ basis: Measure = .per100g) -> FoodSnapshot {
            FoodSnapshot(name: name, basis: basis, nutrients: NutrientVector(energy: 200, protein: nil, fat: nil, carbohydrate: nil), state: state, source: FoodSource(kind: kind))
        }
        let library = [
            food("Борщ з меню", .restaurant, .asPrepared), food("Мій плов", .manual, .unknown, Measure(1, .serving)), food("Рис", .label, .asSold),
            food("Сирники", .estimate, .asPrepared), food("Гречка", .manual, .unknown),
        ].map { FoodItem(snapshot: $0) }
        func meal(_ name: String, _ assumptions: [String]) -> MealEntry {
            let component = MealComponent(food: food(name, .restaurant, .asPrepared), quantity: EnteredQuantity(300, .gram), assumptions: assumptions)
            return MealEntry(slot: .lunch, state: .consumed, instant: at("2026-12-20", "13:00"), zoneID: kyiv.zoneID, components: [component])
        }
        let meals = [meal("Скляна курка", []), meal("Юшка", ["typical_recipe"])]
        #expect(Set(DishEstimator.records(library: library, meals: meals).map(\.name)) == ["Борщ з меню", "Мій плов", "Скляна курка"])
    }

    // MARK: Parts that carry nothing

    /// "Dish weight alone cannot determine edible protein": the 350 g of a whole fish include head and bones.
    @Test func aWholeFishIsNotAllEdible() throws {
        let whole = try DishFixture.estimate("Сібас на грилі", "Сібас, лимон, зелень, оливкова олія", grams: 350)
        let fish = try #require(whole.component("sea_bass_cooked"))
        #expect(fish.portion.entered.value < 210 && fish.portion.entered.value > 150)
        #expect(fish.assumptions.contains("edible_part_of_whole"))
        #expect(whole.usual.withoutNutrients > 100)
        #expect(whole.usual.amounts.sum() + whole.usual.withoutNutrients == 350)

        for name in ["Філе сібаса", "Стейк із сібаса", "Sea bass fillet"] {
            let fillet = try DishFixture.estimate(name, "сібас, лимон, оливкова олія", grams: 180)
            #expect(fillet.usual.withoutNutrients == 0 && !fillet.assumptions.contains(.ediblePartOfWhole), "\(name)")
        }
        #expect(try DishFixture.estimate("Сібас на грилі").usual.withoutNutrients == 0, "Ordinary amounts are edible ones")
    }

    @Test func soupIsMostlyBroth() throws {
        let soup = try DishFixture.estimate("Юшка рибна", "Лосось, картопля, морква, цибуля", grams: 300)
        #expect(soup.usual.withoutNutrients > 100 && soup.assumptions.contains(.brothWithoutNutrients))
        #expect(try #require(soup.amount("salmon_atlantic_farmed_cooked")) < 60)
        let bowl = DishFixture.dish("Юшка рибна", "Лосось, картопля, морква, цибуля") { $0.portion = MenuPortion([300], .milliliter) }
        #expect(try DishFixture.estimator.estimate(bowl).get().assumptions.contains(.volumeAsWeight))
    }

    // MARK: Reading the text

    @Test func aNameAloneUsesTheUsualRecipe() throws {
        let borscht = try DishFixture.estimate("Борщ", grams: 350)
        #expect(Set(borscht.components.compactMap(\.food.source.identifier)) == [
            "beets_cooked", "cabbage_raw", "potatoes_boiled", "beef_sirloin_steak_broiled", "sour_cream", "sunflower_oil",
        ])
        #expect(borscht.component("sour_cream")?.assumptions.contains("typical_recipe") == true)
        // A list on the menu is the truth. Nothing usual is added to it.
        let vegetarian = try DishFixture.estimate("Борщ", "Буряк, капуста, картопля, морква", grams: 350)
        #expect(vegetarian.component("beef_sirloin_steak_broiled") == nil && vegetarian.component("sour_cream") == nil)
        // The bun is there whether the menu lists it or not.
        let burger = try DishFixture.estimate("Бургер", "курка, томати, салат", grams: 300)
        #expect(burger.component("bread_white") != nil && burger.component("ground_beef_80_20_cooked") == nil)
        // A bowl named after its chicken still has a base, and a roll never sees a frying pan.
        let bowl = try DishEstimator().estimate(DishFixture.dish("Боул з куркою", grams: 350)).get()
        #expect(bowl.components.count >= 3 && bowl.components[0].portion.entered.value < 180)
        let roll = try DishFixture.estimate("Рол з лососем", "рис, лосось, огірок, вершковий сир", grams: 250)
        #expect(roll.component("sunflower_oil") == nil && roll.component("rice_white_cooked") != nil)
        let steak = try DishFixture.estimate("Стейк із лосося", "лосось, картопля", grams: 300)
        #expect(steak.component("beef_sirloin_steak_broiled") == nil)
        #expect(try DishFixture.estimate("Стейк", grams: 300).component("beef_sirloin_steak_broiled") != nil)
    }

    /// The usual recipe gives way to what the menu calls the dish.
    @Test func aVeganDishHasNothingFromAnAnimalInIt() throws {
        let caesar = try DishFixture.estimate("Веганський цезар", "салат, тофу, грінки", grams: 250)
        #expect(caesar.parts == [.protein, .starch, .vegetable, .fat] && caesar.component("parmesan") == nil)
        let lenten = try DishFixture.estimate("Пісний борщ", grams: 350)
        #expect(lenten.component("beef_sirloin_steak_broiled") == nil && lenten.component("sour_cream") == nil)
        #expect(lenten.component("beets_cooked") != nil && lenten.component("potatoes_boiled") != nil)
        // Vegan mayonnaise does not make the patty vegan, and "пісна свинина" is still pork.
        let burger = try DishFixture.estimate("Бургер з веганським майонезом", grams: 300)
        #expect(burger.component("ground_beef_80_20_cooked") != nil)
        #expect(burger.component("mayonnaise")?.assumptions.contains("similar_food") == true)
        #expect(try DishFixture.estimate("Вегетаріанська паста з беконом").component("bacon_cooked") != nil, "Listed is listed")
    }

    @Test func wordsThatLookAlikeStayApart() throws {
        func slugs(_ name: String, _ details: String) throws -> Set<String> {
            Set(try DishFixture.estimate(name, details, grams: 300).components.compactMap(\.food.source.identifier))
        }
        #expect(try slugs("Рис", "рис, сироп, морква").isDisjoint(with: ["gouda"]), "Сироп is not cheese")
        #expect(try slugs("Рис з куркою", "рис, курка, кокосове молоко").isDisjoint(with: ["milk_2_percent"]))
        #expect(try slugs("Салат", "томати, огірки, оливкове масло").isDisjoint(with: ["butter_salted"]))
        #expect(try slugs("Паста", "паста, сир філадельфія, лосось").contains("cream_cheese"))
        #expect(try slugs("Рис з куркою", "рис, курка, без сиру").isDisjoint(with: ["gouda"]))
        #expect(try slugs("Рис з рибою", "рис, риба, лосось") .isDisjoint(with: ["cod_cooked"]), "One fish, named twice")
        #expect(try slugs("Салат айсберг", "салат айсберг, томати").contains("lettuce_raw"))
    }

    @Test func fatIsCountedOnce() throws {
        let named = try DishFixture.estimate("Курка на грилі", "курка, оливкова олія", grams: 250)
        #expect(named.components.count == 2 && named.component("sunflower_oil") == nil)
        #expect(named.component("olive_oil")?.assumptions.contains("hidden_oil") == true, "Its amount is not printed")
        let fried = try #require(DishFixture.estimate("Смажена курка").amount("sunflower_oil"))
        let boiled = try #require(DishFixture.estimate("Відварна курка").amount("sunflower_oil"))
        #expect(fried > boiled)
        #expect(try DishFixture.estimate("Картопляне пюре", grams: 200).component("sunflower_oil") == nil, "Already in the mash")
    }

    @Test func anUnnamedSauceWidensTheRange() throws {
        let named = try DishFixture.estimate("Курка", "курка, рис, соус теріякі", grams: 400)
        let unnamed = try DishFixture.estimate("Курка", "курка, рис, соус", grams: 400)
        #expect(unnamed.assumptions.contains(.sauceType) && !named.assumptions.contains(.sauceType))
        #expect(try #require(unnamed.range(of: .energy)).spread > #require(named.range(of: .energy)).spread)
    }

    @Test func doublePortionAndOptions() throws {
        let double = try DishFixture.estimate("Подвійна курка з рисом", "Подвійна порція курячого філе, рис")
        #expect(double.amount("chicken_breast_roasted") == 300 && double.amount("rice_white_cooked") == 170)
        let either = try DishFixture.estimate("Курка з рисом або гречкою")
        #expect(either.component("buckwheat_roasted_cooked") == nil)
        #expect(either.component("rice_white_cooked")?.assumptions.contains("first_of_options") == true)
    }

    @Test func strangersOnAListAreReported() throws {
        let estimate = try DishFixture.estimate("Рис з куркою", "рис, курка, едамаме, лимон", grams: 350)
        #expect(estimate.notCounted == ["едамаме"], "Lemon is too light to mention")
    }

    @Test(arguments: [
        ("Млинці з сиром", nil, DishUnscored.unknownIngredients(["млинці"])),
        ("Курка Генерала Тсо", nil, .unknownIngredients(["генерала", "тсо"])),
        ("Риба з гарніром на вибір", nil, .unknownIngredients(["гарніром на вибір"])),
        ("Боул", "едамаме, комбуча, ферментована редька, рис", .unknownIngredients(["едамаме", "комбуча", "ферментована редька"])),
        ("Сет Філадельфія", nil, .severalDishes), ("Вечеря на двох", "курка, рис", .severalDishes),
        ("Бізнес-ланч", "борщ, курка, рис", .severalDishes), ("Combo for two", nil, .severalDishes),
        ("Фірмова страва", nil, .noKnownIngredients), ("Гострий", "лимон, зелень", .noKnownIngredients),
        ("Лимонад", nil, .drink), ("Лате на вівсяному молоці", nil, .drink), ("Water still", nil, .drink),
        // Whatever replaces the patty is not on the menu.
        ("Веганський бургер", nil, .unknownIngredients(["веганський"])),
        ("Vegetarian shawarma", nil, .unknownIngredients(["vegetarian"])),
    ] as [(String, String?, DishUnscored)])
    func dishesWithoutAnEstimateSayWhy(name: String, details: String?, reason: DishUnscored) {
        #expect(DishFixture.estimator.estimate(DishFixture.dish(name, details, grams: 350)) == .failure(reason))
    }

    @Test func missingReferenceFoodsAreNamed() {
        let estimator = DishEstimator(foods: DishFixture.foods.filter { $0.id != "rice_white_cooked" })
        #expect(estimator.estimate(DishFixture.dish("Рис з куркою")) == .failure(.missingFoods(["rice_white_cooked"])))
    }

    @Test func namesFollowTheLanguage() throws {
        let estimator = DishEstimator(language: .english)
        let estimate = try estimator.estimate(DishFixture.dish("Скляна курка", grams: 350)).get()
        #expect(estimate.components.map(\.food.name) == ["Chicken", "Coating", "Sweet and sour sauce", "Cooking oil"])
        #expect(estimate.components.allSatisfy { $0.food.source.kind != .estimate && $0.food.source.identifier != nil })
    }
}
