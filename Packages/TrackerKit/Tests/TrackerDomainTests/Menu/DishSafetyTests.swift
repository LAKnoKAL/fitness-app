import Foundation
import Testing
@testable import TrackerDomain

/// What a dish may hold for somebody who cannot or does not want to eat something. Being too careful costs a question.
/// Being too sure can make somebody ill.
@Suite struct DishSafetyTests {
    private let ranker = MenuRanker(estimator: DishFixture.estimator)

    private static func person(avoiding exclusions: String..., isIntolerant: Bool = false, hasAllergy: Bool = false) -> DietPreferences {
        var preferences = DietPreferences()
        preferences.exclusions = exclusions
        preferences.isLactoseIntolerant = isIntolerant
        preferences.hasMilkAllergy = hasAllergy
        return preferences
    }

    private func advice(_ details: String?, name: String = "Страва від шефа", _ preferences: DietPreferences) -> OrderAdvice {
        let dish = DishFixture.dish(name, details) { dish in
            dish.nutrition = MenuNutrition(facts: [LabelFact(.energy, 600, .kcal), LabelFact(.protein, 40, .g)])
        }
        return ranker.advise([dish], for: OrderRequest(preferences: preferences))
    }

    private func intolerance(_ details: String?, name: String = "Страва від шефа") -> OrderAdvice {
        advice(details, name: name, Self.person(isIntolerant: true))
    }

    // MARK: Dairy

    @Test(arguments: [
        "крем-чіз", "крем чіз", "крем-чізом", "бурата", "буррата", "буратою", "страчатела", "страчателла", "дор блю", "дор-блю", "дорблю",
        "пекоріно", "грана падано", "рикота", "рікота", "рокфор", "халлумі", "халумі", "сливки", "айран", "згущенка", "згущене молоко", "плавлений сирок",
        "раклет", "пломбір", "філа", "адигейський", "сулугуні", "камамбер", "горгонзола", "маскарпоне", "кефір", "крем-фреш", "голландський соус",
        "соус блю-чіз", "цацикі", "burrata", "stracciatella", "gorgonzola", "blue cheese", "crème fraîche", "ice-cream", "hollandaise", "tzatziki",
        "ricotta", "whey", "condensed milk", "oscypek", "serek", "śmietanka", "kefir",
    ])
    func dairyUnderAnyName(word: String) {
        #expect(DairyReader.read(name: "Страва", details: "рис, \(word), огірок").status == .explicit, "\(word)")
        let advice = intolerance("рис, \(word), огірок")
        #expect(advice.recommendation == nil && advice.setAside.count == 1, "\(word)")
    }

    @Test(arguments: ["Капрезе", "Хачапурі", "Салат з буратою", "Рол з крем-чізом", "Раф", "Мілкшейк", "Крем-брюле", "Паста Альфредо", "Чізстейк", "Панакота"])
    func dishesThatAreMadeWithDairy(name: String) {
        #expect(DairyReader.read(name: name, details: nil).status == .explicit, "\(name)")
    }

    @Test(arguments: ["бефстроганов", "жульєн", "крем-суп", "лазанья", "мусака"])
    func dishesThatOftenHoldDairy(word: String) {
        let status = DairyReader.read(name: "Страва", details: "курка, \(word), рис").status
        #expect(status == .possible || status == .explicit, "\(word)")
    }

    /// Every dairy food the estimator knows is dairy for the notice as well.
    @Test func theFoodTableAndTheNoticeAgree() {
        for row in DishFoods.rows where row.ingredient.tags.contains(.dairy) {
            for word in row.words.split(separator: ",").map({ $0.replacing("*", with: "") }) {
                #expect(DairyReader.read(name: "Страва", details: "рис, \(word), огірок").status != .notListed, "\(word)")
            }
        }
    }

    /// Menus save space with the numbers of the EU list. 7 is milk.
    @Test func numberedAllergens() {
        for text in ["курка, рис Алергени: 1, 3, 7", "курка, рис (алергени 7)", "chicken, rice. Allergens: 1,7", "kurczak, ryż Alergeny: 1, 3, 7"] {
            #expect(DairyReader.read(name: "Страва", details: text).status == .explicit, "\(text)")
            #expect(intolerance(text).recommendation == nil, "\(text)")
        }
        for text in ["курка, рис Алергени: 1, 3", "курка, рис, 7 шт", "курка, рис, подаємо о 7"] {
            #expect(DairyReader.read(name: "Страва", details: text).status != .explicit, "\(text)")
        }
        let gluten = advice("курка, рис Алергени: 1, 3", Self.person(avoiding: "глютен"))
        #expect(gluten.setAside.map(\.reason) == [.excluded("глютен")])
        #expect(advice("курка, рис Алергени: 5", Self.person(avoiding: "горіхи")).recommendation == nil)
    }

