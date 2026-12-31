import Foundation

/// Turns a named food into an editable component. What nobody said stays unknown and is asked for in the review.
struct ItemResolver {
    let context: ConversationContext

    func resolve(_ named: NamedFood, id: UUID) -> (component: MealComponent, item: ProposedItem) {
        let finder = FoodFinder(context: context)
        let matches = named.energy == nil ? finder.matches(named.name, fatPercentage: named.fatPercentage) : []
        let known = matches.first.flatMap { match in Self.stating(named, about: match.food, id: id).map { (match: match, food: $0) } }
        let best = known?.match
        let dish = known == nil && named.facts.isEmpty ? estimated(named, id: id) : nil
        let food = known?.food ?? Self.packed(named, dish?.food ?? Self.described(named, id: id), id: id)

        var assumptions: Set<ProposedItem.Assumption> = []
        if best?.origin == .reference { assumptions.insert(.genericFood) }
        let portion: Portion
        if named.isPartOpen || Self.hasBones(named) {
            // The amount that was said is more than what was eaten.
            portion = .unknown(for: food, evidence: QuantityEvidence(.user, note: named.words))
        } else if let quantity = named.quantity {
            if named.isUnitAssumed { assumptions.insert(.unit) }
            if named.isTotalAssumed { assumptions.insert(.total) }
            let isInterpreted = named.isUnitAssumed || named.isTotalAssumed || named.isApproximate
            // Ten dumplings are not ten portions.
            let units = dish != nil && quantity.unit == .piece && !quantity.isShare ? [] : named.alternativeUnits
            portion = Portion(
                Self.fit(quantity, units, to: food), deductions: named.deductions,
                evidence: QuantityEvidence(.user, note: isInterpreted ? named.words : nil), for: food
            )
        } else if let usual = best?.usualQuantity {
            assumptions.insert(.usualAmount)
            portion = Portion(usual, evidence: .init(.habit), for: food)
        } else if !named.facts.isEmpty, named.factsBasis == nil {
            portion = Portion(EnteredQuantity(1, .serving), for: food)
        } else {
            portion = .unknown(for: food)
        }
        // Milk with another fat content is not the same milk, but it may be what the person picks.
        var alternatives = best == nil ? finder.matches(named.name) : Array(matches.dropFirst())
        if best == nil, alternatives.isEmpty { alternatives = finder.similar(to: named.name) }
        let stored = assumptions.map(\.rawValue) + (named.isApproximate && portion.problem != .missing(.amount) ? [Self.approximate] : [])
        // An ordinary portion is only taken for granted when the amount is a portion or a part of one.
        let isOrdinary = portion.resolved != nil && portion.entered.unit == .serving
        let ofDish = (dish?.assumptions ?? []).filter { $0 != DishAssumption.typicalPortion.rawValue || isOrdinary }
        return (
            MealComponent(id: id, food: food, portion: portion, link: best?.link, assumptions: stored.sorted() + ofDish),
            ProposedItem(
                id: id, phrase: named.name, origin: best?.origin, alternatives: alternatives, assumptions: assumptions
            )
        )
    }

    /// "Десь 200 г", kept with the assumptions of the entry.
    static let approximate = "approximate"

    /// The first unit the food can turn into its own basis: half of a pack when the pack weight is known.
    static func fit(_ quantity: EnteredQuantity, _ alternatives: [MeasureUnit], to food: FoodSnapshot) -> EnteredQuantity {
        for unit in [quantity.unit] + alternatives {
            var candidate = quantity
            candidate.unit = unit
            if Portion(candidate, for: food).resolved != nil { return candidate }
        }
        return quantity
    }

    /// A whole fish is weighed with head and bones, so its weight does not say how much was eaten.
    private static func hasBones(_ named: NamedFood) -> Bool {
        guard named.quantity?.unit == .gram, !named.deductions.contains(where: { $0.reason == .inedible }) else { return false }
        if named.isWeighedWithBones { return true }
        guard named.isWhole else { return false }
        let terms = DishLexicon.terms.matches(in: TextNormalizer.words(named.name)).map(\.value)
        return !terms.contains { if case .fillet = $0 { true } else { false } } && terms.contains { term in
            guard case .food(let ingredient) = term else { return false }
            return ingredient.tags.contains(.fish) || ["chicken", "turkey"].contains(ingredient.key)
        }
    }

