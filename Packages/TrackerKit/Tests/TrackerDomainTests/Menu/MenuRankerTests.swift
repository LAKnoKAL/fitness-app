import Foundation
import Testing
@testable import TrackerDomain

@Suite struct MenuRankerTests {
    private let ranker = MenuRanker(estimator: DishFixture.estimator)

    /// Dish with printed nutrition, so a test controls every number.
    private func printed(
        _ name: String, kcal: Rational, protein: Rational? = nil, fat: Rational? = nil, carbohydrate: Rational? = nil,
        price: Rational? = 200, details: String? = "курка, рис", _ edit: (inout MenuDish) -> Void = { _ in }
    ) -> MenuDish {
        let values: [(NutrientID, Rational?, NutrientUnit)] = [
            (.energy, kcal, .kcal), (.protein, protein, .g), (.fat, fat, .g), (.carbohydrate, carbohydrate, .g),
        ]
        return DishFixture.dish(name, details, price: price) { dish in
            dish.nutrition = MenuNutrition(facts: values.compactMap { id, value, unit in value.map { LabelFact(id, $0, unit) } })
            edit(&dish)
        }
    }

    private func eaten(kcal: Rational, protein: Rational = 0) -> NutrientTotals {
        var totals = NutrientTotals()
        totals.add(NutrientVector(energy: kcal, protein: protein, fat: 0, carbohydrate: 0))
        return totals
    }

    private func request(
        kcal: Rational? = 2000, protein: Rational? = 120, eaten: NutrientTotals = NutrientTotals(),
        _ edit: (inout OrderRequest) -> Void = { _ in }
    ) -> OrderRequest {
        var targets: [NutrientID: GoalTarget] = [:]
        targets[.energy] = kcal.map { GoalTarget(.atMost, $0) }
        targets[.protein] = protein.map { GoalTarget(.atLeast, $0) }
        var request = OrderRequest(targets: targets, eaten: eaten)
        edit(&request)
        return request
    }

    // MARK: The wanted meal

    @Test func aSkippedBreakfastDoesNotDoubleLunch() throws {
        let hungry = MealGoals(request())
        #expect(hungry.energy == 500...800, "25 to 40 % of the day, although nothing was eaten")
        #expect(hungry.protein == 39, "32.5 % of 120 g")
        #expect(MealGoals(request(eaten: eaten(kcal: 500))).energy == hungry.energy)
        let menu = [printed("Звичайна", kcal: 700, protein: 40), printed("Подвійна", kcal: 1400, protein: 80)]
        #expect(ranker.advise(menu, for: request()).recommendation?.dish.name == "Звичайна")
    }

    @Test func whatIsLeftGuidesTheMealWhileALightOneFits() {
        #expect(MealGoals(request(eaten: eaten(kcal: 1400))).energy == 500...600)
        #expect(MealGoals(request(eaten: eaten(kcal: 1600))).energy == 300...400)
        #expect(MealGoals(request(eaten: eaten(kcal: 1600)) { $0.size = .filling }).energy == 700...1000, "Taken at its word")
        #expect(MealGoals(request(eaten: eaten(kcal: 0, protein: 100))).protein == 20)
        #expect(MealGoals(request(eaten: eaten(kcal: 0, protein: 150))).protein == 0)
    }

    /// Over target, the advice is the same as on any other day. Only the projection shows the total.
    @Test func aDayOverTargetNeverLeadsToRestriction() throws {
        let menu = [printed("Легка", kcal: 320, protein: 20), printed("Звичайна", kcal: 700, protein: 45),
                    printed("Велика", kcal: 1000, protein: 60)]
        let ordinary = ranker.advise(menu, for: request())
        for over in [Rational(2000), 2400, 4000] {
            let advice = ranker.advise(menu, for: request(eaten: eaten(kcal: over)))
            #expect(advice.energyInterval == ordinary.energyInterval)
            #expect(advice.recommendation?.dish == ordinary.recommendation?.dish)
            #expect(advice.recommendation?.shareOfRemaining == nil, "Nothing is left to take a share of")
            #expect(advice.recommendation?.projection.withDish[.energy].known == over + 700)
        }
    }

