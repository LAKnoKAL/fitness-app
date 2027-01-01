import Foundation
import Testing
@testable import TrackerDomain

/// A photographed supplement label fills in the ingredients of the product form, and nothing else.
@Suite struct SupplementLabelTests {
    private func label(_ texts: String...) -> SupplementLabel? {
        SupplementLabel(texts.enumerated().map { RecognizedImage(id: "img-\($0.offset + 1)", text: $0.element) })
    }

    /// S14 as it stands on a pack: vitamin D twice, vitamin A in IU without a form, magnesium glycinate by its own weight.
    @Test func aLabelBecomesADraftWithoutGuessing() throws {
        let label = try #require(label("""
            Мультивітаміни
            Склад на 2 капсули
            Вітамін D 25 мкг (1000 МО)
            Вітамін A 2666 МО
            Магнію гліцинат 1000 мг
            Цинк 10 мг
            """))
        #expect(label.name == "Мультивітаміни" && label.pill == .capsule && label.isSupplement)
        let panel = label.ingredients(countedIn: .capsule)
        #expect(panel.servingUnits == 2)
        #expect(panel.lines.map(\.nutrient) == [.vitaminD, .vitaminA, .magnesium, .zinc])
        #expect(panel.lines[0].amount == StatedAmount(25, .ug) && panel.lines[0].restated == StatedAmount(1000, .iu))
        #expect(panel.lines[2].form == .compound && panel.lines[2].visibleText?.contains("гліцинат") == true)
        #expect(panel.issues == [
            .notConvertible(.vitaminA, .formRequired), .notConvertible(.magnesium, .compoundWeight), .mineralFormMissing(.zinc),
        ])
    }

    /// The person counts in drops and the label in capsules, or the heading is not in the picture.
    @Test func aServingIsTakenOnlyFromTheSameUnit() throws {
        let capsules = try #require(label("Склад на 2 капсули\nЦинк 10 мг\nВітамін C 80 мг"))
        #expect(capsules.ingredients(countedIn: .drop).servingUnits == 0)
        #expect(capsules.ingredients(countedIn: .tablet).servingUnits == 2)
        let liquid = try #require(label("Склад на 5 мл\nЦинк 10 мг\nВітамін C 80 мг"))
        #expect(liquid.pill == nil && liquid.ingredients(countedIn: .milliliter).servingUnits == 5)
        #expect(liquid.ingredients(countedIn: .capsule).servingUnits == 0)
        #expect(try #require(label("Вітамін C 80 мг\nЦинк 10 мг")).ingredients(countedIn: .tablet).servingUnits == 0)
        let product = MedicationProduct(label: ProductLabel(
            category: .supplement, name: "Цинк", unit: .drop, panel: capsules.ingredients(countedIn: .drop)
        ))
        #expect(product.problems == [.panel(.servingSizeMissing)], "Saving asks for it")
    }

    /// Read as a food label, the first would have no table at all and the second would count per one capsule.
    @Test func wordsOfFoodLabelsDoNotHideTheTable() throws {
        for heading in ["Склад", "Склад:", "Skład", "Ingredients:"] {
            let label = try #require(label("\(heading)\nВміст в 1 таблетці\nВітамін C 80 мг\nЦинк 10 мг"), "\(heading)")
            #expect(label.ingredients(countedIn: .tablet).servingUnits == 1)
            #expect(label.ingredients(countedIn: .tablet).lines.count == 2)
        }
        for title in ["Омега-3 у капсулах", "Omega-3 w kapsułkach", "Fish oil in capsules"] {
            let label = try #require(label("\(title)\nСклад на 2 капсули\nЕПК 180 мг\nДГК 120 мг"), "\(title)")
            #expect(label.ingredients(countedIn: .capsule).servingUnits == 2)
            #expect(label.ingredients(countedIn: .capsule).lines.suffix(2).map(\.nutrient) == [.epa, .dha])
        }
    }

    /// The title alone gives a vitamin, and with it the table below "Склад" was never looked at.
    @Test func theTableUnderItsHeadingIsReadAlsoWhenTheTitleNamesAVitamin() throws {
        let label = try #require(label("Вітамін D3 2000 МО\nСклад\nВміст в 1 капсулі\nВітамін D3 50 мкг\nВітамін K2 75 мкг"))
        let panel = label.ingredients(countedIn: .capsule)
        #expect(panel.servingUnits == 1 && panel.lines.map(\.nutrient) == [.vitaminD, .vitaminK])
        #expect(panel.lines.map(\.amount) == [StatedAmount(50, .ug), StatedAmount(75, .ug)])
    }

    /// panel-3. The table goes round the bottle, and only the first photo has its heading.
    @Test func rowsOfAPhotoWithoutTheHeadingAreAskedAbout() throws {
        let panel = try #require(label("Склад на 2 капсули\nВітамін C 80 мг\nЦинк 10 мг", "Залізо 14 мг\nЙод 150 мкг")).ingredients(countedIn: .capsule)
        #expect(panel.servingUnits == 2 && panel.lines.map(\.nutrient) == [.vitaminC, .zinc, .iron, .iodine])
        #expect(panel.lines.map(\.isUnstated) == [false, false, true, true], "Nothing says that they are for two capsules")
        #expect(panel.lines[2].visibleText?.contains("14") == true && panel.lines[3].visibleText?.contains("150") == true)
    }

    /// panel-5. 2000 mg of vitamin C are in 100 g of effervescent tablets, not in one.
    @Test func amountsPerHundredGramsAreNotThoseOfATablet() throws {
        func label(_ hasTablet: Bool) throws -> SupplementLabel {
            var sheet = LabelSheet()
            if hasTablet {
                sheet.row((0.05, "Wartość odżywcza"), (0.45, "w 100 g"), (0.65, "w 1 tabletce (4 g)"))
                sheet.row((0.05, "Witamina C"), (0.45, "2000 mg"), (0.65, "80 mg"))
                sheet.row((0.05, "Magnez"), (0.45, "5000 mg"), (0.65, "200 mg"))
            } else {
                sheet.text("Tabletki musujące")
                sheet.row((0.05, "Wartość odżywcza"), (0.45, "w 100 g"))
                sheet.row((0.05, "Witamina C"), (0.45, "2000 mg"))
                sheet.row((0.05, "Magnez"), (0.45, "5000 mg"))
            }
            return try #require(SupplementLabel([sheet.image()]))
        }
        let panel = try label(true).ingredients(countedIn: .tablet)
        #expect(panel.servingUnits == 1 && panel.lines.map(\.amount) == [StatedAmount(80, .mg), StatedAmount(200, .mg)])
        let open = try label(false).ingredients(countedIn: .tablet)
        #expect(open.servingUnits == 0 && open.lines.map(\.nutrient) == [.vitaminC, .magnesium] && open.lines.allSatisfy(\.isUnstated))
        #expect(open.lines.allSatisfy { $0.visibleText?.hasSuffix(" / 100 g") == true })
    }

    /// A row that could not be read stays in the list. Without it the label would seem to say nothing about zinc.
    @Test func whatCouldNotBeReadIsUnknownAndNotLeftOut() throws {
        let panel = try #require(label("Склад на 1 капсулу\nВітамін C 80 мг\nКальцій 120 мг\nЦинк l0 мг")).ingredients(countedIn: .capsule)
        let zinc = try #require(panel.lines.first { $0.nutrient == .zinc })
        #expect(zinc.isUnstated && zinc.visibleText?.contains("l0") == true)
        #expect(panel.amountsPerServing[.zinc] == .unknown(.referenceRequired))
        #expect(panel.lines.count == 3)
    }

    /// Glare hid the number, or the whole value.
    @Test func aNameWithoutAValueStaysInTheList() throws {
        let panel = try #require(label("Склад на 1 капсулу\nВітамін C 80 мг\nЦинк\nСелен 55 мкг")).ingredients(countedIn: .capsule)
        #expect(panel.lines.count == 3)
        let zinc = try #require(panel.lines.first { $0.nutrient == .zinc })
        #expect(zinc.isUnstated && zinc.visibleText == "Цинк")
        // A sentence about a vitamin, or the name of the product, is no row of the table.
        let other = try #require(label("Омега-3 з вітаміном E\nСклад на 1 капсулу\nЕПК 180 мг\nДГК 120 мг\n\nВітамін D підтримує нормальний стан кісток і зубів"))
        #expect(other.ingredients(countedIn: .capsule).lines.map(\.nutrient) == [.epa, .dha])
    }

    /// Read as one capsule, every amount would count twice.
    @Test(arguments: [
        "Вміст активних речовин у 2-х капсулах", "Two capsules provide:", "Dwie kapsułki zawierają:", "Поживна цінність на дві капсули",
        "Вміст активних речовин у 2х капсулах", "Активні речовини у двох капсулах",
    ])
    func twoCapsulesInEveryNotation(_ heading: String) throws {
        let label = try #require(label("\(heading)\nВітамін C 80 мг\nЦинк 10 мг"))
        #expect(label.ingredients(countedIn: .capsule).servingUnits == 2, "\(heading)")
    }

    /// How many nobody can read: the form asks.
    @Test(arguments: ["Капсули містять активні речовини:", "Capsules provide:", "Активні речовини у кількох капсулах"])
    func anUnknownNumberOfCapsulesIsAskedFor(_ heading: String) throws {
        let label = try #require(label("\(heading)\nВітамін C 80 мг\nЦинк 10 мг"))
        #expect(label.ingredients(countedIn: .capsule).servingUnits == 0, "\(heading)")
    }

    @Test func twoPicturesThatDisagreeLeaveTheAmountOpen() throws {
        let panel = try #require(label(
            "Склад на 1 капсулу\nВітамін C 80 мг\nЦинк 10 мг", "Склад на 1 капсулу\nВітамін C 60 мг\nЦинк 10 мг"
        )).ingredients(countedIn: .capsule)
        #expect(panel.lines.first { $0.nutrient == .zinc }?.amount == StatedAmount(10, .mg))
        #expect(panel.lines.first { $0.nutrient == .vitaminC }?.isUnstated == true)
    }

    /// photos-40. The title of a single vitamin looks like a row of the table, and directions look like a title.
    @Test func theNameIsTheTitleAndNeverTheDirections() throws {
        func pack(_ lines: (text: String, scale: Double)...) throws -> SupplementLabel {
            var sheet = LabelSheet()
            for line in lines { sheet.text(line.text, scale: line.scale) }
            sheet.gap()
            sheet.text("Склад на 1 капсулу", "Вітамін D3 50 мкг (2000 МО)", "Цинк 10 мг", "Приймати по 1 капсулі на день")
            return try #require(SupplementLabel([sheet.image()]))
        }
        #expect(try pack(("Вітамін D3 2000 МО", 2), ("Harmonia", 1.5), ("60 капсул", 1)).name == "Вітамін D3 2000 МО")
        #expect(try pack(("Harmonia Forte вітаміни", 2), ("з цинком і вітаміном D", 1.5)).name == "Harmonia Forte вітаміни", "The larger one")
        #expect(try pack(("Мультивітаміни", 1), ("з цинком і вітаміном D", 1.2)).name == "Мультивітаміни", "Tails of letters are no larger print")
        #expect(try pack(("Вітамін D3 2000 МО", 2)).ingredients(countedIn: .capsule).lines.map(\.nutrient) == [.vitaminD, .zinc])

        // Brackets make a row of the table look tall. Below its heading nothing is a title.
        var table = LabelSheet()
        table.text("Склад на 2 капсули")
        table.text("Вітамін A (бета-каротин) 6 мг", scale: 1.8)
        table.text("Вітамін C 80 мг", "Цинк 10 мг")
        #expect(try #require(SupplementLabel([table.image()])).name == nil)
        var front = LabelSheet()
        front.text("Вітамін D3 2000 МО", scale: 2)
        front.text("60 капсул", "Дієтична добавка")
        #expect(SupplementLabel([front.image()])?.name == "Вітамін D3 2000 МО")

        // Pasted text has no large print, and the order of its lines decides.
        let pasted = """
            Вітамін D3 2000 МО
            Harmonia
            60 капсул
            Склад на 1 капсулу: вітамін D3 50 мкг (2000 МО)
            Приймати по 1 капсулі на день
            """
        #expect(try #require(label(pasted)).name == "Вітамін D3 2000 МО")
        // A row of the table is no title, so the name stays open rather than wrong.
        let back = try #require(label("Склад на 1 капсулу\nВітамін D3 50 мкг (2000 МО)\nПриймати по 1 капсулі на день"))
        #expect(back.name == nil && back.isSupplement)
    }

    /// Vitamin D for children is mostly sold as drops.
    @Test func dropsAreCountedInDrops() throws {
        let drops = try #require(label("Вітамін D3 краплі\nВміст в 1 краплі: вітамін D3 12,5 мкг (500 МО)"))
        #expect(drops.isSupplement && drops.pill == .drop && drops.form == .drops)
        #expect(drops.ingredients(countedIn: .drop).lines.map(\.nutrient) == [.vitaminD])
        #expect(try #require(label("Kapsułki\nWitamina C 80 mg\nCynk 10 mg")).form == .capsule)
        #expect(label("Шоколадні краплі\nПоживна цінність на 100 г\nЕнергія 510 ккал\nЖири 28 г\nЗалізо 8 мг")?.isSupplement == false)
    }

    /// photos-40. A box of medicine has no ingredients to read, and asking for its nutrition table would lead nowhere.
    @Test func aBoxOfMedicineShowsPillsAndCoffeeDoesNot() {
        func showsPills(_ text: String) -> Bool { SupplementLabel.showsPills([RecognizedImage(id: "img-1", text: text)]) }
        #expect(showsPills("Ібупрофен 200 мг\n20 таблеток\nПриймати по 1 таблетці 3 рази на день"))
        #expect(showsPills("Ibuprofen 200 mg\n20 tabletek"))
        #expect(showsPills("Краплі в ніс\nСпосіб застосування: приймати за призначенням"))
        #expect(showsPills("Вітамін D3 2000 МО\n60 капсул"))
        #expect(!showsPills("Кава в капсулах\n10 капсул, 55 г"))
        #expect(!showsPills("Кава в капсулах\nПоживна цінність на 100 мл\nЕнергія 2 ккал\nКофеїн 80 мг"))
        #expect(!showsPills("Мінеральна вода\nКальцій 120 мг, магній 40 мг\n500 мл"))
        #expect(!showsPills("Борщ 180 ккал\n125 грн"))
        #expect(!SupplementLabel.showsPills([]))
    }

    /// Food stays food, also when it is counted in pieces or comes in capsules.
    @Test func onlyPillsAreSupplements() throws {
        func isSupplement(_ text: String) -> Bool { label(text)?.isSupplement == true }
        #expect(isSupplement("Supplement Facts\nServing size 2 tablets\nAmount per serving\nVitamin C 500 mg\nZinc 10 mg"))
        #expect(isSupplement("Kapsułki\nWitamina C 80 mg\nCynk 10 mg"), "The heading is not in the picture")
        #expect(isSupplement("Шипучі таблетки\nСклад на 1 таблетку\nЕнергія 8 ккал\nВуглеводи 0,5 г\nВітамін C 1000 мг"))
        #expect(!isSupplement("Поживна цінність на 1 батончик\nЕнергія 180 ккал\nБілки 20 г\nЖири 6 г\nВуглеводи 15 г"))
        #expect(!isSupplement("Кава в капсулах\nПоживна цінність на 100 мл\nЕнергія 2 ккал\nБілки 0,1 г"))
        #expect(!isSupplement("Молоко\nПоживна цінність на 100 мл\nЕнергія 52 ккал\nКальцій 120 мг"))
        #expect(label("Рецепт\nЛікар: приймати 2 таблетки на день") == nil, "Directions are not ingredients")
    }
}
