import Foundation
import TrackerDomain

// MARK: Amounts

/// Doses in the person's own units and words.
extension Display {
    /// "2 таблетки", "½ таблетки", "5 мл", or a dash when nobody knows.
    func units(_ units: Rational?, of label: ProductLabel) -> String {
        units.map { self.units($0, label.unit, label.customUnit) } ?? Self.unknown
    }

    func units(_ units: Rational, _ unit: DoseUnit, _ customUnit: String?) -> String {
        // A word somebody typed cannot be declined, so it stands next to the number unchanged.
        if unit == .other, let customUnit { return amount(units) + "\u{00A0}×\u{00A0}" + customUnit }
        if let whole = units.intValue { return tr("dose.units.\(unit.rawValue)", whole) }
        return tr(units < 1 ? "dose.part.\(unit.rawValue)" : "dose.parts.\(unit.rawValue)", amount(units))
    }

    /// "2", "½", "0,125": a number of units with all its digits. A rounded dose would be another dose.
    func amount(_ units: Rational) -> String {
        let hasMoreDigits = !(units * 100).isWhole && !units.canonicalText.contains("/")
        return hasMoreDigits ? exact(units) : fraction(units)
    }

    /// Every digit of a printed or typed number: "0,0625". Only one without an end, such as a third, is rounded.
    func exact(_ value: Rational) -> String {
        let text = value.canonicalText
        guard !text.contains("/") else { return number(value, places: 3, trimmingZeros: true) }
        return number(value, places: text.firstIndex(of: ".").map { text.distance(from: $0, to: text.endIndex) - 1 } ?? 0)
    }

    /// The unit alone, in the form that follows this number. Without a number, the form for "how many".
    func unitWord(for units: Rational?, of label: ProductLabel) -> String {
        if label.unit == .other, let customUnit = label.customUnit { return customUnit }
        return Self.word(in: self.units(units ?? 5, label.unit, nil))
    }

    /// The word of "5 таблеток", for places where the number is set in another size. "1 000 мл" has such a space inside the
    /// number too, and the words themselves have none.
    static func word(in text: String) -> String {
        text.lastIndex(of: "\u{00A0}").map { String(text[text.index(after: $0)...]) } ?? text
    }

    /// "500 мг" or "875/125 мг": as printed, never multiplied with the number of units.
    func strength(_ label: ProductLabel) -> String? {
        label.strength.map { $0.values.map(exact).joined(separator: "/") + "\u{00A0}" + $0.unit }
    }

    /// "таблетки, 500 мг" under the name of a product.
    func productDetail(_ label: ProductLabel) -> String {
        [tr("pills.form.\(label.form.rawValue)"), strength(label)].compactMap(\.self).joined(separator: ", ")
    }
}

// MARK: Times

extension Display {
    /// "15 хв" or "2 год".
    func duration(minutes: Int) -> String {
        minutes % 60 == 0 ? tr("dose.hours", minutes / 60) : tr("dose.minutes", minutes)
    }
}

extension Display {
    private static func calendar(_ zoneID: String) -> ReportingCalendar { ReportingCalendar(zoneID: zoneID) }

    /// Wall time where the dose belongs. Travel does not rewrite "08:00" in the history.
    func time(_ instant: Date, in zoneID: String) -> String { Self.calendar(zoneID).localTime(of: instant).text }

    func day(_ instant: Date, in zoneID: String, today: LocalDate) -> String {
        nearDay(Self.calendar(zoneID).localDate(of: instant), today: today)
    }

    /// "Завтра" or "вт, 5 січня". The year is named only when the date alone could mean another one.
    func nearDay(_ day: LocalDate, today: LocalDate) -> String {
        abs(today.days(until: day)) < 300 && abs(today.days(until: day)) > 1 ? dayText(day, weekday: true) : dayTitle(day, today: today)
    }

    /// "Сьогодні, 08:05" or "Сб, 19 грудня, 08:05", with the city when the time belongs to another zone than the phone.
    func moment(_ instant: Date, in zoneID: String, today: LocalDate, phone: TimeZone) -> String {
        let text = day(instant, in: zoneID, today: today).capitalizedFirst + ", " + time(instant, in: zoneID)
        return isSameClock(zoneID, phone, at: instant) ? text : text + " (" + city(zoneID) + ")"
    }

    func isSameClock(_ zoneID: String, _ phone: TimeZone, at instant: Date) -> Bool {
        (TimeZone(identifier: zoneID) ?? phone).secondsFromGMT(for: instant) == phone.secondsFromGMT(for: instant)
    }

    /// "Київ" for Europe/Kyiv.
    func city(_ zoneID: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Localizer.locale
        formatter.timeZone = TimeZone(identifier: zoneID)
        formatter.dateFormat = "VVV"
        return formatter.string(from: Date(timeIntervalSince1970: 0))
    }
}

// MARK: Parts of the day

