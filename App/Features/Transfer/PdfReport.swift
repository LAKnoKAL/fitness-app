import SwiftUI
import TrackerDomain

/// A period as the reports show it, together with the records behind it. Neither holds a part that was not chosen.
nonisolated struct PdfContent: Sendable {
    let report: Report
    let details: ExportContent
}

/// The report of one period on paper. It holds what the person switched on and explains how its numbers were counted.
struct PdfReport {
    private let report: Report
    private let details: ExportContent
    private let display: Display
    private let app: AppModel

    init(content: PdfContent, app: AppModel) {
        report = content.report
        details = content.details
        self.app = app
        display = app.display
    }

    private var period: String { display.period(report.range, year: true) }

    /// What the file will hold, before it is made. Counted from the rows it prints, so the two cannot disagree.
    var lines: [ExportLine] {
        let lines = content.map { ExportLine(name: $0.title ?? "", value: tr("transfer.rows", $0.count)) }
        let notes = details.dayNotes.count + details.meals.compactMap(note).count + unplanned.flatMap(notes).count
        return notes == 0 ? lines : lines + [ExportLine(name: tr("transfer.table.notes"), value: tr("transfer.records", notes))]
    }

    func data() async throws -> Data {
        try await PdfPaper(title: tr("pdf.title") + ", " + period, locale: Localizer.locale).data([cover] + content + [howToRead]) { page, count in
            [tr("pdf.title"), period, tr("pdf.page", page, count)].joined(separator: ", ")
        }
    }

    private var content: [PdfSection] {
        [summary, estimate, days, meals, weight, doses, energy, workouts, profile].compactMap(\.self)
    }

    // MARK: Summary

    private var cover: PdfSection {
        let created = tr("pdf.created", display.dayText(app.today, year: true), display.zone(app.calendar.zoneID), display.energyUnit)
        return PdfSection(nil, rows: [
            AnyView(VStack(alignment: .leading, spacing: Space.xs) {
                Rule(weight: .budget)
                Text(tr("pdf.title")).font(.largeTitle.weight(.heavy)).padding(.top, Space.s)
                Text(period).font(.title2.weight(.semibold))
                Text(created).font(.footnote).foregroundStyle(.inkSoft)
            }),
            AnyView(headline.padding(.top, Space.l)),
        ])
    }

    private func note(on day: LocalDate) -> String? { details.dayNotes[day].map { tr("pdf.note", $0) } }

    @ViewBuilder private var headline: some View {
        if let line = report[.energyIntake] {
            let words = MetricLine(line, in: report, MetricFormat(metric: .energyIntake, display: display))
            VStack(alignment: .leading, spacing: Space.s) {
                Text(report.scope == .day ? tr("today.eaten") : words.caption).font(.headline)
                HeroNumber(text: words.number, unit: words.unit)
                // One day has no list of days that its note could stand in.
                ForEach(words.notes + words.details + (report.scope == .day ? [note(on: report.range.start)].compactMap(\.self) : []), id: \.self) {
                    Text($0).foregroundStyle(.inkSoft)
                }
                if report.scope != .day {
                    EnergyChart(report: report, showsBurn: details.parts.contains(.health)).environment(app).padding(.top, Space.s)
                }
            }
        }
    }

    private var summary: PdfSection? {
        let shown = report.metrics.map(\.metric).filter { metric in
            switch metric {
            case .nutrient(let id):
                id != .energy && (NutrientID.labelCore.contains(id) || report[metric]?.target != nil) && report[metric]?.figure.actual != nil
            case .weight: details.parts.contains(.weight)
            case .adherence: false
            default: report[metric]?.figure.actual != nil
            }
        }
        return shown.isEmpty ? nil : PdfSection(tr("pdf.summary"), rows: shown.compactMap(line).map(row))
    }

    private func line(_ metric: ReportMetric) -> MetricLine? {
        report[metric].map { MetricLine($0, in: report, MetricFormat(metric: metric, display: display, productNames: details.productNames)) }
    }

