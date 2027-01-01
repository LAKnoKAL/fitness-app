/// How much of a food, as the person or the label said it. "Two thirds of a pack", "2 pieces", "40 g".
public struct EnteredQuantity: Sendable, Hashable, Codable {
    public var value: Rational
    public var unit: MeasureUnit
    /// Part of `value` that was meant: "half of the 500 ml" is value 500, fraction 1/2.
    public var fraction: Rational
    /// Plausible limits in the same unit, for visual estimates.
    public var low: Rational?
    public var high: Rational?
    public var fill: SpoonCalibration.Fill?
    /// How the food was when it was weighed.
    public var state: PreparationState
    public var originalText: String?

    public init(
        _ value: Rational, _ unit: MeasureUnit, fraction: Rational = 1, low: Rational? = nil, high: Rational? = nil,
        fill: SpoonCalibration.Fill? = nil, state: PreparationState = .unknown, originalText: String? = nil
    ) {
        self.value = value
        self.unit = unit
        self.fraction = fraction
        self.low = low
        self.high = high
        self.fill = fill
        self.state = state
        self.originalText = originalText
    }
}

/// Something taken off the served amount before it counts as eaten.
public struct PortionDeduction: Sendable, Hashable, Codable {
    public enum Reason: String, Sendable, Hashable, Codable, CaseIterable {
        case leftover, inedible, spoiled, drained
    }

    public var reason: Reason
    public var quantity: EnteredQuantity

    public init(reason: Reason, quantity: EnteredQuantity) {
        self.reason = reason
        self.quantity = quantity
    }
}

/// The one fact that is missing. The UI turns this into a single question.
public enum MissingFact: Sendable, Hashable, Codable {
    case amount
    case packageNetContent
    case piecesPerPackage
    case pieceWeight
    case servingSize
    case density
    case spoonCalibration(MeasureUnit, SpoonCalibration.Fill)
    case cookedYield
    case batchYield
}

public enum PortionProblem: Error, Sendable, Hashable, Codable {
    case missing(MissingFact)
    case notPositive
    /// Leftovers and inedible parts add up to more than was served.
    case deductionsExceedServed
}

public struct ResolvedPortion: Sendable, Hashable, Codable {
    /// Amount in the snapshot's basis unit.
    public var amount: Rational
    public var low: Rational?
    public var high: Rational?
    /// Conversion trail for the "how was this calculated" view.
    public var steps: [ConversionStep]
    /// True when any step used an estimate, such as a spoon equivalent.
    public var isEstimate: Bool
}

public struct ConversionStep: Sendable, Hashable, Codable {
    public enum Basis: String, Sendable, Hashable, Codable {
        case packageWeight, packageVolume, piecesPerPackage, servingsPerPackage, servingSize, pieceWeight
        case density, calibration, labelCalibration, ordinarySpoon, cookedYield
    }

    public var from: MeasureUnit
    public var to: MeasureUnit
    /// One `from` equals `factor` `to`.
    public var factor: Rational
    public var basis: Basis
    public var isEstimate: Bool
}

/// Converts an entered quantity to the unit the nutrition facts use.
///
/// Only facts attached to the food are used. If the facts do not connect the two units, the answer is a
/// `MissingFact`: a piece is never assumed to weigh 100 g and a spoon is never assumed to hold 5 g. Only a liquid of the built-in
/// table knows what an ordinary spoon of it weighs, from its volume and its own density.
public enum QuantityResolver {
    public static func resolve(
        _ entered: EnteredQuantity, deductions: [PortionDeduction] = [], for food: FoodSnapshot
    ) -> Result<ResolvedPortion, PortionProblem> {
        guard entered.value.isPositive, entered.fraction.isPositive else { return .failure(.notPositive) }
        let served: Conversion
        switch conversion(from: entered, to: food) {
        case .success(let value): served = value
        case .failure(let problem): return .failure(problem)
        }

        var removed: Rational = 0
        var isEstimate = served.isEstimate
        for deduction in deductions {
            var part = deduction.quantity
            guard !part.value.isNegative else { return .failure(.notPositive) }
            if part.value.isZero { continue }
            // What was left of a cooked dish was weighed cooked, like the dish.
            if part.state == .unknown { part.state = entered.state }
            switch conversion(from: part, to: food) {
            case .success(let value):
                removed += part.value * part.fraction * value.factor
                isEstimate = isEstimate || value.isEstimate
            case .failure(let problem):
                return .failure(problem)
            }
        }

        let scale = entered.fraction * served.factor
        let amount = entered.value * scale - removed
        guard !amount.isNegative else { return .failure(.deductionsExceedServed) }
        return .success(ResolvedPortion(
            amount: amount,
            low: entered.low.map { max(0, $0 * scale - removed) },
            high: entered.high.map { max(0, $0 * scale - removed) },
            steps: served.steps,
            isEstimate: isEstimate || entered.low != nil || entered.high != nil
        ))
    }

