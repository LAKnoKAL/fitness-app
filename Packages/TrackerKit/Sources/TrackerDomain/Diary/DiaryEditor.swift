import Foundation

/// Before and after for one calendar day: what was eaten, with declared supplements.
public struct DayImpact: Sendable, Equatable, Identifiable {
    public let date: LocalDate
    public let before: NutrientTotals
    public let after: NutrientTotals
    public var id: LocalDate { date }

    /// `nil` when the only thing that changed is how much is unknown.
    public func change(in nutrient: NutrientID) -> Rational? {
        let before = before[nutrient], after = after[nutrient]
        if before.knownCount == after.knownCount, before.unknownCount != after.unknownCount { return nil }
        return after.known - before.known
    }
}

public struct MealChange: Sendable, Equatable {
    public let before: MealEntry?
    public let after: MealEntry?
}

/// A prepared edit. Nothing is stored until `transaction` is applied, and applying fails if any
/// record moved on in the meantime.
public struct ChangePreview: Sendable, Equatable {
    public internal(set) var transaction: DiaryTransaction
    public let meals: [MealChange]
    /// Every day whose intake changes, in date order.
    public let days: [DayImpact]
    /// Part of a batch that is planned twice after this change.
    public let overReserved: Rational
    /// Products from a label that are kept together with the entry: new in the library, or bringing a saved one up to date.
    public internal(set) var products: [ProductChange] = []
}

/// How one entry is divided: what was eaten, and what happens to the rest.
public struct PortionSplit: Sendable, Hashable {
    public struct Rest: Sendable, Hashable {
        public var instant: Date
        public var slot: MealSlot
        /// Exact only when somebody stated the hour.
        public var precision: TimePrecision

        public init(instant: Date, slot: MealSlot, precision: TimePrecision = .mealSlot) {
            self.instant = instant
            self.slot = slot
            self.precision = precision
        }
    }

    /// Share of the whole, above zero and at most one.
    public var eaten: Rational
    /// `nil` leaves the rest available without a plan.
    public var rest: Rest?
    /// `nil` keeps the time of the entry.
    public var eatenAt: Date?

    public init(eaten: Rational, rest: Rest? = nil, eatenAt: Date? = nil) {
        self.eaten = eaten
        self.rest = rest
        self.eatenAt = eatenAt
    }
}

/// Plans food changes. It reads current records and returns transactions; it never writes.
public struct DiaryEditor {
    public let reader: RecordReading
    public let calendar: ReportingCalendar
    public let clock: TimeSource
    /// Zone the person is in. New entries keep it, while `calendar` decides which day they count for.
    public let zoneID: String

    public init(reader: RecordReading, calendar: ReportingCalendar, clock: TimeSource, zoneID: String? = nil) {
        self.reader = reader
        self.calendar = calendar
        self.clock = clock
        self.zoneID = zoneID ?? calendar.zoneID
    }

    // MARK: Meals

    /// Adds one entry as eaten or planned. The operation ID makes a retry harmless.
    public func add(_ meal: MealEntry, as state: MealState, operationID: UUID = UUID(),
                    action: OperationAction? = nil) throws -> ChangePreview {
        try add([meal], as: state, operationID: operationID, action: action)
    }

    /// Adds several entries together, for example both halves of a shake.
    public func add(_ meals: [MealEntry], as state: MealState? = nil, operationID: UUID = UUID(),
                    action: OperationAction? = nil) throws -> ChangePreview {
        guard !meals.isEmpty else { throw DiaryError.nothingToChange }
        var changes: [(before: Versioned<MealEntry>?, after: MealEntry)] = []
        for var meal in meals {
            guard !meal.components.isEmpty || meal.state == .skipped else { throw DiaryError.emptyMeal }
            if let state, meal.state != state { try meal.transition(to: state, at: clock.now) }
            changes.append((nil, try followingBatches(stamped(meal))))
        }
        let isPlan = changes.allSatisfy { $0.after.state == .planned }
        return try preview(
            changes, operationID: operationID, action: action ?? (isPlan ? .planMeal : .logMeal),
            subject: meals.count == 1 ? meals[0].displayName : nil
        )
    }

