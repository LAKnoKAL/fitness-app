import Foundation

/// On which days doses are planned.
public enum Recurrence: Sendable, Hashable {
    case daily
    case weekdays(Set<Weekday>)
    /// Counted from `anchor`, which is itself a dose day. The anchor survives edits, so the rhythm does too.
    case everyDays(Int, anchor: LocalDate)
    case once(LocalDate)
    /// Logged when it happens. Never planned, never overdue.
    case asNeeded
    /// "Every 8 hours" drifts through the day and has no fixed wall times. It exists only so the request can be
    /// flagged (`ScheduleProblem.elapsedHours`). It plans nothing and is never turned into clock times.
    case everyHours(Int)

    public static let intervalRange = 1...3650

    var isOnce: Bool { if case .once = self { true } else { false } }

    func next(onOrAfter date: LocalDate) -> LocalDate? {
        switch self {
        case .daily: return date
        case .weekdays(let days): return (0..<7).map { date.adding(days: $0) }.first { days.contains($0.weekday) }
        case .everyDays(let interval, let anchor):
            guard Self.intervalRange.contains(interval) else { return nil }
            guard date > anchor else { return anchor }
            let passed = anchor.days(until: date) % interval
            return passed == 0 ? date : date.adding(days: interval - passed)
        case .once(let day): return date <= day ? day : nil
        case .asNeeded, .everyHours: return nil
        }
    }

    func last(onOrBefore date: LocalDate) -> LocalDate? {
        switch self {
        case .daily: return date
        case .weekdays(let days): return (0..<7).map { date.adding(days: -$0) }.first { days.contains($0.weekday) }
        case .everyDays(let interval, let anchor):
            guard Self.intervalRange.contains(interval), date >= anchor else { return nil }
            return date.adding(days: -(anchor.days(until: date) % interval))
        case .once(let day): return day <= date ? day : nil
        case .asNeeded, .everyHours: return nil
        }
    }
}

/// Coded by hand because a `Set` has no stable order, and equal schedules must have equal bytes.
extension Recurrence: Codable {
    private enum CodingKeys: String, CodingKey { case type, weekdays, days, anchor, date, hours }
    private enum Kind: String, Codable {
        case daily, weekdays, once
        case everyDays = "every_days", asNeeded = "as_needed", everyHours = "every_hours"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .daily: self = .daily
        case .weekdays: self = .weekdays(Set(try container.decode([Weekday].self, forKey: .weekdays)))
        case .everyDays:
            self = .everyDays(
                try container.decode(Int.self, forKey: .days), anchor: try container.decode(LocalDate.self, forKey: .anchor)
            )
        case .once: self = .once(try container.decode(LocalDate.self, forKey: .date))
        case .asNeeded: self = .asNeeded
        case .everyHours: self = .everyHours(try container.decode(Int.self, forKey: .hours))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .daily: try container.encode(Kind.daily, forKey: .type)
        case .weekdays(let days):
            try container.encode(Kind.weekdays, forKey: .type)
            try container.encode(days.sorted(), forKey: .weekdays)
        case .everyDays(let interval, let anchor):
            try container.encode(Kind.everyDays, forKey: .type)
            try container.encode(interval, forKey: .days)
            try container.encode(anchor, forKey: .anchor)
        case .once(let date):
            try container.encode(Kind.once, forKey: .type)
            try container.encode(date, forKey: .date)
        case .asNeeded: try container.encode(Kind.asNeeded, forKey: .type)
        case .everyHours(let hours):
            try container.encode(Kind.everyHours, forKey: .type)
            try container.encode(hours, forKey: .hours)
        }
    }
}

/// One dose of the day. The identifier stays the same when the time or amount is edited, which is how the app
/// knows that the 08:00 dose moved to 09:00 instead of being a second dose.
public struct DoseSlot: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    /// When it is due. For a part of the day, the hour that part had when this version of the schedule was made.
    public var time: LocalTime
    public var units: Rational
    /// What the person chose. `nil` for an exact time, which an imported schedule can have.
    public var part: DosePart?

    public init(id: UUID = UUID(), time: LocalTime, units: Rational, part: DosePart? = nil) {
        self.id = id
        self.time = time
        self.units = units
        self.part = part
    }

    public init(id: UUID = UUID(), _ part: DosePart, units: Rational, hours: ReminderPreferences) {
        self.init(id: id, time: hours.time(of: part), units: units, part: part)
    }
}