    @Test func tracesOfMilkAreACaution() {
        let traces = DairyReader.read(name: "Скляна курка", details: "курка, рис Може містити сліди молока")
        #expect(traces.status == .possible)
        #expect(DairyReader.read(name: "Chicken", details: "chicken, rice, may contain milk").status == .possible)
        #expect(DairyReader.read(name: "Скляна курка", details: "курка, рис Містить: молоко").status == .explicit)
    }

    /// "No dairy is listed" is said only when the app knows every word of the list.
    @Test func anUnknownIngredientIsNotCalledFreeOfDairy() {
        let known = intolerance("курка, рис, огірок"), unknown = intolerance("курка, рис, лабуда")
        #expect(known.recommendation?.isClearlySuitable == true && known.recommendation?.notices == [.dairyNotListed])
        #expect(unknown.recommendation?.isClearlySuitable == false && unknown.recommendation?.notices == [.unrecognized(["лабуда"])])
        let allergy = advice("курка, рис, лабуда", Self.person(hasAllergy: true))
        #expect(allergy.recommendation?.notices == [.unrecognized(["лабуда"])])
        // Nobody asked: nothing is said.
        #expect(advice("курка, рис, лабуда", DietPreferences()).recommendation?.notices == [])
    }

    /// The case of the report: a roll with cream cheese and a burrata salad came before a dish with a sauce.
    @Test func dairyDishesDoNotComeFirst() {
        let menu = [
            DishFixture.dish("Салат з буратою", "Томати, рукола, бурата, оливкова олія", grams: 300, price: 265),
            DishFixture.dish("Рол з лососем", "Рис, норі, лосось, крем-чіз, авокадо", grams: 250, price: 285),
            DishFixture.dish("Курка з рисом", "Курка, рис, соус", grams: 350, price: 215), DishFixture.dish("Сібас", "Сібас, лимон, зелень", grams: 350, price: 420),
        ]
        let advice = ranker.advise(menu, for: OrderRequest(preferences: Self.person(isIntolerant: true)))
        #expect(advice.recommendation?.dish.name == "Сібас" && advice.recommendation?.isClearlySuitable == true)
        #expect(advice.fallback?.dish.name == "Курка з рисом" && advice.fallback?.isClearlySuitable == false)
        #expect(advice.setAside.map(\.dish.name) == ["Салат з буратою", "Рол з лососем"])
    }

    // MARK: Exclusions

    @Test(arguments: [
        ("горіхи", "буряк, фета, фісташки"), ("горіхи", "курка, рис, фундук"), ("горіхи", "салат, груша, пекан"), ("горіхи", "десерт, макадамія"),
        ("горіхи", "буряк, кедрові горішки"), ("горіхи", "курка, соус сате, рис"), ("nuts", "beets, pistachios"), ("nuts", "chicken, satay sauce, rice"),
        ("морепродукти", "паста, лангустини, томати"), ("морепродукти", "рис, устриці"), ("морепродукти", "паста, вонголе, часник"),
        ("морепродукти", "рис, омар"), ("морепродукти", "паста, рапани"), ("морепродукти", "суп, крабові палички"), ("морепродукти", "рис, устричний соус"),
        ("риба", "рис, унагі, огірок"), ("риба", "суп, даші, локшина"), ("риба", "рис, хамачі"), ("риба", "рис, тобіко"), ("риба", "рис, рибний соус"),
        ("риба", "паста, сардина"), ("риба", "салат, анчоус"), ("риба", "рис, крабові палички"),
        ("свинина", "паста, гуанчале, яйце"), ("свинина", "паста, панчета"), ("свинина", "хліб, хамон"), ("свинина", "хліб, буженина"),
        ("свинина", "картопля, сало"), ("свинина", "свинячі ребра, соус барбекю"), ("свинина", "хліб, прошуто"), ("свинина", "паста, чоризо"),
        ("яйця", "безе, ягоди"), ("яйця", "суп, яєчна локшина"), ("яйця", "курка, айолі"), ("яйця", "курка, майонез"),
        ("глютен", "рис, соєвий соус"), ("глютен", "курка, панірування"), ("глютен", "суп, сейтан"), ("глютен", "салат, полба"),
        ("глютен", "перлова каша, гриби"), ("глютен", "фокача, томати"), ("глютен", "брускета, томати"), ("глютен", "тісто, картопля"),
        ("глютен", "курка, соус теріякі"), ("соя", "рис, едамаме"), ("соя", "суп, місо"), ("соя", "рис, темпе"), ("соя", "рис, тофу"),
        ("гриби", "паста, трюфель"), ("гриби", "суп, шиітаке"), ("гриби", "картопля, лисички"), ("гриби", "суп, ерінгі"),
        ("цибуля", "салат, шалот"), ("цибуля", "суп, порей"), ("сир", "паста, горгонзола"), ("м'ясо", "хліб, хамон"), ("курка", "крильця, соус"),
    ])
    func foodsOfTheNamedKindAreFound(exclusion: String, details: String) {
        let advice = advice(details, Self.person(avoiding: exclusion))
        #expect(advice.setAside.map(\.reason) == [.excluded(exclusion)], "\(details)")
    }

