import Foundation

/// Finds what a new record would compete with in the diary although their identities differ: the same meal
/// noted twice, a batch that is already used up, a goal for days that have one. `MedicationRivals` does the same
/// for the medication plan.
struct ImportRivals {
    typealias Match = (status: ImportPreview.Status, mine: RecordEnvelope?)

    /// Something eaten, prepared, weighed or taken at one moment.
    private struct Event {
        let instant: Date
        var precision = TimePrecision.exact
        var slot: MealSlot?
        /// Set for a dose that names only the part of the day. It stands at the usual hour, which can be hours off.
        var part: DosePart?
        /// Equal for the same thing on the same day.
        let signature: [String]

        func isNear(_ other: Event) -> Bool {
            if let part, let otherPart = other.part { return part == otherPart }
            let minutes: Double = part == nil && other.part == nil ? 90 : 180
            return switch (precision, other.precision) {
            case (.dayOnly, _), (_, .dayOnly): true
            case (.mealSlot, _), (_, .mealSlot): slot == other.slot
            case (.exact, .exact): abs(instant.timeIntervalSince(other.instant)) <= minutes * 60
            }
        }
    }

    private let calendar: ReportingCalendar
    private let stored: [RecordKey: RecordEnvelope]
    private var candidates: [[String]: [(event: Event, record: RecordEnvelope)]] = [:]
    /// What is left of each batch while the new meals of the file take their parts.
    private var available: [UUID: Rational]
    private let medication: MedicationRivals
    private let dailyGoals: [GoalRevision]
    private let goals: GoalBook

    /// `stored` holds every record here from the sections in the file, deleted ones included.
    init(
        for archive: DiaryArchive, stored: [RecordKey: RecordEnvelope], batches: BatchAccounts, calendar: ReportingCalendar
    ) throws {
        self.calendar = calendar
        self.stored = stored
        available = batches.available
        medication = try MedicationRivals(for: archive, stored: stored, calendar: calendar)
        let newcomers = archive.records.filter { stored[$0.key] == nil }
        let current = stored.values.filter { !$0.isDeleted }

        let revisions = try current.decoded(GoalRevision.self).map(\.value)
        dailyGoals = revisions.filter { $0.period == .day }
        goals = GoalBook(revisions: revisions, overrides: try current.decoded(GoalOverride.self).map(\.value))

        // A record the file contains itself is accounted for, so it cannot be the twin of another one.
        let inFile = Set(archive.records.map(\.key))
        let days = Set(newcomers.compactMap { $0.index.instant.map(calendar.localDate(of:)) })
        for record in current where !inFile.contains(record.key) {
            guard let instant = record.index.instant, days.contains(calendar.localDate(of: instant)),
                  let event = try event(record) else { continue }
            candidates[event.signature, default: []].append((event, record))
        }
    }

    func occurrences(with record: RecordEnvelope) throws -> [ImportPreview.Write] {
        try medication.occurrences(with: record)
    }

    func isAskedAbout(_ record: RecordEnvelope) -> Bool { medication.isAskedAbout(record) }

    func companions(of record: RecordEnvelope) -> [RecordEnvelope] { medication.companions(of: record) }

    func needs(of record: RecordEnvelope) -> Set<RecordKey> { medication.needs(of: record) }

    mutating func match(for record: RecordEnvelope) throws -> Match? {
        switch record.key.kind {
        case .meal:
            if let twin = try takeTwin(of: record) { return (.possibleDuplicate, twin) }
            return try exhaustedBatch(for: RecordCoding.decode(MealEntry.self, from: record).value)
                .map { (.exceedsBatch, stored[$0]) }
        case .batch, .weight:
            return try takeTwin(of: record).map { (.possibleDuplicate, $0) }
        case .goal:
            return replacedGoal(by: try RecordCoding.decode(GoalRevision.self, from: record).value)
                .map { (.changesPlan, stored[$0.key]) }
        case .goalOverride:
            let override = try RecordCoding.decode(GoalOverride.self, from: record).value
            let range = calendar.range(override.period, containing: override.start)
            let target = goals.periodTarget(override.metric, period: override.period, range: range)
            guard target.effective != nil else { return nil }
            let goal = goals.revision(for: override.metric, period: override.period, on: override.start)
                ?? goals.revision(for: override.metric, period: .day, on: range.last)
            return (.changesPlan, goal.flatMap { stored[$0.key] })
        case .product:
            return medication.match(for: try RecordCoding.decode(MedicationProduct.self, from: record).value)
        case .schedule:
            return medication.match(for: try RecordCoding.decode(ScheduleRevision.self, from: record).value)
        case .dose:
            return try medication.match(for: RecordCoding.decode(DoseEvent.self, from: record).value)
                ?? takeTwin(of: record).map { (.possibleDuplicate, $0) }
        case .occurrence:
            // Missed on the other phone. Here the product has a schedule of its own, which knows about that day.
            return try takeTwin(of: record).map { (.possibleDuplicate, $0) }
        default:
            return nil
        }
    }

