import SwiftUI
import TrackerDomain

/// Values of the food form exactly as typed. Turned into a snapshot only through `LabelNormalizer`.
struct FoodDraftForm: Equatable, Hashable {
    var name = ""
    var brand = ""
    var barcode: String?
    var basisAmount: Rational? = 100
    var basisUnit = MeasureUnit.gram
    var energy: Rational?
    var energyUnit = NutrientUnit.kcal
    var values: [NutrientID: Rational] = [:]
    var qualifiers: [NutrientID: NutrientAmount.Qualifier] = [:]
    var convention = CarbohydrateConvention.available
    /// Content of the pack in grams or millilitres. A pack can state both, and neither follows from the other.
    var netContent: Rational?
    var netUnit = MeasureUnit.gram
    /// Weight without the liquid of a tin.
    var drainedWeight: Rational?
    var pieces: Rational?
    var servingSize: Rational?
    var servingUnit = MeasureUnit.gram
    var pieceWeight: Rational?
    /// What one spoon holds. A spoon without an amount is not kept.
    struct Spoon: Hashable, Identifiable {
        let unit: MeasureUnit
        let fill: SpoonCalibration.Fill
        let contentUnit: MeasureUnit
        var amount: Rational?
        var id: String { unit.rawValue + "." + fill.rawValue }
    }
    var spoons: [Spoon] = []
    /// Weight of one millilitre.
    var density: Rational?
    /// Weight of what becomes of one raw gram.
    var cookedYield: Rational?
    var state = PreparationState.asSold
    var dairy = DairyStatus.unknown
    var source = FoodSource.manual
    /// False while a printed energy waits for somebody to read it. The macros must not answer in its place.
    var estimatesEnergy = true
    /// Facts from the original that this form does not show.
    private var base: FoodSnapshot?

    init(name: String = "") { self.name = name }

    init(_ food: FoodSnapshot) {
        base = food
        name = food.name
        brand = food.brand ?? ""
        barcode = food.barcode
        basisAmount = food.basis.amount
        basisUnit = food.basis.unit
        // An estimate is recalculated from the macros instead of being frozen as if it were printed.
        energy = food.energyOrigin == .estimatedFromMacros ? nil : food.nutrients[.energy]?.value
        // Carbohydrates with fibre have no field of their own. They follow from the two that have one.
        for (id, amount) in food.nutrients.amounts where id != .energy && id != .totalCarbohydrate {
            values[id] = amount.value
            qualifiers[id] = amount.qualifier
        }
        convention = food.carbohydrateConvention
        netContent = food.packaging.netWeight ?? food.packaging.netVolume
        netUnit = food.packaging.netWeight != nil ? .gram : food.packaging.netVolume != nil ? .milliliter : contentUnit
        drainedWeight = food.packaging.drainedWeight
        pieces = food.packaging.pieces
        servingSize = food.packaging.servingSize?.amount
        servingUnit = food.packaging.servingSize?.unit ?? contentUnit
        pieceWeight = food.packaging.pieceWeight
        spoons = food.calibrations.map {
            Spoon(unit: $0.unit, fill: $0.fill, contentUnit: $0.equals.unit, amount: $0.equals.amount)
        }
        density = food.density
        cookedYield = food.cookedYield
        state = food.state
        dairy = food.dairy
        source = food.source
    }

    /// What somebody types is exact. "<0,5" corrected to 3 is 3 and no longer "less than".
    subscript(_ id: NutrientID) -> Rational? {
        get { values[id] }
        set { (values[id], qualifiers[id]) = (newValue, nil) }
    }

    /// The sign printed in front of a value.
    func sign(_ id: NutrientID) -> String? {
        switch qualifiers[id] {
        case .lessThan: "<"
        case .approximate: "≈"
        case .equals, nil: nil
        }
    }

    /// What packs and servings of such a food are usually measured in.
    var contentUnit: MeasureUnit { basisUnit == .milliliter ? .milliliter : .gram }

    /// Another basis brings its usual amount. Pack and serving follow as long as nothing was stated for them.
    mutating func basisUnitChanged() {
        basisAmount = basisUnit == .gram || basisUnit == .milliliter ? 100 : 1
        if netContent == nil { netUnit = contentUnit }
        if servingSize == nil { servingUnit = contentUnit }
    }

