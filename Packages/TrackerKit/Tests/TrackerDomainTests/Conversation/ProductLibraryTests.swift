import Foundation
import Testing
@testable import TrackerDomain

/// What scanning a label does to the products that are saved already.
@Suite struct ProductLibraryTests {
    private let bench = Workbench()

    private func label(
        _ name: String = "Йогурт", _ kcal: Rational? = 60, brand: String? = nil, barcode: String? = nil,
        packaging: Packaging = .none
    ) -> FoodSnapshot {
        FoodSnapshot(
            name: name, brand: brand, barcode: barcode,
            nutrients: NutrientVector(energy: kcal, protein: 3, fat: 2, carbohydrate: 10), packaging: packaging,
            source: FoodSource(kind: .label)
        )
    }

    /// Every scan has identities of its own, also of the same pack.
    private func scannedAgain(_ food: FoodSnapshot) -> FoodSnapshot {
        var copy = food
        copy.id = UUID()
        return copy
    }

    private func entry(_ labels: FoodSnapshot...) -> EntryConfirmation {
        let parts = labels.map { MealComponent(food: $0, portion: .unknown(for: $0)) }
        return EntryConfirmation(
            meal: Sample.meal(parts, at: bench.clock.now, state: .proposed), isPlan: false, operationID: UUID(), products: labels
        )
    }

    @discardableResult
    private func keep(_ labels: FoodSnapshot...) throws -> TransactionReceipt? {
        try bench.editor.keep(labels, operationID: UUID()).map { try bench.engine.apply($0) }
    }

    private func library() throws -> [FoodItem] { try bench.engine.fetch(FoodItem.self).map(\.value) }
    private func energies() throws -> [Rational?] {
        try library().map { $0.snapshot.nutrients[.energy]?.value }.sorted { $0 ?? 0 < $1 ?? 0 }
    }

    // MARK: Two packs at once

    /// The library knows "Йогурт", and two other flavours are photographed together. The app once ended here, as soon as
    /// the review was shown.
    @Test func twoFlavoursWithTheNameOfASavedProductAreProductsOfTheirOwn() throws {
        try keep(label())
        let confirmation = entry(label("Йогурт", 70), label("Йогурт", 95))
        let preview = try confirmation.preview(with: bench.editor)
        #expect(preview.products.map(\.before) == [nil, nil])
        try bench.commit(preview)
        #expect(try energies() == [60, 70, 95])
        let links = try bench.engine.find(MealEntry.self, confirmation.meal.id)?.value.components.map(\.link)
        #expect(links == preview.products.map { .food($0.id) } && Set(links ?? []).count == 2)
    }

    @Test func theSameTwoPacksOnTheNextDayAddNothing() throws {
        let packs = [label("Йогурт", 60), label("Йогурт", 95)]
        try bench.commit(try entry(packs[0], packs[1]).preview(with: bench.editor))
        let again = try entry(scannedAgain(packs[0]), scannedAgain(packs[1])).preview(with: bench.editor)
        #expect(again.products.allSatisfy { !$0.changesLibrary } && Set(again.products.map(\.id)).count == 2)
        try bench.commit(again)
        #expect(try energies() == [60, 95])
        #expect(try bench.engine.fetch(FoodItem.self).allSatisfy { $0.revision == 1 }, "Nothing new, nothing written")
    }

    /// Two photos of one pack, and the person said they are different ones.
    @Test func oneBarcodeIsOneProduct() throws {
        let photos = [label("Йогурт", 61, barcode: "4820000000017"), label("Йогурт", 60, barcode: "4820000000017")]
        let preview = try entry(photos[0], photos[1]).preview(with: bench.editor)
        #expect(preview.products.map(\.foodIDs) == [Set(photos.map(\.id))])
        try bench.commit(preview)
        #expect(try energies() == [60])
        // Each part of the entry keeps the values that were reviewed.
        #expect(preview.meals[0].after?.components.map { $0.food.nutrients[.energy]?.value } == [61, 60])
        #expect(preview.meals[0].after?.components.map(\.link) == [.food(preview.products[0].id), .food(preview.products[0].id)])
        try keep(scannedAgain(photos[0]), scannedAgain(photos[1]))
        #expect(try library().count == 1)
    }

    @Test func productsCanBeKeptWithoutEatingThemWhateverIsSaved() throws {
        try keep(label())
        try keep(label("Йогурт", 70), label("Йогурт", 95))
        #expect(try energies() == [60, 70, 95])
        #expect(try bench.engine.fetch(MealEntry.self).isEmpty)
    }

    // MARK: Which product it is

    /// Milk typed in by hand with the size of a glass. Another carton with the same name is photographed later.
    @Test func aProductThatOnlySharesTheNameStaysAsItIs() throws {
        let mine = FoodItem(
            snapshot: Sample.food("Молоко", [52, 3, "2.5", "4.7"], basis: .per100ml, packaging: Packaging(servingSize: Measure(250, .milliliter))),
            isFavorite: true
        )
        try bench.save(mine)
        let carton = Sample.food("Молоко", [60, 3, "3.2", "4.7"], basis: .per100ml)
        let preview = try entry(carton).preview(with: bench.editor)
        #expect(preview.products.map(\.before) == [nil])
        try bench.commit(preview)
        #expect(try library().count == 2)
        #expect(try bench.engine.find(FoodItem.self, mine.id)?.value == mine)
    }

    /// The app gives every pack without a readable name the same placeholder.
    @Test func packsWithoutANameNeverReplaceEachOther() throws {
        try keep(label("Продукт без назви", 60))
        try keep(label("Продукт без назви", 250))
        #expect(try energies() == [60, 250])
    }

