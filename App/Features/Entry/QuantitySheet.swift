import SwiftUI
import TrackerDomain

/// The amount form on its own, for changing a food that is already in a meal.
struct QuantitySheet: View {
    @Environment(\.dismiss) private var dismiss
    let component: MealComponent
    /// Offered when the food itself may be wrong.
    var onReplace: (() -> Void)?
    var onRemove: (() -> Void)?
    let onSave: (MealComponent) -> Void

    var body: some View {
        NavigationStack {
            QuantityForm(
                component: component, doneTitle: tr("common.done"), onReplace: onReplace.map { action in { leave(action) } },
                onRemove: onRemove.map { action in { leave(action) } }
            ) {
                onSave($0)
                dismiss()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }

    private func leave(_ action: () -> Void) {
        dismiss()
        action()
    }
}

/// Sets how much of one food was eaten. The result updates as you type.
struct QuantityForm: View {
    @Environment(AppModel.self) private var app
    let doneTitle: String
    private let onReplace: (() -> Void)?
    private let onRemove: (() -> Void)?
    let onSave: (MealComponent) -> Void
    @State private var draft: AmountDraft
    @State private var isCheckingValues = false
    @FocusState private var amountIsFocused: Bool

    init(
        component: MealComponent, doneTitle: String, onReplace: (() -> Void)? = nil, onRemove: (() -> Void)? = nil,
        onSave: @escaping (MealComponent) -> Void
    ) {
        self.doneTitle = doneTitle
        self.onReplace = onReplace
        self.onRemove = onRemove
        self.onSave = onSave
        _draft = State(initialValue: AmountDraft(component))
    }

    private var food: FoodSnapshot { draft.food }
    private var portion: Portion? { draft.portion }

    var body: some View {
        LabelList {
            amountSection
            if case .missing(let fact) = portion?.problem {
                MissingFactQuestion(food: food, fact: fact, entered: draft.unit) { answer in
                    if let answered = food.answering(fact, with: answer, entered: draft.unit) { draft.food = answered }
                }
                // The next question starts with an empty field.
                .id(fact)
            }
            resultSection
            leftoverSection
            valuesSection
            if onReplace != nil || onRemove != nil {
                Section {
                    if let onReplace {
                        Button(tr("assistant.otherFood"), systemImage: "arrow.left.arrow.right", action: onReplace)
                            .accessibilityIdentifier("quantity.replace")
                    }
                    if let onRemove {
                        Button(tr("meal.removeItem"), systemImage: "minus.circle", role: .destructive, action: onRemove)
                            .accessibilityIdentifier("quantity.remove")
                    }
                }
                .rowActionStyle()
            }
        }
        .navigationTitle(tr("entry.amount"))
        .navigationBarTitleDisplayMode(.inline)
        .bottomAction {
            Button(doneTitle) { if let result = draft.result { onSave(result) } }
                .disabled(portion == nil || portion?.problem == .deductionsExceedServed)
                .accessibilityIdentifier("quantity.done")
        }
        .onAppear { amountIsFocused = draft.value == nil }
        .sheet(isPresented: $isCheckingValues) {
            FoodValuesSheet(draft: FoodDraftForm(food)) { edited in
                if let checked = edited.snapshot(fallbackName: food.name) { draft.food = checked }
            }
            .labelStyles()
        }
    }

    /// What the numbers above are worked out from. A wrong one is corrected here, for this entry only.
    private var valuesSection: some View {
        Section {
            if draft.original.link?.batchID != nil {
                // A portion follows its dish, so a correction here would be lost.
                FootNote(tr("entry.dishValues"))
            } else {
                Button { isCheckingValues = true } label: {
                    LabelRow(name: tr("entry.foodValues"), value: "", detail: basisText + ", " + SourceText.short(food), opens: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("quantity.values")
            }
        }
    }

    private var amountSection: some View {
        Section {
            Text(food.name).font(.title2.weight(.bold)).padding(.vertical, Space.s).accessibilityAddTraits(.isHeader)
                .listRowSeparator(.hidden)
            HStack {
                DecimalField(title: tr("entry.amount"), value: shown($draft.value, in: draft.unit), placeholder: Display.unknown)
                    .font(.system(.largeTitle, weight: .heavy).width(.compressed))
                    .focused($amountIsFocused)
                    .accessibilityIdentifier("quantity.value")
                    .filledAmount()
                Picker(tr("entry.unit"), selection: Binding(get: { draft.unit }, set: { draft.choose($0, size: app.display.size) })) {
                    ForEach(units, id: \.self) { Text(app.display.unitName($0)).tag($0) }
                }
                .labelsHidden()
                .accessibilityIdentifier("quantity.unit")
            }
            .listRowSeparator(.hidden)
            if draft.unit == .package, let drained = food.packaging.drainedWeight {
                // The pack counts with its liquid until the person says that only the fish was eaten.
                Button(tr("entry.withoutLiquid", app.display.measure(drained, .gram))) {
                    draft.leaveOutLiquid(drained)
                }
                .compactActionStyle()
                .accessibilityIdentifier("quantity.drained")
            }
            FractionPicker(fraction: $draft.fraction)
            if draft.unit.needsCalibration {
                Picker(tr("measure.fill.title"), selection: $draft.fill) {
                    ForEach(SpoonCalibration.Fill.allCases, id: \.self) { Text(tr("measure.fill.\($0.rawValue)")).tag($0) }
                }
            }
            if food.state == .cooked || food.isListedUncooked,
               draft.unit == .gram || (draft.state == otherState && draft.unit.changesInCooking) { weighedRow }
        } footer: {
            ListNote(tr("entry.basis", basisText))
        }
    }

    /// Weights are typed the way they are shown, in ounces when those are chosen in the settings.
    private func shown(_ amount: Binding<Rational?>, in unit: MeasureUnit) -> Binding<Rational?> {
        let size = app.display.size(of: unit)
        return Binding(get: { amount.wrappedValue.map { $0 / size } }, set: { amount.wrappedValue = $0.map { $0 * size } })
    }

    /// The same weight of rice means three times as much when it was dry. The choice is between how the values are given
    /// and the other way.
    private var weighedRow: some View {
        let isOther = Binding(get: { draft.state == otherState }, set: { draft.state = $0 ? otherState : .unknown })
        func name(_ isOther: Bool) -> String {
            tr("state.\((isOther ? otherState : food.state == .unknown ? .asSold : food.state).rawValue)").capitalizedFirst
        }
        return MenuRow(title: tr("entry.weighed"), value: name(isOther.wrappedValue)) {
            Picker(tr("entry.weighed"), selection: isOther) { ForEach([false, true], id: \.self) { Text(name($0)).tag($0) } }
        }
        .accessibilityIdentifier("quantity.weighed")
    }

    private var otherState: PreparationState { food.state == .cooked ? .raw : .cooked }

    /// Everything that converts, plus the units people reach for first even when a fact is still missing.
    private var units: [MeasureUnit] {
        var list = food.convertibleUnits
        let usual: [MeasureUnit] = food.basis.unit == .batch
            ? [.batch, .gram, .milliliter] : [.gram, .milliliter, .piece, .package, .serving, .teaspoon, .tablespoon, .scoop]
        for candidate in usual + [draft.unit] where !list.contains(candidate) { list.append(candidate) }
        return list
    }

    private var basisText: String {
        app.display.energy(food.nutrients[.energy]?.value) + " / " + app.display.measure(food.basis.amount, food.basis.unit)
    }

    @ViewBuilder private var resultSection: some View {
        if let contribution = draft.result?.contribution {
            ListSection(tr("entry.result")) {
                LabelRow(name: tr("nutrient.energy"), value: app.display.energy(contribution[.energy]?.value))
                    .accessibilityIdentifier("quantity.energy")
                ForEach(NutrientID.macros, id: \.self) { id in
                    LabelRow(name: app.display.name(id), value: app.display.nutrient(id, contribution[id]?.value))
                }
                if let portion, let resolved = portion.resolved, !resolved.steps.isEmpty {
                    ConversionSteps(portion: portion, basis: food.basis.unit)
                }
            }
        } else if portion?.problem == .deductionsExceedServed {
            Notice(.problem, tr("entry.leftoverTooLarge"))
        }
    }

    private var leftoverSection: some View {
        Section {
            Toggle(tr("entry.hasLeftovers"), isOn: Binding(get: { !draft.leftovers.isEmpty }, set: { isOn in
                withAnimation { draft.leftovers = isOn ? [.init(unit: food.basis.unit)] : [] }
            }))
            .accessibilityIdentifier("quantity.hasLeftovers")
            ForEach($draft.leftovers) { $leftover in
                FieldRow(tr("entry.leftoverAmount")) {
                    HStack {
                        DecimalField(
                            title: tr("entry.leftoverAmount"), value: shown($leftover.value, in: leftover.unit), placeholder: Display.unknown
                        )
                        .accessibilityIdentifier("quantity.leftover")
                        .filledNumber()
                        Picker(tr("entry.unit"), selection: $leftover.unit) {
                            ForEach(food.convertibleUnits, id: \.self) { Text(app.display.unitName($0)).tag($0) }
                        }
                        .labelsHidden()
                        .onChange(of: leftover.unit) { old, new in
                            leftover.value = leftover.value.map { $0 / app.display.size(of: old) * app.display.size(of: new) }
                        }
                    }
                }
                Picker(tr("entry.leftoverReason"), selection: $leftover.reason) {
                    ForEach(PortionDeduction.Reason.allCases, id: \.self) { Text(tr("deduction.\($0.rawValue)")).tag($0) }
                }
            }
            if !draft.leftovers.isEmpty {
                Button(tr("entry.leftoverMore"), systemImage: "plus") { withAnimation { draft.leftovers.append(.init(unit: food.basis.unit)) } }
                    .rowActionStyle()
                    .accessibilityIdentifier("quantity.moreLeftovers")
                if draft.leftovers.count > 1 {
                    Button(tr("entry.leftoverLess"), systemImage: "minus") { withAnimation { _ = draft.leftovers.removeLast() } }.rowActionStyle()
                }
            }
        } footer: {
            ListNote(tr("entry.leftoverHint"))
        }
        .continuesList()
    }
}

/// "I had half of it" as one tap.
struct FractionPicker: View {
    @Environment(AppModel.self) private var app
    @Binding var fraction: Rational
    private let common: [Rational] = [1, Rational(3, 4), Rational(2, 3), Rational(1, 2), Rational(1, 3), Rational(1, 4)]

    var body: some View {
        ChoiceRow(
            options: options, selection: $fraction, title: { $0 == 1 ? tr("entry.whole") : app.display.fraction($0) },
            id: { "fraction.\($0.canonicalText)" }
        )
        .padding(.vertical, Space.s)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("entry.fraction"))
    }

    private var options: [Rational] { common.contains(fraction) ? common : common + [fraction] }
}

/// The facts used to get from what was entered to the basis of the nutrition values.
struct ConversionSteps: View {
    @Environment(AppModel.self) private var app
    let portion: Portion
    let basis: MeasureUnit

    var body: some View {
        DisclosureGroup(tr("entry.howCalculated")) {
            ForEach(Array((portion.resolved?.steps ?? []).enumerated()), id: \.offset) { _, step in
                Text(step.basis == .cookedYield
                    ? tr("conversion.cookedYield", app.display.number(step.factor, places: 2, trimmingZeros: true))
                    : app.display.measure(1, step.from) + " = " + app.display.measure(step.factor, step.to)
                        + " · " + tr("conversion.\(step.basis.rawValue)"))
                    .font(.footnote).foregroundStyle(.inkSoft)
            }
            if let amount = portion.resolved?.amount {
                Text(tr("entry.counted", app.display.measure(amount, basis))).font(.footnote.weight(.semibold))
            }
        }
        .font(.subheadline)
    }
}
