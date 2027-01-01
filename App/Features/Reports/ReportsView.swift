import SwiftUI
import TrackerDomain

/// Day, week, month or the last seven days. Every number says what it covers and opens what it is made of.
struct ReportsView: View {
    @Environment(AppModel.self) private var app
    @State private var page: ReportPage?
    @State private var state = LoadState<ReportContent>.loading
    @State private var isExporting = false

    private var shown: ReportPage { page ?? ReportPage(scope: .week, day: app.today) }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            LabelPage {
                ScopePicker(scope: Binding(get: { shown.scope }, set: { page = ReportPage(scope: $0, day: shown.day) }))
                ReportBody(content: content)
                VStack(spacing: 0) {
                    Rule(weight: .heavy)
                    link(tr("goals.title"), id: "report.goals") { app.router.push(.goals) }
                    link(tr("report.export"), id: "report.export") { isExporting = true }
                }
            }
        }
        .navigationTitle(tr("tab.reports"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { PeriodHeader(page: shown) { page = $0 } }
        }
        .sheet(isPresented: $isExporting) {
            NavigationStack { ExportView(page: shown) }.labelStyles()
        }
        .reloadsReport(for: shown, in: app, load)
        #if DEBUG
        .onAppear { if let start = ReportsDemo.takeStart() { page = start } }
        #endif
    }

    private func link(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { LabelRow(name: title, value: "", opens: true) }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
            .overlay(alignment: .bottom) { Rule() }
    }

    private func load() async {
        do {
            state = .loaded(try await app.report(shown))
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

/// The period with the one before and the one after. Tapping the dates opens a calendar. Nothing leads into the future.
struct PeriodHeader: View {
    @Environment(AppModel.self) private var app
    let page: ReportPage
    /// In a form the first arrow stands at the edge that all rows share.
    var startsAtEdge = false
    let onChange: (ReportPage) -> Void
    @State private var isPicking = false

    var body: some View {
        let engine = app.reportEngine
        HStack(spacing: 0) {
            step("chevron.left", label: tr("report.previous"), id: "report.previous", to: page.previous(engine), startsAtEdge ? .leading : .center)
            Button { isPicking = true } label: {
                Text(app.display.title(page.scope, engine.range(page.scope, containing: page.day), today: app.today))
                    .font(.headline)
                    .frame(minWidth: 120, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(tr("today.pickDay"))
            .accessibilityIdentifier("report.period")
            .popover(isPresented: $isPicking) {
                DayPicker(day: page.day) { picked in
                    onChange(ReportPage(scope: page.scope, day: min(picked, app.today)))
                    isPicking = false
                }
                .presentationCompactAdaptation(.popover)
            }
            step("chevron.right", label: tr("report.next"), id: "report.next", to: page.next(engine, today: app.today))
        }
    }

    private func step(
        _ symbol: String, label: String, id: String, to target: ReportPage?, _ alignment: Alignment = .center
    ) -> some View {
        Button { if let target { onChange(target) } } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 40, height: 44, alignment: alignment).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(target == nil ? Theme.hairline : Theme.accent)
        .disabled(target == nil)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// Kind of period.
struct ScopePicker: View {
    @Binding var scope: ReportScope

    var body: some View {
        ChoiceRow(
            options: ReportScope.allCases, selection: $scope, title: { tr("report.scope.\($0.rawValue)") },
            id: { "report.scope.\($0.rawValue)" }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("report.scope"))
    }
}

/// The report itself, without the controls around it.
struct ReportBody: View {
    @Environment(AppModel.self) private var app
    let content: ReportContent

    private var report: Report { content.report }
    private var hasFood: Bool { report.days.contains { [.complete, .partial].contains($0.status) } }
    /// Vitamins from pills count on days without food too.
    private var hasNutrients: Bool {
        report.metrics.contains { line in
            guard case .nutrient(let id) = line.metric, id != .energy else { return false }
            return line.figure.actual != nil
        }
    }

    var body: some View {
        if hasFood {
            EnergyHeadline(content: content)
            if report.scope != .day { EnergyByDay(content: content) }
        } else {
            EmptyNote(tr("report.empty"), hint: tr("diary.emptyDayHint"))
        }
        if hasFood || hasNutrients {
            LabelSection(tr(hasFood ? "diary.meals" : "report.nutrients")) {
                MetricRows(metrics: nutrients, content: content)
                Button { app.router.push(.nutrientCoverage(report.elapsed)) } label: {
                    LabelRow(name: tr("report.otherNutrients"), value: "", opens: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("report.nutrients")
                Rule()
            }
        }
        if hasHealthData {
            LabelSection(tr("report.section.energy")) {
                HealthNote(metric: .totalBurn, days: content.healthDays)
                MetricRows(metrics: [.totalBurn, .activeEnergy, .restingEnergy, .balance], content: content)
            }
            LabelSection(tr("report.section.movement")) {
                MetricRows(metrics: [.steps, .exerciseMinutes, .trainingSessions, .trainingMinutes], content: content)
            }
        } else {
            LabelSection(tr("report.section.energy")) {
                // Only days that have been read can be called days without data.
                HealthNote(metric: .totalBurn, days: content.healthDays) {
                    Notice(.info, tr("report.noHealth"), actionTitle: tr("report.openActivity")) {
                        app.router.push(.activity(min(report.range.last, app.today)))
                    }
                }
            }
            // A goal keeps its line while nothing is known about it.
            let goals = [ReportMetric.activeEnergy, .steps, .trainingSessions, .trainingMinutes].filter { report[$0]?.target != nil }
            if !goals.isEmpty {
                LabelSection(tr("report.section.movement")) { MetricRows(metrics: goals, content: content) }
            }
        }
        if report.modeled.total != nil {
            // A block of its own, so that nobody takes it for something Apple Health measured.
            LabelSection(tr("energy.estimate")) {
                ModeledRow(report: report).accessibilityIdentifier("report.estimate")
                Rule()
                FootNote(tr("energy.estimateHint")).padding(.top, Space.s)
            }
        }
        if !report.weight.observations.isEmpty || report.weight.end.observedDays > 0 || report[.weight]?.target != nil {
            LabelSection(tr("weight.title")) { MetricRows(metrics: [.weight], content: content) }
        }
        ReportDoses(content: content)
    }

    /// What every label states, plus whatever else has a goal. Without any food only what supplements gave.
    private var nutrients: [ReportMetric] {
        report.metrics.filter { line in
            guard case .nutrient(let id) = line.metric, id != .energy else { return false }
            if !hasFood && line.figure.actual == nil { return false }
            if NutrientID.macros.contains(id) || line.target != nil { return true }
            return NutrientID.labelCore.contains(id) && line.figure.actual != nil
        }.map(\.metric)
    }

    private var hasHealthData: Bool {
        [ReportMetric.activeEnergy, .restingEnergy, .steps, .exerciseMinutes, .trainingSessions]
            .contains { report[$0]?.figure.actual != nil }
    }
}

/// Doses of the period: counts against the plan, and next to them what was taken outside it.
private struct ReportDoses: View {
    @Environment(AppModel.self) private var app
    let content: ReportContent

    private var planned: [ReportMetric] {
        content.report.metrics.map(\.metric).filter { if case .adherence(.some) = $0 { true } else { false } }
    }
    /// As needed, during a pause, or on top of the planned amount.
    private var offSchedule: [(product: MedicationProduct, taken: AdherenceReport.OffScheduleUnits)] {
        content.products.flatMap { product in (content.doses.products[product.id]?.offSchedule ?? []).map { (product, $0) } }
            .sorted { $0.product.label.name.localizedStandardCompare($1.product.label.name) == .orderedAscending }
    }
    /// Medicines and vitamins apart, when there are both.
    private var categories: [(category: ProductLabel.Category, counts: AdherenceCounts)] {
        let counts = [ProductLabel.Category.medication, .supplement].map { ($0, content.doses.counts(for: $0, among: content.products)) }
        return counts.allSatisfy { $0.1.eligible > 0 } ? counts : []
    }

    var body: some View {
        let planned = planned, offSchedule = offSchedule
        if !planned.isEmpty || !offSchedule.isEmpty {
            LabelSection(tr("report.section.doses")) {
                // All products together only when there is more than one.
                if planned.count > 1 { MetricRows(metrics: [.adherence(nil)], content: content) }
                ForEach(categories, id: \.category) { category, counts in
                    Button { app.router.push(.doseHistory(nil, on: content.report.range.start)) } label: {
                        LabelRow(name: tr("dose.history.takenOf.\(category.rawValue)"), value: MetricFormat.taken(counts), opens: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("report.taken.\(category.rawValue)")
                    Rule()
                }
                MetricRows(metrics: planned, content: content)
                ForEach(offSchedule, id: \.taken) { product, taken in
                    Button { app.router.push(.doseHistory(product.id, on: content.report.range.start)) } label: {
                        LabelRow(
                            name: product.label.name, value: app.display.units(taken.units, of: taken.label),
                            detail: tr("dose.history.offSchedule"), opens: true
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("report.offSchedule")
                    Rule()
                }
            }
        }
    }
}

/// Rows of one block. Each opens its metric.
private struct MetricRows: View {
    @Environment(AppModel.self) private var app
    let metrics: [ReportMetric]
    let content: ReportContent

    var body: some View {
        ForEach(metrics) { metric in
            if let line = content.report[metric] {
                let format = MetricFormat(metric: metric, display: app.display, productNames: content.productNames)
                MetricLink(metric: metric, content: content) { MetricRow(line: MetricLine(line, in: content.report, format)) }
            }
        }
    }
}

/// What a formula or the person's own number says about the period, named after where it comes from.
struct ModeledRow: View {
    @Environment(AppModel.self) private var app
    let report: Report

    var body: some View {
        if let mean = report.modeled.dayMean, let total = report.modeled.total {
            LabelRow(
                name: ExpenditureText.source(of: app.preferences.expenditure, app.display), value: tr("energy.perDay", app.display.energy(mean)),
                detail: report.scope == .day
                    ? nil : tr("report.estimateTotal", app.display.energy(total), tr("report.days", report.modeled.days))
            )
        }
    }
}

/// Opens one metric of this report.
struct MetricLink<Label: View>: View {
    @Environment(AppModel.self) private var app
    let metric: ReportMetric
    let content: ReportContent
    @ViewBuilder let label: Label

    var body: some View {
        // Through the router like every other screen. A plain link would be dropped as soon as a record is opened on it.
        Button {
            app.router.push(.metric(metric, ReportPage(scope: content.report.scope, day: content.report.range.last)))
        } label: {
            label
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("metric.\(metric.id)")
    }
}

/// Calories: the number the report opens with.
private struct EnergyHeadline: View {
    @Environment(AppModel.self) private var app
    let content: ReportContent

    var body: some View {
        if let line = content.report[.energyIntake] {
            let format = MetricFormat(metric: .energyIntake, display: app.display)
            let words = MetricLine(line, in: content.report, format)
            MetricLink(metric: .energyIntake, content: content) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(content.report.scope == .day ? tr("today.eaten") : words.caption).font(.headline)
                    HeroNumber(text: words.number, unit: words.unit)
                    RuleMeter(progress: words.progress)
                    ForEach(words.notes + words.details, id: \.self) { note in
                        Text(note).font(.subheadline).foregroundStyle(.inkSoft).padding(.top, Space.s)
                    }
                }
                .multilineTextAlignment(.leading)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Eaten against the target of each day, and next to it what Apple Health says was burned.
private struct EnergyByDay: View {
    @Environment(AppModel.self) private var app
    let content: ReportContent

    var body: some View {
        let report = content.report
        VStack(alignment: .leading, spacing: Space.s) {
            SectionTitle(tr("report.byDay"))
            EnergyChart(report: report)
            GapNote(report: report)
        }
    }
}

/// Days without any record of food, by name. Calories of a supplement can still give them an outline.
struct GapNote: View {
    @Environment(AppModel.self) private var app
    let report: Report

    var body: some View {
        let gaps = report.days(.unlogged)
        if !gaps.isEmpty { FootNote(tr("chart.gaps", app.display.dayList(gaps))) }
    }
}
