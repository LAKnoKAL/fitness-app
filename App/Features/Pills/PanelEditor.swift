import SwiftUI
import TrackerDomain

/// "Supplement facts" typed exactly as printed. Units are converted by the domain, and whatever cannot be converted
/// stays visible as unknown.
struct PanelEditor: View {
    @Environment(AppModel.self) private var app
    let label: ProductLabel
    @Binding var panel: IngredientPanel?
    /// The lines come from a photo that nobody has compared with the package yet.
    let isScanned: Bool
    /// Photos of the same bottle that could not be looked at. What they show is missing here.
    let missingPhotos: Int
    @State private var serving: Rational?
    @State private var editing: LineEdit?

    private struct LineEdit: Identifiable {
        let id = UUID()
        /// `nil` for a new line.
        let index: Int?
        let line: IngredientLine?
    }

    init(label: ProductLabel, panel: Binding<IngredientPanel?>, isScanned: Bool = false, missingPhotos: Int = 0) {
        self.label = label
        _panel = panel
        self.isScanned = isScanned
        self.missingPhotos = missingPhotos
        // Zero is what a panel has until somebody says how many units its amounts are for.
        _serving = State(initialValue: panel.wrappedValue.flatMap { $0.servingUnits.isPositive ? $0.servingUnits : nil })
    }

    private var lines: [IngredientLine] { panel?.lines ?? [] }

    var body: some View {
        LabelList {
            if missingPhotos > 0 {
                Notice(.caution, tr("picture.missing", missingPhotos) + ". " + tr("picture.missingHint")).accessibilityIdentifier("panel.scan.missing")
            }
            if isScanned { Notice(.info, tr("panel.scan.check")).accessibilityIdentifier("panel.scan.check") }
            Section {
                AmountRow(title: tr("panel.serving"), unit: app.display.unitWord(for: serving, of: label), value: $serving)
                    .accessibilityIdentifier("panel.serving")
                if serving?.isPositive != true, !lines.isEmpty {
                    Notice(.caution, tr("panel.problem.serving")).accessibilityIdentifier("panel.serving.missing")
                }
            } footer: {
                ListNote(tr("panel.servingHint"))
            }
            if !unclearMinerals.isEmpty {
                Notice(
                    .caution, tr("panel.minerals", unclearMinerals.map(app.display.name).joined(separator: ", ")),
                    actionTitle: tr("panel.minerals.elemental"), action: takeAsElements
                )
                .accessibilityIdentifier("panel.minerals")
            }
            Section {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Button { editing = LineEdit(index: index, line: line) } label: {
                        IngredientRow(line: line, issue: panel.flatMap { app.display.issue(of: line, in: $0) })
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("panel.line")
                }
                .onDelete { offsets in
                    panel?.lines.remove(atOffsets: offsets)
                    if lines.isEmpty { panel = nil }
                }
                Button(tr("panel.add"), systemImage: "plus") { editing = LineEdit(index: nil, line: nil) }
                    .rowActionStyle()
                    .accessibilityIdentifier("panel.add")
            } header: {
                ListTitle(tr("panel.title"))
            } footer: {
                ListNote(tr("panel.linesHint"))
            }
        }
        .navigationTitle(tr("panel.title"))
        .navigationBarTitleDisplayMode(.inline)
        // An empty field is refused on saving with a message. It is never quietly turned into one unit.
        .onChange(of: serving) { _, units in panel?.servingUnits = units ?? 0 }
        .sheet(item: $editing) { edit in
            IngredientSheet(line: edit.line, decimalSeparator: app.preferences.numberStyle.decimalSeparator) { line in
                // A second tap while the sheet closes must not add the line twice.
                guard editing?.id == edit.id else { return }
                store(line, at: edit.index)
                editing = nil
            }
            .labelStyles()
        }
    }

    private func store(_ line: IngredientLine, at index: Int?) {
        var changed = panel ?? IngredientPanel(servingUnits: serving ?? 0, lines: [])
        if let index, changed.lines.indices.contains(index) { changed.lines[index] = line } else { changed.lines.append(line) }
        panel = changed
    }

    // MARK: What to look at

    /// Weights that may belong to a compound. The form for one line asks, a photo and an imported file cannot.
    private var unclearMinerals: [NutrientID] {
        (panel?.issues ?? []).compactMap { if case .mineralFormMissing(let nutrient) = $0 { nutrient } else { nil } }
    }

