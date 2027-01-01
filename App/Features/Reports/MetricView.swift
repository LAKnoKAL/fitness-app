import SwiftUI
import TrackerDomain

/// One metric of a report: its number, its days, and every record behind them.
struct MetricView: View {
    @Environment(AppModel.self) private var app
    let metric: ReportMetric
    let page: ReportPage
    @State private var state = LoadState<ReportContent>.loading
    @State private var editor: GoalEditorStart?

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            if let line = content.report[metric] {
                let format = MetricFormat(metric: metric, display: app.display, productNames: content.productNames)
                LabelList {
                    headline(MetricLine(line, in: content.report, format), content)
                    if content.report.scope != .day { MetricChart(line: line, content: content, format: format) }
                    MetricGoal(line: line, content: content, format: format) { editor = $0 }
                    MetricComparison(line: line, report: content.report, format: format)
                    if let sources = line.sources { MetricSources(sources: sources, report: content.report, format: format) }
                    if [.totalBurn, .balance].contains(metric), app.health.state(of: metric, over: content.report.elapsed) != .reading {
                        MissingDays(report: content.report, format: format)
                    }
                    MetricDays(line: line, report: content.report, format: format)
                }
                .navigationTitle(format.name)
            } else {
                LabelPage { EmptyNote(tr("report.empty"), hint: tr("diary.emptyDayHint")) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editor) { GoalEditorSheet(start: $0).labelStyles() }
        .reloadsReport(for: page, in: app, load)
    }

