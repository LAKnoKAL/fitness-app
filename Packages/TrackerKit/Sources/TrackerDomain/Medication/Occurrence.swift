import Foundation

/// One intended dose: this slot of this schedule on this date, whichever version of the schedule planned it.
/// Everything that must happen once per dose is keyed by it.
public struct DoseSlotKey: Sendable, Hashable, Codable {
    public let scheduleID: UUID
    public let slotID: UUID
    /// Planned local date. It stays the same when the phone travels or the dose is taken after midnight.
    public let date: LocalDate

    public init(scheduleID: UUID, slotID: UUID, date: LocalDate) {
        self.scheduleID = scheduleID
        self.slotID = slotID
        self.date = date
    }
}

/// A planned dose with a permanent identity. What was planned never changes afterwards. The only exception is
/// confirmed travel, which moves doses that are still ahead and unanswered.
public struct Occurrence: DiaryRecord, Hashable {
    public static let kind = RecordKind.occurrence

    public enum Standing: String, Sendable, Hashable, Codable {
        case active
        /// Another version of the schedule took over: a newer one, or the earlier one that an undo brought back.
        case superseded
        /// The schedule was stopped or removed.
        case cancelled
    }

    public let id: UUID
    public let productID: UUID
    public let slot: DoseSlotKey
    /// Version of the schedule that planned it.
    public let revision: Int
    /// Planned wall time, before any clock-change adjustment.
    public let time: LocalTime
    /// Part of the day the schedule names, if it does.
    public let part: DosePart?
    public let units: Rational
    public private(set) var zoneID: String
    public private(set) var instant: Date
    public private(set) var adjustment: WallClock.Adjustment
    /// Moves the alert and nothing else. Meaningless once the dose is answered.
    public internal(set) var snoozedUntil: Date?
    public internal(set) var standing: Standing
    /// The dose event that answers this occurrence. Keeping it here means that every answer changes this record
    /// too, so two answers prepared at the same time can never both be saved.
    public internal(set) var doseID: UUID?

    init(_ dose: PlannedDose, revision: ScheduleRevision) {
        slot = DoseSlotKey(scheduleID: revision.scheduleID, slotID: dose.slot.id, date: dose.date)
        id = Self.id(slot, revision: revision.revision)
        productID = revision.productID
        self.revision = revision.revision
        time = dose.slot.time
        part = dose.slot.part
        units = dose.slot.units
        zoneID = dose.zoneID
        instant = dose.instant
        adjustment = dose.adjustment
        standing = .active
    }

    static func id(_ slot: DoseSlotKey, revision: Int) -> UUID {
        StableID.make(
            "occurrence", slot.scheduleID.uuidString, String(revision), slot.slotID.uuidString, slot.date.iso
        )
    }

    public var index: RecordIndex {
        RecordIndex(
            instant: instant, day: slot.date, group: productID,
            status: doseID == nil ? standing.rawValue : Self.answeredStatus, links: [slot.scheduleID]
        )
    }

    /// Index status of an answered dose, so that open ones can be queried without decoding.
    static let answeredStatus = "answered"

    /// Still waiting for an answer.
    public var isOpen: Bool { standing == .active && doseID == nil }

    /// The same plan for the slot. The moment may differ after a trip.
    func isSameDose(as other: Occurrence) -> Bool { time == other.time && units == other.units && part == other.part }

    /// An alert can be put off by less than a day. After that it would ring next to the following dose.
    static let furthestSnooze: TimeInterval = 24 * 3600
    /// For someone who goes to bed after midnight, the dose of the late evening still belongs to that evening.
    static let lateEvening: TimeInterval = 6 * 3600

    /// Where an unanswered dose stands, by the clock alone. The time to answer counts from its last alert.
    func stage(at now: Date, overdueAfterMinutes: Int) -> DoseState {
        if now < instant { return .later }
        let lastAlert = max(instant, snoozedUntil ?? instant)
        if now < lastAlert.addingTimeInterval(Double(overdueAfterMinutes) * 60) { return .due }
        let today = ReportingCalendar(zoneID: zoneID).localDate(of: now)
        return today > slot.date ? .unlogged : .overdue
    }

    /// Nothing but a review is left for this dose: its day is over, and so is the night after a late evening. Another alert,
    /// or an old one taken at its word, would be a call to catch up.
    public func isPast(at now: Date, overdueAfterMinutes: Int) -> Bool {
        stage(at: now, overdueAfterMinutes: overdueAfterMinutes) == .unlogged && now >= instant.addingTimeInterval(Self.lateEvening)
    }

    /// The same dose at the same wall time in another zone. A snooze belonged to the earlier moment and is dropped.
    func moved(to zone: TimeZone) -> Occurrence {
        let resolved = WallClock.resolve(day: slot.date, time: time, zone: zone)
        var copy = self
        copy.zoneID = zone.identifier
        copy.instant = resolved.instant
        copy.adjustment = resolved.adjustment
        copy.snoozedUntil = nil
        return copy
    }
}
