import Foundation
import Testing
@testable import TrackerDomain

@Suite struct OrderAnswerTests {
    private let now = at("2026-12-21", "13:10")

    private func session() -> OrderSession {
        var session = OrderSession(id: StableID.make("answers", "1"))
        session.add(MenuSample.page().screenshots(3))
        return session
    }

    /// The only answer in a message, or `nil`.
    private func answer(_ text: String) -> OrderAnswer? {
        let all = answers(text)
        return all.count == 1 ? all[0] : nil
    }

    private func answers(_ text: String) -> [OrderAnswer] { OrderAnswer.read(text, about: session(), now: now, calendar: kyiv) }

    private func chosen(
        _ name: String, eaten: Rational = 1, kept: Rational = 0, count: Rational = 1, without: [String] = [], isEaten: Bool = false,
        at slot: MealSlot? = nil, for keptFor: MealSlot? = nil, on keptOn: LocalDate? = nil, notCounted: [String] = []
    ) -> OrderAnswer {
        var choice = OrderAnswer.DishChoice(name: name, ids: session().dishes.filter { $0.name == name }.map(\.id))
        (choice.eaten, choice.kept, choice.count, choice.without, choice.isEaten) = (eaten, kept, count, without, isEaten)
        (choice.slot, choice.keptFor, choice.keptOn, choice.notCounted) = (slot, keptFor, keptOn, notCounted)
        return .choose(choice)
    }

    /// S02
    @Test func refusedAndCountedDishes() {
        #expect(answer("Подвійну курку відмовили") == .decline("Подвійна курка з рисом"))
        #expect(answer("Порахуй тільки скляну курку всю порцію") == chosen("Скляна курка", isEaten: true))
        #expect(answer("беру скляну курку") == chosen("Скляна курка"))
    }

    @Test(arguments: ["Цього вже немає", "не хочу", "закінчилась", "it's sold out", "nie ma tego"])
    func aRefusalWithoutANameMeansTheOfferedDish(_ text: String) {
        #expect(answer(text) == .decline(nil))
    }

