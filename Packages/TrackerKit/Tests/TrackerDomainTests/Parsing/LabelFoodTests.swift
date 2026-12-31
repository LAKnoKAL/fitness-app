import Foundation
import Testing
@testable import TrackerDomain

/// From a picture to numbers that can be eaten, checked against the supplied acceptance cases.
@Suite struct LabelFoodTests {
    private static func fish(frontID: String = "front", backID: String = "back") -> [RecognizedImage] {
        var front = LabelSheet()
        front.text("Риба в томатному соусі", scale: 1.8)
        front.gap()
        front.text("500 г", scale: 1.4)
        var back = LabelSheet()
        back.text("Поживна цінність на 100 г")
        back.row((0.05, "Енергетична цінність"), (0.6, "130 ккал"))
        back.row((0.05, "Білки"), (0.6, "5,2 г"))
        back.row((0.05, "Жири"), (0.6, "8,1 г"))
        back.row((0.05, "Вуглеводи"), (0.6, "8,3 г"))
        return [front.image(frontID), back.image(backID)]
    }

    /// N01 and S03: the front and the back are one product, 500 g is what the pack holds, and only the later "200 г" counts.
    @Test func fishPackEndsInAcceptanceCaseN01() throws {
        let readings = LabelParser.read(Self.fish())
        #expect(readings.count == 1)
        let reading = try #require(readings.first)
        #expect(reading.packaging == Packaging(netWeight: 500))
        #expect(reading.panels.count == 1)

        let label = reading.food(accessedOn: day("2026-12-21"))
        #expect(label.isClean)
        let food = try #require(label.snapshot)
        #expect(food.name == "Риба в томатному соусі")
        #expect(food.basis == .per100g)
        #expect(food.energyOrigin == .stated)
        #expect(food.source == FoodSource(kind: .label, accessedOn: day("2026-12-21")))

        let typed = QuantityParser.parse("200 г")
        #expect(typed.mentions.map(\.role) == [.consumed])
        let quantity = try #require(typed.mentions.first).quantity
        let eaten = try #require(MealComponent(food: food, quantity: quantity).contribution)
        let expected = try #require(Acceptance.load().nutrition.first { $0.id == "N01" }).expected
        #expect([NutrientID.energy, .protein, .fat, .carbohydrate].map { eaten[$0]?.value } == expected)
    }

    /// The text on the pack itself never becomes an eaten amount.
    @Test(arguments: ["500 г", "Маса нетто 500 г", "Маса нетто: 500 г ℮", "500 g netto", "NET WT 17.6 OZ (500 g)"])
    func aNetWeightOnThePackIsNotEaten(_ text: String) {
        let reading = LabelParser.read([RecognizedImage(id: "a", text: text)])[0]
        #expect(reading.packaging.netWeight == 500)
        #expect(reading.food().snapshot == nil)
    }

    /// The same pictures give the same food, so a second scan does not create another one.
    @Test func theSameLabelHasTheSameIdentifier() throws {
        let first = try #require(LabelParser.read(Self.fish())[0].food().snapshot)
        let second = try #require(LabelParser.read(Self.fish(frontID: "x", backID: "y"))[0].food().snapshot)
        #expect(first.id == second.id)
    }

    /// S04: 100 g facts and three pieces do not say what one piece weighs.
    @Test func threePancakesWithoutAWeightAreAQuestion() throws {
        var sheet = LabelSheet()
        sheet.text("Млинці з маком", scale: 1.8)
        sheet.text("3 шт. в упаковці")
        sheet.gap()
        sheet.text("Харчова цінність 100 г продукту: білки 7,5 г, жири 9,2 г,", "вуглеводи 31 г, енергетична цінність 1000 кДж/239 ккал")
        let reading = LabelParser.read([sheet.image()])[0]
        #expect(reading.packaging == Packaging(pieces: 3))
        var food = try #require(reading.food().snapshot)

        let two = EnteredQuantity(2, .piece)
        #expect(QuantityResolver.resolve(two, for: food) == .failure(.missing(.packageNetContent)))
        #expect(MealComponent(food: food, quantity: two).contribution?[.energy] == nil)
        food.packaging.netWeight = 240
        let portion = try QuantityResolver.resolve(two, for: food).get()
        #expect(portion.amount == 160)
        #expect(MealComponent(food: food, quantity: two).contribution?[.energy]?.value == Rational(1912, 5))
    }

