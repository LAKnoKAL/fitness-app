import Foundation
import TrackerDomain

/// Name, unit and numbers of one metric, in the language and units the person chose.
struct MetricFormat {
    let metric: ReportMetric
    let display: Display
    var productNames: [UUID: String] = [:]

    var name: String {
        switch metric {
        case .nutrient(let id): display.name(id)
        case .adherence(let product?): productNames[product] ?? tr("report.deletedProduct")
        default: tr("report.metric.\(metric.id)")
        }
    }

    var isEnergy: Bool {
        switch metric {
        case .nutrient(.energy), .activeEnergy, .restingEnergy, .totalBurn, .balance: true
        default: false
        }
    }

    /// The burn has a planning reference and no goal: nobody is meant to reach it.
    var isReference: Bool { metric == .totalBurn }

    /// Decimal places of the numbers below.
    var places: Int {
        switch metric {
        case .nutrient(let id): id.definition.displayPlaces
        case .weight: 1
        default: 0
        }
    }

    // MARK: Numbers

    /// The balance always has its sign: without it nobody can tell a deficit from a surplus.
    func number(_ value: Rational?, signed: Bool = false) -> String {
        guard let value else { return Display.unknown }
        let signed = signed || metric == .balance
        if isEnergy { return display.energy(value, unit: false, signed: signed) }
        let text = switch metric {
        case .nutrient(let id): display.nutrient(id, value, unit: false)
        case .weight: display.bodyWeight(value, unit: false)
        case .adherence: display.number(value * 100)
        default: display.number(value)
        }
        return signed && value.isPositive && text.contains(where: Self.isDigitAboveZero) ? "+" + text : text
    }

    /// With the unit, unless the name of the row already is the unit: "Кроки 7 432".
    func value(_ value: Rational?, signed: Bool = false) -> String {
        let text = number(value, signed: signed)
        return value == nil || metric == .steps || metric == .trainingSessions ? text : text + "\u{00A0}" + unit(for: value)
    }

    /// The unit as it reads after this number: "7 431 крок", "7 432 кроки".
    func unit(for value: Rational?) -> String {
        if isEnergy { return display.energyUnit }
        let count = value?.magnitude.rounded(places: 0).intValue ?? 0
        return switch metric {
        case .nutrient(let id): tr("common.unit.\(id.definition.unit.rawValue)")
        case .weight: tr(display.preferences.massUnit == .metric ? "common.unit.kg" : "common.unit.lb")
        case .steps: Self.word("report.steps", for: count)
        case .trainingSessions: Self.word("report.sessions", for: count)
        case .exerciseMinutes, .trainingMinutes: tr("report.minutes")
        default: "%"
        }
    }

    func target(_ target: GoalTarget, unit: Bool = true) -> String {
        let number: (Rational?) -> String = { self.number($0) }
        guard target.style == .range, let upper = target.upper else {
            return unit ? value(target.value) : number(target.value)
        }
        return number(min(target.value, upper)) + "–" + (unit ? value(max(target.value, upper)) : number(max(target.value, upper)))
    }

    /// The word of a plural form without its number, for places that set the two apart.
    static func word(_ key: String, for count: Int) -> String {
        String(tr(key, count).drop { $0.isNumber || $0.isWhitespace })
    }

    private static func isDigitAboveZero(_ character: Character) -> Bool { character.isNumber && character != "0" }

    /// True when the difference is too small to show at this metric's precision.
    func isNegligible(_ change: Rational) -> Bool { !number(change).contains(where: Self.isDigitAboveZero) }
}

// MARK: - What a number covers

extension MetricFormat {
    /// What kind of number this is, where the name alone does not say it.
    func kindNote(_ value: Rational?, gap: TimeInterval = 0) -> String? {
        guard let value else { return nil }
        let isEven = isNegligible(value)
        return switch metric {
        case .totalBurn: tr("report.healthEstimate")
        // More was burned than is known. Zero is a deficit then, and a surplus may be none.
        case .balance where gap > 0: tr(isEven || value.isNegative ? "energy.deficit" : "energy.surplusRecorded")
        case .balance: tr(isEven ? "energy.even" : value.isNegative ? "energy.deficit" : "energy.surplus")
        default: nil
        }
    }

