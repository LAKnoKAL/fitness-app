import Foundation

/// What a batch amounts to once it is made. `.batch` means "one whole, not weighed".
public struct BatchYield: Sendable, Hashable, Codable {
    public var measure: Measure
    /// Weighed after cooking, as opposed to taken from the ingredient list.
    public var isMeasured: Bool

    public init(_ measure: Measure, isMeasured: Bool) {
        self.measure = measure
        self.isMeasured = isMeasured
    }

    public static let undivided = BatchYield(Measure(1, .batch), isMeasured: false)
}

public struct BatchDiscard: Sendable, Hashable, Codable, Identifiable {
    public enum Reason: String, Sendable, Hashable, Codable, CaseIterable { case spoiled, leftover, spilled, other }

    public var id: UUID
    public var fraction: Rational
    public var instant: Date
    public var reason: Reason

    public init(id: UUID = UUID(), fraction: Rational, instant: Date, reason: Reason) {
        self.id = id
        self.fraction = fraction
        self.instant = instant
        self.reason = reason
    }
}

/// A shake, a pot of soup, an opened pack: made once, eaten in parts on any number of days.
/// Portions reference the batch, so its ingredients are never logged twice.
public struct Batch: DiaryRecord, Hashable {
    public static let kind = RecordKind.batch

    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var zoneID: String
    public var ingredients: [MealComponent]
    public var yield: BatchYield
    public var discards: [BatchDiscard]
    public var recipeID: UUID?
    public var note: String?

    public init(
        id: UUID = UUID(), name: String, createdAt: Date, zoneID: String, ingredients: [MealComponent],
        yield: BatchYield = .undivided, discards: [BatchDiscard] = [], recipeID: UUID? = nil, note: String? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.zoneID = zoneID
        self.ingredients = ingredients
        self.yield = yield
        self.discards = discards
        self.recipeID = recipeID
        self.note = note
    }

    public var index: RecordIndex { RecordIndex(instant: createdAt) }

    public var totals: NutrientTotals {
        var totals = NutrientTotals()
        for ingredient in ingredients { totals.add(ingredient.contribution) }
        return totals
    }

    /// Composition per one whole batch. Portions embed this.
    public var snapshot: FoodSnapshot {
        var packaging = Packaging()
        switch yield.measure.unit {
        case .gram: packaging.netWeight = yield.measure.amount
        case .milliliter: packaging.netVolume = yield.measure.amount
        case .piece, .slice: packaging.pieces = yield.measure.amount
        case .serving: packaging.servings = yield.measure.amount
        default: break
        }
        return FoodSnapshot(
            id: StableID.make("batch-snapshot", id.uuidString, contentFingerprint),
            name: name, basis: Measure(1, .batch), nutrients: totals.vector, packaging: packaging, state: .asPrepared,
            dairy: combinedDairy, energyOrigin: totals[.energy].coverage == .none ? .unknown : .stated,
            source: FoodSource(kind: .recipe, identifier: id.uuidString), energyRange: energyRange
        )
    }

    private var contentFingerprint: String {
        let encoded = try? RecordCoding.encoder().encode(ingredients)
        return SHA256Digest.hexString(encoded ?? Data()) + yield.measure.amount.canonicalText + yield.measure.unit.rawValue
    }

    /// What the ingredients take for granted is taken for granted in every portion, and in the dish taken as one food.
    public var assumptions: [String] {
        ingredients.flatMap(\.assumptions).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Between which limits the energy of the whole lies, when that of an ingredient has limits.
    private var energyRange: ClosedRange<Rational>? {
        var low: Rational = 0, high: Rational = 0
        for ingredient in ingredients {
            let known = ingredient.contribution?[.energy]?.value ?? 0, range = ingredient.contributionRange
            low += range?.low[.energy]?.value ?? known
            high += range?.high[.energy]?.value ?? known
        }
        return low < high ? low...high : nil
    }

    private var combinedDairy: DairyStatus {
        let statuses = ingredients.map(\.food.dairy)
        for status in [DairyStatus.explicit, .possible, .unknown, .lactoseFree] where statuses.contains(status) {
            return status
        }
        return .notListed
    }
}

/// A saved way to make something. Logging it creates a new batch or a new meal.
public struct Recipe: DiaryRecord, Hashable {
    public static let kind = RecordKind.recipe