    var basis: Measure? {
        guard let basisAmount, basisAmount.isPositive else { return nil }
        return Measure(basisAmount, basisUnit)
    }

    var normalized: NormalizedLabel? {
        guard let basis else { return nil }
        var facts = values.map { LabelFact($0.key, $0.value, $0.key.definition.unit, qualifier: qualifiers[$0.key] ?? .equals) }
        if let energy { facts.append(LabelFact(.energy, energy, energyUnit)) }
        return LabelNormalizer.normalize(
            facts.sorted { $0.nutrient.rawValue < $1.nutrient.rawValue }, basis: basis, convention: convention, allowMacroEnergy: estimatesEnergy
        )
    }

    /// The values with everything the form cannot show: that a value is only a part, or "about". Whatever nobody touched
    /// is as it was.
    private func nutrients(of label: NormalizedLabel) -> NutrientVector {
        guard let base, let before = self.base.map(FoodDraftForm.init), basis == before.basis, convention == before.convention else {
            return label.nutrients
        }
        var nutrients = label.nutrients
        for (id, amount) in base.nutrients.amounts where values[id] != nil && values[id] == before.values[id]
            && qualifiers[id] == before.qualifiers[id] {
            nutrients[id] = amount
        }
        if energy != nil, energy == before.energy, energyUnit == before.energyUnit { nutrients[.energy] = base.nutrients[.energy] }
        if let total = base.nutrients[.totalCarbohydrate] {
            let parts = [NutrientID.carbohydrate, .fiber], isKept = parts.allSatisfy { values[$0] == before.values[$0] }
            let sum = nutrients[.carbohydrate].flatMap { carbohydrate in nutrients[.fiber].map { carbohydrate.value + $0.value } }
            nutrients[.totalCarbohydrate] = isKept ? total : sum.map { NutrientAmount($0) }
        }
        return nutrients
    }

    /// Whose numbers these are now. Somebody who corrects a catalogue entry has typed them, and what is left of it still
    /// needs its attribution. Reading a label once more by eye stays the label.
    private var sourceOfValues: FoodSource {
        guard source.kind != .label, source.kind != .manual, !hasOriginalValues else { return source }
        return FoodSource(kind: .manual, attribution: source.attribution)
    }

    /// Nobody typed other values, so an estimate is as uncertain as before.
    private var hasOriginalValues: Bool {
        guard let before = base.map(FoodDraftForm.init) else { return true }
        return energy == before.energy && energyUnit == before.energyUnit && values == before.values && basis == before.basis
            && convention == before.convention
    }

    /// A weight that was changed here is no longer the one on the label.
    private var calibrations: [SpoonCalibration] {
        spoons.compactMap { spoon in
            guard let amount = spoon.amount, amount.isPositive else { return nil }
            let known = base?.calibrations.first { $0.unit == spoon.unit && $0.fill == spoon.fill && $0.equals.amount == amount }
            return known ?? SpoonCalibration(
                unit: spoon.unit, fill: spoon.fill, equals: Measure(amount, spoon.contentUnit), origin: .weighedByUser
            )
        }
    }

    var snapshot: FoodSnapshot? { snapshot(fallbackName: "") }

    /// A label may show the values and not the name. Its food then carries the fallback until the person names it.
    func snapshot(fallbackName: String) -> FoodSnapshot? {
        // Looking at the values is no change.
        if let base, self == FoodDraftForm(base) { return base }
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines), trimmed = typed.isEmpty ? fallbackName : typed
        guard !trimmed.isEmpty, let basis, let label = normalized, !label.nutrients.isEmpty else { return nil }
        var packaging = base?.packaging ?? .none
        // The form shows the weight when a pack states both. The volume then stays as it was printed.
        let printed = packaging.netWeight != nil ? MeasureUnit.gram : .milliliter
        if netUnit == .gram { packaging.netWeight = netContent } else { packaging.netVolume = netContent }
        if netUnit != printed {
            if printed == .gram { packaging.netWeight = nil } else { packaging.netVolume = nil }
        }
        packaging.drainedWeight = drainedWeight
        packaging.pieces = pieces
        packaging.servingSize = servingSize.map { Measure($0, servingUnit) }
        packaging.pieceWeight = pieceWeight
        let trimmedBrand = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        return FoodSnapshot(
            name: trimmed, brand: trimmedBrand.isEmpty ? nil : trimmedBrand, barcode: barcode, basis: basis,
            nutrients: nutrients(of: label), packaging: packaging, density: density, calibrations: calibrations,
            cookedYield: cookedYield, state: state, carbohydrateConvention: label.convention, dairy: dairy,
            energyOrigin: label.energyOrigin, source: sourceOfValues, originalFacts: base?.originalFacts ?? [],
            energyRange: hasOriginalValues ? base?.energyRange : nil
        )
    }
}

