import Foundation

/// Orders the dishes of a menu for one person, on the phone.
///
/// Sold-out dishes, drinks and anything the person avoids are set aside. A dish leaves the shortlist only when
/// another one is at least as good on every dimension and better on one. What remains is ordered by suitability,
/// fit to the meal size, the person's priority, certainty of the portion and price.
public struct MenuRanker: Sendable {
    private let estimator: DishEstimator

    public init(estimator: DishEstimator = DishEstimator()) { self.estimator = estimator }

    /// Extras printed next to a dish never count: nobody has asked for them yet.
    public func advise(_ dishes: [MenuDish], for request: OrderRequest) -> OrderAdvice {
        let exclusions = request.preferences.exclusions.compactMap(DishExclusion.init)
        let looks = dishes.map { dish in
            let result = dish.availability == .soldOut ? nil : estimator.estimate(dish), estimate = try? result?.get()
            let safety = DishSafety(dish, estimate: estimate, preferences: request.preferences, exclusions: exclusions)
            return (dish: dish, result: result, estimate: estimate, safety: safety)
        }
        let isSizeOpen = request.size == nil && request.energyInterval == nil
        var request = request
        if request.targets[.energy] == nil, request.energyInterval == nil {
            request.energyInterval = Self.interval(of: looks.compactMap { look in
                look.safety.conflict == nil && look.estimate?.isDrink != true ? look.estimate?.range(of: .energy)?.usual : nil
            }, request.size, request.hoursToNextMeal)
        }
        let goals = MealGoals(request)
        let currency = Self.mainCurrency(of: dishes)
        let compared = Self.dimensions(goals, request, hasPrices: currency != nil)
        var setAside: [OrderAdvice.SetAside] = [], unscored: [OrderAdvice.Unscored] = [], candidates: [Candidate] = []
        for (dish, result, estimate, safety) in looks {
            if dish.availability == .soldOut {
                setAside.append(.init(dish: dish, reason: .soldOut))
            } else if let conflict = safety.conflict {
                setAside.append(.init(dish: dish, reason: conflict))
            } else if estimate?.isDrink == true || result == .failure(.drink) {
                setAside.append(.init(dish: dish, reason: .drink))
            } else if let estimate, let energy = estimate.range(of: .energy) {
                candidates.append(Candidate(
                    dish: dish, estimate: estimate, energy: energy, safety: safety, goals: goals, request: request,
                    currency: currency, compared: compared
                ))
            } else if case .failure(let reason) = result {
                unscored.append(.init(dish: dish, reason: reason))
            }
        }

        let ordered = candidates.sorted { $0.precedes($1) }
        let shortlist = ordered.filter { candidate in !ordered.contains { $0.outranks(candidate) } }
        // Whatever outranks a dish is itself outranked only by something still better, so the shortlist has an answer.
        let outranked = ordered.compactMap { candidate in
            shortlist.first { $0.outranks(candidate) }.map { (candidate: candidate, by: $0.ranked.id) }
        }

        let recommendation = shortlist.first
        let others = shortlist.dropFirst() + outranked.map(\.candidate)
        // "The same, but smaller" does not help when the kitchen has run out of it.
        let fallback = others.first { $0.name != recommendation?.name } ?? others.first
        return OrderAdvice(
            recommendation: recommendation?.ranked, fallback: fallback?.ranked,
            why: recommendation.flatMap { best in fallback.map { best.tradeOffs(against: $0) } } ?? [],
            alternatives: shortlist.dropFirst().filter { $0.ranked.id != fallback?.ranked.id }.map(\.ranked),
            outranked: outranked.map { .init(dish: $0.candidate.ranked, by: $0.by) },
            unscored: unscored, setAside: setAside,
            sizeOptions: isSizeOpen ? Self.sizeOptions(shortlist + outranked.map(\.candidate), goals) : [],
            energyInterval: goals.energy, proteinGoal: goals.protein
        )
    }

    /// Without a daily goal "light" can only mean light for this menu: the lowest third of it. Long gaps to the next meal ask
    /// for the upper half of that, short ones for the lower. `nil` when nobody said how much.
    private static func interval(of energies: [Rational], _ size: OrderSize?, _ hours: Rational?) -> ClosedRange<Rational>? {
        let sorted = energies.sorted()
        guard size != nil || hours != nil, !sorted.isEmpty, let index = OrderSize.allCases.firstIndex(of: size ?? .regular) else { return nil }
        let count = OrderSize.allCases.count, first = min(sorted.count * index / count, sorted.count - 1)
        let third = sorted[first..<max(sorted.count * (index + 1) / count, first + 1)]
        guard let low = third.first, let high = third.last else { return nil }
        let middle = (low + high) / 2
        return switch hours {
        case let hours? where hours >= 6: middle...high
        case let hours? where hours <= 2: low...middle
        default: low...high
        }
    }

