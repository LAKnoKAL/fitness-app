import Foundation

public enum MedicationError: Error, Sendable, Hashable {
    case unknownProduct(UUID)
    case unknownSchedule(UUID)
    /// Take the product out of the archive before planning doses for it.
    case archivedProduct(UUID)
    case invalidProduct([MedicationProduct.Problem])
    /// The schedule cannot be followed as written. It is refused, never adjusted.
    case invalidSchedule([ScheduleProblem])
    /// The dose of a one-time plan has its answer already. Asking for another time would be asking for a second dose.
    case alreadyRecorded
    case invalidStock(StockEntry.Change)
    /// Morning comes before midday, and midday before evening.
    case hoursOutOfOrder
    /// Another product is already connected to this Apple Health medication.
    case alreadyLinked(productID: UUID)
    case nothingToChange
}

/// Plans changes to products, schedules and stock. Like `DiaryEditor`, it reads and returns transactions; it
/// never writes. No transaction carries a product name, because the operation journal must not reveal one.
public struct MedicationEditor {
    public let reader: RecordReading
    public let clock: TimeSource
    /// Current zone of the phone, for schedules that follow it.
    public let deviceZone: TimeZone

    public init(reader: RecordReading, clock: TimeSource, deviceZone: TimeZone) {
        self.reader = reader
        self.clock = clock
        self.deviceZone = deviceZone
    }

    private var planner: OccurrencePlanner {
        OccurrencePlanner(reader: reader, clock: clock, deviceZone: deviceZone)
    }

    // MARK: Products

    /// Adds a product or saves a new version of its label. Doses recorded earlier keep the label they had.
    public func save(
        _ product: MedicationProduct, expecting revision: Int? = nil, operationID: UUID = UUID()
    ) throws -> DiaryTransaction {
        guard product.problems.isEmpty else { throw MedicationError.invalidProduct(product.problems) }
        var transaction = DiaryTransaction(operationID: operationID, action: .saveProduct)
        guard let current = try reader.find(MedicationProduct.self, product.id) else {
            try transaction.create(product)
            return transaction
        }
        guard current.value != product else { throw MedicationError.nothingToChange }
        try transaction.update(product, expecting: revision ?? current.revision)
        return transaction
    }

