/// One nutrient value in its canonical unit.
public struct NutrientAmount: Sendable, Hashable, Codable {
    public enum Qualifier: String, Sendable, Hashable, Codable {
        case equals
        /// "< 0.5 g": the true value lies between zero and `value`.
        case lessThan = "less_than"
        case approximate
    }

    public var value: Rational
    public var qualifier: Qualifier
    /// True when this is a known subtotal and at least one ingredient did not state the nutrient.
    public var isPartial: Bool

    public init(_ value: Rational, qualifier: Qualifier = .equals, isPartial: Bool = false) {
        self.value = value
        self.qualifier = qualifier
        self.isPartial = isPartial
    }

    private enum CodingKeys: String, CodingKey { case value = "v", qualifier = "q", isPartial = "partial" }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(Rational.self, forKey: .value)
        qualifier = try container.decodeIfPresent(Qualifier.self, forKey: .qualifier) ?? .equals
        isPartial = try container.decodeIfPresent(Bool.self, forKey: .isPartial) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        if qualifier != .equals { try container.encode(qualifier, forKey: .qualifier) }
        if isPartial { try container.encode(true, forKey: .isPartial) }
    }
}

/// Nutrients for one stated basis. A nutrient that is not present is unknown, never zero.
public struct NutrientVector: Sendable, Hashable, Codable {
    public private(set) var amounts: [NutrientID: NutrientAmount]

    public init(_ amounts: [NutrientID: NutrientAmount] = [:]) { self.amounts = amounts }

    /// Convenience for the four values printed on almost every label. `nil` stays unknown.
    public init(energy: Rational?, protein: Rational?, fat: Rational?, carbohydrate: Rational?) {
        amounts = [:]
        self[.energy] = energy.map { NutrientAmount($0) }
        self[.protein] = protein.map { NutrientAmount($0) }
        self[.fat] = fat.map { NutrientAmount($0) }
        self[.carbohydrate] = carbohydrate.map { NutrientAmount($0) }
    }

    public subscript(_ id: NutrientID) -> NutrientAmount? {
        get { amounts[id] }
        set { amounts[id] = newValue }
    }

    public var isEmpty: Bool { amounts.isEmpty }

    public func scaled(by factor: Rational) -> NutrientVector {
        NutrientVector(amounts.mapValues { amount in
            var copy = amount
            copy.value *= factor
            return copy
        })
    }

    public init(from decoder: Decoder) throws {
        amounts = try decoder.singleValueContainer().decode([NutrientID: NutrientAmount].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(amounts)
    }
}

/// Sum of one nutrient over several components, with honest coverage.
public struct NutrientTotal: Sendable, Hashable {
    /// Sum of everything that was stated. Values given as "less than" add nothing here.
    public let known: Rational
    /// Upper bound contributed by "less than" values.
    public let upToExtra: Rational
    public let knownCount: Int
    public let unknownCount: Int
    public let approximateCount: Int

    public init(
        known: Rational, upToExtra: Rational = 0, knownCount: Int, unknownCount: Int, approximateCount: Int = 0
    ) {
        self.known = known
        self.upToExtra = upToExtra
        self.knownCount = knownCount
        self.unknownCount = unknownCount
        self.approximateCount = approximateCount
    }

    public static let empty = NutrientTotal(known: 0, knownCount: 0, unknownCount: 0)

    public enum Coverage: String, Sendable, Hashable { case none, partial, complete }

    public var coverage: Coverage {
        if knownCount == 0 { return .none }
        return unknownCount == 0 ? .complete : .partial
    }

    /// Known subtotal, or `nil` when nothing at all is known.
    public var knownValue: Rational? { knownCount == 0 ? nil : known }

    /// The total only when every component stated this nutrient.
    public var completeValue: Rational? { coverage == .complete ? known : nil }

    public static func + (lhs: NutrientTotal, rhs: NutrientTotal) -> NutrientTotal {
        NutrientTotal(
            known: lhs.known + rhs.known,
            upToExtra: lhs.upToExtra + rhs.upToExtra,
            knownCount: lhs.knownCount + rhs.knownCount,
            unknownCount: lhs.unknownCount + rhs.unknownCount,
            approximateCount: lhs.approximateCount + rhs.approximateCount
        )
    }
}

/// Totals for every nutrient over a set of components.
public struct NutrientTotals: Sendable, Hashable {
    private struct Sum: Sendable, Hashable {
        var known: Rational = 0
        var upToExtra: Rational = 0
        var knownCount = 0
        var partialCount = 0
        var approximateCount = 0
    }

    public private(set) var componentCount = 0
    private var sums: [NutrientID: Sum] = [:]
    /// What supplement labels declare. Kept apart from the components, because a tablet without a number is not food
    /// that nobody resolved.
    private var declared: [NutrientID: NutrientTotal] = [:]

    public init() {}

    /// Pass `nil` for a component whose amount is unresolved: it counts as unknown for every nutrient.
    public mutating func add(_ vector: NutrientVector?) {
        componentCount += 1
        guard let vector else { return }
        for (id, amount) in vector.amounts {
            var sum = sums[id] ?? Sum()
            sum.knownCount += 1
            if amount.qualifier == .lessThan {
                sum.upToExtra += amount.value
            } else {
                sum.known += amount.value
            }
            if amount.qualifier == .approximate { sum.approximateCount += 1 }
            if amount.isPartial { sum.partialCount += 1 }
            sums[id] = sum
        }
    }

    /// Adds the known part of what supplements hold. It never makes food look incomplete.
    public mutating func addDeclared(_ amounts: [NutrientID: NutrientTotal]) {
        for (id, amount) in amounts where amount.knownCount > 0 { declared[id] = (declared[id] ?? .empty) + amount }
    }

    public mutating func merge(_ other: NutrientTotals) {
        componentCount += other.componentCount
        addDeclared(other.declared)
        for (id, addition) in other.sums {
            var sum = sums[id] ?? Sum()
            sum.known += addition.known
            sum.upToExtra += addition.upToExtra
            sum.knownCount += addition.knownCount
            sum.partialCount += addition.partialCount
            sum.approximateCount += addition.approximateCount
            sums[id] = sum
        }
    }

    public subscript(_ id: NutrientID) -> NutrientTotal {
        let sum = sums[id] ?? Sum(), declared = declared[id] ?? .empty
        return NutrientTotal(
            known: sum.known + declared.known,
            upToExtra: sum.upToExtra + declared.upToExtra,
            knownCount: sum.knownCount + declared.knownCount,
            unknownCount: componentCount - sum.knownCount + sum.partialCount,
            approximateCount: sum.approximateCount + declared.approximateCount
        )
    }

    public var nutrients: Set<NutrientID> { Set(sums.keys).union(declared.keys) }

    /// Collapses the totals into a vector for a batch or recipe, marking partly known nutrients.
    public var vector: NutrientVector {
        var result = NutrientVector()
        for id in sums.keys {
            let total = self[id]
            let onlyBounds = total.known.isZero && total.upToExtra.isPositive
            result[id] = NutrientAmount(
                onlyBounds ? total.upToExtra : total.known,
                qualifier: onlyBounds ? .lessThan : total.approximateCount > 0 || total.upToExtra.isPositive
                    ? .approximate : .equals,
                isPartial: total.unknownCount > 0
            )
        }
        return result
    }
}