    // MARK: Twins

    /// The nearest look-alike. Each entry here can stand for one imported entry only, so of two equal coffees
    /// in the file one is still recognised as new.
    private mutating func takeTwin(of record: RecordEnvelope) throws -> RecordEnvelope? {
        guard let event = try event(record), let pool = candidates[event.signature] else { return nil }
        func distance(_ index: Int) -> TimeInterval { abs(pool[index].event.instant.timeIntervalSince(event.instant)) }
        guard let nearest = pool.indices.filter({ pool[$0].event.isNear(event) })
            .min(by: { distance($0) < distance($1) }) else { return nil }
        candidates[event.signature]?.remove(at: nearest)
        return pool[nearest].record
    }

    private func event(_ record: RecordEnvelope) throws -> Event? {
        func signature(_ instant: Date, _ parts: [String]) -> [String] {
            [record.key.kind.rawValue, calendar.localDate(of: instant).iso] + parts.sorted()
        }
        switch record.key.kind {
        case .meal:
            let meal = try RecordCoding.decode(MealEntry.self, from: record).value
            guard meal.state.isPartOfDiary else { return nil }
            return Event(
                instant: meal.instant, precision: meal.timePrecision, slot: meal.slot,
                signature: signature(meal.instant, meal.components.map(Self.content))
            )
        case .batch:
            let batch = try RecordCoding.decode(Batch.self, from: record).value
            return Event(instant: batch.createdAt, signature: signature(batch.createdAt, batch.ingredients.map(Self.content)))
        case .weight:
            // One reading a day is the rule, so the hour does not matter.
            let weight = try RecordCoding.decode(WeightEntry.self, from: record).value
            return Event(
                instant: weight.instant, precision: .dayOnly, signature: signature(weight.instant, [weight.kilograms.canonicalText])
            )
        case .dose:
            let dose = try RecordCoding.decode(DoseEvent.self, from: record).value
            guard dose.status.isIntake else { return nil }
            let product = medication.productID(for: dose.productID)
            return Event(
                instant: dose.instant, part: dose.part,
                signature: signature(dose.instant, [product.uuidString, dose.confirmedUnits.canonicalText])
            )
        case .occurrence:
            // Answered or not, it is what was planned for the product on that day. Hour and amount are up to the schedule.
            let occurrence = try RecordCoding.decode(Occurrence.self, from: record).value
            guard occurrence.standing == .active else { return nil }
            return Event(instant: occurrence.instant, precision: .dayOnly, signature: [
                record.key.kind.rawValue, occurrence.slot.date.iso, medication.productID(for: occurrence.productID).uuidString,
            ])
        default:
            return nil
        }
    }

    /// Food name and amount eaten, or the amount as entered while it cannot be converted.
    private static func content(_ component: MealComponent) -> String {
        let entered = component.portion.entered
        let amount = component.portion.resolved.map { "\($0.amount) \(component.food.basis.unit.rawValue)" }
            ?? "\(entered.value * entered.fraction) \(entered.unit.rawValue)"
        return TextNormalizer.words(component.food.name).joined(separator: " ") + "|" + amount
    }

    // MARK: Batches and goals

    /// The batch this meal takes more of than is left.
    private mutating func exhaustedBatch(for meal: MealEntry) -> RecordKey? {
        guard meal.state == .consumed else { return nil }
        var remaining = available
        for component in meal.components {
            guard let id = component.link?.batchID, let left = remaining[id],
                  let amount = component.portion.resolved?.amount else { continue }
            guard amount <= left else { return RecordKey(.batch, id) }
            remaining[id] = left - amount
        }
        available = remaining
        return nil
    }

    /// A goal may fill days that had none, but days with a target keep it.
    private func replacedGoal(by goal: GoalRevision) -> GoalRevision? {
        if let current = goals.revision(for: goal.metric, period: goal.period, on: goal.effectiveFrom) {
            // With an equal start the one created last applies, so an older one changes nothing.
            return (current.effectiveFrom, current.createdAt) < (goal.effectiveFrom, goal.createdAt) ? current : nil
        }
        // A target for the whole week or month takes the place of the summed daily ones.
        guard goal.period != .day, goal.metric.isAdditive else { return nil }
        return dailyGoals.last { $0.metric == goal.metric }
    }
}
