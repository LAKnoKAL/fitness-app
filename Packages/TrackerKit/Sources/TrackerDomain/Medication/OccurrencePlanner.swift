import Foundation

/// One dose before and after a change. `before` is `nil` for a new dose, `after` for one that disappears.
public struct DoseMove: Sendable, Hashable, Identifiable {
    public let slot: DoseSlotKey
    public let before: Occurrence?
    public let after: Occurrence?
    public var id: DoseSlotKey { slot }
}

/// A prepared schedule or travel change with everything the confirmation screen shows. Nothing is stored until
/// `transaction` is applied.
public struct PlanChange: Sendable, Equatable {
    public let transaction: DiaryTransaction
    /// Doses that change, in time order. Answered and past doses are never among them.
    public let moves: [DoseMove]
    /// Doses that stay as they are although the change asks for something else today: due or answered before an edit, or
    /// at an hour that is already over on the clock of a place further east.
    public let kept: [Occurrence]
    /// The next few doses after the change.
    public let upcoming: [Occurrence]
}

/// Keeps stored occurrences in line with the schedules.
///
/// The one rule everything here serves: a slot has at most one dose per planned date. A dose that is answered or
/// already due keeps its place, so editing a schedule at noon can never add a second dose for the morning.
public struct OccurrencePlanner {
    /// Longer than a month, so a phone that stays untouched for weeks still has doses to remind about.
    public static let horizonDays = 35
    /// A rare dose is planned ahead even when it lies beyond the horizon.
    static let minimumUpcoming = 2

    public let reader: RecordReading
    public let clock: TimeSource
    public let deviceZone: TimeZone

    public init(reader: RecordReading, clock: TimeSource, deviceZone: TimeZone) {
        self.reader = reader
        self.clock = clock
        self.deviceZone = deviceZone
    }

    /// Plans what is missing up to the horizon, including days on which the app was never opened, and closes
    /// doses whose schedule no longer applies. Returns `nil` when everything is in place. Run it at launch, after
    /// an undo or a restore, and before reminders are reconciled.
    public func refresh(operationID: UUID = UUID()) throws -> DiaryTransaction? {
        let now = clock.now
        // Undoing "add product" can leave its schedule behind. Nothing may be due for a product that is gone.
        let inUse = Set(try reader.fetch(MedicationProduct.self, .all).filter { !$0.value.isArchived }.map(\.id))
        let stored = try reader.fetch(ScheduleRevision.self, RecordQuery(includeDeleted: true))
        let revisions = Dictionary(grouping: stored.filter { !$0.isDeleted }.map(\.value), by: \.scheduleID)
        var recent = try recentOccurrences(now: now)
        // Undoing an import can take a whole schedule away, and months of doses may have been filled in for it.
        for id in Set(stored.map(\.value.scheduleID)) where revisions[id] == nil {
            recent[id] = try reader.fetch(
                Occurrence.self, RecordQuery(linkedTo: id, statuses: [Occurrence.Standing.active.rawValue])
            )
        }
        var changes = OccurrenceChanges()
        for id in Set(revisions.keys).union(recent.keys).sorted(by: { $0.uuidString < $1.uuidString }) {
            let versions = revisions[id] ?? []
            changes.merge(try self.changes(
                for: versions, isInUse: versions.contains { inUse.contains($0.productID) }, scheduleID: id,
                recent: recent[id] ?? [], now: now
            ))
        }
        guard !changes.isEmpty else { return nil }
        var transaction = DiaryTransaction(
            operationID: operationID, action: .planOccurrences, isUserVisible: false
        )
        try changes.append(to: &transaction)
        return transaction
    }

    /// Open doses ahead whose wall time means another moment in the phone's current zone. `nil` when there is
    /// nothing to ask. Until the change is confirmed, doses stay at the times they had.
    public func travelChange(operationID: UUID = UUID()) throws -> PlanChange? {
        let now = clock.now
        let following = Dictionary(
            grouping: try reader.fetch(ScheduleRevision.self, .all).map(\.value)
                .filter { $0.plan.zone == .followLocal },
            by: \.scheduleID
        ).mapValues { Set($0.map(\.revision)) }
        let ahead = try reader.fetch(Occurrence.self, RecordQuery(instants: now..<Date.distantFuture)).filter {
            $0.value.isOpen && $0.value.instant > now
                && following[$0.value.slot.scheduleID]?.contains($0.value.revision) == true
        }
        var changes = OccurrenceChanges(), kept: [Occurrence] = []
        for item in ahead {
            switch destination(of: item.value, now: now) {
            case .same: break
            case .over: kept.append(item.value)
            case .moved(let moved): changes.updates.append((item, moved))
            }
        }
        guard !changes.isEmpty else { return nil }
        var transaction = DiaryTransaction(operationID: operationID, action: .planOccurrences)
        try changes.append(to: &transaction)
        return PlanChange(
            transaction: transaction, moves: changes.moves, kept: kept, upcoming: changes.upcoming(from: ahead, after: now)
        )
    }