/// The values of a food as they are printed: name, table, pack, and the rest behind one tap.
struct FoodFormFields<Extra: View>: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: FoodDraftForm
    /// For a saved product. A correction for one entry has no use for them.
    var hasMeasures = false
    @ViewBuilder let extra: Extra
    @State private var showsMore = false

    private let extras: [NutrientID] = [.saturatedFat, .sugars, .fiber, .salt, .polyols, .erythritol, .alcohol]

    var body: some View {
        LabelList {
            valuesSection
            warningsSection
            packageSection
            if hasMeasures { MeasuresSection(draft: $draft) }
            Section {
                DisclosureGroup(tr("food.more"), isExpanded: $showsMore) {
                    ForEach(extras, id: \.self) { valueRow($0) }
                    Picker(tr("food.carbConvention"), selection: $draft.convention) {
                        Text(tr("food.carbs.available")).tag(CarbohydrateConvention.available)
                        Text(tr("food.carbs.total")).tag(CarbohydrateConvention.total)
                        Text(tr("food.carbs.unknown")).tag(CarbohydrateConvention.unknown)
                    }
                    Picker(tr("food.state"), selection: $draft.state) {
                        ForEach(PreparationState.allCases, id: \.self) { Text(tr("state.\($0.rawValue)").capitalizedFirst).tag($0) }
                    }
                    Picker(tr("food.dairy"), selection: $draft.dairy) {
                        ForEach([DairyStatus.unknown, .notListed, .lactoseFree, .possible, .explicit], id: \.self) {
                            Text(tr("dairy.\($0.rawValue)")).tag($0)
                        }
                    }
                }
            }
            NutrientListSection(title: tr("food.vitaminsMinerals"), draft: $draft)
            extra
        }
    }

    private var valuesSection: some View {
        Section {
            FieldRow(tr("food.name")) {
                TextField(tr("food.name"), text: $draft.name, prompt: Text(Display.unknown).foregroundStyle(.inkSoft))
                    .accessibilityIdentifier("food.name")
                    .filledWords()
            }
            FieldRow(tr("food.brand")) {
                TextField(tr("food.brand"), text: $draft.brand, prompt: Text(tr("food.optional")).foregroundStyle(.inkSoft)).filledWords()
            }
            FieldRow(tr("food.valuesPer")) {
                HStack {
                    DecimalField(title: tr("food.valuesPer"), value: $draft.basisAmount, placeholder: Display.unknown).filledNumber()
                    Picker(tr("entry.unit"), selection: $draft.basisUnit) {
                        ForEach([MeasureUnit.gram, .milliliter, .serving, .piece, .package], id: \.self) {
                            Text(tr("measure.short.\($0.rawValue)")).tag($0)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: draft.basisUnit) { draft.basisUnitChanged() }
                }
            }
            FieldRow(tr("nutrient.energy")) {
                HStack {
                    DecimalField(title: tr("nutrient.energy"), value: $draft.energy, placeholder: Display.unknown)
                        .accessibilityIdentifier("food.energy")
                        .filledNumber()
                    Picker(tr("entry.unit"), selection: $draft.energyUnit) {
                        Text(tr("common.unit.kcal")).tag(NutrientUnit.kcal)
                        Text(tr("common.unit.kJ")).tag(NutrientUnit.kJ)
                    }
                    .labelsHidden()
                }
            }
            ForEach(NutrientID.macros, id: \.self) { valueRow($0) }
        } footer: {
            ListNote(tr("food.blankMeansUnknown"))
        }
    }

    private func valueRow(_ id: NutrientID) -> some View {
        AmountRow(title: app.display.name(id), unit: tr("common.unit.\(id.definition.unit.rawValue)"), sign: draft.sign(id), value: $draft[id])
            .accessibilityIdentifier("food.\(id.rawValue)")
    }

    @ViewBuilder private var warningsSection: some View {
        if let label = draft.normalized {
            if label.energyOrigin == .estimatedFromMacros, let energy = label.nutrients[.energy] {
                Section { Notice(.info, tr("food.energyEstimated", app.display.energy(energy.value))) }
            } else if label.nutrients[.energy] == nil, draft.convention == .unknown, label.nutrients[.fiber] != nil,
                      NutrientID.macros.allSatisfy({ label.nutrients[$0] != nil }) {
                Section { Notice(.caution, tr("food.needsConvention")) }
            }
            if !label.warnings.isEmpty {
                Section {
                    ForEach(label.warnings, id: \.self) { Notice(.caution, WarningText.text(for: $0, display: app.display)) }
                }
            }
        }
    }

    private var packageSection: some View {
        Section {
            MeasureRow(title: tr("food.netContent"), units: [.gram, .milliliter], value: $draft.netContent, unit: $draft.netUnit)
            if draft.netUnit == .gram {
                AmountRow(title: tr("food.drainedWeight"), unit: tr("measure.short.g"), value: $draft.drainedWeight)
                    .accessibilityIdentifier("food.drainedWeight")
            }
            AmountRow(title: tr("food.pieces"), unit: tr("measure.short.piece"), value: $draft.pieces)
            AmountRow(title: tr("food.pieceWeight"), unit: tr("measure.short.g"), value: $draft.pieceWeight)
            MeasureRow(
                title: tr("food.servingSize"), units: [.gram, .milliliter, .piece, .slice, .teaspoon, .tablespoon, .scoop],
                value: $draft.servingSize, unit: $draft.servingUnit
            )
            if let barcode = draft.barcode {
                LabelRow(name: tr("picture.barcode"), value: barcode)
                Button(tr("food.forgetBarcode")) { draft.barcode = nil }
                    .rowActionStyle()
                    .accessibilityIdentifier("food.forgetBarcode")
            }
        } header: {
            ListTitle(tr("food.package"))
        } footer: {
            ListNote(tr("food.packageHint"))
        }
    }
}

