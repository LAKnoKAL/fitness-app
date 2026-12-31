import Foundation
import Testing
@testable import TrackerDomain

@Suite struct PictureContentTests {
    @Test func aNutritionTableIsALabel() {
        var sheet = LabelSheet()
        sheet.text("Поживна цінність на 100 г")
        sheet.row((0.05, "Енергетична цінність"), (0.6, "130 ккал"))
        sheet.row((0.05, "Білки"), (0.6, "5,2 г"))
        #expect(PictureContent([sheet.image()]) == .label)
        #expect(PictureContent([sheet.image()]).suggestedMode == .label)
    }

    @Test func aBarcodeAloneIsALabel() {
        #expect(PictureContent([LabelSheet().image(barcode: "4820000000017")]) == .label)
    }

    /// One number with a unit is on many things that are not a label.
    @Test func wordsAndPricesAreNot() {
        var sheet = LabelSheet()
        sheet.text("Борщ 180 ккал", "125 грн", "Дякуємо!")
        #expect(PictureContent([sheet.image()]) == .other)
        #expect(PictureContent([]) == .other)
        #expect(PictureContent([LabelSheet().image()]).suggestedMode == .log)
    }
}

/// A label photographed after the meal belongs to what was logged without it.
@Suite struct EntriesLikeALabelTests {
    private func context(_ meals: [MealEntry]) throws -> ConversationContext {
        let bench = Workbench()
        for meal in meals { try bench.commit(try bench.editor.add(meal, as: .consumed)) }
        return try .load(from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian, selectedDay: day("2026-12-21"))
    }

    private func meal(_ food: FoodSnapshot, _ iso: String) -> MealEntry {
        Sample.meal([MealComponent(food: food, quantity: EnteredQuantity(200, .gram))], at: at(iso, "13:00"))
    }

    private let label = Sample.food("Риба в томатному соусі", [130, "5.2", "8.1", "8.3"], packaging: Packaging(netWeight: 500))

    @Test func findsTheEstimatedEntryOfTheSameFood() throws {
        let estimate = Sample.food("Риба в томатному соусі", [150, 6, 9, 9])
        let found = try context([meal(estimate, "2026-12-20"), meal(Sample.powder, "2026-12-21")]).entries(like: label)
        #expect(found.map(\.component.food.name) == ["Риба в томатному соусі"])
    }

    /// Nothing to correct when the entry already has the values of the label.
    @Test func skipsEntriesThatAlreadyMatch() throws {
        #expect(try context([meal(label, "2026-12-21")]).entries(like: label).isEmpty)
    }

    @Test func skipsOldEntries() throws {
        #expect(try context([meal(Sample.food("Риба в томатному соусі", [150, 6, 9, 9]), "2026-12-15")]).entries(like: label).isEmpty)
    }

    /// A portion of a batch is changed through its recipe, not through one label.
    @Test func skipsPortionsOfABatch() throws {
        let bench = Workbench()
        try bench.commit(try bench.editor.createBatch(Sample.shake(createdAt: at("2026-12-21", "08:00")), portions: []))
        let half = try #require(try bench.reply(to: "випив половину протеїнового коктейлю").entries().first)
        try bench.commit(try bench.editor.add(half.meal, as: .consumed))
        let context = try ConversationContext.load(
            from: bench.engine, now: bench.clock.now, calendar: bench.calendar, language: .ukrainian, selectedDay: day("2026-12-21")
        )
        #expect(context.meals.count == 1)
        #expect(context.entries(like: Sample.food("Протеїновий коктейль", [90, 10, 2, 5])).isEmpty)
    }

    @Test func aLabelWithoutANameFindsOnlyTheSameBarcode() throws {
        var unnamed = label, estimate = Sample.food("Консерва", [150, 6, 9, 9])
        unnamed.name = ""
        #expect(try context([meal(estimate, "2026-12-21")]).entries(like: unnamed).isEmpty)
        unnamed.barcode = "4820000000017"
        estimate.barcode = "4820000000017"
        #expect(try context([meal(estimate, "2026-12-21")]).entries(like: unnamed).count == 1)
    }
}
