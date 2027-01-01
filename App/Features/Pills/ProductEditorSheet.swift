import SwiftUI
import TrackerDomain

/// Adds a product from its package, or changes what the package says. A new product goes on to its schedule.
struct ProductEditorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    private let productID: UUID?
    /// Name of a new product, as soon as it is stored.
    private let onAdded: (String) -> Void
    @State private var state: LoadState<ProductDraft>
    @State private var saved: SavedProduct?

    private struct SavedProduct: Hashable, Identifiable { let id: UUID }

    init(productID: UUID?) {
        self.productID = productID
        onAdded = { _ in }
        _state = State(initialValue: productID == nil ? .loaded(ProductDraft()) : .loading)
    }

    /// Only the name is filled in. Everything else comes from the person's own package.
    init(name: String) { self.init(draft: ProductDraft(category: .supplement, name: name)) }

    init(draft: ProductDraft, onAdded: @escaping (String) -> Void = { _ in }) {
        productID = nil
        self.onAdded = onAdded
        _state = State(initialValue: .loaded(draft))
    }

    var body: some View {
        NavigationStack {
            LoadView(state: state, retry: { Task { await load() } }) { draft in
                ProductForm(draft: draft) { product, isNew in
                    guard isNew else { return dismiss() }
                    onAdded(product.label.name)
                    saved = SavedProduct(id: product.id)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
            }
            .navigationDestination(item: $saved) { product in
                ScheduleEditor(productID: product.id, scheduleID: nil) { dismiss() }
                    .navigationBarBackButtonHidden()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(tr("schedule.later")) { dismiss() }.accessibilityIdentifier("schedule.later")
                        }
                    }
            }
        }
        .task { if productID != nil, state.value == nil { await load() } }
    }

    private func load() async {
        guard let id = productID else { return }
        let now = app.clock.now
        do {
            let (product, counted) = try await app.load { store in
                guard let product = try store.find(MedicationProduct.self, id) else { throw MedicationError.unknownProduct(id) }
                return (product, try CountedAmounts.load(of: product.value, from: store, now: now))
            }
            state = .loaded(ProductDraft(product, counted: counted, decimalSeparator: app.preferences.numberStyle.decimalSeparator))
        } catch {
            state = .failed(PillMessage.text(for: error))
        }
    }
}

/// Numbers that are stored in the unit of a product. A new unit would give each of them another meaning.
nonisolated struct CountedAmounts: Sendable, Equatable {
    /// Amounts of the running schedules, each once.
    var planned: [Rational] = []
    var left: Rational?

    static func load(of product: MedicationProduct, from store: StoreEngine, now: Date) throws -> CountedAmounts {
        let schedules = try store.fetch(ScheduleRevision.self, RecordQuery(group: product.id)).map(\.value)
        let units = ScheduleRevision.running(in: schedules, at: now).flatMap(\.plan.slots).sorted { $0.time < $1.time }.map(\.units)
        let entries = try store.fetch(StockEntry.self, RecordQuery(group: product.id)).map(\.value)
        let doses = try store.fetch(DoseEvent.self, RecordQuery(group: product.id)).map(\.value)
        return CountedAmounts(
            planned: units.reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
            left: StockLevel(product: product, entries: entries, doses: doses)?.units
        )
    }
}