    public var id: UUID
    public var name: String
    public var ingredients: [MealComponent]
    public var yield: BatchYield
    public var isFavorite: Bool
    public var note: String?

    public init(
        id: UUID = UUID(), name: String, ingredients: [MealComponent], yield: BatchYield = .undivided,
        isFavorite: Bool = false, note: String? = nil
    ) {
        self.id = id
        self.name = name
        self.ingredients = ingredients
        self.yield = yield
        self.isFavorite = isFavorite
        self.note = note
    }

    public func makeBatch(id: UUID = UUID(), at instant: Date, zoneID: String) -> Batch {
        // A recipe can come from a meal of which something was left.
        Batch(id: id, name: name, createdAt: instant, zoneID: zoneID, ingredients: ingredients.map { $0.served(id: $0.id) },
              yield: yield, recipeID: self.id)
    }
}

/// How a batch has been divided so far.
public struct BatchLedger: Sendable, Equatable {
    public struct Allocation: Sendable, Equatable {
        public let mealID: UUID
        public let componentID: UUID
        public let instant: Date
        public let state: MealState
        public let fraction: Rational
    }

    public let batchID: UUID
    public let allocations: [Allocation]
    public let discarded: Rational

    /// `meals` may contain anything; only planned and consumed portions of this batch are counted.
    public init(batch: Batch, meals: [MealEntry]) {
        batchID = batch.id
        discarded = batch.discards.map(\.fraction).sum()
        allocations = meals.flatMap { meal -> [Allocation] in
            guard meal.state == .consumed || meal.state == .planned else { return [] }
            return meal.components.compactMap { component in
                guard component.link?.batchID == batch.id, let fraction = component.taken else { return nil }
                return Allocation(
                    mealID: meal.id, componentID: component.id, instant: meal.instant, state: meal.state,
                    fraction: fraction
                )
            }
        }.sorted { ($0.instant, $0.mealID.uuidString) < ($1.instant, $1.mealID.uuidString) }
    }

    public var consumed: Rational { allocations.filter { $0.state == .consumed }.map(\.fraction).sum() }
    /// Reservations. They do not reduce what can still be eaten, only what is unspoken for.
    public var planned: Rational { allocations.filter { $0.state == .planned }.map(\.fraction).sum() }
    public var available: Rational { 1 - consumed - discarded }
    public var unreserved: Rational { available - planned }
}

extension MealComponent {
    /// What a portion takes out of its dish. Bones, and what had spoiled on the plate, are gone as well. What was left over
    /// can still be eaten.
    fileprivate var taken: Rational? {
        guard portion.resolved != nil else { return nil }
        let left = portion.deductions.filter { $0.reason == .leftover }
        return Portion(portion.entered, deductions: left, for: food).resolved?.amount
    }

    /// The amount or the composition was judged and not measured. Nothing that is worked out from it may look measured.
    private var isEstimate: Bool {
        portion.resolved?.isEstimate == true || portion.evidence.source == .visualEstimate || food.source.kind == .estimate
            || food.energyRange != nil
    }

    /// The same share of the batch as the batch is now. The share is exact, but what the whole holds may be an estimate
    /// with assumptions, and then the portion is one as well. `old` is the batch before an edit.
    func following(_ batch: Batch, insteadOf old: Batch? = nil) -> MealComponent {
        var food = batch.snapshot
        if food.packaging == .none, self.food.packaging != .none, self.food.id != old?.snapshot.id {
            // The weight of the whole was stated for this portion only.
            food.packaging = self.food.packaging
            food.id = self.food.id
            if food != self.food { food.id = StableID.make("batch-portion", batch.snapshot.id.uuidString, self.food.id.uuidString) }
        }
        var share = Portion.unknown(for: food, evidence: portion.evidence)
        if portion.problem != .missing(.amount) {
            var quantity = portion.entered
            // Limits without a distance between them mark an estimate. The range itself belongs to the food.
            let limit = batch.ingredients.contains(where: \.isEstimate) ? quantity.value : nil
            (quantity.low, quantity.high) = (limit, limit)
            share = Portion(quantity, deductions: portion.deductions, evidence: portion.evidence, for: food)
        }
        return MealComponent(id: id, food: food, portion: share, link: .batch(batch.id), assumptions: batch.assumptions)
    }
}

// MARK: - Undo

extension StoreEngine {
    /// The store of a diary. Every undo is held against the rules for shared dishes.
    public convenience init(backend: RecordBackend, clock: TimeSource) {
        self.init(backend: backend, clock: clock, checkingUndo: BatchPortions.checkUndo)
    }
}

/// Everything eaten or planned from one batch, as some set of records has it.
private struct BatchPortions {
    let available: Rational
    /// Portions that are no share of the batch as it is, by component, with the entry they are in.
    let strays: [UUID: RecordKey]