    private struct Conversion {
        var factor: Rational
        var steps: [ConversionStep]
        var isEstimate: Bool { steps.contains(where: \.isEstimate) }
    }

    private static func conversion(
        from entered: EnteredQuantity, to food: FoodSnapshot
    ) -> Result<Conversion, PortionProblem> {
        guard var found = path(from: entered.unit, to: food.basis.unit, fill: entered.fill ?? .level, food: food) else {
            return .failure(.missing(missingFact(from: entered.unit, fill: entered.fill ?? .level, food: food)))
        }
        // Raw composition with a cooked weight (or the reverse) needs a yield, otherwise water loss is miscounted.
        if entered.unit.changesInCooking, let ratio = yieldAdjustment(weighed: entered.state, food: food) {
            switch ratio {
            case .success(let factor):
                found.factor *= factor
                found.steps.append(ConversionStep(
                    from: food.basis.unit, to: food.basis.unit, factor: factor, basis: .cookedYield, isEstimate: true
                ))
            case .failure(let problem):
                return .failure(problem)
            }
        }
        return .success(found)
    }

    private static func yieldAdjustment(weighed: PreparationState, food: FoodSnapshot) -> Result<Rational, PortionProblem>? {
        // One gram from one gram: the person said that the values are for the cooked food already.
        guard food.basis.unit == .gram, food.cookedYield != 1 else { return nil }
        switch weighed {
        case .cooked where food.isListedUncooked:
            guard let yield = food.cookedYield, yield.isPositive else { return .failure(.missing(.cookedYield)) }
            return .success(1 / yield)
        case .raw where food.state == .cooked:
            guard let yield = food.cookedYield, yield.isPositive else { return .failure(.missing(.cookedYield)) }
            return .success(yield)
        default:
            return nil
        }
    }

    // MARK: Conversion graph

    private static func edges(for food: FoodSnapshot, fill: SpoonCalibration.Fill) -> [ConversionStep] {
        var edges: [ConversionStep] = []
        func connect(
            _ from: MeasureUnit, _ to: MeasureUnit, _ factor: Rational?, _ basis: ConversionStep.Basis,
            estimate: Bool = false
        ) {
            guard let factor, factor.isPositive else { return }
            edges.append(.init(from: from, to: to, factor: factor, basis: basis, isEstimate: estimate))
            edges.append(.init(from: to, to: from, factor: 1 / factor, basis: basis, isEstimate: estimate))
        }
        let container = food.containerUnit
        let pack = food.packaging
        connect(container, .gram, food.state == .drained ? pack.drainedWeight ?? pack.netWeight : pack.netWeight,
                .packageWeight)
        connect(container, .milliliter, pack.netVolume, .packageVolume)
        connect(container, .piece, pack.pieces, .piecesPerPackage)
        connect(container, .serving, pack.servings, .servingsPerPackage)
        if let serving = pack.servingSize, serving.unit != .serving {
            connect(.serving, serving.unit, serving.amount, .servingSize)
        }
        connect(.piece, .gram, pack.pieceWeight, .pieceWeight)
        connect(.milliliter, .gram, food.density, .density)
        // A slice is only a name for one of the equal pieces.
        connect(.slice, .piece, 1, .piecesPerPackage)
        for calibration in food.calibrations where calibration.fill == fill && calibration.unit != calibration.equals.unit {
            let basis: ConversionStep.Basis = switch calibration.origin {
            case .weighedByUser: .calibration
            case .label: .labelCalibration
            case .acceptedEstimate: .ordinarySpoon
            }
            connect(calibration.unit, calibration.equals.unit, calibration.equals.amount, basis, estimate: true)
        }
        return edges
    }

