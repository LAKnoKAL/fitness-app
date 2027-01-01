import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// The form for an amount, without the screen around it.
@MainActor
@Suite struct AmountDraftTests {
    private func food(_ name: String = "Рис", _ kcal: Rational = 130, packaging: Packaging = .none) -> FoodSnapshot {
        FoodSnapshot(
            name: name, nutrients: NutrientVector(energy: kcal, protein: 3, fat: 0, carbohydrate: 28), packaging: packaging,
            source: FoodSource(kind: .usda)
        )
    }

    private let metric = Display(preferences: Preferences())

    /// A plate from a photo, opened to look at it and closed with "Готово". It once became "entered by you".
    @Test func whatNobodyTouchedStaysAnEstimate() throws {
        let seen = MealComponent(
            food: food(), quantity: EnteredQuantity(180, .gram, low: 120, high: 250),
            deductions: [PortionDeduction(reason: .leftover, quantity: EnteredQuantity(150, .gram, fraction: Rational(1, 3), state: .cooked))],
            evidence: QuantityEvidence(.visualEstimate), assumptions: ["usualAmount", "hidden_oil"]
        )
        #expect(AmountDraft(seen).result == seen)
        // Correcting the food says nothing about the amount.
        var corrected = AmountDraft(seen)
        corrected.food = food("Булгур", 83)
        #expect(corrected.result?.portion.entered == seen.portion.entered && corrected.result?.portion.evidence.source == .visualEstimate)
        // A weighed amount is the person's own, and nothing about it is taken for granted any more.
        var weighed = AmountDraft(seen)
        weighed.value = 200
        let result = try #require(weighed.result)
        #expect(result.portion.evidence.source == .user && result.portion.resolved?.isEstimate == false)
        #expect(result.assumptions == ["hidden_oil"] && result.portion.deductions == seen.portion.deductions)
    }

    /// 250 g of a pot of 600 g are gone. The form opens with the 7/12 that are left, and 200 g are typed.
    @Test func gramsOfASharedDishAreNotCutByTheShareThatIsLeft() {
        let pot = Batch(name: "Рагу", createdAt: .now, zoneID: "Europe/Kyiv", ingredients: [
            MealComponent(food: food("Усе разом", 150), quantity: EnteredQuantity(600, .gram)),
        ], yield: BatchYield(Measure(600, .gram), isMeasured: true))
        var draft = AmountDraft(DiaryEditor.component(of: pot, EnteredQuantity(1, .batch, fraction: Rational(7, 12))))
        draft.choose(.gram, size: metric.size)
        draft.value = 200
        #expect(draft.result?.contribution?[.energy]?.value == 300)
        // "Half of the 500 ml" is another matter.
        var half = AmountDraft(MealComponent(food: food(packaging: Packaging(netWeight: 400)), quantity: EnteredQuantity(1, .package, fraction: Rational(1, 2))))
        half.choose(.gram, size: metric.size)
        #expect(half.fraction == Rational(1, 2))
    }

    /// Tuna, 130 g without the liquid. In ounces the button once logged 130 ounces.
    @Test func theDrainedWeightIsTheSameInEveryUnit() {
        var preferences = Preferences()
        preferences.massUnit = .imperial
        let imperial = Display(preferences: preferences), tin = food("Тунець", 116, packaging: Packaging(netWeight: 185, drainedWeight: 130))
        var draft = AmountDraft(MealComponent(food: tin, quantity: EnteredQuantity(1, .package)))
        draft.leaveOutLiquid(130)
        #expect(draft.portion?.resolved?.amount == 130)
        // The number on screen stays when the unit is changed by hand.
        draft.value = 5
        draft.choose(.piece, size: imperial.size)
        draft.value = 5
        draft.choose(.gram, size: imperial.size)
        #expect(draft.value == 5 * imperial.size(of: .gram))
    }
}
