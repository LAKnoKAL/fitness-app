import Foundation

/// What the person said about a dose.
public enum DoseAnswer: Sendable, Hashable {
    /// `nil` means exactly the planned amount. Less than planned is stored as partly taken.
    case taken(units: Rational? = nil)
    case skipped
    /// Reviewed and still not known.
    case unknown
}

/// Where an answer came from.
public enum DoseTrigger: Sendable, Hashable {
    case app
    /// The alert that was acted on. Delivering the same action twice repeats one operation.
    case notification(ReminderIntent)
    /// An Apple Health dose the person confirmed to be this one.
    case appleHealth(doseID: String)

    var source: DoseEvent.Source {
        switch self {
        case .app: .app
        case .notification: .notification
        case .appleHealth: .appleHealth
        }
    }
}

public enum DoseError: Error, Sendable, Hashable {
    case unknownOccurrence(UUID)
    case unknownProduct(UUID)
    case unknownDose(UUID)
    /// The schedule was edited after this dose was planned. `replacement` is the dose that took its slot, if any.
    case superseded(UUID, replacement: UUID?)
    case cancelled(UUID)
    /// The alert was made for another time than the dose has now.
    case staleAlert(UUID)
    case malformedReminder
    case amountNotPositive
    case timeInFuture
    /// A dose can be closed as unknown only after it was due.
    case notDueYet(UUID)
    case snoozeNotLater
    /// The day and the late evening of the dose are over, or the new alert would come a day late. Either would be a call
    /// to catch up.
    case tooLateToSnooze(UUID)
    /// Another event already carries this Apple Health dose.
    case alreadyLinked(UUID)
    /// An unplanned dose that did not happen is withdrawn, not skipped.
    case notPlanned(UUID)
    case nothingToChange
}

/// Everything a person needs to see before recording a dose.
public struct DosePrompt: Sendable, Equatable {
    public let product: MedicationProduct
    /// `nil` for a dose taken as needed.
    public let occurrence: Occurrence?
    /// The event that already answers this occurrence. Offer a correction instead of a second record.
    public let recorded: DoseEvent?
    /// Latest confirmed intake of this product by actual time, planned or not.
    public let lastIntake: DoseEvent?

    public var plannedAt: Date? { occurrence?.instant }
    /// Planned units. Never filled in for as-needed doses: the app does not suggest an amount.
    public var requestedUnits: Rational? { occurrence?.units }
}

/// Plans dose records. It reads and returns transactions; it never writes.
///
/// A slot has one answer. Methods that answer a dose return `nil` when it is already answered, so a second tap or
/// a late notification changes nothing. Changing an answer is always an explicit `correct`.
public struct DoseRecorder {
    public let reader: RecordReading
    public let clock: TimeSource
    /// Zone the person is in, stored with each event.
    public let zoneID: String

    public init(reader: RecordReading, clock: TimeSource, zoneID: String) {
        self.reader = reader
        self.clock = clock
        self.zoneID = zoneID
    }

    // MARK: Before recording

    public func prompt(for occurrenceID: UUID) throws -> DosePrompt {
        guard let occurrence = try reader.find(Occurrence.self, occurrenceID)?.value else {
            throw DoseError.unknownOccurrence(occurrenceID)
        }
        return DosePrompt(
            product: try product(occurrence.productID), occurrence: occurrence,
            recorded: try occurrence.doseID.flatMap { try reader.find(DoseEvent.self, $0)?.value },
            lastIntake: try lastIntake(of: occurrence.productID)
        )
    }

    public func promptAsNeeded(_ productID: UUID) throws -> DosePrompt {
        DosePrompt(
            product: try product(productID), occurrence: nil, recorded: nil, lastIntake: try lastIntake(of: productID)
        )
    }

    public func lastIntake(of productID: UUID) throws -> DoseEvent? {
        func latest(_ query: RecordQuery) throws -> DoseEvent? {
            try reader.fetch(DoseEvent.self, query).map(\.value)
                .filter { $0.productID == productID && $0.status.isIntake }
                .max { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }
        }
        // Almost always within the last weeks. Years of history are read only for a dose that rare.
        let recently = clock.now.addingTimeInterval(-40 * 86_400)..<Date.distantFuture
        return try latest(RecordQuery(instants: recently)) ?? latest(RecordQuery(group: productID))
    }