    /// However the kitchen says it, a dish that is gone is never the one that gets logged.
    @Test(arguments: [
        "Подвійної курки не буде", "без подвійної курки", "подвійну курку сказали що немає", "подвійну курку не привезли", "подвійну курку не готують",
        "подвійної курки вже нема", "подвійна курка скінчилась", "кажуть, подвійної курки немає", "подвійну курку відмовили", "не беру подвійну курку",
        "подвійну курку кажуть, що вже немає", "подвійної курки, на жаль, не буде", "не подвійну курку", "не рахуй подвійну курку",
    ])
    func aDishThatIsGone(_ text: String) { #expect(answers(text) == [.decline("Подвійна курка з рисом")], "\(text)") }

    @Test(arguments: [
        "no double chicken", "double chicken is out", "they are out of double chicken", "they ran out of double chicken", "they don't have double chicken",
        "there will be no double chicken", "without double chicken", "double chicken is gone", "nie ma double chicken",
    ])
    func aDishThatIsGoneInEnglish(_ text: String) {
        #expect(OrderAnswer.read(text, about: Self.english, now: now, calendar: kyiv) == [.decline("Double chicken")], "\(text)")
    }

    private static let english: OrderSession = {
        var session = OrderSession(id: StableID.make("answers", "2"))
        session.add([
            MenuDish(name: "Double chicken", details: "chicken, sauce"), MenuDish(name: "Grilled chicken bowl", details: "chicken, rice, avocado"),
            MenuDish(name: "Tomato soup", details: "tomatoes, cream"), MenuDish(name: "Rice", details: "rice"),
        ])
        return session
    }()

    // MARK: A dish without one of its parts

    @Test(arguments: [
        ("беру подвійну курку без рису", ["без рису"], false), ("порахуй подвійну курку, але без рису", ["без рису"], true),
        ("подвійну курку без рису і соусу", ["без рису", "без соусу"], false), ("порахуй подвійну курку крім рису", ["без рису"], true),
        ("подвійну курку без рису і без соусу", ["без рису", "без соусу"], false), ("з'їв подвійну курку без соєвого соусу", ["без соєвого соусу"], true),
        ("без рису подвійну курку", ["без рису"], false),
    ])
    func withoutAPartOfTheDish(_ text: String, _ without: [String], _ isEaten: Bool) {
        #expect(answers(text) == [chosen("Подвійна курка з рисом", without: without, isEaten: isEaten)], "\(text)")
    }

    @Test func withoutBelongsToTheDishBeforeIt() {
        #expect(answers("подвійну курку без рису і юшку") == [chosen("Подвійна курка з рисом", without: ["без рису"]), chosen("Юшка рибна")])
        #expect(answers("з'їв подвійну курку без рису на обід") == [chosen("Подвійна курка з рисом", without: ["без рису"], isEaten: true, at: .lunch)])
        // The menu has a rice dish too. Nobody turned it down.
        #expect(answers("скляну курку, без рису") == [chosen("Скляна курка", without: ["без рису"])])
        // Once a dish is chosen its review takes the rice out, and with nothing chosen it is a wish for the whole menu.
        #expect(answers("без рису").isEmpty)
    }

    @Test func withoutInEnglish() {
        let found = OrderAnswer.read("grilled chicken bowl without rice", about: Self.english, now: now, calendar: kyiv)
        guard case .choose(let choice)? = found.first else { return #expect(Bool(false), "\(found)") }
        #expect(found.count == 1 && choice.name == "Grilled chicken bowl" && choice.without == ["without rice"])
        let noRice = OrderAnswer.read("grilled chicken bowl, no rice", about: Self.english, now: now, calendar: kyiv)
        #expect(noRice == found)
    }

    /// "Без цибулі" may also be the name on the menu.
    @Test func withoutInTheNameOfADish() {
        var session = OrderSession()
        session.add([MenuDish(name: "Бургер без цибулі", details: "булочка, котлета"), MenuDish(name: "Рис", details: "рис")])
        let found = OrderAnswer.read("беру бургер без цибулі", about: session, now: now, calendar: kyiv)
        guard case .choose(let choice)? = found.first else { return #expect(Bool(false), "\(found)") }
        #expect(choice.name == "Бургер без цибулі" && choice.without.isEmpty)
    }

    // MARK: Several dishes, several portions

    @Test func twoDishesJoinedByAnd() {
        #expect(answers("беру скляну курку і рис") == [chosen("Скляна курка"), chosen("Рис з овочами")])
        #expect(answers("візьму скляну курку та лимонад") == [chosen("Скляна курка"), chosen("Лимонад")])
        #expect(answers("з'їв скляну курку і рис з овочами") == [chosen("Скляна курка", isEaten: true), chosen("Рис з овочами", isEaten: true)])
        #expect(answers("порахуй половину сібаса і всю юшку")
            == [chosen("Сібас на грилі", eaten: Rational(1, 2), isEaten: true), chosen("Юшка рибна", isEaten: true)])
        #expect(answers("порахуй скляну курку, рис") == [chosen("Скляна курка", isEaten: true), chosen("Рис з овочами", isEaten: true)])
        // A name with "та" in it stays one name.
        #expect(answers("з'їв салат з куркою та авокадо") == [chosen("Салат з куркою та авокадо", isEaten: true)])
        let found = OrderAnswer.read("I'll take the soup and the rice", about: Self.english, now: now, calendar: kyiv)
        #expect(found.compactMap { answer -> String? in if case .choose(let choice) = answer { choice.name } else { nil } } == ["Tomato soup", "Rice"])
    }

    @Test(arguments: ["дві скляні курки", "2 скляні курки", "скляну курку x2", "дві порції скляної курки", "скляну курку двічі"])
    func severalPortions(_ text: String) { #expect(answers(text) == [chosen("Скляна курка", count: 2)], "\(text)") }

    @Test func countsWithVerbs() {
        #expect(answers("з'їв 2 юшки") == [chosen("Юшка рибна", count: 2, isEaten: true)])
        #expect(answers("одну скляну курку") == [chosen("Скляна курка")])
        #expect(answers("250 г скляної курки").isEmpty, "Weighed food is not a dish somebody serves")
    }

    /// Pieces of a dish that is served as several are not several portions, and a number may belong to the name.
    @Test func piecesAreNotPortions() {
        var session = OrderSession()
        session.add([MenuDish(name: "Вареники з картоплею"), MenuDish(name: "Піца 4 сири"), MenuDish(name: "Смузі банановий")])
        func count(_ text: String) -> Rational? {
            guard case .choose(let choice)? = OrderAnswer.read(text, about: session, now: now, calendar: kyiv).first else { return nil }
            return choice.count
        }
        #expect(count("з'їв 5 вареників") == 1 && count("дві порції вареників") == 2)
        #expect(count("беру піцу 4 сири") == 1 && count("2 смузі") == 2)
    }

    @Test func theRestIsKept() {
        let half = Rational(1, 2)
        #expect(answers("з'їв половину скляної курки, решту завтра")
            == [chosen("Скляна курка", eaten: half, kept: half, isEaten: true, on: day("2026-12-22"))])
        #expect(answers("з'їв третину скляної курки, решту на вечерю")
            == [chosen("Скляна курка", eaten: Rational(1, 3), kept: Rational(2, 3), isEaten: true, for: .dinner)])
        #expect(answers("з'їв скляну курку, решту завтра") == [chosen("Скляна курка", isEaten: true)], "Nothing is left of a whole one")
        #expect(answers("з'їв половину скляної курки, решту викинув") == [chosen("Скляна курка", eaten: half, isEaten: true)])
        #expect(answers("порахуй скляну курку, половину") == [chosen("Скляна курка", eaten: half, isEaten: true)])
    }

    @Test func oneIsGoneAndAnotherIsTaken() {
        #expect(answers("скляну курку відмовили, давай сібас") == [.decline("Скляна курка"), chosen("Сібас на грилі")])
        #expect(answers("сібас закінчився, беру юшку") == [.decline("Сібас на грилі"), chosen("Юшка рибна")])
        #expect(answers("не сібас, а юшку") == [.decline("Сібас на грилі"), chosen("Юшка рибна")])
        #expect(answers("немає сібаса і юшки") == [.decline("Сібас на грилі"), .decline("Юшка рибна")])
        #expect(answers("сібаса і юшки немає") == [.decline("Сібас на грилі"), .decline("Юшка рибна")])
        #expect(answers("сібаса немає, юшки теж") == [.decline("Сібас на грилі"), .decline("Юшка рибна")])
        #expect(answers("піци немає, беру юшку") == [chosen("Юшка рибна")])
    }

    /// What is not on this menu is said, not swallowed.
    @Test func foodThatIsNotOnTheMenu() {
        #expect(answers("беру скляну курку і піцу") == [chosen("Скляна курка", notCounted: ["піцу"])])
        #expect(answers("юшку з'їв, яблуко теж") == [chosen("Юшка рибна", isEaten: true, notCounted: ["яблуко"])])
        #expect(answers("беру скляну курку, бо дуже голодний").first == chosen("Скляна курка"))
    }

    /// Something that is not on this menu must not remove the dish that is.
    @Test func aRefusalOfSomethingElseChangesNothing() { #expect(answer("піци немає") == nil) }

    /// A question orders nothing.
    @Test(arguments: ["скільки білка в скляній курці?", "чи є сібас?", "який суп легший, юшка?"])
    func questionsAreNoOrders(_ text: String) { #expect(answers(text).isEmpty) }

    /// "Порахуй як обід": the meal that is named belongs to the entry.
    @Test func theMealThatIsNamed() {
        #expect(answers("Порахуй як обід тільки скляну курку всю порцію") == [chosen("Скляна курка", isEaten: true, at: .lunch)])
        #expect(answers("скляну курку і рис на вечерю") == [chosen("Скляна курка", at: .dinner), chosen("Рис з овочами", at: .dinner)])
    }

    // MARK: Wishes for the whole menu

    @Test(arguments: [
        ("Підбери обід без риби", ["риби"]), ("щось без м'яса", ["м'яса"]), ("підбери вечерю без риби і горіхів", ["риби", "горіхів"]),
        ("не їм рибу", ["рибу"]), ("lunch without fish or nuts", ["fish", "nuts"]), ("без лактози", ["лактози"]),
        ("без подвійної курки", []), ("без черги", []), ("Підбери обід", []),
    ])
    func exclusions(_ text: String, _ expected: [String]) { #expect(OrderAnswer.exclusions(in: text) == expected) }

    @Test func partsOfOneOrder() {
        let half = chosen("Скляна курка", eaten: Rational(1, 2), kept: Rational(1, 2))
        #expect(answer("з'їм половину скляної курки, половину заберу") == half)
        #expect(answer("половину скляної курки забрала з собою") == half)
        #expect(answer("з'їв третину скляної курки") == chosen("Скляна курка", eaten: Rational(1, 3), isEaten: true))
    }

    /// S05: soup at lunch, the fish goes home for dinner.
    @Test func twoDishesInOneMessage() {
        let answers = OrderAnswer.read("юшку з'їв, сібас забрав на вечерю", about: session(), now: now, calendar: kyiv)
        #expect(answers == [chosen("Юшка рибна", isEaten: true), chosen("Сібас на грилі", eaten: 0, kept: 1, for: .dinner)])
    }

    @Test func appetiteInsideTheRequest() {
        let found = OrderAnswer.mentions(in: "Підбери обід, я дуже голодний, далі їм через 6 годин", about: session(), now: now, calendar: kyiv)
        #expect(found == [.size(.filling), .hoursToNextMeal(6)])
        #expect(OrderAnswer.mentions(in: "Підбери обід", about: session(), now: now, calendar: kyiv).isEmpty)
    }

    @Test(arguments: [
        ("хочу щось легке", OrderAnswer.size(.light)), ("дуже голодний", .size(.filling)), ("something filling", .size(.filling)),
        ("звичайний обід", .size(.regular)), ("наступна їжа через 6 годин", .hoursToNextMeal(6)), ("next meal in 3 hours", .hoursToNextMeal(3)),
        ("далі їм о 20:10", .hoursToNextMeal(7)), ("щось інше", .another),
    ])
    func appetiteAndTime(_ text: String, _ expected: OrderAnswer) { #expect(answer(text) == expected) }

    /// Food from somewhere else goes to the diary as usual, even with a menu on the screen.
    @Test(arguments: ["з'їв яблуко", "200 г курки", "скільки калорій лишилось?", "випив вітамін D", ""])
    func otherThingsAreNotAboutTheMenu(_ text: String) { #expect(answer(text) == nil) }
}

@Suite struct PastedTextTests {
    @Test func aCopiedMenuIsAMenu() {
        let menu = RecognizedImage(id: "text-1", text: """
            Скляна курка
            курка, рис, соус
            350 г 239 ₴
            Салат з куркою
            280 г 245 ₴
            Борщ український
            300 г 125 ₴
            """)
        #expect(PictureContent([menu]) == .menu)
        #expect(MenuParser.parse([menu]).dishes.map(\.name) == ["Скляна курка", "Салат з куркою", "Борщ український"])
    }

    @Test func aCopiedTableIsALabel() {
        let label = RecognizedImage(id: "text-1", text: "Nutrition per 100 g\nEnergy 375 kcal\nFat 5.8 g\nCarbohydrate 6.1 g\nProtein 72 g")
        #expect(PictureContent([label]) == .label)
    }

    @Test func aSentenceIsNeither() {
        #expect(PictureContent([RecognizedImage(id: "text-1", text: "200 г курки і рис 150 г")]) == .other)
    }
}
