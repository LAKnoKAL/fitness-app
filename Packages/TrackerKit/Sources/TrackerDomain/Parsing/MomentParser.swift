import Foundation

/// Part of the day named without an hour.
public enum DayPart: String, Sendable, Hashable, Codable, CaseIterable {
    case morning, afternoon, evening, night

    /// Used when a record needs a time and the person only said "in the evening".
    public var typicalTime: LocalTime {
        switch self {
        case .morning: LocalTime(hour: 9, minute: 0)!
        case .afternoon: LocalTime(hour: 14, minute: 0)!
        case .evening: LocalTime(hour: 19, minute: 0)!
        case .night: LocalTime(hour: 22, minute: 0)!
        }
    }

    /// First hour that can be called by this name.
    fileprivate var firstHour: Int {
        switch self {
        case .morning: 4
        case .afternoon: 12
        case .evening: 17
        case .night: 21
        }
    }
}

/// Something about the moment that needs a question. The matching value stays `nil` until it is answered.
public enum MomentAmbiguity: Sendable, Hashable {
    /// "В понеділок" may be the last or the next one. Sorted by date.
    case day([LocalDate])
    /// "О 8" may be morning or evening.
    case time([LocalTime])
    case slot([MealSlot])
    /// The text names several moments. Read them with `MomentParser.moments`.
    case severalMoments
}

/// What a text says about when. Everything that was not said is `nil`: there is no silent "today".
public struct MomentReading: Sendable, Hashable {
    public var day: LocalDate?
    public var time: LocalTime?
    public var slot: MealSlot?
    public var dayPart: DayPart?
    /// True when the moment lies entirely after now, false when it does not, `nil` when the text cannot tell.
    public var isFuture: Bool?
    public var ambiguities: [MomentAmbiguity] = []
    /// Where the words stood in the text.
    public var ranges: [Range<String.Index>] = []

    public init() {}

    /// Nothing about time was said.
    public var isEmpty: Bool { ranges.isEmpty }

    /// How exact the stated moment is, or `nil` when nothing was said.
    public var precision: TimePrecision? {
        if time != nil { return .exact }
        if slot != nil || dayPart != nil { return .mealSlot }
        return day != nil ? .dayOnly : nil
    }

    /// Instant for a record. Unstated parts come from `day` and from the typical time of the meal or part of the
    /// day; `precision` tells how much of it was actually said.
    public func instant(ifUnstated day: LocalDate, in calendar: ReportingCalendar) -> Date {
        calendar.instant(on: self.day ?? day, at: time ?? slot?.typicalTime ?? dayPart?.typicalTime ?? .noon)
    }
}

/// Reads days, times and meals from Ukrainian, English and Polish text. Relative words resolve in the reporting zone.
public enum MomentParser {
    /// The moment a text is about. When it names several, only what they share is filled in.
    public static func parse(_ text: String, now: Date, calendar: ReportingCalendar) -> MomentReading {
        let all = moments(in: text, now: now, calendar: calendar)
        guard all.count > 1, let first = all.first else { return all.first ?? MomentReading() }
        var shared = MomentReading()
        func common<Value: Equatable>(_ value: (MomentReading) -> Value?) -> Value? {
            all.allSatisfy { value($0) == value(first) } ? value(first) : nil
        }
        shared.day = common(\.day)
        shared.time = common(\.time)
        shared.slot = common(\.slot)
        shared.dayPart = common(\.dayPart)
        shared.isFuture = common(\.isFuture)
        shared.ambiguities = [.severalMoments]
        shared.ranges = all.flatMap(\.ranges)
        return shared
    }

    /// Every separate moment in reading order. "Половину випив ввечері, решту доп'ю завтра" has two.
    /// A day named earlier also holds for a later meal: "вчора на обід рис, на вечерю сібас".
    public static func moments(in text: String, now: Date, calendar: ReportingCalendar) -> [MomentReading] {
        let tokenized = TokenizedText(text)
        let resolver = MomentResolver(now: now, calendar: calendar)
        var readings: [MomentReading] = []
        for group in MomentGrouping.groups(in: tokenized) {
            let earlier = readings.last { $0.day != nil }?.day
            var reading = resolver.resolve(group, earlierDay: earlier)
            reading.ranges = group.pieces.map { tokenized.sourceRange($0.tokens) }
            readings.append(reading)
        }
        return readings
    }
}

