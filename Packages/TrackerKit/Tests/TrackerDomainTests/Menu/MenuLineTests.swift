import Foundation
import Testing
@testable import TrackerDomain

@Suite struct MenuLineTests {
    private func read(_ text: String) -> MenuLine {
        MenuLineReader.read(RecognizedLine(text: text, box: NormalizedRect(x: 0, y: 0, width: 1, height: 0.02)))
    }

    @Test(arguments: [
        ("239 ₴", 239, MenuCurrency.uah), ("239₴", 239, .uah), ("₴ 239", 239, .uah), ("₴239", 239, .uah),
        ("245 грн", 245, .uah), ("245 грн.", 245, .uah), ("UAH 245", 245, .uah), ("1 250 ₴", 1250, .uah),
        ("239,00 ₴", 239, .uah), ("29,90 zł", "29.9", .pln), ("PLN 29.90", "29.9", .pln), ("€ 12,50", "12.5", .eur),
        ("12,50 €", "12.5", .eur), ("$9.99", "9.99", .usd), ("£5.50", "5.5", .gbp), ("1,250 ₴", 1250, .uah),
        ("239 00 ₴", 239, .uah),
    ] as [(String, Rational, MenuCurrency)])
    func pricesInEveryNotation(text: String, amount: Rational, currency: MenuCurrency) {
        let line = read(text)
        #expect(line.prices.map(\.price) == [MenuPrice(amount, currency)], "\(text)")
        #expect(line.portions.isEmpty && line.text.isEmpty, "\(text)")
    }

    @Test(arguments: [
        ("350 г", [350], MeasureUnit.gram), ("350г", [350], .gram), ("350 гр.", [350], .gram), ("350/50 г", [350, 50], .gram),
        ("350/50/30г", [350, 50, 30], .gram), ("300 г / 50 г", [300, 50], .gram), ("1,2 кг", [1200], .gram),
        ("500 мл", [500], .milliliter), ("0,33 л", [330], .milliliter), ("350 g", [350], .gram), ("Вага: 350 г", [350], .gram),
        ("ok. 350 g", [350], .gram), ("(350 г)", [350], .gram), ("350 r", [350], .gram),
        ("2×75 г", [150], .gram), ("2 х 75 г", [150], .gram), ("3x50 g", [150], .gram),
    ] as [(String, [Rational], MeasureUnit)])
    func sizesInEveryNotation(text: String, parts: [Rational], unit: MeasureUnit) {
        let line = read(text)
        #expect(line.portions == [MenuPortion(parts, unit)], "\(text)")
        #expect(line.prices.isEmpty && line.text.isEmpty, "\(text)")
    }

    @Test func oneLineWithEverything() {
        let line = read("Скляна курка з рисом (350 г) — 239 ₴")
        #expect(line.text == "Скляна курка з рисом")
        #expect(line.portions == [MenuPortion([350], .gram)])
        #expect(line.prices.map(\.price) == [MenuPrice(239, .uah)])
        let attached = read("350 ₴239")
        #expect(attached.prices.map(\.price.amount) == [239])
        #expect(attached.portions.isEmpty, "350 has no unit, so it is not a weight")
        #expect(read("Піца 4 сири 30 см").text == "Піца 4 сири 30 см")
        #expect(read("Рол (гострий) 180 г").text == "Рол (гострий)")
    }

