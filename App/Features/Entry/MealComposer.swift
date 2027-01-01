import Observation
import SwiftUI
import TrackerDomain

/// One meal while it is being reviewed, new or already saved. Holds no arithmetic: the domain
/// works out the effect, and nothing is stored until `save`.
@Observable
final class MealComposer: Identifiable {
    /// Also the operation ID, so pressing Save twice stores one entry.
    let id: UUID
    var meal: MealEntry
    var savesAsPlan: Bool
    /// What the person wrote for each food, by component. Confirming teaches the app what these words mean.
    var phrases: [UUID: String] = [:]
    /// Components whose product, read from a label, goes into the library together with the entry.
    var keptComponents: Set<UUID> = []
    /// Draft with the pictures this entry came from.
    var draftID: UUID?
    /// Operation that stored the entry, for taking it back.
    private(set) var savedOperationID: UUID?
    let original: Versioned<MealEntry>?
    /// Actions such as repeating a meal keep their own name in the undo banner.
    private let action: OperationAction?
    private(set) var preview: ChangePreview?
    private(set) var problem: String?
    private(set) var isSaving = false

    /// A new entry.
    init(new meal: MealEntry, asPlan: Bool = false, operationID: UUID = UUID(), action: OperationAction? = nil) {
        id = operationID
        self.meal = meal
        savesAsPlan = asPlan
        original = nil
        self.action = action
    }

    init(editing original: Versioned<MealEntry>) {
        id = UUID()
        meal = original.value
        savesAsPlan = original.value.state == .planned
        self.original = original
        action = nil
    }

    var isNew: Bool { original == nil }
    /// Closing the form now would lose something.
    var isUnsaved: Bool {
        guard savedOperationID == nil else { return false }
        guard let original = original?.value else { return !meal.components.isEmpty }
        return meal != original || savesAsPlan != (original.state == .planned)
    }
    var hasUnresolvedAmounts: Bool { meal.components.contains { $0.portion.resolved == nil } }
    /// An answer in this entry, such as the weight of a spoon, is new to a saved product and will be kept there too.
    var teachesProduct: Bool {
        preview?.products.contains { change in meal.components.contains { $0.link == .food(change.id) } } ?? false
    }

    /// Everything the preview depends on.
    struct Subject: Hashable { let meal: MealEntry, isPlan: Bool, kept: Set<UUID> }
    var subject: Subject { Subject(meal: meal, isPlan: savesAsPlan, kept: keptComponents) }

    func refreshPreview(in app: AppModel) async {
        guard !meal.components.isEmpty else {
            preview = nil
            problem = nil
            return
        }
        do {
            let result = try await app.preview(plan(at: app.clock.now))
            guard !Task.isCancelled else { return }
            preview = result
            problem = nil
        } catch DiaryError.nothingToChange {
            preview = nil
            problem = nil
        } catch is CancellationError {
        } catch {
            preview = nil
            problem = UserMessage.text(for: error)
        }
    }

    /// Returns true once the entry is stored.
    func save(in app: AppModel) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            savedOperationID = try await app.perform(plan(at: app.clock.now))?.operation.id
            return true
        } catch DiaryError.nothingToChange {
            return true
        } catch {
            problem = UserMessage.text(for: error)
            return false
        }
    }

    private func plan(at now: Date) -> @Sendable (DiaryEditor) throws -> ChangePreview {
        let meal = meal, original = original, id = id
        let state: MealState = savesAsPlan ? .planned : .consumed
        let confirmation = EntryConfirmation(
            meal: meal, isPlan: savesAsPlan, operationID: id, action: action, phrases: phrases,
            // A catalogue entry that was corrected against the pack counts as typed by hand.
            products: meal.components.filter {
                keptComponents.contains($0.id) && [.label, .openFoodFacts, .manual].contains($0.food.source.kind)
            }.map(\.food),
            draftID: draftID
        )
        return { editor in
            guard let original else { return try confirmation.preview(with: editor) }
            var changed = meal
            if changed.state != state { try changed.transition(to: state, at: now) }
            return try editor.replace(
                changed, expecting: original.revision, operationID: id,
                action: original.value.state == .planned && state == .consumed ? .confirmPlan : .editMeal
            ).remembering(reader: editor.reader)
        }
    }

    // MARK: Edits

    func update(_ component: MealComponent) {
        guard let index = meal.components.firstIndex(where: { $0.id == component.id }) else { return }
        meal.components[index] = component
    }

    /// Another food in its place. What was to be kept with the entry was the one before it.
    func replace(with component: MealComponent) {
        keptComponents.remove(component.id)
        update(component)
    }

    func remove(_ componentID: UUID) { meal.components.removeAll { $0.id == componentID } }

    /// Another meal of the same day.
    func setSlot(_ slot: MealSlot, in app: AppModel) {
        meal.slot = slot
        settle(in: app)
    }

    func setPlan(_ isPlan: Bool, in app: AppModel) {
        savesAsPlan = isPlan
        settle(in: app)
    }

    /// The stored moment follows the meal, so that the entries of a day keep their order. A time that somebody stated
    /// stays, but food that was eaten cannot lie ahead.
    private func settle(in app: AppModel) {
        guard meal.timePrecision != .exact else {
            if !savesAsPlan { meal.instant = min(meal.instant, app.clock.now) }
            return
        }
        let day = app.calendar.localDate(of: meal.instant)
        meal.instant = meal.slot.instant(on: day, isPlan: savesAsPlan, now: app.clock.now, in: app.calendar)
        meal.timePrecision = .mealSlot
    }
}

extension AppModel {
    /// Empty entry for the selected day. A meal has a day and a name, and nobody is asked for the hour. `moment` is that
    /// of an older picture, whose food belongs to the day it was taken.
    func blankMeal(slot: MealSlot? = nil, origin: EntryOrigin = EntryOrigin(.manual), at moment: Date? = nil) -> MealEntry {
        let chosen = slot ?? .suggested(for: calendar.localTime(of: moment ?? clock.now))
        let day = moment.map(calendar.localDate(of:)) ?? selectedDay
        return MealEntry(
            slot: chosen, state: .proposed,
            instant: chosen.instant(on: day, isPlan: day > today, now: clock.now, in: calendar),
            zoneID: calendar.zoneID, timePrecision: .mealSlot, components: [], origin: origin
        )
    }
}