extension Display {
    /// "Ранок". Only a schedule with an exact time, which can come with an imported diary, shows "08:00".
    func hour(_ part: DosePart?, _ time: LocalTime) -> String { part.map { tr("dose.slot.\($0.rawValue)") } ?? time.text }

    func hour(of slot: DoseSlot) -> String { hour(slot.part, slot.time) }

    /// "Ранок", with the city when the plan follows another clock than the phone.
    func hour(of occurrence: Occurrence, phone: TimeZone) -> String {
        hour(occurrence.part, at: occurrence.instant, in: occurrence.zoneID, phone: phone)
    }

    /// The same for the plan of a recorded dose. Older records do not name its zone.
    func hour(planned dose: DoseEvent, phone: TimeZone) -> String? {
        dose.planned.map { hour($0.part, at: $0.instant, in: $0.zoneID ?? dose.zoneID, phone: phone) }
    }

    private func hour(_ part: DosePart?, at instant: Date, in zoneID: String, phone: TimeZone) -> String {
        let text = hour(part, Self.calendar(zoneID).localTime(of: instant))
        return isSameClock(zoneID, phone, at: instant) ? text : text + " (" + city(zoneID) + ")"
    }

    /// "Вчора, вечір" when only the part of the day was named, "Сьогодні, 08:05" when the tap itself was the moment.
    func moment(of dose: DoseEvent, today: LocalDate, phone: TimeZone) -> String {
        guard let part = dose.part else { return moment(dose.instant, in: dose.zoneID, today: today, phone: phone) }
        return day(dose.instant, in: dose.zoneID, today: today).capitalizedFirst + ", " + tr("dose.slot.\(part.rawValue)").lowercasedFirst
    }

    /// "Вчора, вечір": what the dose form is about to record. `today` is the date on the phone, as on the rest of the sheet.
    func moment(of time: IntakeTime, today: LocalDate) -> String {
        nearDay(time.day, today: today).capitalizedFirst + ", " + choice(time.choice, in: time.calendar).lowercasedFirst
    }

    /// "Зараз", "Ранок" or the moment that is known already.
    func choice(_ choice: IntakeTime.Choice, in calendar: ReportingCalendar) -> String {
        switch choice {
        case .now: tr("dose.time.now")
        case .known(let instant): calendar.localTime(of: instant).text
        case .part(let part): tr("dose.slot.\(part.rawValue)")
        }
    }
}

// MARK: States

extension Display {
    /// What is known about a dose, in words. "Без відповіді" is a fact about the diary, not about the person. An alert
    /// that was put off rings by the clock of `phone`, whatever clock the plan follows.
    func state(of item: DueList.Item, today: LocalDate? = nil, phone: TimeZone) -> String {
        if let alert = item.snoozedUntil { return tr("dose.state.snoozed", time(alert, in: phone.identifier)) }
        if let dose = item.entry.dose { return state(of: dose, today: today, phone: phone) }
        return tr("dose.state.\(item.state.rawValue)")
    }

    /// "прийнято о 08:05" for a tap, "прийнято ввечері" when only the part of the day was named.
    func state(of dose: DoseEvent) -> String { state(of: dose, today: nil, phone: nil) }

    /// With the date and the zone of the phone, it also says what the plan next to it does not show: "прийнято: сьогодні,
    /// 08:05" for a dose of another day, and "прийнято о 08:05 (Київ)" when that clock is not the one of the phone.
    func state(of dose: DoseEvent, today: LocalDate?, phone: TimeZone?) -> String {
        let isPartial = dose.status == .partial
        switch dose.status {
        case .skipped: return tr("dose.state.skipped")
        case .closedUnlogged: return tr("dose.state.unknown")
        case .taken, .partial:
            if let today, let phone, let planned = dose.planned, Self.calendar(dose.zoneID).localDate(of: dose.instant) != planned.slot.date {
                let moment = moment(of: dose, today: today, phone: phone).lowercasedFirst
                return isPartial ? tr("dose.state.partialOn", moment) : tr("dose.state.takenOn", moment)
            }
            if let part = dose.part?.rawValue { return isPartial ? tr("dose.state.partialIn.\(part)") : tr("dose.state.takenIn.\(part)") }
            let isSame = phone.map { isSameClock(dose.zoneID, $0, at: dose.instant) } ?? true
            let hour = time(dose.instant, in: dose.zoneID) + (isSame ? "" : " (" + city(dose.zoneID) + ")")
            return isPartial ? tr("dose.state.partialAt", hour) : tr("dose.state.takenAt", hour)
        }
    }
}

// MARK: Schedules

extension Display {
    /// "Щодня", "пн, ср, пт", "Кожні 3 дні", "Один раз, 24 грудня".
    func recurrence(_ recurrence: Recurrence) -> String {
        switch recurrence {
        case .daily: tr("schedule.pattern.daily")
        case .weekdays(let days):
            days.count == 7 ? tr("schedule.pattern.daily") : days.sorted().map(weekdayShort).joined(separator: ", ").capitalizedFirst
        case .everyDays(let interval, _): tr("schedule.every", interval)
        case .once(let day): tr("schedule.onceOn", dayText(day))
        case .asNeeded: tr("schedule.pattern.asNeeded")
        case .everyHours(let hours): tr("schedule.problem.elapsedHours", hours)
        }
    }

