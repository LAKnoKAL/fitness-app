import Foundation
import Testing
@testable import TrackerDomain

/// "100 g: energy 544 kJ, fat 8.1 g; 30 g: fat 2.4 g"
func summary(of reading: LabelReading) -> [String] {
    reading.panels.map { panel in
        let basis = panel.basis.map { "\($0.amount) \($0.unit.rawValue)" } ?? "?"
        let state = panel.state == .unknown ? "" : " \(panel.state.rawValue)"
        let facts = panel.facts.map { fact in
            let sign = fact.qualifier == .lessThan ? "<" : fact.qualifier == .approximate ? "~" : ""
            let form = fact.form.map { " \($0.rawValue)" } ?? ""
            return "\(fact.nutrient.rawValue) \(sign)\(fact.value?.canonicalText ?? "nil") \(fact.unit.rawValue)\(form)"
        }
        return "\(basis)\(state): " + facts.joined(separator: ", ")
    }
}

func flags(of reading: LabelReading) -> [String] {
    reading.unreadable.map { field in
        guard case .nutrient(let nutrient, let basis) = field.field else { return "\(field.field)" }
        let suggestion = field.suggestion.map { " \($0.canonicalText)" } ?? ""
        return "\(nutrient.rawValue)\(basis.map { " per \($0.amount)" } ?? "") \(field.reason.rawValue)\(suggestion)"
    }
}

@Suite struct LabelPanelTests {
    private func read(_ sheet: LabelSheet, tilt: Double = 0) throws -> LabelReading {
        let readings = LabelParser.read([sheet.image(tilt: tilt)])
        return try #require(readings.count == 1 ? readings[0] : nil)
    }

    private func read(text: String) throws -> LabelReading {
        try #require(LabelParser.read([RecognizedImage(id: "img-1", text: text)]).first)
    }

    // MARK: Tables