    /// A new entry as it is stored. Whoever prepared it may know the zone of the diary only.
    private func stamped(_ meal: MealEntry) -> MealEntry {
        var meal = meal
        if meal.state == .consumed, meal.confirmedAt == nil { meal.confirmedAt = clock.now }
        if meal.zoneID == calendar.zoneID { meal.zoneID = zoneID }
        return meal
    }

    public func setPortion(
        mealID: UUID, componentID: UUID, to quantity: EnteredQuantity, deductions: [PortionDeduction]? = nil,
        evidence: QuantityEvidence = .init(.user), expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        guard quantity.value.isPositive, quantity.fraction.isPositive else { throw DiaryError.invalidAmount }
        return try edit(mealID, expecting: revision, operationID: operationID, action: .editPortion) { meal in
            guard let index = meal.components.firstIndex(where: { $0.id == componentID }) else {
                throw DiaryError.componentNotFound(componentID)
            }
            meal.components[index].setPortion(quantity, deductions: deductions, evidence: evidence)
            if let problem = meal.components[index].portion.problem, problem == .deductionsExceedServed {
                throw DiaryError.invalidAmount
            }
            return meal.components[index].food.name
        }
    }

    /// Swaps one component for an edited copy with the same identity, composition included.
    public func replaceComponent(
        mealID: UUID, with component: MealComponent, expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        try edit(mealID, expecting: revision, operationID: operationID, action: .editPortion) { meal in
            guard let index = meal.components.firstIndex(where: { $0.id == component.id }) else {
                throw DiaryError.componentNotFound(component.id)
            }
            switch component.portion.problem {
            case .notPositive, .deductionsExceedServed: throw DiaryError.invalidAmount
            default: meal.components[index] = component
            }
            return component.food.name
        }
    }

    public func removeComponent(
        mealID: UUID, componentID: UUID, expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        try edit(mealID, expecting: revision, operationID: operationID, action: .removeComponent) { meal in
            guard let index = meal.components.firstIndex(where: { $0.id == componentID }) else {
                throw DiaryError.componentNotFound(componentID)
            }
            let name = meal.components[index].food.name
            meal.components.remove(at: index)
            // Removing the last component removes the meal, not an empty shell.
            if meal.components.isEmpty { try meal.transition(to: .voided, at: clock.now) }
            return name
        }
    }

    public func addComponents(
        mealID: UUID, _ components: [MealComponent], expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        guard !components.isEmpty else { throw DiaryError.nothingToChange }
        return try edit(mealID, expecting: revision, operationID: operationID, action: .addComponent) { meal in
            meal.components += components
            return components.map(\.food.name).joined(separator: ", ")
        }
    }

    /// Moves an entry to another day, time or meal. It stays the same record, so nothing is counted twice. What is moved
    /// ahead of now has not been eaten yet and becomes a plan.
    public func move(
        mealID: UUID, to instant: Date, slot: MealSlot, precision: TimePrecision = .exact,
        expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        try edit(mealID, expecting: revision, operationID: operationID, action: .moveMeal) { meal in
            if meal.state == .consumed, instant > clock.now {
                try meal.transition(to: .planned, at: clock.now)
                meal.zoneID = zoneID
            }
            meal.instant = instant
            meal.slot = slot
            meal.timePrecision = precision
            return nil
        }
    }