    @Test func startingPriceExtraAndPricePerAmount() {
        #expect(read("від 199 ₴").prices.map(\.price) == [MenuPrice(199, .uah, isMinimum: true)])
        #expect(read("od 29 zł").prices.map(\.price) == [MenuPrice(29, .pln, isMinimum: true)])
        let extra = read("Подвійна курка +60 ₴")
        #expect(extra.text == "Подвійна курка" && extra.prices.map(\.isExtra) == [true])
        #expect(extra.prices.map(\.price.amount) == [60])
        #expect(read("+ Соус теріякі 25 ₴").prices.map(\.isExtra) == [true])
        let byWeight = read("Шашлик 95 ₴ / 100 г")
        #expect(byWeight.prices.map(\.price) == [MenuPrice(95, .uah, per: Measure(100, .gram))])
        #expect(byWeight.portions.isEmpty, "100 g is what the price is for, not the size of the dish")
        #expect(read("420 грн/кг").prices.map(\.price) == [MenuPrice(420, .uah, per: Measure(1000, .gram))])
        #expect(read("-50 ₴").prices.isEmpty, "A discount is not a price")
    }

    @Test func ingredientWeightsAreNotTheDishWeight() {
        let line = read("Куряче філе 150 г, рис 200 г, соус")
        #expect(line.portions.isEmpty)
        #expect(line.text == "Куряче філе 150 г, рис 200 г, соус")
        #expect(read("Стейк 300 г з овочами").portions == [MenuPortion([300], .gram)])
    }

    @Test(arguments: [
        "Б 25 г, Ж 12 г, В 40 г", "Б: 25 Ж: 12 В: 40", "Б/Ж/В 25/12/40", "БЖВ: 25/12/40", "БЖУ 25/12/40",
        "Білки 25 г, жири 12 г, вуглеводи 40 г", "Protein 25 g, fat 12 g, carbs 40 g", "P 25 F 12 C 40",
        "Białko 25 g, tłuszcz 12 g, węglowodany 40 g", "B: 25 g T: 12 g W: 40 g", "25 г білка, 12 г жирів, 40 г вуглеводів",
        "БЖВ 25 г, 12 г, 40 г", "БЖВ на порцію: 25/12/40", "Б/Ж/В (на 1 порцію) 25/12/40",
    ])
    func macrosAreNeverWeights(text: String) {
        let line = read(text)
        #expect(line.facts.map(\.nutrient) == [.protein, .fat, .carbohydrate], "\(text)")
        #expect(line.facts.map(\.value) == [25, 12, 40], "\(text)")
        #expect(line.portions.isEmpty && line.prices.isEmpty && line.text.isEmpty, "\(text): \(line.text)")
    }

    @Test func energyAndItsBasis() {
        func energy(_ text: String) -> [LabelFact] { read(text).facts.filter { $0.nutrient == .energy } }
        #expect(energy("450 ккал").map(\.value) == [450])
        #expect(energy("Калорійність: 450 ккал").map(\.value) == [450])
        #expect(energy("Калорійність 450").map(\.value) == [450])
        #expect(energy("1884 кДж / 450 ккал").map(\.unit) == [.kJ, .kcal])
        let per100 = read("на 100 г: 210 ккал, Б 12 г, Ж 8 г, В 22 г")
        #expect(per100.nutritionBasis == .per100g && per100.portions.isEmpty)
        #expect(per100.facts.map(\.value) == [210, 12, 8, 22])
        for text in ["КБЖВ 450/25/12/40", "КБЖВ на 100 г: 450/25/12/40", "Ккал/Б/Ж/В: 450/25/12/40", "КБЖВ 450 ккал, 25 г, 12 г, 40 г"] {
            let coded = read(text)
            #expect(coded.facts.map(\.nutrient) == [.energy, .protein, .fat, .carbohydrate], "\(text)")
            #expect(coded.facts.map(\.value) == [450, 25, 12, 40] && coded.portions.isEmpty && coded.text.isEmpty, "\(text)")
        }
        #expect(read("Скляна курка КБЖВ 450/25/12/40").text == "Скляна курка", "The name in front of the numbers stays")
        #expect(read("КБЖВ страви шефа 450/25/12/40").facts.isEmpty, "Unknown words in between: nothing is assumed")
        let row = read("350 г • 450 ккал • 239 ₴")
        #expect(row.portions == [MenuPortion([350], .gram)] && row.facts.count == 1 && row.prices.count == 1)
    }