    /// "≥ 2 250 ккал" for a burn that lacks hours, and "≤ −300 ккал" for a balance.
    func bound(_ text: String, gap: TimeInterval?) -> String {
        guard let gap, gap > 0 else { return text }
        return (metric == .balance ? "≤" : "≥") + "\u{00A0}" + text
    }

    /// Hours of burn that a day lacks, for the two metrics that are made of it.
    func gap(on date: LocalDate, in report: Report) -> TimeInterval? {
        guard [.totalBurn, .balance].contains(metric) else { return nil }
        return report.energy.days.first { $0.date == date }?.gap
    }

    /// "з’їдено 1 800 ккал, витрачено 2 400 ккал": the two sides of the balance of a day.
    func inAndOut(on date: LocalDate, in report: Report) -> String {
        let energy = report.energy.days.first { $0.date == date }
        let burn = display.energy(energy?.burn)
        return tr("report.inAndOut", display.energy(energy?.intake), energy?.gap == nil ? burn : "≥\u{00A0}" + burn)
    }

    /// Known amount of the period.
    func total(_ line: MetricReport, unit: Bool = true) -> String { known(line.figure.actual, of: line, unit: unit) }

    /// "≥" when something eaten has no known value, as on Today.
    private func known(_ amount: Rational?, of line: MetricReport, unit: Bool = true) -> String {
        let text = unit ? value(amount) : number(amount)
        guard amount != nil else { return text }
        return hasUnknown(line) ? "≥\u{00A0}" + text : bound(text, gap: line.gap)
    }

    private func hasUnknown(_ line: MetricReport) -> Bool {
        [line.sources?.food.coverage, line.sources?.supplements.coverage].contains(.partial)
    }

    /// "Поки що 6 100 з 6 600 ккал, на весь тиждень 15 400": the part that has passed against its own targets, and the
    /// whole period next to it. An amount and its target always cover the same days.
    func progressNote(_ line: MetricReport, in report: Report) -> String? {
        guard report.scope != .day else { return nil }
        guard let target = line.target, !isReference else {
            return line.figure.actual == nil ? nil : tr("report.total", total(line))
        }
        if target.full.days < report.range.count { return partlyCovered(line, target, in: report) }
        guard line.figure.actual != nil else { return tr("report.fullTarget.\(report.scope.rawValue)", self.target(target.full.target)) }
        if report.isOver { return tr("report.ofTarget", total(line, unit: false), self.target(target.full.target)) }
        // Daily targets are no part of one for the whole period, so nothing of it is due by today.
        guard target.explicit == nil, let elapsed = target.elapsed else {
            return tr("report.soFarFree.\(report.scope.rawValue)", total(line), self.target(target.full.target, unit: false))
        }
        if elapsed == target.full { return tr("report.soFarOf", total(line, unit: false), self.target(elapsed.target)) }
        return tr(
            "report.soFar.\(report.scope.rawValue)", known(elapsed.actual, of: line, unit: false), self.target(elapsed.target),
            self.target(target.full.target, unit: false)
        )
    }

    /// "Разом 14 700 ккал. 4 дні з ціллю: 8 400 з 9 600 ккал": a goal that began or ended on the way is compared with
    /// its own days, and they are counted.
    private func partlyCovered(_ line: MetricReport, _ target: TargetReport, in report: Report) -> String {
        let days = tr("report.days", target.full.days)
        var sentences: [String] = []
        if line.figure.actual != nil, line.figure.actual != target.full.actual {
            sentences.append(tr(report.isOver ? "report.total" : "report.soFarTotal", total(line)))
        }
        guard let part = target.elapsed, part.actual != nil else {
            return (sentences + [tr("report.targetForDays", days, self.target(target.full.target))]).joined(separator: ". ")
        }
        var compared = tr(
            "report.daysOfTarget", tr("goals.rolledDays", part.days), known(part.actual, of: line, unit: false), self.target(part.target)
        )
        if part.days < target.full.days {
            compared += ", " + tr("report.allDaysOfTarget", days, self.target(target.full.target, unit: false))
        }
        return (sentences + [compared]).joined(separator: ". ")
    }