    /// Moves food out of an entry into a plan for later: "the sea bass came home for dinner". What stays keeps
    /// its time. When everything goes, the entry itself becomes the plan.
    public func takeAway(
        _ componentIDs: Set<UUID>, from mealID: UUID, to instant: Date, slot: MealSlot,
        precision: TimePrecision = .mealSlot, expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        let current = try currentMeal(mealID, expecting: revision)
        let taken = current.value.components.filter { componentIDs.contains($0.id) }
        if let missing = componentIDs.subtracting(taken.map(\.id)).first { throw DiaryError.componentNotFound(missing) }
        guard !taken.isEmpty else { throw DiaryError.nothingToChange }
        var meal = current.value
        guard taken.count < meal.components.count else {
            if meal.state != .planned { try meal.transition(to: .planned, at: clock.now) }
            meal.instant = instant
            meal.slot = slot
            meal.timePrecision = precision
            meal.zoneID = zoneID
            guard meal != current.value else { throw DiaryError.nothingToChange }
            return try preview(
                [(current, meal)], operationID: operationID, action: .planMeal, subject: meal.displayName
            )
        }
        meal.components.removeAll { componentIDs.contains($0.id) }
        // A title that named the whole order would be wrong for what is left.
        meal.title = nil
        let plan = MealEntry(
            id: StableID.make("taken-away", operationID.uuidString), slot: slot, state: .planned, instant: instant,
            zoneID: zoneID, timePrecision: precision, components: taken, origin: current.value.origin
        )
        return try preview(
            [(current, meal), (nil, plan)], operationID: operationID, action: .planMeal, subject: plan.displayName
        )
    }

    /// Turns a plan into something eaten, at the planned moment or now if that lies ahead. Pass `components` when the plate
    /// differed from the plan.
    public func confirmPlan(
        mealID: UUID, at instant: Date? = nil, slot: MealSlot? = nil, components: [MealComponent]? = nil,
        expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        try edit(mealID, expecting: revision, operationID: operationID, action: .confirmPlan) { meal in
            if let slot { meal.slot = slot }
            if let components { meal.components = components }
            guard !meal.components.isEmpty else { throw DiaryError.emptyMeal }
            try eat(&meal, at: instant)
            return nil
        }
    }

    /// What was eaten lies behind, also when it was planned for tomorrow.
    private func eat(_ meal: inout MealEntry, at instant: Date?) throws {
        try meal.transition(to: .consumed, at: clock.now)
        meal.instant = min(instant ?? meal.instant, clock.now)
        meal.zoneID = zoneID
    }

    public func setState(
        mealID: UUID, to state: MealState, expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        let action: OperationAction = switch state {
        case .voided: .voidMeal
        case .skipped: .skipMeal
        case .consumed: .confirmPlan
        default: .editMeal
        }
        return try edit(mealID, expecting: revision, operationID: operationID, action: action) { meal in
            if state == .consumed { try eat(&meal, at: nil) } else { try meal.transition(to: state, at: clock.now) }
            return nil
        }
    }

    /// Free-form edit used by the review screen, and the way back to an older version of an entry.
    public func replace(
        _ meal: MealEntry, expecting revision: Int, operationID: UUID = UUID(), action: OperationAction = .editMeal
    ) throws -> ChangePreview {
        try edit(meal.id, expecting: revision, operationID: operationID, action: action) { current in
            guard current.state == meal.state || current.state.canBecome(meal.state) else {
                throw DiaryError.invalidTransition(from: current.state, to: meal.state)
            }
            guard !meal.components.isEmpty || meal.state == .skipped || meal.state == .voided else {
                throw DiaryError.emptyMeal
            }
            current = meal
            return nil
        }
    }

    private func edit(
        _ mealID: UUID, expecting revision: Int?, operationID: UUID, action: OperationAction,
        _ body: (inout MealEntry) throws -> String?
    ) throws -> ChangePreview {
        let current = try currentMeal(mealID, expecting: revision)
        var meal = current.value
        let subject = try body(&meal)
        meal = try followingBatches(meal)
        guard meal != current.value else { throw DiaryError.nothingToChange }
        return try preview(
            [(current, meal)], operationID: operationID, action: action, subject: subject ?? current.value.displayName
        )
    }

