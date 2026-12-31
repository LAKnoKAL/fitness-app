import Foundation
import Testing
@testable import TrackerDomain

@Suite struct EntryConfirmationTests {
    private func fish(kcal: Rational = 130) -> FoodSnapshot {
        FoodSnapshot(
            name: "Риба в томатному соусі", barcode: "4820000000017",
            nutrients: NutrientVector(energy: kcal, protein: "5.2", fat: "8.1", carbohydrate: "8.3"),
            packaging: Packaging(netWeight: 500), source: FoodSource(kind: .label)
        )
    }

    private func confirmation(_ bench: Workbench, _ food: FoodSnapshot, draftID: UUID? = nil, keeps: Bool = false) -> EntryConfirmation {
        let component = MealComponent(food: food, quantity: EnteredQuantity(200, .gram))
        return EntryConfirmation(
            meal: Sample.meal([component], at: bench.clock.now, state: .proposed), isPlan: false, operationID: UUID(),
            phrases: [component.id: "рибка"], products: keeps ? [food] : [], draftID: draftID
        )
    }

    private func keepDraft(_ bench: Workbench) throws -> UUID {
        let draft = AssistantDraft(origin: .photo, content: .init(mode: .label), createdAt: bench.clock.now)
        var transaction = DiaryTransaction(action: .saveDraft, isUserVisible: false)
        try transaction.create(draft)
        try bench.engine.apply(transaction)
        return draft.id
    }