    private func headline(_ words: MetricLine, _ content: ReportContent) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                Text(app.display.title(content.report.scope, content.report.range, today: app.today)).foregroundStyle(.inkSoft)
                HealthNote(metric: metric, days: content.healthDays)
                if !isAwaited(content) {
                    Text(words.caption).font(.headline).padding(.top, Space.s)
                    HeroNumber(text: words.number, unit: words.unit).accessibilityIdentifier("metric.value")
                    if let progress = words.progress { RuleMeter(progress: progress).padding(.bottom, Space.s) }
                    ForEach(words.notes + words.details, id: \.self) { note in
                        Text(note).font(.subheadline).foregroundStyle(.inkSoft).padding(.bottom, Space.xs)
                    }
                }
            }
            .listRowSeparator(.hidden)
            .accessibilityElement(children: .contain)
        }
    }

    /// While the first numbers are on their way, "no data" would claim too much.
    private func isAwaited(_ content: ReportContent) -> Bool {
        content.report[metric]?.figure.actual == nil && app.health.state(of: metric, over: content.healthDays) == .reading
    }

    private func load() async {
        do {
            state = .loaded(try await app.report(page))
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

/// The picture that suits the metric: bars for amounts of a day, a line for weight.
private struct MetricChart: View {
    @Environment(AppModel.self) private var app
    let line: MetricReport
    let content: ReportContent
    let format: MetricFormat

    private var report: Report { content.report }
    private var weight: WeightContent {
        WeightContent(items: [], trend: content.weight, goal: line.target?.full.target)
    }

    var body: some View {
        ListSection(tr("report.byDay")) {
            VStack(alignment: .leading, spacing: Space.s) {
                switch line.metric {
                case .energyIntake:
                    EnergyChart(report: report)
                    GapNote(report: report)
                case .weight:
                    WeightChart(plot: WeightPlot(weight, over: report.range, unit: app.preferences.massUnit))
                default:
                    DayChart(
                        title: format.name + ", " + app.display.period(report.range), unit: unit, days: report.range,
                        series: [DayChart.Series(name: format.name, tint: tint, points: points)], targets: line.series,
                        targetName: tr(format.isReference ? "chart.reference" : "chart.target"), partialName: partialName,
                        places: format.places, scale: scale, label: { format.value($0) }
                    )
                }
            }
            .padding(.bottom, Space.s)
            .listRowSeparator(.hidden)
        }
    }

    /// A day that lacks hours of burn is not drawn as a whole one.
    private var points: [DayPoint] {
        switch line.metric {
        case .totalBurn: report.burnPoints
        case .balance:
            line.series.map { point in
                format.gap(on: point.date, in: report) == nil ? point : DayPoint(date: point.date, value: point.value, coverage: .partial)
            }
        default: line.series
        }
    }

    /// Energy that leaves the body is drawn in clay everywhere.
    private var tint: Color { [.activeEnergy, .restingEnergy, .totalBurn].contains(line.metric) ? Theme.clay : Theme.ink }

    /// "In part" is the word for a dose that was not taken whole.
    private var partialName: String? { if case .adherence = line.metric { tr("chart.noAnswer") } else { nil } }

    private var unit: String {
        switch line.metric {
        case .steps: tr("report.axis.steps")
        case .trainingSessions: tr("report.axis.sessions")
        default: format.unit(for: nil)
        }
    }

    private var scale: (Rational) -> Rational {
        if format.isEnergy { return app.display.energyValue }
        if case .adherence = line.metric { return { $0 * 100 } }
        return { $0 }
    }
}

/// The target of the period with every way of counting it, so that a weekly goal and seven daily ones never look
/// like one number.
private struct MetricGoal: View {
    @Environment(AppModel.self) private var app
    let line: MetricReport
    let content: ReportContent
    let format: MetricFormat
    let onEdit: (GoalEditorStart) -> Void

    private var report: Report { content.report }

    var body: some View {
        if let goal = line.metric.goalMetric {
            Section {
                if let target = line.target {
                    ForEach(dailyTargets, id: \.0.start) { days, target in
                        LabelRow(
                            name: dailyName, value: GoalText.target(target, format),
                            detail: dailyTargets.count > 1 || days.count < report.range.count ? app.display.period(days) : nil
                        )
                    }
                    if let explicit = target.explicit, let period = report.scope.period {
                        LabelRow(name: GoalText.period(period, of: goal), value: GoalText.target(explicit, format))
                        if !format.isReference, let rolled = target.rolled {
                            LabelRow(name: tr("goals.rolled"), value: format.target(rolled), detail: GoalText.rolledNote(target, format))
                        }
                    }
                    if let status { LabelRow(name: tr("report.status"), value: status) }
                    if report.scope != .day, judgedDays > 0 {
                        LabelRow(
                            name: tr("report.daysMet"), value: tr("dose.history.of", target.dayStatuses[.met] ?? 0, judgedDays),
                            detail: target.dayStatuses[.unknown].map { tr("report.days", $0) + ": " + tr("report.status.unknown") }
                        )
                        .accessibilityIdentifier("metric.daysMet")
                    }
                }
                let current = goalInForce(goal)
                Button(GoalText.changeTitle(of: goal, isSet: line.target != nil)) { onEdit(current) }
                    .rowActionStyle()
                    .accessibilityIdentifier("metric.goal")
                if !format.isReference, let period = report.scope.period, period != .day, current == .change(goal, .day) {
                    Button(tr(goal == .weight ? "goals.setEnd.\(period.rawValue)" : "goals.setWhole.\(period.rawValue)")) {
                        onEdit(.change(goal, period))
                    }
                    .rowActionStyle()
                    .accessibilityIdentifier("metric.goal.whole")
                }
            } header: {
                ListTitle(tr(format.isReference ? "goals.burnReference" : "report.goal"))
            } footer: {
                if format.isReference {
                    ListNote(tr("goals.burnReferenceHint"))
                } else if line.target?.rolled != nil, line.target?.explicit != nil {
                    ListNote(tr("goals.notAdded"))
                }
            }
        }
    }

    /// Days that are over, and today once nothing can change its answer.
    private var judgedDays: Int { line.target?.dayStatuses.filter { $0.key != .undecided }.values.reduce(0, +) ?? 0 }

    private var dailyName: String {
        format.isReference ? tr("goals.per.day") : tr(line.metric == .weight ? "report.goal" : "goals.perDay")
    }

    /// The goal that can be changed from here: the one-off of the period on this page while it runs, a goal of its own for
    /// periods of this length, or the daily one. What applied in the past stays as it was.
    private func goalInForce(_ goal: GoalMetric) -> GoalEditorStart {
        guard let period = report.scope.period else { return .change(goal, .day) }
        let start = app.calendar.range(period, containing: app.today).start
        if report.range.start == start, let once = content.goals.override(for: goal, period: period, start: start) {
            return .oneOff(once)
        }
        return .change(goal, content.goals.revision(for: goal, period: period, on: start)?.target == nil ? .day : period)
    }

    /// Daily targets of the period, days with the same one joined.
    private var dailyTargets: [(DayRange, GoalTarget)] {
        line.series.reduce(into: []) { found, point in
            guard let target = point.target else { return }
            if let last = found.last, last.0.end == point.date, last.1 == target {
                found[found.count - 1].0 = DayRange(start: last.0.start, end: point.date.adding(days: 1))
            } else {
                found.append((DayRange(day: point.date), target))
            }
        }
    }

    /// States a fact about the numbers. None of the words is a verdict.
    private var status: String? {
        guard let target = line.target, let status = target.status else { return nil }
        guard [.below, .above].contains(status), let distance = target.full.difference?.magnitude else {
            // Only a range has bounds to be within.
            return tr("report.status.\(status.rawValue)" + (status == .met ? ".\(target.full.target.style.rawValue)" : "")).capitalizedFirst
        }
        guard case .adherence = line.metric else { return tr("report.status.\(status.rawValue)By", format.value(distance)) }
        // The page counts doses and the goal is a share. A dose without an answer may have been taken, and then the share is
        // another one.
        let words = tr("report.status.\(status.rawValue)")
        return line.figure.doses?.unlogged == 0 ? format.value(line.figure.actual) + ", " + words : words.capitalizedFirst
    }
}

/// The same number one period earlier, with its own coverage, or the reason there is nothing to compare.
private struct MetricComparison: View {
    @Environment(AppModel.self) private var app
    let line: MetricReport
    let report: Report
    let format: MetricFormat

    /// The means of two neighbouring days share six days, so a day has nothing to compare its weight with.
    private var hasComparison: Bool { line.metric != .weight || report.scope != .day }

    var body: some View {
        if hasComparison, let range = report.priorRange, let prior = line.prior {
            Section {
                LabelRow(name: app.display.period(range), value: value(prior), detail: coverage(prior))
                if let change = line.change {
                    if case .adherence = line.metric {
                        LabelRow(
                            name: tr("report.share"), value: tr("report.shares", format.value(line.figure.actual), format.value(prior.actual))
                        )
                    } else {
                        LabelRow(
                            name: tr("goals.difference"),
                            value: format.isNegligible(change) ? tr("report.noDifference") : format.value(change, signed: true)
                        )
                    }
                }
            } header: {
                ListTitle(tr("report.comparison"))
            } footer: {
                if line.change == nil {
                    ListNote(reason)
                } else if isTraining, prior.days != line.figure.days {
                    ListNote(tr("report.sameLength"))
                }
            }
        }
    }

    private var isTraining: Bool { [.trainingSessions, .trainingMinutes].contains(line.metric) }

    private var reason: String {
        tr(line.metric == .weight ? "report.cannotCompare.weight" : isTraining ? "report.cannotCompare.training" : "report.cannotCompare")
    }

    private func value(_ prior: MetricFigure) -> String {
        switch line.metric {
        case .weight, .trainingSessions, .trainingMinutes: format.value(prior.actual)
        case .adherence: MetricFormat.taken(prior.doses ?? AdherenceCounts())
        default: prior.completeDayMean.map { format.bound(tr("report.perDay", format.value($0)), gap: line.priorGap) } ?? Display.unknown
        }
    }

    private func coverage(_ prior: MetricFigure) -> String? {
        switch line.metric {
        case .weight: tr("report.weighings", prior.observedDays)
        case .adherence: prior.doses.flatMap(MetricFormat.others)
        default: tr("report.outOf", tr(line.priorGap > 0 ? "report.daysWithData" : "report.fullDays", prior.completeDays), prior.days).capitalizedFirst
        }
    }
}

/// Food and supplements apart. Plans are named so that nobody looks for them in the total.
private struct MetricSources: View {
    @Environment(AppModel.self) private var app
    let sources: NutrientSources
    let report: Report
    let format: MetricFormat

    var body: some View {
        if case .nutrient(let id) = format.metric {
            ListSection(tr("report.sources")) {
                if sources.supplements.knownValue != nil {
                    LabelRow(name: tr("report.fromFood"), value: app.display.total(id, sources.food))
                    LabelRow(name: tr("report.fromSupplements"), value: app.display.total(id, sources.supplements))
                }
                if sources.planned.knownValue != nil {
                    LabelRow(name: tr("diary.planned"), value: app.display.total(id, sources.planned), detail: tr("diary.plannedHint"))
                }
                Button { app.router.push(.contributors(id, report.range)) } label: {
                    LabelRow(name: tr("report.biggestSources"), value: "", opens: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("metric.sources")
            }
        }
    }
}

/// Why some days are left out of burn and balance. Every day stands under one reason, the same as in the list of days.
private struct MissingDays: View {
    let report: Report
    let format: MetricFormat

    var body: some View {
        let reasons = Dictionary(grouping: report.elapsed.days.compactMap { format.reason(on: $0, in: report) }) { $0 }
        if !reasons.isEmpty {
            ListSection(tr("report.missingDays")) {
                ForEach(reasons.keys.sorted(), id: \.self) { LabelRow(name: $0, value: tr("report.days", reasons[$0]?.count ?? 0)) }
            }
        }
    }
}

/// Days of the period, newest first. A day opens the records that add up to it, and a day without any the place where
/// they can be added.
private struct MetricDays: View {
    @Environment(AppModel.self) private var app
    let line: MetricReport
    let report: Report
    let format: MetricFormat

    var body: some View {
        let items = report.contributors(to: line.metric)
        if report.scope == .day {
            ListSection(tr("contributors.items")) {
                if items.isEmpty {
                    // The day may have been read, only not in full.
                    if [.totalBurn, .balance].contains(line.metric), let open = opening(report.range.start) {
                        Button(tr("report.openActivity"), action: open).rowActionStyle().accessibilityIdentifier("metric.openDay")
                    } else {
                        Text(tr("contributors.none")).foregroundStyle(.inkSoft).padding(.vertical, Space.m)
                    }
                }
                ForEach(items) { ContributionRow(contribution: $0, report: report, format: format) }
            }
        } else {
            let contributions = Dictionary(grouping: items, by: \.date)
            ListSection(tr("report.section.days")) {
                let points = points
                if points.isEmpty { Text(tr("weight.periodEmpty")).foregroundStyle(.inkSoft).padding(.vertical, Space.m) }
                ForEach(points) { point in
                    if let items = contributions[point.date], !isOneNumber {
                        DisclosureGroup {
                            ForEach(items) { ContributionRow(contribution: $0, report: report, format: format) }
                            if let open = completing(point.date) {
                                Button(tr("energy.openDay"), action: open).rowActionStyle().accessibilityIdentifier("metric.openDay")
                            }
                        } label: {
                            // On the group it would take the place of the identifiers inside.
                            row(point).accessibilityIdentifier("metric.day.\(point.date.iso)")
                        }
                        .disclosureGroupStyle(RowDisclosureStyle())
                    } else if let open = opening(point.date) {
                        Button(action: open) { row(point, opens: true) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("metric.day.\(point.date.iso)")
                    } else {
                        row(point)
                    }
                }
            }
        }
    }

    /// Nobody steps on the scales every day, and days without a weight would bury the others.
    private var points: [DayPoint] {
        line.series.filter { report.elapsed.contains($0.date) && (line.metric != .weight || $0.value != nil) }.reversed()
    }

    /// What Apple Health says about a day is one number, and the page of the day explains it. There is nothing to unfold.
    private var isOneNumber: Bool {
        [.activeEnergy, .restingEnergy, .totalBurn, .balance, .steps, .exerciseMinutes].contains(line.metric)
    }

    private func row(_ point: DayPoint, opens: Bool = false) -> some View {
        LabelRow(
            name: app.display.dayTitle(point.date, today: app.today), value: value(point), detail: note(point),
            target: target(of: point).map { "/ " + format.target($0) }, opens: opens, isMissing: isMissing(point)
        )
    }

    /// Food that is missing from a day, or the mark that nothing is, belongs to the day and not to one of its meals.
    private func completing(_ date: LocalDate) -> (() -> Void)? {
        guard case .nutrient = line.metric, date < app.today, day(date)?.status != .complete else { return nil }
        return opening(date)
    }

    /// Where a day without records can be looked at: Today for food, its own screen for what Apple Health knows.
    private func opening(_ date: LocalDate) -> (() -> Void)? {
        switch line.metric {
        case .weight, .adherence: return nil
        case .nutrient:
            return {
                app.selectedDay = date
                app.router.show(.today)
            }
        default: return { app.router.push(.activity(date)) }
        }
    }

    /// Weight is not eaten up towards its goal, and nobody has to reach the burn reference. Doses are counted here, and their
    /// goal is a share.
    private func target(of point: DayPoint) -> GoalTarget? {
        if case .adherence = line.metric { return nil }
        return point.value == nil || line.metric == .weight || format.isReference ? nil : point.target
    }

    /// The part of a day whose burn is not known as a whole. The chart draws it as an outline.
    private func recorded(_ point: DayPoint) -> Rational? {
        guard line.metric == .totalBurn, point.value == nil else { return nil }
        return report.energy.days.first { $0.date == point.date }?.burnSoFar
    }

    /// A word stands where the number would be.
    private func isMissing(_ point: DayPoint) -> Bool {
        if case .adherence(let product) = line.metric { return counts(product, on: point.date).eligible == 0 }
        return point.value == nil && recorded(point) == nil
    }

    private func value(_ point: DayPoint) -> String {
        if case .adherence(let product) = line.metric { return MetricFormat.taken(counts(product, on: point.date)) }
        if let part = recorded(point) { return "≥\u{00A0}" + format.value(part) }
        if point.value == nil { return emptyWord(point.date) }
        return target(of: point) == nil
            ? format.bound(format.value(point.value), gap: format.gap(on: point.date, in: report)) : format.number(point.value)
    }

    private func emptyWord(_ date: LocalDate) -> String {
        guard case .nutrient = line.metric else {
            if isAwaited(date) { return tr("report.beingRead") }
            // Health can have numbers for the day. Only the burn or the balance cannot be told from them.
            return tr([.totalBurn, .balance].contains(line.metric) ? "energy.unknown" : "report.noData")
        }
        guard let day = day(date), day.status != .open else { return tr("report.notYet") }
        // Food is there, only nobody knows how much of this it has.
        return tr(day.intake.consumed.isEmpty ? "chart.noRecord" : "report.notStated")
    }

    private func note(_ point: DayPoint) -> String? {
        if case .adherence(let product) = line.metric { return MetricFormat.others(counts(product, on: point.date)) }
        if point.value == nil { return isAwaited(point.date) ? nil : format.reason(on: point.date, in: report) }
        let gap = format.gap(on: point.date, in: report).map { EnergyWords.gap($0, app.display) }
        if line.metric == .balance { return MetricFormat.joined(format.inAndOut(on: point.date, in: report), gap?.lowercasedFirst) }
        if let gap { return gap }
        guard point.coverage == .partial else { return nil }
        guard case .nutrient = line.metric else { return tr("report.partialData") }
        if !point.describesDay { return tr("report.noFood") }
        return tr(day(point.date)?.status == .complete ? "report.partialValues" : "chart.partial")
    }

    private func isAwaited(_ date: LocalDate) -> Bool { app.health.state(of: line.metric, over: DayRange(day: date)) == .reading }

    private func day(_ date: LocalDate) -> Report.Day? { report.days.first { $0.date == date } }

    private func counts(_ product: UUID?, on date: LocalDate) -> AdherenceCounts {
        let doses = day(date)?.doses ?? [:]
        return product.map { doses[$0] ?? AdherenceCounts() } ?? doses.values.reduce(AdherenceCounts(), +)
    }
}

/// A row that unfolds, with the same arrow as the rows that open a page. It points down once the row is open.
private struct RowDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        // Side by side and not in a stack, so that the list keeps every record in a row of its own.
        Button { withAnimation { configuration.isExpanded.toggle() } } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                configuration.label
                Disclosure().rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(tr(configuration.isExpanded ? "report.expanded" : "report.collapsed"))
        if configuration.isExpanded { configuration.content }
    }
}

/// One record behind a number. Tapping it opens the original, where it can be corrected.
private struct ContributionRow: View {
    @Environment(AppModel.self) private var app
    let contribution: Report.Contribution
    let report: Report
    let format: MetricFormat

    var body: some View {
        let words = words
        Button { app.router.push(contribution.route) } label: {
            LabelRow(name: words.name, value: value, detail: words.detail, opens: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("contribution.row")
    }

    private var value: String {
        if case .doses(let product, let date) = contribution.source {
            return MetricFormat.taken(report.days.first { $0.date == date }?.doses[product] ?? AdherenceCounts())
        }
        let text = format.value(contribution.value)
        guard contribution.value != nil else { return text }
        return contribution.coverage == .partial ? "≥\u{00A0}" + text : format.bound(text, gap: format.gap(on: contribution.date, in: report))
    }

    private var words: (name: String, detail: String?) {
        switch contribution.source {
        case .record(let key) where key.kind == .meal:
            let meal = report.days.first { $0.date == contribution.date }?.intake.consumed.first { $0.id == key.id }
            return (meal?.displayName ?? tr("meal.title"), meal.map { tr("meal.\($0.slot.rawValue)") })
        case .record: return (app.display.dayText(contribution.date, weekday: true), nil)
        case .supplements: return (tr("report.fromSupplements"), nil)
        case .healthDay: return ("Apple Health", nil)
        case .workout(let id):
            let workout = report.workouts.first { $0.id == id }
            let name = workout.map { MovementText.name(of: $0) } ?? tr("activity.workout.other")
            return (name, workout.map { MovementText.detail(of: $0, minutes: nil, app.display) })
        case .doses(let product, _):
            return (MetricFormat(metric: .adherence(product), display: app.display, productNames: format.productNames).name, nil)
        case .day(let date): return (tr("report.dayBalance"), format.inAndOut(on: date, in: report))
        }
    }
}

extension Report.Contribution {
    /// Where the original can be looked at and corrected. A list of doses opens at the day this one belongs to, however
    /// long ago that was.
    var route: Route {
        switch source {
        case .record(let key): key.kind == .meal ? .meal(key.id) : .weight
        case .supplements(let day): .doseHistory(nil, on: day)
        case .doses(let product, let day): .doseHistory(product, on: day)
        case .healthDay(let day), .day(let day): .activity(day)
        case .workout: .activity(date)
        }
    }
}
