import Foundation

extension Portion {
    /// What a picture shows, while nobody said how much of it was eaten. It counts nothing, and "усе" or "половину" is enough
    /// as an answer.
    static func offering(_ quantity: EnteredQuantity, evidence: QuantityEvidence, for food: FoodSnapshot) -> Portion {
        var portion = unknown(for: food, evidence: evidence)
        portion.entered = quantity
        return portion
    }

    /// The amount in the picture. An amount nobody knows anything about is written as one gram or one serving, and that is no
    /// offer.
    public var offer: EnteredQuantity? {
        problem == .missing(.amount) && evidence.source != .unknown && !(entered.isMeasured && entered.value == 1) ? entered : nil
    }
}

extension MealComponent {
    func offering(_ quantity: EnteredQuantity, evidence: QuantityEvidence) -> MealComponent {
        MealComponent(
            id: id, food: food, portion: .offering(quantity, evidence: evidence, for: food), link: link, assumptions: assumptions
        )
    }

    /// This share of it. Bones and what was left on the plate are shared out with the rest.
    func scaled(by share: Rational) -> MealComponent {
        guard portion.problem != .missing(.amount) else { return self }
        var copy = self
        copy.setPortion(
            portion.entered.scaled(by: share),
            deductions: portion.deductions.map { PortionDeduction(reason: $0.reason, quantity: $0.quantity.scaled(by: share)) },
            evidence: portion.evidence
        )
        return copy
    }

    /// The person ate this much of what the picture shows. It stays an estimate with its range.
    public func eatingOffered(_ share: Rational) -> MealComponent? {
        guard let offer = portion.offer else { return nil }
        var copy = self
        copy.setPortion(offer.eating(share), evidence: portion.evidence)
        return copy
    }

    /// Only the fish of a tin, by the weight that is printed for it. `nil` when there is no such weight, when the pack counts
    /// without its liquid anyway, or when a picture shows how much there was.
    public var withoutLiquid: MealComponent? {
        guard portion.evidence.source != .visualEstimate, food.state != .drained, let drained = food.packaging.drainedWeight else { return nil }
        var copy = self
        copy.setPortion(EnteredQuantity(drained, .gram))
        return copy.portion.resolved == nil ? nil : copy
    }
}

extension MealEntry {
    /// The one missing fact to ask about now: the one with the most energy at stake, and the first of equal ones.
    public var askedFirst: UUID? {
        var best: (id: UUID, stake: Rational)?
        for component in components {
            guard case .missing = component.portion.problem else { continue }
            let basis = component.food.basis
            let amount = component.portion.offer ?? EnteredQuantity(basis.amount, basis.unit)
            let stake = MealComponent(food: component.food, quantity: amount).contribution?[.energy]?.value ?? 0
            if best.map({ stake > $0.stake }) ?? true { best = (component.id, stake) }
        }
        return best?.id
    }
}
