import Foundation
import Testing
@testable import TrackerDomain

/// "net 500, pieces 4": only what was found.
func summary(of packaging: Packaging) -> String {
    let fields: [(String, Rational?)] = [
        ("net", packaging.netWeight), ("volume", packaging.netVolume), ("drained", packaging.drainedWeight),
        ("pieces", packaging.pieces), ("each", packaging.pieceWeight), ("servings", packaging.servings),
    ]
    var parts = fields.compactMap { name, value in value.map { "\(name) \($0.canonicalText)" } }
    if let size = packaging.servingSize { parts.append("serving \(size.amount.canonicalText) \(size.unit.rawValue)") }
    return parts.joined(separator: ", ")
}

@Suite struct LabelReadingTests {
    private func read(text: String) throws -> LabelReading {
        try #require(LabelParser.read([RecognizedImage(id: "img-1", text: text)]).first)
    }

    // MARK: What the pack holds

    static let statements: [(String, String)] = [
        ("Masa netto: 500 g", "net 500"), ("500 g netto", "net 500"), ("Masa netto 1 kg", "net 1000"), ("Маса нетто: 0,5 кг", "net 500"),
        ("Вага нетто 350 г ±3%", "net 350"), ("NET WT 17.6 OZ (500g)", "net 500"), ("Net weight 12 oz", "net 340.1942775"),
        ("Objętość netto: 1 l", "volume 1000"), ("Об'єм 0,5 л", "volume 500"), ("500 ml ℮", "volume 500"),
        ("Masa netto 400 g, masa po odsączeniu 240 g", "net 400, drained 240"),
        ("Masa netto: 400 g\nMasa netto po odsączeniu: 240 g", "net 400, drained 240"),
        ("Маса нетто 340 г\nМаса основного продукту 200 г", "net 340, drained 200"),
        ("4 x 125 g", "net 500, pieces 4, each 125"), ("Masa netto: 500 g (4 x 125 g)", "net 500, pieces 4, each 125"),
        ("Маса нетто 300 г (3 шт. х 100 г)", "net 300, pieces 3, each 100"),
        ("6 szt. w opakowaniu", "pieces 6"), ("По 3 штуки в упаковці", "pieces 3"), ("60 kapsułek\nMasa netto 45 g", "net 45, pieces 60"),
        ("Servings per container: 16\nServing size 2 Tbsp (32 g)", "servings 16, serving 32 g"),
        ("Liczba porcji w opakowaniu: 23\nPorcja: 1 miarka (30 g)", "servings 23, serving 30 g"),
        ("Кількість порцій в упаковці: 10. Порція: 45 г", "servings 10, serving 45 g"),
        ("1 porcja = 25 g", "serving 25 g"), ("Porcja dzienna: 2 kapsułki", "serving 2 piece"),
        ("Opakowanie zawiera ok. 14 porcji", "servings 14"), ("Opakowanie: 500 g = 100 porcji", "net 500, servings 100, serving 5 g"),
        ("Zawartość opakowania: 500 g", "net 500"), ("Упаковка: 30 капсул", "pieces 30"),
        // Amounts that are not what the pack holds.
        ("Składniki: mleko, sól 2 g, cukier 10 g", ""), ("Przechowywać w temp. do 25 °C. Zużyć w ciągu 3 dni", ""),
        ("Składniki: mięso 90%. Masa kakaowa 45%", ""), ("Cena 12,99 zł", ""), ("Zawiera 20 g białka", ""),
    ]

    @Test(arguments: statements)
    func packaging(_ text: String, _ expected: String) throws {
        let reading = try read(text: text)
        #expect(summary(of: reading.packaging) == expected, "\(text)")
        #expect(reading.conflicts.isEmpty)
        #expect(reading.panels.isEmpty)
    }

    @Test func packagingFactsKeepTheirEvidence() throws {
        let reading = try read(text: "Pasztet\nMasa netto: 160 g")
        #expect(reading.evidence[.netWeight] == LabelEvidence(imageID: "img-1", text: "Masa netto: 160 g"))
        #expect(reading.evidence[.netVolume] == nil)
    }

    /// A lone value next to a nutrition table belongs to the table, unless it is printed large.
    @Test func aStrayTableValueIsNotTheNetWeight() throws {
        var sheet = LabelPanelTests.polish
        sheet.row((0.45, "13 g"))
        #expect(LabelParser.read([sheet.image()])[0].packaging.netWeight == nil)
        sheet.text("500 g", scale: 2)
        #expect(LabelParser.read([sheet.image()])[0].packaging.netWeight == 500)
    }