    /// "Ранок, 1 капсула" for each part of the day.
    func times(_ plan: SchedulePlan, of label: ProductLabel) -> [String] {
        plan.slots.sorted { $0.time < $1.time }.map { hour(of: $0) + ", " + units($0.units, of: label) }
    }

    /// "З 1 грудня", "До 24 грудня", or both. `beginning` is a later first day than the one of the plan.
    func period(_ plan: SchedulePlan, today: LocalDate, beginning: LocalDate? = nil) -> String? {
        if case .once = plan.recurrence { return nil }
        let first = beginning.map { max($0, plan.firstDay) } ?? plan.firstDay
        let start = first > today ? tr("schedule.from", dayText(first)) : nil
        let end = plan.lastDay.map { tr("schedule.until", dayText($0, year: $0.year != today.year)) }
        let parts = [start, end].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ").capitalizedFirst
    }

    /// The same for a schedule as it is stored, by the clock of its plan. A change can begin tomorrow, although its plan is
    /// older.
    func period(_ schedule: ScheduleRevision, now: Date, phone: TimeZone) -> String? {
        let calendar = if case .fixed(let zoneID) = schedule.plan.zone { Self.calendar(zoneID) } else { Self.calendar(phone.identifier) }
        return period(schedule.plan, today: calendar.localDate(of: now), beginning: calendar.localDate(of: schedule.effectiveFrom))
    }
}

// MARK: Problems

/// Says what happened and the one way forward.
enum PillMessage {
    static func text(for error: any Error) -> String {
        switch error {
        case DoseError.amountNotPositive: tr("dose.problem.amount")
        case DoseError.timeInFuture: tr("dose.problem.future")
        case DoseError.superseded: tr("dose.problem.superseded")
        case DoseError.cancelled: tr("dose.problem.cancelled")
        case DoseError.staleAlert: tr("dose.problem.stale")
        case DoseError.snoozeNotLater: tr("dose.problem.snooze")
        case DoseError.tooLateToSnooze: tr("dose.problem.tooLateToSnooze")
        case DoseError.notDueYet: tr("dose.problem.notDue")
        case DoseError.alreadyLinked, MedicationError.alreadyLinked: tr("dose.problem.linked")
        case DoseError.nothingToChange, MedicationError.nothingToChange: tr("error.nothingToChange")
        case DoseError.unknownDose, DoseError.unknownOccurrence, DoseError.unknownProduct,
             MedicationError.unknownProduct, MedicationError.unknownSchedule: tr("error.notFound")
        case MedicationError.archivedProduct: tr("pills.problem.archived")
        case MedicationError.invalidProduct(let problems): problems.first.map(text) ?? tr("error.invalidAmount")
        case MedicationError.invalidSchedule(let problems): problems.first.map(text) ?? tr("error.invalidAmount")
        case MedicationError.invalidStock: tr("stock.problem.amount")
        case MedicationError.hoursOutOfOrder: tr("reminder.hours.order")
        case HealthReadError.unavailable: tr("appleMeds.problem.unavailable")
        case HealthReadError.deviceLocked: tr("appleMeds.problem.locked")
        case HealthReadError.accessNotRequested: tr("appleMeds.problem.access")
        case HealthReadError.failed: tr("appleMeds.problem.failed")
        default: UserMessage.text(for: error)
        }
    }

    static func text(for problem: MedicationProduct.Problem) -> String {
        switch problem {
        case .nameMissing: tr("pills.problem.name")
        case .strengthNotPositive: tr("pills.problem.strength")
        case .thresholdNegative: tr("pills.problem.threshold")
        case .panel(.servingSizeMissing): tr("panel.problem.serving")
        case .panel: tr("panel.problem.negative")
        }
    }

    static func text(for problem: ScheduleProblem) -> String {
        switch problem {
        case .elapsedHours(let hours): tr("schedule.problem.elapsedHours", hours)
        case .noTimes: tr("schedule.problem.noTimes")
        case .timesNotUsed: tr("schedule.problem.timesNotUsed")
        case .repeatedTime(let time): tr("schedule.problem.repeatedTime", time.text)
        case .repeatedSlot: tr("schedule.problem.noTimes")
        case .amountNotPositive(let time): tr("schedule.problem.amount", time.text)
        case .noWeekdays: tr("schedule.problem.noWeekdays")
        case .invalidInterval: tr("schedule.problem.interval")
        case .endsBeforeStart: tr("schedule.problem.endsBeforeStart")
        case .neverHappens: tr("schedule.problem.neverHappens")
        case .unknownZone(let zone): tr("schedule.problem.zone", zone)
        }
    }
}