    /// "лишилось 6 600 ккал", while something can still be eaten. A sum of daily targets has no such rest: it would carry
    /// what was too much or too little from one day to the next.
    func leftNote(_ line: MetricReport, in report: Report) -> String? {
        guard case .nutrient = metric, !report.isOver, line.figure.actual != nil, let target = line.target,
              report.scope == .day || target.explicit != nil, let left = target.remaining, left.isPositive, !isNegligible(left)
        else { return nil }
        // What is not known has been eaten too.
        return tr("report.left", (hasUnknown(line) ? "≤\u{00A0}" : "") + value(left))
    }

    /// "Орієнтир витрат: близько 2 600 ккал на день". Per day like the number it stands under, because days without data
    /// would make every sum look too small.
    func referenceNote(_ line: MetricReport, in report: Report) -> String? {
        guard isReference, let target = line.target else { return nil }
        if let explicit = target.explicit, let period = report.scope.period {
            return tr("report.referenceIs", tr("report.per.\(period.rawValue)", GoalText.target(explicit, self)))
        }
        return tr("report.referenceIs", tr("report.perDay", GoalText.target((target.completeDays ?? target.full).perDay, self)))
    }

    /// How many of the days that have started are behind the number.
    func coverageNote(_ line: MetricReport) -> String? {
        let figure = line.figure
        guard figure.observedDays > 0 else { return nil }
        if metric == .balance {
            return tr("report.balanceDays", tr("report.outOf", tr("report.days", figure.completeDays), figure.days))
        }
        // A day that lacks hours of burn counts, but nobody recorded it in full.
        let known = figure.completeDays > 0 && line.gap == 0
            ? tr("report.fullDays", figure.completeDays) : tr("report.daysWithData", figure.observedDays)
        return tr("report.outOf", known, figure.days)
    }

    /// The days behind the mean, and the change against the period before. "2 повні дні з 5: 4 400 з 4 400 ккал" is what
    /// the bar shows: it leaves out days that are logged in part, and the sentence about the whole period does not.
    func dayNotes(_ line: MetricReport, in report: Report) -> [String?] {
        let coverage = coverageNote(line), change = changeNote(line, in: report)
        guard let target = line.target, !isReference, target.explicit == nil, let whole = target.completeDays,
              whole.days < (target.elapsed ?? target.full).days else { return [Self.joined(coverage, change)] }
        func compared(_ days: String) -> String { tr("report.daysOfTarget", days, number(whole.actual), self.target(whole.target)) }
        // Complete days without a target are counted, and only the others are compared.
        return whole.days == line.figure.completeDays
            ? [coverage.map(compared), change?.capitalizedFirst]
            : [compared(tr("report.fullTargetDays", whole.days)), Self.joined(coverage, change)]
    }

    /// Short facts on one line, "5 повних днів з 7 · +47 ккал проти попереднього тижня".
    static func joined(_ notes: String?...) -> String? {
        let text = notes.compactMap(\.self).joined(separator: " · ").capitalizedFirst
        return text.isEmpty ? nil : text
    }

    /// Difference from the period before, on the basis the report engine considers fair.
    func changeNote(_ line: MetricReport, in report: Report) -> String? {
        if case .adherence = metric {
            guard let before = line.prior?.doses, before.eligible > 0 else { return nil }
            return tr("report.before.\(report.scope.rawValue)", Self.taken(before))
        }
        guard let change = line.change else { return nil }
        return isNegligible(change)
            ? tr("report.same.\(report.scope.rawValue)") : tr("report.change.\(report.scope.rawValue)", value(change, signed: true))
    }

    /// "12 з 14": doses taken in full out of those that were due.
    static func taken(_ counts: AdherenceCounts) -> String {
        counts.eligible == 0 ? tr("report.notApplicable") : tr("dose.history.of", counts.taken, counts.eligible)
    }

    /// The doses that were not taken in full, each kind by its name.
    static func others(_ counts: AdherenceCounts) -> String? {
        let parts = [
            (counts.partial, "report.doses.partial"), (counts.skipped, "report.doses.skipped"),
            (counts.unlogged, "report.doses.unlogged"),
        ].filter { $0.0 > 0 }.map { tr($0.1, $0.0) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
