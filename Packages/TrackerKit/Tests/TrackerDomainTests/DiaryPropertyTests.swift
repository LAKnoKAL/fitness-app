import Foundation
import Testing
@testable import TrackerDomain

/// Random sequences of everything a person can do with food. Whatever happens, the day holds what a plain recount of the
/// entries says, a preview tells exactly what comes, a batch never gives more than the whole, and an undo brings back the
/// exact diary from before. A seed always gives the same sequence.
@Suite struct DiaryPropertyTests {
    private enum Step: CaseIterable {
        case log, plan, amount, remove, move, void, confirm, split, takeRest, editBatch, discard, undo, undoOlder
    }

    private static let foods = [Sample.fish, Sample.powder, Sample.milk]
    private static let days = ["2026-12-19", "2026-12-20", "2026-12-21", "2026-12-22"]
    private static let period = DayRange(start: day("2026-12-18"), end: day("2026-12-24"))

    /// The last ones break a batch when an undo asks nobody: more than the whole, another recipe, no batch at all.
    private static let seeds: [UInt64] = Array(1...20) + [116, 242, 43, 264, 53, 188]

    @Test(arguments: seeds)
    func anySequenceKeepsTheDiaryHonest(seed: UInt64) throws {
        var random = PillBench.Random(seed: seed)
        let bench = Workbench(now: at("2026-12-21", "20:00"))
        var operations: [UUID] = []
        /// Identities are new in every run. The order in which things were made is not, so a seed repeats its sequence.
        var made: [UUID] = []
        func inOrder<Value: DiaryRecord>(_ records: [Versioned<Value>]) -> [Versioned<Value>] {
            for record in records where !made.contains(record.id) { made.append(record.id) }
            return records.sorted { made.firstIndex(of: $0.id)! < made.firstIndex(of: $1.id)! }
        }

        func component() -> MealComponent {
            let food = Self.foods.randomElement(using: &random)!
            // One amount in eight is unknown.
            if Int.random(in: 0..<8, using: &random) == 0 { return MealComponent(food: food, portion: .unknown(for: food)) }
            return MealComponent(food: food, quantity: EnteredQuantity(Rational(Int.random(in: 1...400, using: &random)), food.basis.unit))
        }
        func moment() -> Date { at(Self.days.randomElement(using: &random)!, ["08:00", "13:00", "23:59"].randomElement(using: &random)!) }
        func meal(where isWanted: (MealEntry) -> Bool) throws -> Versioned<MealEntry>? {
            try inOrder(bench.engine.fetch(MealEntry.self)).filter { isWanted($0.value) }.randomElement(using: &random)
        }
        func isShared(_ meal: MealEntry) -> Bool { meal.components.contains { $0.link?.batchID != nil } }

        func change(_ step: Step) throws -> ChangePreview? {
            let editor = bench.editor
            switch step {
            case .log, .plan:
                let parts = (0..<Int.random(in: 1...3, using: &random)).map { _ in component() }
                return try editor.add(Sample.meal(parts, at: moment(), state: .draft), as: step == .log ? .consumed : .planned)
            case .amount:
                guard let meal = try meal(where: { !isShared($0) && !$0.components.isEmpty }) else { return nil }
                let part = meal.value.components.randomElement(using: &random)!
                let amount = EnteredQuantity(Rational(Int.random(in: 1...400, using: &random)), part.food.basis.unit)
                return try editor.setPortion(mealID: meal.id, componentID: part.id, to: amount)
            case .remove:
                guard let meal = try meal(where: { $0.components.count > 1 }) else { return nil }
                return try editor.removeComponent(mealID: meal.id, componentID: meal.value.components.randomElement(using: &random)!.id)
            case .move:
                guard let meal = try meal(where: { _ in true }) else { return nil }
                return try editor.move(mealID: meal.id, to: moment(), slot: MealSlot.allCases.randomElement(using: &random)!)
            case .void:
                guard let meal = try meal(where: { $0.state != .voided }) else { return nil }
                return try editor.setState(mealID: meal.id, to: .voided)
            case .confirm:
                guard let meal = try meal(where: { $0.state == .planned }) else { return nil }
                return try editor.confirmPlan(mealID: meal.id)
            case .split:
                guard let meal = try meal(where: { !isShared($0) && [.consumed, .planned].contains($0.state) }) else { return nil }
                let rest = Bool.random(using: &random) ? PortionSplit.Rest(instant: moment(), slot: .snack) : nil
                return try editor.split(mealID: meal.id, into: PortionSplit(eaten: [Rational(1, 2), Rational(1, 3), 1].randomElement(using: &random)!, rest: rest))
            case .takeRest:
                guard let batch = try inOrder(bench.engine.fetch(Batch.self)).randomElement(using: &random) else { return nil }
                // Half of the whole, whether that much is left or not.
                let portion = DiaryEditor.component(of: batch.value, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))
                return try editor.add(Sample.meal([portion], at: moment(), state: .draft), as: .consumed)
            case .editBatch, .discard:
                guard let batch = try inOrder(bench.engine.fetch(Batch.self)).randomElement(using: &random) else { return nil }
                if step == .discard { return try editor.discard(batchID: batch.id, fraction: Rational(1, 4), reason: .spoiled, expecting: batch.revision) }
                var edited = batch.value
                edited.ingredients.append(component())
                return try editor.editBatch(edited, expecting: batch.revision)
            case .undo, .undoOlder: return nil
            }
        }

