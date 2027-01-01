import SwiftUI
import TrackerDomain

/// Editable review used for every way of adding food: manual, repeated, scanned, spoken about.
/// Shows amounts, sources, open questions and the before and after of each day it touches.
struct MealForm: View {
    @Environment(AppModel.self) private var app
    @Bindable var composer: MealComposer
    /// Hands the edited entry back instead of storing it.
    var onApply: ((MealEntry) -> Void)?
    let onSaved: () -> Void
    @State private var editing: MealComponent?
    @State private var isPickingFood = false

    var body: some View {
        LabelList {
            Section {
                ForEach(composer.meal.components) { component in
                    ComponentRow(component: component, asks: component.id == composer.meal.askedFirst) {
                        editing = component
                    } onAnswer: {
                        composer.update($0)
                    }
                }
                .onDelete { offsets in
                    for id in offsets.map({ composer.meal.components[$0].id }) { composer.remove(id) }
                }
                Button(tr("entry.addFood"), systemImage: "plus") { isPickingFood = true }
                    .rowActionStyle()
                    .accessibilityIdentifier("entry.addFood")
            } header: {
                ListTitle(tr("entry.foods"))
            } footer: {
                if composer.hasUnresolvedAmounts {
                    ListNote(tr("entry.unresolvedHint"))
                } else if composer.teachesProduct {
                    ListNote(tr("entry.remembered"))
                }
            }
            when
            if onApply == nil { ImpactSection(preview: composer.preview, problem: composer.problem) }
        }
        .bottomAction {
            Button(saveTitle) { Task { await save() } }
                .disabled(composer.meal.components.isEmpty || composer.isSaving)
                .accessibilityIdentifier("entry.save")
        }
        .sheet(item: $editing) { component in
            QuantitySheet(component: component) { composer.update($0) }
        }
        .sheet(isPresented: $isPickingFood) {
            FoodPickerSheet { composer.meal.components.append($0) }
        }
        .task(id: composer.subject) { await composer.refreshPreview(in: app) }
        // Nobody has eaten tomorrow's dinner yet.
        .onAppear { if day > app.today { composer.savesAsPlan = true } }
    }

    private var when: some View {
        // The day is the one on screen. It is named only when that is not today.
        ListSection(tr("entry.meal"), value: day == app.today ? nil : app.display.dayTitle(day, today: app.today)) {
            SlotPicker(slot: Binding(get: { composer.meal.slot }, set: { composer.setSlot($0, in: app) }))
            if onApply == nil, day <= app.today {
                ChoiceRow(
                    options: [false, true], selection: Binding(get: { composer.savesAsPlan }, set: { composer.setPlan($0, in: app) }),
                    title: { tr($0 ? "entry.planned" : "entry.eaten") }, id: { "entry.status." + ($0 ? "plan" : "eaten") }
                )
                .padding(.vertical, Space.s)
            }
        }
    }

    private var day: LocalDate { app.calendar.localDate(of: composer.meal.instant) }

    private func save() async {
        if let onApply { return onApply(composer.meal) }
        if await composer.save(in: app) { onSaved() }
    }

    private var saveTitle: String {
        if onApply != nil { return tr("common.done") }
        if !composer.isNew { return tr("entry.saveChanges") }
        return composer.savesAsPlan ? tr("entry.savePlan") : tr("entry.log")
    }
}

