import Foundation
import Testing
@testable import TrackerDomain

@Suite struct StoreEngineTests {
    private func weight(_ value: Rational, id: UUID = UUID()) -> WeightEntry {
        WeightEntry(id: id, kilograms: value, instant: at("2026-12-21", "08:00"), zoneID: "Europe/Kyiv")
    }

    private func create(_ entry: WeightEntry, operationID: UUID = UUID()) throws -> DiaryTransaction {
        var transaction = DiaryTransaction(operationID: operationID, action: .logWeight)
        try transaction.create(entry)
        return transaction
    }

    private func update(_ entry: WeightEntry, _ revision: Int) throws -> DiaryTransaction {
        var transaction = DiaryTransaction(action: .logWeight)
        try transaction.update(entry, expecting: revision)
        return transaction
    }

    @Test func repeatingAnOperationChangesNothing() throws {
        let bench = Workbench()
        let entry = weight(84)
        let transaction = try create(entry)
        #expect(try bench.engine.apply(transaction).wasReplay == false)
        #expect(try bench.engine.apply(transaction).wasReplay == true)
        #expect(try bench.engine.fetch(WeightEntry.self).count == 1)
        #expect(try bench.engine.find(WeightEntry.self, entry.id)?.revision == 1)
        // A replay after undo must not bring the entry back either.
        try bench.engine.undo(transaction.operationID)
        #expect(try bench.engine.apply(transaction).wasReplay == true)
        #expect(try bench.engine.fetch(WeightEntry.self).isEmpty)
    }

    /// Two scanned packs once met the same saved product, and the app ended.
    @Test func oneRecordCannotChangeTwiceInOneStep() throws {
        let bench = Workbench()
        var entry = weight(84)
        var twice = try create(entry)
        entry.kilograms = 83
        #expect(throws: StoreError.repeatedChange(entry.key)) { try twice.create(entry) }
        #expect(throws: StoreError.repeatedChange(entry.key)) { try twice.update(entry, expecting: 1) }
        // What was prepared before stays usable.
        try bench.engine.apply(twice)
        let stored = try #require(try bench.engine.find(WeightEntry.self, entry.id))
        #expect(stored.value.kilograms == 84)
        var removal = DiaryTransaction(action: .deleteWeight)
        try removal.delete(stored)
        #expect(throws: StoreError.repeatedChange(entry.key)) { try removal.delete(stored) }
    }

