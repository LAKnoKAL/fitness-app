import Foundation

public enum MealSlot: String, Sendable, Hashable, Codable, CaseIterable {
    case breakfast, lunch, dinner, snack

    /// Suggested slot for a time of day. Only a default: the person can always change it.
    public static func suggested(for time: LocalTime) -> MealSlot {
        switch time.hour {
        case 4..<11: .breakfast
        case 11..<16: .lunch
        case 17..<23: .dinner
        default: .snack
        }
    }

    /// Time used when someone names a meal but not an hour.
    public var typicalTime: LocalTime {
        switch self {
        case .breakfast: LocalTime(hour: 9, minute: 0)!
        case .lunch: LocalTime(hour: 13, minute: 0)!
        case .snack: LocalTime(hour: 16, minute: 0)!
        case .dinner: LocalTime(hour: 19, minute: 0)!
        }
    }

    /// Moment for an entry that names the meal and no hour. What was eaten lies before now, whatever the usual hour is.
    public func instant(on day: LocalDate, isPlan: Bool, now: Date, in calendar: ReportingCalendar) -> Date {
        let usual = calendar.instant(on: day, at: typicalTime)
        return isPlan || calendar.localDate(of: now) != day ? usual : min(usual, now)
    }
}

/// Only `consumed` counts toward intake. Everything else is visible but separate.
public enum MealState: String, Sendable, Hashable, Codable, CaseIterable {
    case draft, proposed, planned, consumed, skipped, voided

    public func canBecome(_ next: MealState) -> Bool {
        switch (self, next) {
        case (.draft, .proposed), (.draft, .planned), (.draft, .consumed), (.draft, .voided): true
        case (.proposed, .planned), (.proposed, .consumed), (.proposed, .voided): true
        case (.planned, .consumed), (.planned, .skipped), (.planned, .voided): true
        case (.consumed, .planned), (.consumed, .voided): true
        case (.skipped, .planned), (.skipped, .consumed), (.skipped, .voided): true
        default: false
        }
    }
}

/// How sure we are about the clock time. "Yesterday" gives a date, not an hour.
public enum TimePrecision: String, Sendable, Hashable, Codable { case exact, mealSlot, dayOnly }

public struct EntryOrigin: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case manual, repeated, recipe, batch, label, menu, photo, conversation, shared, imported, cloudAnalysis
    }

    public var kind: Kind
    /// Draft or request that proposed this entry.
    public var requestID: UUID?
    public var provider: String?
    public var model: String?
    public var extractionVersion: String?

    public init(
        _ kind: Kind, requestID: UUID? = nil, provider: String? = nil, model: String? = nil,
        extractionVersion: String? = nil
    ) {
        self.kind = kind
        self.requestID = requestID
        self.provider = provider
        self.model = model
        self.extractionVersion = extractionVersion
    }
}

/// Where the amount came from. Kept apart from `FoodSource`, which describes the composition.
public struct QuantityEvidence: Sendable, Hashable, Codable {
    public enum Source: String, Sendable, Hashable, Codable, CaseIterable {
        case user, label, menu, visualEstimate = "visual_estimate", calibration, habit, imported, unknown
    }

    public var source: Source
    public var note: String?

    public init(_ source: Source, note: String? = nil) {
        self.source = source
        self.note = note
    }
}

public struct Portion: Sendable, Hashable, Codable {
    public var entered: EnteredQuantity
    public var deductions: [PortionDeduction]
    public var evidence: QuantityEvidence
    /// Amount in the basis unit, or the reason there is none.
    public private(set) var resolved: ResolvedPortion?
    public private(set) var problem: PortionProblem?

    public init(
        _ entered: EnteredQuantity, deductions: [PortionDeduction] = [], evidence: QuantityEvidence = .init(.user),
        for food: FoodSnapshot
    ) {
        self.entered = entered
        self.deductions = deductions
        self.evidence = evidence
        resolve(for: food)
    }

    /// An amount nobody stated yet.
    public static func unknown(for food: FoodSnapshot, evidence: QuantityEvidence = .init(.unknown)) -> Portion {
        var portion = Portion(EnteredQuantity(1, food.basis.unit), evidence: evidence, for: food)
        portion.resolved = nil
        portion.problem = .missing(.amount)
        return portion
    }

    public mutating func resolve(for food: FoodSnapshot) {
        switch QuantityResolver.resolve(entered, deductions: deductions, for: food) {
        case .success(let value):
            resolved = value
            problem = nil
        case .failure(let reason):
            resolved = nil
            problem = reason
        }
    }
}

/// Link back to the library record or batch a component was taken from.
public enum ComponentLink: Sendable, Hashable, Codable {
    case food(UUID)
    case batch(UUID)

    public var batchID: UUID? {
        if case .batch(let id) = self { return id }
        return nil
    }

    public var foodID: UUID? {
        if case .food(let id) = self { return id }
        return nil
    }
}