    private func takeAsElements() {
        let minerals = unclearMinerals
        for index in lines.indices where lines[index].form == nil && minerals.contains(lines[index].nutrient) {
            panel?.lines[index].form = .elemental
        }
    }
}

/// One line of the panel: the printed amount, its second statement, and what is unclear about it.
struct IngredientRow: View {
    @Environment(AppModel.self) private var app
    let line: IngredientLine
    var issue: String?
    var opens = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LabelRow(
                name: app.display.name(line.nutrient), value: line.isUnstated ? tr("panel.unstated") : app.display.stated(line.amount, line.qualifier),
                detail: line.form.map { form in
                    [tr("panel.form.\(form.rawValue)"), line.amount.carotene.map { tr("panel.carotene.\($0.rawValue)").lowercasedFirst }]
                        .compactMap(\.self).joined(separator: ", ")
                },
                valueDetail: line.restated.map { app.display.stated($0, line.qualifier) }, opens: opens
            )
            if let issue {
                Text(issue).font(.footnote).foregroundStyle(Theme.clay).padding(.bottom, Space.m)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private extension NutrientAmount.Qualifier {
    /// As it is printed in front of a number. Such a value counts differently.
    var sign: String? {
        switch self {
        case .equals: nil
        case .lessThan: "<"
        case .approximate: "≈"
        }
    }
}

extension Display {
    /// Why a line of the panel does not count, or not as it looks.
    func issue(of line: IngredientLine, in panel: IngredientPanel) -> String? {
        guard let issue = issueText(of: line, in: panel) else { return nil }
        return line.visibleText.map { issue + " " + tr("panel.inPicture", $0) } ?? issue
    }

    private func issueText(of line: IngredientLine, in panel: IngredientPanel) -> String? {
        if line.isUnstated { return tr(line.visibleText == nil ? "panel.unstatedCounted" : "panel.unread") }
        for issue in panel.issues {
            switch issue {
            case .notConvertible(line.nutrient, .caroteneWeightRequired): return tr("panel.issue.carotene")
            case .notConvertible(line.nutrient, let reason): return tr("warning.unitNotConverted.\(reason.rawValue)", name(line.nutrient))
            case .statementsDisagree(line.nutrient): return tr("panel.issue.disagree")
            case .repeatedNutrient(line.nutrient): return tr("panel.issue.repeated")
            case .negativeAmount(line.nutrient): return tr("panel.problem.negative")
            default: continue
            }
        }
        return nil
    }

    /// "25 мкг", "< 1000 МО" or "125 % норми ЄС", as printed.
    func stated(_ amount: StatedAmount, _ qualifier: NutrientAmount.Qualifier) -> String {
        let number = (qualifier.sign.map { $0 + "\u{00A0}" } ?? "") + exact(amount.value)
        guard amount.unit == .percentDV else { return number + "\u{00A0}" + tr("common.unit.\(amount.unit.rawValue)") }
        // The words begin with the percent sign, and only Ukrainian has a space in front of it.
        return number + Self.percentSign.dropLast() + (amount.reference.map { tr("panel.reference.\($0.rawValue)") } ?? tr("common.unit.percent_DV"))
    }
}

// MARK: - One ingredient

private struct IngredientSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let onSave: (IngredientLine) -> Void
    @State private var draft: IngredientDraft

    init(line: IngredientLine?, decimalSeparator: String, onSave: @escaping (IngredientLine) -> Void) {
        self.onSave = onSave
        _draft = State(initialValue: IngredientDraft(line, decimalSeparator: decimalSeparator))
    }

    var body: some View {
        NavigationStack {
            LabelList {
                Section {
                    PageLink { NutrientPicker(nutrient: nutrient) } label: {
                        LabeledContent(
                            tr("panel.nutrient"), value: draft.nutrient.map(app.display.name) ?? tr("panel.nutrient.choose")
                        )
                    }
                    .accessibilityIdentifier("ingredient.nutrient")
                    Toggle(tr("panel.isStated"), isOn: $draft.isStated.animation()).accessibilityIdentifier("ingredient.isStated")
                } footer: {
                    if !draft.isStated { ListNote(tr("panel.unstatedHint")) }
                }
                if draft.isStated { amounts }
                if !draft.forms.isEmpty { form }
                ForEach(draft.caroteneWeights, id: \.self) { statement in
                    Section {
                        ChoiceRow(
                            options: CaroteneWeight.allCases.map(Optional.some), selection: $draft[carotene: statement],
                            title: { $0.map { tr("panel.carotene.\($0.rawValue)") } ?? "" }, id: { "ingredient.carotene.\($0?.rawValue ?? "")" }
                        )
                        .listRowSeparator(.hidden)
                    } header: {
                        ListTitle(tr("panel.carotene", app.display.stated(statement.amount, draft.qualifier)))
                    } footer: {
                        ListNote(tr("panel.caroteneHint"))
                    }
                }
            }
            .navigationTitle(tr("panel.ingredient"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
            }
            .bottomAction {
                TaskButton(tr("panel.saveLine")) { if let line = draft.line { onSave(line) } }
                    .disabled(draft.line == nil)
                    .accessibilityIdentifier("ingredient.save")
            }
        }
    }

    /// The label of a vitamin may leave its form out. For a mineral the weight means nothing without it, so there is no
    /// "not stated" and no preset.
    @ViewBuilder private var form: some View {
        if draft.needsForm {
            Section {
                ChoiceRow(
                    options: draft.forms.map(Optional.some), selection: $draft.form, title: name, id: { "ingredient.form.\($0?.rawValue ?? "")" }
                )
                .listRowSeparator(.hidden)
            } header: {
                ListTitle(tr("panel.form.mineral"))
            } footer: {
                ListNote(tr("panel.form.mineralHint"))
            }
        } else {
            Section {
                MenuRow(title: tr("panel.form"), value: name(of: draft.form)) {
                    ForEach([NutrientForm?.none] + draft.forms, id: \.self) { form in Button(name(of: form)) { draft.form = form } }
                }
                .accessibilityIdentifier("ingredient.form")
            } footer: {
                ListNote(tr("panel.form.vitaminHint"))
            }
        }
    }

    private func name(of form: NutrientForm?) -> String { tr(form.map { "panel.form.\($0.rawValue)" } ?? "panel.form.none") }

    private var amounts: some View {
        Section {
            StatedAmountRow(
                title: tr("panel.amount"), units: draft.units, sign: draft.qualifier.sign, text: $draft.text, unit: $draft.unit,
                reference: $draft.reference
            )
            .accessibilityIdentifier("ingredient.amount")
            unclear(isSecond: false)
            Toggle(tr("panel.restated"), isOn: $draft.isRestated.animation())
            if draft.isRestated {
                StatedAmountRow(
                    title: tr("panel.amount.second"), units: draft.units, sign: draft.qualifier.sign, text: $draft.secondText,
                    unit: $draft.secondUnit, reference: $draft.reference
                )
                unclear(isSecond: true)
            }
        } footer: {
            ListNote(draft.visibleText.map { tr("panel.inPicture", $0) } ?? tr("panel.amountHint"))
        }
    }

    @ViewBuilder private func unclear(isSecond: Bool) -> some View {
        if let choices = draft.unclear(isSecond: isSecond) { UnclearAmount(choices: choices) { draft.settle($0, isSecond: isSecond) } }
    }

    private var nutrient: Binding<NutrientID?> {
        Binding { draft.nutrient } set: { draft.choose($0) }
    }
}

/// One printed amount with its unit. A percentage also needs to know whose reference values the label uses.
private struct StatedAmountRow: View {
    let title: String
    let units: [NutrientUnit]
    /// "<" or "≈", when the label says so.
    let sign: String?
    /// Kept as typed, because the unit is often chosen after the number and decides what "5,000" means.
    @Binding var text: String
    @Binding var unit: NutrientUnit
    @Binding var reference: LabelJurisdiction?
    @FocusState private var isFocused: Bool

    var body: some View {
        FieldRow(title) {
            HStack(spacing: Space.s) {
                if let sign { Text(sign).foregroundStyle(.inkSoft) }
                TextField(title, text: $text, prompt: Text(verbatim: Display.unknown).foregroundStyle(.inkSoft))
                    .keyboardType(.decimalPad)
                    .focused($isFocused)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel(title)
                    .onChange(of: isFocused) { _, focused in
                        // Like every other number: the next digit replaces the old one.
                        guard focused, !text.isEmpty else { return }
                        Task { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
                    }
                    .filledNumber()
                Picker(tr("entry.unit"), selection: $unit) {
                    ForEach(units, id: \.self) { Text(tr("common.unit.\($0.rawValue)")).tag($0) }
                }
                .labelsHidden()
            }
        }
        if unit == .percentDV {
            Picker(tr("panel.reference"), selection: $reference) {
                Text(tr("panel.reference.none")).tag(LabelJurisdiction?.none)
                ForEach(LabelJurisdiction.allCases, id: \.self) {
                    Text(tr("panel.jurisdiction.\($0.rawValue)")).tag(LabelJurisdiction?.some($0))
                }
            }
        }
    }
}

/// "1,000 mg" on an American label. Nobody but the person can see whether it is a thousand.
private struct UnclearAmount: View {
    @Environment(AppModel.self) private var app
    let choices: [Rational]
    let choose: (Rational) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("panel.amount.unclear")).fontWeight(.semibold)
            FootNote(tr("panel.amount.unclearHint"))
            ChoiceRow(
                options: choices.map(Optional.some), selection: Binding(get: { nil }, set: { if let value = $0 { choose(value) } }),
                title: { $0.map(app.display.exact) ?? "" }, id: { "ingredient.amount.\($0?.canonicalText ?? "")" }
            )
        }
        .padding(.vertical, Space.s)
    }
}