/// Food, amount and energy, with the single most useful question when the amount cannot be resolved.
struct ComponentRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size
    let component: MealComponent
    /// Why something was filled in, in the app's words.
    var notes: [String] = []
    /// Where it was seen, in the words of the picture.
    var evidence: [String] = []
    /// With several open amounts one is asked about at a time. The others are marked as unknown and open with a tap.
    var asks = true
    let onEdit: () -> Void
    let onAnswer: (MealComponent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Button(action: onEdit) {
                SplitRow {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(component.food.name).foregroundStyle(.ink)
                        Text(SourceText.short(component.food)).font(.footnote).foregroundStyle(.inkSoft)
                    }
                    .multilineTextAlignment(.leading)
                } trailing: {
                    VStack(alignment: size.isAccessibilitySize ? .leading : .trailing, spacing: Space.xs) {
                        Text(app.display.portion(component))
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.accent)
                            .accessibilityIdentifier("component.amount")
                        Text(app.display.energy(of: component))
                            .font(.footnote).foregroundStyle(.inkSoft).monospacedDigit()
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(tr("entry.editAmountHint"))
            if let range = component.contributionRange, let low = range.low[.energy], let high = range.high[.energy] {
                Label(
                    tr("entry.range", app.display.energy(low.value, unit: false), app.display.energy(high.value)),
                    systemImage: "arrow.left.and.right"
                )
                .font(.footnote).foregroundStyle(.inkSoft)
            }
            if let dairy = app.display.dairyNote(component.food) {
                Label(dairy, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Theme.clay)
            }
            ForEach(notes + [app.display.assumptions(of: component)].compactMap(\.self), id: \.self) { note in
                Label(note, systemImage: "questionmark.circle").font(.footnote).foregroundStyle(.inkSoft)
            }
            ForEach(evidence, id: \.self) { quote in
                Label(quote, systemImage: "text.quote").font(.footnote).foregroundStyle(.inkSoft)
            }
            if asks, case .missing(let fact) = component.portion.problem {
                MissingFactQuestion(
                    food: component.food, fact: fact, entered: component.portion.entered.unit, seen: seen, onShare: onShare,
                    onDrained: component.withoutLiquid.map { changed in { onAnswer(changed) } }
                ) { answer(fact, $0) }
                    // The next question must not start with the number that answered this one.
                    .id(fact)
            }
        }
        .padding(.vertical, Space.m)
        .accessibilityElement(children: .contain)
    }

    /// "На фото приблизно 250 г, від 200 г до 320 г", while nobody said how much of it was eaten.
    private var seen: String? {
        guard let offer = component.portion.offer else { return nil }
        let amount = app.display.quantity(offer), source = component.portion.evidence.source
        guard source == .visualEstimate else { return tr("evidence.\(source.rawValue)") + ": " + amount }
        guard let low = offer.low, let high = offer.high, low < high else { return tr("entry.seenAmountOnly", amount) }
        return tr("entry.seenAmount", amount, app.display.measure(low, offer.unit), app.display.measure(high, offer.unit))
    }

    /// "Half of it" is an answer too, when the picture shows the amount or the pack says how much it holds.
    private var onShare: ((Rational) -> Void)? {
        let whole = component.portion.offer ?? EnteredQuantity(1, .package)
        guard Portion(whole, for: component.food).resolved != nil else { return nil }
        return { share in
            if let changed = component.eatingOffered(share) { return onAnswer(changed) }
            var changed = component, quantity = whole
            quantity.fraction = share
            changed.setPortion(quantity)
            onAnswer(changed)
        }
    }

    private func answer(_ fact: MissingFact, _ value: Rational) {
        var changed = component
        if fact == .amount {
            changed.setPortion(EnteredQuantity(value, component.food.basis.unit))
        } else if let food = component.food.answering(fact, with: value, entered: component.portion.entered.unit) {
            changed.setFood(food)
        }
        onAnswer(changed)
    }
}

