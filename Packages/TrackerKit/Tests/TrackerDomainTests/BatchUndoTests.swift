import Foundation
import Testing
@testable import TrackerDomain

/// Taking changes back around a dish that is shared between entries. Every line of a conversation offers it, not only the
/// newest one, so it can come in any order.
@Suite struct BatchUndoTests {
    private let bench = Workbench(now: at("2026-12-21", "21:00"))
    private let shake = Sample.shake(createdAt: at("2026-12-21", "18:00"))

    private func portion(_ fraction: Rational, at time: String = "20:00", state: MealState = .consumed) -> MealEntry {
        Sample.meal(
            [DiaryEditor.component(of: shake, EnteredQuantity(1, .batch, fraction: fraction))], at: at("2026-12-21", time),
            slot: .dinner, state: state
        )
    }

    private func commit(_ preview: ChangePreview) throws -> UUID { try bench.commit(preview).operation.id }
    private var today: Rational? { get throws { try bench.energy(.day, "2026-12-21") } }

    /// "Половину випив ввечері, решту доп'ю завтра", later "решту допив". Then the first line is taken back.
    @Test func aSplitStaysWhileAnotherPortionNeedsIt() throws {
        let drink = Sample.meal(shake.ingredients, at: at("2026-12-21", "19:00"), title: shake.name)
        try bench.commit(try bench.editor.add(drink, as: .consumed))
        let split = try commit(try bench.editor.split(
            mealID: drink.id, into: PortionSplit(eaten: Rational(1, 2), rest: .init(instant: at("2026-12-22", "09:00"), slot: .breakfast))
        ))
        let batch = try #require(try bench.engine.fetch(Batch.self).first?.value)
        let rest = Sample.meal(
            [DiaryEditor.component(of: batch, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))], at: at("2026-12-21", "20:30")
        )
        try bench.commit(try bench.editor.add(rest, as: .consumed))
        #expect(try today == 330)

