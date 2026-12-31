import SwiftUI
import TrackerDomain

/// One day at a glance. Every number opens what it is made of.
struct TodayView: View {
    @Environment(AppModel.self) private var app
    @State private var state = LoadState<DayOverview>.loading
    @State private var usualMeals: [RepeatableMeal] = []

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { overview in
            LabelPage {
                if overview.isBlank { BlankDay(isToday: overview.day == app.today) } else { BudgetLabel(overview: overview) }
                DraftRows()
                NextDoseCard(day: overview.day)
                if !overview.isBlank { MealSections(intake: overview.intake) }
                RepeatSection(meals: usualMeals)
                EnergyCard(day: overview.day)
                DayCompletion(intake: overview.intake)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { DayHeader() }
            ToolbarItem(placement: .topBarLeading) {
                Button(tr("settings.title"), systemImage: "gearshape") { app.router.present(.settings) }
                    .accessibilityIdentifier("settings.button")
            }
        }
        .reloads(for: app.selectedDay, in: app, load)
    }

    private func load() async {
        let day = app.selectedDay, calendar = app.calendar, now = app.clock.now
        do {
            let (overview, meals) = try await app.load { store in
                (
                    try DayOverview.load(day, calendar: calendar, now: now, from: store),
                    MealSuggestions.repeatable(from: try AddHome.recentMeals(before: now, in: store), now: now, limit: 3)
                )
            }
            usualMeals = meals
            state = .loaded(overview)
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

/// Photos and notes that wait for a decision. They count as nothing until then.
private struct DraftRows: View {
    @Environment(AppModel.self) private var app
    @State private var discarded: DraftModel.Summary?

    var body: some View {
        if !app.drafts.open.isEmpty {
            LabelSection(tr("draft.title")) {
                ForEach(app.drafts.open) { draft in
                    if draft.id != app.drafts.open.first?.id { Rule() }
                    Button { app.router.present(.add(.draft(draft.id))) } label: {
                        LabelRow(name: title(draft), value: "", detail: detail(draft), opens: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("draft.row")
                    .accessibilityAction(named: tr("draft.discard")) { discarded = draft }
                    .contextMenu {
                        Button(tr("draft.discard"), systemImage: "trash", role: .destructive) { discarded = draft }
                    }
                }
            }
            .confirmationDialog(
                tr("draft.discardQuestion"), isPresented: Binding(get: { discarded != nil }, set: { if !$0 { discarded = nil } }),
                titleVisibility: .visible, presenting: discarded
            ) { draft in
                Button(tr("draft.discard"), role: .destructive) { Task { await app.drafts.discard(draft.id, in: app) } }
            }
        }
    }

    private func title(_ draft: DraftModel.Summary) -> String {
        if let note = draft.note, !note.isEmpty { return String(note.prefix(80)) }
        return tr("picture.count", draft.pictureCount)
    }

    private func detail(_ draft: DraftModel.Summary) -> String {
        [tr(draft.isShared ? "draft.shared" : "draft.unfinished"),
         app.display.dayTitle(app.calendar.localDate(of: draft.createdAt), today: app.today).lowercased() + ", " + app.display.time(draft.createdAt)]
            .joined(separator: ", ")
    }
}

/// Food, goals and completeness for one day.
nonisolated struct DayOverview: Sendable {
    let day: LocalDate
    let intake: DayIntake
    let goals: GoalBook
    /// Set only when the day has no calorie goal of its own.
    let budget: PeriodBudget?

    /// A calorie goal for a whole week or month and what was eaten of it so far.
    struct PeriodBudget: Sendable {
        let period: ReportPeriod
        let target: GoalTarget
        let eaten: Rational
        var remaining: Rational { EnergyMath.remaining(target: target.ceiling, intake: eaten) }
    }

    static func load(_ day: LocalDate, calendar: ReportingCalendar, now: Date, from store: StoreEngine) throws -> DayOverview {
        let ledger = try IntakeLedger.load(DayRange(day: day), calendar: calendar, now: now, from: store)
        let goals = try GoalBook.load(from: store)
        var budget: PeriodBudget?
        if goals.dailyTarget(.energyIntake, on: day) == nil {
            for period in [ReportPeriod.week, .month] where budget == nil {
                let range = calendar.range(period, containing: day)
                guard let target = goals.periodTarget(.energyIntake, period: period, range: range).explicit else { continue }
                let eaten = try IntakeLedger.load(range, calendar: calendar, now: now, from: store).days.compactMap(\.eatenEnergy)
                budget = PeriodBudget(period: period, target: target, eaten: eaten.sum())
            }
        }
        return DayOverview(day: day, intake: ledger.days[0], goals: goals, budget: budget)
    }

    func target(_ nutrient: NutrientID) -> GoalTarget? { goals.dailyTarget(.nutrient(nutrient), on: day) }

    /// Nothing logged and nothing to aim at. A page of dashes would only look broken.
    var isBlank: Bool {
        intake.isUnlogged && intake.planned.isEmpty && intake.eatenEnergy == nil && budget == nil
            && ([.energy] + NutrientID.macros).allSatisfy { target($0) == nil }
    }
}

/// The first day, or any other without food and goals: what to do instead of numbers that are not there.
private struct BlankDay: View {
    @Environment(AppModel.self) private var app
    let isToday: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("today.eaten")).font(.headline)
            Text(tr(isToday ? "today.blank" : "today.blankDay"))
                .font(.system(.largeTitle, weight: .heavy).width(.compressed))
                .padding(.vertical, Space.s)
                .accessibilityIdentifier("today.blank")
            Text(tr("today.blankHint")).foregroundStyle(.inkSoft)
            Rule(weight: .heavy).padding(.top, Space.l)
            Button { app.router.push(.goals) } label: {
                LabelRow(name: tr("today.setGoals"), value: "", detail: tr("today.setGoalsHint"), opens: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("today.setGoals")
            Rule()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Display {
    /// The number to aim at, a range with both ends: "2 200", "1 700–2 000".
    func goal(_ nutrient: NutrientID, _ target: GoalTarget, unit: Bool = true) -> String {
        guard target.style == .range, target.ceiling != target.value else { return self.nutrient(nutrient, target.value, unit: unit) }
        return self.nutrient(nutrient, target.value, unit: false) + "–" + self.nutrient(nutrient, target.ceiling, unit: unit)
    }
}

extension GoalBook {
    nonisolated static func load(from store: StoreEngine) throws -> GoalBook {
        GoalBook(
            revisions: try store.fetch(GoalRevision.self).map(\.value),
            overrides: try store.fetch(GoalOverride.self).map(\.value)
        )
    }
}

/// Date with previous and next day. Tapping the date opens a calendar.
struct DayHeader: View {
    @Environment(AppModel.self) private var app
    @State private var isPicking = false

    var body: some View {
        HStack(spacing: 0) {
            step(-1, symbol: "chevron.left", label: tr("today.previousDay"))
            Button { isPicking = true } label: {
                VStack(spacing: 0) {
                    Text(app.display.dayTitle(app.selectedDay, today: app.today)).font(.headline)
                    if isNearToday {
                        Text(app.display.dayText(app.selectedDay, weekday: true)).font(.footnote).foregroundStyle(.inkSoft)
                    }
                }
                .frame(minWidth: 120, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(tr("today.pickDay"))
            .accessibilityIdentifier("day.title")
            .popover(isPresented: $isPicking) {
                DayPicker(day: app.selectedDay) { picked in
                    app.selectedDay = picked
                    isPicking = false
                }
                .presentationCompactAdaptation(.popover)
            }
            step(1, symbol: "chevron.right", label: tr("today.nextDay"))
        }
    }

    /// Yesterday, today and tomorrow are named, so the date itself goes underneath.
    private var isNearToday: Bool { abs(app.today.days(until: app.selectedDay)) <= 1 }

    private func step(_ days: Int, symbol: String, label: String) -> some View {
        Button { app.selectedDay = app.selectedDay.adding(days: days) } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 40, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .accessibilityLabel(label)
    }
}

/// Graphical calendar that works in civil dates, so the phone's own zone cannot shift the day.
struct DayPicker: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate
    let onPick: (LocalDate) -> Void

    var body: some View {
        let binding = Binding<Date>(
            get: { app.calendar.instant(on: day, at: .noon) },
            set: { onPick(app.calendar.localDate(of: $0)) }
        )
        DatePicker(tr("today.pickDay"), selection: binding, displayedComponents: .date)
            .datePickerStyle(.graphical)
            .labelsHidden()
            .environment(\.timeZone, app.calendar.zone)
            .environment(\.calendar, app.calendar.pickerCalendar)
            .frame(width: 320)
            .padding(Space.m)
    }
}

extension ReportingCalendar {
    /// Foundation calendar for system pickers.
    var pickerCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.locale = Localizer.locale
        calendar.firstWeekday = weekStart.rawValue % 7 + 1
        return calendar
    }
}

/// What is left of the food budget, set as a nutrition label. Exercise is not part of it on purpose.
struct BudgetLabel: View {
    @Environment(AppModel.self) private var app
    let overview: DayOverview
    /// Inside a sheet there is nowhere to push to.
    var opensContributors = true

    private var intake: DayIntake { overview.intake }
    private var eaten: Rational { intake.eatenEnergy ?? 0 }
    private var target: GoalTarget? { overview.target(.energy) }
    /// The upper end of a range is the budget.
    private var isOver: Bool { target.map { eaten > $0.ceiling } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open(.energy) } label: { budget }
                .allowsHitTesting(opensContributors)
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint(tr("today.showContributors"))
                .accessibilityIdentifier("today.energy")
            ForEach([NutrientID.protein, .fat, .carbohydrate], id: \.self) { id in
                Button { open(id) } label: { MacroRow(id: id, overview: overview) }
                    .buttonStyle(.plain)
                    .allowsHitTesting(opensContributors)
                    .accessibilityIdentifier("today.\(id.rawValue)")
            }
            if intake.totals[.energy].unknownCount > 0 {
                Notice(.caution, tr("today.unresolved", intake.totals[.energy].unknownCount), actionTitle: tr("today.resolve")) {
                    open(.energy)
                }
                .padding(.top, Space.m)
            }
        }
    }

    private var budget: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(caption).font(.headline)
            HeroNumber(text: hero, unit: app.display.energyUnit).accessibilityIdentifier("today.remaining")
            RuleMeter(progress: target.flatMap { eaten.divided(by: $0.ceiling)?.doubleValue })
            HStack(alignment: .firstTextBaseline, spacing: Space.l) {
                figure(tr("today.eaten"), app.display.total(.energy, energyTotal, unit: false), id: "today.eaten")
                if !intake.planned.isEmpty {
                    figure(tr("today.planned"), app.display.total(.energy, intake.plannedTotals[.energy], unit: false), id: "today.planned")
                }
                Spacer(minLength: 0)
                if let target {
                    figure(tr("today.target"), app.display.goal(.energy, target, unit: false), id: "today.target")
                } else {
                    Text(overview.budget.map(text) ?? tr("today.noTarget"))
                        .font(.subheadline).foregroundStyle(.inkSoft).monospacedDigit().multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("today.period")
                }
            }
            .padding(.vertical, Space.s)
            Rule()
        }
        .contentShape(.rect)
    }

    /// "Ціль на тиждень 16 000, лишилось 6 600". Nothing about what is over: a week is no debt.
    private func text(for budget: DayOverview.PeriodBudget) -> String {
        let target = app.display.goal(.energy, budget.target, unit: false)
        return budget.remaining.isPositive
            ? tr("today.left.\(budget.period.rawValue)", target, app.display.energy(budget.remaining))
            : tr("today.period.\(budget.period.rawValue)", target)
    }

    private var caption: String {
        guard let target else { return tr("today.eaten") }
        guard isOver else { return tr("today.remaining") }
        return tr(target.style == .atLeast ? "today.overMinimum" : "today.overTarget")
    }

    private var hero: String {
        guard let target else { return app.display.energy(intake.eatenEnergy, unit: false) }
        return app.display.energy((target.ceiling - eaten).magnitude, unit: false)
    }

    /// A day marked complete without food is a stated zero, not an unknown.
    private var energyTotal: NutrientTotal {
        intake.consumed.isEmpty && intake.eatenEnergy == 0
            ? NutrientTotal(known: 0, knownCount: 1, unknownCount: 0) : intake.eaten[.energy]
    }

    private func figure(_ title: String, _ value: String, id: String) -> some View {
        (Text(title + " ").foregroundStyle(.inkSoft) + Text(value).fontWeight(.semibold))
            .font(.subheadline)
            .monospacedDigit()
            .accessibilityIdentifier(id)
    }

    private func open(_ nutrient: NutrientID) {
        app.router.push(.contributors(nutrient, DayRange(day: overview.day)))
    }
}

private struct MacroRow: View {
    @Environment(AppModel.self) private var app
    let id: NutrientID
    let overview: DayOverview

    var body: some View {
        let total = overview.intake.eaten[id], target = overview.target(id)
        VStack(spacing: 0) {
            LabelRow(
                name: app.display.name(id), value: app.display.total(id, total, unit: target == nil),
                target: target.map { "/ " + app.display.goal(id, $0) }
            )
            RuleMeter(
                progress: target.flatMap { target in total.knownValue.flatMap { $0.divided(by: target.ceiling)?.doubleValue } },
                weight: .light
            )
        }
        .accessibilityElement(children: .combine)
    }
}

/// The person's statement that nothing is missing. Averages and balance only use complete days.
private struct DayCompletion: View {
    @Environment(AppModel.self) private var app
    let intake: DayIntake
    @State private var failure: String?

    var body: some View {
        if intake.date <= app.today {
            VStack(alignment: .leading, spacing: Space.m) {
                Rule()
                Toggle(isOn: Binding(get: { intake.isMarkedComplete }, set: { value in Task { await mark(value) } })) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(tr("today.dayComplete")).fontWeight(.semibold)
                        Text(tr("today.dayCompleteHint")).font(.footnote).foregroundStyle(.inkSoft)
                    }
                }
                .tint(Theme.switchOn)
                .accessibilityIdentifier("day.complete")
                if let failure { Notice(.problem, failure) }
                Rule()
                DayNote(day: intake.date)
            }
        }
    }

    private func mark(_ complete: Bool) async {
        let date = intake.date
        do {
            try await app.update { store in
                var transaction = DiaryTransaction(action: .reviewDay)
                if let current = try store.find(DayReview.self, DayReview.id(for: date)) {
                    var review = current.value
                    review.intakeComplete = complete
                    try transaction.update(review, expecting: current.revision)
                } else {
                    try transaction.create(DayReview(date: date, intakeComplete: complete))
                }
                return transaction
            }
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}