    @Test func sizeAndHoursShapeTheInterval() {
        #expect(MealGoals(request { $0.size = .light }).energy == 300...500)
        #expect(MealGoals(request { $0.size = .filling }).energy == 700...1000)
        #expect(MealGoals(request { $0.hoursToNextMeal = 7 }).energy == 650...800)
        #expect(MealGoals(request { $0.hoursToNextMeal = 2 }).energy == 500...650)
        #expect(MealGoals(request { $0.hoursToNextMeal = 4 }).energy == 500...800)
        #expect(MealGoals(request { $0.energyInterval = 450...550; $0.hoursToNextMeal = 9 }).energy == 450...550)
        #expect(MealGoals(request(kcal: nil, protein: nil)).energy == nil)
        #expect(MealGoals(request { $0.targets[.energy] = GoalTarget(.range, 1800, upper: 2200) }).energy == 450...880)
    }

    @Test func requestTakesConfirmedIntakeOnly() throws {
        let today = day("2026-03-10")
        let book = GoalBook(revisions: [
            GoalRevision(metric: .energyIntake, period: .day, target: GoalTarget(.atMost, 2000), effectiveFrom: today, createdAt: .distantPast),
            GoalRevision(metric: .nutrient(.protein), period: .day, target: GoalTarget(.atLeast, 120), effectiveFrom: today, createdAt: .distantPast),
        ], overrides: [])
        func meal(_ state: MealState, _ kcal: Rational) -> MealEntry {
            let food = FoodSnapshot(name: "x", basis: Measure(1, .serving), nutrients: NutrientVector(energy: kcal, protein: 10, fat: 0, carbohydrate: 0))
            return MealEntry(slot: .lunch, state: state, instant: at("2026-03-10", "12:00"), zoneID: kyiv.zoneID,
                             components: [MealComponent(food: food, quantity: EnteredQuantity(1, .serving))])
        }
        let ledger = IntakeLedger(range: DayRange(day: today), calendar: kyiv, meals: [meal(.consumed, 300), meal(.planned, 900)], reviews: [])
        let request = OrderRequest(day: today, goals: book, intake: ledger[today])
        #expect(request.eaten[.energy].known == 300 && request.targets.count == 2)
    }

    // MARK: What is left out

    @Test func soldOutDishesAndExtrasNeverCount() throws {
        let soldOut = printed("Найкраща", kcal: 650, protein: 60, price: 100) { $0.availability = .soldOut }
        let withExtra = printed("Скляна курка", kcal: 600, protein: 45, price: 239) {
            $0.addOns = [MenuAddOn(name: "Подвійна курка", price: MenuPrice(60, .uah))]
        }
        let advice = ranker.advise([soldOut, withExtra], for: request())
        #expect(advice.recommendation?.dish == withExtra)
        #expect(advice.setAside == [.init(dish: soldOut, reason: .soldOut)])
        #expect(advice.fallback == nil, "A sold-out dish is not a fallback either")
        #expect(advice.recommendation?.estimate.range(of: .energy)?.usual == 600, "The extra was not confirmed")
        #expect(ranker.advise([soldOut], for: request()).recommendation == nil)
        #expect(ranker.advise([], for: request()).recommendation == nil)
    }

    @Test func dishesWithoutAnEstimateAreListedNotGuessed() {
        let cake = DishFixture.dish("Торт", grams: 150), cola = DishFixture.dish("Кола", grams: 330), latte = DishFixture.dish("Лате")
        let advice = ranker.advise([cake, cola, latte], for: request())
        #expect(advice.recommendation == nil)
        #expect(advice.unscored == [.init(dish: cake, reason: .unknownIngredients(["торт"]))])
        #expect(advice.setAside == [.init(dish: cola, reason: .drink), .init(dish: latte, reason: .drink)])
    }

