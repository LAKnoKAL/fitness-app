import Foundation

/// When a dose was taken, the way people say it: now, or in the evening of some day. Nobody types a clock time.
public struct IntakeTime: Sendable, Equatable {
    public enum Choice: Sendable, Hashable {
        /// The moment the answer is saved.
        case now
        /// A moment the diary knows to the minute: an earlier tap, or a plan with a clock time.
        case known(Date)
        case part(DosePart)
    }

    public var choice: Choice
    /// Day that a part of the day belongs to. Without a meaning next to `.now`.
    public private(set) var day: LocalDate
    /// Clock by which days and their parts are meant.
    public let calendar: ReportingCalendar
    private let planned: Occurrence?
    /// The intake that is being corrected.
    private let recorded: DoseEvent?
    private let hours: ReminderPreferences

    /// Starts with what is most likely true. A dose from a day that is over was hardly taken this minute, and neither
    /// was one that somebody first called skipped or forgotten. Both start as planned.
    public init(
        planned: Occurrence?, recorded: DoseEvent?, now: Date, phone: TimeZone, preferences: ReminderPreferences
    ) {
        let intake = recorded?.status.isIntake == true ? recorded : nil
        self.planned = planned
        self.recorded = intake
        hours = preferences
        calendar = ReportingCalendar(zoneID: intake?.zoneID ?? planned?.zoneID ?? phone.identifier)
        let today = calendar.localDate(of: now)
        if let intake {
            choice = intake.part.map(Choice.part) ?? .known(intake.instant)
            day = calendar.localDate(of: intake.instant)
        } else if let planned, planned.instant <= now,
                  recorded != nil || planned.stage(at: now, overdueAfterMinutes: preferences.overdueAfterMinutes) == .unlogged {
            choice = planned.part.map(Choice.part) ?? .known(planned.instant)
            day = planned.slot.date
        } else {
            choice = .now
            // Before the first hour of today, "in the evening" can only mean yesterday.
            let hasBegun = !preferences.partsPassed(on: today, by: now, in: calendar).isEmpty
            day = planned == nil && !hasBegun ? today.adding(days: -1) : today
        }
    }

    /// Everything that can be true by `now`, and nothing that is still ahead.
    public func choices(at now: Date) -> [Choice] {
        let isToday = day == calendar.localDate(of: now)
        let known = [recorded.flatMap { $0.part == nil ? $0.instant : nil }, planned.flatMap { $0.part == nil ? $0.instant : nil }]
            .compactMap { $0 }.first { $0 <= now && calendar.localDate(of: $0) == day }
        return (recorded == nil || isToday ? [.now] : []) + (known.map { [.known($0)] } ?? [])
            + hours.partsPassed(on: day, by: now, in: calendar).map(Choice.part)
    }

    /// Whether the day has to be said too. For a dose of today it is plain.
    public func asksForDay(at now: Date) -> Bool {
        let today = calendar.localDate(of: now)
        return choice != .now && (planned?.slot.date != today || day != today)
    }

    /// Another day keeps the part of the day where it can. An exact moment belongs to its own day.
    public mutating func move(to newDay: LocalDate, now: Date) {
        day = min(newDay, calendar.localDate(of: now))
        guard !choices(at: now).contains(choice) else { return }
        let passed = hours.partsPassed(on: day, by: now, in: calendar)
        if case .known(let moment) = choice, let same = passed.last(where: { hours.time(of: $0) <= calendar.localTime(of: moment) }) {
            choice = .part(same)
        } else {
            choice = passed.last.map(Choice.part) ?? .now
        }
    }

    /// What to record, or `nil` for the moment of saving.
    public func moment(at now: Date) -> (instant: Date, part: DosePart?)? {
        switch choice {
        case .now: return nil
        case .known(let instant): return (instant, nil)
        case .part(let part):
            // As planned, or as recorded before, means that very moment, also when the hours have changed since.
            let kept = planned?.part == part && planned?.slot.date == day ? planned?.instant
                : recorded?.part == part ? recorded.map(\.instant).flatMap { calendar.localDate(of: $0) == day ? $0 : nil } : nil
            return (min(kept ?? hours.moment(of: part, on: day, now: now, in: calendar), now), part)
        }
    }

    /// Zone to store with the record. A tap happens where the phone is, a part of the day belongs to its own clock.
    public func zoneID(phone: TimeZone) -> String { choice == .now ? phone.identifier : calendar.zoneID }

    /// False while a correction leaves the time as it is.
    public func hasChanged(at now: Date) -> Bool {
        guard let recorded else { return true }
        guard let moment = moment(at: now) else { return true }
        return moment.instant != recorded.instant || moment.part != recorded.part
    }
}