public enum ScheduleZone: Sendable, Hashable, Codable {
    /// Wall times stay in this zone wherever the phone is.
    case fixed(String)
    /// Wall times follow the phone. Travel is offered for confirmation, never applied silently.
    case followLocal
}

public enum ScheduleProblem: Sendable, Hashable {
    /// An interval in elapsed hours cannot be kept with fixed wall times. The person can log such doses as
    /// needed, or agree on clock times with whoever prescribed them.
    case elapsedHours(Int)
    case noTimes
    case timesNotUsed
    case repeatedTime(LocalTime)
    case repeatedSlot(UUID)
    case amountNotPositive(LocalTime)
    case noWeekdays
    case invalidInterval(Int)
    case endsBeforeStart
    case neverHappens
    case unknownZone(String)
}

/// The part of a schedule a person edits.
public struct SchedulePlan: Sendable, Hashable, Codable {
    public var recurrence: Recurrence
    public var slots: [DoseSlot]
    public var firstDay: LocalDate
    /// Included. `nil` means no planned end.
    public var lastDay: LocalDate?
    public var zone: ScheduleZone
    public var remindersEnabled: Bool

    public init(
        recurrence: Recurrence, slots: [DoseSlot], firstDay: LocalDate, lastDay: LocalDate? = nil,
        zone: ScheduleZone, remindersEnabled: Bool = true
    ) {
        self.recurrence = recurrence
        self.slots = slots
        self.firstDay = firstDay
        self.lastDay = lastDay
        self.zone = zone
        self.remindersEnabled = remindersEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recurrence = try container.decode(Recurrence.self, forKey: .recurrence)
        slots = try container.decodeIfPresent([DoseSlot].self, forKey: .slots) ?? []
        firstDay = try container.decode(LocalDate.self, forKey: .firstDay)
        lastDay = try container.decodeIfPresent(LocalDate.self, forKey: .lastDay)
        zone = try container.decode(ScheduleZone.self, forKey: .zone)
        remindersEnabled = try container.decodeIfPresent(Bool.self, forKey: .remindersEnabled) ?? true
    }

    /// Empty when the schedule can be followed exactly as written.
    public var problems: [ScheduleProblem] {
        var found: [ScheduleProblem] = []
        if case .fixed(let zoneID) = zone, TimeZone(identifier: zoneID) == nil { found.append(.unknownZone(zoneID)) }
        if let lastDay, lastDay < firstDay { found.append(.endsBeforeStart) }
        switch recurrence {
        case .everyHours(let hours): return found + [.elapsedHours(hours)]
        case .asNeeded: return slots.isEmpty ? found : found + [.timesNotUsed]
        case .weekdays(let days) where days.isEmpty: found.append(.noWeekdays)
        case .everyDays(let interval, _) where !Recurrence.intervalRange.contains(interval):
            found.append(.invalidInterval(interval))
        default: if nextDay(onOrAfter: firstDay) == nil, !found.contains(.endsBeforeStart) { found.append(.neverHappens) }
        }
        if slots.isEmpty { found.append(.noTimes) }
        var times: Set<LocalTime> = [], ids: Set<UUID> = []
        for slot in slots {
            if !times.insert(slot.time).inserted { found.append(.repeatedTime(slot.time)) }
            if !ids.insert(slot.id).inserted { found.append(.repeatedSlot(slot.id)) }
            if !slot.units.isPositive { found.append(.amountNotPositive(slot.time)) }
        }
        return found
    }

    func nextDay(onOrAfter date: LocalDate) -> LocalDate? {
        guard let next = recurrence.next(onOrAfter: max(date, firstDay)) else { return nil }
        if let lastDay, next > lastDay { return nil }
        return next
    }

    func previousDay(onOrBefore date: LocalDate) -> LocalDate? {
        let latest = lastDay.map { min($0, date) } ?? date
        guard let previous = recurrence.last(onOrBefore: latest), previous >= firstDay else { return nil }
        return previous
    }

    /// The slot with this identity, when the plan has a dose for it on `day`.
    func slot(_ id: UUID, on day: LocalDate) -> DoseSlot? {
        nextDay(onOrAfter: day) == day ? slots.first { $0.id == id } : nil
    }

