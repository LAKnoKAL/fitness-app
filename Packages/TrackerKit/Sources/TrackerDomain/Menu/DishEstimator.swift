import Foundation

/// Works out what a dish holds.
///
/// Nutrition printed on the menu comes first, then a complete record of the dish, then an estimate from its
/// ingredients. Only one of them is used, never a mix: a printed 640 kcal already includes the oil.
public struct DishEstimator: Sendable {
    private let foods: [String: ReferenceFood]
    private let records: [FoodSnapshot]
    private let language: AppLanguage

    /// - Parameter records: Complete dishes whose values are known, such as a label or this restaurant's own table.
    ///   One is used only when its name has the same words as the dish on the menu.
    public init(
        foods: [ReferenceFood] = ReferenceFoods.all, records: [FoodSnapshot] = [], language: AppLanguage = .ukrainian
    ) {
        self.foods = Dictionary(foods.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.records = records
        self.language = language
    }

    /// Dishes whose values the person knows from before: finished food, entered by hand or printed by a restaurant.
    ///
    /// A package "Рис" holds the values of dry rice, and an estimate must not come back as something known, so neither is one.
    public static func records(library: [FoodItem], meals: [MealEntry]) -> [FoodSnapshot] {
        let eaten = MealSuggestions.recentComponents(from: meals, limit: 200).filter(\.assumptions.isEmpty).map(\.food)
        return (library.map(\.snapshot) + eaten).filter { food in
            [.manual, .restaurant].contains(food.source.kind) && food.energyOrigin != .estimatedFromMacros
                && (food.basis.unit == .serving || food.state == .asPrepared)
        }
    }

    public func estimate(_ dish: MenuDish) -> Result<DishEstimate, DishUnscored> {
        if let printed = printedFood(dish) { return whole(printed, .printed, dish) }
        // A record per 100 g needs the printed weight. Without it the ingredients say more.
        if let record = record(for: dish), case .success(let known) = whole(record, .record, dish) { return .success(known) }
        return DishReader.read(name: dish.name, details: dish.details).flatMap { fromIngredients($0, dish) }
    }

    /// What to log for a dish without an estimate. Everything the menu did not say stays unknown: with nutrition
    /// per 100 g only the weight is missing, otherwise the composition is.
    func unknownComponent(_ dish: MenuDish) -> MealComponent {
        let id = StableID.make("menu-component", dish.id.uuidString, "whole")
        if let known = printedFood(dish) ?? record(for: dish) {
            return MealComponent(id: id, food: known, portion: .unknown(for: known, evidence: QuantityEvidence(.menu)))
        }
        let food = FoodSnapshot(
            id: StableID.make("menu-food", dish.id.uuidString), name: dish.name, basis: Measure(1, .serving),
            nutrients: NutrientVector(),
            packaging: Packaging(servingSize: dish.portion.map { Measure($0.total, $0.unit) }),
            state: .asPrepared, dairy: dish.dairy.status, energyOrigin: .unknown, source: FoodSource(kind: .restaurant)
        )
        return MealComponent(
            id: id, food: food, quantity: EnteredQuantity(1, .serving, state: food.state),
            evidence: QuantityEvidence(.menu)
        )
    }

    // MARK: Known as a whole

    private func printedFood(_ dish: MenuDish) -> FoodSnapshot? {
        guard let nutrition = dish.nutrition else { return nil }
        let label = LabelNormalizer.normalize(nutrition.facts, basis: nutrition.basis)
        guard label.nutrients[.energy] != nil else { return nil }
        return FoodSnapshot(
            id: StableID.make("menu-food", dish.id.uuidString), name: dish.name, basis: nutrition.basis,
            nutrients: label.nutrients,
            packaging: Packaging(servingSize: dish.portion.map { Measure($0.total, $0.unit) }),
            state: .asPrepared, dairy: dish.dairy.status, energyOrigin: label.energyOrigin,
            source: FoodSource(kind: .restaurant), originalFacts: nutrition.facts
        )
    }

    private func record(for dish: MenuDish) -> FoodSnapshot? {
        let words = Set(TextNormalizer.words(dish.name))
        guard !words.isEmpty else { return nil }
        return records.filter { $0.nutrients[.energy] != nil && Set(TextNormalizer.words($0.name)) == words }
            .min { ($0.source.kind.precedence, $0.id.uuidString) < ($1.source.kind.precedence, $1.id.uuidString) }
    }

    private func whole(
        _ food: FoodSnapshot, _ basis: DishEstimate.Basis, _ dish: MenuDish
    ) -> Result<DishEstimate, DishUnscored> {
        // One serving is what the restaurant serves. Values per 100 g need the printed weight.
        var quantities = [EnteredQuantity(1, .serving, state: food.state)]
        if let portion = dish.portion {
            let weight = EnteredQuantity(portion.total, portion.unit, state: food.state)
            quantities.insert(weight, at: food.basis.unit == .serving ? 1 : 0)
        }
        for quantity in quantities {
            let component = MealComponent(
                id: StableID.make("menu-component", dish.id.uuidString, "whole"), food: food, quantity: quantity,
                evidence: QuantityEvidence(.menu)
            )
            guard let contribution = component.contribution else { continue }
            var totals = NutrientTotals()
            totals.add(contribution)
            let plate = DishPlate(amounts: [quantity.value], withoutNutrients: 0, totals: totals)
            return .success(DishEstimate(
                basis: basis, components: [component], parts: [.whole], ingredients: [], lightest: plate, usual: plate, richest: plate,
                notCounted: [], split: nil
            ))
        }
        return .failure(.weightNotStated)
    }

    // MARK: From ingredients

    private struct Part {
        let ingredient: DishIngredient
        let food: FoodSnapshot
        /// Kilocalories per gram.
        let density: Rational
        let assumptions: [DishAssumption]
    }

    private func fromIngredients(_ reading: DishReading, _ dish: MenuDish) -> Result<DishEstimate, DishUnscored> {
        let plan = PlatePlan(reading, weight: dish.portion?.total)
        var parts: [Part] = [], missing: [String] = []
        for row in plan.rows {
            guard let reference = foods[row.ingredient.slug], let energy = reference.snapshot.nutrients[.energy]?.value,
                  let density = energy.divided(by: reference.snapshot.basis.amount) else {
                missing.append(row.ingredient.slug)
                continue
            }
            parts.append(Part(
                ingredient: row.ingredient, food: food(reference, for: row.ingredient), density: density,
                assumptions: row.assumptions
            ))
        }
        guard missing.isEmpty else { return .failure(.missingFoods(missing)) }

        // Broth and bones go last: they take part in the split and carry nothing.
        let split = PlateSplit(plan.rows.map(\.amount) + [plan.withoutNutrients], weight: dish.portion?.total)
        let energy = parts.map(\.density) + [0]
        let usual = split.usual

        var common: [DishAssumption] = dish.portion == nil ? [.typicalPortion] : [.splitOfPrintedWeight]
        if dish.portion?.unit == .milliliter { common.append(.volumeAsWeight) }
        if reading.kind == .soup { common.append(.brothWithoutNutrients) }
        let components = parts.indices.map { index in
            let limits = split.limits(of: index)
            return MealComponent(
                id: StableID.make("menu-component", dish.id.uuidString, parts[index].ingredient.key),
                food: parts[index].food,
                quantity: EnteredQuantity(
                    usual[index], .gram, low: limits.low, high: limits.high, state: parts[index].food.state
                ),
                evidence: QuantityEvidence(dish.portion == nil ? .unknown : .menu),
                assumptions: (parts[index].assumptions + common).map(\.rawValue)
            )
        }
        let plates = [split.extreme(energy, most: false), usual, split.extreme(energy, most: true)].map { amounts in
            var totals = NutrientTotals()
            for (part, amount) in zip(parts, amounts) {
                totals.add(part.food.nutrients.scaled(by: amount / part.food.basis.amount))
            }
            return DishPlate(amounts: Array(amounts.dropLast()), withoutNutrients: amounts.last ?? 0, totals: totals)
        }
        return .success(DishEstimate(
            basis: .ingredients, components: components, parts: parts.map(\.ingredient.role), ingredients: parts.map(\.ingredient), lightest: plates[0],
            usual: plates[1], richest: plates[2], notCounted: reading.unrecognized, split: split
        ))
    }

    private func food(_ reference: ReferenceFood, for ingredient: DishIngredient) -> FoodSnapshot {
        var food = reference.snapshot(named: language)
        if let name = ingredient.names[language] { food.name = name }
        if ingredient.tags.contains(.dairy) { food.dairy = .explicit }
        return food
    }
}