    static let polish: LabelSheet = {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.45, "100 g"), (0.62, "porcja (30 g)"), (0.85, "% RWS*"))
        sheet.row((0.05, "Wartość energetyczna"), (0.45, "1580 kJ /"), (0.62, "474 kJ /"), (0.85, "6%"))
        sheet.row((0.45, "375 kcal"), (0.62, "113 kcal"))
        sheet.row((0.05, "Tłuszcz"), (0.45, "5,8 g"), (0.62, "1,7 g"), (0.85, "2%"))
        sheet.row((0.05, "w tym kwasy tłuszczowe"))
        sheet.row((0.05, "nasycone"), (0.45, "2,1 g"), (0.62, "0,6 g"), (0.85, "3%"))
        sheet.row((0.05, "Węglowodany"), (0.45, "6,1 g"), (0.62, "1,8 g"), (0.85, "1%"))
        sheet.row((0.05, "w tym cukry"), (0.45, "4,9 g"), (0.62, "1,5 g"), (0.85, "2%"))
        sheet.row((0.05, "Błonnik"), (0.45, "<0,5 g"), (0.62, "<0,5 g"), (0.85, "-"))
        sheet.row((0.05, "Białko"), (0.45, "72 g"), (0.62, "22 g"), (0.85, "43%"))
        sheet.row((0.05, "Sól"), (0.45, "0,62 g"), (0.62, "0,19 g"), (0.85, "3%"))
        sheet.text("*RWS - Referencyjna wartość spożycia dla przeciętnej osoby", "dorosłej (8400 kJ/2000 kcal)")
        return sheet
    }()
    static let polishColumns = [
        "100 g: energy 1580 kJ, energy 375 kcal, fat 5.8 g, saturated_fat 2.1 g, carbohydrate 6.1 g, sugars 4.9 g, "
            + "fiber <0.5 g, protein 72 g, salt 0.62 g",
        "30 g: energy 474 kJ, energy 113 kcal, fat 1.7 g, saturated_fat 0.6 g, carbohydrate 1.8 g, sugars 1.5 g, "
            + "fiber <0.5 g, protein 22 g, salt 0.19 g",
    ]

    /// A picture taken at an angle moves the right column by more than a row.
    @Test(arguments: [0, 0.03, -0.03, 0.08, -0.08, 0.15, -0.15])
    func polishTableWithTwoColumnsAndPercentages(_ tilt: Double) throws {
        let reading = try read(Self.polish, tilt: tilt)
        #expect(summary(of: reading) == Self.polishColumns)
        #expect(reading.unreadable.isEmpty)
        #expect(reading.conflicts.isEmpty)
        #expect(reading.packaging == Packaging(servingSize: Measure(30, .gram)))
        #expect(reading.panels.allSatisfy { $0.carbohydrateConvention == .available })
    }

    @Test func realRecognitionOfATiltedLabel() throws {
        let reading = try #require(LabelParser.read([RecognizedLabel.powder]).first)
        #expect(summary(of: reading) == Self.polishColumns)
        #expect(reading.unreadable.isEmpty && reading.conflicts.isEmpty)
        #expect(reading.packaging == Packaging(netWeight: 700, servings: 23, servingSize: Measure(30, .gram)))
        #expect(reading.names.map(\.text) == ["PROTEINA SERWATKOWA"])
        #expect(reading.dairy == .explicit)
    }

    @Test func realRecognitionWithAMisreadDigit() throws {
        let reading = try #require(LabelParser.read([RecognizedLabel.misreadCarbohydrate]).first)
        #expect(summary(of: reading) == [
            "100 g: energy 918 kJ, energy 222 kcal, fat 17 g, saturated_fat 6.6 g, carbohydrate 12 g, sugars 5.9 g, fiber 7.6 g, "
                + "protein 1.4 g, salt 2.52 g",
            "30 g: energy 275 kJ, energy 67 kcal, fat 5.1 g, saturated_fat 2 g, sugars 1.8 g, fiber 2.3 g, protein 0.4 g, salt 0.76 g",
        ])
        #expect(flags(of: reading) == ["carbohydrate per 30 letterInNumber 3.6"])
        // The misread column is not the one to calculate with, so the food itself is complete.
        #expect(reading.food().isClean)
        #expect(!reading.food(from: reading.panels[1]).isClean)
    }

    @Test func ukrainianTableWithLinesInOneBox() throws {
        var sheet = LabelSheet()
        sheet.text("Поживна цінність")
        sheet.row((0.4, "на 100 г"), (0.6, "на порцію 45 г"), (0.85, "% ДН"))
        sheet.row((0.05, "Енергетична цінність 1650 кДж / 394 ккал"), (0.6, "743 кДж / 177 ккал"), (0.85, "9"))
        sheet.row((0.05, "Білки"), (0.4, "11,2 г"), (0.6, "5,0 г"), (0.85, "10"))
        sheet.row((0.05, "Жири"), (0.4, "9,8 г"), (0.6, "4,4 г"), (0.85, "6"))
        sheet.row((0.05, "- з них насичені"), (0.4, "1,3 г"), (0.6, "0,6 г"), (0.85, "3"))
        sheet.row((0.05, "Вуглеводи"), (0.4, "62 г"), (0.6, "28 г"), (0.85, "11"))
        sheet.row((0.05, "- у тому числі цукри"), (0.4, "0,9 г"), (0.6, "0,4 г"), (0.85, "0"))
        sheet.row((0.05, "Харчові волокна"), (0.4, "9,1 г"), (0.6, "4,1 г"))
        sheet.row((0.05, "Сіль"), (0.4, "0,02 г"), (0.6, "0,01 г"), (0.85, "0"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == [
            "100 g: energy 1650 kJ, energy 394 kcal, protein 11.2 g, fat 9.8 g, saturated_fat 1.3 g, carbohydrate 62 g, "
                + "sugars 0.9 g, fiber 9.1 g, salt 0.02 g",
            "45 g: energy 743 kJ, energy 177 kcal, protein 5 g, fat 4.4 g, saturated_fat 0.6 g, carbohydrate 28 g, "
                + "sugars 0.4 g, fiber 4.1 g, salt 0.01 g",
        ])
        #expect(reading.unreadable.isEmpty)
    }

    @Test func britishTable() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Typical values"), (0.4, "Per 100g"), (0.6, "Per 30g serving"), (0.85, "%RI*"))
        sheet.row((0.05, "Energy"), (0.4, "1580kJ/375kcal"), (0.6, "474kJ/113kcal"), (0.85, "6%"))
        sheet.row((0.05, "Fat"), (0.4, "5.8g"), (0.6, "1.7g"), (0.85, "2%"))
        sheet.row((0.05, "of which saturates"), (0.4, "2.1g"), (0.6, "0.6g"), (0.85, "3%"))
        sheet.row((0.05, "Carbohydrate"), (0.4, "6.1g"), (0.6, "1.8g"), (0.85, "1%"))
        sheet.row((0.05, "of which sugars"), (0.4, "4.9g"), (0.6, "1.5g"), (0.85, "2%"))
        sheet.row((0.05, "Fibre"), (0.4, "<0.5g"), (0.6, "<0.5g"), (0.85, "-"))
        sheet.row((0.05, "Protein"), (0.4, "72g"), (0.6, "22g"), (0.85, "43%"))
        sheet.row((0.05, "Salt"), (0.4, "0.62g"), (0.6, "0.19g"), (0.85, "3%"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == Self.polishColumns)
        #expect(reading.panels[0].carbohydrateConvention == .available)
        #expect(reading.packaging.servingSize == Measure(30, .gram))
    }

    @Test func americanLabelPerServing() throws {
        var sheet = LabelSheet()
        sheet.text("Nutrition Facts", scale: 1.8)
        sheet.text("About 16 servings per container")
        sheet.row((0.05, "Serving size"), (0.5, "2 Tbsp (32g)"))
        sheet.text("Amount per serving")
        sheet.row((0.05, "Calories"), (0.6, "190"))
        sheet.row((0.5, "% Daily Value*"))
        sheet.row((0.05, "Total Fat 16g"), (0.65, "21%"))
        sheet.row((0.08, "Saturated Fat 3g"), (0.65, "15%"))
        sheet.row((0.08, "Trans Fat 0g"))
        sheet.row((0.05, "Sodium 130mg"), (0.65, "6%"))
        sheet.row((0.05, "Total Carbohydrate 7g"), (0.65, "3%"))
        sheet.row((0.08, "Dietary Fiber 2g"), (0.65, "7%"))
        sheet.row((0.08, "Total Sugars 3g"))
        sheet.row((0.1, "Includes 2g Added Sugars"), (0.65, "4%"))
        sheet.row((0.05, "Protein 7g"))
        sheet.row((0.05, "Vitamin D 0mcg"), (0.65, "0%"))
        sheet.row((0.05, "Calcium 20mg"), (0.65, "2%"))
        sheet.text(
            "* The % Daily Value (DV) tells you how much a nutrient in a serving", "of food contributes to a daily diet. 2,000 calories a day is",
            "used for general nutrition advice."
        )
        let reading = try read(sheet)
        #expect(summary(of: reading) == [
            "32 g: energy 190 kcal, fat 16 g, saturated_fat 3 g, custom:trans_fat 0 g, sodium 130 mg, carbohydrate 7 g, fiber 2 g, "
                + "sugars 3 g, custom:added_sugars 2 g, protein 7 g, vitamin_d 0 ug, calcium 20 mg",
        ])
        #expect(reading.panels[0].carbohydrateConvention == .total)
        #expect(reading.packaging == Packaging(servings: 16, servingSize: Measure(32, .gram)))
        #expect(reading.calibrations == [SpoonCalibration(unit: .tablespoon, equals: Measure(16, .gram), origin: .label)])
        // 190 kcal against 16 x 9 + 7 x 4 + (7 - 2) x 4 + 2 x 2: fibre is inside the American carbohydrate figure.
        #expect(reading.food().warnings.isEmpty)
    }

    @Test func columnsWithDifferentStatesStayApart() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.42, "100 g produktu suchego"), (0.72, "100 g po ugotowaniu"))
        sheet.row((0.05, "Energia"), (0.45, "1500 kJ / 354 kcal"), (0.75, "600 kJ / 142 kcal"))
        sheet.row((0.05, "Białko"), (0.45, "12 g"), (0.75, "4,8 g"))
        sheet.row((0.05, "Tłuszcz"), (0.45, "1,5 g"), (0.75, "0,6 g"))
        sheet.row((0.05, "Węglowodany"), (0.45, "72 g"), (0.75, "29 g"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == [
            "100 g raw: energy 1500 kJ, energy 354 kcal, protein 12 g, fat 1.5 g, carbohydrate 72 g",
            "100 g cooked: energy 600 kJ, energy 142 kcal, protein 4.8 g, fat 0.6 g, carbohydrate 29 g",
        ])
        #expect(reading.conflicts.isEmpty)
        #expect(reading.food().snapshot?.state == .raw)
    }

    /// "Зі 125 мл молока" describes what is eaten, and says nothing about milk in the product.
    @Test func aColumnWithMilkIsPrepared() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Поживна цінність"), (0.42, "на 100 г"), (0.6, "на 40 г зі 125 мл молока 1,5%"))
        sheet.row((0.05, "Енергія"), (0.42, "417 ккал"), (0.7, "226 ккал"))
        sheet.row((0.05, "Білки"), (0.42, "11 г"), (0.7, "8,7 г"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == [
            "100 g: energy 417 kcal, protein 11 g", "40 g as_prepared: energy 226 kcal, protein 8.7 g",
        ])
        #expect(reading.unreadable.isEmpty)
        #expect(reading.dairy == .unknown)
        #expect(reading.preferredPanel?.basis == .per100g)
    }

    @Test func columnsPerPieceAndSlice() throws {
        for (heading, unit) in [("w 1 batonie (50 g)", 50), ("w kromce (35 g)", 35), ("w 2 kromkach (70 g)", 70)] {
            var sheet = LabelSheet()
            sheet.row((0.05, "Wartość odżywcza"), (0.42, "w 100 g"), (0.6, heading))
            sheet.row((0.05, "Energia"), (0.42, "363 kcal"), (0.65, "182 kcal"))
            sheet.row((0.05, "Sól"), (0.42, "0,45 g"), (0.65, "0,23 g"))
            let reading = try read(sheet)
            #expect(reading.panels.map(\.basis) == [.per100g, Measure(Rational(unit), .gram)], "\(heading)")
            #expect(reading.packaging.pieceWeight == (unit == 70 ? 35 : Rational(unit)), "\(heading)")
            #expect(reading.packaging.servingSize == nil)
        }
    }

    @Test func headingOverTwoLines() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.45, "w 100 g"), (0.65, "w porcji"))
        sheet.row((0.45, "produktu"), (0.66, "(25 g)"))
        sheet.row((0.05, "Energia"), (0.45, "400 kcal"), (0.65, "100 kcal"))
        sheet.row((0.05, "Białko"), (0.45, "8 g"), (0.65, "2 g"))
        #expect(summary(of: try read(sheet)) == [
            "100 g: energy 400 kcal, protein 8 g", "25 g: energy 100 kcal, protein 2 g",
        ])
    }

    /// Restaurants and small producers print the names in one row and the values below.
    @Test func namesInOneRowAndValuesBelow() throws {
        var sheet = LabelSheet()
        sheet.text("Харчова цінність на 100 г")
        sheet.row((0.05, "Білки"), (0.25, "Жири"), (0.45, "Вуглеводи"), (0.7, "Енергетична цінність"))
        sheet.row((0.05, "5,2 г"), (0.25, "8,1 г"), (0.46, "8,3 г"), (0.72, "130 ккал"))
        #expect(summary(of: try read(sheet)) == ["100 g: protein 5.2 g, fat 8.1 g, carbohydrate 8.3 g, energy 130 kcal"])
    }

    @Test func namesAboveSeveralRowsOfValues() throws {
        var sheet = LabelSheet()
        sheet.row((0.3, "Білки"), (0.45, "Жири"), (0.6, "Вуглеводи"), (0.8, "Енергія"))
        sheet.row((0.05, "на 100 г"), (0.3, "5,2 г"), (0.45, "8,1 г"), (0.6, "8,3 г"), (0.8, "130 ккал"))
        sheet.row((0.05, "на порцію"), (0.3, "2,6 г"), (0.45, "4 г"), (0.6, "4,2 г"), (0.8, "65 ккал"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == [
            "100 g: protein 5.2 g, fat 8.1 g, carbohydrate 8.3 g, energy 130 kcal",
            "1 serving: protein 2.6 g, fat 4 g, carbohydrate 4.2 g, energy 65 kcal",
        ])
        #expect(reading.packaging.servingSize == nil)
    }

    /// The row below "porcja" is its size only when it cannot be a row of values.
    @Test func aRowWithoutItsNameIsNotAServingSize() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.45, "100 g"), (0.65, "porcja"))
        sheet.row((0.45, "8 g"), (0.65, "2 g"))
        sheet.row((0.05, "Białko"), (0.45, "72 g"), (0.65, "18 g"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == ["100 g: protein 72 g", "1 serving: protein 18 g"])
        #expect(reading.packaging == Packaging.none)
    }

    // MARK: Which column

    @Test func aMissingCellNeverShiftsTheOthers() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.45, "100 g"), (0.65, "30 g"), (0.85, "% RWS"))
        sheet.row((0.05, "Energia"), (0.45, "375 kcal"), (0.65, "113 kcal"), (0.85, "6%"))
        sheet.row((0.05, "Tłuszcz"), (0.65, "1,7 g"), (0.85, "2%"))
        sheet.row((0.05, "Białko"), (0.45, "72 g"), (0.85, "43%"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == ["100 g: energy 375 kcal, protein 72 g", "30 g: energy 113 kcal, fat 1.7 g"])
        #expect(flags(of: reading) == ["fat per 100 missingValue", "protein per 30 missingValue"])
    }

    @Test func aPercentageWithoutItsSignIsNotAValue() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.45, "100 g"), (0.75, "% RWS"))
        sheet.row((0.05, "Energia"), (0.45, "375 kcal"), (0.75, "19"))
        sheet.row((0.05, "Tłuszcz"), (0.45, "5,8 g"), (0.75, "8"))
        sheet.row((0.05, "Białko"), (0.45, "72 g"), (0.75, "144"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == ["100 g: energy 375 kcal, fat 5.8 g, protein 72 g"])
        #expect(reading.unreadable.isEmpty)
    }

    /// Without a heading nothing says what the values refer to. Per 100 g would be a guess.
    @Test func valuesWithoutAHeadingHaveNoBasis() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Енергетична цінність"), (0.6, "130 ккал"))
        sheet.row((0.05, "Білки"), (0.6, "5,2 г"))
        sheet.row((0.05, "Жири"), (0.6, "8,1 г"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == ["?: energy 130 kcal, protein 5.2 g, fat 8.1 g"])
        #expect(reading.preferredPanel == nil)
        #expect(reading.food().snapshot == nil)
    }

    @Test func aColumnWithoutAHeadingIsNotMixedIn() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza"), (0.45, "100 g"))
        sheet.row((0.05, "Energia"), (0.45, "375 kcal"), (0.75, "113 kcal"))
        sheet.row((0.05, "Białko"), (0.45, "72 g"), (0.75, "22 g"))
        #expect(summary(of: try read(sheet)) == ["100 g: energy 375 kcal, protein 72 g"])

        // Exactly between two columns there is no way to tell.
        var unclear = LabelSheet()
        unclear.row((0.05, "Wartość odżywcza"), (0.45, "100 g"), (0.75, "30 g"))
        unclear.row((0.05, "Energia"), (0.45, "375 kcal"), (0.75, "113 kcal"))
        unclear.row((0.05, "Białko"), (0.6, "22 g"))
        let reading = try read(unclear)
        #expect(summary(of: reading) == ["100 g: energy 375 kcal", "30 g: energy 113 kcal"])
        #expect(flags(of: reading) == ["protein unclearColumn"])
    }

    // MARK: Running text and wording

    static let paragraphs: [(String, String)] = [
        (
            """
            Wartość odżywcza w 100 g produktu: wartość energetyczna 544 kJ/ 130 kcal, tłuszcz 8,1 g, w tym kwasy tłuszczowe \
            nasycone 1,2 g, węglowodany 8,3 g, w tym cukry 6,9 g, białko 5,2 g, sól 1,1 g.
            """,
            """
            100 g: energy 544 kJ, energy 130 kcal, fat 8.1 g, saturated_fat 1.2 g, carbohydrate 8.3 g, sugars 6.9 g, \
            protein 5.2 g, salt 1.1 g
            """
        ),
        (
            """
            Поживна (харчова) цінність 100 г продукту: білки – 5,2 г; жири – 8,1 г; вуглеводи – 8,3 г. Енергетична цінність \
            (калорійність) 100 г продукту: 544 кДж (130 ккал).
            """,
            "100 g: protein 5.2 g, fat 8.1 g, carbohydrate 8.3 g, energy 544 kJ, energy 130 kcal"
        ),
        (
            """
            Харчова цінність на 100 г: жири, г – 8,1, з них насичені, г – 1,2; вуглеводи, г – 8,3, з них цукри, г – 6,9; \
            білки, г – 5,2; сіль, г – 1,1. Енергетична цінність, кДж/ккал – 544/130
            """,
            """
            100 g: fat 8.1 g, saturated_fat 1.2 g, carbohydrate 8.3 g, sugars 6.9 g, protein 5.2 g, salt 1.1 g, \
            energy 544 kJ, energy 130 kcal
            """
        ),
        (
            "Пищевая ценность 100 г продукта: белки 5,2 г, жиры 8,1 г, углеводы 8,3 г. Энергетическая ценность 130 ккал/544 кДж.",
            "100 g: protein 5.2 g, fat 8.1 g, carbohydrate 8.3 g, energy 130 kcal, energy 544 kJ"
        ),
        (
            """
            Nutrition information per 100 ml: energy 152 kJ/36 kcal, fat 0.2 g, of which saturates <0.1 g, carbohydrate 5.0 g, \
            of which sugars 5.0 g, protein 3.4 g, salt 0.10 g.
            """,
            """
            100 ml: energy 152 kJ, energy 36 kcal, fat 0.2 g, saturated_fat <0.1 g, carbohydrate 5 g, sugars 5 g, \
            protein 3.4 g, salt 0.1 g
            """
        ),
        (
            "100 g zawiera: energia: 1 567 kJ / 372 kcal; białko: 7,1 g; błonnik: ok. 3 g",
            "100 g: energy 1567 kJ, energy 372 kcal, protein 7.1 g, fiber ~3 g"
        ),
        (
            "Енергія 130 ккал на 100 г, білки менше 0,5 г, поліоли 2 г",
            "100 g: energy 130 kcal, protein <0.5 g, polyols 2 g"
        ),
    ]

    @Test(arguments: paragraphs)
    func runningText(_ text: String, _ expected: String) throws {
        #expect(summary(of: try read(text: text)) == [expected])
        // The same paragraph as it is wrapped on a narrow pack.
        for width in [34, 52] {
            var lines = [""]
            for word in text.split(separator: " ") {
                if lines[lines.count - 1].count + word.count >= width { lines.append("") }
                lines[lines.count - 1] += (lines[lines.count - 1].isEmpty ? "" : " ") + word
            }
            let reading = try read(text: lines.joined(separator: "\n"))
            #expect(summary(of: reading) == [expected], "\(width): \(lines)")
        }
    }

    /// On small packs the composition goes on after the ingredients without a heading or a full stop.
    @Test(arguments: [
        ("На 100 г: 53 ккал, білки 3 г, жири 2,5 г, вуглеводи 4,7 г", "energy 53 kcal, protein 3 g, fat 2.5 g, carbohydrate 4.7 g"),
        ("100 г продукту містить: жиру - 2,5 г, білка - 2,8 г, вуглеводів - 4,7 г. Енергетична цінність 53 ккал",
         "fat 2.5 g, protein 2.8 g, carbohydrate 4.7 g, energy 53 kcal"),
        ("В 100 г продукту: жиру 2,5 г, білка 2,8 г, вуглеводів 4,7 г, калорійність 53 ккал",
         "fat 2.5 g, protein 2.8 g, carbohydrate 4.7 g, energy 53 kcal"),
        ("Харчова цінність на 100 г: жири 2,5 г, білки 2,8 г, вуглеводи 4,7 г, 53 ккал/222 кДж",
         "fat 2.5 g, protein 2.8 g, carbohydrate 4.7 g, energy 53 kcal, energy 222 kJ"),
        ("W 100 g: tłuszcz 2,5 g, białko 2,8 g, węglowodany 4,7 g", "fat 2.5 g, protein 2.8 g, carbohydrate 4.7 g"),
    ])
    func nutritionRightAfterTheIngredients(_ text: String, _ expected: String) throws {
        let reading = try read(text: "Молоко 2,5%\nСклад: молоко нормалізоване, фермент лактаза\n" + text)
        #expect(summary(of: reading) == ["100 g: " + expected], "\(text)")
        #expect(reading.unreadable.isEmpty)
        #expect(reading.dairy == .explicit)
    }

    /// "Na 100 g produktu zużyto 130 g mięsa" belongs to the ingredients.
    @Test func aWeightInsideTheIngredientsIsNoTable() throws {
        let reading = try read(text: "Składniki: mięso wieprzowe, sól, przyprawy.\n100 g produktu wyprodukowano ze 130 g mięsa, zawiera mleko")
        #expect(reading.panels.isEmpty && reading.dairy == .explicit)
    }

    /// The net weight below the last value is not a second value.
    @Test func whatFollowsTheEnergyIsNotEnergy() throws {
        let reading = try read(text: "Масло 82,5%\nСклад: вершки\nПоживна цінність на 100 г: жири 82,5 г, білки 0,6 г, вуглеводи 0,8 г. Енергетична цінність 748 ккал\n200 г")
        #expect(summary(of: reading) == ["100 g: fat 82.5 g, protein 0.6 g, carbohydrate 0.8 g, energy 748 kcal"])
        #expect(reading.unreadable.isEmpty)
    }

    @Test func twoBasesInRunningText() throws {
        let reading = try read(text: """
            Wartość odżywcza w 100 g: energia 1580 kJ/375 kcal, białko 72 g, tłuszcz 5,8 g.
            W porcji (30 g): energia 474 kJ/113 kcal, białko 22 g, tłuszcz 1,7 g.
            """)
        #expect(summary(of: reading) == [
            "100 g: energy 1580 kJ, energy 375 kcal, protein 72 g, fat 5.8 g", "30 g: energy 474 kJ, energy 113 kcal, protein 22 g, fat 1.7 g",
        ])
    }

    /// "Porcja: 30 g" is a statement. "Porcja (30 g): energia" starts the next column.
    @Test func aServingStatementIsNotAColumn() throws {
        let statement = try read(text: "Porcja: 30 g\nWartość odżywcza w 100 g: energia 375 kcal, białko 72 g, tłuszcz 5,8 g")
        #expect(summary(of: statement) == ["100 g: energy 375 kcal, protein 72 g, fat 5.8 g"])
        #expect(statement.packaging.servingSize == Measure(30, .gram))
        // In one line the end of the first sentence must not turn into "72 g = 1 porcja".
        for separator in ["\n", " "] {
            let text = ["Wartość odżywcza w 100 g: energia 375 kcal, białko 72 g.", "Porcja (30 g): energia 113 kcal, białko 22 g."]
            let column = try read(text: text.joined(separator: separator))
            #expect(summary(of: column) == ["100 g: energy 375 kcal, protein 72 g", "30 g: energy 113 kcal, protein 22 g"])
            #expect(column.packaging == Packaging(servingSize: Measure(30, .gram)))
            #expect(column.conflicts.isEmpty)
        }
        let unknown = try read(text: "Porcja: 30 g\nEnergia 375 kcal, białko 72 g")
        #expect(summary(of: unknown) == ["?: energy 375 kcal, protein 72 g"])
    }

    @Test func aWordHyphenatedAtTheEndOfALineIsOneWord() throws {
        let reading = try read(text: """
            Wartość odżywcza w 100 g: energia 130 kcal, tłuszcz 8,1 g, węglo-
            wodany 8,3 g, w tym cukry 6,9 g, białko 5,2 g
            """)
        #expect(summary(of: reading) == ["100 g: energy 130 kcal, fat 8.1 g, carbohydrate 8.3 g, sugars 6.9 g, protein 5.2 g"])
    }

    /// The same panel in three languages states the food once.
    @Test func namesInSeveralLanguages() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Wartość odżywcza / Поживна цінність"), (0.7, "100 g / 100 г"))
        sheet.row((0.05, "Energia / Енергія / Energy"), (0.7, "544 kJ/130 kcal"))
        sheet.row((0.05, "Tłuszcz / Жири / Fat"), (0.7, "8,1 g"))
        sheet.row((0.05, "w tym kwasy nasycone / з них насичені"), (0.7, "1,2 g"))
        sheet.row((0.05, "Białko / Білки / Protein"), (0.7, "5,2 g"))
        #expect(summary(of: try read(sheet)) == ["100 g: energy 544 kJ, energy 130 kcal, fat 8.1 g, saturated_fat 1.2 g, protein 5.2 g"])
    }

    // MARK: Energy and numbers

    static let energyLines: [(String, String)] = [
        ("Energia 544 kJ / 130 kcal", "energy 544 kJ, energy 130 kcal"), ("Energia 130 kcal / 544 kJ", "energy 130 kcal, energy 544 kJ"),
        ("Energia 544kJ/130kcal", "energy 544 kJ, energy 130 kcal"), ("Energia (kJ/kcal) 544/130", "energy 544 kJ, energy 130 kcal"),
        ("Energia 544/130 kJ/kcal", "energy 544 kJ, energy 130 kcal"), ("Energia 130 / 544", "energy 130 kcal, energy 544 kJ"),
        ("Калорійність, ккал 130", "energy 130 kcal"), ("Calories 230", "energy 230 kcal"), ("Energia 1,580 kJ", "energy 1580 kJ"),
        ("Energia 1 580 kJ", "energy 1580 kJ"), ("Kaloryczność 130 kcal", "energy 130 kcal"),
    ]

    @Test(arguments: energyLines)
    func energyInAnyOrder(_ line: String, _ expected: String) throws {
        let reading = try read(text: "Wartość odżywcza w 100 g\n\(line)\nBiałko 5 g")
        #expect(summary(of: reading) == ["100 g: \(expected), protein 5 g"])
    }

    @Test func energyWithoutAnyUnitIsAQuestion() throws {
        let reading = try read(text: "Поживна цінність на 100 г\nЕнергетична цінність 130\nБілки 5 г")
        #expect(summary(of: reading) == ["100 g: protein 5 g"])
        #expect(flags(of: reading) == ["energy per 100 missingUnit 130"])
        #expect(reading.unreadable.first?.unit == nil)
    }

    @Test func referenceIntakeIsNotAValue() throws {
        let reading = try read(text: """
            Wartość odżywcza w 100 g
            Białko 5 g
            Energia
            * Referencyjna wartość spożycia dla przeciętnej osoby dorosłej (8400 kJ/2000 kcal)
            """)
        #expect(summary(of: reading) == ["100 g: protein 5 g"])
        #expect(flags(of: reading) == ["energy per 100 missingValue"])
    }

    @Test func milligramsWithThreeDecimalsDependOnTheOtherNumbers() throws {
        let polish = try read(text: "Składniki w 1 tabletce\nRyboflawina 1,400 mg\nBiotyna 50,5 µg\nWitamina D 1,000 IU")
        #expect(summary(of: polish) == ["1 piece: vitamin_b2 1.4 mg, vitamin_b7 50.5 ug, vitamin_d 1000 IU"])
        let american = try read(text: "Amount per serving\nVitamin C 1,000 mg\nZinc 2.5 mg")
        #expect(summary(of: american) == ["1 serving: vitamin_c 1000 mg, zinc 2.5 mg"])
        let unclear = try read(text: "Amount per serving\nVitamin C 1,000 mg\nZinc 5 mg")
        #expect(summary(of: unclear) == ["1 serving: zinc 5 mg"])
        #expect(flags(of: unclear) == ["vitamin_c per 1 unclearSeparator"])
    }

    // MARK: Vitamins and minerals

    /// S14
    @Test func supplementPanel() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Zawartość składników"), (0.5, "w 2 kapsułkach"), (0.8, "% RWS"))
        sheet.row((0.05, "Witamina D"), (0.5, "25 µg (1000 IU)"), (0.8, "500%"))
        sheet.row((0.05, "Witamina A"), (0.5, "2666 IU"), (0.8, "100%"))
        sheet.row((0.05, "Diglicynian magnezu"), (0.5, "1000 mg"), (0.8, "-"))
        sheet.row((0.05, "Witamina B 6"), (0.5, "1,4 mg"), (0.8, "100%"))
        sheet.row((0.05, "Kwas foliowy"), (0.5, "200 µg"), (0.8, "100%"))
        sheet.row((0.05, "Olej rybi"), (0.5, "1000 mg"))
        sheet.row((0.05, "w tym EPA"), (0.5, "180 mg"))
        sheet.row((0.05, "DHA"), (0.5, "120 mg"))
        sheet.row((0.05, "Kofeina"), (0.5, "80 mg"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == [
            "2 piece: vitamin_d 25 ug, vitamin_d 1000 IU, vitamin_a 2666 IU, magnesium 1000 mg compound, vitamin_b6 1.4 mg, "
                + "folic_acid 200 ug, fish_oil 1000 mg, epa 180 mg, dha 120 mg, custom:Kofeina 80 mg",
        ])
        let food = reading.food()
        let nutrients = try #require(food.snapshot?.nutrients)
        #expect(nutrients[.vitaminD]?.value == 25)
        #expect(nutrients[.vitaminA] == nil)
        #expect(nutrients[.magnesium] == nil)
        #expect(food.warnings == [
            .unitNotConverted(.vitaminA, .iu, .formRequired), .unitNotConverted(.magnesium, .mg, .compoundWeight),
        ])
        #expect(food.snapshot?.basis == Measure(2, .piece))
        #expect(food.snapshot?.energyOrigin == .unknown)
    }

    static let forms: [(String, NutrientForm?)] = [
        ("Magnez 375 mg", nil), ("Magnez (z cytrynianu magnezu) 100 mg", .elemental), ("Cytrynian magnezu 1000 mg", .compound),
        ("Magnesium glycinate 1000 mg", .compound), ("Magnesium (as magnesium glycinate) 100 mg", .elemental),
        ("Магній (у формі цитрату) 100 мг", .elemental), ("Гліцинат магнію 1000 мг", .compound),
        ("Мідь (міді глюконат) 1 мг", nil), ("Magnez (cytrynian magnezu) 100 mg", nil), ("Magnesium (from 1000 mg magnesium citrate) 160 mg", .elemental),
        ("Jony magnezu 100 mg", .elemental), ("Witamina A (retinol) 2666 IU", .retinol), ("Vitamin A (beta-carotene) 5000 IU", .supplementalBetaCarotene),
        ("Witamina E (d-alfa-tokoferol) 30 IU", .naturalVitaminE), ("Vitamin E (dl-alpha-tocopherol) 30 IU", .syntheticVitaminE),
    ] as [(String, NutrientForm?)]

    /// Substances the app has no identifier for keep their printed name.
    @Test func activeIngredients() throws {
        var sheet = LabelSheet()
        sheet.row((0.05, "Składniki aktywne"), (0.42, "1 porcja (5 g)"), (0.65, "2 porcje (10 g)"))
        sheet.row((0.05, "Monohydrat kreatyny"), (0.42, "5 g"), (0.65, "10 g"))
        sheet.row((0.05, "Witamina B6"), (0.42, "0,7 mg"), (0.65, "1,4 mg"))
        let reading = try read(sheet)
        #expect(summary(of: reading) == [
            "5 g: custom:Monohydrat kreatyny 5 g, vitamin_b6 0.7 mg", "10 g: custom:Monohydrat kreatyny 10 g, vitamin_b6 1.4 mg",
        ])
        #expect(reading.packaging == Packaging(servingSize: Measure(5, .gram)))
        #expect(reading.names.isEmpty)
    }

    @Test(arguments: forms)
    func chemicalForm(_ line: String, _ expected: NutrientForm?) throws {
        let reading = try read(text: "Skład na 1 kapsułkę\nCynk 10 mg\n\(line)")
        let facts = try #require(reading.panels.first?.facts)
        #expect(facts.count == 2)
        #expect(facts.last?.form == expected, "\(line)")
    }

    static let micronutrients: [(String, String)] = [
        ("Вітамін С 80 мг", "vitamin_c 80 mg"), ("Вітамін Д3 50 мкг", "vitamin_d 50 ug"), ("Wit. B12 2,5 µg", "vitamin_b12 2.5 ug"),
        ("Витамин К2 75 мкг", "vitamin_k 75 ug"), ("Niacin 16 mg NE", "vitamin_b3 16 mg"), ("Тіамін (B1) 1,1 мг", "vitamin_b1 1.1 mg"),
        ("Żelazo 14 mg", "iron 14 mg"), ("Цинк 10 мг", "zinc 10 mg"), ("Selenium 55 mcg", "selenium 55 ug"), ("Йод 150 мкг", "iodine 150 ug"),
        ("Риб'ячий жир 1000 мг", "fish_oil 1000 mg"), ("Омега-3 300 мг", "omega_3 300 mg"), ("ЕПК 180 мг", "epa 180 mg"),
        ("Folate 665 mcg DFE (400 mcg folic acid)", "folate_dfe 665 ug, folic_acid 400 ug"),
        // The bracket says what it was made from, and the value belongs to the name in front.
        ("Йод (калію йодид) 150 мкг", "iodine 150 ug"), ("Selenium (as sodium selenite) 55 mcg", "selenium 55 ug elemental"),
        ("Вітамін C (аскорбат кальцію) 500 мг", "vitamin_c 500 mg"), ("Вітамін B5 (пантотенат кальцію) 6 мг", "vitamin_b5 6 mg"),
        ("Omega-3 (EPA + DHA) 600 mg", "omega_3 600 mg"), ("Selenium as sodium selenite 55 mcg", "selenium 55 ug elemental"),
        ("Йод у формі калію йодиду 150 мкг", "iodine 150 ug elemental"), ("Omega-3 (from 1000 mg fish oil) 300 mg", "omega_3 300 mg"),
        ("Magnesium (from 1000 mg magnesium citrate) 160 mg", "magnesium 160 mg elemental"),
        ("Magnesium (1000 mg magnesium citrate) 160 mg", "magnesium 160 mg elemental"),
        // Here it states values of its own.
        ("Риб'ячий жир (ЕПК 180 мг, ДГК 120 мг)", "epa 180 mg, dha 120 mg"),
        // At least 80, not less than 80.
        ("Вітамін С не менше 80 мг", "vitamin_c 80 mg"), ("Witamina C nie mniej niż 80 mg", "vitamin_c 80 mg"), ("Вітамін С менше 80 мг", "vitamin_c <80 mg"),
    ]

    @Test(arguments: micronutrients)
    func vitaminsAndMinerals(_ line: String, _ expected: String) throws {
        let reading = try read(text: "Склад на 1 капсулу\nКальцій 120 мг\n\(line)")
        #expect(summary(of: reading) == ["1 piece: calcium 120 mg, \(expected)"])
    }

    @Test func saltAndSodiumAreNotAddedTogether() throws {
        let both = try read(text: "Nutrition per 100 g\nEnergy 500 kJ\nSalt 1.0 g\nSodium 400 mg").food()
        #expect(both.snapshot?.nutrients[.salt]?.value == 1)
        #expect(both.warnings.isEmpty)
        let sodium = try read(text: "Nutrition per 100 g\nEnergy 500 kJ\nSodium 0.4 g").food()
        #expect(sodium.snapshot?.nutrients[.salt]?.value == 1)
    }
}