    func doses(on day: LocalDate, in zone: TimeZone) -> [PlannedDose] {
        slots.sorted { $0.time < $1.time }.map { slot in
            let resolved = WallClock.resolve(day: day, time: slot.time, zone: zone)
            return PlannedDose(
                slot: slot, date: day, zoneID: zone.identifier, instant: resolved.instant,
                adjustment: resolved.adjustment
            )
        }
    }

    /// The next few doses while a schedule is being written. `MedicationEditor` previews an edit of a stored one.
    public func upcoming(_ count: Int = 5, after instant: Date, deviceZone: TimeZone) -> [PlannedDose] {
        doses(count, after: instant, in: timeZone(device: deviceZone))
    }

    /// At most `limit` doses between `instant` and `end`, both excluded.
    func doses(
        _ limit: Int, after instant: Date, until end: Date? = nil, in zone: TimeZone,
        where isWanted: (PlannedDose) -> Bool = { _ in true }
    ) -> [PlannedDose] {
        guard !slots.isEmpty else { return [] }
        var found: [PlannedDose] = []
        var cursor = nextDay(onOrAfter: ReportingCalendar(zoneID: zone.identifier).localDate(of: instant))
        while let day = cursor, found.count < limit {
            let beforeEnd = doses(on: day, in: zone).filter { dose in end.map { dose.instant < $0 } ?? true }
            if beforeEnd.isEmpty { break }
            found += beforeEnd.filter { $0.instant > instant && isWanted($0) }
            cursor = nextDay(onOrAfter: day.adding(days: 1))
        }
        return Array(found.prefix(limit))
    }

    func timeZone(device: TimeZone) -> TimeZone {
        if case .fixed(let zoneID) = zone, let fixed = TimeZone(identifier: zoneID) { return fixed }
        return device
    }
}

/// One dose worked out from a plan.
public struct PlannedDose: Sendable, Hashable {
    public let slot: DoseSlot
    public let date: LocalDate
    public let zoneID: String
    public let instant: Date
    /// Not `.none` when a clock change moved the dose or made its time ambiguous.
    public let adjustment: WallClock.Adjustment
}

public struct SchedulePause: Sendable, Hashable, Codable {
    public var start: Date
    /// `nil` until the person resumes.
    public var end: Date?

    public init(start: Date, end: Date? = nil) {
        self.start = start
        self.end = end
    }

    public func contains(_ instant: Date) -> Bool { instant >= start && end.map { instant < $0 } != false }
}

/// One version of a schedule. An edit closes the current version and adds the next one, so what was planned
/// before the edit stays exactly as it was.
public struct ScheduleRevision: DiaryRecord, Hashable {
    public static let kind = RecordKind.schedule

    public let id: UUID
    /// Stays the same through all edits.
    public let scheduleID: UUID
    /// 1, 2, 3 and so on.
    public let revision: Int
    public let productID: UUID
    public let effectiveFrom: Date
    /// Zone the phone was in at that moment, or its doses on a trip nobody had answered yet. Its wall clock decides which doses of the first day still lay ahead.
    public let zoneID: String?
    /// Set when the next version takes over or the schedule is stopped.
    public var effectiveUntil: Date?
    public let plan: SchedulePlan
    public var pauses: [SchedulePause]

    public init(
        scheduleID: UUID, revision: Int, productID: UUID, effectiveFrom: Date, zoneID: String? = nil,
        effectiveUntil: Date? = nil, plan: SchedulePlan, pauses: [SchedulePause] = []
    ) {
        id = Self.id(scheduleID: scheduleID, revision: revision)
        self.scheduleID = scheduleID
        self.revision = revision
        self.productID = productID
        self.effectiveFrom = effectiveFrom
        self.zoneID = zoneID
        self.effectiveUntil = effectiveUntil
        self.plan = plan
        self.pauses = pauses
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        scheduleID = try container.decode(UUID.self, forKey: .scheduleID)
        revision = try container.decode(Int.self, forKey: .revision)
        productID = try container.decode(UUID.self, forKey: .productID)
        effectiveFrom = try container.decode(Date.self, forKey: .effectiveFrom)
        zoneID = try container.decodeIfPresent(String.self, forKey: .zoneID)
        effectiveUntil = try container.decodeIfPresent(Date.self, forKey: .effectiveUntil)
        plan = try container.decode(SchedulePlan.self, forKey: .plan)
        pauses = try container.decodeIfPresent([SchedulePause].self, forKey: .pauses) ?? []
    }

    public static func id(scheduleID: UUID, revision: Int) -> UUID {
        StableID.make("schedule-revision", scheduleID.uuidString, String(revision))
    }