/// Words of one moment together with the tense of the verb next to them.
private struct MomentGroup {
    var pieces: [MomentPiece]
    var tense: VerbTense?
    /// "Повечеряв" names the meal and says that it was eaten.
    var isMealEaten = false
    /// The clause says nothing but the moment, so it belongs to a neighbour.
    var isMomentOnly: Bool
}

private enum MomentGrouping {
    static func groups(in text: TokenizedText) -> [MomentGroup] {
        let pieces = MomentLexer.pieces(in: text)
        guard !pieces.isEmpty else { return [] }
        var clauses: [MomentGroup] = []
        for clause in ClauseSplitter.clauses(of: text.tokens, keeping: pieces.map(\.tokens)) {
            // "Зараз запишу" and "щойно згадав" only say when it was told.
            let isAboutEating = clause.contains { EatingVerbs.contains(text.tokens[$0].text) }
            let inside = pieces.filter { clause.contains($0.tokens.lowerBound) && (isAboutEating || $0.meanings != [.minutesAgo(0)]) }
            let others = clause.filter { index in !inside.contains { $0.tokens.contains(index) } }
            clauses.append(MomentGroup(
                pieces: inside, tense: others.compactMap { EatingVerbs.tense(text.tokens[$0].text) }.first,
                isMealEaten: clause.contains { EatingVerbs.tense(text.tokens[$0].text) == .past },
                isMomentOnly: !inside.isEmpty && !others.contains { text.tokens[$0].kind != .symbol }
            ))
        }
        var groups: [MomentGroup] = []
        var looseTense: VerbTense?
        for var clause in clauses {
            guard !clause.pieces.isEmpty else {
                // "У суботу, здається, з'їв піцу": the verb of a later clause still belongs to the lone day.
                looseTense = clause.tense
                if let last = groups.last, last.isMomentOnly, last.tense == nil, clause.tense != nil {
                    groups[groups.count - 1].tense = clause.tense
                    groups[groups.count - 1].isMomentOnly = false
                    looseTense = nil
                }
                continue
            }
            if clause.isMomentOnly, clause.tense == nil { clause.tense = looseTense }
            looseTense = nil
            if let last = groups.last, last.isMomentOnly || clause.isMomentOnly, !conflict(last.pieces, clause.pieces) {
                groups[groups.count - 1] = MomentGroup(
                    pieces: last.pieces + clause.pieces, tense: last.tense ?? clause.tense,
                    isMealEaten: last.isMealEaten || clause.isMealEaten, isMomentOnly: last.isMomentOnly && clause.isMomentOnly
                )
            } else {
                groups.append(clause)
            }
        }
        return groups
    }

    /// Two different meals or two different days are two moments. "Сьогодні, 25 грудня" may still be one.
    private static func conflict(_ a: [MomentPiece], _ b: [MomentPiece]) -> Bool {
        func keys(_ pieces: [MomentPiece]) -> Set<String> {
            Set(pieces.flatMap(\.meanings).map { meaning in
                switch meaning {
                case .relativeDay: "relative"
                case .weekday: "weekday"
                case .date: "date"
                case .clock, .twelveHourClock, .minutesAgo: "clock"
                case .dayPart: "part"
                case .meal: "meal"
                }
            })
        }
        return !keys(a).isDisjoint(with: keys(b))
    }
}

/// Turns meanings into dates and times.
private struct MomentResolver {
    let now: Date
    let calendar: ReportingCalendar

    private var today: LocalDate { calendar.localDate(of: now) }
    private var clock: LocalTime { calendar.localTime(of: now) }