/// What the person weighed: no pack prints it. An answer in an entry arrives here, and a wrong one is corrected here.
private struct MeasuresSection: View {
    @Binding var draft: FoodDraftForm

    var body: some View {
        Section {
            ForEach($draft.spoons) { $spoon in
                AmountRow(
                    title: (tr("measure.one.\(spoon.unit.rawValue)") + ", " + tr("measure.fill.\(spoon.fill.rawValue)")).capitalizedFirst,
                    unit: tr("measure.short.\(spoon.contentUnit.rawValue)"), value: $spoon.amount
                )
                .accessibilityIdentifier("food.spoon." + spoon.id)
            }
            if draft.basisUnit == .gram || draft.basisUnit == .milliliter {
                AmountRow(title: tr("food.density"), unit: tr("measure.short.g"), value: $draft.density)
                    .accessibilityIdentifier("food.density")
            }
            if draft.basisUnit == .gram {
                AmountRow(title: tr("food.cookedYield"), unit: tr("measure.short.g"), value: $draft.cookedYield)
                    .accessibilityIdentifier("food.cookedYield")
            }
            Menu(tr("food.addMeasure"), systemImage: "plus") {
                ForEach([MeasureUnit.scoop, .tablespoon, .teaspoon], id: \.self) { unit in
                    Menu(tr("measure.one.\(unit.rawValue)").capitalizedFirst) {
                        ForEach(SpoonCalibration.Fill.allCases, id: \.self) { fill in
                            let spoon = FoodDraftForm.Spoon(unit: unit, fill: fill, contentUnit: draft.contentUnit)
                            Button(tr("measure.fill.\(fill.rawValue)").capitalizedFirst) { draft.spoons.append(spoon) }
                                .disabled(draft.spoons.contains { $0.id == spoon.id })
                        }
                    }
                }
            }
            .menuStyle(.button)
            .rowActionStyle()
            .accessibilityIdentifier("food.addMeasure")
        } header: {
            ListTitle(tr("food.measures"))
        } footer: {
            ListNote(tr("food.measuresHint"))
        }
    }
}