    /// "5 g" next to something that was not recognised as a nutrient.
    @Test func cellsOfAnUnknownTableAreNotTheNetWeight() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Monohydrat kreatyny"), (0.6, "5 g"))
        sheet.row((0.05, "Tauryna"), (0.6, "2 g"))
        let reading = LabelParser.read([sheet.image()])[0]
        #expect(reading.packaging == Packaging.none)
        #expect(reading.conflicts.isEmpty)
    }

    static let spoons: [(String, [SpoonCalibration])] = [
        ("1 łyżka = 15 g", [.init(unit: .tablespoon, equals: Measure(15, .gram), origin: .label)]),
        ("2 Tbsp (32 g)", [.init(unit: .tablespoon, equals: Measure(16, .gram), origin: .label)]),
        ("1 чайна ложка без гірки = 5 г", [.init(unit: .teaspoon, equals: Measure(5, .gram), origin: .label)]),
        ("1 ст. л. з гіркою – 20 г", [.init(unit: .tablespoon, fill: .heaped, equals: Measure(20, .gram), origin: .label)]),
        ("1 miarka (30 g)", [.init(unit: .scoop, equals: Measure(30, .gram), origin: .label)]),
        ("1 łyżeczka (5 ml)", [.init(unit: .teaspoon, equals: Measure(5, .milliliter), origin: .label)]),
        ("Dodaj 2 łyżki cukru", []),
    ]

    @Test(arguments: spoons)
    func spoonEquivalents(_ text: String, _ expected: [SpoonCalibration]) throws {
        #expect(try read(text: text).calibrations == expected)
    }

    // MARK: Milk

    static let milk: [(String, DairyStatus)] = [
        ("Składniki: mąka pszenna, mleko w proszku, sól.", .explicit), ("Склад: борошно, вершки, цукор.", .explicit),
        ("Ingredients: wheat flour, whey powder, salt.", .explicit), ("Zawiera laktozę.", .explicit),
        ("Склад: борошно, вода. Може містити сліди молока.", .possible), ("Może zawierać mleko i orzechy.", .possible),
        ("May contain milk.", .possible), ("Молоко безлактозне, жир 0,2%", .lactoseFree), ("Mleko bez laktozy", .lactoseFree),
        ("Lactose free milk", .lactoseFree), ("Składniki: mąka, woda, sól.", .notListed),
        ("Składniki: mleko kokosowe, cukier trzcinowy.", .notListed), ("Склад: какао-масло, арахісове масло, цукор.", .notListed),
        ("Składniki: woda, regulator kwasowości: kwas mlekowy.", .notListed), ("Nie zawiera mleka. Składniki: woda, sól.", .notListed),
        ("Паштет печінковий", .unknown), ("Masa netto 200 g", .unknown),
        ("Sposób przygotowania: zalać 200 ml mleka.", .unknown),
    ]

    @Test(arguments: milk)
    func dairy(_ text: String, _ expected: DairyStatus) throws {
        let reading = try read(text: text)
        #expect(reading.dairy == expected, "\(text)")
        #expect((reading.dairyEvidence != nil) == [.explicit, .possible, .lactoseFree].contains(expected))
    }

    // MARK: Name and brand

    @Test func nameAndBrandCandidates() throws {
        var front = LabelSheet()
        front.text("LISNER", scale: 2.2)
        front.gap()
        front.text("Ryba w sosie", "pomidorowym", scale: 1.7)
        front.gap()
        front.text("Bez konserwantów", "www.example.pl")
        front.text("500 g", scale: 1.5)
        let reading = LabelParser.read([front.image()])[0]
        #expect(reading.brands.first?.text == "LISNER")
        #expect(reading.names.first?.text == "Ryba w sosie pomidorowym")
        #expect(!(reading.names + reading.brands).contains { $0.text.contains("example") || $0.text.contains("500") })
    }

    /// The person picks the name, so the largest print matters more than the sentence that happens to be long.
    @Test(arguments: [0, 0.06, -0.06]) func theLargestPrintComesFirst(_ tilt: Double) throws {
        var front = LabelSheet()
        front.text("Вершкове масло", scale: 2)
        front.gap()
        front.text("Продукт виготовлено за традиційним рецептом нашої родини", "з добірних вершків")
        #expect(LabelParser.read([front.image(tilt: tilt)])[0].names.first?.text == "Вершкове масло")
    }

    @Test func aBrandAloneIsTheName() throws {
        let reading = try read(text: "Snickers")
        #expect(reading.names.map(\.text) == ["Snickers"])
        var sheet = LabelSheet()
        sheet.text("Snickers", scale: 2.5)
        sheet.gap()
        sheet.text("Nutrition per 100 g: energy 2000 kJ/480 kcal, fat 23 g")
        let food = try #require(LabelParser.read([sheet.image()])[0].food().snapshot)
        #expect(food.name == "Snickers")
        #expect(food.brand == nil)
    }

    @Test func tableAndStatementLinesAreNotNames() throws {
        let reading = LabelParser.read([LabelPanelTests.polish.image()])[0]
        #expect(reading.names.isEmpty)
        #expect(reading.brands.isEmpty)
        #expect(try read(text: "Składniki: mąka, woda\nMasa netto 300 g\nProducent: Piekarnia Sp. z o.o.").names.isEmpty)
    }

    @Test func aNameAboveOtherTextKeepsItsPercentage() throws {
        let reading = try read(text: """
            Сир кисломолочний 5%
            Маса нетто: 200 г
            Харчова та енергетична цінність на 100 г продукту:
            білки - 17,0 г, жири - 5,0 г, вуглеводи - 2,8 г
            """)
        #expect(reading.names.first?.text == "Сир кисломолочний 5%")
        #expect(reading.packaging.netWeight == 200)
        #expect(reading.panels.first?.facts.first?.visibleText == "білки 17,0 г")
    }

    @Test func trademarkInQuotes() throws {
        #expect(try read(text: "Кефір 2,5% ТМ «Весела ферма»").brands.first?.text == "Весела ферма")
    }

    // MARK: Values that look misread

    static let misreads: [(String, String)] = [
        ("Tłuszcz O,5 g", "fat per 100 letterInNumber 0.5"), ("Tłuszcz l2 g", "fat per 100 letterInNumber 12"),
        ("Tłuszcz 1O g", "fat per 100 letterInNumber 10"), ("Tłuszcz 5,29", "fat per 100 unitReadAsDigit 5.2"),
        ("Tłuszcz 5,2 9", "fat per 100 unitReadAsDigit 5.2"), ("Tłuszcz 5, 2 g", "fat per 100 unclearSeparator 5.2"),
        ("Tłuszcz 5,2", "fat per 100 missingUnit"), ("Tłuszcz 520 g", "fat per 100 exceedsBasis"),
        ("Tłuszcz", "fat per 100 missingValue"), ("Tuszez 5,2 g", "fat per 100 misspelledName 5.2"),
    ]

    @Test(arguments: misreads)
    func misreadValuesAreReportedAndNeverUsed(_ line: String, _ expected: String) throws {
        let reading = try read(text: "Wartość odżywcza w 100 g\nEnergia 300 kcal\n\(line)\nWęglowodany 40,5 g\nBiałko 20,1 g\nSól 1,2 g")
        #expect(flags(of: reading) == [expected])
        #expect(reading.unreadable.first?.evidence.text == line)
        #expect(!reading.panels.flatMap(\.facts).contains { $0.nutrient == .fat })
        let food = reading.food()
        #expect(food.snapshot?.nutrients[.fat] == nil)
        #expect(!food.isClean)
    }

    /// 5,2 x 4 + 8,1 x 9 + 8,3 x 4 = 127 kcal. With 52 g of protein it would be 314.
    @Test func aLostCommaShowsInTheEnergy() throws {
        let reading = try read(text: "Wartość odżywcza w 100 g\nEnergia 544 kJ/130 kcal\nTłuszcz 8,1 g\nWęglowodany 8,3 g\nBiałko 52 g")
        #expect(flags(of: reading) == ["protein per 100 missingSeparator 5.2"])
        #expect(reading.food().snapshot?.nutrients[.protein] == nil)
        // The printed energy stays, whatever the other values add up to.
        #expect(reading.food().snapshot?.nutrients[.energy]?.value == 130)
    }

    /// More of a part than of the whole: 21 g of saturated fat in 10,7 g of fat can only be 2,1 g.
    @Test func aLostCommaShowsInTheWhole() throws {
        let reading = try read(text: "Wartość odżywcza w 100 g\nTłuszcz 10,7 g\nKwasy nasycone 21 g\nWęglowodany 13,1 g\nCukry 37 g\nBiałko 17,9 g")
        #expect(flags(of: reading) == ["saturated_fat per 100 missingSeparator 2.1", "sugars per 100 missingSeparator 3.7"])
        // 5,8 x 9 + 40,1 x 4 + 8,2 x 4 + 2,8 x 2 = 251 kcal. With 28 g of fibre it would be 301.
        let fibre = try read(text: "Wartość odżywcza w 100 g\nEnergia 251 kcal\nTłuszcz 5,8 g\nWęglowodany 40,1 g\nBłonnik 28 g\nBiałko 8,2 g")
        #expect(flags(of: fibre) == ["fiber per 100 missingSeparator 2.8"])
    }

    /// Pure fat has 900 kcal per 100 g. Nothing on a shelf has more.
    @Test func energyAboveThePhysicalLimitIsNotUsed() throws {
        let reading = try read(text: "Wartość odżywcza w 100 g\nEnergia 5440 kJ/1300 kcal\nBiałko 5,2 g")
        #expect(flags(of: reading) == ["energy per 100 exceedsBasis", "energy per 100 exceedsBasis"])
        #expect(reading.unreadable.map(\.unit) == [.kJ, .kcal])
        let oil = try read(text: "Wartość odżywcza w 100 g\nEnergia 3700 kJ/900 kcal\nTłuszcz 100 g")
        #expect(oil.unreadable.isEmpty)
        #expect(oil.food().isClean)
    }

    @Test func kilojoulesAndKilocaloriesCheckEachOther() throws {
        let wrongCalories = try read(text: "Wartość odżywcza w 100 g\nEnergia 544 kJ/180 kcal\nTłuszcz 8,1 g\nWęglowodany 8,3 g\nBiałko 5,2 g")
        #expect(flags(of: wrongCalories) == ["energy per 100 contradictsEnergy 130"])
        #expect(wrongCalories.unreadable.first?.unit == .kcal)
        // Without macronutrients nothing says which of the two is wrong, so both stay and the food carries a warning.
        let unknown = try read(text: "Wartość odżywcza w 100 g\nEnergia 544 kJ/180 kcal")
        #expect(unknown.unreadable.isEmpty)
        #expect(!unknown.food().isClean)
    }

    @Test func columnsOfOneTableCheckEachOther() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.45, "100 g"), (0.65, "30 g"))
        sheet.row((0.05, "Energia"), (0.45, "375 kcal"), (0.65, "113 kcal"))
        sheet.row((0.05, "Tłuszcz"), (0.45, "5,8 g"), (0.65, "17 g"))
        sheet.row((0.05, "Węglowodany"), (0.45, "6,1 g"), (0.65, "1,8 g"))
        sheet.row((0.05, "Białko"), (0.45, "72 g"), (0.65, "22 g"))
        let reading = LabelParser.read([sheet.image()])[0]
        #expect(flags(of: reading) == ["fat per 30 contradictsColumn 1.7"])
        #expect(summary(of: reading)[0] == "100 g: energy 375 kcal, fat 5.8 g, carbohydrate 6.1 g, protein 72 g")
    }

    // MARK: Several pictures

    private func front(_ name: String, _ net: String = "500 г") -> LabelSheet {
        var sheet = LabelSheet()
        sheet.text(name, scale: 1.8)
        sheet.gap()
        sheet.text(net, scale: 1.4)
        return sheet
    }

    private func back(_ protein: String = "5,2 г", name: String? = nil, net: String? = nil) -> LabelSheet {
        var sheet = LabelSheet()
        if let name { sheet.text(name) }
        if let net { sheet.text("Маса нетто: \(net)") }
        sheet.gap()
        sheet.row((0.05, "Поживна цінність"), (0.6, "на 100 г"))
        sheet.row((0.05, "Енергетична цінність"), (0.6, "544 кДж / 130 ккал"))
        sheet.row((0.05, "Білки"), (0.6, protein))
        sheet.row((0.05, "Жири"), (0.6, "8,1 г"))
        sheet.row((0.05, "Вуглеводи"), (0.6, "8,3 г"))
        return sheet
    }

    @Test func frontAndBackAreOneProduct() throws {
        let readings = LabelParser.read([front("Риба в томатному соусі").image("a"), back().image("b")])
        #expect(readings.count == 1)
        #expect(readings.first?.grouping == .complementary)
        #expect(readings.first?.imageIDs == ["a", "b"])

        let named = LabelParser.read([
            front("Риба в томатному соусі").image("a"), back(name: "Риба в томатному соусі, стерилізована").image("b"),
        ])
        #expect(named.map(\.grouping) == [.sharedText])

        let coded = LabelParser.read([
            front("Риба в томатному соусі").image("a", barcode: "4820000000017"), back().image("b", barcode: "4820000000017"),
        ])
        #expect(coded.map(\.grouping) == [.barcode])
        #expect(coded.first?.barcodes == ["4820000000017"])
        #expect(coded.first?.food().snapshot?.barcode == "4820000000017")
    }

    @Test func differentProductsStayApart() {
        let fish = front("Риба в томатному соусі")
        // Another name on the back.
        #expect(LabelParser.read([fish.image("a"), back(name: "Печиво вівсяне з родзинками").image("b")]).count == 2)
        // Another net weight.
        #expect(LabelParser.read([fish.image("a"), back(net: "240 г").image("b")]).count == 2)
        // Another barcode.
        #expect(LabelParser.read([
            fish.image("a", barcode: "4820000000017"), back().image("b", barcode: "5900000000015"),
        ]).count == 2)
        // Two nutrition panels that disagree, or two fronts, are two products.
        #expect(LabelParser.read([back().image("a"), back("9,9 г").image("b")]).count == 2)
        #expect(LabelParser.read([fish.image("a"), front("Печиво вівсяне").image("b")]).count == 2)
    }

    @Test func severalPacksInStrictPairs() {
        let images = [
            front("Риба в томатному соусі").image("1"), back().image("2"), front("Печиво вівсяне", "300 г").image("3"), back("9,9 г").image("4"),
        ]
        #expect(LabelParser.read(images).map(\.imageIDs) == [["1", "2"], ["3", "4"]])
        // With one picture missing nobody can tell which back belongs to which front.
        #expect(LabelParser.read(Array(images.dropLast())).count == 3)
    }

    @Test func theCallerCanSayThatItIsOneProduct() throws {
        let images = [back(net: "500 г").image("a"), back("5,7 г", net: "450 г").image("b")]
        #expect(LabelParser.read(images).count == 2)
        let readings = LabelParser.read(images, areSameProduct: true)
        #expect(readings.count == 1)
        let reading = try #require(readings.first)
        #expect(reading.grouping == .statedByCaller)
        // Neither value wins. Both are shown with the picture they came from.
        #expect(reading.packaging.netWeight == nil)
        #expect(reading.conflicts.map(\.field) == [.netWeight, .nutrient(.protein, basis: .per100g)])
        #expect(reading.conflicts.map { $0.claims.map(\.value) } == [[500, 450], ["5.2", "5.7"]])
        #expect(reading.conflicts.allSatisfy { $0.claims.map(\.evidence.imageID) == ["a", "b"] })
        let food = reading.food()
        #expect(food.snapshot?.nutrients[.protein] == nil)
        #expect(food.snapshot?.nutrients[.fat]?.value == "8.1")
        #expect(food.conflicts.count == 2)
        #expect(!food.isClean)
    }

    /// One picture is sharp where the other is not.
    @Test func aSecondPictureAnswersWhatTheFirstLeftOpen() throws {
        let images = [back("5,29").image("a"), back("5,2 г").image("b")]
        #expect(flags(of: LabelParser.read([images[0]])[0]) == ["protein per 100 unitReadAsDigit 5.2"])
        let reading = try #require(LabelParser.read(images, areSameProduct: true).first)
        #expect(reading.unreadable.isEmpty)
        #expect(reading.food().snapshot?.nutrients[.protein]?.value == "5.2")
    }

    @Test(arguments: [
        ("4820000000017", "4820000000017"), ("012345678905", "0012345678905"), ("4820000000018", nil), ("https://example.com", nil), ("", nil),
        ("٤٠٠٦٣٨١٣٣٣٩٣١", nil), ("96385074", "96385074"),
    ] as [(String, String?)])
    func barcodesNeedAValidCheckDigit(_ payload: String, _ expected: String?) {
        #expect(ProductCode.normalized(payload) == expected)
    }

    @Test func emptyAndUnrelatedPictures() {
        #expect(LabelParser.read([]).isEmpty)
        #expect(LabelParser.read([], areSameProduct: true).isEmpty)
        for text in ["", "   \n ", "???", "Чек № 123\nРазом 245,00 ₴"] {
            let readings = LabelParser.read([RecognizedImage(id: "x", text: text)])
            #expect(readings.count == 1)
            #expect(readings.first?.food().snapshot == nil)
            #expect(readings.first?.packaging == Packaging.none)
        }
    }
}
