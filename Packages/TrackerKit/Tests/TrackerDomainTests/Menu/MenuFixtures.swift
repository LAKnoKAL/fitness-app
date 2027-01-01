import Foundation
@testable import TrackerDomain

/// Deterministic random numbers, so a failing case can be repeated.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A long delivery-app page in points. Every screenshot is a window onto it, so cards are cut by the
/// edges and repeated between screenshots the way they are on a phone.
struct MenuPage {
    struct Text { var text: String, x: Double, y: Double, width: Double, height: Double }
    struct Dish {
        var name: String, details: String? = nil, size: String? = nil, price: String? = nil, soldOut: String? = nil
    }
    enum Layout: CaseIterable { case priceLast, priceSecond, priceOnTheRight }

    static let width = 390.0, screen = 844.0
    var items: [Text] = []
    var cursor = 60.0

    mutating func add(_ text: String, x: Double = 16, height: Double = 18, below gap: Double = 5) {
        items.append(Text(text: text, x: x, y: cursor, width: min(Self.width - x - 8, Double(text.count) * height * 0.5), height: height))
        cursor += height + gap
    }

    mutating func heading(_ text: String) {
        cursor += 24
        add(text, height: 28, below: 20)
    }

    /// Text on the left, photo with a "+" button on the right.
    mutating func card(_ dish: Dish, _ layout: Layout = .priceLast) {
        let top = cursor
        let values = [dish.size, dish.price].compactMap { $0 }.joined(separator: " • ")
        switch layout {
        case .priceLast:
            add(dish.name, height: 21)
            wrap(dish.details)
            if !values.isEmpty { add(values, height: 19) }
        case .priceSecond:
            add(dish.name, height: 21)
            if !values.isEmpty { add(values, height: 19) }
            wrap(dish.details)
        case .priceOnTheRight:
            if let price = dish.price {
                items.append(Text(text: price, x: 310, y: cursor + 1, width: 60, height: 19))
            }
            add(dish.name, height: 21)
            wrap(dish.details)
            if let size = dish.size { add(size, height: 16) }
        }
        if let mark = dish.soldOut { items.append(Text(text: mark, x: 268, y: top + 30, width: 100, height: 14)) }
        if layout != .priceOnTheRight { items.append(Text(text: "+", x: 350, y: top + 62, width: 12, height: 14)) }
        cursor += 30
    }

    private mutating func wrap(_ text: String?) {
        var line = ""
        for word in (text ?? "").split(separator: " ") {
            if line.count + word.count > 30 { add(line, height: 16, below: 3); line = "" }
            line += (line.isEmpty ? "" : " ") + word
        }
        if !line.isEmpty { add(line, height: 16) }
    }

    /// Two cards side by side, text centred under the photos.
    mutating func grid(_ dishes: [Dish]) {
        for pair in stride(from: 0, to: dishes.count, by: 2).map({ Array(dishes[$0..<min($0 + 2, dishes.count)]) }) {
            cursor += 150  // Photo
            let top = cursor
            var bottom = top
            for (column, dish) in pair.enumerated() {
                cursor = top
                let x = column == 0 ? 16.0 : 204
                for text in [dish.name, dish.size, dish.price, dish.soldOut].compactMap({ $0 }) {
                    items.append(Text(text: text, x: x, y: cursor, width: min(170, Double(text.count) * 9), height: 18))
                    cursor += 23
                }
                bottom = max(bottom, cursor)
            }
            cursor = bottom + 16
        }
    }

    /// Only lines that are fully visible are recognised. The clock and the basket bar stay on screen.
    func screenshot(_ id: String, from offset: Double, height screen: Double = Self.screen, withBars: Bool = true) -> RecognizedImage {
        var visible = items.filter { $0.y >= offset + 44 && $0.y + $0.height <= offset + screen - 70 }
            .map { Text(text: $0.text, x: $0.x, y: $0.y - offset, width: $0.width, height: $0.height) }
        if withBars {
            visible.append(Text(text: "12:45", x: 30, y: 14, width: 44, height: 16))
            visible.append(Text(text: "87%", x: 330, y: 14, width: 30, height: 14))
            visible.append(Text(text: "Переглянути кошик 478 ₴", x: 60, y: screen - 50, width: 270, height: 20))
        }
        return RecognizedImage(id: id, lines: visible.map { item in
            RecognizedLine(text: item.text, box: NormalizedRect(
                x: item.x / Self.width, y: item.y / screen, width: item.width / Self.width, height: item.height / screen
            ))
        })
    }

