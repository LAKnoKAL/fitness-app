import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// What saving a reviewed entry does besides the entry.
@MainActor
@Suite struct MealComposerTests {
    private func open() async -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: URL.temporaryDirectory.appending(path: "app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.usesFakeServices = true
        let app = AppModel(configuration: configuration)
        await app.open()
        return app
    }

    private func save(_ food: FoodSnapshot, in app: AppModel) async throws -> FoodItem {
        let item = FoodItem(snapshot: food)
        try await app.update { _ in
            var transaction = DiaryTransaction(action: .saveFood)
            try transaction.create(item)
            return transaction
        }
        return item
    }

    private let powder = FoodSnapshot(name: "Протеїн", nutrients: NutrientVector(energy: 375, protein: 72, fat: 6, carbohydrate: 6))
    private let scoop = MissingFact.spoonCalibration(.scoop, .level)

    /// "2 мірні ложки" of the person's own powder. What one weighs was asked again with every entry.
    @Test func anAnswerInANewEntryIsKeptWithTheProduct() async throws {
        let app = await open(), item = try await save(powder, in: app)
        var meal = app.blankMeal()
        meal.components = [MealComponent(food: item.snapshot, quantity: EnteredQuantity(2, .scoop), link: .food(item.id))]
        let composer = MealComposer(new: meal)
        await composer.refreshPreview(in: app)
        #expect(composer.hasUnresolvedAmounts && !composer.teachesProduct)
        var part = meal.components[0]
        part.setFood(try #require(part.food.answering(scoop, with: 32)))
        composer.update(part)
        await composer.refreshPreview(in: app)
        #expect(composer.teachesProduct, "The review says that the product changes too")
        #expect(await composer.save(in: app))
        let known = try await app.load { try $0.find(FoodItem.self, item.id)?.value.snapshot }
        #expect(known?.calibrations.map(\.equals) == [Measure(32, .gram)])
    }

    /// Saved in a hurry without the weight of a scoop, and opened again to fill it in.
    @Test func anAnswerInASavedEntryIsKeptWithTheProductToo() async throws {
        let app = await open(), item = try await save(powder, in: app)
        var meal = app.blankMeal()
        meal.components = [MealComponent(food: item.snapshot, quantity: EnteredQuantity(2, .scoop), link: .food(item.id))]
        #expect(await MealComposer(new: meal).save(in: app))
        let id = meal.id
        let composer = MealComposer(editing: try #require(try await app.load { try $0.find(MealEntry.self, id) }))
        var part = composer.meal.components[0]
        part.setFood(try #require(part.food.answering(scoop, with: 32)))
        composer.update(part)
        #expect(await composer.save(in: app))
        let known = try await app.load { try $0.find(FoodItem.self, item.id)?.value.snapshot }
        #expect(known?.calibrations.map(\.equals) == [Measure(32, .gram)])
    }
}