    private func currentMeal(_ id: UUID, expecting revision: Int?) throws -> Versioned<MealEntry> {
        let key = RecordKey(.meal, id)
        guard let current = try reader.find(MealEntry.self, id) else { throw StoreError.notFound(key) }
        if let revision, current.revision != revision {
            throw StoreError.conflict(key, expected: revision, actual: current.revision)
        }
        return current
    }

    // MARK: Batches

    /// Component for part of a batch. The entered amount may be a fraction, grams or pieces of the yield.
    public static func component(of batch: Batch, _ quantity: EnteredQuantity, id: UUID = UUID()) -> MealComponent {
        MealComponent(id: id, food: batch.snapshot, quantity: quantity).following(batch)
    }

    /// Portions have the composition of their batch as it is now, whatever version of it they were made from.
    private func followingBatches(_ meal: MealEntry) throws -> MealEntry {
        guard meal.state == .consumed || meal.state == .planned else { return meal }
        var copy = meal
        for index in copy.components.indices {
            guard let id = copy.components[index].link?.batchID, let batch = try reader.find(Batch.self, id) else { continue }
            copy.components[index] = copy.components[index].following(batch.value)
        }
        return copy
    }

    public func ledger(for batch: Batch) throws -> BatchLedger {
        let meals = try reader.fetch(MealEntry.self, RecordQuery(linkedTo: batch.id)).map(\.value)
        return BatchLedger(batch: batch, meals: meals)
    }

    /// Creates a batch and logs portions of it in one step ("half this evening, the rest tomorrow").
    public func createBatch(
        _ batch: Batch, portions: [MealEntry] = [], operationID: UUID = UUID()
    ) throws -> ChangePreview {
        try preview(
            portions.map { (nil, stamped($0)) }, operationID: operationID, action: .createBatch, subject: batch.name,
            batches: [(nil, batch)]
        )
    }