    // MARK: Dairy

    @Test func clearlySuitableDishesComeFirstForAnIntolerance() throws {
        let creamy = printed("Паста з вершками", kcal: 650, protein: 60, details: "паста, вершки, пармезан")
        let sauce = printed("Курка в соусі", kcal: 650, protein: 60, details: "курка, соус, рис")
        let plain = printed("Курка з рисом", kcal: 560, protein: 30, price: 300, details: "курка, рис, олія")
        let nameOnly = printed("Фірмова страва", kcal: 650, protein: 60, details: nil)
        let menu = [creamy, sauce, plain, nameOnly]

        let careful = ranker.advise(menu, for: request { $0.preferences.isLactoseIntolerant = true })
        #expect(careful.recommendation?.dish == plain, "The others bring more protein, and nobody can tell what is in them")
        #expect(careful.recommendation?.notices == [.dairyNotListed], "A list without dairy is no proof")
        #expect(careful.setAside == [.init(dish: creamy, reason: .containsDairy(["вершками", "вершки", "пармезан"]))])
        let uncertain = ([careful.fallback].compactMap { $0 } + careful.alternatives).filter { !$0.isClearlySuitable }
        #expect(Set(uncertain.map(\.dish.name)) == ["Курка в соусі", "Фірмова страва"])
        #expect(uncertain.contains { $0.notices == [.mayContainDairy(["соусі", "соус"])] })
        #expect(uncertain.contains { $0.notices == [.dairyUnknown] })

        // Nobody asked: nothing is flagged and nothing is hidden.
        let relaxed = ranker.advise(menu, for: request())
        #expect(relaxed.setAside.isEmpty && relaxed.recommendation?.notices == [])
    }

    @Test func lactoseFreeSuitsAnIntoleranceAndNotAnAllergy() {
        let lactoseFree = printed("Омлет з безлактозним сиром", kcal: 600, protein: 40, details: "яйця, безлактозний сир")
        let vegan = printed("Веганський боул", kcal: 600, protein: 20, details: "рис, тофу")
        let listed = printed("Курка з рисом", kcal: 600, protein: 45, details: "курка, рис")
        let intolerance = ranker.advise([lactoseFree, vegan, listed], for: request { $0.preferences.isLactoseIntolerant = true })
        #expect(intolerance.setAside.isEmpty)
        let allergy = ranker.advise([lactoseFree, vegan, listed], for: request { $0.preferences.hasMilkAllergy = true })
        #expect(allergy.setAside.map(\.dish) == [lactoseFree])
        #expect(allergy.recommendation?.dish == vegan, "Only the vegan dish says that there is no dairy")
        #expect(allergy.recommendation?.notices == [.statedDairyFree])
        #expect(allergy.fallback?.isClearlySuitable == false && allergy.fallback?.notices == [.dairyNotListed])
    }

    /// Written as something to avoid, "молочне" gets the care of an allergy and "лактоза" that of an intolerance.
    @Test func dairyAmongTheExclusions() {
        let sauce = printed("Курка в соусі", kcal: 600, protein: 60, details: "курка, соус, рис")
        let lactoseFree = printed("Тост", kcal: 600, protein: 30, details: "хліб, безлактозний сир")
        let creamy = printed("Паста", kcal: 600, protein: 40, details: "паста, вершки")
        func advice(_ exclusion: String) -> OrderAdvice {
            ranker.advise([sauce, lactoseFree, creamy], for: request { $0.preferences.exclusions = [exclusion] })
        }
        #expect(advice("молочне").setAside.map(\.dish) == [lactoseFree, creamy])
        #expect(advice("молочне").recommendation?.notices == [.mayContainDairy(["соусі", "соус"])])
        #expect(advice("лактоза").setAside == [.init(dish: creamy, reason: .containsDairy(["вершки"]))])
        #expect(advice("лактоза").recommendation?.dish == lactoseFree, "The sauce is uncertain, the cheese is not")
    }

