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
    private let original: MealComponent
    @State private var food: FoodSnapshot
    @State private var value: Rational?
    @State private var unit: MeasureUnit
    @State private var fraction: Rational
    @State private var fill: SpoonCalibration.Fill
    @State private var weighedState: PreparationState
    @State private var leftovers: [Leftover]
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
        original = component
        let entered = component.portion.entered
        let isUnknown = component.portion.problem == .missing(.amount)
        _food = State(initialValue: component.food)
        _value = State(initialValue: isUnknown ? nil : entered.value)
        _unit = State(initialValue: entered.unit)
        _fraction = State(initialValue: entered.fraction)
        _fill = State(initialValue: entered.fill ?? .level)
        _weighedState = State(initialValue: entered.state)
        _leftovers = State(initialValue: component.portion.deductions.map(Leftover.init))
    }

    /// One part that was served and not eaten. A fish has bones, and some of it can stay on the plate as well.
    private struct Leftover: Identifiable {
        let id = UUID()
        var reason: PortionDeduction.Reason
        var value: Rational?
        var unit: MeasureUnit

        init(unit: MeasureUnit) { (reason, value, self.unit) = (.leftover, nil, unit) }

        init(_ deduction: PortionDeduction) {
            // "Half of the 150 g" is stored as a fraction, and the field shows what it comes to.
            (reason, value, unit) = (deduction.reason, deduction.quantity.value * deduction.quantity.fraction, deduction.quantity.unit)
        }

        var deduction: PortionDeduction? {
            guard let value, value.isPositive else { return nil }
            return PortionDeduction(reason: reason, quantity: EnteredQuantity(value, unit))
        }
    }

    private var portion: Portion? {
        guard let value, value.isPositive else { return nil }
        let entered = EnteredQuantity(
            value, unit, fraction: fraction, fill: unit.needsCalibration ? fill : nil, state: weighedState
        )
        return Portion(entered, deductions: leftovers.compactMap(\.deduction), for: food)
    }

    private var result: MealComponent? {
        // Values that were typed here take nothing for granted any more.
        let assumptions = food.source.kind == original.food.source.kind ? original.assumptions : []
        return portion.map { MealComponent(id: original.id, food: food, portion: $0, link: original.link, assumptions: assumptions) }
    }

    var body: some View {
        LabelList {
            amountSection
            if case .missing(let fact) = portion?.problem {
                MissingFactQuestion(food: food, fact: fact, entered: unit) { answer in
                    if let answered = food.answering(fact, with: answer, entered: unit) { food = answered }
                }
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
        .navigationTitle(food.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(doneTitle) { if let result { onSave(result) } }
                    .disabled(result == nil || portion?.problem == .deductionsExceedServed)
                    .accessibilityIdentifier("quantity.done")
            }
        }
        .onAppear { amountIsFocused = value == nil }
        .sheet(isPresented: $isCheckingValues) {
            FoodValuesSheet(draft: FoodDraftForm(food)) { edited in
                if let checked = edited.snapshot(fallbackName: food.name) { food = checked }
            }
            .labelStyles()
        }
    }

    /// What the numbers above are worked out from. A wrong one is corrected here, for this entry only.
    private var valuesSection: some View {
        Section {
            Button { isCheckingValues = true } label: {
                LabelRow(name: tr("entry.foodValues"), value: "", detail: basisText + ", " + SourceText.short(food), opens: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("quantity.values")
        }
    }

    private var amountSection: some View {
        Section {
            HStack {
                DecimalField(title: tr("entry.amount"), value: shown($value, in: unit))
                    .font(.system(.largeTitle, weight: .heavy).width(.compressed))
                    .focused($amountIsFocused)
                    .accessibilityIdentifier("quantity.value")
                Picker(tr("entry.unit"), selection: $unit) {
                    ForEach(units, id: \.self) { Text(app.display.unitName($0)).tag($0) }
                }
                .labelsHidden()
                // The number on screen stays when another unit is chosen.
                .onChange(of: unit) { old, new in value = value.map { $0 / app.display.size(of: old) * app.display.size(of: new) } }
                .accessibilityIdentifier("quantity.unit")
            }
            if unit == .package, let drained = food.packaging.drainedWeight {
                // The pack counts with its liquid until the person says that only the fish was eaten.
                Button(tr("entry.withoutLiquid", app.display.measure(drained, .gram))) {
                    (value, unit) = ((value ?? 1) * drained, .gram)
                }
                .compactActionStyle()
                .accessibilityIdentifier("quantity.drained")
            }
            FractionPicker(fraction: $fraction)
            if unit.needsCalibration {
                Picker(tr("measure.fill.title"), selection: $fill) {
                    ForEach(SpoonCalibration.Fill.allCases, id: \.self) { Text(tr("measure.fill.\($0.rawValue)")).tag($0) }
                }
            }
            if food.state == .cooked || food.isListedUncooked,
               unit == .gram || (weighedState == otherState && unit.changesInCooking) { weighedRow }
        } footer: {
            FootNote(tr("entry.basis", basisText))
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
        let isOther = Binding(get: { weighedState == otherState }, set: { weighedState = $0 ? otherState : .unknown })
        func name(_ isOther: Bool) -> String {
            tr("state.\((isOther ? otherState : food.state == .unknown ? .asSold : food.state).rawValue)")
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
        for candidate in usual + [unit] where !list.contains(candidate) { list.append(candidate) }
        return list
    }

    private var basisText: String {
        app.display.energy(food.nutrients[.energy]?.value) + " / " + app.display.measure(food.basis.amount, food.basis.unit)
    }

    @ViewBuilder private var resultSection: some View {
        if let contribution = result?.contribution {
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
            Toggle(tr("entry.hasLeftovers"), isOn: Binding(get: { !leftovers.isEmpty }, set: { isOn in
                withAnimation { leftovers = isOn ? [Leftover(unit: food.basis.unit)] : [] }
            }))
            .accessibilityIdentifier("quantity.hasLeftovers")
            ForEach($leftovers) { $leftover in
                HStack {
                    DecimalField(title: tr("entry.leftoverAmount"), value: shown($leftover.value, in: leftover.unit))
                        .accessibilityIdentifier("quantity.leftover")
                    Picker(tr("entry.unit"), selection: $leftover.unit) {
                        ForEach(food.convertibleUnits, id: \.self) { Text(app.display.unitName($0)).tag($0) }
                    }
                    .labelsHidden()
                    .onChange(of: leftover.unit) { old, new in
                        leftover.value = leftover.value.map { $0 / app.display.size(of: old) * app.display.size(of: new) }
                    }
                }
                Picker(tr("entry.leftoverReason"), selection: $leftover.reason) {
                    ForEach(PortionDeduction.Reason.allCases, id: \.self) { Text(tr("deduction.\($0.rawValue)")).tag($0) }
                }
            }
            if !leftovers.isEmpty {
                Button(tr("entry.leftoverMore"), systemImage: "plus") { withAnimation { leftovers.append(Leftover(unit: food.basis.unit)) } }
                    .rowActionStyle()
                    .accessibilityIdentifier("quantity.moreLeftovers")
                if leftovers.count > 1 {
                    Button(tr("entry.leftoverLess"), systemImage: "minus") { withAnimation { _ = leftovers.removeLast() } }.rowActionStyle()
                }
            }
        } footer: {
            FootNote(tr("entry.leftoverHint"))
        }
    }
}

/// "I had half of it" as one tap.
struct FractionPicker: View {
    @Environment(AppModel.self) private var app
    @Binding var fraction: Rational
    private let common: [Rational] = [1, Rational(3, 4), Rational(2, 3), Rational(1, 2), Rational(1, 3), Rational(1, 4)]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.s) {
                ForEach(options, id: \.self) { option in
                    Button(option == 1 ? tr("entry.whole") : app.display.fraction(option)) { fraction = option }
                        .buttonStyle(ChoiceButtonStyle(isChosen: option == fraction))
                        .accessibilityAddTraits(option == fraction ? .isSelected : [])
                        .accessibilityIdentifier("fraction.\(option.canonicalText)")
                }
            }
        }
        .scrollIndicators(.hidden)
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
