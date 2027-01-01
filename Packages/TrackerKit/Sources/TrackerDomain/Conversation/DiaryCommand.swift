import Foundation

/// A record as the person saw it. If it changed since, the command fails instead of overwriting the newer edit.
public struct RecordVersion: Sendable, Hashable, Codable {
    public let id: UUID
    public let revision: Int

    public init(id: UUID, revision: Int) {
        self.id = id
        self.revision = revision
    }

    init<Value: DiaryRecord>(_ stored: Versioned<Value>) { self.init(id: stored.id, revision: stored.revision) }
}

/// One change the conversation proposes. It is only a description: `DiaryEditor` works out the result, and nothing
/// is stored before the person confirms it.
public enum DiaryCommand: Sendable, Hashable {
    case setQuantity(meal: RecordVersion, componentID: UUID, EnteredQuantity)
    case replaceComponent(meal: RecordVersion, MealComponent)
    case removeComponent(meal: RecordVersion, componentID: UUID)
    case addComponents(meal: RecordVersion, [MealComponent])
    /// Several edits of one entry together.
    case edit(meal: RecordVersion, MealEntry)
    case move(meal: RecordVersion, to: Date, slot: MealSlot, precision: TimePrecision)
    case takeAway(Set<UUID>, meal: RecordVersion, to: Date, slot: MealSlot, precision: TimePrecision)
    /// Part of an entry becomes a plan of its own, such as half of the fish. `kept` is what stays where it was. When the entry
    /// was a plan itself, `isEaten` says that this part came true.
    case divide(meal: RecordVersion, kept: [MealComponent], later: MealEntry, isEaten: Bool)
    case split(meal: RecordVersion, PortionSplit)
    /// `slot` is the meal it was eaten at when that is another one than planned.
    case confirmPlan(meal: RecordVersion, components: [MealComponent], at: Date?, slot: MealSlot?)
    case setState(meal: RecordVersion, MealState)
    case editBatch(RecordVersion, Batch)
    /// Part of a shared dish was thrown away. The plan that was meant for it is skipped.
    case discard(batch: RecordVersion, Rational, BatchDiscard.Reason, plan: RecordVersion?)
    /// A meal that was left out on purpose, which is not the same as a day nobody logged.
    case addSkipped(MealEntry)

    /// The change, and what an answer in it, such as the weight of a spoon, teaches the product.
    public func preview(with editor: DiaryEditor, operationID: UUID) throws -> ChangePreview {
        try change(with: editor, operationID: operationID).remembering(reader: editor.reader)
    }