    /// Turns an entry into a shared batch. The entry keeps the part that was eaten, and the rest is
    /// either planned or left over. Ingredients exist once, in the batch.
    public func split(
        mealID: UUID, into split: PortionSplit, expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> ChangePreview {
        guard split.eaten.isPositive, split.eaten <= 1 else { throw DiaryError.invalidAmount }
        let current = try currentMeal(mealID, expecting: revision)
        var meal = current.value
        guard !meal.components.isEmpty else { throw DiaryError.emptyMeal }
        guard !meal.components.contains(where: { $0.link?.batchID != nil }) else { throw DiaryError.nothingToChange }
        // Part of a plan was eaten, so the entry is no longer only a plan.
        if meal.state == .planned {
            try eat(&meal, at: split.eatenAt)
        } else if let instant = split.eatenAt {
            meal.instant = min(instant, clock.now)
        }
        let batch = Batch(
            id: StableID.make("split-batch", operationID.uuidString), name: meal.displayName, createdAt: clock.now,
            zoneID: meal.zoneID, ingredients: meal.components
        )
        func part(_ fraction: Rational, _ role: String) -> MealComponent {
            Self.component(
                of: batch, EnteredQuantity(1, .batch, fraction: fraction),
                id: StableID.make("split-part", operationID.uuidString, role)
            )
        }
        meal.title = meal.displayName
        meal.components = [part(split.eaten, "eaten")]
        var changes: [(before: Versioned<MealEntry>?, after: MealEntry)] = [(current, meal)]
        if let rest = split.rest, split.eaten < 1 {
            changes.append((nil, MealEntry(
                id: StableID.make("split-rest", operationID.uuidString), title: batch.name, slot: rest.slot,
                state: .planned, instant: rest.instant, zoneID: zoneID, timePrecision: rest.precision,
                components: [part(1 - split.eaten, "rest")], origin: EntryOrigin(.batch)
            )))
        }
        return try preview(
            changes, operationID: operationID, action: .createBatch, subject: batch.name, batches: [(nil, batch)]
        )
    }

    /// Changes a batch once and recalculates every portion already taken from it. Portions entered as a
    /// fraction keep that fraction.
    public func editBatch(
        _ batch: Batch, expecting revision: Int, operationID: UUID = UUID(), action: OperationAction = .editBatch
    ) throws -> ChangePreview {
        let key = RecordKey(.batch, batch.id)
        guard let current = try reader.find(Batch.self, batch.id) else { throw StoreError.notFound(key) }
        guard current.revision == revision else {
            throw StoreError.conflict(key, expected: revision, actual: current.revision)
        }
        guard current.value != batch else { throw DiaryError.nothingToChange }
        let meals = try reader.fetch(MealEntry.self, RecordQuery(linkedTo: batch.id))
            .filter { $0.value.state != .voided }
        var changes: [(before: Versioned<MealEntry>?, after: MealEntry)] = []
        for meal in meals {
            var updated = meal.value
            for index in updated.components.indices where updated.components[index].link?.batchID == batch.id {
                updated.components[index] = updated.components[index].following(batch, insteadOf: current.value)
            }
            if updated != meal.value { changes.append((meal, updated)) }
        }
        return try preview(
            changes, operationID: operationID, action: action, subject: batch.name, batches: [(current, batch)]
        )
    }

    public func discard(
        batchID: UUID, fraction: Rational, reason: BatchDiscard.Reason, expecting revision: Int,
        operationID: UUID = UUID()
    ) throws -> ChangePreview {
        guard fraction.isPositive else { throw DiaryError.invalidAmount }
        guard let current = try reader.find(Batch.self, batchID) else {
            throw StoreError.notFound(RecordKey(.batch, batchID))
        }
        var batch = current.value
        batch.discards.append(BatchDiscard(fraction: fraction, instant: clock.now, reason: reason))
        return try editBatch(batch, expecting: revision, operationID: operationID, action: .discardBatch)
    }

    // MARK: Shared planning

    private func preview(
        _ changes: [(before: Versioned<MealEntry>?, after: MealEntry)], operationID: UUID, action: OperationAction,
        subject: String?, batches: [(before: Versioned<Batch>?, after: Batch)] = []
    ) throws -> ChangePreview {
        let changes = changes + (try withdrawnSkips(for: changes.map(\.after)))
        let overReserved = try checkBatches(changes, batches: batches)
        var transaction = DiaryTransaction(operationID: operationID, action: action, subject: subject)
        for (before, after) in batches {
            if let before {
                try transaction.update(after, expecting: before.revision)
            } else {
                try transaction.create(after)
            }
        }
        for (before, after) in changes {
            if let before {
                try transaction.update(after, expecting: before.revision)
            } else {
                try transaction.create(after)
            }
        }
        return ChangePreview(
            transaction: transaction,
            meals: changes.map { MealChange(before: $0.before?.value, after: $0.after) },
            days: try impact(of: changes), overReserved: overReserved
        )
    }

    /// Food eaten at a meal that was marked as skipped shows that it was not, so the mark goes with the same operation.
    private func withdrawnSkips(for meals: [MealEntry]) throws -> [(before: Versioned<MealEntry>?, after: MealEntry)] {
        let eaten = meals.filter { $0.state == .consumed }
        return try Set(eaten.map { calendar.localDate(of: $0.instant) }).sorted().flatMap { day in
            let marks = try reader.fetch(
                MealEntry.self, RecordQuery(instants: calendar.interval(of: day), statuses: [MealState.skipped.rawValue])
            )
            return try marks.filter { mark in
                !meals.contains { $0.id == mark.id }
                    && eaten.contains { $0.slot == mark.value.slot && calendar.localDate(of: $0.instant) == day }
            }.map { mark -> (before: Versioned<MealEntry>?, after: MealEntry) in
                var gone = mark.value
                try gone.transition(to: .voided, at: clock.now)
                return (mark, gone)
            }
        }
    }

    /// Eaten and thrown-away parts of a batch can never exceed the whole.
    private func checkBatches(
        _ changes: [(before: Versioned<MealEntry>?, after: MealEntry)],
        batches: [(before: Versioned<Batch>?, after: Batch)]
    ) throws -> Rational {
        var pending = Dictionary(uniqueKeysWithValues: batches.map { ($0.after.id, $0.after) })
        for change in changes {
            for component in change.after.components {
                guard let batchID = component.link?.batchID else { continue }
                if change.after.state == .consumed || change.after.state == .planned,
                   let problem = component.portion.problem {
                    throw DiaryError.batchPortionUnresolved(problem)
                }
                if pending[batchID] == nil { pending[batchID] = try reader.find(Batch.self, batchID)?.value }
                // An older version of an entry can name a batch that was taken back since.
                let isNew = change.before?.value.components.contains { $0.link?.batchID == batchID } != true
                if pending[batchID] == nil, isNew { throw DiaryError.batchChanged(batchID) }
            }
        }
        var overReserved: Rational = 0
        for batch in pending.values {
            var meals: [UUID: MealEntry] = [:]
            for meal in try reader.fetch(MealEntry.self, RecordQuery(linkedTo: batch.id)) {
                meals[meal.id] = meal.value
            }
            let previous = BatchLedger(batch: batch, meals: Array(meals.values))
            for change in changes { meals[change.after.id] = change.after }
            let ledger = BatchLedger(batch: batch, meals: Array(meals.values))
            guard !ledger.available.isNegative else {
                let requested = ledger.consumed - previous.consumed
                throw DiaryError.exceedsBatch(
                    batchID: batch.id, requested: requested, available: max(0, previous.available)
                )
            }
            if ledger.unreserved.isNegative {
                // Eating into a plan is fine and only flagged. Planning more than exists is not.
                guard ledger.planned <= previous.planned else {
                    if previous.planned.isPositive {
                        throw DiaryError.reservedByPlan(batchID: batch.id, free: max(0, previous.unreserved))
                    }
                    throw DiaryError.exceedsBatch(
                        batchID: batch.id, requested: ledger.planned - previous.planned,
                        available: max(0, previous.unreserved)
                    )
                }
                overReserved = max(overReserved, -ledger.unreserved)
            }
        }
        return overReserved
    }

    private func impact(
        of changes: [(before: Versioned<MealEntry>?, after: MealEntry)]
    ) throws -> [DayImpact] {
        var dates: Set<LocalDate> = []
        for change in changes {
            if let before = change.before?.value, before.state == .consumed {
                dates.insert(calendar.localDate(of: before.instant))
            }
            if change.after.state == .consumed { dates.insert(calendar.localDate(of: change.after.instant)) }
        }
        let replaced = Dictionary(uniqueKeysWithValues: changes.map { ($0.after.id, $0.after) })
        return try dates.sorted().compactMap { date in
            let stored = try reader.fetch(
                MealEntry.self, RecordQuery(instants: calendar.interval(of: date), statuses: [MealState.consumed.rawValue])
            ).map(\.value)
            let kept = stored.filter { replaced[$0.id] == nil }
            let arriving = replaced.values.filter {
                $0.state == .consumed && calendar.localDate(of: $0.instant) == date
            }
            var before = IntakeLedger.totals(stored), after = IntakeLedger.totals(kept + arriving)
            guard before != after else { return nil }
            let supplements = try SupplementIntake.load(DayRange(day: date), calendar: calendar, now: clock.now, from: reader)
            before.addDeclared(supplements.days[date] ?? [:])
            after.addDeclared(supplements.days[date] ?? [:])
            return DayImpact(date: date, before: before, after: after)
        }
    }
}
