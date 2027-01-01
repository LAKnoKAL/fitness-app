import SwiftUI
import TrackerDomain

/// What food and supplements gave, nutrient by nutrient. What nobody stated stays unknown and is counted as such.
struct NutrientCoverageView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var range: DayRange
    @State private var state = LoadState<NutrientCoverage>.loading
    @State private var opened: OpenedNutrient?
    private let given: DayRange

    private struct OpenedNutrient: Identifiable { let id: NutrientID }

    init(range: DayRange) {
        given = range
        _range = State(initialValue: range)
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { coverage in
            LabelList {
                periodSection(coverage)
                ForEach(coverage.groups) { group in
                    ListSection(title(of: group), value: group.id == coverage.groups.first?.id && !typeSize.isAccessibilitySize ? tr("coverage.total") : nil) {
                        ForEach(group.nutrients, id: \.self) { id in
                            Button { opened = OpenedNutrient(id: id) } label: {
                                CoverageRow(nutrient: id, coverage: coverage, limit: app.preferences.upperReferences.first { $0.nutrient == id })
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("coverage.\(id.rawValue)")
                        }
                    }
                }
                if !coverage.withoutData.isEmpty {
                    ListSection(tr("coverage.noData"), note: tr("coverage.noDataHint")) {
                        Text(coverage.withoutData.map(app.display.name).joined(separator: ", "))
                            .padding(.vertical, Space.m)
                            .accessibilityIdentifier("coverage.noData")
                    }
                }
                Section {} footer: { ListNote(tr("coverage.referenceHint")) }
            }
        }
        .navigationTitle(tr("coverage.title"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $opened) { nutrient in
            if let coverage = state.value { NutrientSheet(nutrient: nutrient.id, coverage: coverage).labelStyles() }
        }
        .reloads(for: range, in: app, load)
    }

    @ViewBuilder private func periodSection(_ coverage: NutrientCoverage) -> some View {
        Section {
            if choices.contains(given) {
                ChoiceRow(options: choices, selection: $range, title: title(of:), id: { "coverage.days.\($0.count).\($0.last.iso)" })
                    .listRowSeparator(.hidden)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(app.display.period(range)).font(.headline)
                if coverage.foodUnknown > 0 { FootNote(tr("coverage.foodUnknown", coverage.foodUnknown)) }
                let unanswered = coverage.intake.supplements.unanswered
                if unanswered > 0 { FootNote(tr("coverage.unanswered", unanswered)) }
            }
            .padding(.vertical, Space.s)
            .listRowSeparator(.hidden)
        }
    }

    private var choices: [DayRange] {
        let today = app.today
        return [DayRange(day: today), DayRange(day: today.adding(days: -1)), DayRange(start: today.adding(days: -6), end: today.adding(days: 1))]
    }

    private func title(of range: DayRange) -> String {
        range.count == 1 ? app.display.dayTitle(range.start, today: app.today) : tr("dose.history.days", range.count)
    }

    private func title(of group: NutrientCoverage.Group) -> String {
        group.id == "other" ? tr("panel.group.other") : tr("nutrient.group.\(group.id)")
    }

    private func load() async {
        let range = range, calendar = app.calendar, now = app.clock.now
        do {
            state = .loaded(try await app.load { try NutrientCoverage.load(range, calendar: calendar, now: now, from: $0) })
        } catch {
            state = .failed(PillMessage.text(for: error))
        }
    }
}

/// Totals of a period together with the doses behind them.
nonisolated struct NutrientCoverage: Sendable {
    struct Group: Sendable, Identifiable {
        let id: String
        let nutrients: [NutrientID]
    }

    let intake: NutrientIntake
    let groups: [Group]
    /// Neither food nor a product states an amount.
    let withoutData: [NutrientID]
    /// Foods whose source states no vitamin and no mineral at all.
    let foodUnknown: Int

    static func load(
        _ range: DayRange, calendar: ReportingCalendar, now: Date, from store: StoreEngine
    ) throws -> NutrientCoverage {
        // A dose can be taken on the day after the planned one, so the ledger looks one day further on both sides.
        let wide = DayRange(start: range.start.adding(days: -1), end: range.end.adding(days: 1))
        let ledger = try DoseLedger.load(wide, calendar: calendar, from: store)
        let meals = try store.fetch(MealEntry.self, RecordQuery(instants: calendar.interval(of: range))).map(\.value)
        let food = IntakeLedger(
            range: range, calendar: calendar, meals: meals,
            reviews: try store.fetch(DayReview.self, RecordQuery(days: range)).map(\.value)
        )
        let products = try store.fetch(MedicationProduct.self).map(\.value)
        let intake = NutrientIntake(
            food: food,
            supplements: SupplementIntake(range: range, calendar: calendar, ledger: ledger, products: products, now: now)
        )
        let stated = intake.nutrients.filter { intake[$0].combined.knownCount > 0 }
        let all = NutrientID.vitamins + NutrientID.minerals + NutrientID.fattyAcids
        // Food labels name starch or cholesterol too. Here only what the label of a product adds is of interest.
        let other = stated.intersection(intake.supplements.days.values.flatMap(\.keys)).subtracting(NutrientID.allKnown)
        let groups = [
            Group(id: "vitamins", nutrients: NutrientID.vitamins.filter(stated.contains)),
            Group(id: "minerals", nutrients: NutrientID.minerals.filter(stated.contains)),
            Group(id: "fattyAcids", nutrients: NutrientID.fattyAcids.filter(stated.contains)),
            Group(id: "other", nutrients: other.sorted { $0.rawValue < $1.rawValue }),
        ]
        return NutrientCoverage(
            intake: intake, groups: groups.filter { !$0.nutrients.isEmpty }, withoutData: all.filter { !stated.contains($0) },
            foodUnknown: food.days.flatMap(\.consumed).flatMap(\.components).count { component in
                all.allSatisfy { component.contribution?[$0] == nil }
            }
        )
    }
}

/// Total on the right, its two sources and the share of the label reference below.
private struct CoverageRow: View {
    @Environment(AppModel.self) private var app
    let nutrient: NutrientID
    let coverage: NutrientCoverage
    let limit: PersonalUpperReference?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let amount = coverage.intake[nutrient]
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.s))
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                layout {
                    Text(app.display.name(nutrient)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    Text(app.display.total(nutrient, amount.combined)).fontWeight(.semibold).monospacedDigit()
                }
                Disclosure()
            }
            Text(sources(amount)).font(.footnote).foregroundStyle(.inkSoft).monospacedDigit()
            if let mean = app.display.perDay(nutrient, coverage.intake) {
                Text(mean).font(.footnote).foregroundStyle(.inkSoft).monospacedDigit()
            }
            if let share = app.display.labelShare(nutrient, amount.combined, over: coverage.intake.range) {
                Text(share).font(.footnote).foregroundStyle(.inkSoft).monospacedDigit()
            }
            if let limit, coverage.intake.range.count == 1, case .above(let excess) = limit.comparison(with: coverage.intake) {
                Text(tr("coverage.aboveLimit", app.display.nutrient(nutrient, excess))).font(.footnote.weight(.semibold)).foregroundStyle(Theme.clay)
            }
        }
        .foregroundStyle(.ink)
        .padding(.vertical, Space.m)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// "Їжа 0,7 мг · препарати: немає". A word needs the colon, a number does not.
    private func sources(_ amount: NutrientIntakeAmount) -> String {
        func source(_ name: String, _ total: NutrientTotal) -> String {
            name + (total.knownCount > 0 ? " " : ": ") + app.display.sourceTotal(nutrient, total).lowercasedFirst
        }
        return source(tr("coverage.food"), amount.food) + "\u{00A0}· " + source(tr("coverage.supplements").lowercasedFirst, amount.supplements)
    }
}