    /// Dishes whose usual recipe holds it, although nobody lists it.
    @Test(arguments: [
        ("яйця", "Паста карбонара", nil), ("риба", "Том ям", "гриби, лайм"), ("риба", "Салат Цезар", "курка, салат"), ("яйця", "Нагетси", "курка, соус"),
        ("глютен", "Курка", "курка, соус"), ("соя", "Курка", "курка, соус"), ("морепродукти", "Рис", "рис, кімчі"), ("горіхи", "Сніданок", "гранола, банан"),
    ] as [(String, String, String?)])
    func usualRecipesAreACaution(exclusion: String, name: String, details: String?) {
        let advice = advice(details, name: name, Self.person(avoiding: exclusion))
        let isAside = advice.setAside.contains { $0.reason == .excluded(exclusion) }
        #expect(isAside || advice.recommendation?.notices == [.mayContain(exclusion)], "\(name)")
    }

    @Test func anUnknownIngredientIsAskedAbout() {
        let advice = advice("курка, рис, лабуда", Self.person(avoiding: "горіхи", "риба"))
        #expect(advice.recommendation?.isClearlySuitable == false && advice.recommendation?.notices == [.unrecognized(["лабуда"])])
        // The menu says nothing at all.
        let silent = self.advice(nil, Self.person(avoiding: "горіхи"))
        #expect(silent.recommendation?.isClearlySuitable == false)
        let clear = self.advice("курка, рис, морква", Self.person(avoiding: "горіхи", "риба"))
        #expect(clear.recommendation?.isClearlySuitable == true && clear.recommendation?.notices == [])
    }