/// The product as it is being typed.
nonisolated struct ProductDraft: Sendable, Equatable {
    var id = UUID()
    /// `nil` for a product that is not stored yet.
    var revision: Int?
    var category = ProductLabel.Category.medication
    var name = ""
    /// `nil` until somebody has looked at the package. A capsule must not become a tablet because nobody said so.
    var form: DosageForm?
    var unit = DoseUnit.other
    var customUnit = ""
    /// As printed. A combined product has several numbers: "875/125".
    var strengthText = ""
    var strengthUnit = ""
    var panel: IngredientPanel?
    var directions = ""
    var tracksStock = false
    /// Units in the package now. Asked once, when the product is added.
    var inPackage: Rational?
    var refillThreshold: Rational?
    var isArchived = false
    var healthLink: AppleHealthLink?
    /// The label as it is stored, and what is counted in its unit.
    private(set) var stored: ProductLabel?
    private(set) var counted = CountedAmounts()

    init() {}

    init(category: ProductLabel.Category, name: String, healthLink: AppleHealthLink? = nil) {
        self.category = category
        self.name = name
        self.healthLink = healthLink
    }

    /// What a photographed label says. The person checks it and adds the rest.
    init(_ label: SupplementLabel) {
        self.init(category: .supplement, name: label.name ?? "")
        takeForm(from: label)
        panel = label.ingredients(countedIn: unit)
    }

    /// The label names capsules or tablets. That is news only while nobody has chosen the form.
    mutating func takeForm(from label: SupplementLabel) {
        if form == nil, let named = label.form, let pill = label.pill { (form, unit) = (named, pill) }
    }

    init(_ product: Versioned<MedicationProduct>, counted: CountedAmounts, decimalSeparator: String) {
        let label = product.value.label
        id = product.value.id
        revision = product.revision
        category = label.category
        name = label.name
        form = label.form
        unit = label.unit
        customUnit = label.customUnit ?? ""
        strengthText = (label.strength?.values ?? []).map(\.canonicalText).joined(separator: "/")
            .replacingOccurrences(of: ".", with: decimalSeparator)
        strengthUnit = label.strength?.unit ?? ""
        panel = label.panel
        directions = product.value.directions ?? ""
        tracksStock = product.value.stock != nil
        refillThreshold = product.value.stock?.refillThreshold
        isArchived = product.value.isArchived
        healthLink = product.value.healthLink
        stored = label
        self.counted = counted
    }

    var isNew: Bool { revision == nil }

    var strength: ProductStrength? {
        guard let values = ProductStrength.values(in: strengthText, unit: strengthUnit), let first = values.first else { return nil }
        return ProductStrength(first, others: Array(values.dropFirst()), strengthUnit.trimmed)
    }

    var label: ProductLabel {
        ProductLabel(
            category: category, name: name.trimmed, strength: strength, form: form ?? .other, unit: unit,
            customUnit: unit == .other && !customUnit.trimmed.isEmpty ? customUnit.trimmed : nil, panel: panel
        )
    }

    var product: MedicationProduct {
        MedicationProduct(
            id: id, label: label, directions: directions.trimmed.isEmpty ? nil : directions.trimmed, isArchived: isArchived,
            stock: tracksStock ? StockTracking(refillThreshold: refillThreshold) : nil, healthLink: healthLink
        )
    }

    /// Amounts whose unit is about to change although nobody typed them again.
    var amountsInAnotherUnit: (planned: [Rational], left: Rational?, serving: Rational?)? {
        guard let stored, stored.unit != unit || stored.customUnit != label.customUnit else { return nil }
        let left = tracksStock ? counted.left : nil, serving = panel?.servingUnits == stored.panel?.servingUnits ? panel?.servingUnits : nil
        return counted.planned.isEmpty && left == nil && serving == nil ? nil : (counted.planned, left, serving)
    }

    /// Turns the changes into a product of its own. The old one keeps its schedule, its stock and its ingredients.
    mutating func becomeNewProduct() {
        id = UUID()
        revision = nil
        if panel == stored?.panel { panel = nil }
        // Corrected lines go along, but not a serving that was counted in the old unit.
        if panel?.servingUnits == stored?.panel?.servingUnits { panel?.servingUnits = 0 }
        (inPackage, refillThreshold, healthLink) = (nil, nil, nil)
        isArchived = false
        (stored, counted) = (nil, CountedAmounts())
    }

    /// Product and the first count of its package in one operation, so that undo takes back both.
    func transaction(_ editor: MedicationEditor) throws -> DiaryTransaction {
        var transaction = try editor.save(product, expecting: revision)
        if isNew, tracksStock, let inPackage {
            try transaction.create(StockEntry(productID: id, change: .count, units: inPackage, instant: editor.clock.now))
        }
        return transaction
    }

    /// The unit people count in for this form. A choice made by hand stays.
    static func usualUnit(for form: DosageForm) -> DoseUnit {
        switch form {
        case .liquid: .milliliter
        case .drops: .drop
        case .powder: .scoop
        // Tablets, softgels and the like are counted by the piece, under the same name.
        default: DoseUnit(rawValue: form.rawValue) ?? .other
        }
    }
}