    @Test func staleEditIsRejected() throws {
        let bench = Workbench()
        var entry = weight(84)
        try bench.engine.apply(create(entry))
        entry.kilograms = "83.5"
        try bench.engine.apply(update(entry, 1))
        entry.kilograms = 78
        #expect(throws: StoreError.conflict(entry.key, expected: 1, actual: 2)) {
            try bench.engine.apply(update(entry, 1))
        }
        #expect(try bench.engine.find(WeightEntry.self, entry.id)?.value.kilograms == "83.5")
    }

    @Test func undoRestoresExactContentAndRedoBringsItBack() throws {
        let bench = Workbench()
        let original = weight(84)
        let created = try bench.engine.apply(create(original))
        var edited = original
        edited.kilograms = 82
        let edit = try bench.engine.apply(update(edited, 1))
        let undo = try bench.engine.undo(edit.operation.id)
        #expect(try bench.engine.find(WeightEntry.self, original.id)?.value == original)
        // Undo the creation too: the chain keeps working because content identity was restored.
        try bench.engine.undo(created.operation.id)
        #expect(try bench.engine.find(WeightEntry.self, original.id) == nil)
        #expect(throws: StoreError.self) { try bench.engine.undo(undo.operation.id) }
        let history = try bench.engine.history(of: WeightEntry.self, original.id)
        #expect(history.map(\.record.revision) == [1, 2, 3, 4])
        #expect(history.last?.record.isDeleted == true)
    }

    @Test func redoAfterUndo() throws {
        let bench = Workbench()
        var entry = weight(84)
        try bench.engine.apply(create(entry))
        entry.kilograms = 80
        let edit = try bench.engine.apply(update(entry, 1))
        let undo = try bench.engine.undo(edit.operation.id)
        try bench.engine.undo(undo.operation.id)
        #expect(try bench.engine.find(WeightEntry.self, entry.id)?.value.kilograms == 80)
        // The original edit counts as applied again, so it can be undone again.
        try bench.engine.undo(edit.operation.id)
        #expect(try bench.engine.find(WeightEntry.self, entry.id)?.value.kilograms == 84)
    }

    @Test func undoRefusesToDiscardALaterEdit() throws {
        let bench = Workbench()
        var entry = weight(84)
        let created = try bench.engine.apply(create(entry))
        entry.kilograms = 83
        try bench.engine.apply(update(entry, 1))
        #expect(throws: StoreError.newerChangeExists([entry.key])) {
            try bench.engine.undo(created.operation.id)
        }
        #expect(throws: StoreError.unknownOperation(entry.id)) { try bench.engine.undo(entry.id) }
    }

    @Test func undoTwiceWithTheSameIDHappensOnce() throws {
        let bench = Workbench()
        let created = try bench.engine.apply(create(weight(84)))
        let undoID = UUID()
        #expect(try bench.engine.undo(created.operation.id, as: undoID).wasReplay == false)
        #expect(try bench.engine.undo(created.operation.id, as: undoID).wasReplay == true)
        #expect(throws: StoreError.alreadyUndone(created.operation.id)) {
            try bench.engine.undo(created.operation.id)
        }
    }

    @Test func failedWriteLeavesNothingBehind() throws {
        let bench = Workbench()
        let first = weight(84), second = weight(85)
        try bench.engine.apply(create(first))
        var transaction = DiaryTransaction(action: .logWeight)
        try transaction.create(second)
        var changed = first
        changed.kilograms = 90
        try transaction.update(changed, expecting: 7)
        #expect(throws: StoreError.self) { try bench.engine.apply(transaction) }
        #expect(try bench.engine.find(WeightEntry.self, second.id) == nil)

        struct DiskFull: Error {}
        bench.backend.commitFailure = DiskFull()
        #expect(throws: DiskFull.self) { try bench.engine.apply(create(second)) }
        #expect(try bench.engine.find(WeightEntry.self, second.id) == nil)
        bench.backend.commitFailure = nil
        #expect(throws: StoreError.emptyTransaction) { try bench.engine.apply(DiaryTransaction(action: .logWeight)) }
    }

    /// The phone was full in the middle of it. The next thing that is saved must not finish the job.
    @Test func erasingThatFailsLeavesTheDiaryAsItWas() throws {
        struct DiskFull: Error {}
        let bench = Workbench(), entry = weight(84)
        try bench.engine.apply(create(entry))
        bench.backend.commitFailure = DiskFull()
        #expect(throws: DiskFull.self) { try bench.engine.eraseEverything() }
        bench.backend.commitFailure = nil
        #expect(try bench.engine.find(WeightEntry.self, entry.id)?.value == entry)
        try bench.engine.eraseEverything()
        #expect(try bench.engine.fetch(WeightEntry.self).isEmpty)
    }

    @Test func deletedRecordsAreHiddenButKept() throws {
        let bench = Workbench()
        let entry = weight(84)
        try bench.engine.apply(create(entry))
        var transaction = DiaryTransaction(action: .deleteWeight)
        try transaction.delete(#require(try bench.engine.find(WeightEntry.self, entry.id)))
        let receipt = try bench.engine.apply(transaction)
        #expect(try bench.engine.find(WeightEntry.self, entry.id) == nil)
        #expect(try bench.engine.findIncludingDeleted(WeightEntry.self, entry.id)?.isDeleted == true)
        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.engine.find(WeightEntry.self, entry.id)?.value == entry)
        #expect(throws: StoreError.alreadyExists(entry.key)) { try bench.engine.apply(create(entry)) }
    }

    /// Made again after it was removed, a record keeps one history, and the removal can no longer be undone on its own.
    @Test func aRemovedRecordCanBeMadeAgain() throws {
        let bench = Workbench()
        let entry = weight(84)
        try bench.engine.apply(create(entry))
        var transaction = DiaryTransaction(action: .deleteWeight)
        try transaction.delete(#require(try bench.engine.find(WeightEntry.self, entry.id)))
        let removal = try bench.engine.apply(transaction)
        let again = try bench.engine.apply(create(entry))
        #expect(try bench.engine.history(of: WeightEntry.self, entry.id).count == 3)
        #expect(throws: StoreError.newerChangeExists([entry.key])) { try bench.engine.undo(removal.operation.id) }
        try bench.engine.undo(again.operation.id)
        #expect(try bench.engine.find(WeightEntry.self, entry.id) == nil)
    }
}
