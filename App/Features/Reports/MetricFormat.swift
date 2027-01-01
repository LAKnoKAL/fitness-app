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
        if value == nil || metric == .steps || metric == .trainingSessions { return text }
        if case .adherence = metric { return text + Display.percentSign }
        return text + "\u{00A0}" + unit(for: value)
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
        // English has a comma between the thousands.
        String(tr(key, count).drop { !$0.isLetter })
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

    /// Why a day has no burn or no balance. Each day has one reason, the first that applies.
    func reason(on date: LocalDate, in report: Report) -> String? {
        guard let issue = report.energy.days.first(where: { $0.date == date })?.issues.first(where: { $0.concerns(metric) }) else { return nil }
        // A day without any food is called that everywhere else.
        let hasNoFood = issue == .intakeIncomplete && report.days.contains { $0.date == date && $0.status == .unlogged }
        return hasNoFood ? tr("report.noFood").capitalizedFirst : tr("energy.short.\(issue.rawValue)")
    }

    /// "з’їдено 1 800, витрачено 2 400 ккал": the two sides of the balance of a day.
    func inAndOut(on date: LocalDate, in report: Report) -> String {
        let energy = report.energy.days.first { $0.date == date }
        let burn = display.energy(energy?.burn)
        // One unit for both, or the line does not fit next to the balance.
        return tr(
            "report.inAndOut", display.energy(energy?.intake, unit: energy?.burn == nil), energy?.gap == nil ? burn : "≥\u{00A0}" + burn
        )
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

    /// The total and how it stands against the goal. The first note says what the bar under the number shows. The details are
    /// for the page of the metric, a row of the report would drown in them. An amount and its target always cover the same
    /// days.
    func goalNotes(_ line: MetricReport, in report: Report, repeatingSum: Bool = true) -> (notes: [String?], details: [String?]) {
        guard report.scope != .day else { return ([], []) }
        let actual = line.figure.actual
        let sum = actual == nil || !repeatingSum ? nil : tr(report.isOver ? "report.total" : "report.soFarTotal", total(line))
        guard let target = line.target, !isReference else { return ([sum], []) }
        if target.full.days < report.range.count { return partlyCovered(line, target, sum: sum, in: report) }
        let whole = tr("report.fullTarget.\(report.scope.rawValue)", self.target(target.full.target))
        guard actual != nil else { return ([whole], []) }
        let compared = comparedNote(line)
        if report.isOver { return ([compared, tr("report.ofTarget", total(line, unit: false), self.target(target.full.target))], []) }
        // Daily targets are no part of one for the whole period, so nothing of it is due by today.
        guard target.explicit == nil, let elapsed = target.elapsed else {
            return ([Self.joined(sum, leftNote(line, in: report)), whole], [])
        }
        return (
            [compared, tr("report.soFarOf", known(elapsed.actual, of: line, unit: false), self.target(elapsed.target))],
            [elapsed == target.full ? nil : whole]
        )
    }

    /// "4 дні з ціллю: 8 400 з 9 600 ккал", "Разом 14 700 ккал": a goal that began or ended on the way is compared with its
    /// own days, and they are counted.
    private func partlyCovered(
        _ line: MetricReport, _ target: TargetReport, sum: String?, in report: Report
    ) -> (notes: [String?], details: [String?]) {
        let whole = tr("report.targetForDays", tr("report.days", target.full.days), self.target(target.full.target))
        guard let part = target.elapsed, part.actual != nil else { return ([whole, sum], []) }
        let days = tr("report.daysOfTarget", tr("goals.rolledDays", part.days), known(part.actual, of: line, unit: false), self.target(part.target))
        let rest = part.days < target.full.days ? whole : nil
        if let compared = comparedNote(line) { return ([compared, sum], [days, rest]) }
        return ([days, line.figure.actual == target.full.actual ? nil : sum], [rest])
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

    /// "2 повні дні з 5: 4 200 з 4 800 ккал": what the bar compares once it leaves out days that are logged in part. `nil`
    /// when it leaves out none.
    private func comparedNote(_ line: MetricReport) -> String? {
        guard let target = line.target, !isReference, target.explicit == nil, let whole = target.completeDays,
              whole.days < (target.elapsed ?? target.full).days else { return nil }
        // Complete days without a target are counted, and only the others are compared.
        let days = comparesEveryCompleteDay(line) ? coverageNote(line) : tr("report.fullTargetDays", whole.days)
        return days.map { tr("report.daysOfTarget", $0, number(whole.actual), self.target(whole.target)) }
    }

    private func comparesEveryCompleteDay(_ line: MetricReport) -> Bool { line.target?.completeDays?.days == line.figure.completeDays }

    /// The days behind the mean, unless they have been counted already, and the change against the period before.
    func dayNote(_ line: MetricReport, in report: Report) -> String? {
        let isCounted = comparedNote(line) != nil && comparesEveryCompleteDay(line)
        return Self.joined(isCounted ? nil : coverageNote(line), changeNote(line, in: report))
    }

    /// Short facts on one line, "5 повних днів з 7 · +47 ккал проти попереднього тижня".
    static func joined(_ notes: String?...) -> String? {
        // The dot stays with the fact before it.
        let text = notes.compactMap(\.self).joined(separator: "\u{00A0}· ").capitalizedFirst
        return text.isEmpty ? nil : text
    }

    /// Difference from the period before, on the basis the report engine considers fair. A period that is still running is
    /// compared with as many days of the one before, and then those days are named.
    func changeNote(_ line: MetricReport, in report: Report) -> String? {
        let part = report.elapsed.count < report.range.count ? report.priorRange.map { display.period($0) } : nil
        let scope = report.scope.rawValue
        if case .adherence = metric {
            guard let before = line.prior?.doses, before.eligible > 0 else { return nil }
            let taken = Self.taken(before)
            return part.map { tr("report.before.part", $0, taken) } ?? tr("report.before.\(scope)", taken)
        }
        guard let change = line.change else { return nil }
        if isNegligible(change) { return part.map { tr("report.same.part", $0) } ?? tr("report.same.\(scope)") }
        let text = value(change, signed: true)
        return part.map { tr("report.change.part", text, $0) } ?? tr("report.change.\(scope)", text)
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

extension EnergyIssue {
    /// What is missing about food keeps a day out of the balance only.
    func concerns(_ metric: ReportMetric) -> Bool {
        metric == .balance || metric == .totalBurn && ![.intakeIncomplete, .unresolvedFood].contains(self)
    }
}