/// Label on the left, amount and one of a few units on the right.
private struct MeasureRow: View {
    let title: String
    let units: [MeasureUnit]
    @Binding var value: Rational?
    @Binding var unit: MeasureUnit

    var body: some View {
        FieldRow(title) {
            HStack(spacing: Space.s) {
                DecimalField(title: title, value: $value, placeholder: Display.unknown).filledNumber()
                Picker(tr("entry.unit"), selection: $unit) {
                    ForEach(units.contains(unit) ? units : units + [unit], id: \.self) { Text(tr("measure.short.\($0.rawValue)")).tag($0) }
                }
                .labelsHidden()
            }
        }
    }
}

extension FoodFormFields where Extra == EmptyView {
    init(draft: Binding<FoodDraftForm>) { self.init(draft: draft) { EmptyView() } }
}

/// All values of a food in the usual form, for this entry only. No product is saved by it.
struct FoodValuesSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let opened: FoodDraftForm
    @State private var draft: FoodDraftForm
    private let onDone: (FoodDraftForm) -> Void

    init(draft: FoodDraftForm, onDone: @escaping (FoodDraftForm) -> Void) {
        opened = draft
        _draft = State(initialValue: draft)
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            FoodFormFields(draft: $draft)
                .navigationTitle(tr("label.edit"))
                .navigationBarTitleDisplayMode(.inline)
                .carefulClose(tr("common.cancel"), isUnsaved: draft != opened, id: "label.cancel") { dismiss() }
                .bottomAction {
                    Button(tr("common.done")) {
                        onDone(draft)
                        dismiss()
                    }
                    .disabled(draft.snapshot(fallbackName: "-") == nil)
                    .accessibilityIdentifier("label.done")
                }
        }
    }
}

/// Creates or edits a food in the library. Entries already in the diary keep the values they had.
struct FoodEditorForm: View {
    @Environment(AppModel.self) private var app
    private let opened: FoodDraftForm
    @State private var draft: FoodDraftForm
    /// `nil` creates a new food.
    private let itemID: UUID?
    @State private var isFavorite: Bool
    /// Behind another screen it has a way back, and on its own a button that closes it.
    private let isPushed: Bool
    private let onCancel: () -> Void
    private let onSaved: (FoodItem) -> Void
    @State private var failure: String?
    /// Identity of a new food, the same for a second tap on "Save".
    @State private var newID = UUID()

    init(
        draft: FoodDraftForm, itemID: UUID?, isFavorite: Bool = false, isPushed: Bool = false, onCancel: @escaping () -> Void = {},
        onSaved: @escaping (FoodItem) -> Void
    ) {
        opened = draft
        _draft = State(initialValue: draft)
        self.itemID = itemID
        _isFavorite = State(initialValue: isFavorite)
        self.isPushed = isPushed
        self.onCancel = onCancel
        self.onSaved = onSaved
    }

    var body: some View {
        // A whole label is a lot of typing.
        if isPushed {
            form.carefulBack(isUnsaved: draft != opened, id: "food.back", close: onCancel)
        } else {
            form.carefulClose(tr("common.cancel"), isUnsaved: draft != opened, id: "food.cancel", close: onCancel)
        }
    }

    private var form: some View {
        FoodFormFields(draft: $draft, hasMeasures: true) {
            Section {
                Toggle(tr("library.favorite"), isOn: $isFavorite)
            } footer: {
                if itemID != nil { ListNote(tr("food.pastUnchanged")) }
            }
            .continuesList()
            if let failure { Notice(.problem, failure) }
        }
        .navigationTitle(itemID == nil ? tr("entry.newFood") : tr("food.edit"))
        .navigationBarTitleDisplayMode(.inline)
        .bottomAction {
            TaskButton(tr("common.save")) { await save() }
                .disabled(draft.snapshot == nil)
                .accessibilityIdentifier("food.save")
        }
        .task {
            guard let itemID else { return }
            isFavorite = (try? await app.load { try $0.find(FoodItem.self, itemID)?.value.isFavorite }) ?? false
        }
    }

