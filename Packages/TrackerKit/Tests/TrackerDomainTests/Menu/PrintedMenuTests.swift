import Foundation
import Testing
@testable import TrackerDomain

/// Menus on paper: columns with a heading, dotted lines, two sizes in one line, and print that is only partly readable.
@Suite struct PrintedMenuTests {
    private func line(_ text: String, _ x: Double, _ row: Int, _ width: Double? = nil) -> RecognizedLine {
        RecognizedLine(text: text, box: NormalizedRect(
            x: x, y: 0.05 + Double(row) * 0.06, width: width ?? Double(text.count) * 0.014, height: 0.03
        ))
    }

    private func summary(_ dishes: [MenuDish]) -> [String] {
        dishes.map { dish in
            let size = dish.portion.map { $0.parts.map(\.canonicalText).joined(separator: "/") + ($0.unit == .gram ? " g" : " ml") }
            let price = dish.price.map { $0.amount.canonicalText + " " + $0.currency.rawValue }
            let unclear = dish.unclearNumbers.isEmpty ? nil : "? " + dish.unclearNumbers.map(\.canonicalText).joined(separator: " ")
            return [dish.name, size, price, unclear].compactMap(\.self).joined(separator: " | ")
        }
    }

    // MARK: Units above the column

    private let dishes = [("Борщ український", 350, 145), ("Плов з бараниною", 300, 189), ("Сібас на грилі", 350, 420), ("Вареники з картоплею", 250, 120)]

    @Test func unitsFromTheHeadingOfTheColumns() {
        var lines = [line("МЕНЮ", 0.4, 0), line("Страва", 0.08, 1), line("Вихід, г", 0.62, 1), line("Ціна, грн", 0.8, 1)]
        for (index, dish) in dishes.enumerated() {
            lines += [line(dish.0, 0.08, index + 2), line("\(dish.1)", 0.65, index + 2), line("\(dish.2)", 0.83, index + 2)]
        }
        let card = MenuParser.parse([RecognizedImage(id: "a", lines: lines)])
        #expect(summary(card.dishes) == dishes.map { "\($0.0) | \($0.1) g | \($0.2) UAH" })
        #expect(PictureContent([RecognizedImage(id: "a", lines: lines)]) == .menu)
    }

    @Test func aHeadingReadAsOneLineAndTwoNumbersReadTogether() {
        var lines = [line("Страва Вихід, г Ціна, грн", 0.08, 1, 0.84)]
        for (index, dish) in dishes.enumerated() { lines += [line(dish.0, 0.08, index + 2), line("\(dish.1) \(dish.2)", 0.65, index + 2, 0.25)] }
        #expect(summary(MenuParser.parse([RecognizedImage(id: "a", lines: lines)]).dishes) == dishes.map { "\($0.0) | \($0.1) g | \($0.2) UAH" })
    }

    // MARK: No unit anywhere

    @Test func aNumberAtTheEndOfMostRowsIsThePrice() {
        var lines = [line("Гарячі страви", 0.08, 0)]
        for (index, dish) in dishes.enumerated() { lines += [line(dish.0 + " .........", 0.08, index + 1), line("\(dish.2)", 0.85, index + 1)] }
        let picture = RecognizedImage(id: "a", lines: lines)
        #expect(summary(MenuParser.parse([picture]).dishes) == dishes.map { "\($0.0) | \($0.2) UAH" })
        #expect(PictureContent([picture]) == .menu)

        for pattern in ["%@ %d г %d", "%@ .......... %d г ....... %d"] {
            let text = dishes.map { dish in
                pattern.replacing("%@", with: dish.0).replacing("%d г", with: "\(dish.1) г").replacing("%d", with: "\(dish.2)")
            }.joined(separator: "\n")
            #expect(summary(MenuSample.text(text).dishes) == dishes.map { "\($0.0) | \($0.1) g | \($0.2) UAH" }, "\(text)")
        }
        // Without a unit the first number of a pair may be a weight. That is likely and still not known.
        let pairs = MenuSample.text(dishes.map { "\($0.0) \($0.1)/\($0.2)" }.joined(separator: "\n")).dishes
        #expect(summary(pairs) == dishes.map { "\($0.0) | \($0.2) UAH | ? \($0.1)" })
    }

