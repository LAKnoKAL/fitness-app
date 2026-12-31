import Foundation

public enum PreparationState: String, Sendable, Hashable, Codable, CaseIterable {
    case raw, cooked, drained, unknown
    case asSold = "as_sold"
    case asPrepared = "as_prepared"
}

/// Whether the carbohydrate figure already contains fibre. EU labels exclude it, US labels include it.
public enum CarbohydrateConvention: String, Sendable, Hashable, Codable {
    case available, total, unknown
}

/// What is known about dairy. Lactose intolerance and milk allergy both read this, with different rules.
public enum DairyStatus: String, Sendable, Hashable, Codable {
    case explicit, possible, unknown
    case notListed = "not_listed"
    /// The product states it is lactose-free. That does not make it safe for a milk allergy.
    case lactoseFree = "lactose_free"
}

public struct FoodSource: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case label, restaurant, usda, openFoodFacts, recipe, referenceTable, manual, estimate, imported

        /// Lower wins when two sources describe the same product. The package in hand beats any database.
        public var precedence: Int {
            switch self {
            case .label: 0
            case .manual: 1
            case .restaurant: 2
            case .openFoodFacts: 3
            case .usda: 4
            case .referenceTable: 5
            case .recipe: 6
            case .imported: 7
            case .estimate: 8
            }
        }
    }

    public var kind: Kind
    /// Catalogue identifier such as an FDC ID or a barcode.
    public var identifier: String?
    public var market: String?
    public var version: String?
    public var accessedOn: LocalDate?
    public var attribution: String?

    public init(
        kind: Kind, identifier: String? = nil, market: String? = nil, version: String? = nil,
        accessedOn: LocalDate? = nil, attribution: String? = nil
    ) {
        self.kind = kind
        self.identifier = identifier
        self.market = market
        self.version = version
        self.accessedOn = accessedOn
        self.attribution = attribution
    }

    public static let manual = FoodSource(kind: .manual)
}

/// An amount with its unit, for example "100 g".
public struct Measure: Sendable, Hashable, Codable {
    public var amount: Rational
    public var unit: MeasureUnit

    public init(_ amount: Rational, _ unit: MeasureUnit) {
        self.amount = amount
        self.unit = unit
    }

    public static let per100g = Measure(100, .gram)
    public static let per100ml = Measure(100, .milliliter)
}

/// Facts that connect pieces, packs, servings and spoons to grams or millilitres.
/// Everything is optional: a missing fact produces a question, never a guess.
public struct Packaging: Sendable, Hashable, Codable {
    /// Net content of one package (or final yield of one batch).
    public var netWeight: Rational?
    public var netVolume: Rational?
    public var drainedWeight: Rational?
    public var pieces: Rational?
    public var servings: Rational?
    public var servingSize: Measure?
    /// Weight of one equal piece or slice in grams.
    public var pieceWeight: Rational?

    public init(
        netWeight: Rational? = nil, netVolume: Rational? = nil, drainedWeight: Rational? = nil,
        pieces: Rational? = nil, servings: Rational? = nil, servingSize: Measure? = nil, pieceWeight: Rational? = nil
    ) {
        self.netWeight = netWeight
        self.netVolume = netVolume
        self.drainedWeight = drainedWeight
        self.pieces = pieces
        self.servings = servings
        self.servingSize = servingSize
        self.pieceWeight = pieceWeight
    }

    public static let none = Packaging()
}

/// "One of my level teaspoons of this powder is 4 g." Specific to a food, a spoon and how full it is.
public struct SpoonCalibration: Sendable, Hashable, Codable {
    public enum Fill: String, Sendable, Hashable, Codable, CaseIterable { case level, heaped, largeHeap }
    public enum Origin: String, Sendable, Hashable, Codable { case weighedByUser, label, acceptedEstimate }

    public var unit: MeasureUnit
    public var fill: Fill
    public var equals: Measure
    public var origin: Origin

    public init(unit: MeasureUnit, fill: Fill = .level, equals: Measure, origin: Origin) {
        self.unit = unit
        self.fill = fill
        self.equals = equals
        self.origin = origin
    }
}

/// Immutable composition of a food at one moment. Diary entries embed the whole snapshot, so a later
/// catalogue or label update can never rewrite what was already logged.
public struct FoodSnapshot: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var name: String
    public var brand: String?
    public var barcode: String?
    /// Quantity the nutrient values refer to.
    public var basis: Measure
    public var nutrients: NutrientVector
    public var packaging: Packaging
    /// Grams per millilitre for this specific food.
    public var density: Rational?
    public var calibrations: [SpoonCalibration]
    /// Cooked weight divided by raw weight, when it was measured or stated.
    public var cookedYield: Rational?
    public var state: PreparationState
    public var carbohydrateConvention: CarbohydrateConvention
    public var dairy: DairyStatus
    public var energyOrigin: EnergyOrigin
    public var source: FoodSource
    /// What the label or database literally said, before unit conversion.
    public var originalFacts: [LabelFact]
    /// Plausible kilocalories for `basis` when the composition is an estimate, `nil` for a known food.
    public var energyRange: ClosedRange<Rational>?

    public init(
        id: UUID = UUID(), name: String, brand: String? = nil, barcode: String? = nil,
        basis: Measure = .per100g, nutrients: NutrientVector, packaging: Packaging = .none,
        density: Rational? = nil, calibrations: [SpoonCalibration] = [], cookedYield: Rational? = nil,
        state: PreparationState = .unknown, carbohydrateConvention: CarbohydrateConvention = .unknown,
        dairy: DairyStatus = .unknown, energyOrigin: EnergyOrigin = .stated, source: FoodSource = .manual,
        originalFacts: [LabelFact] = [], energyRange: ClosedRange<Rational>? = nil
    ) {
        self.id = id
        self.name = name
        self.brand = brand
        self.barcode = barcode
        self.basis = basis
        self.nutrients = nutrients
        self.packaging = packaging
        self.density = density
        self.calibrations = calibrations
        self.cookedYield = cookedYield
        self.state = state
        self.carbohydrateConvention = carbohydrateConvention
        self.dairy = dairy
        self.energyOrigin = energyOrigin
        self.source = source
        self.originalFacts = originalFacts
        self.energyRange = energyRange
    }

    /// The unit that stands for "the whole thing": a batch for recipes, a package for products.
    var containerUnit: MeasureUnit { basis.unit == .batch ? .batch : .package }
}