    private func product(_ id: UUID) throws -> MedicationProduct {
        guard let product = try reader.find(MedicationProduct.self, id) else { throw DoseError.unknownProduct(id) }
        return product.value
    }

    // MARK: Answering a planned dose

    /// Records one answer. Taking a dose early or late is a record like any other. `part` says that only the part of
    /// the day is known, and `instant` is then its hour. `nil` means the dose already has an answer and nothing
    /// changes.
    public func record(
        _ answer: DoseAnswer, for occurrenceID: UUID, at instant: Date? = nil, part: DosePart? = nil,
        reason: String? = nil, note: String? = nil, via trigger: DoseTrigger = .app
    ) throws -> DiaryTransaction? {
        guard let stored = try openOccurrence(occurrenceID) else { return nil }
        let occurrence = stored.value
        if answer == .unknown, occurrence.instant > clock.now { throw DoseError.notDueYet(occurrenceID) }
        let actual = try checked(instant)
        let outcome = try outcome(of: answer, planned: occurrence.units)
        let externalID = try unclaimedAppleDose(trigger, productID: occurrence.productID)

        let dose = DoseEvent(
            // The revision changes with every answer and undo, so each attempt has its own identity.
            id: StableID.make("dose", occurrenceID.uuidString, String(stored.revision)),
            productID: occurrence.productID,
            planned: DoseEvent.Planned(
                occurrenceID: occurrenceID, slot: occurrence.slot, instant: occurrence.instant,
                zoneID: occurrence.zoneID, part: occurrence.part, units: occurrence.units
            ),
            status: outcome.status, instant: actual, part: part, zoneID: zoneID, units: outcome.units, reason: reason,
            note: note, source: trigger.source, externalID: externalID, label: try product(occurrence.productID).label,
            recordedAt: clock.now
        )
        var answered = occurrence
        answered.doseID = dose.id
        var transaction = DiaryTransaction(
            operationID: operationID(answer.name, stored, trigger), action: .recordDose
        )
        try transaction.create(dose)
        try transaction.update(answered, expecting: stored.revision)
        return transaction
    }

    /// Moves the alert to a later moment. The dose stays due and is not recorded. `nil` when it is already answered.
    /// A dose from a finished day is refused: it waits in the review list. Shortly after midnight the late evening still
    /// counts.
    public func snooze(
        _ occurrenceID: UUID, until alert: Date, via trigger: DoseTrigger = .app
    ) throws -> DiaryTransaction? {
        guard let stored = try openOccurrence(occurrenceID) else { return nil }
        guard alert > clock.now, alert > stored.value.instant else { throw DoseError.snoozeNotLater }
        // The list shows a dose as due by the same setting.
        let minutes = (try reader.find(Preferences.self, Preferences.recordID)?.value ?? Preferences()).reminders.overdueAfterMinutes
        guard !stored.value.isPast(at: clock.now, overdueAfterMinutes: minutes),
              alert < stored.value.instant.addingTimeInterval(Occurrence.furthestSnooze) else {
            throw DoseError.tooLateToSnooze(occurrenceID)
        }
        var snoozed = stored.value
        snoozed.snoozedUntil = alert
        var transaction = DiaryTransaction(operationID: operationID("snooze", stored, trigger), action: .snoozeDose)
        try transaction.update(snoozed, expecting: stored.revision)
        return transaction
    }

    /// `nil` when the dose has an answer. Throws when the dose is no longer part of the plan.
    private func openOccurrence(_ id: UUID) throws -> Versioned<Occurrence>? {
        guard let stored = try reader.find(Occurrence.self, id) else { throw DoseError.unknownOccurrence(id) }
        if stored.value.doseID != nil { return nil }
        switch stored.value.standing {
        case .active: return stored
        case .cancelled: throw DoseError.cancelled(id)
        case .superseded:
            let sameDay = try reader.fetch(Occurrence.self, RecordQuery(days: DayRange(day: stored.value.slot.date)))
            let replacement = sameDay.first { $0.value.slot == stored.value.slot && $0.value.standing == .active }
            throw DoseError.superseded(id, replacement: replacement?.id)
        }
    }

    private func checked(_ instant: Date?) throws -> Date {
        let actual = instant ?? clock.now
        guard actual <= clock.now else { throw DoseError.timeInFuture }
        return actual
    }