        var accepted = 0
        for number in 0..<60 {
            let step = Step.allCases.randomElement(using: &random)!
            let before = try contents(bench)
            do {
                if step == .undo || step == .undoOlder {
                    guard let target = step == .undo ? operations.last : operations.randomElement(using: &random) else { continue }
                    try bench.engine.undo(target)
                    operations.removeAll { $0 == target }
                } else {
                    guard let preview = try change(step) else { continue }
                    try bench.commit(preview)
                    operations.append(preview.transaction.operationID)
                    // What the review promised is what the diary says now.
                    let ledger = try ledger(bench)
                    for impact in preview.days { #expect(ledger.days.first { $0.date == impact.date }?.totals == impact.after, "seed \(seed), step \(number) \(step)") }
                    // Taking it back at once leaves no trace, and the change can be made again.
                    if number % 5 == 0 {
                        let undo = UUID()
                        try bench.engine.undo(preview.transaction.operationID, as: undo)
                        #expect(try contents(bench) == before, "seed \(seed), step \(number) \(step)")
                        try bench.engine.undo(undo)
                    }
                }
                accepted += 1
            } catch is DiaryError {
                #expect(try contents(bench) == before, "A refused change leaves nothing behind")
            } catch is StoreError {
                #expect(try contents(bench) == before, "A refused undo leaves nothing behind")
            }
            // No step makes more than one of each.
            _ = (inOrder(try bench.engine.fetch(MealEntry.self)), inOrder(try bench.engine.fetch(Batch.self)))
            try check(bench, "seed \(seed), step \(number) \(step)")
        }
        #expect(accepted > 20)
    }

    private struct Contents: Equatable {
        let meals: [UUID: MealEntry], batches: [UUID: Batch]
    }

    private func contents(_ bench: Workbench) throws -> Contents {
        Contents(
            meals: Dictionary(uniqueKeysWithValues: try bench.engine.fetch(MealEntry.self).map { ($0.id, $0.value) }),
            batches: Dictionary(uniqueKeysWithValues: try bench.engine.fetch(Batch.self).map { ($0.id, $0.value) })
        )
    }

    private func ledger(_ bench: Workbench) throws -> IntakeLedger {
        IntakeLedger(range: Self.period, calendar: bench.calendar, meals: try bench.engine.fetch(MealEntry.self).map(\.value), reviews: [])
    }

    private func check(_ bench: Workbench, _ note: String) throws {
        let meals = try bench.engine.fetch(MealEntry.self).map(\.value)
        // The recount knows nothing of the app's own sums.
        var energy: Rational = 0, unknown = 0
        for component in meals.filter({ $0.state == .consumed }).flatMap(\.components) {
            guard let amount = component.portion.resolved?.amount, let stated = component.food.nutrients[.energy] else {
                unknown += 1
                continue
            }
            energy += stated.value * amount / component.food.basis.amount
            if stated.isPartial { unknown += 1 }
        }
        let total = try ledger(bench).days.map { $0.totals[.energy] }.reduce(.empty, +)
        #expect(total.known == energy, "\(note)")
        #expect((total.unknownCount > 0) == (unknown > 0), "\(note)")

        for batch in try bench.engine.fetch(Batch.self).map(\.value) {
            let ledger = BatchLedger(batch: batch, meals: meals)
            let eaten = meals.filter { $0.state == .consumed }.flatMap(\.components).filter { $0.link?.batchID == batch.id }
                .compactMap { $0.portion.resolved?.amount }.sum()
            #expect(eaten <= 1, "More than the whole was eaten. \(note)")
            #expect(!ledger.available.isNegative, "\(note)")
            // Every portion is a share of the batch as it is now, so the parts add up to the whole.
            for portion in meals.filter({ $0.state == .consumed || $0.state == .planned }).flatMap(\.components)
            where portion.link?.batchID == batch.id {
                #expect(portion.food.nutrients == batch.snapshot.nutrients, "A portion of another recipe. \(note)")
            }
        }
        for link in meals.filter({ $0.state != .voided }).flatMap(\.components).compactMap({ $0.link?.batchID }) {
            #expect(try bench.engine.find(Batch.self, link) != nil, "A portion without its batch. \(note)")
        }
    }
}