public struct MealComponent: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public private(set) var food: FoodSnapshot
    public private(set) var portion: Portion
    public var link: ComponentLink?
    /// Things the estimate takes for granted, such as hidden oil. Shown in review and in the contributors view.
    public var assumptions: [String]

    public init(
        id: UUID = UUID(), food: FoodSnapshot, portion: Portion, link: ComponentLink? = nil, assumptions: [String] = []
    ) {
        self.id = id
        self.food = food
        self.portion = portion
        self.link = link
        self.assumptions = assumptions
    }

    public init(
        id: UUID = UUID(), food: FoodSnapshot, quantity: EnteredQuantity, deductions: [PortionDeduction] = [],
        evidence: QuantityEvidence = .init(.user), link: ComponentLink? = nil, assumptions: [String] = []
    ) {
        self.init(
            id: id, food: food,
            portion: Portion(quantity, deductions: deductions, evidence: evidence, for: food),
            link: link, assumptions: assumptions
        )
    }

    /// Nutrients for the amount eaten, or `nil` while the amount is unresolved.
    public var contribution: NutrientVector? {
        guard let resolved = portion.resolved, let factor = resolved.amount.divided(by: food.basis.amount) else {
            return nil
        }
        return food.nutrients.scaled(by: factor)
    }

    /// Same dish at the low and high ends of the plausible amount and, for an estimated composition, of its energy.
    public var contributionRange: (low: NutrientVector, high: NutrientVector)? {
        guard let resolved = portion.resolved, food.basis.amount.isPositive else { return nil }
        var low = resolved.amount, high = resolved.amount
        if let least = resolved.low, let most = resolved.high { (low, high) = (least, most) }
        guard low < high || food.energyRange != nil else { return nil }
        func end(_ amount: Rational, _ energy: Rational?) -> NutrientVector {
            var nutrients = food.nutrients
            if let energy { nutrients[.energy]?.value = energy }
            return nutrients.scaled(by: amount / food.basis.amount)
        }
        return (end(low, food.energyRange?.lowerBound), end(high, food.energyRange?.upperBound))
    }

    public mutating func setPortion(_ quantity: EnteredQuantity, deductions: [PortionDeduction]? = nil,
                                    evidence: QuantityEvidence = .init(.user)) {
        portion = Portion(quantity, deductions: deductions ?? portion.deductions, evidence: evidence, for: food)
    }

    /// Swaps the composition and recalculates the same entered amount against it.
    /// A portion nobody has stated yet stays unstated.
    public mutating func setFood(_ newFood: FoodSnapshot) {
        food = newFood
        if portion.problem != .missing(.amount) { portion.resolve(for: newFood) }
    }
}

/// A dated eating event. The whole composition is embedded, so it reads the same forever.
public struct MealEntry: DiaryRecord, Hashable {
    public static let kind = RecordKind.meal

    public var id: UUID
    public var title: String?
    public var slot: MealSlot
    public private(set) var state: MealState
    /// When it was eaten, or is planned to be.
    public var instant: Date
    /// Zone the person was in. The instant alone would lose "00:30 after a flight".
    public var zoneID: String
    public var timePrecision: TimePrecision
    public var components: [MealComponent]
    public var note: String?
    public var origin: EntryOrigin
    public var confirmedAt: Date?

    public init(
        id: UUID = UUID(), title: String? = nil, slot: MealSlot, state: MealState, instant: Date, zoneID: String,
        timePrecision: TimePrecision = .exact, components: [MealComponent], note: String? = nil,
        origin: EntryOrigin = EntryOrigin(.manual), confirmedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.slot = slot
        self.state = state
        self.instant = instant
        self.zoneID = zoneID
        self.timePrecision = timePrecision
        self.components = components
        self.note = note
        self.origin = origin
        self.confirmedAt = confirmedAt
    }

    public var index: RecordIndex {
        RecordIndex(
            instant: instant, status: state.rawValue,
            links: Set(components.compactMap { $0.link?.batchID ?? $0.link?.foodID })
        )
    }

    public var totals: NutrientTotals {
        var totals = NutrientTotals()
        for component in components { totals.add(component.contribution) }
        return totals
    }

    public var displayName: String {
        if let title, !title.isEmpty { return title }
        return components.map(\.food.name).joined(separator: ", ")
    }

    public mutating func transition(to next: MealState, at now: Date) throws {
        guard state.canBecome(next) else { throw DiaryError.invalidTransition(from: state, to: next) }
        state = next
        confirmedAt = next == .consumed ? now : nil
    }
}

public enum DiaryError: Error, Sendable, Hashable {
    case invalidTransition(from: MealState, to: MealState)
    case emptyMeal
    /// More of a batch was requested than is left.
    case exceedsBatch(batchID: UUID, requested: Rational, available: Rational)
    /// A new plan asks for what another plan already holds. `free` is the part that no plan holds.
    case reservedByPlan(batchID: UUID, free: Rational)
    case batchPortionUnresolved(PortionProblem)
    case componentNotFound(UUID)
    case nothingToChange
    case invalidAmount
    /// An undo would use more of a batch than was made.
    case undoExceedsBatch(UUID)
    /// An undo would remove or change a batch from which another portion was taken since.
    case undoLosesPortion(UUID)
    /// A portion comes back whose batch has changed or gone since.
    case batchChanged(UUID)
}