    private func change(with editor: DiaryEditor, operationID: UUID) throws -> ChangePreview {
        switch self {
        case .setQuantity(let meal, let componentID, let quantity):
            return try editor.setPortion(
                mealID: meal.id, componentID: componentID, to: quantity, expecting: meal.revision, operationID: operationID
            )
        case .replaceComponent(let meal, let component):
            return try editor.replaceComponent(
                mealID: meal.id, with: component, expecting: meal.revision, operationID: operationID
            )
        case .removeComponent(let meal, let componentID):
            return try editor.removeComponent(
                mealID: meal.id, componentID: componentID, expecting: meal.revision, operationID: operationID
            )
        case .addComponents(let meal, let components):
            return try editor.addComponents(
                mealID: meal.id, components, expecting: meal.revision, operationID: operationID
            )
        case .edit(let meal, let edited):
            return try editor.replace(edited, expecting: meal.revision, operationID: operationID)
        case .move(let meal, let instant, let slot, let precision):
            return try editor.move(
                mealID: meal.id, to: instant, slot: slot, precision: precision, expecting: meal.revision,
                operationID: operationID
            )
        case .takeAway(let componentIDs, let meal, let instant, let slot, let precision):
            return try editor.takeAway(
                componentIDs, from: meal.id, to: instant, slot: slot, precision: precision, expecting: meal.revision,
                operationID: operationID
            )
        case .divide(let meal, let kept, let later, let isEaten):
            guard var edited = try editor.reader.find(MealEntry.self, meal.id)?.value else {
                throw StoreError.notFound(RecordKey(.meal, meal.id))
            }
            edited.components = kept
            if isEaten, edited.state == .planned {
                try edited.transition(to: .consumed, at: editor.clock.now)
                edited.instant = min(edited.instant, editor.clock.now)
            }
            let change = try editor.replace(edited, expecting: meal.revision, operationID: operationID, action: .planMeal)
            // Checked on its own, so more of a shared dish than is left cannot be planned here either.
            let plan = try editor.add(later, as: .planned, operationID: operationID)
            var transaction = change.transaction
            transaction.subject = plan.transaction.subject
            for new in plan.meals { if let after = new.after { try transaction.create(after) } }
            return ChangePreview(
                transaction: transaction, meals: change.meals + plan.meals, days: change.days, overReserved: plan.overReserved
            )
        case .split(let meal, let split):
            return try editor.split(mealID: meal.id, into: split, expecting: meal.revision, operationID: operationID)
        case .confirmPlan(let meal, let components, let instant, let slot):
            return try editor.confirmPlan(
                mealID: meal.id, at: instant, slot: slot, components: components, expecting: meal.revision, operationID: operationID
            )
        case .setState(let meal, let state):
            return try editor.setState(mealID: meal.id, to: state, expecting: meal.revision, operationID: operationID)
        case .editBatch(let version, let batch):
            return try editor.editBatch(batch, expecting: version.revision, operationID: operationID)
        case .discard(let batch, let fraction, let reason, let plan):
            let change = try editor.discard(
                batchID: batch.id, fraction: fraction, reason: reason, expecting: batch.revision, operationID: operationID
            )
            guard let plan else { return change }
            let skipped = try editor.setState(mealID: plan.id, to: .skipped, expecting: plan.revision, operationID: operationID)
            var transaction = change.transaction
            for meal in skipped.meals { if let after = meal.after { try transaction.update(after, expecting: plan.revision) } }
            // The plan no longer reserves anything of it.
            return ChangePreview(transaction: transaction, meals: skipped.meals + change.meals, days: change.days, overReserved: 0)
        case .addSkipped(let meal):
            return try editor.add([meal], operationID: operationID, action: .skipMeal)
        }
    }

    /// The same change without one of the foods it adds or confirms.
    func without(_ componentID: UUID) -> DiaryCommand {
        switch self {
        case .addComponents(let meal, let components):
            .addComponents(meal: meal, components.filter { $0.id != componentID })
        case .confirmPlan(let meal, let components, let instant, let slot):
            .confirmPlan(meal: meal, components: components.filter { $0.id != componentID }, at: instant, slot: slot)
        default: self
        }
    }

    /// Foods of the entry as the change leaves them, as far as it names them.
    public var components: [MealComponent] {
        switch self {
        case .replaceComponent(_, let component): [component]
        case .addComponents(_, let components), .confirmPlan(_, let components, _, _), .divide(_, let components, _, _): components
        case .edit(_, let meal): meal.components
        default: []
        }
    }

    /// The same change with another composition for one of its foods.
    func setting(_ food: FoodSnapshot, of componentID: UUID) -> DiaryCommand {
        func set(_ components: [MealComponent]) -> [MealComponent] {
            components.map { component in
                var copy = component
                if copy.id == componentID { copy.setFood(food) }
                return copy
            }
        }
        switch self {
        case .replaceComponent(let meal, let component): return .replaceComponent(meal: meal, set([component])[0])
        case .confirmPlan(let meal, let components, let instant, let slot):
            return .confirmPlan(meal: meal, components: set(components), at: instant, slot: slot)
        case .edit(let version, var meal):
            meal.components = set(meal.components)
            return .edit(meal: version, meal)
        default: return self
        }
    }

    /// Entry the change is about.
    public var mealID: UUID? {
        switch self {
        case .setQuantity(let meal, _, _), .replaceComponent(let meal, _), .removeComponent(let meal, _),
             .addComponents(let meal, _), .edit(let meal, _), .move(let meal, _, _, _), .takeAway(_, let meal, _, _, _),
             .divide(let meal, _, _, _), .split(let meal, _), .confirmPlan(let meal, _, _, _), .setState(let meal, _): meal.id
        case .discard(_, _, _, let plan): plan?.id
        case .editBatch, .addSkipped: nil
        }
    }
}
