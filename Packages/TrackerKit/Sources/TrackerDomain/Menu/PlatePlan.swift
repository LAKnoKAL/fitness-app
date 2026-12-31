/// Usual amounts of everything on one plate, before the printed weight is known.
struct PlatePlan: Sendable {
    struct Row: Sendable {
        var ingredient: DishIngredient
        var amount: PlateAmount
        var assumptions: [DishAssumption]
    }

    private(set) var rows: [Row] = []
    /// Broth, or head and bones.
    private(set) var withoutNutrients = PlateAmount(0, 0, 0)

    /// - Parameter weight: Printed weight. Only then does a whole fish lose its bones: usual amounts are edible ones.
    init(_ reading: DishReading, weight: Rational?) {
        let isWholeFish = weight != nil && !reading.isFillet
        for item in reading.items {
            var assumptions = item.ingredient.assumptions + item.assumptions
            if isWholeFish, item.ingredient.isServedWhole { assumptions.append(.ediblePartOfWhole) }
            rows.append(Row(
                ingredient: item.ingredient, amount: Self.amount(of: item, in: reading), assumptions: assumptions
            ))
        }
        addFat(reading)
        if reading.kind == .soup { withoutNutrients = PlateAmount(120, 180, 240) }
        for row in rows where isWholeFish && row.ingredient.isServedWhole {
            // About 45 % of a whole cooked fish is head, bones and skin that stay on the plate.
            let edible = row.amount.usual
            withoutNutrients = withoutNutrients + PlateAmount(edible * "0.55", edible * "0.8", edible * "1.2")
        }
        // Proteins first, sauces and fat last, whatever order the menu uses.
        rows = DishPart.allCases.flatMap { part in rows.filter { $0.ingredient.role == part } }
    }

    private static func amount(of item: DishReading.Item, in reading: DishReading) -> PlateAmount {
        let role = item.ingredient.role
        // Two kinds of meat share the place of one. Bacon next to a patty does not.
        func isLarge(_ item: DishReading.Item) -> Bool { item.ingredient.amount.usual >= 100 && !item.isShell }
        let sharing = reading.items.filter { $0.ingredient.role == role && isLarge($0) }.count
        let share = isLarge(item) ? Rational(1, max(sharing, 1)) : 1
        switch role {
        case .protein:
            let size: Rational = switch reading.kind {
            case .plate: 1
            case .salad: "0.6"
            case .soup: "0.4"
            case .filled: "0.7"
            }
            return item.ingredient.amount * (size * share * item.factor)
        case .starch:
            let size: Rational = switch reading.kind {
            case .plate: 1
            case .salad: "0.6"
            case .soup: "0.4"
            case .filled: item.isShell ? 1 : "0.6"
            }
            return item.ingredient.amount * (size * share * item.factor)
        case .vegetable:
            let all: Rational = switch reading.kind {
            case .plate: 110
            case .salad: 160
            case .soup: 90
            case .filled: 50
            }
            let count = reading.items.filter { $0.ingredient.role == .vegetable }.count
            return item.ingredient.amount * (all / Rational(max(count, 1)) * item.factor)
        case .whole, .extra, .coating, .sauce, .fat, .drink:
            return item.ingredient.amount * item.factor
        }
    }