    func resolve(_ group: MomentGroup, earlierDay: LocalDate?) -> MomentReading {
        var reading = MomentReading()
        let meanings = group.pieces.flatMap(\.meanings)
        var saysToday = false
        var stated: [LocalDate] = []
        var weekdays: [[LocalDate]] = []
        var hours: [(Int, Int)] = []
        var times: [LocalTime] = []
        var slots: [MealSlot] = []

        // "Зараз запишу, що вчора їв": the other words say when.
        let saysMore = meanings.contains { meaning in
            switch meaning {
            case .relativeDay, .weekday, .date, .clock, .twelveHourClock: true
            case .minutesAgo(let minutes): minutes > 0
            case .dayPart, .meal: false
            }
        }
        for meaning in meanings where !(saysMore && meaning == .minutesAgo(0)) {
            switch meaning {
            case .relativeDay(let days):
                stated.append(today.adding(days: days))
                saysToday = saysToday || days == 0
            case .weekday(let weekday, let choice):
                weekdays.append(candidates(for: weekday, choice, tense: group.tense))
            case .date(let day, let month, let year):
                let options = candidates(day: day, month: month, year: year)
                if options.count == 1 { stated += options } else { weekdays.append(options) }
            case .clock(let time):
                times.append(time)
            case .twelveHourClock(let hour, let minute):
                hours.append((hour, minute))
            case .dayPart(let part):
                reading.dayPart = reading.dayPart ?? part
            case .meal(let slot):
                if !slots.contains(slot) { slots.append(slot) }
            case .minutesAgo(let minutes):
                let instant = now.addingTimeInterval(-Double(minutes) * 60)
                stated.append(calendar.localDate(of: instant))
                times.append(calendar.localTime(of: instant))
            }
        }

        if slots.count > 1 { reading.ambiguities.append(.slot(slots)) } else { reading.slot = slots.first }
        resolveDay(stated: stated, weekdays: weekdays, into: &reading)
        if reading.day == nil, stated.isEmpty, weekdays.isEmpty, let earlierDay,
           !(group.tense == .future && earlierDay < today) {
            reading.day = earlierDay
        }
        resolveTime(times: times, hours: hours, tense: group.tense, into: &reading)
        let tense = group.tense ?? (group.isMealEaten ? .past : nil)
        if saysToday { questionToday(&reading, tense: tense) }
        questionNight(meanings, tense: group.tense, &reading)
        reading.isFuture = isFuture(reading, tense: reading.day == today ? tense : group.tense)
        return reading
    }

    // MARK: Day

    private func resolveDay(stated: [LocalDate], weekdays: [[LocalDate]], into reading: inout MomentReading) {
        let days = Set(stated)
        if days.count > 1 {
            reading.ambiguities.append(.day(days.sorted()))
        } else if let day = days.first {
            // "П'ятниця, 25.12" agrees; "четвер, 25.12" does not.
            if weekdays.allSatisfy({ $0.contains { $0.weekday == day.weekday } }) {
                reading.day = day
            } else {
                reading.ambiguities.append(.day(Set(weekdays.flatMap { $0 } + [day]).sorted()))
            }
        } else if let options = weekdays.first {
            let shared = weekdays.dropFirst().reduce(Set(options)) { $0.intersection($1) }
            if shared.count == 1 {
                reading.day = shared.first
            } else {
                reading.ambiguities.append(.day((shared.isEmpty ? Set(weekdays.flatMap { $0 }) : shared).sorted()))
            }
        }
    }

    /// Dates a weekday can stand for. The verb decides between past and future when there is one.
    private func candidates(
        for weekday: Weekday, _ choice: MomentPiece.WeekdayChoice, tense: VerbTense?
    ) -> [LocalDate] {
        let back = (today.weekday.rawValue - weekday.rawValue + 7) % 7
        let previous = today.adding(days: back == 0 ? -7 : -back)
        let upcoming = previous.adding(days: back == 0 ? 14 : 7)
        // People count weeks from Monday whatever the reporting week is.
        let monday = today.adding(days: -(today.weekday.rawValue - 1))
        switch choice {
        case .this:
            return [monday.adding(days: weekday.rawValue - 1)]
        case .last:
            // On Friday "last Tuesday" can be this week's or the one before.
            return previous >= monday ? [previous.adding(days: -7), previous] : [previous]
        case .next:
            return upcoming < monday.adding(days: 7) ? [upcoming, upcoming.adding(days: 7)] : [upcoming]
        case .unstated:
            let sameDay = back == 0 ? [today] : []
            switch tense {
            case .past: return [previous] + sameDay
            case .future: return sameDay + [upcoming]
            case nil: return [previous] + sameDay + [upcoming]
            }
        }
    }

    /// Without a year the date nearest to today is meant. Exactly half a year away is a question.
    private func candidates(day: Int, month: Int, year: Int?) -> [LocalDate] {
        if let year { return LocalDate(year: year, month: month, day: day).map { [$0] } ?? [] }
        let options = (today.year - 1...today.year + 1).compactMap { LocalDate(year: $0, month: month, day: day) }
        let distance = { (date: LocalDate) in abs(today.days(until: date)) }
        guard let nearest = options.map(distance).min() else { return [] }
        return options.filter { distance($0) == nearest }
    }