    /// On paper no row opens a page with more, so everything stands in the row.
    private func row(_ line: MetricLine) -> AnyView {
        var line = line
        line.notes += line.details
        return AnyView(MetricRow(line: line, opens: false))
    }

    /// Calculated, so it stands apart from what Apple Health recorded.
    private var estimate: PdfSection? {
        guard report.modeled.total != nil else { return nil }
        return PdfSection(tr("energy.estimate"), rows: [AnyView(VStack(alignment: .leading, spacing: 0) {
            ModeledRow(report: report).environment(app)
            Rule()
            FootNote(tr("energy.estimateShort") + ".").padding(.top, Space.s)
        })])
    }

    // MARK: Food

    private static let columns: [NutrientID] = [.energy, .protein, .fat, .carbohydrate]

    private var foodColumns: [String] {
        Self.columns.map { display.name($0) + ", " + ($0 == .energy ? display.energyUnit : tr("common.unit.g")) }
    }

    private func amounts(_ meal: MealEntry) -> [String] {
        let totals = meal.totals
        return Self.columns.map { id in display.total(id, totals[id], unit: false) }
    }

    /// The numbers of the chart and the means, which count supplements too.
    private func amounts(_ day: DayIntake) -> [String] {
        Self.columns.map { id in
            let value = report[.nutrient(id)]?.series.first { $0.date == day.date }?.value
            let text = MetricFormat(metric: .nutrient(id), display: display).number(value)
            return value != nil && day.totals[id].coverage == .partial ? "≥\u{00A0}" + text : text
        }
    }

    /// The part of a day that no meal in the list below explains.
    private func supplements(on day: DayIntake) -> String? {
        let amounts = Self.columns.compactMap { id -> String? in
            guard let value = details.supplements?.days[day.date]?[id]?.knownValue, value.isPositive else { return nil }
            return id == .energy ? display.energy(value) : display.name(id).lowercased() + " " + display.nutrient(id, value)
        }
        return amounts.isEmpty ? nil : tr("pdf.fromSupplements", amounts.joined(separator: ", "))
    }

    private var days: PdfSection? {
        guard report.scope != .day else { return nil }
        return PdfSection(tr("transfer.table.days"), columns: header(tr("chart.day"), foodColumns), rows: details.startedDays.map { day in
            let status: String? = switch report.days.first(where: { $0.date == day.date })?.status {
            case .partial: tr("chart.partial")
            case .unlogged: tr("chart.noRecord").lowercasedFirst
            case .open: tr("pdf.dayRunning")
            default: nil
            }
            return AnyView(PdfRow(
                name: display.dayText(day.date, weekday: true).capitalizedFirst,
                details: [status, supplements(on: day), note(on: day.date)].compactMap(\.self), cells: amounts(day)
            ))
        })
    }

    private var meals: PdfSection? {
        let rows = details.days.days.flatMap { day -> [AnyView] in
            let meals = (day.consumed + day.planned + day.skipped).sorted { $0.instant < $1.instant }
            guard !meals.isEmpty else { return [] }
            // The date and the first meal are one row, so that no page ends with a date alone.
            let first = VStack(spacing: 0) {
                PdfRow(name: display.dayText(day.date, weekday: true).capitalizedFirst, cells: [], isStrong: true)
                row(meals[0])
            }
            return [AnyView(first)] + meals.dropFirst().map { AnyView(row($0)) }
        }
        return rows.isEmpty ? nil : PdfSection(
            tr("transfer.table.meals"), columns: header(tr("pdf.food"), foodColumns), rows: rows, count: details.meals.count
        )
    }

    private func row(_ meal: MealEntry) -> PdfRow {
        let slot = tr("meal.\(meal.slot.rawValue)"), state = meal.state == .consumed ? nil : tr("meal.state.\(meal.state.rawValue)")
        let isNamed = meal.title != nil || !meal.components.isEmpty
        let when = isNamed ? [slot, state?.lowercased()].compactMap(\.self).joined(separator: ", ") : state
        return PdfRow(
            name: isNamed ? meal.displayName : slot, details: [when, note(meal)].compactMap(\.self),
            cells: meal.components.isEmpty ? Self.columns.map { _ in Display.unknown } : amounts(meal)
        )
    }