private struct ProductForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The stored product, and whether it is new.
    let onSaved: (MedicationProduct, Bool) -> Void
    @State private var draft: ProductDraft
    @State private var failure: String?
    @State private var isAskingAboutUnit = false
    /// The changes became a product next to the one that was opened.
    @State private var isSeparate = false
    @State private var isShowingPanel = false
    /// The ingredients on screen come from a photo.
    @State private var isScanned = false
    @State private var missingPhotos = 0
    /// Read from a photo while there are ingredients already. The person decides what becomes of both.
    @State private var read: IngredientPanel?
    /// Names of the products that are here already. `nil` until they are read.
    @State private var known: Set<String>?
    @FocusState private var nameIsFocused: Bool
    @FocusState private var strengthIsFocused: Bool

    init(draft: ProductDraft, onSaved: @escaping (MedicationProduct, Bool) -> Void) {
        self.onSaved = onSaved
        _draft = State(initialValue: draft)
    }

    /// The first thing that keeps this product from being saved.
    private var missing: String? {
        if draft.name.trimmed.isEmpty { return tr("pills.problem.name") }
        if draft.form == nil { return tr("dose.form.problem") }
        if draft.isNew, draft.unit == .other, draft.customUnit.trimmed.isEmpty { return tr("dose.customUnit.problem") }
        if draft.strength == nil, !draft.strengthText.trimmed.isEmpty { return tr("dose.strength.problem") }
        // "500" alone could be milligrams or micrograms, so nobody guesses.
        if draft.strength != nil, draft.strengthUnit.trimmed.isEmpty { return tr("pills.problem.strengthUnit") }
        return draft.product.problems.first.map { PillMessage.text(for: $0) }
    }

    var body: some View {
        LabelList {
            if isSeparate { Notice(.info, tr("stock.unit.separate")).accessibilityIdentifier("product.separate") }
            packageSection
            panelSection
            Section {
                WordsField(title: tr("pills.directionsField"), text: $draft.directions, isWide: true, id: "product.directions")
            } header: {
                ListTitle(tr("pills.directions"))
            } footer: {
                ListNote(tr("pills.directionsHint"))
            }
            stockSection
            // Next to the button it would cover the field that is being typed in.
            if let missing, typeSize.isAccessibilitySize {
                Section {
                    Notice(.info, missing).padding(.vertical, Space.m).listRowSeparator(.hidden).accessibilityIdentifier("product.missing")
                }
            }
        }
        .navigationTitle(tr(draft.isNew ? "pills.new" : "pills.edit"))
        .bottomAction {
            VStack(alignment: .leading, spacing: Space.s) {
                // The form is longer than the screen, so what is missing is said next to the button.
                if let missing, !typeSize.isAccessibilitySize { FootNote(missing).accessibilityIdentifier("product.missing") }
                if let failure { Notice(.problem, failure).accessibilityIdentifier("product.failure") }
                TaskButton(tr(draft.isNew ? "pills.saveNew" : "pills.saveProduct")) {
                    if draft.amountsInAnotherUnit == nil { await save() } else { isAskingAboutUnit = true }
                }
                .disabled(missing != nil)
                .accessibilityHint(missing ?? "")
                .accessibilityIdentifier("product.save")
            }
        }
        .onAppear { nameIsFocused = draft.name.isEmpty }
        .onChange(of: strengthIsFocused) { _, focused in
            // Like every other number: the next digit replaces the old one.
            guard focused else { return }
            Task { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
        }
        .onChange(of: draft.form) { old, new in
            guard let new, old.map({ draft.unit == ProductDraft.usualUnit(for: $0) }) ?? true else { return }
            draft.unit = ProductDraft.usualUnit(for: new)
        }
        .task {
            guard draft.isNew, known == nil else { return }
            let names = try? await app.load { try $0.fetch(MedicationProduct.self).map(\.value.label.name) }
            known = Set((names ?? []).map(TextNormalizer.normalize))
        }
        .navigationDestination(isPresented: $isShowingPanel) {
            PanelEditor(label: draft.label, panel: $draft.panel, isScanned: isScanned, missingPhotos: isScanned ? missingPhotos : 0)
        }
        .confirmationDialog(tr("stock.unit.question"), isPresented: $isAskingAboutUnit, titleVisibility: .visible) {
            Button(tr("stock.unit.keep")) { Task { await save() } }
            Button(tr("stock.unit.new")) {
                draft.becomeNewProduct()
                isSeparate = true
            }
        } message: {
            Text(amountsInNewUnit)
        }
    }

    /// "Розклад: 1 крапля. Лишилося: 50 крапель."
    private var amountsInNewUnit: String {
        guard let amounts = draft.amountsInAnotherUnit else { return "" }
        let label = draft.label
        let planned = amounts.planned.isEmpty ? nil : amounts.planned.map { app.display.units($0, of: label) }.joined(separator: ", ")
        return [
            planned.map { tr("stock.unit.planned", $0) }, amounts.left.map { tr("stock.unit.left", app.display.units($0, of: label)) },
            amounts.serving.map { tr("stock.unit.serving", app.display.units($0, of: label)) },
        ].compactMap(\.self).joined(separator: "\n")
    }

    private var packageSection: some View {
        Section {
            TextField(tr("pills.name"), text: $draft.name, prompt: Text(tr("pills.name")).foregroundStyle(.inkSoft))
                .font(.title3.weight(.semibold))
                .focused($nameIsFocused)
                .accessibilityIdentifier("product.name")
                .filledWords()
                .padding(.vertical, Space.s)
            if draft.isNew, draft.name.trimmed.isEmpty, !starters.isEmpty { starterNames }
            ChoiceRow(
                options: ProductLabel.Category.allCases, selection: $draft.category,
                title: { tr("pills.category.\($0.rawValue)") }, id: { "product.category.\($0.rawValue)" }
            )
            .padding(.vertical, Space.s)
            Picker(tr("pills.form"), selection: $draft.form) {
                if draft.form == nil { Text(tr("panel.nutrient.choose")).tag(DosageForm?.none) }
                ForEach(DosageForm.allCases, id: \.self) { Text(tr("pills.form.\($0.rawValue)").capitalizedFirst).tag(DosageForm?.some($0)) }
            }
            .accessibilityIdentifier("product.form")
            // The form decides what is counted, so there is nothing to ask before it is chosen.
            if draft.form != nil {
                Picker(tr("pills.unit"), selection: $draft.unit) {
                    ForEach(DoseUnit.allCases, id: \.self) { Text(tr("dose.unit.\($0.rawValue)").capitalizedFirst).tag($0) }
                }
                .accessibilityIdentifier("product.unit")
                if draft.unit == .other {
                    WordsField(title: tr("pills.customUnit"), text: $draft.customUnit, id: "product.customUnit")
                }
            }
            FieldRow(tr("pills.strength")) {
                HStack(spacing: Space.s) {
                    TextField(
                        tr("pills.strength"), text: $draft.strengthText, prompt: Text(verbatim: Display.unknown).foregroundStyle(.inkSoft)
                    )
                        .keyboardType(.numbersAndPunctuation)
                        .focused($strengthIsFocused)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .accessibilityIdentifier("product.strength")
                        .filledNumber()
                    // A question and not a value: whoever reads "500 mg" here would not see why saving is refused.
                    TextField(
                        tr("pills.strengthUnit"), text: $draft.strengthUnit,
                        prompt: Text(tr("pills.strengthUnitPrompt")).fontWeight(.regular).foregroundStyle(.inkSoft)
                    )
                        .multilineTextAlignment(.leading)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("product.strengthUnit")
                        .filledNumber()
                }
            }
        } header: {
            ListTitle(tr("pills.package"))
        } footer: {
            ListNote(tr("pills.strengthHint"))
        }
    }

    // MARK: Names to start with

    /// The three that most people have at home, without the ones that are here already.
    private var starters: [String] {
        guard let known else { return [] }
        return ["multivitamin", "omega3", "magnesium"].map { tr("pills.starter.\($0)") }.filter { !known.contains(TextNormalizer.normalize($0)) }
    }

    private var starterNames: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            FlowLayout(spacing: Space.s) {
                ForEach(starters, id: \.self) { name in
                    Button(name) { (draft.name, draft.category, nameIsFocused) = (name, .supplement, false) }
                        .compactActionStyle()
                        .accessibilityIdentifier("product.starter")
                }
            }
            FootNote(tr("pills.startersHint"))
        }
        .padding(.vertical, Space.s)
    }

    /// Only supplements can be photographed. What a medicine contains and how much of it to take is never read from a
    /// picture.
    private var panelSection: some View {
        Section {
            Button {
                isScanned = false
                isShowingPanel = true
            } label: {
                LabelRow(name: tr("panel.title"), value: draft.panel.map { tr("panel.count", $0.lines.count) } ?? tr("panel.none"), opens: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("product.panel")
            if draft.category == .supplement { PanelScanButton(onRead: take) }
        } footer: {
            ListNote(tr(draft.category == .supplement ? "panel.hint.supplement" : "panel.hint.medication"))
        }
        .confirmationDialog(
            tr("panel.scan.replace"),
            isPresented: Binding(get: { read != nil }, set: { if !$0 { read = nil } }), titleVisibility: .visible, presenting: read
        ) { panel in
            Button(tr("panel.scan.replaceAll")) { show(panel) }
            if let completed = draft.panel?.completed(by: panel) { Button(tr("panel.scan.addNew")) { show(completed) } }
        } message: { panel in
            if let note = servingNote(panel) { Text(note) }
        }
    }

    /// Amounts for one capsule and for two must not end up in one list.
    private func servingNote(_ read: IngredientPanel) -> String? {
        guard let here = draft.panel?.servingUnits, here.isPositive, here != read.servingUnits else { return nil }
        func units(_ units: Rational) -> String { app.display.units(units, of: draft.label) }
        return read.servingUnits.isPositive
            ? tr("panel.scan.otherServing", units(read.servingUnits), units(here)) : tr("panel.scan.noServing", units(here))
    }

    /// Opens what was read for checking. Lines that are there already are not replaced without a question.
    private func take(_ label: SupplementLabel, _ missingPhotos: Int) {
        self.missingPhotos = missingPhotos
        draft.takeForm(from: label)
        let panel = label.ingredients(countedIn: draft.unit)
        if draft.panel?.lines.isEmpty == false { read = panel } else { show(panel) }
    }

    private func show(_ panel: IngredientPanel) {
        draft.panel = panel
        isScanned = true
        isShowingPanel = true
    }

    private var stockSection: some View {
        Section {
            Toggle(tr("stock.track"), isOn: $draft.tracksStock.animation()).accessibilityIdentifier("product.tracksStock")
            if draft.tracksStock {
                if draft.isNew {
                    UnitsRow(title: tr("stock.inPackage"), label: draft.label, units: $draft.inPackage)
                        .accessibilityIdentifier("product.inPackage")
                }
                UnitsRow(title: tr("stock.threshold"), label: draft.label, units: $draft.refillThreshold)
                    .accessibilityIdentifier("product.threshold")
            }
        } header: {
            ListTitle(tr("stock.title"))
        } footer: {
            ListNote(tr("stock.hint"))
        }
    }

    private func save() async {
        failure = nil
        let draft = draft, clock = app.clock, zone = app.reminders.deviceZone
        do {
            try await app.update { try draft.transaction(MedicationEditor(reader: $0, clock: clock, deviceZone: zone)) }
            onSaved(draft.product, draft.isNew)
        } catch MedicationError.nothingToChange {
            onSaved(draft.product, draft.isNew)
        } catch {
            failure = PillMessage.text(for: error)
        }
    }
}

/// A number of units of a product on the right, empty until it is typed.
struct UnitsRow: View {
    @Environment(AppModel.self) private var app
    let title: String
    let label: ProductLabel
    @Binding var units: Rational?

    var body: some View { AmountRow(title: title, unit: app.display.unitWord(for: units, of: label), value: $units) }
}