/// One line as it is being typed.
struct IngredientDraft {
    var nutrient: NutrientID?
    var isStated = true
    var text = ""
    var unit = NutrientUnit.mg
    var isRestated = false
    var secondText = ""
    var secondUnit = NutrientUnit.iu
    var reference: LabelJurisdiction?
    var form: NutrientForm?
    private var carotene: CaroteneWeight?
    private var secondCarotene: CaroteneWeight?
    /// Kept from a scanned or imported label, until somebody types another number.
    var qualifier: NutrientAmount.Qualifier { text == printed.text ? printed.qualifier : .equals }
    private var printed = (text: "", qualifier: NutrientAmount.Qualifier.equals)
    private(set) var visibleText: String?
    private let decimalSeparator: String

    var value: Rational? { TypedAmount(text, unit: unit)?.value }
    var secondValue: Rational? { TypedAmount(secondText, unit: secondUnit)?.value }

    /// What the typed number can mean when it can mean two things.
    func unclear(isSecond: Bool) -> [Rational]? {
        guard isStated, isRestated || !isSecond,
              case .unclear(let thousands, let decimal)? = TypedAmount(isSecond ? secondText : text, unit: isSecond ? secondUnit : unit) else { return nil }
        return [thousands, decimal]
    }

    mutating func settle(_ value: Rational, isSecond: Bool) {
        if isSecond { secondText = typed(value) } else { text = typed(value) }
    }

