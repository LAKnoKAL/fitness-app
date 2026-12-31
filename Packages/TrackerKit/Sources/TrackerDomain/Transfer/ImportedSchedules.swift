import Foundation

/// A part of the day that has another hour in the file than it will have on this phone.
public struct ImportHourChange: Sendable, Hashable, Identifiable {
    public let part: DosePart
    public let inFile: LocalTime
    public let here: LocalTime
    public var id: DosePart { part }
}

/// Fits imported schedules to the phone that takes them over. The past stays as it is in the file. What lies ahead
/// follows this phone: its hours for morning, midday and evening, and its own choice whether alerts ring.
struct ImportedSchedules: Sendable, Equatable {
    /// Every version here, deleted ones included.
    private let stored: [Versioned<ScheduleRevision>]
    private let hours: ReminderPreferences
    private let inFile: [RecordKey: ScheduleRevision]
    private let hoursInFile: ReminderPreferences?
    /// Numbers of versions are used once, whether they were given here, on the other phone or to something deleted.
    private let lastNumber: [UUID: Int]

    init(for archive: DiaryArchive, against engine: StoreEngine) throws {
        stored = try engine.fetch(ScheduleRevision.self, RecordQuery(includeDeleted: true))
        hours = try engine.find(Preferences.self, Preferences.recordID)?.value.reminders ?? ReminderPreferences()
        let theirs = try archive.records.decoded(ScheduleRevision.self).map(\.value)
        inFile = Dictionary(uniqueKeysWithValues: theirs.map { ($0.key, $0) })
        hoursInFile = try archive.records.decoded(Preferences.self).first?.value.reminders
        lastNumber = Dictionary((stored.map(\.value) + theirs).map { ($0.scheduleID, $0.revision) }, uniquingKeysWith: max)
    }

    /// Whether schedules among the `accepted` records would start to ring on this phone.
    func startReminders(with accepted: Set<RecordKey>, at now: Date) -> Bool {
        running(with: accepted, at: now).contains { $0.isImported && !$0.ringsHere && $0.revision.plan.wantsAlerts }
    }

    /// Hours in the file that give way to the ones of this phone.
    func changedHours(with accepted: Set<RecordKey>, at now: Date) -> [ImportHourChange] {
        let hours = hours(with: accepted)
        let slots = running(with: accepted, at: now).filter(\.isImported).flatMap(\.revision.plan.slots)
        return DosePart.allCases.compactMap { part in
            let here = hours.time(of: part)
            return slots.first { $0.part == part && $0.time != here }.map { ImportHourChange(part: part, inFile: $0.time, here: here) }
        }
    }

    /// `writes` as this phone saves them. A schedule whose hours change gets a new version from now on, like after any
    /// other edit, so that no dose of the past moves.
    func fitted(
        _ writes: [ImportPreview.Write], remindingHere: Bool, at now: Date, in zone: TimeZone
    ) throws -> [ImportPreview.Write] {
        let accepted = Set(writes.map(\.key)), hours = hours(with: accepted)
        var result = writes
        for item in running(with: accepted, at: now) {
            var plan = item.revision.plan
            if plan.wantsAlerts, item.isImported, !item.ringsHere, !remindingHere { plan.remindersEnabled = false }
            var moved = plan
            for index in moved.slots.indices {
                if let part = moved.slots[index].part { moved.slots[index].time = hours.time(of: part) }
            }
            // An exact time can meet the new hour. Such a plan keeps the hours it was written with.
            guard moved != plan, moved.problems.isEmpty else {
                if plan != item.revision.plan { try result.replace(item.revision.with(plan)) }
                continue
            }
            // A version that only takes over tomorrow still does.
            let start = max(now, item.revision.effectiveFrom)
            var ended = item.revision
            ended.effectiveUntil = start
            if item.isImported {
                try result.replace(ended)
            } else if let mine = stored.first(where: { $0.id == ended.id }) {
                result.append(.schedule(ended, replacing: mine.revision))
            }
            let next = ScheduleRevision(
                scheduleID: ended.scheduleID, revision: lastNumber[ended.scheduleID, default: ended.revision] + 1,
                productID: ended.productID, effectiveFrom: start, zoneID: zone.identifier, plan: moved, pauses: ended.pauses
            )
            result.append(.schedule(next, replacing: nil))
        }
        return result
    }

    private struct Running {
        let revision: ScheduleRevision
        let isImported: Bool
        /// Alerts for this schedule ring on this phone already, whatever is imported.
        let ringsHere: Bool
    }

    /// Schedules in force once the `accepted` records are here.
    private func running(with accepted: Set<RecordKey>, at now: Date) -> [Running] {
        let mine = stored.filter { !$0.isDeleted }.map(\.value), theirs = accepted.compactMap { inFile[$0] }
        let ringing = Set(ScheduleRevision.running(in: mine, at: now).filter(\.plan.wantsAlerts).map(\.scheduleID))
        return ScheduleRevision.running(in: mine.filter { !accepted.contains($0.key) } + theirs, at: now).map {
            Running(revision: $0, isImported: accepted.contains($0.key), ringsHere: ringing.contains($0.scheduleID))
        }
    }

    /// Settings from the file bring their hours along.
    private func hours(with accepted: Set<RecordKey>) -> ReminderPreferences {
        accepted.contains(RecordKey(.preferences, Preferences.recordID)) ? hoursInFile ?? hours : hours
    }
}

extension SchedulePlan {
    /// As-needed doses have no time to ring at.
    fileprivate var wantsAlerts: Bool { remindersEnabled && recurrence != .asNeeded }
}

extension ScheduleRevision {
    fileprivate func with(_ plan: SchedulePlan) -> ScheduleRevision {
        ScheduleRevision(
            scheduleID: scheduleID, revision: revision, productID: productID, effectiveFrom: effectiveFrom, zoneID: zoneID,
            effectiveUntil: effectiveUntil, plan: plan, pauses: pauses
        )
    }

    /// Whether alerts ring is a choice of each phone and no difference between two diaries.
    func saysTheSame(as other: ScheduleRevision) -> Bool {
        var plan = plan
        plan.remindersEnabled = other.plan.remindersEnabled
        return with(plan) == other
    }
}

extension [ImportPreview.Write] {
    /// Changes what is saved for a record of the file.
    fileprivate mutating func replace<R: DiaryRecord>(_ value: R) throws {
        for index in indices {
            guard case .save(var record, let current) = self[index], record.key == value.key else { continue }
            record.payload = try RecordCoding.encode(value)
            record.payloadVersion = R.payloadVersion
            record.index = value.index
            self[index] = .save(record, replacing: current)
        }
    }
}