extension Display {
    /// One source in words where a dash would not say enough: nothing taken, or taken and not stated.
    func sourceTotal(_ nutrient: NutrientID, _ total: NutrientTotal) -> String {
        if total == .empty { return tr("coverage.notTaken") }
        return total.knownCount == 0 ? tr("coverage.unknown") : self.total(nutrient, total)
    }

    /// "≥ 62 мг на день, дані за 20 днів". For a single day the total says it already.
    func perDay(_ nutrient: NutrientID, _ intake: NutrientIntake) -> String? {
        guard intake.range.count > 1, let mean = intake.perDay(nutrient) else { return nil }
        return (intake[nutrient].combined.coverage == .partial ? "≥\u{00A0}" : "")
            + tr("report.perDay", self.nutrient(nutrient, mean.amount)) + ", " + tr("report.daysWithData", mean.days)
    }

    /// "≥ 120 % норми ЄС". The reference is per day, so longer periods have none.
    func labelShare(_ nutrient: NutrientID, _ total: NutrientTotal, over range: DayRange) -> String? {
        guard range.count == 1, let known = total.knownValue,
              let reference = NutrientReference.value(for: nutrient, in: .europeanUnion) else { return nil }
        return (total.coverage == .partial ? "≥\u{00A0}" : "") + tr("coverage.share", percent(reference.share(of: known)))
    }
}