    /// "Без" rules out what it names and nothing else. It never makes a dish look safer than the menu says.
    @Test func withoutMeatIsNotWithoutDuck() throws {
        let borscht = try DishFixture.estimate("Борщ без м'яса", grams: 350)
        #expect(borscht.component("beef_sirloin_steak_broiled") == nil && borscht.component("beets_cooked") != nil)
        #expect(try DishFixture.estimate("Борщ", grams: 350).component("beef_sirloin_steak_broiled") != nil)

        func notices(_ name: String, _ exclusion: String) -> [OrderNotice]? {
            advice(nil, name: name, Self.person(avoiding: exclusion)).recommendation?.notices
        }
        #expect(notices("Борщ без м'яса", "м'ясо") == [])
        for name in ["Борщ", "Борщ без качки", "Плов без баранини"] { #expect(notices(name, "м'ясо") == [.mayContain("м'ясо")], "\(name)") }
        // What the name says is in it stays in it.
        #expect(notices("Борщ без м'яса з качкою", "м'ясо") == nil)
    }

    /// "Без сиру з куркою": the chicken is there.
    @Test(arguments: [
        ("Паста без сиру з куркою", "курка", true), ("Бургер без цибулі з беконом", "свинина", true), ("Салат без майонезу з тунцем", "риба", true),
        ("Рис без олії з овочами та креветками", "морепродукти", true), ("Паста без сиру та курки", "курка", false),
        ("Chicken without cheese in peanut sauce", "nuts", true),
    ])
    func whatFollowsWithoutIsThere(name: String, exclusion: String, isThere: Bool) {
        let advice = advice(nil, name: name, Self.person(avoiding: exclusion))
        #expect(advice.setAside.map(\.reason) == (isThere ? [.excluded(exclusion)] : []), "\(name)")
    }

    @Test(arguments: ["Паста без молока в сирному соусі", "Паста без сиру з вершками", "Тост без масла з моцарелою", "Паста без лактози з пармезаном"])
    func withoutMilkIsNotWithoutDairy(name: String) {
        #expect(advice(nil, name: name, Self.person(avoiding: "молочне")).recommendation == nil, "\(name)")
        #expect(advice(nil, name: name, Self.person(hasAllergy: true)).recommendation == nil, "\(name)")
    }

    @Test func aSpecificNutIsNotAnother() {
        #expect(advice("салат, фісташки", Self.person(avoiding: "мигдаль")).recommendation?.isClearlySuitable == true)
        #expect(advice("салат, горіхи", Self.person(avoiding: "мигдаль")).recommendation?.notices == [.mayContain("мигдаль")])
    }

    // MARK: Ordinary menus

    /// The careful rule must not make everything uncertain, or it would say nothing.
    @Test(arguments: [
        "Хрустка курка в солодко-гострому соусі, кунжут", "Куряче філе, рис басматі, соус теріякі, овочі вок", "Сібас, лимон, зелень, оливкова олія",
        "Буряк, капуста, картопля, яловичина, часник", "Томати чері, огірки, маслини каламата, червона цибуля, орегано", "Лосось, кіноа, шпинат, гранат, медово-гірчична заправка",
        "Гарбуз, імбир, гарбузове насіння", "Качина ніжка, батат, соус з лісових ягід", "Креветки, манго, кінза, лайм", "Телятина, картопля гратен, спаржа",
        "Індичка, булгур, запечений перець, петрушка", "Яловича котлета, булочка бріош, томати, айсберг, маринований огірок, соус барбекю",
        "Рис, норі, лосось, авокадо, ікра тобіко", "Мікс салату, груша, волоські горіхи, бальзамічна глазур", "Свинячі реберця, картопля по-домашньому, капуста",
        "Гречана локшина, курка, паростки сої, морква, соєвий соус", "Кускус, запечені овочі, хумус, м'ята", "Куряче стегно на грилі, кукурудза, халапеньйо, кінза",
        "Філе тріски, пюре з зеленого горошку, лимон", "Яйце пашот, тост з цільнозернового хліба, авокадо, лосось слабосолений", "Квасоля, томати, часник, свіжа зелень",
        "Капуста, морква, яблуко, журавлина", "Рис для суші, тунець, огірок, васабі, імбир", "Апельсин, грейпфрут, фенхель, оливкова олія", "Кальмар, рис, чорнило каракатиці",
        "Подається з картоплею фрі та кетчупом", "Подаємо з домашнім хлібом", "Курка, приготовлена на вугіллі, з овочами", "Соковита яловичина власного виробництва, рис",
        "Пелюстки мигдалю, вівсянка, лохина, чорниця, кленовий сироп", "Pan-seared salmon, asparagus, new potatoes, lemon", "Grilled chicken, brown rice, black beans, corn, salsa",
        "Kurczak, ziemniaki, surówka z marchewki, koperek", "Schab, kapusta zasmażana, ogórek kiszony",
    ])
    func ordinaryListsAreKnown(details: String) {
        #expect(DishReader.contents(name: "Страва", details: details).strangers.isEmpty, "\(details)")
    }

    /// S01 for a person with an intolerance: seven screenshots still end in clear advice.
    @Test func anOrdinaryMenuStillHasClearAdvice() throws {
        let card = MenuParser.parse(MenuSample.page(MenuSample.wide).screenshots(7))
        #expect(card.dishes.count == MenuSample.wide.count)
        for preferences in [Self.person(isIntolerant: true), Self.person(avoiding: "горіхи"), Self.person(avoiding: "горіхи", "свинина", isIntolerant: true)] {
            let request = OrderRequest(targets: [.energy: GoalTarget(.atMost, 2200), .protein: GoalTarget(.atLeast, 130)], preferences: preferences)
            let advice = MenuRanker().advise(card.dishes, for: request), best = try #require(advice.recommendation)
            #expect(best.isClearlySuitable, "\(best.dish.name) \(best.notices)")
            let others = [advice.fallback].compactMap(\.self) + advice.alternatives, clear = others.filter(\.isClearlySuitable)
            #expect(!clear.isEmpty)
        }
    }
}