    @Test func dairyOfTheUsualRecipeIsMentioned() throws {
        let borscht = DishFixture.dish("Борщ", grams: 350)
        let advice = ranker.advise([borscht], for: request { $0.preferences.isLactoseIntolerant = true })
        #expect(advice.recommendation?.isClearlySuitable == false)
        #expect(advice.recommendation?.notices == [.mayContainDairy(["sour_cream"])])
    }

    // MARK: Exclusions

    @Test(arguments: [
        ("риба", "Лосось на грилі", "лосось, рис", true), ("без риби", "Лосось на грилі", "лосось, рис", true),
        ("fish", "Сібас", "сібас, лимон", true), ("лосось", "Сібас", "сібас, лимон", false),
        ("свинина", "Паста карбонара", "паста, бекон, вершки", true), ("м'ясо", "Качка", "качка, рис, яблуко", true),
        ("м'ясо", "Лосось", "лосось, рис", false), ("птиця", "Стейк", "яловичина, картопля", false),
        ("цибуля", "Курка", "курка, рис, цибуля", true), ("цибуля", "Курка без цибулі", "курка, рис", false),
        ("кінза", "Курка", "курка, рис, кінза", true), ("гриби", "Гречка з печерицями", "гречка, печериці", true),
        ("глютен", "Бургер", "курка, томати", true), ("сир", "Борщ", "буряк, картопля", false),
        ("морепродукти", "Паста з креветками", "паста, креветки", true), ("молочне", "Курка", "курка, рис, сметана", true),
        ("gluten", "Chicken with rice", "chicken, rice", false),
        ("молочне", "Тост", "хліб, веганський сир", false), ("jajka", "Kanapka", "chleb, majonez wegański", false),
        ("jajka", "Kanapka", "chleb, majonez", true), ("горіхи", "Салат", "томати, фундук, мигдаль", true),
    ])
    func excludedFoodIsSetAside(exclusion: String, name: String, details: String, isExcluded: Bool) {
        let dish = printed(name, kcal: 600, protein: 40, details: details)
        let advice = ranker.advise([dish], for: request { $0.preferences.exclusions = ["  ", exclusion] })
        #expect(advice.setAside == (isExcluded ? [.init(dish: dish, reason: .excluded(exclusion))] : []))
        #expect((advice.recommendation == nil) == isExcluded)
    }

    @Test func aVagueMenuIsNotTakenForAPromise() {
        let vague = printed("Рибна юшка", kcal: 500, protein: 40, details: "риба, картопля"), clear = printed("Курка", kcal: 500, protein: 20)
        let advice = ranker.advise([vague, clear], for: request { $0.preferences.exclusions = ["лосось"] })
        #expect(advice.recommendation?.dish == clear)
        #expect(advice.fallback?.notices == [.mayContain("лосось")])
    }

    // MARK: Order