// MARK: - One nutrient

private struct NutrientSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let nutrient: NutrientID
    let coverage: NutrientCoverage

    /// Vitamins that dissolve in water or do not bear heat. A dish made from raw foods is counted without that loss.
    private static let lostInCooking: Set<NutrientID> = [
        .vitaminC, .folate, .folicAcid, .thiamin, .riboflavin, .niacin, .pantothenicAcid, .vitaminB6, .vitaminB12,
    ]

    private var amount: NutrientIntakeAmount { coverage.intake[nutrient] }
    private var unit: String { tr("common.unit.\(nutrient.definition.unit.rawValue)") }

    var body: some View {
        NavigationStack {
            LabelList {
                Section {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(app.display.period(coverage.intake.range)).font(.headline)
                        HeroNumber(text: app.display.total(nutrient, amount.combined, unit: false), unit: unit)
                            .accessibilityIdentifier("nutrient.total")
                        if let mean = app.display.perDay(nutrient, coverage.intake) {
                            Text(mean).font(.subheadline).foregroundStyle(.inkSoft).monospacedDigit().padding(.bottom, Space.s)
                                .accessibilityIdentifier("nutrient.perDay")
                        }
                    }
                    .padding(.top, Space.s)
                    .listRowSeparator(.hidden)
                    source(tr("coverage.food"), amount.food, id: "nutrient.food")
                    source(tr("coverage.supplements"), amount.supplements, id: "nutrient.supplements")
                    if amount.food.knownCount > 0 || amount.food.unknownCount > 0 {
                        Button(tr("coverage.openFood")) {
                            dismiss()
                            app.router.push(.contributors(nutrient, coverage.intake.range))
                        }
                        .rowActionStyle()
                    }
                } footer: {
                    if amount.food.knownCount > 0, Self.lostInCooking.contains(nutrient) { ListNote(tr("coverage.cooking")) }
                }
                doses
                reference
                LimitSection(nutrient: nutrient, coverage: coverage, limit: app.preferences.upperReferences.first { $0.nutrient == nutrient })
            }
            .navigationTitle(app.display.name(nutrient))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("common.done")) { dismiss() }.accessibilityIdentifier("nutrient.done")
                }
            }
        }
    }

    private func source(_ title: String, _ total: NutrientTotal, id: String) -> some View {
        LabelRow(
            name: title, value: app.display.sourceTotal(nutrient, total),
            detail: total.unknownCount > 0 ? tr("coverage.unknownCount", total.unknownCount) : nil,
            valueDetail: total.upToExtra.isPositive ? tr("coverage.upTo", app.display.nutrient(nutrient, total.upToExtra)) : nil
        )
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var doses: some View {
        let contributions = coverage.intake.supplements.contributions(of: nutrient)
        if !contributions.isEmpty {
            ListSection(tr("coverage.doses")) {
                ForEach(contributions) { item in
                    LabelRow(
                        name: item.dose.label.name, value: value(of: item.amount),
                        detail: app.display.moment(of: item.dose, today: app.reminders.today, phone: app.reminders.deviceZone)
                            + "\u{00A0}· " + app.display.units(item.dose.units, of: item.dose.label)
                    )
                }
            }
        }
    }

    private func value(of amount: LabelAmount?) -> String {
        guard case .known(let known)? = amount else { return tr("coverage.unknown") }
        return app.display.nutrient(nutrient, known.value)
    }

    @ViewBuilder private var reference: some View {
        if let value = NutrientReference.value(for: nutrient, in: .europeanUnion) {
            ListSection(tr("coverage.reference"), note: tr("coverage.referenceNote")) {
                LabelRow(
                    name: tr("coverage.referencePerDay"), value: app.display.nutrient(nutrient, value.value),
                    valueDetail: app.display.labelShare(nutrient, amount.combined, over: coverage.intake.range)
                )
            }
        }
    }
}

