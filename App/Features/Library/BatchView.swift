import SwiftUI
import TrackerDomain

/// A batch with everything already taken from it.
nonisolated struct BatchContent: Sendable, Identifiable {
    let batch: Versioned<Batch>
    let ledger: BatchLedger
    var id: UUID { batch.id }

    static func load(_ id: UUID, from store: StoreEngine) throws -> BatchContent? {
        guard let batch = try store.find(Batch.self, id) else { return nil }
        let meals = try store.fetch(MealEntry.self, RecordQuery(linkedTo: id)).map(\.value)
        return BatchContent(batch: batch, ledger: BatchLedger(batch: batch.value, meals: meals))
    }

    /// Batches with something left, newest first.
    static func open(in store: StoreEngine) throws -> [BatchContent] {
        try store.fetch(Batch.self)
            .sorted { $0.value.createdAt > $1.value.createdAt }
            .prefix(40)
            .compactMap { try load($0.id, from: store) }
            .filter { $0.ledger.available.isPositive }
    }
}

/// One shake, pot or opened pack: its ingredients, who had which part, and what is left.
struct BatchView: View {
    @Environment(AppModel.self) private var app
    let batchID: UUID
    @State private var state = LoadState<BatchContent>.loading
    @State private var sheet: BatchSheet?
    @State private var isDiscarding = false
    @State private var failure: String?