    private func outcome(
        of answer: DoseAnswer, planned: Rational?
    ) throws -> (status: DoseEvent.Status, units: Rational?) {
        switch answer {
        case .skipped: return (.skipped, 0)
        case .unknown: return (.closedUnlogged, nil)
        case .taken(let stated):
            guard let units = stated ?? planned, units.isPositive else { throw DoseError.amountNotPositive }
            return (planned.map { units < $0 } == true ? .partial : .taken, units)
        }
    }

    /// Equal for repeats of one tap or one delivered alert, different for a new attempt after an undo.
    private func operationID(_ name: String, _ stored: Versioned<Occurrence>, _ trigger: DoseTrigger) -> UUID {
        let origin = switch trigger {
        case .app: ["app", String(stored.revision)]
        case .notification(let intent): ["alert", intent.fingerprint]
        case .appleHealth(let doseID): ["apple", doseID, String(stored.revision)]
        }
        return StableID.make("dose-operation", parts: [stored.id.uuidString, name] + origin)
    }

    // MARK: As needed

    /// Records a dose that was not planned. Create `operationID` when the form opens, so that a second tap on
    /// "Save" repeats the first one.
    public func recordAsNeeded(
        _ productID: UUID, units: Rational, at instant: Date? = nil, part: DosePart? = nil, reason: String? = nil,
        note: String? = nil, via trigger: DoseTrigger = .app, operationID: UUID
    ) throws -> DiaryTransaction {
        let externalID = try unclaimedAppleDose(trigger, productID: productID)
        let outcome = try outcome(of: .taken(units: units), planned: nil)
        let dose = DoseEvent(
            id: StableID.make("dose-as-needed", operationID.uuidString), productID: productID, planned: nil,
            status: outcome.status, instant: try checked(instant), part: part, zoneID: zoneID, units: outcome.units,
            reason: reason, note: note, source: trigger.source, externalID: externalID,
            label: try product(productID).label, recordedAt: clock.now
        )
        var transaction = DiaryTransaction(operationID: operationID, action: .recordDose)
        try transaction.create(dose)
        return transaction
    }

    // MARK: Changing an answer

