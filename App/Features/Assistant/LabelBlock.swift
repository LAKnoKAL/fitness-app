import SwiftUI
import TrackerDomain

/// A label as it was read, what is unclear about it, and the entry it can become.
struct LabelBlock: View {
    @Environment(AppModel.self) private var app
    @Bindable var review: LabelReview
    let onSaved: () -> Void
    let onKept: (String, UUID?) -> Void
    /// Values were checked, typed in or grouped in another way.
    let onChecked: () async -> Void
    /// Puts the values into the entry that is there already.
    let onCorrect: () -> Void
    let readAgain: (AssistantMode) -> Void
    @State private var problem: String?
    /// Goes up with every change, so that the search for an earlier entry waits for a pause in typing.
    @State private var changes = 0
    /// Names of the supplements that were stored from here.
    @State private var added: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            if review.isReadable {
                if review.canRegroup { grouping }
                ForEach(review.products) { product in
                    if let supplement = product.supplement {
                        SupplementLabelBlock(draft: supplement) { name in
                            added.append(name)
                            // Another bottle, or food in the same pictures, still waits for its own answer.
                            guard review.isSupplement, added.count == review.products.count(where: { $0.supplement != nil }) else { return }
                            onKept(added.map { tr("operation.saveProduct") + ": " + $0 }.joined(separator: "\n"), nil)
                        }
                    } else if !review.isSupplement {
                        ProductFacts(product: product) { changed() }
                    }
                }
            } else {
                EmptyNote(tr("label.noTable"), hint: tr("label.noTableHint")) {
                    FlowLayout(spacing: Space.s) {
                        Button(tr("label.byHand")) { readAgain(.log) }.accessibilityIdentifier("label.byHand")
                        Button(tr("assistant.isMenu")) { readAgain(.menu) }.accessibilityIdentifier("label.isMenu")
                    }
                    .compactActionStyle()
                }
            }
            if review.hasComposition {
                earlierEntry
                if review.isCorrection, review.correction == nil {
                    Notice(.info, tr("assistant.check.nothingToCorrect")).accessibilityIdentifier("label.nothingToCorrect")
                }
                if review.isCorrecting {
                    Button(tr("label.logAnyway")) { review.logsAnyway = true }
                        .secondaryActionStyle()
                        .accessibilityIdentifier("label.logAnyway")
                } else {
                    MealReviewBlock(review: review.entry, onSaved: onSaved)
                    LibraryChoice(review: review.entry, keeps: $review.keepsProducts)
                    Button(tr("label.keepOnly")) { Task { await keep() } }
                        .secondaryActionStyle()
                        .disabled(!review.canKeepOnly)
                        .accessibilityIdentifier("label.keepOnly")
                }
            }
            if let problem { Notice(.problem, problem) }
        }
        .task(id: changes) {
            guard changes > 0 else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { await onChecked() }
        }
    }

    private func changed() {
        review.update()
        changes += 1
    }

    private var grouping: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(tr(review.isOneProduct ? "label.askSame" : "label.askSeveral")).fontWeight(.semibold)
            FlowLayout(spacing: Space.s) {
                Button(tr("label.onePack")) { regroup(asOne: true) }
                    .buttonStyle(ChoiceButtonStyle(isChosen: review.isOneProduct && review.products[0].isGroupingConfirmed))
                    .accessibilityIdentifier("label.onePack")
                Button(tr("label.severalPacks")) { regroup(asOne: false) }
                    .buttonStyle(ChoiceButtonStyle(isChosen: !review.isOneProduct))
                    .accessibilityIdentifier("label.severalPacks")
            }
        }
    }

    private func regroup(asOne: Bool) {
        review.regroup(asOne: asOne)
        changes += 1
    }

    /// The same food may be in the diary already, with estimated values.
    @ViewBuilder private var earlierEntry: some View {
        if let entry = review.correction?.entry, let corrected = review.corrected {
            LabelSection(tr("label.already")) {
                LabelRow(
                    name: entry.component.food.name, value: app.display.energy(corrected.contribution?[.energy]?.value),
                    detail: app.display.dayTitle(app.calendar.localDate(of: entry.meal.value.instant), today: app.today) + ", "
                        + app.display.portion(corrected),
                    valueDetail: tr("diff.was", app.display.energy(entry.component.contribution?[.energy]?.value))
                )
                .accessibilityIdentifier("label.already")
                let correct = Button(tr("label.correct"), action: onCorrect).accessibilityIdentifier("label.correct")
                if review.isCorrecting { correct.primaryActionStyle() } else { correct.secondaryActionStyle() }
            }
        }
    }

    private func keep() async {
        do {
            let operationID = try await review.keep(in: app)
            onKept(tr("operation.saveFood") + ": " + review.products.map(\.name).filter { !$0.isEmpty }.joined(separator: ", "), operationID)
        } catch {
            problem = UserMessage.text(for: error)
        }
    }
}