/// A number the person was given. It only compares, and says so when the day is not fully known.
private struct LimitSection: View {
    @Environment(AppModel.self) private var app
    let nutrient: NutrientID
    let coverage: NutrientCoverage
    /// The one in the settings.
    let limit: PersonalUpperReference?
    @State private var value: Rational?
    @State private var scope: PersonalUpperReference.Scope
    @State private var note: String
    @State private var failure: String?

    init(nutrient: NutrientID, coverage: NutrientCoverage, limit: PersonalUpperReference?) {
        self.nutrient = nutrient
        self.coverage = coverage
        self.limit = limit
        _value = State(initialValue: limit?.value)
        _scope = State(initialValue: limit?.scope ?? .total)
        _note = State(initialValue: limit?.note ?? "")
    }

    private var typed: PersonalUpperReference? {
        guard let value, value.isPositive else { return nil }
        return PersonalUpperReference(nutrient: nutrient, value: value, scope: scope, note: note.trimmed.isEmpty ? nil : note.trimmed)
    }

    var body: some View {
        ListSection(tr("coverage.limit"), note: tr("coverage.limitHint")) {
            AmountRow(title: tr("coverage.limitPerDay"), unit: tr("common.unit.\(nutrient.definition.unit.rawValue)"), value: $value)
                .accessibilityIdentifier("limit.value")
            if value != nil {
                ChoiceRow(
                    options: PersonalUpperReference.Scope.allCases, selection: $scope, title: { tr("coverage.scope.\($0.rawValue)") },
                    id: { "limit.scope.\($0.rawValue)" }
                )
                WordsField(title: tr("coverage.limitSource"), text: $note)
            }
            if let comparison { Text(comparison.text).foregroundStyle(comparison.needsLook ? Theme.clay : Theme.ink).padding(.vertical, Space.m)
                .accessibilityIdentifier("limit.comparison") }
            if typed != limit {
                TaskButton(tr(typed == nil ? "coverage.removeLimit" : "coverage.saveLimit")) { await save() }
                    .rowActionStyle()
                    .accessibilityIdentifier("limit.save")
            }
            if let failure { Notice(.problem, failure) }
        }
    }

    private var comparison: (text: String, needsLook: Bool)? {
        guard let limit, coverage.intake.range.count == 1 else { return nil }
        switch limit.comparison(with: coverage.intake) {
        case .above(let excess): return (tr("coverage.aboveLimit", app.display.nutrient(nutrient, excess)), true)
        case .notAbove: return (tr("coverage.notAboveLimit"), false)
        case .unknown: return (tr("coverage.limitUnknown"), false)
        }
    }

    private func save() async {
        let nutrient = nutrient, typed = typed
        do {
            try await app.changePreferences { $0.setUpperReference(typed, for: nutrient) }
            failure = nil
        } catch {
            failure = PillMessage.text(for: error)
        }
    }
}