    /// S07: the label only knows a level tablespoon.
    @Test func aLabelSpoonDoesNotServeAnotherSpoonOrFill() throws {
        let reading = LabelParser.read([RecognizedImage(id: "a", text: """
            Какао
            1 столова ложка без гірки = 10 г
            Поживна цінність на 100 г: енергія 350 ккал, білки 20 г, жири 11 г, вуглеводи 40 г
            """)])[0]
        #expect(reading.calibrations == [SpoonCalibration(unit: .tablespoon, equals: Measure(10, .gram), origin: .label)])
        let food = try #require(reading.food().snapshot)

        let level = try #require(QuantityParser.parse("2 столові ложки без гірки").mentions.first).quantity
        #expect(MealComponent(food: food, quantity: level).contribution?[.energy]?.value == 70)

        let heaped = try #require(QuantityParser.parse("6 чайних ложок з великою гіркою").mentions.first).quantity
        #expect(heaped.unit == .teaspoon)
        #expect(QuantityResolver.resolve(heaped, for: food) == .failure(.missing(.spoonCalibration(.teaspoon, .largeHeap))))
        #expect(MealComponent(food: food, quantity: heaped).contribution?[.energy] == nil)
    }

    /// An estimate from macronutrients would look like an answer to the energy that could not be read.
    @Test func unreadableEnergyIsNotReplacedByAnEstimate() throws {
        func food(_ energy: String) throws -> LabelFood {
            let text = "Wartość odżywcza w 100 g\n\(energy)\nBiałko 5,2 g\nTłuszcz 8,1 g\nWęglowodany 8,3 g"
            return LabelParser.read([RecognizedImage(id: "a", text: text)])[0].food()
        }
        let misread = try food("Energia 13O kcal")
        #expect(misread.snapshot?.nutrients[.energy] == nil)
        #expect(misread.snapshot?.energyOrigin == .unknown)
        #expect(misread.unreadable.first?.suggestion == 130)
        // A label that prints no energy at all may be estimated, and says so.
        let absent = try food("Sól 1,1 g")
        #expect(absent.snapshot?.energyOrigin == .estimatedFromMacros)
        #expect(absent.snapshot?.nutrients[.energy]?.qualifier == .approximate)
    }