    private func save() async {
        guard let snapshot = draft.snapshot else { return }
        let itemID = itemID, isFavorite = isFavorite
        let id = itemID ?? newID
        do {
            try await app.update { store in
                var transaction = DiaryTransaction(action: .saveFood, subject: snapshot.name)
                if let itemID {
                    guard let current = try store.find(FoodItem.self, itemID) else {
                        throw StoreError.notFound(RecordKey(.food, itemID))
                    }
                    var item = current.value
                    item.snapshot = snapshot
                    item.isFavorite = isFavorite
                    try transaction.update(item, expecting: current.revision)
                } else {
                    try transaction.create(FoodItem(id: id, snapshot: snapshot, isFavorite: isFavorite))
                }
                return transaction
            }
            if let saved = try await app.load({ try $0.find(FoodItem.self, id)?.value }) { onSaved(saved) }
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

/// Optional nutrients, one picker away so the form stays short.
struct NutrientListSection: View {
    @Environment(AppModel.self) private var app
    let title: String
    @Binding var draft: FoodDraftForm
    /// Chosen here, or there from the start. An empty field stays in its place while somebody types into it.
    @State private var listed: Set<NutrientID> = []

    private static let groups: [(String, [NutrientID])] = [
        ("vitamins", NutrientID.vitamins), ("minerals", NutrientID.minerals), ("fattyAcids", NutrientID.fattyAcids),
    ]

    var body: some View {
        ListSection(title) {
            // One row of the list. As rows of their own they were built anew at the first change, and the keyboard was gone
            // after one digit.
            if !shown.isEmpty {
                VStack(spacing: 0) {
                    ForEach(shown, id: \.self) { id in
                        if id != shown.first { Rule() }
                        AmountRow(
                            title: app.display.name(id), unit: tr("common.unit.\(id.definition.unit.rawValue)"), sign: draft.sign(id), value: $draft[id]
                        )
                        .accessibilityIdentifier("food.\(id.rawValue)")
                    }
                }
            }
            Menu(tr("food.addNutrient"), systemImage: "plus") {
                ForEach(Self.groups, id: \.0) { name, ids in
                    Menu(tr("nutrient.group.\(name)")) {
                        ForEach(ids.filter { !shown.contains($0) }, id: \.self) { id in
                            Button(app.display.name(id)) { listed.insert(id) }
                        }
                    }
                }
            }
            .menuStyle(.button)
            .rowActionStyle()
        }
        .onAppear { listed.formUnion(draft.values.keys) }
    }

    private var shown: [NutrientID] {
        Self.groups.flatMap(\.1).filter { draft.values[$0] != nil || listed.contains($0) }
    }
}

/// Plain sentences for label contradictions. The printed value is always kept.
enum WarningText {
    static func text(for warning: LabelWarning, display: Display) -> String {
        switch warning {
        case .energyUnitsDisagree(let kcal, let fromKilojoules):
            tr("warning.energyUnitsDisagree", display.energy(kcal), display.energy(fromKilojoules))
        case .energyDiffersFromMacros(let stated, let estimated):
            tr("warning.energyDiffersFromMacros", display.energy(stated), display.energy(estimated))
        case .exceedsBasis(let id): tr("warning.exceedsBasis", display.name(id))
        case .macrosExceedBasis: tr("warning.macrosExceedBasis")
        case .partExceedsWhole(let part, let whole): tr("warning.partExceedsWhole", display.name(part), display.name(whole))
        case .saltAndSodiumDisagree: tr("warning.saltAndSodiumDisagree")
        case .duplicateValues(let id): tr("warning.duplicateValues", display.name(id))
        case .unitNotConverted(let id, _, let reason):
            tr("warning.unitNotConverted.\(reason.rawValue)", id == .sodiumOnLabel ? tr("nutrient.sodium") : display.name(id))
        case .negativeValue(let id): tr("warning.negativeValue", display.name(id))
        }
    }
}