    /// Changes amount, time or status of a recorded dose. Stock and nutrient totals follow, because they are read
    /// from the events. `nil` arguments keep what is there; pass an empty text to clear a reason or note. `part`
    /// belongs to `instant`: a new time without it is exact.
    public func correct(
        _ doseID: UUID, to answer: DoseAnswer? = nil, at instant: Date? = nil, part: DosePart? = nil,
        reason: String? = nil, note: String? = nil, expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> DiaryTransaction {
        let stored = try dose(doseID, expecting: revision)
        var dose = stored.value
        if let answer {
            if dose.planned == nil, answer.name != "taken" { throw DoseError.notPlanned(doseID) }
            let outcome = try outcome(of: answer, planned: dose.planned?.units)
            dose.status = outcome.status
            dose.units = outcome.units
        }
        if let instant { (dose.instant, dose.part, dose.zoneID) = (try checked(instant), part, zoneID) }
        if let reason { dose.reason = reason.isEmpty ? nil : reason }
        if let note { dose.note = note.isEmpty ? nil : note }
        guard dose != stored.value else { throw DoseError.nothingToChange }
        var transaction = DiaryTransaction(operationID: operationID, action: .correctDose)
        try transaction.update(dose, expecting: stored.revision)
        return transaction
    }

    /// Takes an answer back, however old it is. The planned dose is open again and the units are back in stock.
    /// For the last action, undoing its operation does the same.
    public func withdraw(
        _ doseID: UUID, expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> DiaryTransaction {
        let stored = try dose(doseID, expecting: revision)
        var transaction = DiaryTransaction(operationID: operationID, action: .withdrawDose)
        try transaction.delete(stored)
        if let occurrenceID = stored.value.planned?.occurrenceID,
           let occurrence = try reader.find(Occurrence.self, occurrenceID), occurrence.value.doseID == doseID {
            var reopened = occurrence.value
            reopened.doseID = nil
            try transaction.update(reopened, expecting: occurrence.revision)
        }
        return transaction
    }

    /// Marks a recorded dose as the same one Apple Health has. Nothing is added: amount, stock and nutrients stay.
    /// `nil` when the two are already linked.
    public func link(
        _ doseID: UUID, toAppleDose externalID: String, operationID: UUID = UUID()
    ) throws -> DiaryTransaction? {
        let stored = try dose(doseID, expecting: nil)
        if stored.value.externalID == externalID { return nil }
        if stored.value.externalID != nil { throw DoseError.alreadyLinked(doseID) }
        if let holder = try holder(of: externalID, productID: stored.value.productID) {
            throw DoseError.alreadyLinked(holder.id)
        }
        var linked = stored.value
        linked.externalID = externalID
        var transaction = DiaryTransaction(operationID: operationID, action: .linkHealthMedication)
        try transaction.update(linked, expecting: stored.revision)
        return transaction
    }

    private func dose(_ id: UUID, expecting revision: Int?) throws -> Versioned<DoseEvent> {
        guard let stored = try reader.find(DoseEvent.self, id) else { throw DoseError.unknownDose(id) }
        if let revision, stored.revision != revision {
            throw StoreError.conflict(stored.value.key, expected: revision, actual: stored.revision)
        }
        return stored
    }

    private func unclaimedAppleDose(_ trigger: DoseTrigger, productID: UUID) throws -> String? {
        guard case .appleHealth(let externalID) = trigger else { return nil }
        if let holder = try holder(of: externalID, productID: productID) { throw DoseError.alreadyLinked(holder.id) }
        return externalID
    }

    private func holder(of externalID: String, productID: UUID) throws -> DoseEvent? {
        try reader.fetch(DoseEvent.self, RecordQuery(group: productID)).first { $0.value.externalID == externalID }?.value
    }
}

// MARK: - Alerts

/// What to do after someone touched an alert.
public enum ReminderOutcome: Sendable, Equatable {
    /// Dismissed, or answered already. Neither is an intake.
    case nothing
    /// Show the in-app list.
    case showList
    /// Show this dose, with the tapped button preselected. Nothing is recorded yet.
    case open(DosePrompt, action: ReminderAction)
    /// Apply this. Repeating it is harmless.
    case apply(DiaryTransaction)
    /// Open the review with the reason. An alert from an earlier schedule never records a dose.
    case refused(DoseError)
}

extension DoseRecorder {
    /// Handles a response exactly as the system delivered it. "Taken" and "Skip" record directly only when the person
    /// allowed that, saw on the alert which product it is about, and the dose is not from a finished day. Otherwise they
    /// open the dose with its product, amount and last intake.
    public func respond(to response: ReminderResponse, preferences: ReminderPreferences) throws -> ReminderOutcome {
        do {
            let intent = try ReminderIntent(response)
            guard intent.action != .dismiss else { return .nothing }
            guard case .dose(let id) = intent.target else { return .showList }
            let isAnswered = try openOccurrence(id) == nil
            let prompt = try prompt(for: id)

            switch intent.action {
            case .snooze:
                if isAnswered { return .nothing }
                try intent.check(against: prompt.occurrence)
                let alert = clock.now.addingTimeInterval(Double(preferences.snoozeMinutes) * 60)
                return try snooze(id, until: alert, via: .notification(intent)).map(ReminderOutcome.apply) ?? .nothing
            case .taken, .skip:
                guard preferences.recordsDirectly else { return .open(prompt, action: intent.action) }
                if isAnswered { return .nothing }
                try intent.check(against: prompt.occurrence)
                // Yesterday's alert can still be in the list next to the one of today, and they look the same.
                guard let occurrence = prompt.occurrence, intent.names(prompt.product.label, units: occurrence.units),
                      !occurrence.isPast(at: clock.now, overdueAfterMinutes: preferences.overdueAfterMinutes) else {
                    return .open(prompt, action: intent.action)
                }
                return try record(
                    intent.action == .taken ? .taken() : .skipped, for: id, via: .notification(intent)
                ).map(ReminderOutcome.apply) ?? .nothing
            case .open, .dismiss:
                return .open(prompt, action: .open)
            }
        } catch let error as DoseError {
            return .refused(error)
        }
    }
}

extension ReminderPreferences {
    /// Without the name, two alerts of one hour look the same, and "Taken" would be a guess about the product.
    public var recordsDirectly: Bool { recordsFromNotification && showsNamesOnLockScreen }
}

extension DoseAnswer {
    /// Stable name for operation identities. The amount is left out on purpose: two taps that differ only in the
    /// amount still answer the same dose.
    fileprivate var name: String {
        switch self {
        case .taken: "taken"
        case .skipped: "skipped"
        case .unknown: "unknown"
        }
    }
}