        #expect(throws: DiaryError.undoLosesPortion(batch.id)) { try bench.engine.undo(split) }
        #expect(try today == 330 && bench.engine.fetch(Batch.self).count == 1, "A refused undo changes nothing")
        // The way out that the message names.
        try bench.commit(try bench.editor.setState(mealID: rest.id, to: .voided))
        try bench.engine.undo(split)
        #expect(try today == 330 && bench.engine.fetch(Batch.self).isEmpty)
        #expect(try bench.engine.fetch(MealEntry.self, RecordQuery(statuses: ["planned"])).isEmpty)
    }

    @Test func aDeletedPortionStaysDeletedOnceItWasEatenElsewhere() throws {
        let half = portion(Rational(1, 2)), whole = portion(1, at: "20:30")
        try bench.commit(try bench.editor.createBatch(shake, portions: [half]))
        let removal = try commit(try bench.editor.setState(mealID: half.id, to: .voided))
        try bench.commit(try bench.editor.add(whole, as: .consumed))
        #expect(throws: DiaryError.undoExceedsBatch(shake.id)) { try bench.engine.undo(removal) }
        #expect(try today == 330 && bench.editor.ledger(for: shake).available == 0)
        // Half of it would fit.
        try bench.commit(try bench.editor.setPortion(
            mealID: whole.id, componentID: whole.components[0].id, to: EnteredQuantity(1, .batch, fraction: Rational(1, 2))
        ))
        try bench.engine.undo(removal)
        #expect(try today == 330 && bench.editor.ledger(for: shake).available == 0)
    }

    @Test func aBatchStaysWhileSomethingWasTakenFromIt() throws {
        let made = try commit(try bench.editor.createBatch(shake)), half = portion(Rational(1, 2), state: .planned)
        try bench.commit(try bench.editor.add([half]))
        #expect(throws: DiaryError.undoLosesPortion(shake.id)) { try bench.engine.undo(made) }
        #expect(try bench.engine.find(Batch.self, shake.id) != nil)
    }

    /// Milk was corrected in between. Half of the old shake and half of the new one are not one shake.
    @Test func aPortionOfTheOldRecipeDoesNotComeBack() throws {
        let first = portion(Rational(1, 2)), second = portion(Rational(1, 2), at: "20:30")
        try bench.commit(try bench.editor.createBatch(shake, portions: [first, second]))
        let removal = try commit(try bench.editor.setState(mealID: first.id, to: .voided))
        var corrected = shake
        corrected.ingredients[1].setPortion(EnteredQuantity(250, .milliliter))
        let correction = try commit(try bench.editor.editBatch(corrected, expecting: 1))
        #expect(throws: DiaryError.batchChanged(shake.id)) { try bench.engine.undo(removal) }
        #expect(try today == 120)
        // With the correction gone as well it fits again.
        try bench.engine.undo(correction)
        try bench.engine.undo(removal)
        #expect(try today == 330)
    }

    @Test func aCorrectionStaysWhileAPortionWasTakenFromTheCorrectedBatch() throws {
        try bench.commit(try bench.editor.createBatch(shake, portions: [portion(Rational(1, 4))]))
        var corrected = shake
        corrected.ingredients[1].setPortion(EnteredQuantity(250, .milliliter))
        let correction = try commit(try bench.editor.editBatch(corrected, expecting: 1))
        let later = Sample.meal(
            [DiaryEditor.component(of: corrected, EnteredQuantity(1, .batch, fraction: Rational(1, 4)))], at: at("2026-12-21", "20:30")
        )
        try bench.commit(try bench.editor.add(later, as: .consumed))
        #expect(throws: DiaryError.undoLosesPortion(shake.id)) { try bench.engine.undo(correction) }
        #expect(try today == 120)
    }

    /// Newest first, everything can be taken back, and brought back again in the opposite order.
    @Test func everythingCanBeTakenBackAndBroughtBackInOrder() throws {
        var corrected = shake
        corrected.ingredients[1].setPortion(EnteredQuantity(250, .milliliter))
        let half = portion(Rational(1, 2))
        let steps = [
            try commit(try bench.editor.createBatch(shake)),
            try commit(try bench.editor.add(half, as: .consumed)),
            try commit(try bench.editor.editBatch(corrected, expecting: 1)),
            try commit(try bench.editor.discard(batchID: shake.id, fraction: Rational(1, 2), reason: .spoiled, expecting: 2)),
        ]
        let end = try bench.editor.ledger(for: try #require(try bench.engine.find(Batch.self, shake.id)?.value))
        #expect(try today == 120 && end.available == 0)
        let undos = try steps.reversed().map { try bench.engine.undo($0).operation.id }
        #expect(try bench.engine.fetch(MealEntry.self).isEmpty && bench.engine.fetch(Batch.self).isEmpty)
        for undo in undos.reversed() { try bench.engine.undo(undo) }
        #expect(try today == 120)
        #expect(try bench.editor.ledger(for: try #require(try bench.engine.find(Batch.self, shake.id)?.value)) == end)
    }

    @Test func aPortionDoesNotComeBackWithoutItsBatch() throws {
        let made = try commit(try bench.editor.createBatch(shake))
        let taken = try commit(try bench.editor.add(portion(Rational(1, 2)), as: .consumed))
        let first = try bench.engine.undo(taken).operation.id
        let second = try bench.engine.undo(made).operation.id
        #expect(throws: DiaryError.batchChanged(shake.id)) { try bench.engine.undo(first) }
        try bench.engine.undo(second)
        try bench.engine.undo(first)
        #expect(try today == 165)
    }

    /// The first version after a split knows a batch that is gone since the split was taken back.
    @Test func anOlderVersionDoesNotBringBackAPortionWithoutItsBatch() throws {
        let drink = Sample.meal(shake.ingredients, at: at("2026-12-21", "19:00"), title: shake.name)
        try bench.commit(try bench.editor.add(drink, as: .consumed))
        let split = try commit(try bench.editor.split(mealID: drink.id, into: PortionSplit(eaten: Rational(1, 2))))
        let half = try #require(try bench.engine.find(MealEntry.self, drink.id)?.value)
        try bench.engine.undo(split)
        let batchID = try #require(half.components[0].link?.batchID)
        #expect(throws: DiaryError.batchChanged(batchID)) { try bench.editor.replace(half, expecting: 3) }
        #expect(try today == 330)
    }

    @Test func aPortionNobodyStatedIsAskedForAndNotTakenAsTheWhole() throws {
        try bench.commit(try bench.editor.createBatch(shake))
        let unstated = MealComponent(food: shake.snapshot, portion: .unknown(for: shake.snapshot), link: .batch(shake.id))
        #expect(throws: DiaryError.batchPortionUnresolved(.missing(.amount))) {
            try bench.editor.add(Sample.meal([unstated], at: at("2026-12-21", "20:00"), state: .proposed), as: .consumed)
        }
    }

    /// More than the whole can come from an older version of the app. It must not lock everything else about the dish.
    @Test func whatWasWrongBeforeDoesNotBlockAnUndo() throws {
        var first = portion(1)
        var broken = DiaryTransaction(action: .importData)
        try broken.create(shake)
        for meal in [first, portion(1, at: "20:30")] { try broken.create(meal) }
        try bench.engine.apply(broken)
        first.note = "за вечерею"
        var note = DiaryTransaction(action: .editMeal)
        try note.update(first, expecting: 1)
        try bench.engine.apply(note)
        try bench.engine.undo(note.operationID)
        #expect(try bench.engine.find(MealEntry.self, first.id)?.value.note == nil)
        // Making it wrong again is something else.
        let removal = try commit(try bench.editor.setState(mealID: first.id, to: .voided))
        #expect(throws: DiaryError.undoExceedsBatch(shake.id)) { try bench.engine.undo(removal) }
    }
}
