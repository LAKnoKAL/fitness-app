import Testing
@testable import TrackerDomain

@Suite struct DairyReaderTests {
    @Test(arguments: [
        ("Паста карбонара", "паста, бекон, вершки, пармезан", DairyStatus.explicit, ["вершки", "пармезан"]),
        ("Борщ зі сметаною", nil, .explicit, ["сметаною"]),
        ("Chicken Alfredo", "chicken, cream, parmesan", .explicit, ["alfredo", "cream", "parmesan"]),
        ("Pierogi ruskie", "ziemniaki, twaróg, cebula", .explicit, ["twaróg"]),
        ("Капучино", nil, .explicit, ["капучино"]),
        // Something that often holds dairy.
        ("Скляна курка", "хрустка курка, соус, кунжут", .possible, ["соус"]),
        ("Картопляне пюре", nil, .possible, ["пюре"]),
        // Words that only look like dairy.
        ("Карі", "курка, кокосове молоко, рис", .notListed, []),
        ("Салат", "томати, маслини, оливкове масло", .notListed, []),
        ("Курка", "курка, рис, соєвий соус", .notListed, []),
        ("Десертний сироп", "сироп, лимон", .possible, ["десертний"]),
        ("Курка без сиру", "курка, рис", .notListed, []),
        // What the menu claims.
        ("Лате без лактози", nil, .lactoseFree, ["без лактози"]), ("Лате", "без лактози", .lactoseFree, ["без лактози"]),
        ("Безлактозний чізкейк", "сир, вершки", .lactoseFree, ["безлактозний"]),
        ("Тост з безлактозним сиром", nil, .lactoseFree, ["безлактозним сиром"]),
        ("Toast", "lactose-free cheese, tomato", .lactoseFree, ["lactose-free cheese"]),
        // A claim about one ingredient says nothing about the others.
        ("Паста", "безлактозне молоко, вершки", .explicit, ["вершки"]),
        ("Курка", "курка, безлактозний соус, сир", .explicit, ["сир"]),
        ("Паста", "лосось, вершковий сир, соус без лактози", .explicit, ["вершковий", "сир"]),
        ("Безлактозне капучино з вершками", nil, .explicit, ["вершками"]),
        ("Омлет з безлактозним сиром", nil, .possible, ["омлет"]),
        ("Курка з веганським майонезом", nil, .unknown, []), ("Тост", "хліб, веганський сир", .notListed, []),
        ("Курка", "курка, соус без молочних продуктів", .notListed, []),
        ("Салат", "томати, веганський та безглютеновий соус", .possible, ["соус"]),
        // Porridge without milk can still have butter in it.
        ("Вівсянка без молока", nil, .unknown, []),
        // Nothing to go by.
        ("Фірмова страва", nil, .unknown, []), ("Курка з рисом", nil, .unknown, []),
    ] as [(String, String?, DairyStatus, [String])])
    func statusAndTheWordsBehindIt(name: String, details: String?, status: DairyStatus, hints: [String]) {
        let dairy = DairyReader.read(name: name, details: details)
        #expect(dairy.status == status && dairy.hints == hints, "\(dairy)")
        #expect(!dairy.isStatedDairyFree)
    }

    @Test func onlyAStatementMeansNoDairy() {
        for (name, details) in [
            ("Веганський боул", "рис, тофу"), ("Vegan curry", nil), ("Боул без молочних продуктів", nil),
            ("Zupa wegańska", nil), ("Боул", "веган, рис, тофу"), ("Паста з грибами (vegan)", nil),
            ("Боул", "Рис, тофу. Веганська страва з нуту."), ("Веганський чізкейк", nil),
            ("Безлактозний веганський боул", nil), ("Боул", "без лактози, веган, рис"),
        ] as [(String, String?)] {
            let dairy = DairyReader.read(name: name, details: details)
            #expect(dairy.isStatedDairyFree && dairy.status == .notListed, "\(name)")
        }
        // "Vegan option available" describes another dish, and a vegan dish with cream is a contradiction.
        #expect(!DairyReader.read(name: "Burger", details: "beef, bun, vegan option available").isStatedDairyFree)
        #expect(DairyReader.read(name: "Веганський боул", details: "рис, сметана").status == .explicit)
    }

    /// Lactose-free cheese is still milk, which matters for an allergy whatever else is on the plate.
    @Test func lactoseFreeIngredientsAreKeptApart() {
        let omelette = DairyReader.read(name: "Омлет", details: "яйця, безлактозний сир, вершки")
        #expect(omelette.status == .explicit && omelette.hints == ["вершки"])
        #expect(omelette.lactoseFreeItems == ["безлактозний сир"])
        let short = MenuDish(name: "Омлет", price: MenuPrice(120, .uah))
        let long = MenuDish(name: "Омлет", details: "яйця, безлактозний сир", price: MenuPrice(120, .uah))
        #expect(MenuParser.merge([short, long]).map(\.dairy.lactoseFreeItems) == [["безлактозний сир"]])
    }

    @Test func aHiddenHintSurvivesMerging() {
        let short = MenuDish(name: "Паста карбонара", price: MenuPrice(235, .uah), dairy: MenuDairy(.explicit, hints: ["cream"]))
        let long = MenuDish(name: "Паста карбонара", details: "паста, бекон", price: MenuPrice(235, .uah))
        #expect(MenuParser.merge([long, short]).map(\.dairy.status) == [.explicit])
    }
}
