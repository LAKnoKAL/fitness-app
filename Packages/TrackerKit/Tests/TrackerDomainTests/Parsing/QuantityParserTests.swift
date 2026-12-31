import Foundation
import Testing
@testable import TrackerDomain

@Suite struct QuantityParserTests {
    /// "2/3x1 package consumed": fraction, value, unit and role in one line, so a table of texts stays readable.
    private func summary(_ mention: QuantityMention) -> String {
        let quantity = mention.quantity
        var parts = [(quantity.fraction == 1 ? "" : quantity.fraction.canonicalText + "x") + quantity.value.canonicalText]
        if let low = quantity.low, let high = quantity.high { parts.append("(\(low)-\(high))") }
        parts.append(quantity.unit.rawValue)
        if let fill = quantity.fill { parts.append(fill.rawValue) }
        if quantity.state != .unknown { parts.append(quantity.state.rawValue) }
        if mention.role != .consumed { parts.append(mention.role.rawValue) }
        return parts.joined(separator: " ")
    }

    private func read(_ text: String) -> [String] { QuantityParser.parse(text).mentions.map(summary) }

    // MARK: Units

    @Test(arguments: [
        ("200 г", ["200 g"]), ("200г риби", ["200 g"]), ("0,5 кг курки", ["500 g"]), ("1,250 кг", ["1250 g"]),
        ("1 250 г", ["1250 g"]), ("1,250 г", ["1250 g"]), ("0,125 г", ["0.125 g"]), ("150 грамів рису", ["150 g"]),
        ("50 гр. сиру", ["50 g"]), ("500 мл молока", ["500 ml"]), ("1,5 л води", ["1500 ml"]), ("33 cl", ["330 ml"]),
        ("20 dag szynki", ["200 g"]), ("250 g", ["250 g"]), ("100 gramów", ["100 g"]), ("0.5 l mleka", ["500 ml"]),
        ("3 oz chicken", ["85.048569375 g"]), ("1 lb beef", ["453.59237 g"]),
        ("3 шт", ["3 piece"]), ("2 шматки піци", ["2 piece"]), ("2 скибки хліба", ["2 slice"]), ("4 слайси", ["4 slice"]),
        ("dwie kromki chleba", ["2 slice"]), ("3 szt.", ["3 piece"]), ("5 pieces", ["5 piece"]),
        ("2 порції", ["2 serving"]), ("1 porcja", ["1 serving"]), ("2 servings", ["2 serving"]),
        ("2 упаковки", ["2 package"]), ("3 банки тунця", ["3 package"]), ("1 пляшка", ["1 package"]),
        ("2 opak.", ["2 package"]), ("two packs", ["2 package"]), ("2 cans of tuna", ["2 package"]),
        ("2 ст. л. олії", ["2 tbsp"]), ("2 ст.л.", ["2 tbsp"]), ("3 столові ложки", ["3 tbsp"]), ("2 łyżki oliwy", ["2 tbsp"]),
        ("5 łyżek", ["5 tbsp"]), ("2 lyzki", ["2 tbsp"]), ("1 tbsp", ["1 tbsp"]), ("1 ч. л. меду", ["1 tsp"]),
        ("2 чайні ложки", ["2 tsp"]), ("3 łyżeczki", ["3 tsp"]), ("2 tsp", ["2 tsp"]), ("2 мірні ложки", ["2 scoop"]),
        ("1 скуп протеїну", ["1 scoop"]), ("2 scoops", ["2 scoop"]), ("2 miarki", ["2 scoop"]),
    ])
    func units(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected, "\(text): \(read(text))")
    }

    @Test(arguments: [
        ("2 млинці з маком", ["2 piece"]), ("3 яйця", ["3 piece"]), ("5 яєць", ["5 piece"]), ("6 смажених котлет", ["6 piece cooked"]),
        ("2 jajka", ["2 piece"]), ("5 pierogów", ["5 piece"]), ("2 bananas", ["2 piece"]), ("12 суші", ["12 piece"]),
        ("2 великі яйця", ["2 piece"]), ("0,5 банана", ["0.5 piece"]), ("млинці х2", ["2 piece"]), ("2-х яєць", ["2 piece"]),
    ])
    func aNumberBeforeAFoodCountsIt(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected, "\(text): \(read(text))")
    }

    /// The words between the number and the unit are the food.
    private static let compounds: [(String, [String], String)] = [
        ("2 tuna cans", ["2 package"], "tuna"), ("1 soup can", ["1 package"], "soup"), ("3 pizza slices", ["3 slice"], "pizza"),
        ("2 cheese sandwich packs", ["2 package"], "cheese sandwich"), ("half a tuna can", ["0.5x1 package"], "tuna"),
        ("1 yogurt cup", ["1 serving unclear"], "yogurt"), ("1 coke can 330 ml", ["1 package", "330 ml packageNet"], "coke"),
        ("2 yogurt containers of 170 g", ["2 package", "170 g unclear"], "yogurt"),
        ("2 cookie packs of 3", ["2 package", "3 piece perPackageCount"], "cookie"), ("2 protein scoops", ["2 scoop"], "protein"),
        ("2 eggs, bag of chips", ["2 piece", "1 package"], "eggs chips"), ("2 protein bars", ["2 piece"], "protein bars"),
        ("1 banana pack of nuts", ["1 piece", "1 package"], "banana nuts"),
    ]

    @Test(arguments: compounds)
    func englishCompounds(_ text: String, _ expected: [String], _ food: String) {
        let reading = QuantityParser.parse(text)
        #expect(reading.mentions.map(summary) == expected, "\(text): \(read(text))")
        #expect(reading.remainingText == food)
    }

    /// Dictated notes have no commas.
    @Test(arguments: [
        ("I had 1 banana can you add it", ["1 piece"]), ("1 banana can I log it", ["1 piece"]), ("1 egg can be added", ["1 piece"]),
        ("half banana can you save that", ["0.5x1 piece"]), ("1 tuna can for lunch", ["1 package"]),
        ("1 tuna can and 2 eggs", ["1 package", "2 piece"]), ("I ate 1 tuna can yesterday", ["1 package"]),
        ("2 tuna packs eaten", ["2 package"]),
    ])
    func canIsAlsoAVerb(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected, "\(text): \(read(text))")
    }

    /// "200 курки" is missing its unit. It is not two hundred chickens and not silently grams either.
    @Test func aNumberWithoutAUnitStaysBare() {
        for (text, value) in [("200", 200), ("200 курки", 200), ("150 рису", 150), ("З'їв 200", 200), ("5 рису", 5), ("200.", 200)] {
            let reading = QuantityParser.parse(text)
            #expect(reading.mentions.isEmpty && reading.bareNumbers.map(\.value) == [Rational(value)], "\(text)")
        }
        #expect(QuantityParser.parse("150-200").bareNumbers.first?.high == 200)
        #expect(QuantityParser.parse("Не 200, а 150").bareNumbers.map(\.value) == [150])
    }

    @Test(arguments: [
        "245 ₴", "239 грн", "239 гривень", "45 zł", "45,00 zł", "€12", "12 €", "$5.50", "PLN 45", "150-200 грн", "245 ₴/порція",
        "0,2%", "2,5 відсотка", "14:30", "о 8 ранку", "25 грудня", "25.12", "30 хвилин", "500 мг магнію", "350 ккал",
        "1500 kJ", "5000 кроків", "2 рази", "3 дні тому", "вітамін B12", "Омега-3", "7up", "3в1", "№5", "25-й", "8 fl oz",
        "2 десертні ложки", "весь день", "whole milk", "Coca-Cola 0", "за порцію", "скибки хліба", "добрий день", "", "...",
        "все добре", "півень", "північ",
    ])
    func notAQuantity(_ text: String) {
        let reading = QuantityParser.parse(text)
        #expect(reading.mentions.isEmpty, "\(text): \(reading.mentions.map(summary))")
        #expect(reading.bareNumbers.isEmpty, "\(text): \(reading.bareNumbers)")
    }

    @Test func aPriceNextToAWeight() {
        #expect(read("Скляна курка 350 г 245 ₴") == ["350 g"])
        #expect(read("239 ₴, 300 г") == ["300 g"])
        #expect(read("245₴ 2 порції") == ["2 serving"])
        #expect(read("245 ₴ за 100 г") == ["100 g context"])
    }

    // MARK: Numbers in words

    @Test func numberWords() {
        let ukrainian = "один два три чотири п'ять шість сім вісім дев'ять десять одинадцять дванадцять"
        let english = "one two three four five six seven eight nine ten eleven twelve"
        let polish = "jedna dwie trzy cztery pięć sześć siedem osiem dziewięć dziesięć jedenaście dwanaście"
        for (words, unit) in [(ukrainian, "шт"), (english, "pieces"), (polish, "szt.")] {
            for (index, word) in words.split(separator: " ").enumerated() {
                #expect(read("\(word) \(unit)") == ["\(index + 1) piece"], "\(word)")
            }
        }
        #expect(read("дві порції") == ["2 serving"] && read("трьох котлет") == ["3 piece"])
    }

    /// Reading only the last word of a compound number would turn 25 g into 5 g.
    @Test func compoundNumberWordsStayWhole() {
        #expect(read("двадцять п'ять грамів") == ["25 g"])
        #expect(read("сто п'ятдесят грам") == ["150 g"])
        #expect(read("двісті грам курки") == ["200 g"])
        #expect(read("twenty-five grams") == ["25 g"])
        #expect(read("two hundred and fifty ml") == ["250 ml"])
        #expect(read("sto pięćdziesiąt gramów") == ["150 g"])
        #expect(read("тисяча двісті мл") == ["1200 ml"])
    }

    // MARK: Fractions

    @Test(arguments: [
        ("половину пачки", ["1/2x1 package"]), ("пів пачки", ["1/2x1 package"]), ("півпачки", ["1/2x1 package"]),
        ("1/2 пачки", ["1/2x1 package"]), ("½ порції", ["1/2x1 serving"]), ("третина упаковки", ["1/3x1 package"]),
        ("чверть упаковки", ["1/4x1 package"]), ("дві третини упаковки", ["2/3x1 package"]), ("2/3 упаковки", ["2/3x1 package"]),
        ("три чверті порції", ["3/4x1 serving"]), ("одна третя порції", ["1/3x1 serving"]),
        ("half a pack", ["1/2x1 package"]), ("half of the pack", ["1/2x1 package"]), ("a third of the pack", ["1/3x1 package"]),
        ("two thirds of a serving", ["2/3x1 serving"]), ("three quarters of the pack", ["3/4x1 package"]),
        ("pół opakowania", ["1/2x1 package"]), ("ćwierć opakowania", ["1/4x1 package"]), ("dwie trzecie porcji", ["2/3x1 serving"]),
        ("півтори порції", ["1.5 serving"]), ("półtorej porcji", ["1.5 serving"]), ("1½ ложки", ["1.5 tbsp"]),
        ("1 1/2 servings", ["1.5 serving"]), ("one and a half servings", ["1.5 serving"]), ("2 з половиною порції", ["2.5 serving"]),
        ("dwa i pół opakowania", ["2.5 package"]), ("0,5 порції", ["0.5 serving"]),
        ("пів кіло картоплі", ["500 g"]), ("півлітра молока", ["500 ml"]), ("пів-літра", ["500 ml"]), ("1/2 кг", ["500 g"]),
        ("1/3 чайної ложки", ["1/3x1 tsp"]),
        ("половину від 500 мл", ["1/2x500 ml"]), ("half of 500 ml", ["1/2x500 ml"]), ("третину з 300 г", ["1/3x300 g"]),
        ("pół z 500 ml", ["1/2x500 ml"]),
    ])
    func fractions(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected.map { $0.replacingOccurrences(of: "1/2x", with: "0.5x").replacingOccurrences(of: "1/4x", with: "0.25x").replacingOccurrences(of: "3/4x", with: "0.75x") }, "\(text)")
    }

    /// "2 з 3" is exactly two thirds. What it is two thirds of stays open.
    @Test func twoOfThree() {
        for text in ["2 з 3", "2 із 3", "2 of 3", "2 out of 3", "2 z 3", "два з трьох", "two of three", "2/3", "дві третини"] {
            let mention = QuantityParser.parse(text).mentions
            #expect(mention.count == 1 && mention.first?.quantity.fraction == Rational(2, 3), "\(text)")
            #expect(mention.first?.quantity.value == 1 && mention.first?.alternativeUnits.contains(.package) == true, "\(text)")
        }
        #expect(read("2 з 3 в упаковці") == ["2/3x1 package", "3 piece perPackageCount"])
        for text in ["2 з 8 шматків піци", "піца 2 шматки з 8", "2 slices of 8"] {
            #expect(read(text) == ["0.25x1 serving"], "\(text): \(read(text))")
        }
        // Another "з": pancakes with three spoons of sour cream.
        #expect(read("2 з 3 ложками сметани") == ["2 piece", "3 tbsp"] || read("2 з 3 ложками сметани") == ["3 tbsp"])
        #expect(read("200 г з 500 г") == ["200 g", "500 g packageNet"])
    }

    @Test(arguments: ["половину", "половину борщу", "half", "połowę", "Половину випив ввечері"])
    func halfOfSomethingUnnamed(_ text: String) {
        let mention = QuantityParser.parse(text).mentions.first
        #expect(mention?.quantity.fraction == Rational(1, 2) && mention?.quantity.unit == .serving, "\(text)")
        #expect(mention?.alternativeUnits == [.package, .piece, .batch], "\(text)")
    }

    @Test func halfOfAPiece() {
        for text in ["пів банана", "half a banana", "pół banana", "пів'яблука"] {
            #expect(read(text) == ["0.5x1 piece"], "\(text)")
        }
    }

    @Test(arguments: [
        ("всю порцію", "1 serving"), ("цілу упаковку", "1 package"), ("цілу", "1 serving"), ("весь", "1 serving"),
        ("the whole pack", "1 package"), ("whole", "1 serving"), ("cała porcja", "1 serving"), ("cała", "1 serving"),
        ("все з'їв", "1 serving"), ("скляну курку всю порцію", "1 serving"), ("цілий банан", "1 serving"),
    ])
    func wholeThings(_ text: String, _ expected: String) {
        #expect(read(text) == [expected], "\(text): \(read(text))")
    }

    @Test func singularMeansOneAndPluralStaysUnknown() {
        #expect(read("скибка хліба") == ["1 slice"] && read("порцію борщу") == ["1 serving"])
        #expect(read("a slice of bread") == ["1 slice"] && read("łyżeczka miodu") == ["1 tsp"])
        #expect(read("кіло картоплі") == ["1000 g"])
        #expect(read("скибки хліба").isEmpty && read("на порцію").isEmpty && read("z paczki").isEmpty)
    }

    // MARK: Ranges

    @Test(arguments: [
        ("150-200 г", "175 (150-200) g"), ("150–200 г рису", "175 (150-200) g"), ("від 150 до 200 г", "175 (150-200) g"),
        ("from 150 to 200 g", "175 (150-200) g"), ("od 150 do 200 g", "175 (150-200) g"), ("1-2 ст. л.", "1.5 (1-2) tbsp"),
        ("0,5-1 кг", "750 (500-1000) g"), ("дві-три скибки", "2.5 (2-3) slice"), ("2 або 3 млинці", "2.5 (2-3) piece"),
        ("200-150 г", "175 (150-200) g unclear"),
    ])
    func ranges(_ text: String, _ expected: String) {
        #expect(read(text) == [expected], "\(text): \(read(text))")
    }

    // MARK: Spoons

    /// S07: teaspoons with a large heap. The tablespoon calibration must not be reused.
    @Test func heapedTeaspoonsNeedTheirOwnCalibration() throws {
        let mention = try #require(QuantityParser.parse("6 чайних ложок з великою гіркою").mentions.first)
        #expect(mention.quantity == EnteredQuantity(6, .teaspoon, fill: .largeHeap, originalText: "6 чайних ложок з великою гіркою"))
        var powder = Sample.powder
        powder.calibrations = [SpoonCalibration(unit: .tablespoon, fill: .largeHeap, equals: Measure(12, .gram), origin: .weighedByUser)]
        #expect(QuantityResolver.resolve(mention.quantity, for: powder)
            == .failure(.missing(.spoonCalibration(.teaspoon, .largeHeap))))
        #expect(mention.alternativeUnits.isEmpty)
    }

    @Test func onlyTheMeasureIsCorrected() {
        let expected = QuantityReading.UnitCorrection(from: .tablespoon, to: .teaspoon, range: "".startIndex..<"".endIndex)
        for text in ["Чайні, не столові", "Не столові, а чайні", "teaspoons, not tablespoons", "łyżeczki, nie łyżki"] {
            let reading = QuantityParser.parse(text)
            #expect(reading.unitCorrection?.from == expected.from && reading.unitCorrection?.to == expected.to, "\(text)")
            #expect(reading.mentions.isEmpty, "\(text)")
        }
        let both = QuantityParser.parse("6 чайних, не столових")
        #expect(both.mentions.map(summary) == ["6 tsp"] && both.unitCorrection?.to == .teaspoon)
        #expect(QuantityParser.parse("не з'їв 2 ложки").unitCorrection == nil)
        #expect(QuantityParser.parse("не столові").unitCorrection == nil)
        #expect(QuantityParser.parse("їв у столовій").mentions.isEmpty)
    }

    @Test(arguments: [
        ("ложка з гіркою", SpoonCalibration.Fill.heaped), ("2 ч. л. з верхом", .heaped), ("чайна ложка без гірки", .level),
        ("2 рівні столові ложки", .level), ("heaped teaspoon", .heaped), ("2 level scoops", .level),
        ("łyżka z czubkiem", .heaped), ("płaska łyżeczka", .level), ("2 ложки какао з великою гіркою", .largeHeap),
        ("łyżka z dużą górką", .largeHeap),
    ])
    func spoonFill(_ text: String, _ fill: SpoonCalibration.Fill) {
        #expect(QuantityParser.parse(text).mentions.first?.quantity.fill == fill, "\(text)")
    }

    @Test func aPlainSpoonIsAmbiguous() {
        let spoon = QuantityParser.parse("2 ложки цукру").mentions.first
        #expect(spoon?.quantity.unit == .tablespoon && spoon?.alternativeUnits == [.teaspoon] && spoon?.quantity.fill == nil)
        #expect(QuantityParser.parse("2 łyżki cukru").mentions.first?.alternativeUnits == [])
    }

    // MARK: What an amount refers to

    @Test(arguments: [
        ("500 г упаковка", ["500 g packageNet"]), ("упаковка 500 г", ["500 g packageNet"]), ("500-грамова упаковка", ["500 g packageNet"]),
        ("пачка рису 90 г", ["90 g packageNet"]), ("500 г в упаковці", ["500 g packageNet"]), ("opakowanie 500 g", ["500 g packageNet"]),
        ("pack of 500 g", ["500 g packageNet"]), ("в 1 упаковці 500 г", ["500 g packageNet"]), ("упаковка: 500 г", ["500 g packageNet"]),
        ("з'їв упаковку 500 г", ["1 package", "500 g packageNet"]), ("половину пачки 500 г", ["0.5x1 package", "500 g packageNet"]),
        ("з'їв 200 г з упаковки 500 г", ["200 g", "500 g packageNet"]), ("пачка 500 г, з'їв 200 г", ["500 g packageNet", "200 g"]),
        ("2 пачки рису по 90 г", ["2 package", "90 g packageNet"]), ("200 г з упаковки", ["200 g"]),
        // Not clear enough to choose: total or each, pack or portion, eaten or left.
        ("Риба 500 г, упаковка", ["500 g unclear"]), ("2 котлети 160 г", ["2 piece", "160 g unclear"]),
        ("2 пачки рису 180 г", ["2 package", "180 g unclear"]), ("з'їв з упаковки 500 г", ["500 g unclear"]),
        ("склянка молока", ["1 serving unclear"]), ("2 тарілки супу", ["2 serving unclear"]),
        ("залишив 50 г", ["50 g unclear"]), ("з 300 г з'їв 200", ["300 g unclear"]), ("рис на 4 порції", ["4 serving unclear"]),
    ])
    func packOrPortion(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected, "\(text): \(read(text))")
    }

    @Test(arguments: [
        ("3 котлети по 80 г", ["3 piece", "80 g each"]), ("2 порції по 200 г", ["2 serving", "200 g each"]),
        ("порція борщу 350 г", ["1 serving", "350 g each"]), ("1 банан 120 г", ["1 piece", "120 g each"]),
        ("1 скуп (30 г)", ["1 scoop", "30 g each"]), ("2х150 г", ["2 piece", "150 g each"]), ("150 г х 2", ["150 g each", "2 piece"]),
        ("1 тост 20 г масла", ["1 piece", "20 g"]), ("3 oz (85 g) chicken", ["85.048569375 g", "85 g context"]),
        ("200 г (половина пачки)", ["200 g", "0.5x1 package context"]), ("130 ккал на 100 г, з'їв 200 г", ["100 g context", "200 g"]),
        ("375 kcal/100 g", ["100 g context"]), ("склянка молока 250 мл", ["250 ml"]), ("2 склянки по 250 мл", ["500 ml"]),
        ("2 рази по 200 мл", ["400 ml"]), ("йогурт 2 по 150 г", ["2 piece", "150 g each"]),
        ("1 мірна ложка 30 г на 300 мл води", ["1 scoop", "30 g each", "300 ml"]),
        ("не 200 г, а 150 г", ["200 g context", "150 g"]), ("заміни 200 г на 150 г", ["200 g context", "150 g"]),
    ])
    func sizesAndRepeats(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected, "\(text): \(read(text))")
    }

    /// People put a comma between a count and the size of one. Two amounts of the same food must not become two foods.
    private static let sizesOfOne: [(String, [String])] = [
        ("2 котлети, по 80 г", ["2 piece", "80 g each"]), ("2 котлети, кожна по 80 г", ["2 piece", "80 g each"]),
        ("2 котлети. Кожна котлета 80 г", ["2 piece", "80 g each"]), ("2 котлети (кожна 80 г)", ["2 piece", "80 g each"]),
        ("2 котлети, вага кожної 80 г", ["2 piece", "80 g each"]), ("3 jajka, każde waży 60 g", ["3 piece", "60 g each"]),
        ("3 cutlets, each 80 g", ["3 piece", "80 g each"]), ("3 cutlets, 80 g each", ["3 piece", "80 g each"]),
        ("3 cutlets 80 g each and 100 g rice", ["3 piece", "80 g each", "100 g"]), ("1 банан, 120 г", ["1 piece", "120 g each"]),
        ("2 котлети, 160 г", ["2 piece", "160 g unclear"]), ("2 котлети, разом 160 г", ["2 piece", "160 g"]),
        ("2 cutlets 160 g in total", ["2 piece", "160 g"]), ("в упаковці 6 шт, разом 500 г", ["6 piece perPackageCount", "500 g unclear"]),
        ("2 packs, 80 g each", ["2 package", "80 g packageNet"]), ("2 упаковки, по 3 шт", ["2 package", "3 piece perPackageCount"]),
        ("2 packs, 3 each", ["2 package", "3 piece perPackageCount"]), ("2 порції, по 3 млинці", ["2 serving", "3 piece each"]),
        ("2 склянки молока, кожна по 200 мл", ["400 ml"]), ("склянка молока, 250 мл", ["250 ml"]),
        ("1 ложка цукру, 10 г", ["1 tbsp", "10 g each"]), ("1 упаковка, 200 г", ["1 package", "200 g packageNet"]),
        ("2 пачки рису, 180 г", ["2 package", "180 g unclear"]),
        // The answer to "how much does one weigh?"
        ("кожна 80 г", ["80 g each"]), ("each cutlet is 80 g", ["80 g each"]), ("у кожній 80 г", ["80 g packageNet"]),
    ]

    @Test(arguments: sizesOfOne)
    func sizeBehindAComma(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected, "\(text): \(read(text))")
    }

    /// These amounts look the same but belong to something else.
    private static let separateAmounts: [(String, [String])] = [
        ("2 котлети, рис по 100 г", ["2 piece", "100 g"]), ("2 котлети, по 100 г рису", ["2 piece", "100 g"]),
        ("2 cutlets, 3 eggs each", ["2 piece", "3 piece"]), ("по 2 котлети, по 3 млинці", ["2 piece", "3 piece"]),
        ("склянка молока, 1 банан, 120 г", ["1 serving unclear", "1 piece", "120 g each"]),
        ("2 котлети, на обід 200 г", ["2 piece", "200 g"]), ("2 cutlets, 100 g of the rice", ["2 piece", "100 g"]),
        ("1 банан, з'їв 120 г", ["1 piece", "120 g"]), ("2 яйця і 100 г", ["2 piece", "100 g"]),
        ("кава, 1 ложка цукру, 200 мл", ["1 tbsp", "200 ml"]), ("200 г рису, по 80 г", ["200 g", "80 g"]),
        ("each day 200 g rice", ["200 g"]), ("200 g each day", ["200 g"]), ("200 г рису кожен день", ["200 g"]),
        ("кожного разу 200 г", ["200 g"]),
    ]

    @Test(arguments: separateAmounts)
    func notTheSizeOfWhatCameBefore(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected, "\(text): \(read(text))")
    }

    /// The weight of a second food must not become the content of the first food's pack.
    private static let secondFoods: [(String, [String])] = [
        ("1 пачка рису з 200 г курки", ["1 package", "200 g"]), ("1 can of tuna with 100 g rice", ["1 package", "100 g"]),
        ("1 pack of rice with 200 g of chicken", ["1 package", "200 g"]), ("1 тост з 20 г Nutella", ["1 piece", "20 g"]),
        ("1 portion of rice with 200 g of chicken", ["1 serving", "200 g"]),
        ("a glass of milk with 30 g of oats", ["1 serving unclear", "30 g"]),
        ("йогурт 150 г з 30 г граноли", ["150 g", "30 g"]), ("йогурт 150 г з 200 г ягід", ["150 g", "200 g"]),
        ("150 г з 30 г граноли", ["150 g", "30 g"]), ("банка тунця 100 г рису", ["100 g unclear"]),
        // Here the second amount does describe the pack.
        ("пачка сиру 200 г Комо", ["200 g packageNet"]), ("пачка рису 90 г вареного", ["90 g cooked packageNet"]),
        ("упаковка з 500 г рису", ["500 g packageNet"]), ("200 г з 500 г", ["200 g", "500 g packageNet"]),
        ("з'їв 200 г з 500 г рису", ["200 g", "500 g packageNet"]),
    ]

    @Test(arguments: secondFoods)
    func aSecondFoodKeepsItsWeight(_ text: String, _ expected: [String]) {
        #expect(read(text) == expected, "\(text): \(read(text))")
    }

    @Test func wordsAboutWeightAreNotFood() {
        for text in ["3 eggs, each weighs 60 g", "3 eggs, 180 g in total", "3 eggs, weight of each 60 g"] {
            #expect(QuantityParser.parse(text).remainingText == "eggs", "\(text)")
        }
        #expect(QuantityParser.parse("сиркова маса 100 г").remainingText == "сиркова маса")
        #expect(QuantityParser.parse("3 zdjęcia").mentions.isEmpty)
    }

    @Test(arguments: [
        "по 3 в упаковці", "3 шт. в упаковці", "в упаковці 3", "в упаковці по 3 шт", "у пачці 3 млинці", "упаковка 3 шт", "3 шт/уп",
        "3 szt. w opakowaniu", "po 3 w opakowaniu", "w opakowaniu 3 szt.", "pack of 3", "3 per pack", "3 in a pack", "3-pack",
        "по три штуки в пачці",
    ])
    func piecesPerPackage(_ text: String) {
        let reading = QuantityParser.parse(text)
        #expect(reading.piecesPerPackage == 3, "\(text)")
        #expect(reading.mentions.allSatisfy { $0.role == .perPackageCount }, "\(text): \(read(text))")
    }

    @Test(arguments: [
        "2 упаковки млинців, у кожній по 3 шт", "2 paczki naleśników, w każdej 3 szt.", "2 pancake packs, 3 in each",
        "2 упаковки млинців, у кожній 3",
    ])
    func piecesInEachOfSeveralPacks(_ text: String) {
        #expect(read(text) == ["2 package", "3 piece perPackageCount"], "\(text): \(read(text))")
    }

    /// The pancake example: two of three from each pack, and no weight is invented.
    @Test func pancakes() throws {
        let reading = QuantityParser.parse("2 млинці з маком, 2 з сиром, по 3 в упаковці")
        #expect(reading.mentions.map(summary) == ["2 piece", "2 piece", "3 piece perPackageCount"])
        let pieces = try #require(reading.piecesPerPackage)
        var pancake = Sample.food("Млинці з маком", [394, "6.3", "25.3", "35.3"], packaging: Packaging(pieces: pieces))
        #expect(QuantityResolver.resolve(reading.mentions[0].quantity, for: pancake) == .failure(.missing(.packageNetContent)))
        pancake.packaging.netWeight = 300
        #expect(try QuantityResolver.resolve(reading.mentions[0].quantity, for: pancake).get().amount == 200)
        #expect(read("З'їв 2 млинці в упаковці по 3") == ["2 piece", "3 piece perPackageCount"])
        #expect(QuantityParser.parse("по 3 в упаковці, ні, по 4 в упаковці").piecesPerPackage == nil)
    }

    /// S03: the pack says 500 g, the person says 200 g. Only the second is eaten.
    @Test func netWeightIsNotEaten() {
        #expect(read("500 г упаковка").allSatisfy { !$0.hasSuffix(" g") })
        let later = QuantityParser.parse("200 г").mentions
        #expect(later.map(\.role) == [.consumed] && later.first?.quantity.value == 200)
    }

    // MARK: Milk

    @Test func fatPercentageIsAHintNotAnAmount() {
        let milk = QuantityParser.parse("Молоко було 0,2%, 500 мл")
        #expect(milk.fatPercentage == "0.2" && milk.mentions.map(summary) == ["500 ml"])
        #expect(QuantityParser.parse("молоко 500 мл, 2,5%").fatPercentage == "2.5")
        #expect(QuantityParser.parse("mleko 3,2% 200 ml").fatPercentage == "3.2")
        #expect(QuantityParser.parse("жирність 1 %").fatPercentage == 1)
        let mixed = QuantityParser.parse("Молоко 2,5% 200 мл і шоколад 70% 20 г")
        #expect(mixed.percentages.map(\.isFat) == [true, false] && mixed.fatPercentage == "2.5")
        #expect(mixed.mentions.map(summary) == ["200 ml", "20 g"])
        #expect(QuantityParser.parse("100% сік").fatPercentage == nil)
        #expect(QuantityParser.parse("0,2%").percentages.map(\.isFat) == [false])
    }

    // MARK: State and wording

    @Test func rawAndCookedFollowTheFood() {
        #expect(read("200 г вареного рису і 150 г сирої курки") == ["200 g cooked", "150 g raw"])
        #expect(read("Варений рис 150 г, сира курка 200 г") == ["150 g cooked", "200 g raw"])
        #expect(read("100 г вареного рису 20 г масла") == ["100 g cooked", "20 g"])
        #expect(read("100 g ugotowanego ryżu") == ["100 g cooked"] && read("100 g dry pasta") == ["100 g raw"])
        #expect(read("тунець без рідини 130 г") == ["130 g drained"])
        #expect(read("200 г сиру") == ["200 g"], "Cheese is not raw")
        #expect(read("6 вареників") == ["6 piece"], "Dumplings are not a state")
    }

    @Test func approximateAmounts() {
        for text in ["близько 200 г", "~200 г", "приблизно 200 г", "about 200 g", "ok. 200 g", "około 200 g"] {
            let mention = QuantityParser.parse(text).mentions.first
            #expect(mention?.isApproximate == true && mention?.quantity.value == 200, "\(text)")
        }
        #expect(QuantityParser.parse("200 г").mentions.first?.isApproximate == false)
    }

    @Test func rangesAndOriginalTextPointIntoTheSource() {
        let text = "Вчора з’їв 200 г риби, 2\u{00A0}ст.\u{00A0}л. олії"
        let mentions = QuantityParser.parse(text).mentions
        #expect(mentions.map { String(text[$0.range]) } == ["200 г", "2\u{00A0}ст.\u{00A0}л"])
        #expect(mentions.map(\.quantity.originalText) == mentions.map { String(text[$0.range]) })
        #expect(QuantityParser.parse(text).remainingText == "риби олії")
    }

    @Test func remainingTextNamesTheFood() {
        func left(_ text: String) -> String { QuantityParser.parse(text).remainingText }
        #expect(left("Вчора на обід з'їв 200 г риби в томатному соусі") == "риби в томатному соусі")
        #expect(left("2 млинці з маком") == "млинці з маком")
        #expect(left("скляну курку всю порцію 245 ₴") == "скляну курку")
        #expect(left("молоко 0,2% 500 мл") == "молоко")
        #expect(left("6 чайних ложок какао з великою гіркою") == "какао")
        #expect(left("рис з овочами (без олії) 300 г") == "рис з овочами без олії")
        #expect(left("йогурт, в упаковці 4 шт по 125 г") == "йогурт")
        #expect(left("I had 2 eggs for breakfast") == "eggs")
        #expect(left("було не 200 г, а 250 г").isEmpty)
    }

    @Test func theRestIsReported() {
        let text = "Половину випив ввечері, решту доп'ю завтра"
        let reading = QuantityParser.parse(text)
        #expect(reading.mentions.map(\.quantity.fraction) == [Rational(1, 2)])
        #expect(reading.remainders.map { String(text[$0]) } == ["решту"])
    }

    @Test func datesAndTimesStayOutOfAMixedNote() {
        #expect(read("Вчора о 14:30 з'їв 2 млинці і 150 г сиру за 45,50 грн") == ["2 piece", "150 g"])
        #expect(read("25.12 о 8 ранку 200 г вівсянки") == ["200 g"])
        #expect(read("1. Риба 200 г\n2. Рис 150 г") == ["200 g", "150 g"])
    }

    // MARK: Properties

    /// Any amount in any unit comes back exactly, whatever the language and the text around it.
    @Test func writtenAmountsComeBackExactly() {
        var generator = SeededGenerator(seed: 11)
        let units: [(String, MeasureUnit, Rational)] = [
            ("г", .gram, 1), ("g", .gram, 1), ("кг", .gram, 1000), ("мл", .milliliter, 1), ("l", .milliliter, 1000),
            ("oz", .gram, "28.349523125"), ("шт", .piece, 1), ("порції", .serving, 1), ("opakowania", .package, 1),
            ("ст. л.", .tablespoon, 1), ("łyżeczki", .teaspoon, 1), ("scoops", .scoop, 1),
        ]
        let frames = ["%@", "з'їв %@ каші", "Zjadłem %@ wczoraj", "I had %@, thanks", "обід: %@", "%@ за 99,90 грн", "(%@)"]
        for _ in 0..<600 {
            let tenths = Int.random(in: 1...9999, using: &generator)
            let value = Rational(tenths, 10)
            let unit = units.randomElement(using: &generator)!
            let written = value.canonicalText.replacingOccurrences(of: ".", with: Bool.random(using: &generator) ? "," : ".")
            let text = frames.randomElement(using: &generator)!.replacingOccurrences(of: "%@", with: "\(written) \(unit.0)")
            let mentions = QuantityParser.parse(text).mentions
            #expect(mentions.count == 1, "\(text)")
            #expect(mentions.first?.quantity.value == value * unit.2 && mentions.first?.quantity.unit == unit.1, "\(text)")
            #expect(mentions.first?.role == .consumed, "\(text)")
        }
    }

    /// Random junk must neither crash nor produce a negative or empty range.
    @Test func arbitraryTextIsSafe() {
        var generator = SeededGenerator(seed: 3)
        let pieces = ["2", "3/4", "½", "0,2", "%", "г", "ст", ".", "л", "по", "в", "упаковці", "з", "x", "(", ")", "-", ",", "пів",
                      "половину", "₴", "грн", "не", "о", "8", ":", "30", "a", "half", "of", "pack", "\n", "з'їв", "сиру", "і", "до",
                      "🍕", "е\u{0301}", "\u{00AD}", "1 000", "двадцять", "п'ять", "0", "/", "весь", "решту", "ago", "тому"]
        for _ in 0..<3000 {
            let count = Int.random(in: 1...12, using: &generator)
            let text = (0..<count).map { _ in pieces.randomElement(using: &generator)! }.joined(separator: Bool.random(using: &generator) ? " " : "")
            let reading = QuantityParser.parse(text)
            for mention in reading.mentions {
                #expect(!mention.range.isEmpty && !mention.quantity.value.isNegative, "\(text)")
                #expect(mention.quantity.originalText == String(text[mention.range]), "\(text)")
                if let low = mention.quantity.low, let high = mention.quantity.high {
                    #expect(low <= mention.quantity.value && mention.quantity.value <= high, "\(text)")
                }
            }
            _ = MomentParser.parse(text, now: at("2026-12-21", "20:00"), calendar: kyiv)
        }
    }
}
