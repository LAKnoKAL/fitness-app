import SwiftUI
import TrackerDomain

/// Everything that adds up to one number, largest first, with what is still unknown listed openly.
struct ContributorsView: View {
    @Environment(AppModel.self) private var app
    let nutrient: NutrientID
    let range: DayRange
    @State private var state = LoadState<Content>.loading

    struct Row: Sendable, Identifiable {
        let id: UUID
        let mealID: UUID
        let name: String
        let day: LocalDate
        let component: MealComponent
        let amount: NutrientAmount?
    }

    /// A supplement whose label declares this nutrient.
    nonisolated struct Supplement: Sendable, Identifiable {
        let dose: DoseEvent
        let day: LocalDate
        let amount: NutrientAmount
        var id: UUID { dose.id }
    }

    struct Content: Sendable {
        /// Food and supplements, the number the screen was opened from.
        let total: NutrientTotal
        let supplements: [Supplement]
        let known: [Row]
        let unknown: [Row]
        let target: GoalTarget?
        let completeDays: Int
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            LabelList {
                Section {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(period(content)).foregroundStyle(.inkSoft)
                        HeroNumber(text: app.display.total(nutrient, content.total, unit: false), unit: unit)
                            .accessibilityIdentifier("contributors.total")
                    }
                    .listRowSeparator(.hidden)
                    if let target = content.target {
                        LabelRow(name: tr("contributors.target"), value: app.display.goal(nutrient, target))
                    }
                    if content.total.upToExtra.isPositive {
                        Notice(.info, tr("contributors.upTo", app.display.nutrient(nutrient, content.total.upToExtra)))
                    }
                }
                if !content.unknown.isEmpty {
                    ListSection(tr("contributors.unknown")) {
                        ForEach(content.unknown) { row in rowView(row, total: content.total.known) }
                    }
                }
                ListSection(tr("contributors.items")) {
                    if content.known.isEmpty { Text(tr("contributors.none")).foregroundStyle(.inkSoft).padding(.vertical, Space.m) }
                    ForEach(content.known) { row in rowView(row, total: content.total.known) }
                }
                if !content.supplements.isEmpty {
                    ListSection(tr("contributors.supplements")) {
                        ForEach(content.supplements) { row in supplementView(row, total: content.total.known) }
                    }
                }
            }
        }
        .navigationTitle(app.display.name(nutrient))
        .navigationBarTitleDisplayMode(.inline)
        .reloads(for: range, in: app, load)
    }

    private var unit: String {
        nutrient == .energy ? app.display.energyUnit : tr("common.unit.\(nutrient.definition.unit.rawValue)")
    }

    private func rowView(_ row: Row, total: Rational) -> some View {
        Button { app.router.push(.meal(row.mealID)) } label: {
            LabelRow(
                name: row.name, value: app.display.amount(nutrient, row.amount), detail: detail(row),
                // "Less than" adds nothing to the total, so it has no share in it.
                valueDetail: row.amount?.qualifier == .lessThan ? nil : row.amount?.value.divided(by: total).map(app.display.percent),
                opens: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("contributor.row")
    }

    private func supplementView(_ row: Supplement, total: Rational) -> some View {
        Button { app.router.push(.doseHistory(row.dose.productID, on: row.dose.planned?.slot.date ?? row.day)) } label: {
            LabelRow(
                name: row.dose.label.name, value: app.display.amount(nutrient, row.amount),
                detail: [range.count > 1 ? app.display.dayText(row.day) : nil, app.display.units(row.dose.units, of: row.dose.label)]
                    .compactMap(\.self).joined(separator: ", "),
                valueDetail: row.amount.qualifier == .lessThan ? nil : row.amount.value.divided(by: total).map(app.display.percent),
                opens: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("contributor.supplement")
    }

    private func detail(_ row: Row) -> String {
        var parts = [app.display.portion(row.component), tr("source.\(row.component.food.source.kind.rawValue)")]
        if range.count > 1 { parts.insert(app.display.dayText(row.day), at: 0) }
        return parts.joined(separator: ", ")
    }

    private func period(_ content: Content) -> String {
        range.count == 1
            ? app.display.dayText(range.start, weekday: true)
            : app.display.period(range) + ". " + tr("contributors.completeDays", content.completeDays, range.count)
    }

    private func load() async {
        let nutrient = nutrient, range = range, calendar = app.calendar, now = app.clock.now
        do {
            state = .loaded(try await app.load { store in
                let ledger = try IntakeLedger.load(range, calendar: calendar, now: now, from: store)
                let supplements = try SupplementIntake.load(range, calendar: calendar, now: now, from: store)
                    .contributions(of: nutrient).compactMap { contribution -> Supplement? in
                        guard case .known(let amount)? = contribution.amount else { return nil }
                        return Supplement(dose: contribution.dose, day: calendar.localDate(of: contribution.dose.instant), amount: amount)
                    }
                let rows = ledger.days.flatMap { day in
                    day.consumed.flatMap { meal in
                        meal.components.map {
                            Row(id: $0.id, mealID: meal.id, name: $0.food.name, day: day.date, component: $0,
                                amount: $0.contribution?[nutrient])
                        }
                    }
                }
                let goals = try GoalBook.load(from: store)
                return Content(
                    total: ledger.eaten[nutrient],
                    supplements: supplements.sorted { ($0.amount.value, $0.id.uuidString) > ($1.amount.value, $1.id.uuidString) },
                    known: rows.filter { $0.amount != nil }.sorted { ($0.amount!.value, $0.id.uuidString) > ($1.amount!.value, $1.id.uuidString) },
                    unknown: rows.filter { $0.amount == nil },
                    // The same target as in the report, where a goal for the week wins over seven daily ones.
                    target: ReportPeriod.allCases.first { calendar.range($0, containing: range.start) == range }
                        .map { goals.periodTarget(.nutrient(nutrient), period: $0, range: range).effective }
                        ?? goals.rolledTarget(.nutrient(nutrient), over: range)?.target,
                    completeDays: ledger.completeDays.count
                )
            })
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}