    @Test func aBrandAndTheSameValuesAreTheSameProduct() throws {
        try keep(label("Йогурт", 60, brand: "Зелена ферма"))
        var photo = label("ЙОГУРТ", 60, brand: "ЗЕЛЕНА ФЕРМА", barcode: "4820000000017")
        photo.nutrients[.salt] = NutrientAmount("0.1")
        let change = try #require(try bench.editor.productChanges(keeping: [photo]).first)
        #expect(change.before?.snapshot.name == "Йогурт" && change.changesLibrary)
        try keep(photo)
        let saved = try #require(try library().first?.snapshot)
        #expect(try library().count == 1)
        #expect(saved.name == "Йогурт" && saved.barcode == "4820000000017" && saved.nutrients[.salt]?.value == "0.1")
    }

    @Test(arguments: [
        FoodSnapshot(name: "Йогурт", brand: "Зелена ферма", nutrients: NutrientVector(energy: 95, protein: 3, fat: 2, carbohydrate: 10)),
        FoodSnapshot(name: "Йогурт", brand: "Інша ферма", nutrients: NutrientVector(energy: 60, protein: 3, fat: 2, carbohydrate: 10)),
        FoodSnapshot(name: "Йогурт", nutrients: NutrientVector(energy: 60, protein: 3, fat: 9, carbohydrate: 10)),
        FoodSnapshot(
            name: "Йогурт", brand: "Зелена ферма", basis: .per100ml, nutrients: NutrientVector(energy: 60, protein: 3, fat: 2, carbohydrate: 10)
        ),
        FoodSnapshot(
            name: "Йогурт", brand: "Зелена ферма", nutrients: NutrientVector(energy: 60, protein: 3, fat: 2, carbohydrate: 10),
            packaging: Packaging(netWeight: 400)
        ),
        FoodSnapshot(name: "Йогурт", brand: "Зелена ферма", nutrients: NutrientVector(energy: nil, protein: 3, fat: 2, carbohydrate: 10)),
    ])
    func otherValuesAnotherBrandOrAnotherPackAreAnotherProduct(_ other: FoodSnapshot) throws {
        let saved = label("Йогурт", 60, brand: "Зелена ферма", packaging: Packaging(netWeight: 150))
        try keep(saved)
        try keep(other)
        #expect(try library().count == 2)
        #expect(try library().contains { $0.snapshot == saved })
    }

    // MARK: Bringing a product up to date

    /// The recipe changed. What the person measured or named is printed on no label.
    @Test func aNewLabelKeepsWhatItDoesNotState() throws {
        var mine = label("Мій протеїн", 375, barcode: "4820000000017", packaging: Packaging(
            netWeight: 700, servingSize: Measure(30, .gram), pieceWeight: 5
        ))
        mine.calibrations = [SpoonCalibration(unit: .scoop, equals: Measure(32, .gram), origin: .weighedByUser)]
        mine.nutrients[.iron] = NutrientAmount(4)
        try bench.save(FoodItem(snapshot: mine, isFavorite: true, defaultQuantity: EnteredQuantity(40, .gram)))
        let photo = label("WHEY 100", 390, barcode: "4820000000017", packaging: Packaging(netWeight: 900))
        try keep(photo)

        let saved = try #require(try library().first)
        #expect(try library().count == 1 && saved.isFavorite && saved.defaultQuantity == EnteredQuantity(40, .gram))
        #expect(saved.snapshot.name == "Мій протеїн" && saved.snapshot.nutrients[.energy]?.value == 390)
        #expect(saved.snapshot.packaging == Packaging(netWeight: 900, servingSize: Measure(30, .gram), pieceWeight: 5))
        #expect(saved.snapshot.calibrations == mine.calibrations)
        #expect(saved.snapshot.nutrients[.iron] == nil, "Iron of the old recipe says nothing about the new one")
    }

    /// The energy could not be read this time, and vitamins are on another side of the pack.
    @Test func aPoorPhotoLosesNothing() throws {
        var mine = label("Йогурт", 60, barcode: "4820000000017")
        mine.nutrients[.calcium] = NutrientAmount(120)
        try keep(mine)
        try keep(label("Йогурт", nil, barcode: "4820000000017", packaging: Packaging(netWeight: 150)))
        let saved = try #require(try library().first?.snapshot)
        #expect(saved.nutrients == mine.nutrients && saved.packaging.netWeight == 150)
    }

    /// Open Food Facts asks to be named wherever its data is used. The label states values of its own and no pack size.
    @Test func whatALabelLeavesOpenStillNamesTheCatalogueItCameFrom() throws {
        var found = label("Йогурт", 60, barcode: "4820000000017", packaging: Packaging(netWeight: 400))
        found.source = FoodSource(kind: .openFoodFacts, identifier: "4820000000017", attribution: "Open Food Facts, ODbL")
        try bench.save(FoodItem(snapshot: found))
        try keep(label("Йогурт", 70, barcode: "4820000000017"))
        let completed = try #require(try library().first?.snapshot)
        #expect(completed.nutrients[.energy]?.value == 70 && completed.packaging.netWeight == 400)
        #expect(completed.source.kind == .label && completed.source.attribution == "Open Food Facts, ODbL")
        // Now everything comes from the label.
        try keep(label("Йогурт", 80, barcode: "4820000000017", packaging: Packaging(netWeight: 350)))
        #expect(try library().map(\.snapshot.source) == [FoodSource(kind: .label)])
    }
}