    // MARK: Time

    private func resolveTime(
        times: [LocalTime], hours: [(Int, Int)], tense: VerbTense?, into reading: inout MomentReading
    ) {
        if Set(times).count > 1 {
            reading.ambiguities.append(.time(Set(times).sorted()))
            return
        }
        if let time = times.first {
            reading.time = time
            return
        }
        guard let (hour, minute) = hours.first, let morning = LocalTime(hour: hour, minute: minute),
              let evening = LocalTime(hour: hour % 12 + 12, minute: minute) else { return }
        var options = hour == 12 ? [evening] : [morning, evening]
        if let hours = reading.slot?.hours ?? reading.dayPart?.hours {
            let fitting = options.filter { hours.contains($0.hour) }
            if !fitting.isEmpty { options = fitting }
        }
        if options.count > 1, let day = reading.day, let tense {
            let fitting = options.filter { (calendar.instant(on: day, at: $0) > now) == (tense == .future) }
            if !fitting.isEmpty { options = fitting }
        }
        // "О 10 з'їв яблуко", said at nine: both hours are still ahead, so it was last night.
        if options.count > 1, reading.day == nil, tense == .past, options.allSatisfy({ calendar.instant(on: today, at: $0) > now }) {
            options = [evening]
        }
        if options.count == 1 { reading.time = options[0] } else { reading.ambiguities.append(.time(options)) }
    }

    // MARK: Midnight

    /// At 00:30 "сьогодні на вечерю" is usually about the evening that just ended, and at nine in the morning "сьогодні о 22:00 з'їв"
    /// cannot be about today. Ask instead of dating it ahead.
    private func questionToday(_ reading: inout MomentReading, tense: VerbTense?) {
        guard reading.day == today, tense != .future, startsLater(reading),
              clock.hour < 4 || (tense == .past && isFarAhead(reading)) else { return }
        reading.day = nil
        reading.ambiguities.append(.day([today.adding(days: -1), today]))
    }

    /// Lunch may be early at half past ten, and "о 14:00" may be said at ten to two. Dinner at nine in the morning is far ahead.
    private func isFarAhead(_ reading: MomentReading) -> Bool {
        if let time = reading.time { return calendar.instant(on: today, at: time).timeIntervalSince(now) > 30 * 60 }
        let first = reading.slot?.hours?.min() ?? reading.dayPart?.firstHour
        return first.map { $0 - clock.hour >= 4 } ?? false
    }

    /// The night of "вчора о 2 ночі" may be the one that started yesterday or the one that ended then.
    private func questionNight(_ meanings: [MomentPiece.Meaning], tense: VerbTense?, _ reading: inout MomentReading) {
        guard let day = reading.day, let time = reading.time, time.hour < 4, reading.dayPart == .night,
              meanings.contains(where: { if case .relativeDay = $0 { true } else { false } }) else { return }
        let options = [day, day.adding(days: 1)].filter { date in
            tense.map { (calendar.instant(on: date, at: time) > now) == ($0 == .future) } ?? true
        }
        if options.count == 1 {
            reading.day = options[0]
        } else {
            reading.day = nil
            reading.ambiguities.append(.day([day, day.adding(days: 1)]))
        }
    }

    // MARK: Past or future

    private func startsLater(_ reading: MomentReading) -> Bool {
        if let time = reading.time { return calendar.instant(on: today, at: time) > now }
        let first = reading.slot?.hours?.min() ?? reading.dayPart?.firstHour
        return first.map { clock.hour < $0 } ?? false
    }

    private func isFuture(_ reading: MomentReading, tense: VerbTense?) -> Bool? {
        guard let day = reading.day else { return tense.map { $0 == .future } }
        // What was eaten is not ahead, even when the hour was rounded up.
        return day == today ? tense != .past && startsLater(reading) : day > today
    }
}

extension MealSlot {
    /// Hours in which the name usually fits. A snack has none.
    fileprivate var hours: Set<Int>? {
        switch self {
        case .breakfast: Set(4...11)
        case .lunch: Set(11...16)
        case .dinner: Set(16...23)
        case .snack: nil
        }
    }
}

extension DayPart {
    fileprivate var hours: Set<Int> {
        switch self {
        case .morning: Set(4...11)
        case .afternoon: Set(12...17)
        case .evening: Set(16...23)
        case .night: [21, 22, 23, 0, 1, 2, 3, 4]
        }
    }
}