    private func note(_ meal: MealEntry) -> String? {
        guard details.parts.contains(.notes), let note = meal.note, !note.isEmpty else { return nil }
        return tr("pdf.note", note)
    }

    private func header(_ name: String, _ columns: [String]) -> AnyView { AnyView(PdfRow(name: name, cells: columns, isHeader: true)) }

    // MARK: What was switched on

    private var weight: PdfSection? {
        guard !details.weights.isEmpty else { return nil }
        let format = MetricFormat(metric: .weight, display: display), days = details.weights.map { app.calendar.localDate(of: $0.instant) }
        return PdfSection(
            tr("transfer.table.weight"), columns: header(tr("chart.day"), [tr("weight.title") + ", " + format.unit(for: nil)]),
            rows: zip(details.weights, days).map { entry, day in
                // Only a scale knows the hour, and it only tells two measurements of one day apart.
                let time = entry.source == .health && days.count { $0 == day } > 1 ? ", " + display.time(entry.instant) : ""
                return AnyView(PdfRow(
                    name: display.dayText(day, weekday: true).capitalizedFirst + time, cells: [format.number(entry.kilograms)]
                ))
            }
        )
    }

    private var doses: PdfSection? {
        let products = report.metrics.compactMap { line -> UUID? in if case .adherence(let product?) = line.metric { product } else { nil } }
        let planned = products.compactMap { product -> AnyView? in
            guard var line = line(.adherence(product)) else { return nil }
            if let plan = plan(of: product) { line.notes.insert(plan, at: 0) }
            return row(line)
        }
        let unplanned = unplanned.map { dose in
            // "За потреби, вт, 15 грудня, обід"
            let kind = tr("dose.unplanned.\(details.unplannedKind(of: dose).rawValue)")
            return AnyView(PdfRow(
                name: dose.label.name, details: [kind + ", " + moment(of: dose)] + notes(dose), cells: [display.units(dose.units, of: dose.label)]
            ))
        }
        let rows = planned + unplanned
        return rows.isEmpty ? nil : PdfSection(tr("transfer.table.doses"), rows: rows)
    }

    /// "За планом: ранок, 1 капсула; вечір, 2 капсули", as it was planned in this period.
    private func plan(of product: UUID) -> String? {
        guard let label = details.products.first(where: { $0.id == product })?.label else { return nil }
        let doses = (details.doses?.entries ?? []).map(\.occurrence).filter { $0.productID == product }
            .sorted { ($0.time, $0.instant) < ($1.time, $1.instant) }
        let times = doses.reduce(into: [String]()) { found, dose in
            let text = hour(dose.part, dose.time).lowercasedFirst + ", " + display.units(dose.units, of: label)
            if !found.contains(text) { found.append(text) }
        }
        return times.isEmpty ? nil : tr("pdf.planned", times.joined(separator: "; "))
    }

    /// The part of the day where the plan names one, or where its time is the hour of one. Otherwise the time itself.
    private func hour(_ part: DosePart?, _ time: LocalTime) -> String {
        let hours = app.preferences.reminders
        return display.hour(part ?? DosePart.allCases.first { hours.time(of: $0) == time }, time)
    }

    private var unplanned: [DoseEvent] { (details.doses?.doses ?? []).filter { $0.planned == nil && $0.status.isIntake } }

    private func moment(of dose: DoseEvent) -> String {
        display.dayText(app.calendar.localDate(of: dose.instant), weekday: true) + ", "
            + (dose.part.map { display.hour($0, app.calendar.localTime(of: dose.instant)).lowercasedFirst } ?? display.time(dose.instant))
    }

