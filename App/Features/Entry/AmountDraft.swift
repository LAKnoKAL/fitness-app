import Foundation
import TrackerDomain

/// What the form for an amount holds. Whatever nobody touches stays as it was, with where it came from.
struct AmountDraft {
    /// One part that was served and not eaten. A fish has bones, and some of it can stay on the plate as well.
    struct Leftover: Identifiable {
        let id = UUID()
        var reason: PortionDeduction.Reason
        var value: Rational?
        var unit: MeasureUnit
        private var original: PortionDeduction?

        init(unit: MeasureUnit) { (reason, value, self.unit) = (.leftover, nil, unit) }

        init(_ deduction: PortionDeduction) {
            // "Half of the 150 g" is stored as a fraction, and the field shows what it comes to.
            (reason, value, unit) = (deduction.reason, deduction.quantity.value * deduction.quantity.fraction, deduction.quantity.unit)
            original = deduction
        }

        var deduction: PortionDeduction? {
            guard let value, value.isPositive else { return nil }
            if let original, original.quantity.value * original.quantity.fraction == value, original.quantity.unit == unit {
                return PortionDeduction(reason: reason, quantity: original.quantity)
            }
            return PortionDeduction(reason: reason, quantity: EnteredQuantity(value, unit))
        }
    }

    let original: MealComponent
    var food: FoodSnapshot
    var value: Rational?
    private(set) var unit: MeasureUnit
    var fraction: Rational
    var fill: SpoonCalibration.Fill
    var state: PreparationState
    var leftovers: [Leftover]

    init(_ component: MealComponent) {
        original = component
        let entered = component.portion.entered
        food = component.food
        value = component.portion.problem == .missing(.amount) ? nil : entered.value
        (unit, fraction, fill, state) = (entered.unit, entered.fraction, entered.fill ?? .level, entered.state)
        leftovers = component.portion.deductions.map(Leftover.init)
    }

    /// The number on screen stays when another unit is chosen. `size` is how much of the stored unit one shown unit holds.
    /// The share that is left of a dish says nothing about grams of it.
    mutating func choose(_ next: MeasureUnit, size: (MeasureUnit) -> Rational) {
        value = value.map { $0 / size(unit) * size(next) }
        if unit == .batch || next == .batch { fraction = 1 }
        unit = next
    }

    /// Only the fish of a tin, by the weight that is printed for it.
    mutating func leaveOutLiquid(_ drained: Rational) { (value, unit) = ((value ?? 1) * drained, .gram) }

    private var hasOriginalAmount: Bool {
        let entered = original.portion.entered
        return original.portion.problem != .missing(.amount) && value == entered.value && unit == entered.unit && fraction == entered.fraction
            && state == entered.state && (!unit.needsCalibration || fill == entered.fill ?? .level)
    }

    /// `nil` while there is no amount.
    var portion: Portion? {
        guard let value, value.isPositive else { return nil }
        let deductions = leftovers.compactMap(\.deduction)
        if hasOriginalAmount {
            return Portion(original.portion.entered, deductions: deductions, evidence: original.portion.evidence, for: food)
        }
        let entered = EnteredQuantity(value, unit, fraction: fraction, fill: unit.needsCalibration ? fill : nil, state: state)
        return Portion(entered, deductions: deductions, for: food)
    }

    var result: MealComponent? {
        portion.map { MealComponent(id: original.id, food: food, portion: $0, link: original.link, assumptions: assumptions) }
    }

    /// An amount or values that were typed here take nothing for granted any more.
    private var assumptions: [String] {
        original.assumptions.filter { stored in
            MealComponent.assumptionsAboutAmount.contains(stored) ? hasOriginalAmount : food.source.kind == original.food.source.kind
        }
    }
}
