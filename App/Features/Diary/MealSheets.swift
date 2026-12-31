import SwiftUI
import TrackerDomain

/// Full edit of a saved entry.
struct MealEditorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let mealID: UUID
    @State private var state = LoadState<MealComposer>.loading

    var body: some View {
        NavigationStack {
            LoadView(state: state, retry: { Task { await load() } }) { composer in
                MealForm(composer: composer) { dismiss() }
            }
            .navigationTitle(tr("meal.change"))
            .navigationBarTitleDisplayMode(.inline)
            .carefulClose(tr("common.cancel"), isUnsaved: state.value?.isUnsaved ?? false, id: "meal.cancel") { dismiss() }
        }
        .task { await load() }
    }

    private func load() async {
        let id = mealID
        do {
            guard let meal = try await app.load({ try $0.find(MealEntry.self, id) }) else {
                throw StoreError.notFound(RecordKey(.meal, id))
            }
            state = .loaded(MealComposer(editing: meal))
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

/// Moves an entry to another day or meal. It stays the same record, so it is never counted twice.
struct MoveMealSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let meal: Versioned<MealEntry>
    /// Any moment of the chosen day.
    @State private var date: Date
    @State private var slot: MealSlot
    @State private var isReviewing = false

    init(meal: Versioned<MealEntry>) {
        self.meal = meal
        _date = State(initialValue: meal.value.instant)
        _slot = State(initialValue: meal.value.slot)
    }

    private var day: LocalDate { app.calendar.localDate(of: date) }
    /// A stated time goes along to the other day. Another meal gets its usual hour.
    private var keepsTime: Bool { meal.value.timePrecision == .exact && slot == meal.value.slot }
    private var instant: Date {
        keepsTime
            ? app.calendar.instant(on: day, at: app.calendar.localTime(of: meal.value.instant))
            : slot.instant(on: day, isPlan: meal.value.state == .planned || day > app.today, now: app.clock.now, in: app.calendar)
    }

    var body: some View {
        NavigationStack {
            LabelList {
                SlotPicker(slot: $slot).listRowSeparator(.hidden)
                DatePicker(tr("entry.day"), selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .environment(\.timeZone, app.calendar.zone)
                    .environment(\.calendar, app.calendar.pickerCalendar)
            }
            .navigationTitle(tr("meal.move"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("common.next")) { isReviewing = true }
                        .disabled(day == app.calendar.localDate(of: meal.value.instant) && slot == meal.value.slot)
                }
            }
            .navigationDestination(isPresented: $isReviewing) {
                let precision = keepsTime ? TimePrecision.exact : .mealSlot
                ChangeReview(plan: { [id = meal.id, revision = meal.revision, instant, slot] editor in
                    try editor.move(mealID: id, to: instant, slot: slot, precision: precision, expecting: revision)
                }) { dismiss() }
            }
        }
    }
}

/// "I drank half this evening, the rest tomorrow." The meal becomes one shared batch, so its
/// ingredients are logged once however many portions there are.
struct SplitMealSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let meal: Versioned<MealEntry>
    @State private var eaten: Rational = Rational(1, 2)
    @State private var plansRest = true
    /// Any moment of the day the rest is planned for.
    @State private var restDate = Date.distantPast
    @State private var restSlot = MealSlot.snack
    @State private var isReviewing = false

    var body: some View {
        NavigationStack {
            LabelList {
                ListSection(tr("split.eaten")) {
                    FractionPicker(fraction: $eaten)
                    ShareRow(title: tr("split.thisPart"), share: eaten, totals: meal.value.totals)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("split.part")
                    if eaten < 1 { ShareRow(title: tr("split.rest"), share: 1 - eaten, totals: meal.value.totals) }
                }
                if eaten < 1 {
                    Section {
                        Toggle(tr("split.planRest"), isOn: $plansRest)
                        if plansRest {
                            SlotPicker(slot: $restSlot)
                            DatePicker(tr("entry.day"), selection: $restDate, displayedComponents: .date)
                                .environment(\.timeZone, app.calendar.zone)
                                .environment(\.calendar, app.calendar.pickerCalendar)
                        }
                    } footer: {
                        FootNote(tr("split.planHint"))
                    }
                }
            }
            .navigationTitle(tr("split.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("common.next")) { isReviewing = true }.accessibilityIdentifier("split.next")
                }
            }
            .navigationDestination(isPresented: $isReviewing) {
                ChangeReview(plan: plan) { dismiss() }
            }
        }
        .onAppear {
            let day = app.calendar.localDate(of: meal.value.instant)
            restDate = app.calendar.instant(on: day.adding(days: 1), at: .noon)
            restSlot = meal.value.slot
        }
    }

    private var plan: @Sendable (DiaryEditor) throws -> ChangePreview {
        let moment = restSlot.instant(on: app.calendar.localDate(of: restDate), isPlan: true, now: app.clock.now, in: app.calendar)
        let rest = plansRest && eaten < 1 ? PortionSplit.Rest(instant: moment, slot: restSlot) : nil
        let split = PortionSplit(eaten: eaten, rest: rest)
        return { [id = meal.id, revision = meal.revision] editor in
            try editor.split(mealID: id, into: split, expecting: revision)
        }
    }
}

/// Part of a whole with its energy and protein.
struct ShareRow: View {
    @Environment(AppModel.self) private var app
    let title: String
    let share: Rational
    let totals: NutrientTotals

    var body: some View {
        LabelRow(
            name: title + ", " + app.display.fraction(share), value: app.display.total(.energy, totals[.energy], share: share),
            valueDetail: tr("split.protein", app.display.total(.protein, totals[.protein], share: share))
        )
    }
}