    private static func dimensions(
        _ goals: MealGoals, _ request: OrderRequest, hasPrices: Bool
    ) -> Set<OrderDimension> {
        var chosen: Set<OrderDimension> = [.suitability, .certainty]
        if goals.energy != nil { chosen.insert(.energy) }
        // Without a goal, more protein is better only for someone who made it the priority.
        if goals.protein != nil || goals.limits[.protein] != nil || request.preferences.priority == .protein {
            chosen.insert(.protein)
        }
        if goals.limits[.fat] != nil { chosen.insert(.fat) }
        if goals.limits[.carbohydrate] != nil { chosen.insert(.carbohydrate) }
        if hasPrices { chosen.insert(.price) }
        return chosen
    }

    /// Prices in different currencies cannot be compared.
    private static func mainCurrency(of dishes: [MenuDish]) -> MenuCurrency? {
        let counts = Dictionary(grouping: dishes.compactMap { $0.price?.currency }, by: { $0 }).mapValues(\.count)
        return counts.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key
    }

    private static func sizeOptions(_ ordered: [Candidate], _ goals: MealGoals) -> [OrderAdvice.SizeOption] {
        var used: Set<UUID> = []
        var options: [OrderAdvice.SizeOption] = []
        func offer(_ candidate: Candidate?, _ size: OrderSize) {
            guard let candidate, used.insert(candidate.ranked.id).inserted else { return }
            options.append(.init(size: size, dish: candidate.ranked))
        }
        if goals.sizes.isEmpty {
            // Without a target, "light" can only mean light for this menu.
            let byEnergy = ordered.enumerated().sorted {
                ($0.element.energy.usual, $0.offset) < ($1.element.energy.usual, $1.offset)
            }.map(\.element)
            for (index, size) in OrderSize.allCases.enumerated() where byEnergy.count >= OrderSize.allCases.count {
                let third = byEnergy[(byEnergy.count * index / 3)..<(byEnergy.count * (index + 1) / 3)]
                offer(ordered.first { candidate in third.contains { $0.ranked.id == candidate.ranked.id } }, size)
            }
        } else {
            for size in OrderSize.allCases {
                offer(ordered.first { candidate in
                    !used.contains(candidate.ranked.id) && goals.sizes[size]?.contains(candidate.energy.usual) == true
                }, size)
            }
        }
        return options
    }
}

/// A dish with its costs. Lower is better everywhere, `nil` is unknown.
private struct Candidate {
    let ranked: RankedDish
    let energy: DishRange
    let name: String
    private let compared: Set<OrderDimension>
    private let costs: [OrderDimension: Rational]
    /// Compared in turn, in whole steps of `resolution`.
    private let order: [(dimension: OrderDimension, value: Rational)]
    private let price: Rational?

    /// An estimate cannot tell 41 g from 42 g of protein. Smaller differences decide nothing and explain nothing.
    private static let resolution: [OrderDimension: Rational] = [
        .energy: 50, .protein: 5, .fat: 5, .carbohydrate: 10, .certainty: "0.1",
    ]

    init(
        dish: MenuDish, estimate: DishEstimate, energy: DishRange, safety: DishSafety, goals: MealGoals,
        request: OrderRequest, currency: MenuCurrency?, compared: Set<OrderDimension>
    ) {
        self.energy = energy
        self.compared = compared
        name = TextNormalizer.words(dish.name).joined(separator: " ")
        let protein = estimate.range(of: .protein)?.usual
        let gap = goals.energy.map { Self.gap(energy.usual, $0) }
        let shortfall = goals.protein.flatMap { goal in protein.map { max(0, goal - $0) } }
        let ceiling = request.targets[.energy]?.ceiling
        ranked = RankedDish(
            dish: dish, estimate: estimate, isClearlySuitable: !safety.isUncertain, notices: safety.notices,
            energyGap: gap, proteinShortfall: shortfall,
            shareOfDay: ceiling.flatMap { energy.usual.divided(by: $0) },
            shareOfRemaining: ceiling.flatMap { ceiling in
                let left = ceiling - request.eaten[.energy].known
                return left.isPositive ? energy.usual / left : nil
            },
            projection: DayProjection(eaten: request.eaten, dish: estimate.usual.totals)
        )

        price = dish.price.flatMap { $0.currency == currency ? Self.wholePrice($0, dish) : nil }
        // What could not be counted makes the total less certain than the plate alone suggests.
        let uncertainty = energy.spread + Rational(estimate.notCounted.count) / 10
        var costs: [OrderDimension: Rational] = [.suitability: safety.isUncertain ? 1 : 0, .certainty: uncertainty]
        costs[.energy] = gap?.magnitude
        let limited: [(NutrientID, OrderDimension)] = [
            (.protein, .protein), (.fat, .fat), (.carbohydrate, .carbohydrate),
        ]
        for (nutrient, dimension) in limited {
            guard let limit = goals.limits[nutrient], let value = estimate.range(of: nutrient)?.usual else { continue }
            costs[dimension] = max(0, value - limit)
        }
        if goals.limits[.protein] == nil, compared.contains(.protein) {
            costs[.protein] = goals.protein == nil ? protein.map { -$0 } : shortfall
        }
        // "Від 199 ₴" is a starting price. It cannot prove that a dish is cheaper.
        costs[.price] = dish.price?.isMinimum == true ? nil : price
        self.costs = costs

        // Unknown values go last. Any number a menu can hold is smaller.
        let last: Rational = 1_000_000
        let priority: (OrderDimension, Rational) = switch request.preferences.priority {
        case .protein: (.protein, costs[.protein].map { Self.step($0, .protein) } ?? last)
        case .calories: (.energy, gap.map { Self.step($0.magnitude, .energy) } ?? 0)
        case .price: (.price, price ?? last)
        }
        order = [
            (.suitability, costs[.suitability] ?? 0),
            (.energy, goals.energy.map { Self.misfit(gap ?? 0, $0) } ?? 0), priority,
            (.certainty, Self.step(uncertainty, .certainty)), (.price, price ?? last), (.energy, gap?.magnitude ?? 0),
        ]
    }

