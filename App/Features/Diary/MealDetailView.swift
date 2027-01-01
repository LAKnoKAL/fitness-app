import SwiftUI
import TrackerDomain

/// One entry: what it was made of, where the numbers came from, and everything you can do with it.
struct MealDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    let mealID: UUID
    @State private var state = LoadState<Content>.loading
    @State private var failure: String?
    @State private var isConfirmingDelete = false
    @State private var sheet: DetailSheet?

    struct Content: Sendable {
        let meal: Versioned<MealEntry>
        let versions: Int
    }

    private enum DetailSheet: Identifiable {
        case move(Versioned<MealEntry>), split(Versioned<MealEntry>), recipe(MealEntry)
        var id: String {
            switch self {
            case .move: "move"
            case .split: "split"
            case .recipe: "recipe"
            }
        }
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { content in
            let meal = content.meal.value
            LabelPage {
                if content.meal.isDeleted || meal.state == .voided { Notice(.info, tr("meal.deleted")) }
                MealTotal(meal: meal)
                if let failure { Notice(.problem, failure) }
                if meal.state == .planned { planActions }
                ForEach(meal.components) { component in
                    ComponentSection(
                        component: component, mealID: meal.id, isOnly: meal.components.count == 1, isEditable: isEditable(content)
                    )
                }
                if let note = meal.note, !note.isEmpty {
                    LabelSection(tr("meal.note")) { Text(note) }
                }
                VStack(spacing: 0) {
                    Rule()
                    Button { app.router.push(.mealHistory(meal.id)) } label: {
                        LabelRow(name: tr("meal.history"), value: tr("meal.versionCount", content.versions), opens: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("meal.history")
                    Rule()
                }
            }
            .toolbar { if isEditable(content) { toolbar(content.meal) } }
        }
        .navigationTitle(tr("meal.title"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .move(let meal): MoveMealSheet(meal: meal)
            case .split(let meal): SplitMealSheet(meal: meal)
            case .recipe(let meal): SaveRecipeSheet(meal: meal)
            }
        }
        .confirmationDialog(tr("meal.deleteQuestion"), isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button(tr("meal.delete"), role: .destructive) { Task { await change(to: .voided) } }
        } message: {
            Text(tr("meal.deleteHint"))
        }
        .reloads(for: mealID, in: app, load)
    }

    private func isEditable(_ content: Content) -> Bool { !content.meal.isDeleted && content.meal.value.state != .voided }

    @ToolbarContentBuilder private func toolbar(_ meal: Versioned<MealEntry>) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(tr("meal.change")) { app.router.present(.editMeal(mealID)) }.accessibilityIdentifier("meal.change")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu(tr("diary.more")) {
                // A meal that was left out without a plan holds nothing to eat again or to divide.
                let hasFood = !meal.value.components.isEmpty
                if hasFood {
                    Button(tr("meal.repeat"), systemImage: "arrow.counterclockwise") { app.router.present(.add(.copyMeal(mealID))) }
                }
                Button(tr("meal.move"), systemImage: "calendar") { sheet = .move(meal) }
                if hasFood, meal.value.components.allSatisfy({ $0.link?.batchID == nil }) {
                    Button(tr("meal.split"), systemImage: "chart.pie") { sheet = .split(meal) }
                    Button(tr("meal.saveRecipe"), systemImage: "book.closed") { sheet = .recipe(meal.value) }
                }
                if meal.value.state == .planned {
                    Button(tr("meal.skip"), systemImage: "forward") { Task { await change(to: .skipped) } }
                }
                Divider()
                Button(tr("meal.delete"), systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
            }
            .accessibilityIdentifier("meal.more")
        }
    }

    private var planActions: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(tr("meal.plannedHint")).foregroundStyle(.inkSoft)
            // Side by side the words would break at the largest text.
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.s)) : AnyLayout(HStackLayout(spacing: Space.s))
            layout {
                Button(tr("meal.confirmPlan")) {
                    Task { await run { try $0.confirmPlan(mealID: mealID) } }
                }
                .primaryActionStyle()
                .accessibilityIdentifier("plan.confirm")
                Button(tr("meal.skip")) { Task { await change(to: .skipped) } }.secondaryActionStyle()
            }
        }
    }

    private func change(to next: MealState) async {
        let id = mealID
        await run { try $0.setState(mealID: id, to: next) }
        if next == .voided, failure == nil { dismiss() }
    }

    private func run(_ plan: @escaping @Sendable (DiaryEditor) throws -> ChangePreview) async {
        do {
            try await app.perform(plan)
            failure = nil
        } catch {
            failure = UserMessage.text(for: error)
        }
    }

    private func load() async {
        let id = mealID
        do {
            state = .loaded(try await app.load { store in
                guard let meal = try store.findIncludingDeleted(MealEntry.self, id) else {
                    throw StoreError.notFound(RecordKey(.meal, id))
                }
                return Content(meal: meal, versions: try store.history(of: MealEntry.self, id).count)
            })
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}

/// The label of the meal: its name, its energy, its macros.
private struct MealTotal: View {
    @Environment(AppModel.self) private var app
    let meal: MealEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Display.name(of: meal)).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text(when).foregroundStyle(.inkSoft).padding(.top, Space.xs)
            if let energy = meal.totals[.energy].knownValue {
                HeroNumber(
                    text: (meal.totals[.energy].coverage == .partial ? "≥\u{00A0}" : "") + app.display.energy(energy, unit: false),
                    unit: app.display.energyUnit
                )
                .accessibilityIdentifier("meal.total.energy")
            }
            Rule(weight: .heavy).padding(.top, meal.totals[.energy].knownValue == nil ? Space.m : 0)
            ForEach(NutrientID.macros, id: \.self) { id in
                if id != NutrientID.macros.first { Rule() }
                LabelRow(name: app.display.name(id), value: app.display.total(id, meal.totals[id]))
                    .accessibilityIdentifier("meal.total.\(id.rawValue)")
            }
            if meal.totals[.energy].unknownCount > 0 { Notice(.caution, tr("meal.partialTotal")) }
            if !others.isEmpty {
                Rule()
                DisclosureGroup(tr("label.allValues")) {
                    ForEach(others, id: \.self) { id in
                        Rule()
                        LabelRow(name: app.display.name(id), value: app.display.total(id, meal.totals[id]))
                            .accessibilityIdentifier("meal.total.\(id.rawValue)")
                    }
                }
                .labelDisclosure()
                .accessibilityIdentifier("meal.allValues")
            }
        }
    }

    /// Sugars, fibre, salt, vitamins: whatever at least one food states.
    private var others: [NutrientID] {
        NutrientID.allKnown.filter { $0 != .energy && !NutrientID.macros.contains($0) && meal.totals[$0].knownValue != nil }
    }

    /// "Сьогодні, обід", with the state when it is not simply eaten.
    private var when: String {
        let day = app.calendar.localDate(of: meal.instant)
        var parts = [app.display.dayTitle(day, today: app.today), tr("meal.\(meal.slot.rawValue)").lowercased()]
        if meal.state != .consumed { parts.append(tr("meal.state.\(meal.state.rawValue)").lowercased()) }
        return parts.joined(separator: ", ")
    }
}