    public var index: RecordIndex {
        RecordIndex(instant: effectiveFrom, group: productID, links: [scheduleID])
    }

    public func isPaused(at instant: Date) -> Bool { pauses.contains { $0.contains(instant) } }

    /// Whether a dose at `instant` rings. The latest choice decides, also for doses that an earlier version planned. Only
    /// one that waits for tomorrow leaves today alone. `versions` belong to one schedule.
    public static func wantsAlerts(for instant: Date, in versions: [ScheduleRevision], at now: Date) -> Bool {
        versions.filter { $0.effectiveFrom <= max(now, instant) }.max { $0.revision < $1.revision }?.plan.remindersEnabled ?? false
    }

    /// The last version of every schedule. It holds all pauses so far.
    static func latest(in revisions: [ScheduleRevision]) -> [UUID: ScheduleRevision] {
        Dictionary(revisions.map { ($0.scheduleID, $0) }, uniquingKeysWith: { $0.revision > $1.revision ? $0 : $1 })
    }

    /// The version in force of every schedule that was not stopped, paused ones included.
    public static func running(in revisions: [ScheduleRevision], at now: Date) -> [ScheduleRevision] {
        ScheduleWindow.running(in: revisions, at: now).map(\.revision)
    }
}

/// The span of time in which one version decides what is planned.
struct ScheduleWindow {
    let revision: ScheduleRevision
    let start: Date
    let end: Date?

    /// Windows of one schedule in order. They never overlap: a later version wins from its own start, even when
    /// an imported file left the earlier one open.
    static func windows(of revisions: [ScheduleRevision]) -> [ScheduleWindow] {
        let sorted = revisions.sorted { $0.revision < $1.revision }
        return sorted.indices.compactMap { index in
            let revision = sorted[index]
            let end = (sorted[(index + 1)...].map(\.effectiveFrom) + [revision.effectiveUntil].compactMap { $0 }).min()
            if let end, end <= revision.effectiveFrom { return nil }
            return ScheduleWindow(revision: revision, start: revision.effectiveFrom, end: end)
        }
    }

    /// The latest window of every schedule that is still open at `now`, in a stable order.
    static func running(in revisions: [ScheduleRevision], at now: Date) -> [ScheduleWindow] {
        Dictionary(grouping: revisions, by: \.scheduleID).values.compactMap { windows(of: $0).last }
            .filter { $0.isOpen(at: now) }
            .sorted { ($0.start, $0.revision.id.uuidString) < ($1.start, $1.revision.id.uuidString) }
    }

    func contains(_ instant: Date) -> Bool { instant >= start && isOpen(at: instant) }

    /// Whether a dose that is not stored yet belongs to this version. After travel an hour can come round again
    /// that had already passed when the plan was made. Nobody agreed to a dose then, so it does not count.
    func covers(_ dose: PlannedDose) -> Bool {
        guard contains(dose.instant) else { return false }
        guard let zone = revision.zoneID.flatMap(TimeZone.init(identifier:)), revision.plan.zone == .followLocal else {
            return true
        }
        return WallClock.resolve(day: dose.date, time: dose.slot.time, zone: zone).instant >= start
    }

    /// Not over yet at `instant`. The window may still be ahead.
    func isOpen(at instant: Date) -> Bool { end.map { instant < $0 } ?? true }

    /// Doses inside the window in time order. Without `first` they start where the window does.
    func doses(from first: LocalDate?, through last: LocalDate, in zone: TimeZone) -> [PlannedDose] {
        let calendar = ReportingCalendar(zoneID: zone.identifier)
        let opening = calendar.localDate(of: start)
        let closing = end.map { min(last, calendar.localDate(of: $0)) } ?? last
        var found: [PlannedDose] = []
        var cursor = revision.plan.nextDay(onOrAfter: max(first ?? opening, opening))
        while let day = cursor, day <= closing {
            found += revision.plan.doses(on: day, in: zone).filter(covers)
            cursor = revision.plan.nextDay(onOrAfter: day.adding(days: 1))
        }
        return found
    }

    func next(_ count: Int, after instant: Date, in zone: TimeZone) -> [PlannedDose] {
        // The first moment of the window can be a dose time too.
        revision.plan.doses(
            count, after: max(instant, start.addingTimeInterval(-1)), until: end, in: zone, where: covers
        )
    }
}
