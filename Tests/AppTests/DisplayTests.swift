import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// Numbers and names the way they stand on the screens.
@MainActor
@Suite struct DisplayTests {
    private let powder = FoodSnapshot(name: "Протеїн", nutrients: NutrientVector(energy: 375, protein: 72, fat: 6, carbohydrate: 6))

    /// The label had no line for the energy, so 165 kcal were worked out. They must not look printed.
    @Test func workedOutCaloriesAreAboutRight() {
        var food = powder
        (food.energyOrigin, food.nutrients[.energy]) = (.estimatedFromMacros, NutrientAmount(165, qualifier: .approximate))
        let display = Display(preferences: Preferences())
        #expect(display.energy(of: MealComponent(food: food, quantity: EnteredQuantity(200, .gram))).hasPrefix("≈"))
    }

    /// diary-35: "approximate" stood in a Ukrainian review. Whatever the app assumes by itself is stored as a key.
    @Test func everyAssumptionHasWords() {
        let display = Display(preferences: Preferences())
        let keys = ProposedItem.Assumption.allCases.map(\.rawValue) + DishAssumption.allCases.map(\.rawValue) + ["approximate"]
        for key in keys {
            let words = display.assumption(key)
            #expect(words != key && !words.contains("⟦"), "\(key)")
        }
        #expect(display.assumption("approximate") == tr("meal.assumed.approximate"))
        #expect(display.assumption("Смажено на олії") == "Смажено на олії")
    }

    /// The person's own "2 шт" stood next to "Кількість невідома", only because nobody knew what one weighs.
    @Test func anAmountIsUnknownOnlyWhenNobodyGaveOne() {
        let display = Display(preferences: Preferences())
        let counted = MealComponent(food: powder, quantity: EnteredQuantity(2, .piece))
        #expect(counted.portion.problem != nil && display.portion(counted).hasPrefix("2\u{00A0}"))
        #expect(display.portion(MealComponent(food: powder, portion: .unknown(for: powder))) == tr("common.amountUnknown"))
    }

    @Test func aDayIsNotTornFromItsMonth() throws {
        let display = Display(preferences: Preferences()), day = try #require(LocalDate(iso: "2026-12-19"))
        #expect(display.dayText(day, weekday: true).hasSuffix("19\u{00A0}грудня"))
        #expect(display.dayTitle(day, today: day.adding(days: 5)) == display.dayText(day, weekday: true).capitalizedFirst)
    }

    /// Only a zone of a city has a city.
    @Test func aZoneWithoutACityKeepsItsName() {
        let display = Display(preferences: Preferences())
        for zone in ["GMT", "Etc/GMT+3", "Mars/Olympus"] { #expect(display.zone(zone) == zone) }
        #expect(!display.zone("Europe/Kyiv").contains("/"))
    }
}