    private func typed(_ value: Rational) -> String { DecimalField.text(value).replacingOccurrences(of: ".", with: decimalSeparator) }

    init(_ line: IngredientLine?, decimalSeparator: String) {
        self.decimalSeparator = decimalSeparator
        guard let line else { return }
        nutrient = line.nutrient
        form = line.form
        visibleText = line.visibleText
        unit = line.nutrient.definition.unit
        guard !line.isUnstated else {
            // An amount that a photo did not show clearly is on the label, so there is something to type.
            isStated = line.visibleText != nil
            return
        }
        text = typed(line.amount.value)
        printed = (text, line.qualifier)
        unit = line.amount.unit
        reference = line.amount.reference ?? line.restated?.reference
        carotene = line.amount.carotene
        if let restated = line.restated {
            isRestated = true
            secondText = typed(restated.value)
            secondUnit = restated.unit
            secondCarotene = restated.carotene
        }
    }

    mutating func choose(_ chosen: NutrientID?) {
        guard let chosen, chosen != nutrient else { return }
        nutrient = chosen
        form = nil
        (carotene, secondCarotene) = (nil, nil)
        unit = chosen.definition.unit
        secondUnit = units.first { $0 != unit } ?? unit
    }

    private var isMineral: Bool { nutrient?.definition.group == .mineral }
    private static let weights: [NutrientUnit] = [.mg, .ug, .g]
    /// "Magnesium glycinate 1000 mg" and "magnesium 1000 mg" are different amounts. A percentage is always the element.
    var needsForm: Bool { isMineral && isStated && Self.weights.contains(unit) }