/// One short question with a number to fill in.
struct MissingFactQuestion: View {
    @Environment(AppModel.self) private var app
    let food: FoodSnapshot
    let fact: MissingFact
    /// Unit the person used, so the answer is asked for in the same one.
    let entered: MeasureUnit
    /// What the picture shows. "All of it" is then all of that, and not the whole pack.
    var seen: String?
    /// Offered below the field when it is known how much the whole is.
    var onShare: ((Rational) -> Void)?
    /// Offered next to the whole pack when it says what it weighs without its liquid.
    var onDrained: (() -> Void)?
    let onAnswer: (Rational) -> Void
    @State private var value: Rational?

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Rectangle().fill(Theme.clay).frame(width: Space.xs).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s) {
                Text(question).fontWeight(.semibold)
                FlowLayout(spacing: Space.s) {
                    HStack(spacing: Space.s) {
                        DecimalField(title: question, value: $value, placeholder: Display.unknown)
                            .textFieldStyle(FilledFieldStyle())
                            .frame(width: 120)
                            .accessibilityIdentifier("question.field")
                        Text(unit).foregroundStyle(.inkSoft)
                    }
                    Button(tr("common.apply")) { if let value { onAnswer(value) } }
                        .compactActionStyle()
                        .disabled(value?.isPositive != true)
                        .accessibilityIdentifier("question.apply")
                }
                if fact == .cookedYield {
                    Button(tr("entry.ask.listedCooked")) { onAnswer(1) }
                        .compactActionStyle()
                        .accessibilityIdentifier("question.listedCooked")
                }
                if let seen { Text(seen).font(.footnote).foregroundStyle(.inkSoft).accessibilityIdentifier("question.seen") }
                if fact == .amount, let onShare {
                    FlowLayout(spacing: Space.s) {
                        ForEach([Rational(1), Rational(1, 2), Rational(1, 3), Rational(1, 4)], id: \.self) { share in
                            Button(share == 1 ? tr(seen == nil ? "entry.wholePack" : "entry.whole") : app.display.fraction(share)) { onShare(share) }
                                .buttonStyle(ChoiceButtonStyle(isChosen: false))
                                .accessibilityIdentifier("question.share.\(share.canonicalText)")
                        }
                    }
                }
                if fact == .amount, let onDrained, let drained = food.packaging.drainedWeight {
                    Button(tr("entry.withoutLiquid", app.display.measure(drained, .gram)), action: onDrained)
                        .buttonStyle(ChoiceButtonStyle(isChosen: false))
                        .accessibilityIdentifier("question.drained")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var answerUnit: MeasureUnit { food.answerUnit(for: fact, entered: entered) }
    private var unit: String { tr("measure.short.\(answerUnit.rawValue)") }

    /// A weight is not asked for in millilitres.
    private var question: String {
        let isVolume = answerUnit == .milliliter
        return switch fact {
        case .amount: tr("entry.ask.amount")
        case .packageNetContent: tr(isVolume ? "entry.ask.packageNetContentVolume" : "entry.ask.packageNetContent")
        case .piecesPerPackage: tr("entry.ask.piecesPerPackage")
        case .pieceWeight: tr("entry.ask.pieceWeight")
        case .servingSize: tr(isVolume ? "entry.ask.servingSizeVolume" : "entry.ask.servingSize")
        case .density: tr("entry.ask.density")
        case .cookedYield: tr("entry.ask.cookedYield")
        case .batchYield: tr(isVolume ? "entry.ask.batchYieldVolume" : "entry.ask.batchYield")
        case .spoonCalibration(let unit, let fill):
            tr("entry.ask.spoon", tr("measure.fill.\(fill.rawValue)"), tr("measure.one.\(unit.rawValue)"))
        }
    }
}

/// Before and after for every day the change touches.
struct ImpactSection: View {
    @Environment(AppModel.self) private var app
    let preview: ChangePreview?
    let problem: String?

    var body: some View {
        if let problem {
            Notice(.problem, problem)
        }
        if let preview {
            if !preview.days.isEmpty {
                ListSection(tr("entry.impact")) {
                    ForEach(preview.days) { ImpactRow(impact: $0) }
                }
            }
            if preview.overReserved.isPositive {
                Notice(.caution, tr("entry.overReserved", app.display.percent(preview.overReserved)))
            }
        }
    }
}

struct ImpactRow: View {
    @Environment(AppModel.self) private var app
    let impact: DayImpact

    var body: some View {
        LabelRow(
            name: app.display.dayTitle(impact.date, today: app.today), value: app.display.total(.energy, impact.after[.energy]),
            detail: macros, valueDetail: energyChange
        )
        .accessibilityIdentifier("impact.row")
    }

    /// An empty day before the change reads as nothing logged, not as zero eaten. An unknown change is left out: the row above
    /// already says what is missing.
    private var energyChange: String? {
        let change = impact.change(in: .energy), wasEmpty = impact.before.componentCount == 0
        let before = wasEmpty ? nil : tr("diff.was", app.display.total(.energy, impact.before[.energy], unit: change == nil))
        let parts = [before, change.map { app.display.energy($0, signed: true) }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// "Білки +10,4 г, жири +16,2 г, вуглеводи +16,6 г"
    private var macros: String? {
        guard NutrientID.macros.contains(where: { impact.change(in: $0) != nil }) else { return nil }
        return NutrientID.macros.map { id in
            app.display.name(id).lowercased() + "\u{00A0}" + app.display.nutrient(id, impact.change(in: id), signed: true)
        }.joined(separator: ", ").capitalizedFirst
    }
}

/// Where the composition came from, in a few words.
enum SourceText {
    static func short(_ food: FoodSnapshot) -> String {
        [food.brand, origin(food)].compactMap(\.self).joined(separator: " · ")
    }

    /// A food known by name only has no source for its values, because it has no values.
    private static func origin(_ food: FoodSnapshot) -> String {
        food.nutrients.isEmpty ? tr("food.noValues") : tr("source.\(food.source.kind.rawValue)")
    }

    static func full(_ food: FoodSnapshot, display: Display) -> [String] {
        var lines = [origin(food)]
        if food.energyOrigin == .estimatedFromMacros { lines.append(tr("source.energyFromMacros")) }
        if let identifier = food.source.identifier, food.source.kind != .recipe { lines.append(identifier) }
        if let version = food.source.version { lines.append(version) }
        if let day = food.source.accessedOn { lines.append(tr("source.accessed", display.dayText(day, year: true))) }
        if let attribution = food.source.attribution { lines.append(attribution) }
        return lines
    }
}

/// Breakfast, lunch, dinner or a snack. There is no hour to enter.
struct SlotPicker: View {
    @Binding var slot: MealSlot

    var body: some View {
        ChoiceRow(
            options: [.breakfast, .lunch, .dinner, .snack], selection: $slot, title: { tr("meal.\($0.rawValue)") },
            id: { "slot.\($0.rawValue)" }
        )
        .padding(.vertical, Space.s)
    }
}