    private enum BatchSheet: Identifiable {
        case ingredient(MealComponent), addIngredient, yield, change(BatchChange), saveRecipe
        var id: String {
            switch self {
            case .ingredient(let component): component.id.uuidString
            case .addIngredient: "add"
            case .yield: "yield"
            case .change(let change): change.id.uuidString
            case .saveRecipe: "recipe"
            }
        }
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            let batch = content.batch.value
            LabelList {
                Section {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(content.ledger.available.isPositive
                            ? tr("batch.left", app.display.share(content.ledger.available)) : tr("batch.nothingLeft"))
                            .font(.headline)
                        HeroNumber(
                            text: app.display.total(.energy, batch.totals[.energy], share: max(content.ledger.available, 0), unit: false),
                            unit: app.display.energyUnit
                        )
                        .accessibilityIdentifier("batch.available")
                        ShareBar(ledger: content.ledger)
                    }
                    .padding(.vertical, Space.s)
                    // The bar ends the block, and a line right under it would look like a second one.
                    .listRowSeparator(.hidden)
                    if content.ledger.available < 1 {
                        LabelRow(name: tr("batch.whole"), value: app.display.total(.energy, batch.totals[.energy]))
                    }
                    if content.ledger.available.isPositive {
                        Button(tr("batch.takePortion"), systemImage: "fork.knife") {
                            app.router.present(.add(.batchPortion(batchID)))
                        }
                        .rowActionStyle()
                        .accessibilityIdentifier("batch.take")
                        Button(tr("batch.discardRest"), systemImage: "trash") { isDiscarding = true }.rowActionStyle()
                    }
                    TaskButton(tr("batch.again"), systemImage: "arrow.clockwise") { await prepareAgain(batch) }
                        .rowActionStyle()
                        .accessibilityIdentifier("batch.again")
                    if batch.recipeID == nil {
                        Button(tr("meal.saveRecipe"), systemImage: "book") { sheet = .saveRecipe }
                            .rowActionStyle()
                            .accessibilityIdentifier("batch.saveRecipe")
                    }
                    if let failure { Notice(.problem, failure) }
                }
                Section {
                    ForEach(batch.ingredients) { ingredient in
                        ComponentRow(component: ingredient) { sheet = .ingredient(ingredient) } onAnswer: { answered in
                            var changed = batch
                            changed.replaceIngredient(answered)
                            sheet = .change(BatchChange(batch: changed, revision: content.batch.revision))
                        }
                    }
                    .onDelete { offsets in
                        var changed = batch
                        changed.ingredients.remove(atOffsets: offsets)
                        sheet = .change(BatchChange(batch: changed, revision: content.batch.revision))
                    }
                    Button(tr("batch.addIngredient"), systemImage: "plus") { sheet = .addIngredient }.rowActionStyle()
                    Button { sheet = .yield } label: {
                        LabelRow(name: tr("batch.yield"), value: yieldText(batch.yield), opens: true)
                    }
                    .buttonStyle(.plain)
                } header: {
                    ListTitle(tr("recipe.ingredients"))
                } footer: {
                    ListNote(tr("batch.editHint"))
                }
                ListSection(tr("batch.portions")) {
                    if content.ledger.allocations.isEmpty { Text(tr("batch.noPortions")).foregroundStyle(.inkSoft).padding(.vertical, Space.m) }
                    ForEach(content.ledger.allocations, id: \.componentID) { allocation in
                        Button { app.router.push(.meal(allocation.mealID)) } label: {
                            LabelRow(
                                name: app.display.dayTitle(app.calendar.localDate(of: allocation.instant), today: app.today),
                                value: app.display.share(allocation.fraction), detail: tr("meal.state.\(allocation.state.rawValue)"),
                                opens: true
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(batch.name)
            .sheet(item: $sheet) { sheet in sheetContent(sheet, content) }
            .confirmationDialog(tr("batch.discardQuestion"), isPresented: $isDiscarding, titleVisibility: .visible) {
                ForEach(BatchDiscard.Reason.allCases, id: \.self) { reason in
                    Button(tr("batch.discard.\(reason.rawValue)")) { discard(content, reason) }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .reloads(for: batchID, in: app, load)
    }

    @ViewBuilder private func sheetContent(_ sheet: BatchSheet, _ content: BatchContent) -> some View {
        switch sheet {
        case .ingredient(let ingredient):
            QuantitySheet(component: ingredient) { changed in
                var batch = content.batch.value
                batch.replaceIngredient(changed)
                present(BatchChange(batch: batch, revision: content.batch.revision))
            }
        case .addIngredient:
            FoodPickerSheet { component in
                var batch = content.batch.value
                batch.ingredients.append(component)
                present(BatchChange(batch: batch, revision: content.batch.revision))
            }
        case .yield:
            YieldSheet(yield: content.batch.value.yield) { yield in
                var batch = content.batch.value
                batch.yield = yield
                present(BatchChange(batch: batch, revision: content.batch.revision))
            }
        case .change(let change):
            BatchChangeSheet(change: change)
        case .saveRecipe:
            SaveRecipeSheet(batch: content.batch.value).labelStyles()
        }
    }

    /// The editing sheet has to close before the review can open.
    private func present(_ change: BatchChange) {
        guard change.batch != state.value?.batch.value else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            sheet = .change(change)
        }
    }

    /// The same dish made once more, whole again. What was eaten of the first one stays with it.
    private func prepareAgain(_ batch: Batch) async {
        let again = Batch(
            name: batch.name, createdAt: app.clock.now, zoneID: app.zoneID,
            ingredients: batch.ingredients.map { $0.served() }, yield: batch.yield, recipeID: batch.recipeID
        )
        do {
            try await app.perform { try $0.createBatch(again.withProducts(from: $0.reader.fetch(FoodItem.self, .all).map(\.value))) }
            failure = nil
            app.router.push(.batch(again.id))
        } catch {
            failure = UserMessage.text(for: error)
        }
    }

    private func yieldText(_ yield: BatchYield) -> String {
        yield.measure.unit == .batch ? tr("batch.notWeighed") : app.display.measure(yield.measure.amount, yield.measure.unit)
    }

    private func discard(_ content: BatchContent, _ reason: BatchDiscard.Reason) {
        var batch = content.batch.value
        batch.discards.append(BatchDiscard(fraction: content.ledger.available, instant: app.clock.now, reason: reason))
        sheet = .change(BatchChange(batch: batch, revision: content.batch.revision, action: .discardBatch))
    }

    private func load() async {
        let id = batchID
        do {
            guard let content = try await app.load({ try BatchContent.load(id, from: $0) }) else {
                throw StoreError.notFound(RecordKey(.batch, id))
            }
            state = .loaded(content)
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

extension Batch {
    mutating func replaceIngredient(_ component: MealComponent) {
        guard let index = ingredients.firstIndex(where: { $0.id == component.id }) else { return }
        ingredients[index] = component
    }
}

struct BatchChange: Identifiable {
    let id = UUID()
    let batch: Batch
    let revision: Int
    var action = OperationAction.editBatch
}

/// Shows every day an edited batch affects before saving it once.
private struct BatchChangeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let change: BatchChange

    var body: some View {
        NavigationStack {
            ChangeReview(plan: { [batch = change.batch, revision = change.revision, action = change.action] editor in
                try editor.editBatch(batch, expecting: revision, action: action)
            }) { dismiss() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
            }
        }
    }
}

/// Weight or volume of the finished batch, so portions can be entered in grams.
struct YieldSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (BatchYield) -> Void
    @State private var amount: Rational?
    @State private var unit: MeasureUnit

    init(yield: BatchYield, onSave: @escaping (BatchYield) -> Void) {
        self.onSave = onSave
        _amount = State(initialValue: yield.measure.unit == .batch ? nil : yield.measure.amount)
        _unit = State(initialValue: yield.measure.unit == .batch ? .gram : yield.measure.unit)
    }

    var body: some View {
        NavigationStack {
            LabelList {
                Section {
                    FieldRow(tr("entry.amount")) {
                        HStack {
                            DecimalField(title: tr("batch.yield"), value: $amount, placeholder: Display.unknown)
                                .accessibilityIdentifier("yield.value")
                                .filledNumber()
                            Picker(tr("entry.unit"), selection: $unit) {
                                ForEach([MeasureUnit.gram, .milliliter, .piece, .serving], id: \.self) {
                                    Text(tr("measure.short.\($0.rawValue)")).tag($0)
                                }
                            }
                            .labelsHidden()
                        }
                    }
                } footer: {
                    ListNote(tr("batch.yieldHint"))
                }
            }
            .navigationTitle(tr("batch.yield"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
            }
            .bottomAction {
                Button(tr("common.done")) {
                    onSave(amount.map { BatchYield(Measure($0, unit), isMeasured: true) } ?? .undivided)
                    dismiss()
                }
                .accessibilityIdentifier("yield.done")
            }
        }
        .presentationDetents([.medium])
    }
}

/// Eaten, planned, thrown away and free parts of one whole.
private struct ShareBar: View {
    @Environment(AppModel.self) private var app
    let ledger: BatchLedger

    private var parts: [(key: String, share: Rational, tint: Color)] {
        [("eaten", ledger.consumed, Theme.ink), ("planned", ledger.planned, Theme.inkSoft),
         ("discarded", ledger.discarded, Theme.clay), ("free", max(ledger.unreserved, 0), Theme.hairline)]
    }

    private var shown: [(key: String, share: Rational, tint: Color)] { parts.filter { $0.share.isPositive } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(shown, id: \.key) { part in
                        Rectangle().fill(part.tint).frame(width: geometry.size.width * min(part.share.doubleValue, 1))
                    }
                }
            }
            .frame(height: Space.m)
            .accessibilityHidden(true)
            // One part is the whole, and the heading already says so.
            ForEach(shown.count > 1 ? shown : [], id: \.key) { part in
                HStack(spacing: Space.s) {
                    Rectangle().fill(part.tint).frame(width: Space.m, height: Space.m).accessibilityHidden(true)
                    Text(tr("batch.part.\(part.key)"))
                    Spacer(minLength: Space.s)
                    Text(app.display.share(part.share)).fontWeight(.semibold).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