    @Test func priorityDecidesBetweenDishesThatFit() {
        let protein = printed("Стейк", kcal: 700, protein: 39, price: 420), cheap = printed("Гречка", kcal: 520, protein: 15, price: 95)
        let exact = printed("Рис з овочами", kcal: 560, protein: 24, price: 180)
        func best(_ priority: DietPreferences.Priority) -> String? {
            ranker.advise([protein, cheap, exact], for: request { $0.preferences.priority = priority }).recommendation?.dish.name
        }
        #expect(best(.protein) == "Стейк" && best(.price) == "Гречка")
        let outside = printed("Салат", kcal: 380, protein: 39, price: 50)
        #expect(ranker.advise([outside, exact], for: request { $0.preferences.priority = .calories }).recommendation?.dish == exact)
        #expect(ranker.advise([outside, exact], for: request { $0.preferences.priority = .price }).recommendation?.dish == exact,
                "The size of the meal comes before its price")
    }

    @Test func tiesAreBrokenByCertaintyAndThenPrice() {
        let request = request { $0.energyInterval = 100...2000; $0.proteinGoal = 10 }
        let estimated = DishFixture.dish("Рис з куркою", "рис, курка, соус", grams: 350, price: 150)
        let known = printed("Курка з рисом", kcal: 600, protein: 40, price: 200)
        #expect(ranker.advise([estimated, known], for: request).recommendation?.dish == known)
        let cheaper = printed("Інша курка", kcal: 800, protein: 60, price: 190)
        #expect(ranker.advise([known, cheaper], for: request).recommendation?.dish == cheaper)
    }

    @Test func moreOfALimitedNutrientIsNeverRewarded() {
        let lean = printed("Рис", kcal: 600, protein: 10, fat: 5), rich = printed("Стейк", kcal: 600, protein: 90, fat: 50)
        let limited = request(protein: nil) { $0.targets[.protein] = GoalTarget(.atMost, 60) }
        #expect(ranker.advise([lean, rich], for: limited).recommendation?.dish == lean)
        let fat = request(protein: nil) { $0.targets[.fat] = GoalTarget(.about, 70); $0.preferences.priority = .calories }
        let advice = ranker.advise([rich, lean], for: fat)
        #expect(advice.recommendation?.dish == lean)
        #expect(advice.why.contains { $0.dimension == .fat && $0.value == 5 && $0.other == 50 && $0.isAdvantage })
    }

    @Test func theTradeOffIsExplainedWithNumbersAndComponents() throws {
        let chicken = DishFixture.dish("Рис з куркою", "рис, курка", grams: 400, price: 239)
        let rice = DishFixture.dish("Рис з овочами", "рис, морква, томати", grams: 400, price: 95)
        let bySize = ranker.advise([rice, chicken], for: request())
        #expect(bySize.why.first?.dimension == .energy, "The rice alone is less than a regular meal")
        #expect(bySize.fallback?.energyGap?.isNegative == true && bySize.recommendation?.energyGap == 0)

        let advice = ranker.advise([rice, chicken], for: request { $0.energyInterval = 300...900 })
        #expect(advice.recommendation?.dish == chicken && advice.fallback?.dish == rice)
        let deciding = try #require(advice.why.first)
        #expect(deciding.dimension == .protein && deciding.isAdvantage && deciding.value > deciding.other)
        #expect(deciding.source?.food.name == "Курка")
        let price = try #require(advice.why.first { $0.dimension == .price })
        #expect(price.value == 239 && price.other == 95 && !price.isAdvantage)
    }

    @Test func tinyDifferencesAreNoReasons() {
        let a = printed("Курка", kcal: 600, protein: 30, price: 200), b = printed("Індичка", kcal: 600, protein: 32, price: 260)
        let advice = ranker.advise([a, b], for: request())
        #expect(advice.recommendation?.dish == a)
        #expect(advice.why.map(\.dimension) == [.price], "2 g of protein are within the error of any menu")
    }

    @Test func fallbackIsAnotherDishAndNotAnotherSize() {
        let small = printed("Скляна курка", kcal: 550, protein: 38, price: 199), large = printed("Скляна курка", kcal: 750, protein: 52, price: 259)
        let other = printed("Рис", kcal: 520, protein: 12, price: 250)
        let advice = ranker.advise([small, large, other], for: request())
        #expect(advice.recommendation?.dish.name == "Скляна курка" && advice.fallback?.dish == other)
        #expect(advice.outranked.map(\.dish.dish).contains(other), "Even when something beats it on every point")
    }

    @Test func aStartingPriceProvesNothing() {
        let starting = printed("Боул", kcal: 600, protein: 40, price: nil) { $0.price = MenuPrice(150, .uah, isMinimum: true) }
        let fixed = printed("Курка", kcal: 600, protein: 40, price: 160)
        #expect(ranker.advise([starting, fixed], for: request()).outranked.isEmpty)
        let perWeight = printed("Стейк", kcal: 600, protein: 40, price: nil) {
            $0.price = MenuPrice(95, .uah, per: .per100g)
            $0.portion = MenuPortion([300], .gram)
        }
        let advice = ranker.advise([perWeight, fixed], for: request())
        #expect(advice.recommendation?.dish == fixed)
        #expect(advice.why.first { $0.dimension == .price }?.other == 285)
    }

    // MARK: Without goals

    @Test func withoutTargetsTheMenuItselfGivesTheSizes() {
        let menu = [900, 300, 550, 420, 1200, 700].map { printed("Страва \($0)", kcal: Rational($0), protein: 30) }
        let advice = ranker.advise(menu, for: request(kcal: nil, protein: nil))
        #expect(advice.energyInterval == nil && advice.proteinGoal == nil)
        #expect(advice.recommendation?.energyGap == nil && advice.recommendation?.shareOfDay == nil)
        #expect(advice.sizeOptions.map(\.size) == [.light, .regular, .filling])
        let energies = advice.sizeOptions.compactMap { $0.dish.estimate.range(of: .energy)?.usual }
        #expect(energies.count == 3 && energies[0] <= 420 && energies[1] >= 550 && energies[1] <= 700 && energies[2] >= 900)
    }

    /// The buttons and words like "дуже голодний" work without a daily goal too.
    @Test func withoutTargetsAChosenSizeStillCounts() throws {
        let menu = [900, 300, 550, 420, 1200, 700].map { printed("Страва \($0)", kcal: Rational($0), protein: 30) }
        func best(_ change: @escaping (inout OrderRequest) -> Void) throws -> Rational {
            let advice = ranker.advise(menu, for: request(kcal: nil, protein: nil, change))
            return try #require(advice.recommendation?.estimate.range(of: .energy)?.usual)
        }
        #expect(try best { $0.size = .light } <= 420)
        #expect(try best { $0.size = .filling } >= 900)
        #expect(try best { $0.size = .regular } == 550 || best { $0.size = .regular } == 700)
        #expect(try best { $0.hoursToNextMeal = 6 } == 700)
        #expect(try best { $0.hoursToNextMeal = 2 } == 550)
        // What cannot be ordered says nothing about this menu.
        var gone = menu
        for index in gone.indices where [900, 1200].contains(gone[index].nutrition?.facts.first?.value) { gone[index].availability = .soldOut }
        #expect(ranker.advise(gone, for: request(kcal: nil, protein: nil) { $0.size = .filling }).energyInterval == 550...700)
    }

    @Test func withATargetTheSizesAreSharesOfTheDay() {
        let menu = [printed("Салат", kcal: 400, protein: 20), printed("Курка", kcal: 600, protein: 40), printed("Бургер", kcal: 950, protein: 45)]
        let advice = ranker.advise(menu, for: request(eaten: eaten(kcal: 400)))
        #expect(advice.sizeOptions.map(\.dish.dish.name) == ["Салат", "Курка", "Бургер"])
        #expect(advice.recommendation?.shareOfDay == Rational(600, 2000) && advice.recommendation?.shareOfRemaining == Rational(600, 1600))
        #expect(ranker.advise(menu, for: request { $0.size = .light }).sizeOptions.isEmpty, "Already chosen")
    }

    @Test func projectionStaysApartFromIntake() throws {
        let intake = eaten(kcal: 800, protein: 50)
        let advice = ranker.advise([printed("Курка", kcal: 600, protein: 40)], for: request(eaten: intake))
        let projection = try #require(advice.recommendation?.projection)
        #expect(projection.eaten == intake)
        #expect(projection.withDish[.energy].known == 1400 && projection.withDish[.protein].known == 90)
        #expect(projection.withDish[.fat].coverage == .partial, "The menu did not print fat")
    }

    // MARK: Properties

    /// Recomputes the rule from the published numbers instead of trusting the ranking.
    private func isAtLeastAsGood(_ a: RankedDish, _ b: RankedDish) -> Bool {
        func price(_ dish: RankedDish) -> Rational? { dish.dish.price?.amount }
        guard let gapA = a.energyGap?.magnitude, let gapB = b.energyGap?.magnitude, let shortA = a.proteinShortfall,
              let shortB = b.proteinShortfall, let priceA = price(a), let priceB = price(b),
              let spreadA = a.estimate.range(of: .energy)?.spread, let spreadB = b.estimate.range(of: .energy)?.spread else { return false }
        return (a.isClearlySuitable || !b.isClearlySuitable) && gapA <= gapB && shortA <= shortB && priceA <= priceB && spreadA <= spreadB
    }

    @Test(arguments: 0..<120)
    func onlyOutrankedDishesLeaveTheShortlist(seed: Int) throws {
        var random = SeededRandom(UInt64(seed))
        let details = ["курка, рис", "курка, рис, соус", nil, "курка, вершки"]
        var menu = (0..<Int.random(in: 1...14, using: &random)).map { index in
            printed("Страва \(index)", kcal: Rational(Int.random(in: 4...24, using: &random) * 50),
                    protein: Int.random(in: 0...5, using: &random) == 0 ? nil : Rational(Int.random(in: 1...12, using: &random) * 5),
                    price: Int.random(in: 0...7, using: &random) == 0 ? nil : Rational(Int.random(in: 4...20, using: &random) * 20),
                    details: details[Int.random(in: 0..<4, using: &random)]) {
                if Int.random(in: 0...6, using: &random) == 0 { $0.availability = .soldOut }
            }
        }
        menu += [DishFixture.dish("Рис з куркою", "рис, курка, соус", grams: 300, price: 180), DishFixture.dish("Торт", grams: 100)]
        let request = request(eaten: eaten(kcal: Rational(Int.random(in: 0...25, using: &random) * 100))) {
            $0.preferences.isLactoseIntolerant = Bool.random(using: &random)
            $0.preferences.priority = DietPreferences.Priority.allCases[Int.random(in: 0..<3, using: &random)]
        }
        let advice = ranker.advise(menu, for: request)

        let outranked = advice.outranked.map(\.dish)
        let shortlist = ([advice.recommendation, advice.fallback].compactMap { $0 } + advice.alternatives).filter { dish in
            !outranked.contains { $0.id == dish.id }
        }
        // Every dish is accounted for exactly once.
        let all = shortlist.map(\.id) + outranked.map(\.id) + advice.unscored.map(\.dish.id) + advice.setAside.map(\.dish.id)
        #expect(all.count == menu.count && Set(all) == Set(menu.map(\.id)))
        for dish in shortlist {
            #expect(!(shortlist + outranked).contains { isAtLeastAsGood($0, dish) && !isAtLeastAsGood(dish, $0) }, "\(dish.dish.name)")
        }
        for item in advice.outranked {
            let better = try #require(shortlist.first { $0.id == item.by })
            #expect(isAtLeastAsGood(better, item.dish) && !isAtLeastAsGood(item.dish, better))
        }
        if let best = advice.recommendation {
            #expect(shortlist.contains { $0.id == best.id })
            #expect(best.dish.availability != .soldOut && best.dish.dairy.status != .explicit || !request.preferences.isLactoseIntolerant)
            #expect(best.isClearlySuitable || !shortlist.contains(where: \.isClearlySuitable))
        }
        // The order of the menu does not matter, and neither does a dish nobody can have.
        let gone = printed("Мрія", kcal: 650, protein: 60, price: 1) { $0.availability = .soldOut }
        let shuffled = ranker.advise((menu + [gone]).shuffled(using: &random), for: request)
        #expect(shuffled.recommendation == advice.recommendation && shuffled.fallback == advice.fallback)
        #expect(shuffled.alternatives == advice.alternatives && Set(shuffled.outranked) == Set(advice.outranked))
        #expect(shuffled.sizeOptions == advice.sizeOptions)
    }
}
