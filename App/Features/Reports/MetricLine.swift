import SwiftUI
import TrackerDomain

/// One metric in one period, put into words: the number, what kind of number it is, and what it covers.
struct MetricLine {
    let name: String
    /// What the number is: a mean per full day, a total, a trend.
    let caption: String
    let number: String
    let unit: String
    /// The same number the way it stands in a row.
    let value: String
    var notes: [String] = []
    /// What else there is to say on the page of the metric.
    var details: [String] = []
    /// Share of the target, for the rule under the number.
    var progress: Double?

    init(_ line: MetricReport, in report: Report, _ format: MetricFormat) {
        switch line.metric {
        case .weight: self.init(weight: report, format)
        case .adherence: self.init(doses: line, in: report, format)
        case .trainingSessions, .trainingMinutes: self.init(total: line, in: report, format)
        default:
            if report.scope != .day {
                self.init(mean: line, in: report, format)
            } else if [.totalBurn, .balance].contains(line.metric), let day = report.energy.days.first {
                self.init(day, line, in: report, format)
            } else {
                self.init(total: line, in: report, format)
            }
        }
    }

    private init(
        _ format: MetricFormat, name: String? = nil, caption: String, number: String, unit: String, value: String, notes: [String?],
        details: [String?] = [], progress: Double?
    ) {
        self.name = name ?? format.name
        self.caption = caption
        self.number = number
        self.unit = unit
        self.value = value
        self.notes = notes.compactMap(\.self)
        self.details = details.compactMap(\.self)
        self.progress = progress
    }

    /// Daily amounts are compared as an average day, because that is what a daily target is about.
    private init(mean line: MetricReport, in report: Report, _ format: MetricFormat) {
        let figure = line.figure, goal = format.goalNotes(line, in: report)
        let notes: [String?] = [format.kindNote(figure.completeDayMean ?? figure.observedDayMean, gap: line.gap)] + goal.notes + [
            format.referenceNote(line, in: report), format.dayNote(line, in: report),
            line.gap > 0 ? EnergyWords.gap(line.gap, format.display) : nil,
        ]
        // Complete days against their own targets, or everything so far while none is complete. A target for the whole
        // period has no days of its own, so it fills up with the period.
        let compared = line.target.map { $0.explicit == nil ? $0.completeDays ?? $0.elapsed ?? $0.full : $0.full }
        let progress = format.isReference ? nil : Self.share(compared)
        if let mean = figure.completeDayMean {
            self.init(
                format, caption: tr(line.gap > 0 ? "report.meanRecorded" : "report.mean"),
                number: format.bound(format.number(mean), gap: line.gap), unit: format.unit(for: mean),
                value: format.bound(tr("report.perDay", format.value(mean)), gap: line.gap), notes: notes, details: goal.details,
                progress: progress
            )
        } else if let mean = figure.observedDayMean {
            // Partly recorded days can only be short of the truth, so their mean is a lower bound.
            self.init(
                format, caption: tr("report.meanRecorded"), number: "≥\u{00A0}" + format.number(mean), unit: format.unit(for: mean),
                value: "≥\u{00A0}" + tr("report.perDay", format.value(mean)), notes: notes, details: goal.details, progress: progress
            )
        } else {
            // The chart may show a part of the burn, so the dash needs its reason.
            let reason = report.elapsed.days.reversed().lazy.compactMap { format.reason(on: $0, in: report) }.first
            self.init(
                format, caption: tr("report.noData"), number: Display.unknown, unit: format.unit(for: nil), value: Display.unknown,
                notes: [reason] + notes, details: goal.details, progress: progress
            )
        }
    }

    /// Burn and balance of one day in the words of Today: the whole day, or the part of it that has been recorded.
    private init(_ day: DayEnergy, _ line: MetricReport, in report: Report, _ format: MetricFormat) {
        let words = EnergyWords(energy: day, display: format.display), isBurn = line.metric == .totalBurn
        let known = isBurn ? words.burn : words.balance
        let title = isBurn ? words.burnTitle : words.balanceTitle, unit = format.unit(for: known)
        // Hours can be missing from a day whose balance is not known at all.
        let number = isBurn ? words.burnValue : known.map { format.bound(format.number($0), gap: day.gap) } ?? Display.unknown
        self.init(
            format, name: title, caption: title, number: number, unit: unit,
            value: known == nil ? tr("energy.unknown") : number + "\u{00A0}" + unit,
            notes: [
                isBurn ? format.kindNote(known) : words.balanceMeaning, known == nil ? words.shortReason : words.gap,
                format.referenceNote(line, in: report), format.changeNote(line, in: report)?.capitalizedFirst,
            ],
            progress: nil
        )
    }