    @Test(arguments: [
        "Немає в наявності", "Закінчилось", "Закінчилося", "Недоступно", "Розпродано", "Sold out", "SOLD OUT", "Brak",
        "Unavailable", "Niedostępne", "Тимчасово недоступно", "Тимчасово немає", "Зараз немає", "Сьогодні немає", "Вже немає", "Немає на сьогодні",
        "Немає в меню сьогодні", "Продано", "Все продано", "Не доступно", "Скінчилось", "Стоп", "СТОП", "Доступно завтра", "Доступно з 17:00",
        "Скоро буде", "Буде завтра", "Знято з продажу", "Тимчасово знято", "Недоступно до завтра", "Back tomorrow", "Sold out today",
        "Нет в наличии", "Закончилось", "Wyprzedane na dziś",
    ])
    func soldOutMarks(text: String) {
        #expect(read(text).isSoldOut, "\(text)")
        #expect(read(text).text.isEmpty, "\(text)")
    }

    @Test func soldOutNeedsTheRightWords() {
        #expect(read("Борщ — немає в наявності").isSoldOut)
        #expect(read("Борщ — немає в наявності").text == "Борщ")
        for text in ["Сібас (тимчасово немає)", "Сібас - немає", "Сібас (продано)"] {
            #expect(read(text).isSoldOut && read(text).text == "Сібас", "\(text)")
        }
        for text in ["Є в наявності", "В наявності", "Розпродаж", "Закінчується", "Доставка недоступна", "Суп дня", "Стейк на вечерю", "Продано 120 разів"] {
            #expect(!read(text).isSoldOut, "\(text)")
        }
    }

    @Test(arguments: [
        "Додати", "+", "Додати за 239 ₴", "До кошика", "Переглянути кошик 478 ₴", "Доставка 29 ₴",
        "Безкоштовна доставка від 300 ₴", "4.8 (500+)", "★ 4,8", "96% (500+)", "25-35 хв", "20–30 min", "12:45",
        "10:00 - 22:00", "-20%", "Знижка 20% на все меню", "Мінімальне замовлення 150 ₴", "Хіт продажів", "Новинка",
        "View basket", "Dodaj do koszyka", "Dostawa 9,99 zł", "Разом 478 ₴", "1,2 км",
    ])
    func appChromeIsNotFood(text: String) {
        #expect(read(text).role == .interface, "\(text)")
    }

    /// Words of the shop inside the name of a dish leave it a dish.
    @Test(arguments: ["Скляна курка зі знижкою", "Комбо з безкоштовним напоєм", "Бонус-сет", "Бургер + картопля зі знижкою 20%"])
    func offersAreStillDishes(text: String) { #expect(read(text).role == .content && !read(text).text.isEmpty, "\(text)") }

    @Test func ordinaryDishLinesAreContent() {
        for text in ["Додати сир +25 ₴", "Борщ український", "Скляна курка", "Риба по-грецьки", "Млинці з маком", "239 ₴", "₴"] {
            #expect(read(text).role == .content, "\(text)")
        }
        #expect(read("Оберіть соус").role == .optionsHeading)
        #expect(read("Салати").isCategory && !read("Салат з тунцем").isCategory)
    }

    @Test func halvesOfAValueStayLoose() {
        if case .numbers(let numbers, false, false)? = read("350/50").loosePart { #expect(numbers == [350, 50]) } else {
            Issue.record("350/50 without a unit is undecided")
        }
        if case .currency(.uah)? = read("₴").loosePart {} else { Issue.record("₴ alone") }
        if case .size(.gram, 1)? = read("г").loosePart {} else { Issue.record("г alone") }
        if case .numbers(let numbers, true, false)? = read("від 199").loosePart { #expect(numbers == [199]) } else {
            Issue.record("від 199 without a unit is undecided")
        }
        #expect(read("239").prices.isEmpty && read("239").portions.isEmpty)
    }
}