    // MARK: Composition

    /// The last step for a dish nothing is known about: what it usually holds. The estimate is for the stated weight, or for that of
    /// the pack a part was eaten of.
    private func estimated(_ named: NamedFood, id: UUID) -> (food: FoodSnapshot, assumptions: [String])? {
        let weighed = [named.quantity, named.packageNet].compactMap(\.self).first { $0.unit == .gram || $0.unit == .milliliter }
        var dish = DishEstimator(language: context.language)
            .food(named: Self.title(named), amount: weighed.map { Measure($0.value * $0.fraction, $0.unit) }, id: id)
        // An ordinary portion does not take the place of a weight that was said.
        if named.hasUnclearWeight { dish?.food.packaging.servingSize = nil }
        return dish
    }

    /// A food known only from the message: its name and perhaps its values.
    private static func described(_ named: NamedFood, id: UUID) -> FoodSnapshot {
        let foodID = StableID.make("named-food", id.uuidString)
        guard !named.facts.isEmpty else {
            return FoodSnapshot(
                id: foodID, name: title(named), basis: named.quantity?.unit == .milliliter ? .per100ml : .per100g,
                nutrients: NutrientVector(), energyOrigin: .unknown
            )
        }
        let basis = named.factsBasis ?? named.quantity.map { Measure($0.value * $0.fraction, $0.unit) } ?? Measure(1, .serving)
        let label = LabelNormalizer.normalize(named.facts, basis: basis)
        return FoodSnapshot(
            id: foodID, name: title(named), basis: basis, nutrients: label.nutrients, energyOrigin: label.energyOrigin,
            originalFacts: named.facts
        )
    }

    /// The food with what the message says about its pack and its nutrients, for this entry only. The saved product stays as it is.
    /// `nil` when a stated nutrient cannot be related to the values of the food.
    private static func stating(_ named: NamedFood, about food: FoodSnapshot, id: UUID) -> FoodSnapshot? {
        var stated = packed(named, food, id: id)
        guard !named.facts.isEmpty else { return stated }
        guard let amount = named.factsBasis ?? named.quantity.map({ Measure($0.value * $0.fraction, $0.unit) }),
              let whole = Portion(EnteredQuantity(amount.amount, amount.unit), for: stated).resolved?.amount,
              let factor = food.basis.amount.divided(by: whole) else { return nil }
        let label = LabelNormalizer.normalize(named.facts, basis: amount, allowMacroEnergy: false)
        for (nutrient, value) in label.nutrients.scaled(by: factor).amounts { stated.nutrients[nutrient] = value }
        stated.id = StableID.make("named-food", id.uuidString)
        stated.originalFacts += named.facts
        return stated
    }

    private static func packed(_ named: NamedFood, _ food: FoodSnapshot, id: UUID) -> FoodSnapshot {
        var food = food
        let known = food.packaging
        if food.packaging.pieces == nil { food.packaging.pieces = named.piecesPerPackage }
        if food.packaging.servings == nil { food.packaging.servings = named.servingsPerPackage }
        if let net = named.packageNet {
            if net.unit == .gram, food.packaging.netWeight == nil { food.packaging.netWeight = net.value * net.fraction }
            if net.unit == .milliliter, food.packaging.netVolume == nil { food.packaging.netVolume = net.value * net.fraction }
        }
        if food.packaging != known { food.id = StableID.make("named-food", id.uuidString) }
        return food
    }

    private static func title(_ named: NamedFood) -> String {
        let isShouted = named.name.count > 3 && named.name == named.name.uppercased()
        let words = FoodWords.nominative(isShouted ? named.name.lowercased() : named.name, after: named.unitBefore)
        var name = words.prefix(1).uppercased() + words.dropFirst()
        if let fat = named.fatPercentage { name += " " + fat.canonicalText.replacingOccurrences(of: ".", with: ",") + " %" }
        return name
    }
}