    @Test func aBareNumberAmongProperPricesIsUnclear() {
        let card = MenuSample.text("Борщ український 350 г 145\nПлов 189 ₴\nРис 95 ₴\nСет 24\n300 г 420 ₴")
        #expect(summary(card.dishes) == ["Борщ український | 350 g | ? 145", "Плов | 189 UAH", "Рис | 95 UAH", "Сет 24 | 300 g | 420 UAH"])
    }

    /// The table of a label has bare numbers too.
    @Test func aNutritionTableWithoutUnitsIsNoMenu() {
        let label = RecognizedImage(id: "a", text: "Поживна цінність на 100 г\nЕнергія 375\nБілки 72\nЖири 12\nВуглеводи 15\nСіль 2")
        #expect(MenuParser.parse([label]).dishes.isEmpty)
        let list = RecognizedImage(id: "a", text: "Поверх 12\nКабінет 145\nКімната 230\nСектор 45")
        #expect(MenuParser.parse([list]).dishes.isEmpty, "Nothing in it is food")
    }

    // MARK: Two sizes

    @Test(arguments: [
        "Плов з яловичиною 200/300 г 130/180 грн", "Плов з яловичиною\n200/300 г\n130/180 грн", "Плов з яловичиною 200 г/300 г 130 грн/180 грн",
        "Плов з яловичиною 200 / 300 г 130 / 180 грн", "Плов з яловичиною\n200 г - 130 грн / 300 г - 180 грн",
        "Плов з яловичиною\nмала 200 г 130 грн\nвелика 300 г 180 грн", "Плов з яловичиною\nS 200 г 130 ₴\nL 300 г 180 ₴",
    ])
    func asManyPricesAsSizesAreSeveralDishes(text: String) {
        let card = MenuSample.text("Борщ\n300 г\n95 грн\n" + text + "\nРис\n150 г\n55 грн")
        #expect(summary(card.dishes) == [
            "Борщ | 300 g | 95 UAH", "Плов з яловичиною | 200 g | 130 UAH", "Плов з яловичиною | 300 g | 180 UAH", "Рис | 150 g | 55 UAH",
        ], "\(text)")
    }

    @Test func drinksAndPizzasInTwoSizes() {
        #expect(summary(MenuSample.text("Капучино 250 мл / 350 мл 65 / 80 грн\nЧай 300 мл 45 грн").dishes)
            == ["Капучино | 250 ml | 65 UAH", "Капучино | 350 ml | 80 UAH", "Чай | 300 ml | 45 UAH"])
        #expect(summary(MenuSample.text("Піца Маргарита\n30 см / 40 см\n450 г / 700 г\n185 грн / 245 грн\nПлов\n300 г\n189 грн").dishes)
            == ["Піца Маргарита | 450 g | 185 UAH", "Піца Маргарита | 700 g | 245 UAH", "Плов | 300 g | 189 UAH"])
    }

    /// "350/30 г" is a dish with its sauce, whatever the old price was.
    @Test func partsOfOneDishStayTogether() {
        #expect(summary(MenuSample.text("Сирники\n180/50 г\n165 грн\nБорщ\n350/30 г\n145 ₴ 169 ₴\nРис\n55 грн").dishes)
            == ["Сирники | 180/50 g | 165 UAH", "Борщ | 350/30 g | 145 UAH", "Рис | 55 UAH"])
        // One size and two prices do not fit together.
        let unclear = MenuSample.text("Плов 300 г 130/180 грн\nБорщ 300 г 95 грн").dishes
        #expect(summary(unclear) == ["Плов | 300 g | 180 UAH | ? 130", "Борщ | 300 g | 95 UAH"])
        #expect(summary(MenuSample.text("Плов 350/145 грн\nБорщ 300/95 грн").dishes) == ["Плов | 145 UAH | ? 350", "Борщ | 95 UAH | ? 300"])
    }

    @Test(arguments: ["1 порція / 350 г", "1 порція – 350 г", "Порція 350 г", "350 г (1 порція)", "1 порція\n350 г"])
    func theWordPortionBelongsToTheSize(text: String) {
        let card = MenuSample.text("Скляна курка\n\(text)\n239 ₴\nРис\n200 г\n95 ₴")
        #expect(summary(card.dishes) == ["Скляна курка | 350 g | 239 UAH", "Рис | 200 g | 95 UAH"], "\(text)")
    }

    @Test func aPriceNextToItsDiscount() {
        #expect(summary(MenuSample.text("Скляна курка\n350 г\n199 ₴ -17%\nПлов\n280 г\n149 ₴ (−20%)\nРис\n239,- ₴").dishes)
            == ["Скляна курка | 350 g | 199 UAH", "Плов | 280 g | 149 UAH", "Рис | 239 UAH"])
    }

    // MARK: Print that is only partly readable

    /// "206 ₴" in blurred print comes back as "206 e" or "206 0". It is a price or a weight, and nobody can tell.
    @Test(arguments: ["206 e", "206 0", "206 8", "206 °", "206 ø", "206 a", "206 ₽", "206 g"])
    func aNumberWithAnUnreadableSignIsAskedFor(text: String) {
        let card = MenuParser.parse([RecognizedImage(id: "a", lines: [
            line("Плов з бараниною", 0.08, 0), line("189 ₴", 0.8, 0), line("300 г", 0.6, 0), line("Борщ український", 0.08, 1), line(text, 0.8, 1),
            line("350 г", 0.6, 1), line("Рис з овочами", 0.08, 2), line("95 ₴", 0.8, 2), line("200 г", 0.6, 2),
        ])])
        #expect(summary(card.dishes) == [
            "Плов з бараниною | 300 g | 189 UAH", "Борщ український | 350 g | ? 206", "Рис з овочами | 200 g | 95 UAH",
        ], "\(text)")
    }

    /// The price of a dish nobody could read must not move to its neighbour.
    @Test(arguments: MenuPage.Layout.allCases)
    func whatBelongsToAnUnreadNameIsNotGivenToAnotherDish(layout: MenuPage.Layout) {
        let page = MenuSample.page(MenuSample.dishes, layout)
        for (index, dish) in MenuSample.dishes.enumerated() {
            for lost in [[dish.name], [dish.name, dish.details ?? ""]] {
                var hidden = page
                hidden.items.removeAll { item in lost.contains { !$0.isEmpty && ($0 == item.text || lost.count > 1 && $0.contains(item.text)) } }
                let found = MenuParser.parse(hidden.screenshots(1, height: hidden.cursor + 200)).dishes
                for sample in MenuSample.dishes where sample.name != dish.name {
                    let price = found.first { $0.name == sample.name }?.price.map { $0.amount.canonicalText + " ₴" }
                    #expect(price == nil || price == sample.price, "\(layout), without \(MenuSample.dishes[index].name): \(sample.name) for \(price ?? "")")
                }
            }
        }
    }

    /// Shops print the price above the name.
    @Test func thePriceMayComeFirst() {
        var page = MenuPage()
        for dish in MenuSample.dishes.prefix(6) {
            page.add(dish.price ?? "", height: 19)
            page.add(dish.name, height: 18)
            page.add(dish.size ?? "", height: 16)
            page.cursor += 40
        }
        let found = MenuParser.parse(page.screenshots(1)).dishes
        #expect(found.map(\.name) == MenuSample.dishes.prefix(6).map(\.name))
        #expect(found.map { $0.price.map { $0.amount.canonicalText + " ₴" } } == MenuSample.dishes.prefix(6).map(\.price))
    }
}