    private func notes(_ dose: DoseEvent) -> [String] {
        details.parts.contains(.notes) ? [dose.reason, dose.note].compactMap(\.self).filter { !$0.isEmpty }.map { tr("pdf.note", $0) } : []
    }

    private var energy: PdfSection? {
        guard !details.activity.isEmpty else { return nil }
        let metrics: [(ReportMetric, HealthMetric)] = [
            (.activeEnergy, .activeEnergy), (.restingEnergy, .restingEnergy), (.steps, .steps), (.exerciseMinutes, .exerciseMinutes),
        ]
        let formats = metrics.map { MetricFormat(metric: $0.0, display: display) }
        let columns = formats.map { $0.metric == .steps ? $0.name : $0.name + ", " + $0.unit(for: nil) }
        return PdfSection(tr("pdf.activity"), columns: header(tr("chart.day"), columns), rows: details.activity.map { day in
            let isPartial = metrics.contains { day[$0.1].coverage == .partial }
            let limit = day.gap.map { EnergyWords.gap($0, display) } ?? (isPartial ? tr("report.partialData") : nil)
            return AnyView(PdfRow(
                name: display.dayText(day.date, weekday: true).capitalizedFirst, details: [limit].compactMap(\.self),
                cells: zip(formats, metrics).map { format, metric in format.number(day[metric.1].value) }
            ))
        })
    }

    private var workouts: PdfSection? {
        guard !details.workouts.isEmpty else { return nil }
        return PdfSection(
            tr("transfer.table.workouts"), columns: header(tr("chart.day"), [tr("report.metric.active_energy") + ", " + display.energyUnit]),
            rows: details.workouts.map { workout in
                let day = display.dayText(app.calendar.localDate(of: workout.start), weekday: true).capitalizedFirst
                return AnyView(PdfRow(
                    name: MovementText.name(of: workout), details: [day + ", " + MovementText.detail(of: workout, minutes: nil, display)],
                    cells: [display.energy(workout.kilocalories, unit: false)]
                ))
            }
        )
    }

    private var profile: PdfSection? {
        guard let profile = details.profile else { return nil }
        let goal = details.goalWeight.map { GoalText(metric: .weight, display: display).target($0) }
        let rows = [
            profile.heightCentimeters.map { LabelRow(name: tr("settings.height"), value: display.number($0) + "\u{00A0}" + tr("common.unit.cm")) },
            profile.weightKilograms.map { LabelRow(name: tr("weight.title"), value: display.bodyWeight($0)) },
            goal.map { LabelRow(name: tr("pdf.goalWeight"), value: $0) },
            profile.birthYear.map { LabelRow(name: tr("settings.birthYear"), value: String($0)) },
        ].compactMap(\.self)
        return rows.isEmpty ? nil : PdfSection(tr("settings.profile"), rows: rows.map { AnyView($0) })
    }

    // MARK: How to read it

    private var howToRead: PdfSection {
        let partial = report.days(.partial), empty = report.days(.unlogged)
        let addsSupplements = details.startedDays.contains { supplements(on: $0) != nil }
        let lines = [
            report.scope == .day ? nil : tr("pdf.meansOnlyFullDays"),
            partial.isEmpty ? nil : tr("pdf.partialDays", display.dayList(partial)),
            empty.isEmpty ? nil : tr("pdf.emptyDays", display.dayList(empty)),
            report.isOver ? nil : tr("pdf.stillRunning"),
            tr("pdf.unknownValues"), tr("pdf.sources"),
            // Said in every report without them, whether there are any or not.
            details.parts.contains(.doses) ? nil : tr("transfer.withoutDoses"),
            addsSupplements ? tr("pdf.withSupplements") : nil,
            report[.totalBurn]?.figure.actual == nil ? nil : tr("pdf.burnIsEstimate"),
            tr("pdf.notMedical"),
        ].compactMap(\.self)
        return PdfSection(tr("pdf.howToRead"), rows: lines.map { line in
            AnyView(Text(line).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, Space.s))
        })
    }
}