    init(of id: UUID, in reader: RecordReading) throws {
        let batch = try reader.find(Batch.self, id)?.value
        let meals = try reader.fetch(MealEntry.self, RecordQuery(linkedTo: id)).map(\.value)
            .filter { $0.state == .consumed || $0.state == .planned }
        available = batch.map { BatchLedger(batch: $0, meals: meals).available } ?? 1
        var strays: [UUID: RecordKey] = [:]
        for meal in meals {
            for portion in meal.components where portion.link?.batchID == id {
                let isShare = batch.map { portion.following($0).contribution == portion.contribution } ?? false
                if !isShare { strays[portion.id] = meal.key }
            }
        }
        self.strays = strays
    }

    /// The editor lets nobody eat more than the whole and keeps every portion in step with its batch. An undo brings back
    /// records without asking the editor, so it is held against the same two rules. What was wrong before it is no
    /// reason to refuse it.
    static func checkUndo(of touched: Set<RecordKey>, before: RecordReading, after: RecordReading) throws {
        var ids = Set(touched.filter { $0.kind == .batch }.map(\.id))
        for key in touched where key.kind == .meal {
            ids.formUnion(try after.find(MealEntry.self, key.id)?.value.components.compactMap { $0.link?.batchID } ?? [])
        }
        for id in ids {
            let now = try BatchPortions(of: id, in: before), then = try BatchPortions(of: id, in: after)
            if then.available.isNegative, then.available < now.available { throw DiaryError.undoExceedsBatch(id) }
            let lost = then.strays.filter { now.strays[$0.key] == nil }
            if lost.values.contains(where: { !touched.contains($0) }) { throw DiaryError.undoLosesPortion(id) }
            if !lost.isEmpty { throw DiaryError.batchChanged(id) }
        }
    }
}

public struct FoodItem: DiaryRecord, Hashable {
    public static let kind = RecordKind.food

    public var id: UUID
    public var snapshot: FoodSnapshot
    public var aliases: [String]
    public var isFavorite: Bool
    public var defaultQuantity: EnteredQuantity?

    public init(
        id: UUID = UUID(), snapshot: FoodSnapshot, aliases: [String] = [], isFavorite: Bool = false,
        defaultQuantity: EnteredQuantity? = nil
    ) {
        self.id = id
        self.snapshot = snapshot
        self.aliases = aliases
        self.isFavorite = isFavorite
        self.defaultQuantity = defaultQuantity
    }

    public var index: RecordIndex { RecordIndex(status: snapshot.barcode) }
}

/// The person's own statement about one day. Only this confirms that intake is complete.
public struct DayReview: DiaryRecord, Hashable {
    public static let kind = RecordKind.dayReview

    public var id: UUID
    public var date: LocalDate
    public var intakeComplete: Bool
    public var note: String?

    public init(date: LocalDate, intakeComplete: Bool, note: String? = nil) {
        id = Self.id(for: date)
        self.date = date
        self.intakeComplete = intakeComplete
        self.note = note
    }

    public static func id(for date: LocalDate) -> UUID { StableID.make("day-review", date.iso) }
    public var index: RecordIndex { RecordIndex(day: date) }
}

public struct WeightEntry: DiaryRecord, Hashable {
    public static let kind = RecordKind.weight

    public enum Source: String, Sendable, Hashable, Codable { case manual, health, imported }

    public var id: UUID
    public var kilograms: Rational
    public var instant: Date
    public var zoneID: String
    public var source: Source
    public var externalID: String?

    public init(
        id: UUID = UUID(), kilograms: Rational, instant: Date, zoneID: String, source: Source = .manual,
        externalID: String? = nil
    ) {
        self.id = id
        self.kilograms = kilograms
        self.instant = instant
        self.zoneID = zoneID
        self.source = source
        self.externalID = externalID
    }

    public var index: RecordIndex { RecordIndex(instant: instant, status: source.rawValue) }
}