/// Whether the pack goes into the library with the entry, and what that adds or changes there. Entries that are in the
/// diary already keep their values.
struct LibraryChoice: View {
    @Environment(AppModel.self) private var app
    let review: MealReview
    @Binding var keeps: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Toggle(tr("label.keep"), isOn: $keeps)
                .tint(Theme.switchOn)
                .accessibilityIdentifier("label.keep")
            ForEach(review.composer.preview?.products.filter(\.changesLibrary) ?? []) { change in
                FootNote(text(for: change)).accessibilityIdentifier("label.library")
            }
        }
    }

    private func text(for change: ProductChange) -> String {
        guard let before = change.before else { return tr("label.becomesNew", change.after.snapshot.name) }
        let (old, new) = (before.snapshot.nutrients[.energy]?.value, change.after.snapshot.nutrients[.energy]?.value)
        guard old != new else { return tr("label.updates", before.snapshot.name) }
        return tr("label.updatesEnergy", before.snapshot.name, app.display.energy(old), app.display.energy(new))
    }
}

/// The values of one pack, in the order of a printed label.
private struct ProductFacts: View {
    @Environment(AppModel.self) private var app
    @Bindable var product: LabelProduct
    let onChanged: () -> Void
    @State private var isEditing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rule(weight: .heavy)
            TextField(tr("food.name"), text: $product.name, prompt: Text(tr("label.namePrompt")).foregroundStyle(.inkSoft), axis: .vertical)
                .font(.title3.weight(.bold))
                .textFieldStyle(FilledFieldStyle())
                .padding(.top, Space.m)
                .onChange(of: product.name) { onChanged() }
                .accessibilityIdentifier("label.name")
            if let food = product.food {
                basisRow(food)
                if let dairy = app.display.dairyNote(food, isLabel: true) {
                    Notice(.caution, dairy).padding(.vertical, Space.s).accessibilityIdentifier("label.dairy")
                }
                if food.energyOrigin == .estimatedFromMacros {
                    Notice(.info, tr("food.energyEstimated", app.display.energy(food.nutrients[.energy]?.value))).padding(.vertical, Space.s)
                }
                ForEach(product.warnings, id: \.self) { warning in
                    Notice(.caution, WarningText.text(for: warning, display: app.display)).padding(.vertical, Space.s)
                }
            } else if product.reading.panels.isEmpty {
                Text(tr("label.noTable")).foregroundStyle(.inkSoft).padding(.bottom, Space.m)
            }
            ForEach(product.questions) { question in
                QuestionRow(question: question, product: product) {
                    onChanged()
                }
                .padding(.vertical, Space.m)
            }
            if let food = product.food { FoodFacts(food: food) { isEditing = true } }
        }
        .sheet(isPresented: $isEditing) {
            if let form = product.form {
                FoodValuesSheet(draft: form) {
                    product.use($0)
                    onChanged()
                }
                .labelStyles()
            }
        }
    }

    /// "Білки 5,2 г, жири 8,1 г, вуглеводи 8,3 г"
    private func macros(_ food: FoodSnapshot) -> String {
        NutrientID.macros.map { app.display.name($0).lowercased() + " " + app.display.amount($0, food.nutrients[$0]) }
            .joined(separator: ", ").capitalizedFirst
    }

    /// Only columns whose basis is printed can be chosen. They are never mixed.
    @ViewBuilder private func basisRow(_ food: FoodSnapshot) -> some View {
        let text = tr("label.per", app.display.measure(food.basis.amount, food.basis.unit))
        let energy = app.display.amount(.energy, food.nutrients[.energy])
        if product.panels.count > 1 {
            Menu {
                ForEach(Array(product.panels.enumerated()), id: \.offset) { _, panel in
                    Button(title(of: panel)) {
                        product.choose(panel)
                        onChanged()
                    }
                }
            } label: {
                LabelRow(name: product.panel.map(title) ?? text, value: energy, detail: macros(food), valueDetail: tr("label.otherColumn"), opens: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("label.column")
        } else {
            LabelRow(name: text, value: energy, detail: macros(food))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("label.summary")
        }
    }

    private func title(of panel: NutritionPanel) -> String {
        guard let basis = panel.basis else { return "" }
        let per = tr("label.per", app.display.measure(basis.amount, basis.unit))
        return panel.state == .unknown || panel.state == .asSold ? per : per + ", " + tr("state.\(panel.state.rawValue)").lowercased()
    }
}

/// One unclear value with what the picture shows. The likely reading is filled in, and nothing is used until the button.
private struct QuestionRow: View {
    @Environment(AppModel.self) private var app
    let question: LabelProduct.Question
    let product: LabelProduct
    let onAnswered: () -> Void
    @State private var value: Rational?

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Rectangle().fill(Theme.clay).frame(width: Space.xs).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s) {
                switch question {
                case .basis:
                    Text(tr("label.askBasis")).fontWeight(.semibold)
                    FlowLayout(spacing: Space.s) {
                        ForEach([Measure.per100g, .per100ml, Measure(1, .serving)], id: \.self) { basis in
                            Button(app.display.measure(basis.amount, basis.unit)) {
                                product.setBasis(basis)
                                onAnswered()
                            }
                            .buttonStyle(ChoiceButtonStyle(isChosen: false))
                        }
                    }
                case .unreadable(let field):
                    Text(title(of: field.field)).fontWeight(.semibold)
                    Text(tr("label.inPicture", field.evidence.text)).font(.footnote).foregroundStyle(.inkSoft)
                    entry(unit: field.unit, field: field.field)
                case .conflict(let conflict):
                    Text(tr("label.conflict", title(of: conflict.field))).fontWeight(.semibold)
                    FlowLayout(spacing: Space.s) {
                        ForEach(Array(conflict.claims.enumerated()), id: \.offset) { _, claim in
                            if let value = claim.value {
                                Button(app.display.number(value, places: 1, trimmingZeros: true)) { answer(value, claim.unit) }
                                    .buttonStyle(ChoiceButtonStyle(isChosen: false))
                                    .accessibilityLabel(claim.evidence.text)
                            }
                        }
                    }
                    entry(unit: conflict.claims.compactMap(\.unit).first, field: conflict.field)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if case .unreadable(let field) = question { value = field.suggestion } }
    }

    private func entry(unit: NutrientUnit?, field: LabelField) -> some View {
        FlowLayout(spacing: Space.s) {
            HStack(spacing: Space.s) {
                DecimalField(title: title(of: field), value: $value, placeholder: Display.unknown)
                    .textFieldStyle(FilledFieldStyle())
                    .frame(width: 120)
                    .accessibilityIdentifier("label.answer")
                Text(unitText(unit, field)).foregroundStyle(.inkSoft)
            }
            Button(tr("common.apply")) { answer(value, unit) }
                .compactActionStyle()
                .disabled(value == nil || value?.isNegative == true)
                .accessibilityIdentifier("label.apply")
        }
    }

    private func answer(_ value: Rational?, _ unit: NutrientUnit?) {
        product.answer(question, with: value, unit: unit)
        onAnswered()
    }

    private func title(of field: LabelField) -> String {
        switch field {
        case .nutrient(let id, _): id == .sodiumOnLabel ? tr("nutrient.sodium") : app.display.name(id)
        case .netWeight, .netVolume: tr("food.netContent")
        case .drainedWeight: tr("food.drainedWeight")
        case .pieceWeight: tr("food.pieceWeight")
        case .pieces: tr("food.pieces")
        case .servings, .servingSize: tr("food.servingSize")
        case .barcode: tr("picture.barcode")
        }
    }

    private func unitText(_ unit: NutrientUnit?, _ field: LabelField) -> String {
        switch field {
        case .nutrient(let id, _): tr("common.unit.\((unit ?? id.definition.unit).rawValue)")
        case .netVolume: tr("measure.short.ml")
        case .pieces: tr("measure.short.piece")
        default: tr("measure.short.g")
        }
    }
}