    /// Every unit that stated facts connect with this one.
    private static func reachable(from start: MeasureUnit, fill: SpoonCalibration.Fill, food: FoodSnapshot) -> Set<MeasureUnit> {
        let edges = edges(for: food, fill: fill)
        var known: Set<MeasureUnit> = [start], frontier = [start]
        while let unit = frontier.popLast() {
            for edge in edges where edge.from == unit && known.insert(edge.to).inserted { frontier.append(edge.to) }
        }
        return known
    }

    /// Shortest chain of stated facts between two units.
    private static func path(
        from start: MeasureUnit, to goal: MeasureUnit, fill: SpoonCalibration.Fill, food: FoodSnapshot
    ) -> Conversion? {
        if start == goal { return Conversion(factor: 1, steps: []) }
        let edges = edges(for: food, fill: fill)
        var visited: Set<MeasureUnit> = [start]
        var frontier: [(unit: MeasureUnit, conversion: Conversion)] = [(start, Conversion(factor: 1, steps: []))]
        while !frontier.isEmpty {
            var next: [(unit: MeasureUnit, conversion: Conversion)] = []
            for (unit, conversion) in frontier {
                for edge in edges where edge.from == unit && !visited.contains(edge.to) {
                    let extended = Conversion(
                        factor: conversion.factor * edge.factor, steps: conversion.steps + [edge]
                    )
                    if edge.to == goal { return extended }
                    visited.insert(edge.to)
                    next.append((edge.to, extended))
                }
            }
            frontier = next
        }
        return nil
    }

    /// Picks the most useful single question to ask. Never one that has an answer already.
    private static func missingFact(
        from unit: MeasureUnit, fill: SpoonCalibration.Fill, food: FoodSnapshot
    ) -> MissingFact {
        let pack = food.packaging
        let needsContent: MissingFact = food.containerUnit == .batch ? .batchYield : .packageNetContent
        func isWeighed(_ unit: MeasureUnit) -> Bool {
            !reachable(from: unit, fill: fill, food: food).isDisjoint(with: [.gram, .milliliter])
        }
        // Once the weight is known, only the way from there to the values is missing.
        if isWeighed(unit) {
            if isWeighed(food.basis.unit) { return .density }
            switch food.basis.unit {
            case .piece, .slice: return .pieceWeight
            case .serving: return .servingSize
            default: return needsContent
            }
        }
        switch unit {
        case .tablespoon, .teaspoon, .scoop:
            return .spoonCalibration(unit, fill)
        case .piece, .slice:
            if food.basis.unit == .piece { return .amount }
            // With the count known, the pack weight settles every piece at once.
            return pack.pieces != nil ? needsContent : .pieceWeight
        case .serving:
            return .servingSize
        case .package, .batch:
            return food.basis.unit == .piece || food.basis.unit == .slice ? .piecesPerPackage : needsContent
        case .gram, .milliliter:
            return .density
        }
    }
}

extension MeasureUnit {
    /// Two eggs are two eggs after frying. What is weighed, or filled into a spoon, is another matter.
    public var changesInCooking: Bool { self == .gram || self == .milliliter || needsCalibration }
}

extension FoodSnapshot {
    /// Whether the values are those of the food before it is cooked. A pack states them for what is in it, and so does
    /// whoever types them from there. Food that is sold ready often says so in its name: "Ковбаса варена".
    ///
    /// A table, a restaurant or a message gives the values of what is on the plate.
    public var isListedUncooked: Bool {
        switch (state, source.kind) {
        case (.raw, _): true
        case (.asSold, .label), (.asSold, .openFoodFacts), (.asSold, .manual), (.unknown, .label), (.unknown, .openFoodFacts):
            !isCookedByName
        default: false
        }
    }

    private var isCookedByName: Bool {
        let words = TokenizedText(name).tokens
        return words.indices.contains { FoodWords.state(words, at: $0) == .cooked }
    }
}