    func precedes(_ other: Candidate) -> Bool {
        for (own, its) in zip(order, other.order) where own.value != its.value { return own.value < its.value }
        return (name, ranked.id.uuidString) < (other.name, other.ranked.id.uuidString)
    }

    /// At least as good on everything compared, and better on one thing.
    func outranks(_ other: Candidate) -> Bool { isAtLeastAsGood(as: other) && !other.isAtLeastAsGood(as: self) }

    /// An unknown value proves nothing, for either dish.
    private func isAtLeastAsGood(as other: Candidate) -> Bool {
        compared.allSatisfy { dimension in
            guard let own = costs[dimension], let its = other.costs[dimension] else { return false }
            return own <= its
        }
    }

    func tradeOffs(against other: Candidate) -> [OrderTradeOff] {
        let deciding = zip(order, other.order).first { $0.value != $1.value }?.0.dimension
        let differences = OrderDimension.allCases.compactMap { dimension -> OrderTradeOff? in
            guard let own = costs[dimension], let its = other.costs[dimension], own != its,
                  dimension == deciding || (own - its).magnitude >= Self.resolution[dimension] ?? 0,
                  let value = shown(dimension), let otherValue = other.shown(dimension) else { return nil }
            let nutrient: NutrientID? = switch dimension {
            case .energy: .energy
            case .protein: .protein
            case .fat: .fat
            case .carbohydrate: .carbohydrate
            case .suitability, .price, .certainty: nil
            }
            return OrderTradeOff(
                dimension: dimension, value: value, other: otherValue, isAdvantage: own < its,
                source: nutrient.flatMap(ranked.estimate.mainSource)
            )
        }
        // What put this dish first, then the other points for it, then those against it.
        func rank(_ tradeOff: OrderTradeOff) -> Int {
            tradeOff.dimension == deciding ? 0 : tradeOff.isAdvantage ? 1 : 2
        }
        return (0...2).flatMap { place in differences.filter { rank($0) == place } }
    }

    private func shown(_ dimension: OrderDimension) -> Rational? {
        switch dimension {
        case .suitability: ranked.isClearlySuitable ? 1 : 0
        case .energy: energy.usual
        case .protein: ranked.estimate.range(of: .protein)?.usual
        case .fat: ranked.estimate.range(of: .fat)?.usual
        case .carbohydrate: ranked.estimate.range(of: .carbohydrate)?.usual
        case .price: price
        case .certainty: costs[.certainty]
        }
    }

    private static func gap(_ value: Rational, _ interval: ClosedRange<Rational>) -> Rational {
        if value < interval.lowerBound { return value - interval.lowerBound }
        return value > interval.upperBound ? value - interval.upperBound : 0
    }

    /// 0 for a dish of about the wanted size, 1 for one that is clearly smaller or larger, 2 for another league.
    private static func misfit(_ gap: Rational, _ interval: ClosedRange<Rational>) -> Rational {
        let end = gap.isNegative ? interval.lowerBound : interval.upperBound
        guard let share = gap.magnitude.divided(by: end) else { return 0 }
        return share <= "0.1" ? 0 : share <= "0.4" ? 1 : 2
    }

    /// Rounds up to whole steps, so a goal that is met stays at zero.
    private static func step(_ value: Rational, _ dimension: OrderDimension) -> Rational {
        let steps = value / (resolution[dimension] ?? 1), nearest = steps.rounded(places: 0)
        return nearest < steps ? nearest + 1 : nearest
    }

    /// "95 ₴ за 100 г" is the price of the dish only once its weight is known.
    private static func wholePrice(_ price: MenuPrice, _ dish: MenuDish) -> Rational? {
        guard let per = price.per else { return price.amount }
        guard let portion = dish.portion, portion.unit == per.unit else { return nil }
        return (portion.total * price.amount).divided(by: per.amount)
    }
}
