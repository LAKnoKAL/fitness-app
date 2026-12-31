import SwiftUI
import TrackerDomain

/// A proposed entry inside the thread: every food with its amount and source, what it does to the day, one button.
struct MealReviewBlock: View {
    @Environment(AppModel.self) private var app
    let review: MealReview
    let onSaved: () -> Void
    @State private var editing: MealComponent?
    @State private var replacing: MealComponent?
    /// A pack somebody else read, whose values are being compared.
    @State private var checking: MealComponent?
    @State private var showsDetails = false

    private var composer: MealComposer { review.composer }

    var body: some View {
        if review.isSaved {
            Text(review.summary(display: app.display)).fontWeight(.semibold)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                heading
                Rule(weight: .heavy)
                ForEach(composer.meal.components) { component in
                    if component.id != composer.meal.components.first?.id { Rule() }
                    row(component)
                    if review.newProducts.contains(component.id) { values(component) }
                }
                Rule()
                if !review.newProducts.isEmpty { LibraryChoice(review: review, keeps: keepsProducts).padding(.vertical, Space.s) }
                ForEach(composer.preview?.days ?? []) { ImpactRow(impact: $0) }
                if let problem = composer.problem { Notice(.problem, problem).padding(.bottom, Space.m) }
                if composer.hasUnresolvedAmounts { FootNote(tr("entry.unresolvedHint")).padding(.bottom, Space.m) }
                Button(composer.savesAsPlan ? tr("entry.savePlan") : tr("entry.log")) { Task { await save() } }
                    .primaryActionStyle()
                    .disabled(composer.meal.components.isEmpty || composer.isSaving)
                    .accessibilityIdentifier("assistant.save")
                Button(tr("assistant.details")) { showsDetails = true }
                    .secondaryActionStyle()
                    .padding(.top, Space.s)
                    .accessibilityIdentifier("assistant.details")
            }
            .task(id: composer.subject) { await composer.refreshPreview(in: app) }
            .sheet(item: $editing) { component in
                QuantitySheet(
                    component: component, onReplace: { replacing = component },
                    onRemove: composer.meal.components.count > 1 ? { composer.remove(component.id) } : nil
                ) { composer.update($0) }
                    .labelStyles()
            }
            .sheet(item: $replacing) { component in
                ReplacementSheet(component: component, alternatives: review.items[component.id]?.alternatives ?? []) {
                    composer.update($0)
                }
                .labelStyles()
            }
            .sheet(item: $checking) { component in
                FoodValuesSheet(draft: FoodDraftForm(component.food)) { edited in
                    guard let food = edited.snapshot(fallbackName: component.food.name) else { return }
                    var changed = component
                    changed.setFood(food)
                    composer.update(changed)
                }
                .labelStyles()
            }
            .sheet(isPresented: $showsDetails) { details }
        }
    }

    private var keepsProducts: Binding<Bool> {
        Binding(get: { !composer.keptComponents.isEmpty }, set: { composer.keptComponents = $0 ? review.newProducts : [] })
    }

    /// The pack in the hand is right, whatever a server or a stranger read from another one.
    private func values(_ component: MealComponent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let isFromVolunteers = component.food.source.kind == .openFoodFacts
            Notice(.caution, tr(isFromVolunteers ? "lookup.checkPack" : "cloud.checkPack")
                + (isFromVolunteers && component.food.source.market == nil ? " " + tr("lookup.marketUnknown") : ""))
                .accessibilityIdentifier("assistant.checkPack")
            FoodFacts(food: component.food) { checking = component }
        }
        .padding(.bottom, Space.s)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(when).font(.headline)
            if let energy = composer.meal.totals[.energy].knownValue {
                HeroNumber(
                    text: (composer.meal.totals[.energy].coverage == .partial ? "≥" : "") + app.display.energy(energy, unit: false),
                    unit: app.display.energyUnit
                )
                .accessibilityIdentifier("assistant.energy")
            }
        }
        .padding(.bottom, composer.meal.totals[.energy].knownValue == nil ? Space.s : 0)
    }

    private func row(_ component: MealComponent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ComponentRow(component: component, notes: notes(component)) { editing = component } onAnswer: { composer.update($0) }
            if isUnknown(component) {
                Button(tr("assistant.setFood")) { replacing = component }
                    .compactActionStyle()
                    .padding(.bottom, Space.m)
                    .accessibilityIdentifier("assistant.setFood")
            }
        }
    }

    private func isUnknown(_ component: MealComponent) -> Bool { component.food.nutrients.isEmpty }

    /// Whether this looks like something already logged. The row itself names what was assumed.
    private func notes(_ component: MealComponent) -> [String] {
        review.repeats.contains { $0.componentID == component.id } ? [tr("assistant.possibleRepeat")] : []
    }

    private var when: String {
        let meal = composer.meal
        return [app.display.dayTitle(app.calendar.localDate(of: meal.instant), today: app.today),
                tr("meal.\(meal.slot.rawValue)").lowercased()].joined(separator: ", ")
    }

    private var details: some View {
        NavigationStack {
            MealForm(composer: composer) {
                showsDetails = false
                finish()
            }
            .navigationTitle(tr("entry.review"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.back")) { showsDetails = false } }
            }
        }
        .labelStyles()
    }

    private func save() async {
        if await composer.save(in: app) { finish() }
    }

    private func finish() {
        review.isSaved = true
        onSaved()
    }
}

/// Another food for the same words: close matches first, then the whole library.
private struct ReplacementSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let component: MealComponent
    let alternatives: [FoodMatch]
    let onPick: (MealComponent) -> Void
    @State private var path: [FoodPickerStep] = []

    var body: some View {
        NavigationStack(path: $path) {
            FoodPickerList(path: $path, suggestions: alternatives.filter { $0.food.name != component.food.name }) { replace(with: $0) }
                .navigationTitle(component.food.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                }
                .navigationDestination(for: FoodPickerStep.self) { step in
                    FoodPickerStepView(step: step, path: $path) { picked in
                        finish(MealComponent(
                            id: component.id, food: picked.food, portion: picked.portion, link: picked.link, assumptions: picked.assumptions
                        ))
                    }
                }
        }
    }

    /// The stated amount stays; only the food changes.
    private func replace(with match: FoodMatch) {
        let isAmountKnown = component.portion.problem != .missing(.amount)
        let portion = isAmountKnown
            ? Portion(component.portion.entered, for: match.food)
            : match.usualQuantity.map { Portion($0, for: match.food) } ?? .unknown(for: match.food)
        var link: ComponentLink?
        if case .saved(let id) = match.origin { link = .food(id) }
        finish(MealComponent(id: component.id, food: match.food, portion: portion, link: link))
    }

    private func finish(_ changed: MealComponent) {
        onPick(changed)
        dismiss()
    }
}