    @Test func theEntryTheProductTheWordsAndTheDraftAreOneStep() throws {
        let bench = Workbench(), draftID = try keepDraft(bench), food = fish()
        let entry = confirmation(bench, food, draftID: draftID, keeps: true)
        let receipt = try bench.commit(try entry.preview(with: bench.editor))

        let saved = try #require(try bench.engine.find(MealEntry.self, entry.meal.id)?.value)
        let product = try #require(try bench.engine.fetch(FoodItem.self).first?.value)
        #expect(saved.totals[.energy].completeValue == 260)
        #expect(saved.components[0].link == .food(product.id))
        #expect(try bench.engine.fetch(FoodHabit.self).count == 1)
        #expect(try bench.engine.find(AssistantDraft.self, draftID)?.value.status == .applied(operationID: receipt.operation.id))

        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self).isEmpty)
        #expect(try bench.engine.fetch(FoodItem.self).isEmpty)
        #expect(try bench.engine.fetch(FoodHabit.self).isEmpty)
        #expect(try bench.engine.find(AssistantDraft.self, draftID)?.value.isOpen == true)
    }

    @Test func twoBarcodesAreTwoProducts() throws {
        let bench = Workbench()
        var other = fish(kcal: 140)
        other.barcode = "4820000000024"
        try bench.engine.apply(try #require(try bench.editor.keep([fish()], operationID: UUID())))
        try bench.engine.apply(try #require(try bench.editor.keep([other], operationID: UUID())))
        #expect(try bench.engine.fetch(FoodItem.self).count == 2)
    }

    /// Tapping twice, or trying again after a crash, never adds a second entry.
    @Test func confirmingAgainChangesNothing() throws {
        let bench = Workbench(), draftID = try keepDraft(bench)
        var entry = confirmation(bench, fish(), draftID: draftID)
        try bench.commit(try entry.preview(with: bench.editor))
        #expect(throws: DiaryError.nothingToChange) { try entry.preview(with: bench.editor) }
        entry.operationID = UUID()
        #expect(throws: DiaryError.nothingToChange) { try entry.preview(with: bench.editor) }
        #expect(try bench.engine.fetch(MealEntry.self).count == 1)
    }

    /// The same words after an undo have to work like the first time.
    @Test func theSameWordsWorkAgainAfterAnUndo() throws {
        let bench = Workbench()
        let first = try bench.commit(try confirmation(bench, fish(), keeps: true).preview(with: bench.editor))
        try bench.engine.undo(first.operation.id)
        let again = confirmation(bench, fish(), keeps: true)
        try bench.commit(try again.preview(with: bench.editor))
        #expect(try bench.engine.fetch(MealEntry.self).map(\.id) == [again.meal.id])
        #expect(try bench.engine.fetch(FoodHabit.self).count == 1)
        #expect(try bench.engine.fetch(FoodItem.self).count == 1)
    }

    /// A finished draft is removed for good. The entry it became is not touched by that, and can still be taken back.
    @Test func anEntryOutlivesItsDraft() throws {
        let bench = Workbench(), draftID = try keepDraft(bench), other = try keepDraft(bench)
        let entry = confirmation(bench, fish(), draftID: draftID)
        let receipt = try bench.commit(try entry.preview(with: bench.editor))
        try bench.engine.purge(AssistantDraft.self, [draftID, UUID()])
        #expect(try bench.engine.findIncludingDeleted(AssistantDraft.self, draftID) == nil)
        #expect(try bench.engine.history(of: AssistantDraft.self, draftID).isEmpty)
        #expect(try bench.engine.operations(limit: 10).flatMap(\.touches).allSatisfy { $0.key.id != draftID })
        #expect(try bench.engine.find(AssistantDraft.self, other)?.value.isOpen == true)

        #expect(throws: DiaryError.nothingToChange) { try entry.preview(with: bench.editor) }
        let undo = try bench.engine.undo(receipt.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self).isEmpty)
        try bench.engine.undo(undo.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self).map(\.id) == [entry.meal.id])
    }

    /// "Рис 200 г", later "на обід рис 100 г". The first line can still be taken back, and what the second one taught stays.
    @Test func anEntryCanBeTakenBackAfterItsWordsWereUsedAgain() throws {
        let bench = Workbench()
        let first = try bench.commit(try confirmation(bench, fish()).preview(with: bench.editor))
        let second = try bench.commit(try confirmation(bench, fish()).preview(with: bench.editor))
        #expect(try habit(bench)?.timesConfirmed == 2)
        try bench.engine.undo(first.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self).count == 1)
        #expect(try habit(bench)?.timesConfirmed == 2)
        // With the second one gone too, nothing is left that could have taught it.
        let undo = try bench.engine.undo(second.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self).isEmpty && habit(bench) == nil)
        try bench.engine.undo(undo.operation.id)
        #expect(try bench.engine.fetch(MealEntry.self).count == 1 && habit(bench)?.timesConfirmed == 2)
    }

    @Test func takingBackTheNewestEntryUnlearnsOnlyThatOne() throws {
        let bench = Workbench()
        try bench.commit(try confirmation(bench, fish()).preview(with: bench.editor))
        let second = try bench.commit(try confirmation(bench, fish()).preview(with: bench.editor))
        try bench.engine.undo(second.operation.id)
        #expect(try habit(bench)?.timesConfirmed == 1)
    }

    /// Forgotten in Settings, and learned again before the person changes their mind. There is nothing left to bring back.
    @Test func aForgottenHabitThatWasLearnedAgainStaysAsItIs() throws {
        let bench = Workbench()
        try bench.commit(try confirmation(bench, fish()).preview(with: bench.editor))
        var forget = DiaryTransaction(action: .forgetHabit)
        try forget.delete(#require(try bench.engine.fetch(FoodHabit.self).first))
        try bench.engine.apply(forget)
        try bench.commit(try confirmation(bench, fish()).preview(with: bench.editor))
        #expect(throws: StoreError.self) { try bench.engine.undo(forget.operationID) }
        #expect(try habit(bench)?.timesConfirmed == 1)
    }

    /// "Борщ 300 г" was estimated from what a borscht usually holds. That is no borscht this person knows.
    @Test func anEstimatedDishIsNotLearnedAsTheOwnFood() throws {
        let bench = Workbench()
        var dish = fish()
        (dish.barcode, dish.source, dish.energyRange) = (nil, FoodSource(kind: .estimate), 100...180)
        try bench.commit(try confirmation(bench, dish).preview(with: bench.editor))
        #expect(try bench.engine.fetch(MealEntry.self).count == 1 && habit(bench) == nil)
    }

    /// 200 g is the usual amount. A photo that looks like 250 g says nothing about it, and neither does an open amount.
    @Test func anAmountJudgedFromAPictureIsNotTheUsualOne() throws {
        let bench = Workbench()
        func log(_ part: MealComponent) throws {
            try bench.commit(try EntryConfirmation(
                meal: Sample.meal([part], at: bench.clock.now, state: .proposed), isPlan: false, operationID: UUID(), phrases: [part.id: "рибка"]
            ).preview(with: bench.editor))
        }
        let seen = QuantityEvidence(.visualEstimate)
        for _ in 0..<2 { try log(MealComponent(food: fish(), quantity: EnteredQuantity(250, .gram), evidence: seen)) }
        #expect(try habit(bench)?.isRecurring == true && habit(bench)?.usualQuantity == nil)
        for _ in 0..<2 { try log(MealComponent(food: fish(), quantity: EnteredQuantity(200, .gram))) }
        try log(MealComponent(food: fish(), quantity: EnteredQuantity(250, .gram), evidence: seen))
        try log(MealComponent(food: fish(), portion: .unknown(for: fish())))
        #expect(try habit(bench)?.usualQuantity?.value == 200)
    }

    private func habit(_ bench: Workbench) throws -> FoodHabit? { try bench.engine.fetch(FoodHabit.self).first?.value }

    /// The same entry can be confirmed once more after it was taken back.
    @Test func anUndoneEntryCanBeConfirmedAgain() throws {
        let bench = Workbench(), draftID = try keepDraft(bench)
        let entry = confirmation(bench, fish(), draftID: draftID)
        let first = try bench.commit(try entry.preview(with: bench.editor))
        try bench.engine.undo(first.operation.id)
        try bench.commit(try entry.preview(with: bench.editor))
        #expect(try bench.engine.fetch(MealEntry.self).count == 1)
    }

    /// A newer label updates the saved product. What was eaten earlier keeps its numbers.
    @Test func aNewerLabelUpdatesTheProductAndNotThePast() throws {
        let bench = Workbench()
        let old = confirmation(bench, fish(), keeps: true)
        try bench.commit(try old.preview(with: bench.editor))
        var changed = fish(kcal: 145)
        changed.id = UUID()
        try bench.commit(try confirmation(bench, changed, keeps: true).preview(with: bench.editor))
        let library = try bench.engine.fetch(FoodItem.self)
        #expect(library.count == 1)
        #expect(library.first?.value.snapshot.nutrients[.energy]?.value == 145)
        #expect(try bench.meal(old.meal.id).totals[.energy].completeValue == 260)
    }

    @Test func aProductCanBeKeptWithoutEatingIt() throws {
        let bench = Workbench()
        let transaction = try #require(try bench.editor.keep([fish()], operationID: UUID()))
        try bench.engine.apply(transaction)
        #expect(try bench.engine.fetch(FoodItem.self).count == 1)
        #expect(try bench.engine.fetch(MealEntry.self).isEmpty)
        // Scanning the same pack again finds nothing new to keep.
        let saved = try #require(try bench.engine.fetch(FoodItem.self).first?.value.snapshot)
        #expect(try bench.editor.keep([saved], operationID: UUID()) == nil)
    }

    /// Marking a day complete, taking it back and marking it again.
    @Test func aRecordWithAFixedIdentityCanComeBack() throws {
        let bench = Workbench(), day = bench.calendar.localDate(of: bench.clock.now)
        func mark() throws -> TransactionReceipt {
            var transaction = DiaryTransaction(action: .reviewDay)
            try transaction.create(DayReview(date: day, intakeComplete: true))
            return try bench.engine.apply(transaction)
        }
        try bench.engine.undo(try mark().operation.id)
        let again = try mark()
        #expect(try bench.engine.find(DayReview.self, DayReview.id(for: day))?.value.intakeComplete == true)
        #expect(throws: StoreError.self) { try mark() }
        try bench.engine.undo(again.operation.id)
        #expect(try bench.engine.find(DayReview.self, DayReview.id(for: day)) == nil)
    }
}