    /// Puts a product away and stops its schedules. History stays.
    public func archive(_ productID: UUID, operationID: UUID = UUID()) throws -> DiaryTransaction {
        let product = try self.product(productID)
        guard !product.value.isArchived else { throw MedicationError.nothingToChange }
        let now = clock.now
        var transaction = DiaryTransaction(operationID: operationID, action: .archiveProduct)
        var archived = product.value
        archived.isArchived = true
        try transaction.update(archived, expecting: product.revision)
        let schedules = Dictionary(
            grouping: try reader.fetch(ScheduleRevision.self, RecordQuery(group: productID)), by: \.value.scheduleID
        )
        let recent = try planner.recentOccurrences(now: now)
        for (scheduleID, revisions) in schedules.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            try close(revisions, scheduleID: scheduleID, recent: recent[scheduleID] ?? [], now: now, in: &transaction)
        }
        return transaction
    }

    private func product(_ id: UUID) throws -> Versioned<MedicationProduct> {
        guard let product = try reader.find(MedicationProduct.self, id) else { throw MedicationError.unknownProduct(id) }
        return product
    }

    // MARK: Schedules

    /// Starts a schedule for a product.
    public func addSchedule(
        _ plan: SchedulePlan, productID: UUID, scheduleID: UUID = UUID(), operationID: UUID = UUID()
    ) throws -> PlanChange {
        try save(plan, productID: productID, scheduleID: scheduleID, stored: [], from: clock.now, operationID)
    }

    /// Replaces a plan from now on, or from the first minute of tomorrow while today goes on as planned. Keep the
    /// identifiers of slots that only change their time or amount: a slot that was already due or answered today is
    /// not planned a second time. Doses that disappear without a replacement on the same day are in `moves` with no
    /// `after`, and the person should see them before confirming.
    public func editSchedule(
        _ scheduleID: UUID, to plan: SchedulePlan, startingTomorrow: Bool = false, operationID: UUID = UUID()
    ) throws -> PlanChange {
        // Deleted versions count too: their numbers and identities are used up.
        let all = try reader.fetch(
            ScheduleRevision.self, RecordQuery(linkedTo: scheduleID, includeDeleted: true)
        )
        guard let latest = all.filter({ !$0.isDeleted }).max(by: { $0.value.revision < $1.value.revision }) else {
            throw MedicationError.unknownSchedule(scheduleID)
        }
        let isRunning = latest.value.effectiveUntil.map { $0 > clock.now } ?? true
        if latest.value.plan == plan, isRunning { throw MedicationError.nothingToChange }
        let start = startingTomorrow ? try startOfTomorrow(for: plan, after: all.filter { !$0.isDeleted }.map(\.value)) : clock.now
        return try save(
            plan, productID: latest.value.productID, scheduleID: scheduleID, stored: all, from: start, operationID
        )
    }

    /// When a plan that leaves today alone takes over: after midnight on its own clock and on the phone, which can differ
    /// on a trip, and after the last dose that today still has.
    private func startOfTomorrow(for plan: SchedulePlan, after revisions: [ScheduleRevision]) throws -> Date {
        let now = clock.now, open = try planner.recentOccurrences(now: now)[revisions[0].scheduleID, default: []].map(\.value).filter(\.isOpen)
        let phone = ReportingCalendar(zoneID: deviceZone.identifier), today = phone.localDate(of: now)
        let own = ReportingCalendar(zoneID: planner.plannedZone(for: plan, after: revisions, open: open, now: now).identifier)
        let last = open.filter { $0.slot.date <= today }.map { $0.instant.addingTimeInterval(1) }
        return ([own, phone].map { $0.startOfDay($0.localDate(of: now).adding(days: 1)) } + last).reduce(now, max)
    }

    private func save(
        _ plan: SchedulePlan, productID: UUID, scheduleID: UUID, stored: [Versioned<ScheduleRevision>], from start: Date,
        _ operationID: UUID
    ) throws -> PlanChange {
        guard try !product(productID).value.isArchived else { throw MedicationError.archivedProduct(productID) }
        guard plan.problems.isEmpty else { throw MedicationError.invalidSchedule(plan.problems) }
        let now = clock.now, recent = try planner.recentOccurrences(now: now)[scheduleID] ?? []
        var transaction = DiaryTransaction(operationID: operationID, action: .saveSchedule)
        let changes = try append(
            plan, productID: productID, scheduleID: scheduleID, stored: stored, from: start, now: now, recent: recent,
            isRequested: true, to: &transaction
        )
        // "Once, today, in the morning" saved at noon. Nothing would ever ring, and nobody would notice.
        if changes.upcoming(from: recent, after: now).isEmpty, plan.recurrence != .asNeeded, stored.isEmpty || plan.recurrence.isOnce {
            if case .once(let day) = plan.recurrence, recent.contains(where: { $0.value.slot.date == day && $0.value.doseID != nil }) {
                throw MedicationError.alreadyRecorded
            }
            throw MedicationError.invalidSchedule([.neverHappens])
        }
        let pauses = stored.filter { !$0.isDeleted }.max { $0.value.revision < $1.value.revision }?.value.pauses ?? []
        return PlanChange(
            transaction: transaction, moves: changes.moves.filter { ($0.before ?? $0.after)?.instant ?? now >= now },
            kept: changes.kept(from: recent, now: now), upcoming: changes.upcoming(from: recent, after: now, pauses: pauses)
        )
    }

    /// Adds the next version of a schedule and what it does to planned doses.
    @discardableResult
    private func append(
        _ plan: SchedulePlan, productID: UUID, scheduleID: UUID, stored: [Versioned<ScheduleRevision>], from start: Date,
        now: Date, recent: [Versioned<Occurrence>], isRequested: Bool, to transaction: inout DiaryTransaction
    ) throws -> OccurrenceChanges {
        let previous = stored.filter { !$0.isDeleted }
        // On a trip nobody has answered yet, the doses are at home, and so is their next version.
        let zone = plan.zone == .followLocal
            ? planner.plannedZone(for: plan, after: previous.map(\.value), open: recent.map(\.value), now: now) : deviceZone
        let next = ScheduleRevision(
            scheduleID: scheduleID, revision: (stored.map(\.value.revision).max() ?? 0) + 1, productID: productID,
            effectiveFrom: start, zoneID: zone.identifier, plan: plan,
            // An edit does not end a pause. Only the person does.
            pauses: previous.max { $0.value.revision < $1.value.revision }?.value.pauses ?? []
        )
        let revisions = try end(previous, at: start, in: &transaction) + [next]
        try transaction.create(next)
        let changes = try planner.changes(
            for: revisions, scheduleID: scheduleID, recent: recent, now: now, isRequested: isRequested
        )
        try changes.append(to: &transaction)
        return changes
    }

    /// Moves morning, midday and evening to other hours. Every running schedule that names a part of the day gets a
    /// new version in the same operation, so one undo takes back everything. Exact times stay as they are, and so does
    /// a dose of today whose new hour is already over.
    public func changeHours(
        _ change: (inout ReminderPreferences) -> Void, operationID: UUID = UUID()
    ) throws -> DiaryTransaction {
        let now = clock.now, stored = try reader.find(Preferences.self, Preferences.recordID)
        let current = stored?.value ?? Preferences()
        var preferences = current
        change(&preferences.reminders)
        let hours = preferences.reminders
        guard hours.morning < hours.midday, hours.midday < hours.evening else { throw MedicationError.hoursOutOfOrder }
        guard preferences != current else { throw MedicationError.nothingToChange }
        var transaction = DiaryTransaction(operationID: operationID, action: .savePreferences)
        if let stored {
            try transaction.update(preferences, expecting: stored.revision)
        } else {
            try transaction.create(preferences)
        }
        // Deleted versions count too: their numbers and identities are used up.
        let all = Dictionary(
            grouping: try reader.fetch(ScheduleRevision.self, RecordQuery(includeDeleted: true)), by: \.value.scheduleID
        )
        let running = ScheduleRevision.running(in: all.values.joined().filter { !$0.isDeleted }.map(\.value), at: now)
        let recent = try planner.recentOccurrences(now: now)
        for revision in running {
            var plan = revision.plan
            for index in plan.slots.indices {
                if let part = plan.slots[index].part { plan.slots[index].time = hours.time(of: part) }
            }
            guard plan != revision.plan else { continue }
            guard plan.problems.isEmpty else { throw MedicationError.invalidSchedule(plan.problems) }
            try append(
                plan, productID: revision.productID, scheduleID: revision.scheduleID, stored: all[revision.scheduleID] ?? [],
                // An edit that starts tomorrow still does.
                from: max(now, revision.effectiveFrom), now: now, recent: recent[revision.scheduleID] ?? [],
                isRequested: false, to: &transaction
            )
        }
        return transaction
    }

    /// Ends a schedule now. Doses ahead are cancelled, and earlier ones stay as they are.
    public func stopSchedule(_ scheduleID: UUID, operationID: UUID = UUID()) throws -> DiaryTransaction {
        let now = clock.now
        var transaction = DiaryTransaction(operationID: operationID, action: .stopSchedule)
        try close(
            try revisions(of: scheduleID), scheduleID: scheduleID,
            recent: try planner.recentOccurrences(now: now)[scheduleID] ?? [], now: now, in: &transaction
        )
        guard !transaction.isEmpty else { throw MedicationError.nothingToChange }
        return transaction
    }

    /// Suspends a schedule from now until `end`, or until it is resumed. Paused doses stay visible, have no alert
    /// and do not count toward adherence.
    public func pauseSchedule(
        _ scheduleID: UUID, until end: Date? = nil, operationID: UUID = UUID()
    ) throws -> DiaryTransaction {
        let now = clock.now
        return try editPauses(of: scheduleID, now: now, action: .pauseSchedule, operationID) { pauses in
            guard end.map({ $0 > now }) ?? true, !pauses.contains(where: { $0.contains(now) }) else { return }
            pauses.append(SchedulePause(start: now, end: end))
        }
    }

    public func resumeSchedule(_ scheduleID: UUID, operationID: UUID = UUID()) throws -> DiaryTransaction {
        let now = clock.now
        return try editPauses(of: scheduleID, now: now, action: .resumeSchedule, operationID) { pauses in
            for index in pauses.indices where pauses[index].contains(now) { pauses[index].end = now }
        }
    }

    private func editPauses(
        of scheduleID: UUID, now: Date, action: OperationAction, _ operationID: UUID,
        _ edit: (inout [SchedulePause]) -> Void
    ) throws -> DiaryTransaction {
        var transaction = DiaryTransaction(operationID: operationID, action: action)
        for item in try revisions(of: scheduleID) where item.value.effectiveUntil.map({ $0 > now }) ?? true {
            var changed = item.value
            edit(&changed.pauses)
            if changed != item.value { try transaction.update(changed, expecting: item.revision) }
        }
        guard !transaction.isEmpty else { throw MedicationError.nothingToChange }
        return transaction
    }

    private func revisions(of scheduleID: UUID) throws -> [Versioned<ScheduleRevision>] {
        let found = try reader.fetch(ScheduleRevision.self, RecordQuery(linkedTo: scheduleID))
        guard !found.isEmpty else { throw MedicationError.unknownSchedule(scheduleID) }
        return found
    }

    /// Ends every version that is still in force and returns all of them as they will be.
    private func end(
        _ revisions: [Versioned<ScheduleRevision>], at now: Date, in transaction: inout DiaryTransaction
    ) throws -> [ScheduleRevision] {
        try revisions.map { item in
            guard item.value.effectiveUntil.map({ $0 > now }) ?? true else { return item.value }
            var ended = item.value
            ended.effectiveUntil = now
            try transaction.update(ended, expecting: item.revision)
            return ended
        }
    }

    private func close(
        _ revisions: [Versioned<ScheduleRevision>], scheduleID: UUID, recent: [Versioned<Occurrence>], now: Date,
        in transaction: inout DiaryTransaction
    ) throws {
        let ended = try end(revisions, at: now, in: &transaction)
        var changes = try planner.changes(for: ended, scheduleID: scheduleID, recent: recent, now: now, isRequested: true)
        // A dose that is due stays in the list. Its alert that was put off ends with the schedule.
        let closed = Set(changes.updates.map(\.after.id))
        for item in recent where item.value.isOpen && !closed.contains(item.id) && item.value.snoozedUntil.map({ $0 > now }) == true {
            var silent = item.value
            silent.snoozedUntil = nil
            changes.updates.append((item, silent))
        }
        try changes.append(to: &transaction)
    }

    // MARK: Apple Health

    /// Connects a product to an Apple Health medication after the person confirmed they are the same, or removes
    /// the connection with `nil`. It only allows reading: nothing is written back to Health.
    public func link(
        _ productID: UUID, toAppleMedication medicationID: String?, operationID: UUID = UUID()
    ) throws -> DiaryTransaction {
        try editLink(of: productID, action: medicationID == nil ? .unlinkHealthMedication : .linkHealthMedication, operationID) { current in
            guard let medicationID else { return nil }
            let others = try reader.fetch(MedicationProduct.self, .all).map(\.value)
            if let holder = others.first(where: { $0.id != productID && $0.healthLink?.medicationID == medicationID }) {
                throw MedicationError.alreadyLinked(productID: holder.id)
            }
            return current?.medicationID == medicationID ? current : AppleHealthLink(medicationID: medicationID)
        }
    }

    /// Remembers that the person does not want this Apple dose here, so it is not proposed again.
    public func declineAppleDose(
        _ doseID: String, productID: UUID, operationID: UUID = UUID()
    ) throws -> DiaryTransaction {
        try editLink(of: productID, action: .declineHealthDose, operationID) { $0?.declining(doseID) }
    }

    private func editLink(
        of productID: UUID, action: OperationAction, _ operationID: UUID,
        _ edit: (AppleHealthLink?) throws -> AppleHealthLink?
    ) throws -> DiaryTransaction {
        let product = try self.product(productID)
        var changed = product.value
        changed.healthLink = try edit(changed.healthLink)
        guard changed != product.value else { throw MedicationError.nothingToChange }
        var transaction = DiaryTransaction(operationID: operationID, action: action)
        try transaction.update(changed, expecting: product.revision)
        return transaction
    }

    // MARK: Stock

    /// Counts, refills and corrections. Taken doses are subtracted when stock is read, never entered here.
    public func addStock(_ entry: StockEntry, operationID: UUID = UUID()) throws -> DiaryTransaction {
        _ = try product(entry.productID)
        guard entry.isPossible else { throw MedicationError.invalidStock(entry.change) }
        var transaction = DiaryTransaction(operationID: operationID, action: .adjustStock)
        try transaction.create(entry)
        return transaction
    }
}
