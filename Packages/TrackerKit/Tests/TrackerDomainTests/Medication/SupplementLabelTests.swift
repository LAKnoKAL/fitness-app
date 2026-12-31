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

    /// A row that could not be read stays in the list. Without it the label would seem to say nothing about zinc.
    @Test func whatCouldNotBeReadIsUnknownAndNotLeftOut() throws {
        let panel = try #require(label("Склад на 1 капсулу\nВітамін C 80 мг\nКальцій 120 мг\nЦинк l0 мг")).ingredients(countedIn: .capsule)
        let zinc = try #require(panel.lines.first { $0.nutrient == .zinc })
        #expect(zinc.isUnstated && zinc.visibleText?.contains("l0") == true)
        #expect(panel.amountsPerServing[.zinc] == .unknown(.referenceRequired))
        #expect(panel.lines.count == 3)
    }

    @Test func twoPicturesThatDisagreeLeaveTheAmountOpen() throws {
        let panel = try #require(label(
            "Склад на 1 капсулу\nВітамін C 80 мг\nЦинк 10 мг", "Склад на 1 капсулу\nВітамін C 60 мг\nЦинк 10 мг"
        )).ingredients(countedIn: .capsule)
        #expect(panel.lines.first { $0.nutrient == .zinc }?.amount == StatedAmount(10, .mg))
        #expect(panel.lines.first { $0.nutrient == .vitaminC }?.isUnstated == true)
    }

    /// photos-40. The title of a single vitamin looks like a row of the table, and directions look like a title.
    @Test func theNameIsTheLargePrintAndNeverTheDirections() throws {
        func pack(_ title: String, _ further: String? = nil) throws -> SupplementLabel {
            var sheet = LabelSheet()
            sheet.text(title, scale: 2)
            if let further { sheet.text(further, scale: 1.5) }
            sheet.gap()
            sheet.text("60 капсул", "Склад на 1 капсулу: вітамін D3 50 мкг (2000 МО)", "Приймати по 1 капсулі на день")
            return try #require(SupplementLabel([sheet.image()]))
        }
        #expect(try pack("Вітамін D3 2000 МО").name == "Вітамін D3 2000 МО")
        #expect(try pack("Harmonia Forte вітаміни", "з цинком і вітаміном D").name == "Harmonia Forte вітаміни", "The larger one")
        #expect(try pack("Вітамін D3 2000 МО").ingredients(countedIn: .capsule).lines.map(\.nutrient) == [.vitaminD])
        // Pasted text has no large print. Then the name is open rather than an amount to take.
        let pasted = try #require(label("Вітамін D3 2000 МО\nСклад на 1 капсулу: вітамін D3 50 мкг (2000 МО)\nПриймати по 1 капсулі на день"))
        #expect(pasted.name == nil && pasted.isSupplement)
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
