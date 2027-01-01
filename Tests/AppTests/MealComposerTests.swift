import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// What saving a reviewed entry does besides the entry.
@MainActor
@Suite struct MealComposerTests {
    private struct Clock: TimeSource { let now: Date }

    private func open(now: Date? = nil) async -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: URL.temporaryDirectory.appending(path: "app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.usesFakeServices = true
        if let now { configuration.clock = Clock(now: now) }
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

    /// The app asks to compare a catalogue entry with the pack. Whoever corrected it lost it for the library.
    @Test func aCorrectedCatalogueEntryIsKept() async throws {
        let app = await open()
        var found = powder
        (found.barcode, found.source) = ("4820000000017", FoodSource(kind: .openFoodFacts, attribution: "Open Food Facts, ODbL"))
        var meal = app.blankMeal()
        meal.components = [MealComponent(food: found, quantity: EnteredQuantity(40, .gram))]
        let composer = MealComposer(new: meal)
        composer.keptComponents = [meal.components[0].id]
        var form = FoodDraftForm(found), part = meal.components[0]
        form.energy = 396
        part.setFood(try #require(form.snapshot))
        composer.update(part)
        #expect(await composer.save(in: app))
        let kept = try await app.load { try $0.fetch(FoodItem.self).map(\.value.snapshot) }
        #expect(kept.map { $0.nutrients[.energy]?.value } == [396] && kept.first?.source.attribution == "Open Food Facts, ODbL")
    }

    /// Yesterday 100 g of the 300 g stayed on the plate, and there were bones. Today there will be bones again.
    @Test func aCopyIsAWholePortion() async {
        let app = await open(), gram = { (amount: Rational) in EnteredQuantity(amount, .gram) }
        var meal = app.blankMeal()
        meal.components = [MealComponent(food: powder, quantity: gram(300), deductions: [
            PortionDeduction(reason: .leftover, quantity: gram(100)), PortionDeduction(reason: .inedible, quantity: gram(50)),
        ])]
        #expect(app.composer(copying: meal).meal.components[0].portion.resolved?.amount == 250)
        let display = Display(preferences: Preferences())
        #expect(display.portion(meal.components[0]) == [300, 100, 50].map { display.quantity(gram($0)) }.joined(separator: " − "))
    }

    /// 20:00 at home in Kyiv is lunch time in New York, where the phone is. The day still goes by the diary.
    @Test func onATripTheMealGoesByTheClockOfThePhone() async throws {
        let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv"), day = try #require(LocalDate(iso: "2026-12-28"))
        let app = await open(now: kyiv.instant(on: day, at: try #require(LocalTime(text: "20:00"))))
        #expect(app.blankMeal().slot == .dinner)
        await app.reminders.pretendTravel(to: try #require(TimeZone(identifier: "America/New_York")))
        #expect(app.blankMeal().slot == .lunch && app.calendar.localDate(of: app.blankMeal().instant) == day)
    }

    /// Repeated in the evening and moved to breakfast: it must not stand after lunch.
    @Test func aRepeatedMealFollowsItsName() async throws {
        let app = await open()
        var meal = app.blankMeal()
        meal.components = [MealComponent(food: powder, quantity: EnteredQuantity(40, .gram))]
        let eaten = MealEntry(slot: .dinner, state: .consumed, instant: app.clock.now, zoneID: "Europe/Kyiv", components: meal.components)
        let offered = try #require(MealSuggestions.repeatable(from: [eaten], now: app.clock.now).first)
        #expect(app.composer(repeating: offered).meal.timePrecision == .mealSlot)
    }
}