    private enum Destination {
        case same, moved(Occurrence)
        /// Further east the local hour of the dose is already over today. Moved there it would never ring, so it stays.
        case over
    }

    /// Where the phone's current zone puts a dose that is still ahead.
    private func destination(of occurrence: Occurrence, now: Date) -> Destination {
        let moved = occurrence.moved(to: deviceZone)
        if moved.instant == occurrence.instant { return .same }
        return moved.instant > now ? .moved(moved) : .over
    }

    // MARK: Reconciling one schedule

    private static func date(of instant: Date, in zone: TimeZone) -> LocalDate {
        ReportingCalendar(zoneID: zone.identifier).localDate(of: instant)
    }

    /// Two days back cover every zone the phone may have crossed since yesterday.
    private func recentStart(_ now: Date) -> LocalDate { Self.date(of: now, in: deviceZone).adding(days: -2) }

    /// Stored occurrences from the last days onwards by schedule.
    func recentOccurrences(now: Date) throws -> [UUID: [Versioned<Occurrence>]] {
        let start = recentStart(now)
        let query = RecordQuery(days: DayRange(start: start, end: start.adding(days: 40_000)))
        return Dictionary(grouping: try reader.fetch(Occurrence.self, query), by: \.value.slot.scheduleID)
    }

    /// Compares what a schedule asks for with what is stored. `revisions` are all its versions, and may contain some
    /// that are not stored yet, which is how an edit is previewed. Nothing is planned for a product that is not in use.
    /// `isRequested` is true when the person changes or stops the schedule and sees what that does: only then may a
    /// dose ahead be given up without a replacement.
    func changes(
        for revisions: [ScheduleRevision], isInUse: Bool = true, scheduleID: UUID, recent: [Versioned<Occurrence>],
        now: Date, isRequested: Bool = false
    ) throws -> OccurrenceChanges {
        let windows = isInUse ? ScheduleWindow.windows(of: revisions) : []
        let versions = Dictionary(revisions.map { ($0.revision, $0.plan) }, uniquingKeysWith: { first, _ in first })
        // The version that planned it was undone, or was over before the day of the dose. The second happens when a newer
        // version comes with an import, after this phone had planned weeks ahead with the old one. Such a dose holds no slot
        // and is closed, also when it is due.
        func isLeftBehind(_ occurrence: Occurrence) -> Bool {
            guard occurrence.isOpen else { return false }
            guard versions[occurrence.revision] != nil else { return true }
            guard let next = windows.first(where: { $0.revision.revision > occurrence.revision }) else { return false }
            // A version that starts at midnight leaves the day before it alone.
            let lastDay = ReportingCalendar(zoneID: occurrence.zoneID).localDate(of: next.start.addingTimeInterval(-1))
            return occurrence.slot.date > lastDay
        }

        var stored = recent
        var start: LocalDate? = recentStart(now)
        // Versions that ended earlier were planned to their end. One that ends right now may have fallen behind.
        let running = windows.filter { $0.end.map { $0 >= now } ?? true }
        // Doses left behind can go back further than the last days. An edit made here closes its own and leaves none.
        if try recent.contains(where: { isLeftBehind($0.value) && (!isRequested || versions[$0.value.revision] == nil) })
            || running.contains(where: { try hasGap(in: $0, before: recentStart(now), revisions: revisions) }) {
            stored = try reader.fetch(Occurrence.self, RecordQuery(linkedTo: scheduleID))
            start = nil
        }
        let known = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let active = stored.filter { $0.value.standing == .active }

        // Doses that are already due keep their slot, and an answered dose keeps it in any case.
        var claims: [DoseSlotKey: UUID] = [:]
        for item in active where item.value.instant <= now && !isLeftBehind(item.value) { claims[item.value.slot] = item.id }
        for item in active where item.value.doseID != nil { claims[item.value.slot] = item.id }

        var changes = OccurrenceChanges()
        for window in windows {
            let zone = plannedZone(for: window.revision.plan, after: revisions, open: active.map(\.value), now: now)
            let horizon = Self.date(of: now, in: zone).adding(days: Self.horizonDays)
            var doses = window.doses(from: start, through: horizon, in: zone)
            if window.isOpen(at: now), doses.count(where: { $0.instant > now }) < Self.minimumUpcoming {
                doses += window.next(Self.minimumUpcoming, after: now, in: zone).filter { !doses.contains($0) }
            }
            for dose in doses {
                let occurrence = Occurrence(dose, revision: window.revision)
                guard claims[occurrence.slot, default: occurrence.id] == occurrence.id else { continue }
                guard let existing = known[occurrence.id] else {
                    claims[occurrence.slot] = occurrence.id
                    changes.created.append(occurrence)
                    continue
                }
                let isClosed = existing.value.standing != .active
                // Two phones can give one number to different versions, and an import replaces the one here. Doses ahead
                // follow. One that is due, or whose new hour is over, stays as it was.
                if existing.value.doseID == nil, !existing.value.isSameDose(as: occurrence),
                   isClosed || min(existing.value.instant, occurrence.instant) > now {
                    claims[occurrence.slot] = occurrence.id
                    changes.updates.append((existing, occurrence))
                    continue
                }
                // The stored moment decides whether the dose belongs here. The one worked out just now may be off by
                // the distance the phone has travelled.
                guard window.contains(existing.value.instant) else { continue }
                claims[occurrence.slot] = occurrence.id
                if isClosed {
                    // An undo brought back a version of the schedule whose doses were closed in the meantime.
                    var reopened = existing.value
                    reopened.standing = .active
                    changes.updates.append((existing, reopened))
                }
            }
        }

        let isRunning = windows.last?.isOpen(at: now) == true, rewritten = Set(changes.updates.map(\.after.id))
        for item in active where item.value.isOpen && !rewritten.contains(item.id) {
            let slot = item.value.slot, isLeftBehind = isLeftBehind(item.value)
            guard item.value.instant > now || isLeftBehind else { continue }
            let isAskedFor = versions[item.value.revision]?.slot(slot.slotID, on: slot.date) != nil
            let isPlanned = windows.first { $0.revision.revision == item.value.revision }?.contains(item.value.instant) == true
            // It was answered early when the schedule changed, and the answer has been taken back since. Or the hour of
            // its part of the day has moved to one that is over today. Nobody was told that this dose goes, so it stays.
            let isUnannounced = !isRequested && isRunning
            if isAskedFor, !isLeftBehind, isPlanned || isUnannounced, claims[slot, default: item.id] == item.id { continue }
            let isReplaced = windows.contains {
                ($0.revision.revision > item.value.revision || isLeftBehind) && $0.contains(item.value.instant)
            }
            var closed = item.value
            closed.standing = isReplaced ? .superseded : .cancelled
            changes.updates.append((item, closed))
        }
        return changes
    }