    /// Cooking fat is the part menus never mention and the one that changes a dish most.
    private mutating func addFat(_ reading: DishReading) {
        let hasUnknownSauce = rows.contains { $0.assumptions.contains(.sauceType) }
        let isDressed = rows.contains { $0.ingredient.role == .sauce && $0.ingredient.tags.contains(.egg) }
        var amount = PlateAmount(0, 0, 0), assumptions: [DishAssumption] = [.hiddenOil]
        let needsFat = rows.contains {
            [.protein, .starch, .vegetable].contains($0.ingredient.role) && !$0.ingredient.needsNoFat
        }
        if needsFat, reading.method != .raw {
            amount = switch (reading.kind, reading.method) {
            case (.salad, _): isDressed ? PlateAmount(0, 0, 0) : PlateAmount(5, 12, 20)
            case (.soup, _): PlateAmount(2, 5, 10)
            case (_, .fried): PlateAmount(8, 15, 28)
            case (_, .baked): PlateAmount(3, 7, 14)
            case (_, .boiled): PlateAmount(0, 3, 8)
            case (.filled, _): PlateAmount(3, 7, 15)
            default:
                // Plain rice or vegetables on the side get less than a main course.
                rows.contains { $0.ingredient.role == .protein } ? PlateAmount(5, 10, 20) : PlateAmount(1, 5, 12)
            }
        }
        if hasUnknownSauce {
            // "Соус" may be soy sauce or mayonnaise. The richest plate gets the oily one.
            if reading.kind == .salad {
                rows.removeAll { $0.ingredient.genericFor == .sauce }
            } else {
                amount = amount + PlateAmount(0, 4, 12)
            }
            assumptions.append(.sauceType)
        }
        // A named oil or butter is the cooking fat. It is not added a second time.
        if let named = rows.firstIndex(where: { $0.ingredient.role == .fat && !$0.ingredient.tags.contains(.sauce) }) {
            if amount.usual > rows[named].amount.usual { rows[named].amount = amount }
            rows[named].assumptions += assumptions
        } else if amount.high.isPositive {
            rows.append(Row(ingredient: DishFoods.hiddenOil, amount: amount, assumptions: assumptions))
        }
    }
}

/// Every way the parts of one plate can add up.
///
/// With a printed weight, the usual amounts are scaled to it and every other version weighs the same, so more
/// oil always means less of something else.
struct PlateSplit: Sendable, Hashable {
    /// Limits of each part, already scaled to the weight.
    private let limits: [PlateAmount]
    private let weight: Rational?

    init(_ limits: [PlateAmount], weight: Rational?) {
        if let weight, weight.isPositive, let scale = weight.divided(by: limits.map(\.usual).sum()) {
            self.limits = limits.map { $0 * scale }
            self.weight = weight
        } else {
            self.limits = limits
            self.weight = nil
        }
    }

    var usual: [Rational] { rounded(limits.map(\.usual)) }

    /// The plate with the least, or the most, of something that has this much in every gram of each part.
    func extreme(_ density: [Rational], most: Bool) -> [Rational] {
        guard let weight else { return rounded(limits.map { most ? $0.high : $0.low }) }
        // Everything gets its least amount. What is left of the weight goes to the best candidates in order.
        var amounts = limits.map(\.low)
        var left = weight - amounts.sum()
        let ascending = limits.indices.sorted { (density[$0], $0) < (density[$1], $1) }
        for index in most ? ascending.reversed() : ascending where left.isPositive {
            let extra = min(left, limits[index].high - limits[index].low)
            amounts[index] += extra
            left -= extra
        }
        return rounded(amounts)
    }

    /// Least and most of one part while all others stay within their limits.
    func limits(of index: Int) -> (low: Rational, high: Rational) {
        let own = limits[index]
        guard let weight else { return (Self.floor(own.low), -Self.floor(-own.high)) }
        let others = limits.indices.filter { $0 != index }.map { limits[$0] }
        let low = max(own.low, weight - others.map(\.high).sum())
        let high = min(own.high, weight - others.map(\.low).sum())
        return keepsGrams ? (low, high) : (Self.floor(low), -Self.floor(-high))
    }

    /// On a tiny plate a whole gram would erase the smallest part.
    private var keepsGrams: Bool { limits.contains { $0.usual < 1 && $0.high.isPositive } }

    /// An estimate of "231.277 g" pretends to know too much. Rounds to grams and keeps the total exact.
    private func rounded(_ amounts: [Rational]) -> [Rational] {
        if keepsGrams { return amounts }
        guard let weight else { return amounts.map { $0.rounded(places: 0) } }
        var result = amounts.map(Self.floor)
        var left = weight - result.sum()
        for index in amounts.indices.sorted(by: { (amounts[$1] - result[$1], $0) < (amounts[$0] - result[$0], $1) })
        where left.isPositive {
            let extra = min(left, 1)
            result[index] += extra
            left -= extra
        }
        return result
    }

    private static func floor(_ value: Rational) -> Rational {
        let nearest = value.rounded(places: 0)
        return nearest > value ? nearest - 1 : nearest
    }
}