    /// Windows evenly spread from the top of the page to the bottom.
    func screenshots(_ count: Int, height screen: Double = Self.screen) -> [RecognizedImage] {
        let last = max(0, cursor - screen + 80)
        return (0..<count).map { screenshot("img-\($0 + 1)", from: last * Double($0) / Double(max(1, count - 1)), height: screen) }
    }
}

enum MenuSample {
    static let dishes: [MenuPage.Dish] = [
        .init(name: "Скляна курка", details: "Хрустка курка в солодко-гострому соусі, кунжут", size: "350 г", price: "239 ₴"),
        .init(name: "Подвійна курка з рисом", details: "Куряче філе, рис, соус теріякі, овочі", size: "520 г", price: "345 ₴"),
        .init(name: "Сібас на грилі", details: "Сібас, лимон, зелень, оливкова олія", size: "350 г", price: "420 ₴"),
        .init(name: "Борщ український", details: "Буряк, капуста, картопля, яловичина, сметана", size: "350/30 г", price: "145 ₴",
              soldOut: "Немає в наявності"),
        .init(name: "Салат з куркою та авокадо", details: "Куряче філе, авокадо, томати, салат айсберг", size: "280 г", price: "245 ₴"),
        .init(name: "Рис з овочами", details: "Рис, броколі, морква, перець", size: "200 г", price: "95 ₴"),
        .init(name: "Юшка рибна", details: "Лосось, картопля, морква, цибуля", size: "300 мл", price: "165 ₴"),
        .init(name: "Млинці з маком", size: "300 г", price: "120 ₴"),
        .init(name: "Млинці з сиром", size: "300 г", price: "120 ₴"),
        .init(name: "Паста карбонара", details: "Паста, бекон, вершки, пармезан", size: "320 г", price: "235 ₴", soldOut: "Закінчилось"),
        .init(name: "Лимонад", size: "0,5 л", price: "75 ₴"),
    ]

    /// A longer menu with names of every shape.
    static let wide: [MenuPage.Dish] = dishes + [
        .init(name: "Філе індички з гречкою", details: "Індичка, гречка, грибний соус", size: "380 г", price: "215 ₴"),
        .init(name: "Чізбургер з беконом", details: "Булочка, яловича котлета, чедер, бекон, соус барбекю", size: "330 г", price: "259 ₴"),
        .init(name: "Том ям", details: "Креветки, гриби, кокосове молоко", size: "350 мл", price: "289 ₴"),
        .init(name: "Картопля фрі", size: "150 г", price: "85 ₴"),
        .init(name: "Сирники зі сметаною", details: "Домашній сир, сметана, ягідний соус", size: "220/50 г", price: "165 ₴"),
        .init(name: "Паста з лососем у вершковому соусі", details: "Паста, лосось, вершки, шпинат, пармезан", size: "340 г", price: "310 ₴"),
        .init(name: "Капучино", size: "250 мл", price: "70 ₴"),
        .init(name: "Рис", size: "150 г", price: "55 ₴"),
    ]

    static func page(_ dishes: [MenuPage.Dish] = dishes, _ layout: MenuPage.Layout = .priceLast) -> MenuPage {
        var page = MenuPage()
        page.add("Їдальня на Подолі", height: 26, below: 6)
        page.add("4.8 (500+) • 25-35 хв • Доставка 29 ₴", height: 15, below: 14)
        page.add("Знижка 20% на перше замовлення", height: 17, below: 10)
        page.heading("Популярне")
        for dish in dishes.prefix(4) { page.card(dish, layout) }
        page.heading("Основні страви")
        for dish in dishes.dropFirst(4) { page.card(dish, layout) }
        return page
    }

    static func text(_ text: String, id: String = "note") -> MenuCard {
        MenuParser.parse([RecognizedImage(id: id, text: text)])
    }
}