    private init(total line: MetricReport, in report: Report, _ format: MetricFormat) {
        let actual = line.figure.actual
        let isDay = report.scope == .day
        let isPartial = actual != nil && line.figure.coverage == .partial
        // Next to a total the target alone is enough, as long as both cover the same days and nothing is still to come.
        var target = (notes: [String?](), details: [String?]())
        if !format.isReference, let full = line.target?.full {
            target = isDay || (report.isOver && full.days == report.range.count)
                ? ([MetricFormat.joined(tr("report.targetIs", GoalText.target(full.target, format)), format.leftNote(line, in: report))], [])
                : format.goalNotes(line, in: report, repeatingSum: false)
        }
        // The row already shows the total, so only what is missing from it needs words.
        let isWhole = line.figure.completeDays == line.figure.days
        let coverage = isDay ? (isPartial ? tr("report.partialDay") : nil) : isWhole ? nil : format.coverageNote(line)
        self.init(
            format, caption: actual == nil ? tr("report.noData") : tr("report.caption.\(report.scope.rawValue)"),
            number: format.total(line, unit: false), unit: format.unit(for: actual), value: format.total(line),
            notes: [format.kindNote(actual), format.referenceNote(line, in: report)] + target.notes + [
                MetricFormat.joined(coverage, format.changeNote(line, in: report)),
            ],
            details: target.details, progress: format.isReference ? nil : Self.share(line.target?.full)
        )
    }

    /// The trend, never a sum and never a single reading.
    private init(weight report: Report, _ format: MetricFormat) {
        let end = report.weight.end, measured = report.weight.observations.count
        let target = report[.weight]?.target.map { tr("report.targetIs", GoalText.target($0.full.target, format)) }
        // The days of the period and those behind the mean are two counts, unless both are the same seven days.
        let weighed = report.scope == .day ? (end.mean == nil ? end.observedDays : 0) : measured
        let counts = MetricFormat.joined(
            weighed > 0 ? tr("report.weighings", weighed) : nil,
            end.mean == nil || end.range == report.elapsed
                ? nil : end.observedDays == end.range.count ? tr("report.wholeTrend") : tr("report.inTrend", end.observedDays)
        )
        self.init(
            format, caption: end.mean == nil ? tr("report.noTrend") : tr("report.trend"), number: format.number(end.mean),
            unit: format.unit(for: end.mean), value: format.value(end.mean),
            notes: [
                end.mean == nil && measured + end.observedDays > 0 ? tr("report.trendNeeds") : nil, counts,
                Self.weightChange(report, format)?.capitalizedFirst, target,
            ],
            progress: nil
        )
    }

    private static func weightChange(_ report: Report, _ format: MetricFormat) -> String? {
        let isWholePeriod = report.weight.change != nil
        guard let change = report.weight.change ?? report.weight.recentChange else { return nil }
        if change.direction == .steady { return tr("report.weightSteady") }
        let key = isWholePeriod ? "report.weightSince.\(report.scope.rawValue)" : "report.change.last7Days"
        return tr(key, format.value(change.kilograms, signed: true))
    }

    private init(doses line: MetricReport, in report: Report, _ format: MetricFormat) {
        let counts = line.figure.doses ?? AdherenceCounts()
        let target = line.target.map { tr("report.targetIs", GoalText.target($0.full.target, format)) }
        self.init(
            format, caption: tr("report.takenInFull"), number: String(counts.taken), unit: tr("report.ofDue", counts.eligible),
            value: MetricFormat.taken(counts),
            notes: [
                MetricFormat.others(counts)?.capitalizedFirst, format.changeNote(line, in: report)?.capitalizedFirst, target,
            ],
            details: [counts.eligible == 0 ? tr("report.nothingDue") : nil], progress: line.figure.actual?.doubleValue
        )
    }

    /// Nothing known yet is an empty line, no target is none at all.
    private static func share(_ comparison: TargetComparison?) -> Double? {
        comparison.map { $0.actual?.divided(by: $0.target.ceiling)?.doubleValue ?? 0 }
    }
}

/// Name and number on one line, and under them in small print what the number covers.
struct MetricRow: View {
    let line: MetricLine
    var opens = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Space.xs) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text(line.name)
                        Spacer(minLength: Space.m)
                        number
                        if opens { Disclosure() }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(line.name)
                            number
                        }
                        Spacer(minLength: Space.s)
                        if opens { Disclosure() }
                    }
                }
                ForEach(line.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.inkSoft) }
            }
            .padding(.vertical, Space.m)
            if let progress = line.progress { RuleMeter(progress: progress, weight: .light) } else { Rule() }
        }
        .foregroundStyle(.ink)
        .multilineTextAlignment(.leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var number: some View { Text(line.value).fontWeight(.semibold).monospacedDigit() }
}
