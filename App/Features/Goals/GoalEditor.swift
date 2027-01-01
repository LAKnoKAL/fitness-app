import SwiftUI
import TrackerDomain

/// How the goal form opens.
enum GoalEditorStart: Hashable, Identifiable {
    case new
    case change(GoalMetric, ReportPeriod)
    /// An existing one-off target, or a new one for a chosen goal.
    case oneOff(GoalOverride?, GoalMetric = .energyIntake, ReportPeriod = .day)
    var id: Self { self }

    var isOneOff: Bool { if case .oneOff = self { true } else { false } }
}

/// Sets a goal from a chosen day on, or for one single day, week or month. What applied before stays as it was.
struct GoalEditorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let start: GoalEditorStart
    @State private var content: GoalContent?
    @State private var metric: GoalMetric
    @State private var period: ReportPeriod
    @State private var form = Form()
    /// The form as it was last filled in. Another date brings its own target, but never over something typed.
    @State private var filled = Form()
    /// First day of the period the target starts with.
    @State private var from: LocalDate?
    @State private var failure: String?

    private struct Form: Equatable {
        var style = GoalTarget.Style.atMost
        var value: Rational?
        var upper: Rational?
        var note = ""
    }

    init(start: GoalEditorStart) {
        self.start = start
        switch start {
        case .new:
            _metric = State(initialValue: .energyIntake)
            _period = State(initialValue: .day)
        case .change(let metric, let period):
            _metric = State(initialValue: metric)
            _period = State(initialValue: period)
        case .oneOff(let existing, let metric, let period):
            _metric = State(initialValue: existing?.metric ?? metric)
            _period = State(initialValue: existing?.period ?? period)
        }
    }

    private var text: GoalText { GoalText(metric: metric, display: app.display, productNames: content?.productNames ?? [:]) }
    /// The running period is the earliest one that can still get another target.
    private var earliest: LocalDate { app.calendar.range(period, containing: app.today).start }
    /// An existing one-off belongs to its date. Another date is another one-off.
    private var fixed: GoalOverride? { if case .oneOff(let existing?, _, _) = start { existing } else { nil } }
    private var day: LocalDate {
        let chosen = fixed.map { app.calendar.range($0.period, setFor: $0.start) } ?? app.calendar.range(period, containing: from ?? app.today)
        return max(chosen.start, earliest)
    }
    private var range: DayRange { app.calendar.range(period, containing: day) }

    /// The version that applies to the chosen period without this change.
    private var current: GoalRevision? { content?.book.revision(for: metric, period: period, on: day) }
    /// The one-off that is already there. A period has only one, so saving puts the new one in its place.
    private var existing: GoalOverride? { start.isOneOff ? content?.book.override(for: metric, period: period, start: day) : nil }

    private var target: GoalTarget? {
        guard problem == nil, let low = text.stored(form.value) else { return nil }
        guard form.style == .range else { return GoalTarget(form.style, low) }
        return text.stored(form.upper).map { GoalTarget(.range, low, upper: $0) }
    }

    /// Why the numbers cannot be saved as they stand. An empty field explains itself.
    private var problem: String? {
        let typed = [form.value, form.style == .range ? form.upper : nil].compactMap(\.self)
        if typed.contains(where: { !$0.isPositive }) { return tr("goals.problem.zero") }
        if case .adherence = metric, typed.contains(where: { $0 > 100 }) { return tr("goals.problem.share") }
        return typed.count == 2 && typed[1] <= typed[0] ? tr("goals.problem.order") : nil
    }

    private var reason: String? {
        let words = form.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    var body: some View {
        NavigationStack {
            LabelList {
                if canPickMetric { what }
                amount
                when
                if start.isOneOff { why }
                if let content { effect(content) }
                if let failure { Notice(.problem, failure) }
                if let fixed {
                    Button(tr("goals.removeOneOff"), role: .destructive) { Task { await remove(fixed) } }
                        .rowActionStyle()
                        .accessibilityIdentifier("goals.removeOneOff")
                }
            }
            .navigationTitle(start.isOneOff ? tr("goals.oneOff") : canPickMetric ? tr("goals.new") : text.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } } }
            .bottomAction {
                TaskButton(saveTitle) { await save() }
                    .disabled(target == nil || isUnchanged)
                    .accessibilityIdentifier("goals.save")
            }
        }
        .task { await load() }
        .onChange(of: GoalKey(metric: metric, period: period), fill)
        .onChange(of: day) { if form == filled { fill() } }
    }

    /// Saving what applies anyway would only add a line to the history.
    private var isUnchanged: Bool {
        start.isOneOff ? existing.map { $0.target == target && $0.note == reason } ?? false : current?.target == target
    }

    private var canPickMetric: Bool {
        switch start {
        case .new, .oneOff(nil, _, _): true
        default: false
        }
    }

    // MARK: Form

    private var what: some View {
        Section {
            PageLink {
                GoalMetricPicker(metric: $metric, productNames: content?.productNames ?? [:])
            } label: {
                LabelRow(name: tr("goals.metric"), value: text.name)
            }
            .accessibilityIdentifier("goals.metric")
            question(tr("report.scope")) {
                ChoiceRow(
                    options: ReportPeriod.allCases, selection: $period,
                    // A one-off is for one day and never for always.
                    title: { start.isOneOff && $0 == .day ? tr("goals.per.day") : GoalText.period($0, of: metric) },
                    id: { "goals.period.\($0.rawValue)" }
                )
            }
        }
    }

    /// Two groups of choices below each other need their names, or they read as one.
    @ViewBuilder private func question(_ title: String, @ViewBuilder _ choices: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if canPickMetric { Text(title) }
            choices()
        }
        .padding(.top, canPickMetric ? Space.m : 0)
        .padding(.bottom, Space.s)
        .listRowSeparator(.hidden)
    }

    private var amount: some View {
        Section {
            question(tr("goals.condition")) {
                ChoiceRow(
                    options: GoalTarget.Style.allCases, selection: $form.style, title: { tr("goals.style.\($0.rawValue)") },
                    id: { "goals.style.\($0.rawValue)" }
                )
            }
            AmountRow(title: tr(form.style == .range ? "goals.lower" : "goals.value"), unit: text.unit, value: $form.value)
                .accessibilityIdentifier("goals.value")
            if form.style == .range {
                AmountRow(title: tr("goals.upper"), unit: text.unit, value: $form.upper).accessibilityIdentifier("goals.upper")
            }
            if let problem { Notice(.caution, problem).padding(.vertical, Space.s).accessibilityIdentifier("goals.problem") }
        } header: {
            // Without a choice of metric and period the form has to say what it is about. The title names one of them.
            if !canPickMetric { ListTitle(fixed == nil ? GoalText.period(period, of: metric) : text.name) }
        } footer: {
            if !hints.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) { ForEach(hints, id: \.self) { FootNote(tr($0)) } }
                    .listNote()
                    // The next section begins with a line.
                    .padding(.bottom, Space.s)
            }
        }
    }

    private var hints: [String] {
        var keys: [String] = []
        if form.style == .about { keys.append(metric == .weight ? "goals.aboutWeightHint" : "goals.aboutHint") }
        if metric == .weight { keys.append("goals.weightHint") }
        if metric == .totalBurnReference { keys.append("goals.burnReferenceHint") }
        if [.activeEnergy, .steps, .trainingSessions, .trainingMinutes].contains(metric) { keys.append("goals.healthHint") }
        if [.trainingSessions, .trainingMinutes].contains(metric) { keys.append("goals.trainingHint") }
        return keys
    }

    private var when: some View {
        Section {
            DatePicker(
                tr(start.isOneOff ? "goals.onDate" : "goals.fromDate"), selection: date, in: earliestInstant..., displayedComponents: .date
            )
            .environment(\.timeZone, app.calendar.zone)
            .environment(\.calendar, app.calendar.pickerCalendar)
            .disabled(fixed != nil)
            .accessibilityIdentifier("goals.from")
        } footer: {
            if period != .day { ListNote(tr("goals.wholePeriod.\(period.rawValue)", app.display.period(range))).padding(.bottom, Space.s) }
        }
        .continuesList()
    }

    private var earliestInstant: Date { app.calendar.instant(on: earliest, at: .noon) }

    private var date: Binding<Date> {
        Binding(get: { app.calendar.instant(on: day, at: .noon) }, set: { from = app.calendar.localDate(of: $0) })
    }

    private var why: some View {
        Section {
            FieldRow(tr("goals.reason")) {
                TextField(tr("goals.reason"), text: $form.note, prompt: Text(verbatim: "")).accessibilityIdentifier("goals.reason").filledWords()
            }
        } footer: {
            ListNote(tr("goals.oneOffHint"))
        }
        .continuesList()
    }

    /// The old and the new value side by side, with the date the change happens.
    private func effect(_ content: GoalContent) -> some View {
        // An empty field explains itself.
        let note = target != nil && isUnchanged ? tr("goals.unchanged") : start.isOneOff ? nil : tr("goals.pastStays")
        return ListSection(tr("entry.changes"), note: note) {
            if start.isOneOff {
                LabelRow(name: tr("goals.usual"), value: text.target(usual))
                if let existing {
                    LabelRow(name: tr("goals.already"), value: text.target(existing.target), detail: existing.note)
                        .accessibilityIdentifier("goals.already")
                }
                LabelRow(name: app.display.period(range), value: target.map { text.target($0) } ?? Display.unknown, isStrong: true)
            } else {
                LabelRow(
                    name: tr("goals.before"), value: text.target(usual),
                    detail: current.map { tr("goals.since", app.display.dayText($0.start(in: app.calendar), year: true)) }
                )
                LabelRow(name: tr("goals.from", app.display.dayText(day)), value: target.map { text.target($0) } ?? Display.unknown, isStrong: true)
                    .accessibilityIdentifier("goals.after")
                let versions = content.book.history(of: metric, period: period, in: app.calendar)
                if let later = versions.last(where: { $0.start(in: app.calendar) > day }) {
                    LabelRow(
                        name: tr("goals.from", app.display.dayText(later.start(in: app.calendar))), value: text.target(later.target),
                        detail: tr("goals.ahead")
                    )
                }
            }
            if period != .day, let rolled = content.book.periodTarget(metric, period: period, range: range).rolled {
                LabelRow(name: tr("goals.rolled"), value: text.format.target(rolled), detail: tr("goals.notAdded"))
            }
        }
    }

    /// What applies without the change. A week or month without a weight of its own is held against the usual one.
    private var usual: GoalTarget? {
        current?.target ?? (period == .day || metric.isAdditive ? nil : content?.book.dailyTarget(metric, on: range.last))
    }

    private var saveTitle: String {
        start.isOneOff ? tr("goals.saveFor", app.display.period(range)) : tr("goals.saveFrom", app.display.dayText(day))
    }

    // MARK: Reading and saving

    private func load() async {
        content = try? await app.load { try GoalContent.load(from: $0) }
        fill()
    }

    /// Starts from the target that applies, so that a change is a correction and not a blank form.
    private func fill() {
        guard content != nil else { return }
        let target = existing?.target ?? current?.target
        form = Form(
            style: target?.style ?? metric.usualStyle, value: text.typed(target?.value), upper: text.typed(target?.upper),
            note: existing?.note ?? (form.note == filled.note ? "" : form.note)
        )
        filled = form
    }

    private func save() async {
        guard let target else { return }
        let subject = text.journalName, metric = metric, period = period, day = day, now = app.clock.now, reason = reason
        // Weeks may have begun on another day when the one-off was made. It keeps its own date, so there is still only one.
        let isOneOff = start.isOneOff, own = existing?.start ?? day
        await write { store in
            var transaction = DiaryTransaction(action: isOneOff ? .setGoalOverride : .setGoal, subject: subject)
            guard isOneOff else {
                try transaction.create(GoalRevision(metric: metric, period: period, target: target, effectiveFrom: day, createdAt: now))
                return transaction
            }
            let override = GoalOverride(metric: metric, period: period, start: own, target: target, note: reason)
            if let current = try store.find(GoalOverride.self, override.id) {
                guard current.value != override else { throw DiaryError.nothingToChange }
                try transaction.update(override, expecting: current.revision)
            } else {
                try transaction.create(override)
            }
            return transaction
        }
    }

    private func remove(_ override: GoalOverride) async {
        let id = override.id, subject = text.journalName
        await write { store in
            guard let current = try store.find(GoalOverride.self, id) else { return nil }
            var transaction = DiaryTransaction(action: .removeGoal, subject: subject)
            try transaction.delete(current)
            return transaction
        }
    }

    private func write(_ plan: @escaping @Sendable (StoreEngine) throws -> DiaryTransaction?) async {
        do {
            try await app.update(plan)
            dismiss()
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// Everything a goal can measure, in the groups the rest of the app uses.
private struct GoalMetricPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Binding var metric: GoalMetric
    let productNames: [UUID: String]

    var body: some View {
        LabelList {
            group(tr("diary.meals"), NutrientID.labelCore.map(GoalMetric.nutrient))
            group(tr("report.section.movement"), [.activeEnergy, .steps, .trainingSessions, .trainingMinutes, .totalBurnReference])
            group(tr("weight.title"), [.weight])
            group(tr("report.section.doses"), [.adherence(nil)] + products.map { .adherence($0) })
            group(tr("nutrient.group.vitamins"), NutrientID.vitamins.map(GoalMetric.nutrient))
            group(tr("nutrient.group.minerals"), NutrientID.minerals.map(GoalMetric.nutrient))
            group(tr("nutrient.group.fattyAcids"), NutrientID.fattyAcids.map(GoalMetric.nutrient))
        }
        .navigationTitle(tr("goals.metric"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var products: [UUID] { productNames.sorted { $0.value < $1.value }.map(\.key) }

    private func group(_ title: String, _ metrics: [GoalMetric]) -> some View {
        ListSection(title) {
            ForEach(metrics, id: \.self) { option in
                Button {
                    metric = option
                    dismiss()
                } label: {
                    HStack(spacing: Space.s) {
                        Text(GoalText(metric: option, display: app.display, productNames: productNames).name).foregroundStyle(.ink)
                        Spacer(minLength: Space.s)
                        if option == metric {
                            Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel(tr("common.selected"))
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("goals.metric.\(option.description)")
            }
        }
    }
}
