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

    private func answer(_ text: String) -> OrderAnswer? { OrderAnswer(text, about: session(), now: now, calendar: kyiv) }

    private func chosen(
        _ name: String, eaten: Rational = 1, kept: Rational = 0, isEaten: Bool = false, for slot: MealSlot? = nil
    ) -> OrderAnswer {
        let ids = session().dishes.filter { $0.name == name }.map(\.id)
        return .choose(.init(name: name, ids: ids, eaten: eaten, kept: kept, isEaten: isEaten, keptFor: slot))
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

    /// Something that is not on this menu must not remove the dish that is.
    @Test func aRefusalOfSomethingElseChangesNothing() { #expect(answer("піци немає") == nil) }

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
        #expect(OrderAnswer.read("юшку з'їв, яблуко теж", about: session(), now: now, calendar: kyiv).count < 2)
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
