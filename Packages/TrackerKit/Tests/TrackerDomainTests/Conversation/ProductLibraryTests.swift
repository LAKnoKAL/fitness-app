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

    /// photos-21: one code, two recipes. A label bought in Ukraine took the place of the product saved in Poland.
    @Test func oneCodeInTwoCountriesIsTwoProducts() throws {
        func label(_ kcal: Rational, _ market: String?) -> FoodSnapshot {
            var food = self.label("Йогурт", kcal, barcode: "4820000000017")
            food.source.market = market
            return food
        }
        try keep(label(98, "PL"))
        try keep(label(120, "UA"))
        #expect(try energies() == [98, 120])
        for (market, kcal) in [("PL", Rational(98)), ("UA", 120)] {
            let known = try #require(try KnownProduct.find("4820000000017", market: market, before: bench.clock.now, in: bench.engine))
            #expect(known.food.nutrients[.energy]?.value == kcal && known.otherMarket == nil)
        }
        // Each of them goes on with its own labels.
        try keep(label(99, "PL"))
        try keep(label(121, "UA"))
        #expect(try energies() == [99, 121])
        // A third country is one more product. A label that names none updates a product and leaves it its country.
        try keep(label(140, "DE"))
        #expect(try energies() == [99, 121, 140])
        try keep(label(141, nil))
        #expect(try Set(library().map(\.snapshot.source.market)) == ["PL", "UA", "DE"])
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

    // MARK: What an entry finds out

    /// The person's own powder, picked from the library, with what was answered or typed for this entry.
    private func entry(_ food: FoodSnapshot, _ quantity: EnteredQuantity, of item: FoodItem) -> EntryConfirmation {
        let part = MealComponent(food: food, quantity: quantity, link: .food(item.id))
        return EntryConfirmation(meal: Sample.meal([part], at: bench.clock.now, state: .proposed), isPlan: false, operationID: UUID())
    }

    private func product(_ id: UUID) throws -> FoodItem? { try bench.engine.find(FoodItem.self, id)?.value }

    /// "2 мірні ложки", and the question what one of them weighs. It came back with every pick of the same powder.
    @Test func aMeasureAnsweredOnceIsKnownToTheProduct() throws {
        let powder = FoodItem(snapshot: Sample.powder, isFavorite: true)
        try bench.save(powder)
        let answered = try #require(powder.snapshot.answering(.spoonCalibration(.scoop, .level), with: 32))
        let preview = try entry(answered, EnteredQuantity(2, .scoop), of: powder).preview(with: bench.editor)
        #expect(preview.products.map(\.before) == [powder], "The review can say so")
        let receipt = try bench.commit(preview)
        let saved = try #require(try product(powder.id))
        #expect(Portion(EnteredQuantity(1, .scoop), for: saved.snapshot).resolved?.amount == 32)
        #expect(saved.isFavorite && saved.snapshot.name == powder.snapshot.name && saved.snapshot.nutrients == powder.snapshot.nutrients)
        #expect(saved.snapshot.id != powder.snapshot.id)
        try bench.engine.undo(receipt.operation.id)
        #expect(try product(powder.id) == powder)
    }

    @Test func densityAndYieldAreRememberedToo() throws {
        let milk = FoodItem(snapshot: Sample.food("Молоко", [52, 3, "2.5", "4.7"])), rice = FoodItem(snapshot: label("Рис", 350))
        try bench.save(milk)
        try bench.save(rice)
        let parts = [
            MealComponent(
                food: try #require(milk.snapshot.answering(.density, with: "1.03")), quantity: EnteredQuantity(200, .milliliter), link: .food(milk.id)
            ),
            MealComponent(
                food: try #require(rice.snapshot.answering(.cookedYield, with: "2.8")),
                quantity: EnteredQuantity(280, .gram, state: .cooked), link: .food(rice.id)
            ),
        ]
        let meal = Sample.meal(parts, at: bench.clock.now, state: .proposed)
        try bench.commit(try EntryConfirmation(meal: meal, isPlan: false, operationID: UUID()).preview(with: bench.editor))
        #expect(try product(milk.id)?.snapshot.density == "1.03" && product(rice.id)?.snapshot.cookedYield == "2.8")
        #expect(try bench.energy(.day, "2026-12-21") == Rational(206 * 52, 100) + 350)
    }

    /// Two amounts of one food in one meal, each with an answer. One transaction changes a record once.
    @Test func twoAnswersAboutOneProductAreOneChange() throws {
        let powder = FoodItem(snapshot: Sample.powder)
        try bench.save(powder)
        let parts = try [(MeasureUnit.scoop, Rational(32)), (.teaspoon, 5)].map { unit, grams in
            MealComponent(
                food: try #require(powder.snapshot.answering(.spoonCalibration(unit, .level), with: grams)), quantity: EnteredQuantity(1, unit),
                link: .food(powder.id)
            )
        }
        let meal = Sample.meal(parts, at: bench.clock.now, state: .proposed)
        try bench.commit(try EntryConfirmation(meal: meal, isPlan: false, operationID: UUID()).preview(with: bench.editor))
        #expect(try product(powder.id)?.snapshot.calibrations.map(\.equals.amount) == [32, 5])
    }

    /// "Дані продукту" in an entry change that entry only.
    @Test func valuesCorrectedForOneEntryStayInIt() throws {
        let powder = FoodItem(snapshot: Sample.powder)
        try bench.save(powder)
        var corrected = Sample.food("Протеїн, інша партія", [390, 75, 6, 5], packaging: Packaging(netWeight: 900, pieceWeight: 30))
        corrected.state = .cooked
        let preview = try entry(corrected, EnteredQuantity(40, .gram), of: powder).preview(with: bench.editor)
        #expect(preview.products.isEmpty)
        try bench.commit(preview)
        #expect(try product(powder.id) == powder)
    }

    /// The scoop was corrected in the library. An entry from before still carries the old weight.
    @Test func anOldMeasureNeverReplacesACorrectedOne() throws {
        let old = try #require(Sample.powder.answering(.spoonCalibration(.scoop, .level), with: 30))
        let powder = FoodItem(snapshot: try #require(Sample.powder.answering(.spoonCalibration(.scoop, .level), with: 32)))
        try bench.save(powder)
        let preview = try entry(old, EnteredQuantity(1, .scoop), of: powder).preview(with: bench.editor)
        #expect(preview.products.isEmpty)
        try bench.commit(preview)
        #expect(try product(powder.id) == powder)
    }

    /// Logged in a hurry with "2 мірні ложки", and the weight of one was filled in on the next day.
    @Test func aMeasureAnsweredInASavedEntryIsKnownToTheProduct() throws {
        let powder = FoodItem(snapshot: Sample.powder)
        try bench.save(powder)
        let first = entry(powder.snapshot, EnteredQuantity(2, .scoop), of: powder)
        try bench.commit(try first.preview(with: bench.editor))
        #expect(try product(powder.id) == powder)
        var meal = try #require(try bench.engine.find(MealEntry.self, first.meal.id)?.value)
        meal.components[0].setFood(try #require(powder.snapshot.answering(.spoonCalibration(.scoop, .level), with: 32)))
        let change = try bench.editor.replace(meal, expecting: 1).remembering(reader: bench.engine)
        #expect(change.products.count == 1)
        try bench.commit(change)
        #expect(try product(powder.id)?.snapshot.calibrations.map(\.equals.amount) == [32])

        // Somebody removed the measure from the product. Moving the entry does not bring it back.
        try bench.engine.apply({
            var transaction = DiaryTransaction(action: .saveFood)
            try transaction.update(powder, expecting: 2)
            return transaction
        }())
        var moved = try #require(try bench.engine.find(MealEntry.self, meal.id)?.value)
        moved.slot = .snack
        let move = try bench.editor.replace(moved, expecting: 2).remembering(reader: bench.engine)
        #expect(move.products.isEmpty)
    }

    /// diary-5: the same answer given in the conversation. Only that entry learned it, and the next pick of the powder asked again.
    @Test func aMeasureAnsweredInTheConversationIsKnownToTheProduct() throws {
        let powder = FoodItem(snapshot: Sample.powder)
        try bench.save(powder)
        let first = entry(powder.snapshot, EnteredQuantity(2, .scoop), of: powder)
        try bench.commit(try first.preview(with: bench.editor))
        let saved = try #require(try bench.engine.find(MealEntry.self, first.meal.id))
        var part = saved.value.components[0]
        part.setFood(try #require(part.food.answering(.spoonCalibration(.scoop, .level), with: 32)))
        let change = try DiaryCommand.replaceComponent(meal: RecordVersion(saved), part).preview(with: bench.editor, operationID: UUID())
        #expect(change.products.map(\.before) == [powder], "The review can say so")
        let receipt = try bench.commit(change)
        #expect(try product(powder.id)?.snapshot.calibrations.map(\.equals.amount) == [32])
        try bench.engine.undo(receipt.operation.id)
        #expect(try product(powder.id) == powder)
    }

    /// What was found out later about a product is no reason to keep an entry that was wrong.
    @Test func anEntryCanBeTakenBackAfterItsProductLearnedMore() throws {
        let scan = entry(label("Йогурт", 60))
        let first = try bench.commit(try scan.preview(with: bench.editor))
        let yogurt = try #require(try library().first)
        let spoon = try #require(yogurt.snapshot.answering(.spoonCalibration(.tablespoon, .level), with: 20))
        let second = try bench.commit(try entry(spoon, EnteredQuantity(3, .tablespoon), of: yogurt).preview(with: bench.editor))

        try bench.engine.undo(first.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self).count == 1)
        #expect(try product(yogurt.id)?.snapshot.calibrations.count == 1, "The second entry uses it")
        try bench.engine.undo(second.operation.id)
        #expect(try library().isEmpty && bench.engine.fetch(MealEntry.self).isEmpty)
        try bench.engine.undo(try #require(try bench.engine.operation(second.operation.id)?.undoneBy))
        #expect(try product(yogurt.id)?.snapshot.calibrations.count == 1)
    }

    /// "200 г вареної гречки", and then the person's own pack instead of the food from the table. It was counted with the
    /// values of the dry grain, without a question.
    @Test func aCookedWeightIsAskedAboutWhenTheOwnPackIsChosen() throws {
        let pack = FoodItem(snapshot: label("Гречка", 346))
        try bench.save(pack)
        let proposed = try #require(try bench.reply(to: "200 г вареної гречки").entries().first?.meal.components.first)
        #expect(proposed.portion.resolved?.amount == 200 && proposed.food.state == .cooked)
        let chosen = MealComponent(food: pack.snapshot, quantity: proposed.portion.entered, link: .food(pack.id))
        #expect(chosen.portion.problem == .missing(.cookedYield))
        let answered = try #require(pack.snapshot.answering(.cookedYield, with: "3.5"))
        #expect(MealComponent(food: answered, quantity: proposed.portion.entered).contribution?[.energy]?.value == Rational(200 * 346, 350))
    }

    /// "Йогурт 200 г" was learned with 60 kcal. After the product was corrected, the words mean the corrected one.
    @Test func wordsMeanTheProductAsItIsNow() throws {
        let item = FoodItem(snapshot: label("Йогурт", 60))
        try bench.save(item)
        func reply() throws -> MealEntry { try #require(try bench.reply(to: "йогурт 200 г").entries().first).meal }
        let first = try reply()
        try bench.commit(try EntryConfirmation(
            meal: first, isPlan: false, operationID: UUID(), phrases: [first.components[0].id: "йогурт"]
        ).preview(with: bench.editor))
        var corrected = item
        corrected.snapshot.nutrients[.energy] = NutrientAmount(96)
        var transaction = DiaryTransaction(action: .saveFood)
        try transaction.update(corrected, expecting: 1)
        try bench.engine.apply(transaction)
        let again = try reply()
        #expect(again.totals[.energy].known == 192 && again.components[0].link == .food(item.id))
    }

    /// The powder was only ever used in shakes that were divided.
    @Test func whatWentIntoADividedShakeIsKnownByItsName() throws {
        let shake = Batch(name: "Коктейль", createdAt: at("2026-12-20", "18:00"), zoneID: "Europe/Kyiv", ingredients: [
            MealComponent(food: label("Сироватковий концентрат", 390), quantity: EnteredQuantity(40, .gram)),
        ])
        let half = DiaryEditor.component(of: shake, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))
        try bench.commit(try bench.editor.createBatch(shake, portions: [Sample.meal([half], at: at("2026-12-20", "20:00"))]))
        let found = try #require(try bench.reply(to: "сироватковий концентрат 30 г").entries().first?.meal.components.first)
        #expect(found.contribution?[.energy]?.value == 117)
    }
}