    /// A printed weight of beta-carotene. Only the label says whether it is worked out as vitamin A already.
    struct CaroteneStatement: Hashable {
        let isSecond: Bool
        let amount: StatedAmount
    }

    var caroteneWeights: [CaroteneStatement] {
        guard isStated, nutrient == .vitaminA, form == .supplementalBetaCarotene || form == .dietaryBetaCarotene else { return [] }
        let first = value.map { CaroteneStatement(isSecond: false, amount: StatedAmount($0, unit)) }
        let second = isRestated ? secondValue.map { CaroteneStatement(isSecond: true, amount: StatedAmount($0, secondUnit)) } : nil
        return [first, second].compactMap { $0 }.filter { Self.weights.contains($0.amount.unit) }
    }

    subscript(carotene statement: CaroteneStatement) -> CaroteneWeight? {
        get { statement.isSecond ? secondCarotene : carotene }
        set { if statement.isSecond { secondCarotene = newValue } else { carotene = newValue } }
    }

    /// Units this nutrient can be printed in. International units exist only for some vitamins.
    var units: [NutrientUnit] {
        guard let nutrient else { return Self.weights }
        if nutrient == .energy { return [.kcal, .kJ] }
        var list = Self.weights
        if [.vitaminA, .vitaminD, .vitaminE].contains(nutrient) { list.append(.iu) }
        if LabelJurisdiction.allCases.contains(where: { NutrientReference.value(for: nutrient, in: $0) != nil }) { list.append(.percentDV) }
        return list
    }

    var forms: [NutrientForm] {
        switch nutrient {
        case .vitaminA?: [.retinol, .supplementalBetaCarotene, .dietaryBetaCarotene]
        case .vitaminE?: [.naturalVitaminE, .syntheticVitaminE]
        default: isMineral ? [.elemental, .compound] : []
        }
    }

    /// `nil` until there is enough to save.
    var line: IngredientLine? {
        guard let nutrient else { return nil }
        guard isStated else { return .unstated(nutrient) }
        guard let value, form != nil || !needsForm, unclear(isSecond: true) == nil else { return nil }
        let isCarotene = !caroteneWeights.isEmpty
        func stated(_ value: Rational, _ unit: NutrientUnit, _ carotene: CaroteneWeight?) -> StatedAmount {
            StatedAmount(
                value, unit, reference: unit == .percentDV ? reference : nil, carotene: isCarotene && Self.weights.contains(unit) ? carotene : nil
            )
        }
        return IngredientLine(
            nutrient, stated(value, unit, carotene),
            restated: isRestated && secondUnit != unit ? secondValue.map { stated($0, secondUnit, secondCarotene) } : nil,
            form: form, qualifier: qualifier, visibleText: visibleText
        )
    }
}

/// Every nutrient the diary knows, plus the name of anything else on the label.
struct NutrientPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Binding var nutrient: NutrientID?
    @State private var query = ""

    private var groups: [(title: String, ids: [NutrientID])] {
        [
            (tr("nutrient.group.vitamins"), NutrientID.vitamins), (tr("nutrient.group.minerals"), NutrientID.minerals),
            (tr("nutrient.group.fattyAcids"), NutrientID.fattyAcids), (tr("panel.group.other"), NutrientID.labelCore),
        ].map { group in (group.0, group.1.filter(matches)) }.filter { !$0.1.isEmpty }
    }

    var body: some View {
        LabelList {
            ForEach(groups, id: \.title) { group in
                ListSection(group.title) {
                    ForEach(group.ids, id: \.self) { id in row(app.display.name(id), id) }
                }
            }
            if !query.trimmed.isEmpty {
                ListSection(tr("panel.custom"), note: tr("panel.customHint")) { row(query.trimmed, .custom(query.trimmed)) }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        .navigationTitle(tr("panel.nutrient"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func matches(_ id: NutrientID) -> Bool {
        query.trimmed.isEmpty || app.display.name(id).localizedCaseInsensitiveContains(query.trimmed)
    }

    private func row(_ title: String, _ id: NutrientID) -> some View {
        Button {
            nutrient = id
            dismiss()
        } label: {
            HStack {
                Text(title).foregroundStyle(.ink)
                Spacer(minLength: Space.s)
                if id == nutrient {
                    Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel(tr("common.selected"))
                }
            }
            .padding(.vertical, Space.m)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nutrient.\(id.rawValue)")
    }
}