    @Test func weightAndVolumeTogetherGiveTheDensity() throws {
        let food = try #require(LabelParser.read([RecognizedImage(id: "a", text: """
            Кефір 2,5%
            Маса нетто 515 г, об'єм 500 мл
            Поживна цінність на 100 г: енергія 51 ккал, білки 2,8 г, жири 2,5 г, вуглеводи 4 г
            """)])[0].food().snapshot)
        #expect(food.density == Rational(515, 500))
        #expect(MealComponent(food: food, quantity: EnteredQuantity(200, .milliliter)).contribution?[.energy]?.value == Rational(51 * 206, 100))
    }

    @Test func theColumnToCalculateWith() throws {
        let reading = LabelParser.read([LabelPanelTests.polish.image()])[0]
        #expect(reading.preferredPanel?.basis == .per100g)
        let serving = reading.food(from: reading.panels[1])
        #expect(serving.snapshot?.basis == Measure(30, .gram))
        #expect(serving.snapshot?.nutrients[.protein]?.value == 22)
        // "<0,5 g" stays an upper limit.
        #expect(reading.food().snapshot?.nutrients[.fiber]?.qualifier == .lessThan)
        #expect(reading.food().snapshot?.originalFacts == reading.panels[0].facts)
    }

    /// What was prepared with milk is not what is in the pack.
    @Test func thePreparedColumnIsNotPreferred() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.42, "100 g po przygotowaniu"), (0.75, "100 g"))
        sheet.row((0.05, "Energia"), (0.48, "95 kcal"), (0.75, "390 kcal"))
        sheet.row((0.05, "Białko"), (0.48, "3,4 g"), (0.75, "8 g"))
        let reading = LabelParser.read([sheet.image()])[0]
        #expect(reading.panels.map(\.state) == [.asPrepared, .unknown])
        #expect(reading.food().snapshot?.nutrients[.energy]?.value == 390)
    }

    // MARK: Random labels

    private struct Truth {
        var energy: Rational, facts: [(name: String, value: Rational)]
    }

    private static func random(_ random: inout SeededGenerator, language: Int) -> Truth {
        let names = [
            ["Tłuszcz", "w tym kwasy tłuszczowe nasycone", "Węglowodany", "w tym cukry", "Błonnik", "Białko", "Sól"],
            ["Жири", "з них насичені", "Вуглеводи", "з них цукри", "Клітковина", "Білки", "Сіль"],
            ["Fat", "of which saturates", "Carbohydrate", "of which sugars", "Fibre", "Protein", "Salt"],
        ][language]
        func grams(_ range: ClosedRange<Int>) -> Rational { Rational(Int.random(in: range, using: &random), 10) }
        let fat = grams(3...300), carbohydrate = grams(3...500), protein = grams(3...150), fiber = grams(1...40)
        func part(_ whole: Rational) -> Rational { (whole * Rational(Int.random(in: 1...9, using: &random), 10)).rounded(places: 1) }
        let values = [fat, part(fat), carbohydrate, part(carbohydrate), fiber, protein, grams(1...20)]
        let energy = (fat * 9 + carbohydrate * 4 + protein * 4 + fiber * 2).rounded(places: 0)
        return Truth(energy: energy, facts: Array(zip(names, values)))
    }

    private static func text(_ value: Rational, _ language: Int) -> String {
        language == 2 ? value.canonicalText : value.canonicalText.replacing(".", with: ",")
    }

    private static func table(
        _ truth: Truth, _ random: inout SeededGenerator, language: Int, columns: Int, write: (String, Rational) -> String
    ) -> LabelSheet {
        let gram = language == 1 ? "г" : "g", energy = language == 1 ? ("кДж", "ккал") : ("kJ", "kcal")
        let heading = [["Wartość odżywcza", "Energia"], ["Поживна цінність", "Енергія"], ["Nutrition", "Energy"]][language]
        let first = Double.random(in: 0.42...0.5, using: &random), second = Double.random(in: 0.72...0.8, using: &random)
        var sheet = LabelSheet()
        func row(_ name: String, _ one: String, _ two: String) {
            if columns == 2 { sheet.row((0.05, name), (first, one), (second, two)) } else { sheet.row((0.05, name), (first, one)) }
        }
        let quarter = { (value: Rational, places: Int) in (value / 4).rounded(places: places) }
        let kilojoules = (truth.energy * "4.184").rounded(places: 0)
        row(heading[0], "100 \(gram)", "25 \(gram)")
        row(
            heading[1], "\(kilojoules) \(energy.0)/\(truth.energy) \(energy.1)",
            "\(quarter(kilojoules, 0)) \(energy.0)/\(quarter(truth.energy, 0)) \(energy.1)"
        )
        for (name, value) in truth.facts { row(name, write(name, value) + " \(gram)", text(quarter(value, 2), language) + " \(gram)") }
        return sheet
    }

    /// Whatever the values, the language, the columns and the angle: every value ends up with its own name and column.
    @Test func randomTablesAreReadExactly() {
        var random = SeededGenerator(seed: 41)
        for round in 0..<150 {
            let language = round % 3, columns = 1 + round / 3 % 2
            let truth = Self.random(&random, language: language)
            let sheet = Self.table(truth, &random, language: language, columns: columns) { Self.text($1, language) }
            let tilt = Double(Int.random(in: -12...12, using: &random)) / 100
            let reading = LabelParser.read([sheet.image(tilt: tilt)])[0]
            let ids: [NutrientID] = [.fat, .saturatedFat, .carbohydrate, .sugars, .fiber, .protein, .salt]
            #expect(reading.panels.map(\.basis) == [.per100g, Measure(25, .gram)].prefix(columns).map { $0 }, "round \(round)")
            for (id, fact) in zip(ids, truth.facts) {
                let read = reading.panels.map { panel in panel.facts.first { $0.nutrient == id }?.value }
                #expect(read == [fact.value, (fact.value / 4).rounded(places: 2)].prefix(columns).map { $0 }, "round \(round) \(fact.name)")
            }
            #expect(reading.food().snapshot?.nutrients[.energy]?.value == truth.energy)
            #expect(reading.unreadable.isEmpty)
        }
    }

    /// A digit read as a letter must never pass as a value, whichever digit it is. A letter alone is a missing value.
    @Test func aLetterInANumberIsAlwaysReported() throws {
        let lookalikes: [Character: String] = ["0": "O", "1": "l", "2": "Z", "3": "З", "5": "S", "6": "б", "8": "B"]
        var random = SeededGenerator(seed: 42)
        var damaged = 0
        for round in 0..<150 {
            let language = round % 3
            let truth = Self.random(&random, language: language)
            guard let victim = truth.facts.filter({ $0.value.canonicalText.count > 1 }).randomElement(using: &random),
                  let position = Self.text(victim.value, language).indices.filter({ lookalikes[Self.text(victim.value, language)[$0]] != nil })
                      .randomElement(using: &random) else { continue }
            damaged += 1
            let sheet = Self.table(truth, &random, language: language, columns: 1) { name, value in
                var written = Self.text(value, language)
                if name == victim.name { written.replaceSubrange(position...position, with: lookalikes[written[position]] ?? "") }
                return written
            }
            let reading = LabelParser.read([sheet.image()])[0]
            #expect(reading.unreadable.count == 1, "round \(round): \(flags(of: reading))")
            let field = try #require(reading.unreadable.first)
            #expect(field.reason == .letterInNumber)
            #expect(field.suggestion == victim.value)
            #expect(field.evidence.text.hasPrefix(victim.name))
            #expect(reading.panels.flatMap(\.facts).count == truth.facts.count + 1)
        }
        #expect(damaged > 100)
    }

    /// Text recognition can return anything.
    @Test func garbageNeverCrashesAndNeverInventsABasis() {
        let scraps = [
            "Tłuszcz", "Жири", "100 g", "100", "5,2", "g", "г", "kcal", "/", "<", "%", "(", ")", "w tym", "Energia", "544 kJ", "1O", "l", ",", ".",
            "-", "Masa netto", "x", "Sól", "½", "∞", "🙂", "\u{301}", "\n", "  ", "Вітамін", "D3", "µg", "IU", "porcja", "=", "℮", "0", "0/0", "1/0",
            "99999999999999999999999", "Składniki:", "Może zawierać", "mleko", "-5",
        ]
        var random = SeededGenerator(seed: 43)
        for _ in 0..<400 {
            let lines = (0..<Int.random(in: 0...14, using: &random)).map { _ -> RecognizedLine in
                let text = (0..<Int.random(in: 0...6, using: &random)).compactMap { _ in scraps.randomElement(using: &random) }.joined(separator: " ")
                func side() -> Double { [0, 0.001, 1, Double.random(in: 0...1, using: &random)].randomElement(using: &random) ?? 0 }
                return RecognizedLine(text: text, box: NormalizedRect(x: side(), y: side(), width: side(), height: side()))
            }
            let printsBasis = lines.contains { $0.text.contains("100") || $0.text.contains("porcja") || $0.text.contains("g") || $0.text.contains("г") }
            for reading in LabelParser.read([RecognizedImage(id: "x", lines: lines)]) {
                let hasBasis = reading.panels.contains { $0.basis != nil }
                #expect(printsBasis || !hasBasis)
                for fact in reading.panels.flatMap(\.facts) { #expect(fact.value.map { $0 >= 0 } == true) }
                _ = reading.food()
            }
        }
    }
}