    /// True when the app stayed closed for longer than the horizon. Doses are always planned without holes, so
    /// it is enough to look for the last one that should exist before `day`.
    private func hasGap(in window: ScheduleWindow, before day: LocalDate, revisions: [ScheduleRevision]) throws -> Bool {
        let zone = window.revision.plan.timeZone(device: deviceZone)
        let lastDay = window.end.map { min(day.adding(days: -1), Self.date(of: $0, in: zone)) } ?? day.adding(days: -1)
        var cursor = window.revision.plan.previousDay(onOrBefore: lastDay)
        while let date = cursor {
            let doses = window.revision.plan.doses(on: date, in: zone)
            if let dose = doses.last(where: window.covers) {
                // After a mid-day edit the slot belongs to an earlier version on that date.
                let slot = DoseSlotKey(
                    scheduleID: window.revision.scheduleID, slotID: dose.slot.id, date: dose.date
                )
                return try !revisions.contains {
                    try reader.find(Occurrence.self, Occurrence.id(slot, revision: $0.revision))?.value.standing == .active
                }
            }
            if doses.allSatisfy({ $0.instant < window.start }) { return false }
            cursor = window.revision.plan.previousDay(onOrBefore: date.adding(days: -1))
        }
        return false
    }

    /// While travel waits for confirmation, new doses keep using the zone of the ones already planned. Otherwise
    /// the far end of the plan would move without anyone agreeing to it, and so would all of it with an edit or a new hour.
    /// `revisions` are the versions so far. One that was tied to a clock has no say: giving that up is a wish for the clock
    /// of the phone.
    func plannedZone(for plan: SchedulePlan, after revisions: [ScheduleRevision], open: [Occurrence], now: Date) -> TimeZone {
        guard plan.zone == .followLocal else { return plan.timeZone(device: deviceZone) }
        let following = Set(revisions.filter { $0.plan.zone == .followLocal }.map(\.revision))
        let unconfirmed = open.filter {
            guard following.contains($0.revision), $0.isOpen, $0.instant > now,
                  case .moved = destination(of: $0, now: now) else { return false }
            return true
        }.max { $0.instant < $1.instant }
        return unconfirmed.flatMap { TimeZone(identifier: $0.zoneID) } ?? deviceZone
    }
}