/// One food of the meal with its amount and where the numbers come from.
private struct ComponentSection: View {
    @Environment(AppModel.self) private var app
    let component: MealComponent
    let mealID: UUID
    /// The meal's own label already names the only food and its numbers.
    let isOnly: Bool
    let isEditable: Bool
    @State private var isEditing = false
    @State private var showsSources = false
    @State private var failure: String?

    var body: some View {
        LabelSection(
            isOnly ? tr("entry.amount") : component.food.name,
            value: isOnly ? app.display.portion(component) : app.display.energy(of: component)
        ) {
            if !isOnly {
                Text(app.display.portion(component)).fontWeight(.semibold)
                if let contribution = component.contribution { MacroLine(vector: contribution).padding(.top, Space.xs) }
            }
            if isEditable {
                FlowLayout(spacing: Space.s) {
                    Button(tr("entry.changeAmount")) { isEditing = true }
                        .accessibilityHint(tr("entry.editAmountHint"))
                        .accessibilityIdentifier("component.amount")
                    if !isOnly {
                        Button(tr("meal.removeItem")) { Task { await remove() } }.accessibilityIdentifier("component.remove")
                    }
                }
                .compactActionStyle()
                .padding(.top, Space.s)
            }
            if let failure { Notice(.problem, failure).padding(.top, Space.s) }
            DisclosureGroup(tr("meal.howKnown"), isExpanded: $showsSources) { sources }
                .padding(.top, Space.m)
        }
        .sheet(isPresented: $isEditing) {
            QuantityChangeSheet(mealID: mealID, component: component)
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            fact(tr("food.source"), SourceText.full(component.food, display: app.display).joined(separator: ", "))
            fact(tr("meal.amountFrom"), tr("evidence.\(component.portion.evidence.source.rawValue)"))
            if let note = component.portion.evidence.note { fact(tr("meal.note"), note) }
            ForEach(component.portion.deductions, id: \.self) { deduction in
                fact(tr("deduction.\(deduction.reason.rawValue)"), "−" + app.display.quantity(deduction.quantity))
            }
            if let range = component.contributionRange, let low = range.low[.energy], let high = range.high[.energy] {
                fact(tr("meal.plausible"), app.display.energy(low.value, unit: false) + "–" + app.display.energy(high.value))
            }
            if !component.assumptions.isEmpty {
                fact(tr("meal.assumption"), component.assumptions.map(app.display.assumption).joined(separator: ", "))
            }
            if let steps = component.portion.resolved?.steps, !steps.isEmpty {
                ConversionSteps(portion: component.portion, basis: component.food.basis.unit)
            }
            if let batchID = component.link?.batchID {
                Button(tr("meal.openBatch")) { app.router.push(.batch(batchID)) }
                    .compactActionStyle()
                    .accessibilityIdentifier("component.batch")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Space.s)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.footnote).foregroundStyle(.inkSoft)
            Text(value).font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }

    private func remove() async {
        let mealID = mealID, componentID = component.id
        do {
            try await app.perform { try $0.removeComponent(mealID: mealID, componentID: componentID) }
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}

struct MacroLine: View {
    @Environment(AppModel.self) private var app
    let vector: NutrientVector

    var body: some View {
        // A number never starts a line without its name.
        Text(NutrientID.macros.map { app.display.name($0).lowercased() + "\u{00A0}" + app.display.nutrient($0, vector[$0]?.value) }
            .joined(separator: ", ").capitalizedFirst)
            .font(.footnote).foregroundStyle(.inkSoft).monospacedDigit()
    }
}

/// Changes one amount and shows what it does to the day before saving.
struct QuantityChangeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let mealID: UUID
    let component: MealComponent
    @State private var changed: MealComponent?

    var body: some View {
        NavigationStack {
            QuantityForm(component: component, doneTitle: tr("common.next")) { changed = $0 }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                }
                .navigationDestination(item: $changed) { component in
                    ChangeReview(plan: { [mealID] editor in
                        try editor.replaceComponent(mealID: mealID, with: component).remembering(reader: editor.reader)
                    }) { dismiss() }
                }
        }
    }
}

/// Generic "before → after" step. Applying uses exactly what was shown.
struct ChangeReview: View {
    @Environment(AppModel.self) private var app
    let plan: @Sendable (DiaryEditor) throws -> ChangePreview
    var saveTitle: String?
    let onSaved: () -> Void
    @State private var preview: ChangePreview?
    @State private var problem: String?
    @State private var isSaving = false

    var body: some View {
        LabelList {
            if let preview {
                ListSection(tr("entry.changes"), note: preview.products.isEmpty ? nil : tr("entry.remembered")) {
                    ForEach(Array(preview.meals.enumerated()), id: \.offset) { _, change in MealChangeRow(change: change) }
                }
            }
            ImpactSection(preview: preview, problem: problem)
        }
        .navigationTitle(tr("entry.review"))
        .navigationBarTitleDisplayMode(.inline)
        .bottomAction {
            Button(saveTitle ?? tr("entry.saveChanges")) { Task { await save() } }
                .disabled(preview == nil || isSaving)
                .accessibilityIdentifier("review.save")
        }
        .task {
            do { preview = try await app.preview(plan) } catch { problem = UserMessage.text(for: error) }
        }
    }

    private func save() async {
        guard let preview, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await app.apply(preview.transaction)
            onSaved()
        } catch {
            problem = UserMessage.text(for: error)
        }
    }
}

struct MealChangeRow: View {
    @Environment(AppModel.self) private var app
    let change: MealChange

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text((change.after ?? change.before).map(Display.name) ?? "").fontWeight(.semibold)
            if let after = change.after {
                // A state that changes has a row of its own below.
                let keepsState = change.before.map { $0.state == after.state } ?? true
                Text(app.display.dayTitle(app.calendar.localDate(of: after.instant), today: app.today)
                    + (keepsState ? ", " + tr("meal.state.\(after.state.rawValue)").lowercased() : ""))
                    .font(.footnote).foregroundStyle(.inkSoft).padding(.top, Space.xs)
            }
            MealDiffRows(rows: MealDiff.rows(from: change.before, to: change.after, display: app.display))
        }
        .padding(.vertical, Space.m)
        .accessibilityElement(children: .combine)
    }
}

struct MealDiffRows: View {
    let rows: [MealDiff.Row]

    var body: some View {
        ForEach(rows, id: \.self) { row in
            Rule()
            LabelRow(name: row.name, value: row.value, detail: row.detail, valueDetail: row.earlier.map { tr("diff.was", $0) })
        }
    }
}

/// Human-readable differences between two versions of an entry.
enum MealDiff {
    struct Row: Hashable {
        let name: String
        let value: String
        var detail: String?
        /// What the value was before, when it changed.
        var earlier: String?
    }

