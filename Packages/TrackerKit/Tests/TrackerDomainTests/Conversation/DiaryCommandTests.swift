import Foundation
import Testing
@testable import TrackerDomain

/// Changes that touch two records are one operation: they are stored together and undone together.
@Suite struct DiaryCommandTests {
    private let bench = Workbench(now: at("2026-12-21", "14:00"))
    private let bass = Sample.food("Сібас на грилі", [124, "23.6", "2.6", 0])
    private let rice = Sample.food("Рис", [130, 3, 0, 28])

    private func apply(_ command: DiaryCommand) throws -> TransactionReceipt {
        try bench.commit(try command.preview(with: bench.editor, operationID: UUID()))
    }

    private func states() throws -> [MealState] {
        try bench.engine.fetch(MealEntry.self).map(\.value).sorted { $0.instant < $1.instant }.map(\.state)
    }

    private func version(_ meal: MealEntry) throws -> RecordVersion {
        RecordVersion(try #require(try bench.engine.find(MealEntry.self, meal.id)))
    }

    /// Half of the fish goes home for dinner.
    @Test func dividingKeepsTheWhole() throws {
        let lunch = try bench.log([
            MealComponent(food: bass, quantity: EnteredQuantity(180, .gram)), MealComponent(food: rice, quantity: EnteredQuantity(100, .gram)),
        ], at: at("2026-12-21", "13:00"))
        let half = MealComponent(id: lunch.components[0].id, food: bass, quantity: EnteredQuantity(90, .gram))
        let later = Sample.meal([MealComponent(food: bass, quantity: EnteredQuantity(90, .gram))], at: at("2026-12-21", "19:00"), slot: .dinner)
        let command = DiaryCommand.divide(meal: try version(lunch), kept: [half, lunch.components[1]], later: later, isEaten: false)
        #expect(command.mealID == lunch.id)
        let before = try bench.energy(.day, "2026-12-21")
        let receipt = try apply(command)
        #expect(try bench.energy(.day, "2026-12-21") == "241.6")
        #expect(try states() == [.consumed, .planned])
        try bench.engine.undo(receipt.operation.id)
        #expect(try bench.energy(.day, "2026-12-21") == before)
        #expect(try states().filter { $0 != .voided } == [.consumed])
    }

    /// The salmon of a planned dinner was eaten, and the potatoes are for tomorrow.
    @Test func dividingAPlanCountsWhatWasEaten() throws {
        bench.clock.now = at("2026-12-21", "20:00")
        let dinner = try bench.log([
            MealComponent(food: bass, quantity: EnteredQuantity(180, .gram)), MealComponent(food: rice, quantity: EnteredQuantity(100, .gram)),
        ], at: at("2026-12-21", "19:00"), slot: .dinner, state: .planned)
        let later = Sample.meal([MealComponent(food: rice, quantity: EnteredQuantity(100, .gram))], at: at("2026-12-22", "19:00"), slot: .dinner)
        let receipt = try apply(.divide(meal: try version(dinner), kept: [dinner.components[0]], later: later, isEaten: true))
        #expect(try states() == [.consumed, .planned])
        #expect(try bench.energy(.day, "2026-12-21") == "223.2")
        try bench.engine.undo(receipt.operation.id)
        #expect(try states().filter { $0 != .voided } == [.planned])
        #expect(try bench.energy(.day, "2026-12-21") == nil)
    }

    /// Half was drunk and half is planned. When the plan is poured out, nothing of the shake is left.
    @Test func pouringOutTheRestSkipsItsPlan() throws {
        let shake = Sample.shake(createdAt: bench.clock.now)
        var transaction = DiaryTransaction(action: .createBatch)
        try transaction.create(shake)
        try bench.engine.apply(transaction)
        try bench.log([DiaryEditor.component(of: shake, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))], at: at("2026-12-21", "13:00"))
        let plan = try bench.log(
            [DiaryEditor.component(of: shake, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))], at: at("2026-12-22", "08:30"), state: .planned
        )
        let batch = RecordVersion(try #require(try bench.engine.find(Batch.self, shake.id)))
        let receipt = try apply(.discard(batch: batch, Rational(1, 2), .leftover, plan: try version(plan)))
        #expect(try states() == [.consumed, .skipped])
        #expect(try bench.engine.find(Batch.self, shake.id)?.value.discards.map(\.fraction) == [Rational(1, 2)])
        #expect(throws: DiaryError.self) {
            try bench.editor.add(
                Sample.meal([DiaryEditor.component(of: shake, EnteredQuantity(1, .batch, fraction: Rational(1, 4)))], at: bench.clock.now), as: .consumed
            )
        }
        try bench.engine.undo(receipt.operation.id)
        #expect(try states() == [.consumed, .planned])
        #expect(try bench.engine.find(Batch.self, shake.id)?.value.discards.isEmpty == true)
    }

    /// The entry was edited somewhere else since it was shown.
    @Test func anOlderVersionIsRefused() throws {
        let lunch = try bench.log([MealComponent(food: bass, quantity: EnteredQuantity(180, .gram))], at: at("2026-12-21", "13:00"))
        let seen = try version(lunch), id = lunch.components[0].id
        _ = try apply(.setQuantity(meal: seen, componentID: id, EnteredQuantity(150, .gram)))
        let later = Sample.meal([MealComponent(food: bass, quantity: EnteredQuantity(90, .gram))], at: at("2026-12-21", "19:00"), slot: .dinner)
        #expect(throws: (any Error).self) {
            try apply(.divide(meal: seen, kept: [MealComponent(id: id, food: bass, quantity: EnteredQuantity(90, .gram))], later: later, isEaten: false))
        }
        #expect(try bench.engine.fetch(MealEntry.self).count == 1, "Nothing is stored by halves")
    }

    // MARK: "Is it the same bread?"

    @Test(arguments: [("так, ті самі", false), ("та сама", false), ("ні, ще", true), ("ще одна", nil), ("інший", true), ("no, more", true), ("same", false)])
    func theQuestionAboutARepeatTakesWords(_ text: String, _ isMore: Bool?) throws {
        let bread = MealComponent(food: rice, quantity: EnteredQuantity(60, .gram)), fish = MealComponent(food: bass, quantity: EnteredQuantity(180, .gram))
        let proposal = ChangeProposal(
            command: .confirmPlan(meal: RecordVersion(id: UUID(), revision: 1), components: [fish, bread], at: nil, slot: nil), possibleRepeats: [bread]
        )
        let answered = proposal.answeringRepeat(with: text)
        guard let isMore else {
            #expect(answered == nil)
            return
        }
        #expect(answered?.possibleRepeats.isEmpty == true)
        guard case .confirmPlan(_, let components, _, _)? = answered?.command else {
            Issue.record("The plan is gone")
            return
        }
        #expect(components == (isMore ? [fish, bread] : [fish]))
    }
}