extension StoreEngine {
    /// Planning done while a change to a schedule was in force that has just been undone, newest first. Doses are planned
    /// in operations of their own, so "undo import" leaves them behind. Undo these as well, then plan again. One that
    /// cannot be undone because a dose in it was answered is left to `OccurrencePlanner.refresh`.
    public func planningToTakeBack() throws -> [UUID] {
        // Planning runs right after the undo, or when the app is opened next. Other services may have saved something.
        let latest = try operations(limit: 10)
        guard let newest = latest.first,
              let undo = latest.first(where: { $0.action == .undo && $0.touches.contains { $0.key.kind == .schedule } }),
              let undone = try undo.undoes.flatMap(operation) else { return [] }
        return try operations(limit: newest.sequence - undone.sequence)
            // A trip that the person confirmed is no bookkeeping.
            .filter { $0.action == .planOccurrences && !$0.isUserVisible && $0.undoneBy == nil && $0.sequence < undo.sequence }
            .map(\.id)
    }
}

/// Occurrence writes collected before they go into one transaction.
struct OccurrenceChanges {
    var created: [Occurrence] = []
    var updates: [(before: Versioned<Occurrence>, after: Occurrence)] = []

    var isEmpty: Bool { created.isEmpty && updates.isEmpty }

    mutating func merge(_ other: OccurrenceChanges) {
        created += other.created
        updates += other.updates
    }

    func append(to transaction: inout DiaryTransaction) throws {
        for occurrence in created { try transaction.create(occurrence) }
        for (before, after) in updates { try transaction.update(after, expecting: before.revision) }
    }

    /// Next open doses once the changes are applied to `stored`, without the ones that fall into a pause.
    func upcoming(
        _ count: Int = 5, from stored: [Versioned<Occurrence>], after now: Date, pauses: [SchedulePause] = []
    ) -> [Occurrence] {
        let replaced = Dictionary(updates.map { ($0.after.id, $0.after) }, uniquingKeysWith: { first, _ in first })
        let result = stored.map { replaced[$0.id] ?? $0.value } + created
        return Array(result.filter { dose in dose.isOpen && dose.instant > now && !pauses.contains { $0.contains(dose.instant) } }
            .sorted { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }.prefix(count))
    }

    /// Doses of today that were due or answered before the change, and therefore keep the plan they had.
    func kept(from stored: [Versioned<Occurrence>], now: Date) -> [Occurrence] {
        let changed = Set(updates.map(\.after.id))
        return stored.filter { !changed.contains($0.id) }.map(\.value).filter {
            $0.standing == .active && ($0.instant <= now || $0.doseID != nil)
                && ReportingCalendar(zoneID: $0.zoneID).localDate(of: now) == $0.slot.date
        }.sorted { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) }
    }

    /// Pairs what closes with what opens in the same slot, so a changed time reads as one move.
    var moves: [DoseMove] {
        var pairs: [DoseSlotKey: (before: Occurrence?, after: Occurrence?)] = [:]
        for (before, after) in updates {
            if before.value.standing == .active { pairs[after.slot, default: (nil, nil)].before = before.value }
            if after.standing == .active { pairs[after.slot, default: (nil, nil)].after = after }
        }
        for occurrence in created { pairs[occurrence.slot, default: (nil, nil)].after = occurrence }
        return pairs.compactMap { slot, pair in
            (pair.before ?? pair.after).map { ($0.instant, DoseMove(slot: slot, before: pair.before, after: pair.after)) }
        }.sorted {
            ($0.0, $0.1.slot.slotID.uuidString) < ($1.0, $1.1.slot.slotID.uuidString)
        }.map(\.1)
    }
}
