import Foundation

/// A label turned into a food the diary can use, together with everything that needs a look first.
public struct LabelFood: Sendable, Hashable {
    /// `nil` when the label has no nutrition facts with a stated basis. The name is empty when none was found.
    public var snapshot: FoodSnapshot?
    public var warnings: [LabelWarning]
    public var unreadable: [UnreadableField]
    public var conflicts: [LabelConflict]

    /// Nothing contradicts itself and nothing looked misread. A person still confirms it.
    public var isClean: Bool { snapshot != nil && warnings.isEmpty && unreadable.isEmpty && conflicts.isEmpty }
}

extension LabelReading {
    /// The column to calculate with: per 100 g or 100 ml of the product as it is sold, if the label has it.
    public var preferredPanel: NutritionPanel? {
        let usable = panels.filter { $0.basis != nil }
        func rank(_ panel: NutritionPanel) -> (Int, Int, Int) {
            let core = Set(panel.facts.map(\.nutrient)).intersection([.energy] + NutrientID.macros).count
            let isSold = panel.state != .asPrepared && panel.state != .cooked
            let isHundred = panel.basis == .per100g || panel.basis == .per100ml
            return (isSold ? 1 : 0, core, isHundred ? 1 : 0)
        }
        return usable.reduce(nil) { best, panel in
            guard let best else { return panel }
            return rank(panel) > rank(best) ? panel : best
        }
    }

    /// Converts one column to a food. The net weight goes to the packaging and is never an amount that was eaten.
    ///
    /// Unreadable and conflicting values are left out, so they stay unknown until someone confirms them. The same label
    /// gives the same identifier.
    public func food(from panel: NutritionPanel? = nil, accessedOn: LocalDate? = nil) -> LabelFood {
        guard let panel = panel ?? preferredPanel, let basis = panel.basis else {
            return LabelFood(snapshot: nil, warnings: [], unreadable: unreadable, conflicts: conflicts)
        }
        let isRelevant = { (field: LabelField) in
            guard case .nutrient(_, let other) = field else { return true }
            return other == nil || other == basis
        }
        let unreadable = unreadable.filter { isRelevant($0.field) }, conflicts = conflicts.filter { isRelevant($0.field) }
        // An estimate from macronutrients would hide that the printed energy still has to be checked.
        let hasOpenEnergy = (unreadable.map(\.field) + conflicts.map(\.field)).contains { field in
            if case .nutrient(.energy, _) = field { true } else { false }
        }
        let label = LabelNormalizer.normalize(
            panel.facts, basis: basis, convention: panel.carbohydrateConvention, allowMacroEnergy: !hasOpenEnergy
        )
        let name = names.first?.text ?? "", brand = brands.first?.text, barcode = barcodes.count == 1 ? barcodes[0] : nil
        let identity = panel.facts.map { fact in
            "\(fact.nutrient.rawValue)=\(fact.value?.canonicalText ?? "")\(fact.unit.rawValue)"
        }.joined(separator: ";")
        let snapshot = FoodSnapshot(
            id: StableID.make("label-food", name, barcode ?? "", basis.unit.rawValue, basis.amount.canonicalText, identity),
            name: name, brand: brand == name ? nil : brand, barcode: barcode, basis: basis, nutrients: label.nutrients,
            packaging: packaging, density: density, calibrations: calibrations, state: panel.state,
            carbohydrateConvention: label.convention, dairy: dairy, energyOrigin: label.energyOrigin,
            source: FoodSource(kind: .label, identifier: barcode, accessedOn: accessedOn), originalFacts: panel.facts
        )
        return LabelFood(snapshot: snapshot, warnings: label.warnings, unreadable: unreadable, conflicts: conflicts)
    }

    /// Grams per millilitre, when the pack states both its weight and its volume.
    private var density: Rational? {
        guard let weight = packaging.netWeight, let volume = packaging.netVolume else { return nil }
        return weight.divided(by: volume)
    }
}