    static func rows(from before: MealEntry?, to after: MealEntry?, display: Display) -> [Row] {
        func energy(_ component: MealComponent) -> String { display.energy(component.contribution?[.energy]?.value) }
        let old = Dictionary((before?.components ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let new = after?.components ?? []
        var rows: [Row] = []
        for component in new {
            let amount = display.portion(component)
            guard let previous = old[component.id] else {
                rows.append(Row(name: component.food.name, value: energy(component), detail: tr("diff.added", amount)))
                continue
            }
            guard previous != component else { continue }
            let earlier = display.portion(previous)
            rows.append(Row(
                name: component.food.name, value: energy(component), detail: earlier == amount ? amount : earlier + " → " + amount,
                earlier: energy(previous) == energy(component) ? nil : energy(previous)
            ))
        }
        let kept = Set(new.map(\.id))
        for component in before?.components ?? [] where !kept.contains(component.id) {
            rows.append(Row(
                name: component.food.name, value: "−" + energy(component), detail: tr("diff.removed", display.portion(component))
            ))
        }
        if let before, let after {
            let (earlier, now) = (moment(before, display), moment(after, display))
            if earlier != now { rows.append(Row(name: tr("diff.when"), value: now, earlier: earlier)) }
            if before.state != after.state {
                rows.append(Row(
                    name: tr("diff.state"), value: tr("meal.state.\(after.state.rawValue)"),
                    earlier: tr("meal.state.\(before.state.rawValue)").lowercased()
                ))
            }
        }
        return rows
    }

    private static func moment(_ meal: MealEntry, _ display: Display) -> String {
        let day = display.preferences.calendar.localDate(of: meal.instant)
        return display.dayText(day) + ", " + tr("meal.\(meal.slot.rawValue)").lowercased()
    }
}

/// Every saved version, newest first.
struct MealHistoryView: View {
    @Environment(AppModel.self) private var app
    let mealID: UUID
    @State private var state = LoadState<[Version]>.loading
    @State private var restoring: Version?

    struct Version: Sendable, Identifiable {
        let meal: Versioned<MealEntry>
        let previous: MealEntry?
        let action: OperationAction?
        var id: Int { meal.revision }
    }

    var body: some View {
        LoadView(state: state, retry: { Task { await load() } }) { versions in
            LabelList {
                ForEach(versions) { version in
                    VStack(alignment: .leading, spacing: 0) {
                        LabelRow(
                            name: version.action.map { tr("operation.\($0.rawValue)") } ?? tr("meal.version"),
                            value: version.meal.isDeleted ? "" : app.display.total(.energy, version.meal.value.totals[.energy]),
                            detail: app.display.dayText(app.calendar.localDate(of: version.meal.updatedAt)) + ", "
                                + app.display.time(version.meal.updatedAt),
                            isStrong: true
                        )
                        if version.meal.isDeleted {
                            Text(tr("meal.deleted")).foregroundStyle(.inkSoft).padding(.bottom, Space.m)
                        } else {
                            MealDiffRows(rows: MealDiff.rows(from: version.previous, to: version.meal.value, display: app.display))
                        }
                        if version.id != versions.first?.id, !version.meal.isDeleted, isThere(versions.first) {
                            Button(tr("meal.restoreVersion")) { restoring = version }.rowActionStyle()
                        }
                    }
                    .accessibilityIdentifier("history.row")
                }
            }
        }
        .navigationTitle(tr("meal.history"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $restoring) { version in
            NavigationStack {
                ChangeReview(plan: { [meal = version.meal.value, mealID] editor in
                    guard let current = try editor.reader.find(MealEntry.self, mealID) else {
                        throw StoreError.notFound(RecordKey(.meal, mealID))
                    }
                    return try editor.replace(meal, expecting: current.revision)
                }, saveTitle: tr("meal.restoreVersion")) { restoring = nil }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { restoring = nil } }
                }
            }
        }
        .reloads(for: mealID, in: app, load)
    }

    /// A deleted entry comes back by undo and not as an older version.
    private func isThere(_ newest: Version?) -> Bool {
        newest.map { !$0.meal.isDeleted && $0.meal.value.state != .voided } ?? false
    }

    private func load() async {
        let id = mealID
        do {
            state = .loaded(try await app.load { store in
                let items = try store.history(of: MealEntry.self, id)
                return items.enumerated().map { index, item in
                    Version(
                        meal: item.record,
                        previous: index > 0 && !items[index - 1].record.isDeleted ? items[index - 1].record.value : nil,
                        action: item.operation?.action
                    )
                }.reversed()
            })
        } catch {
            state = .failed(UserMessage.text(for: error))
        }
    }
}
