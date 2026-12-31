import Foundation
import Testing
@testable import TrackerDomain

/// P01-P03 and V01-V02 from `acceptance.json`, run through real records.
@Suite struct DoseAcceptanceTests {
    let fixtures: Acceptance

    init() throws { fixtures = try Acceptance.load() }

    @Test func doseCases() throws {
        #expect(fixtures.doses.map(\.id) == ["P01", "P02", "P03"])
        for row in fixtures.doses {
            let bench = PillBench("2026-12-21", "06:00")
            let product = try bench.product(stock: 50)
            // Fixture names in time order, two tablets each.
            let times = Array(["08:00", "10:00", "12:00", "14:00"].prefix(row.due.count))
            if !row.due.isEmpty { _ = try bench.schedule(bench.plan(times, units: 2), for: product) }
            bench.go("2026-12-21", "20:00")
            let planned = Dictionary(uniqueKeysWithValues: zip(row.due, try bench.doses("2026-12-21")))
            #expect(planned.count == row.due.count, "\(row.id)")

            var receipts: [String: UUID] = [:]
            var used: Rational = 0
            for action in row.actions {
                let recorder = bench.recorder
                guard let dose = planned[action[0]] else {
                    #expect(action[1] == "prn")
                    try bench.apply(try recorder.recordAsNeeded(product.id, units: 1, operationID: UUID()))
                    used += 1
                    continue
                }
                let transaction: DiaryTransaction?
                switch action[1] {
                case "taken": transaction = try recorder.record(.taken(), for: dose.id)
                case "partial": transaction = try recorder.record(.taken(units: 1), for: dose.id)
                case "skipped": transaction = try recorder.record(.skipped, for: dose.id)
                case "snoozed":
                    transaction = try bench.recorder.snooze(dose.id, until: bench.clock.now.addingTimeInterval(900))
                case "undo":
                    try bench.engine.undo(try #require(receipts[action[0]]))
                    used -= 2
                    continue
                default:
                    Issue.record("Unknown action \(action[1])")
                    continue
                }
                guard let receipt = try bench.apply(transaction) else { continue }
                receipts[action[0]] = receipt.operation.id
                if action[1] == "taken" { used += 2 }
                if action[1] == "partial" { used += 1 }
            }

            let report = try bench.adherence("2026-12-21")
            #expect(report.combined == AdherenceCounts(
                taken: row.expected.taken, partial: row.expected.partial, skipped: row.expected.skipped,
                unlogged: row.expected.unlogged
            ), "\(row.id)")
            #expect(report.combined.ratio == row.expected.ratio, "\(row.id) ratio")
            #expect(try bench.stock(product) == 50 - used, "\(row.id) stock")
        }
    }

    @Test func vitaminDCases() throws {
        #expect(fixtures.vitamin_d.map(\.id) == ["V01", "V02"])
        for row in fixtures.vitamin_d {
            let bench = PillBench("2026-12-21", "08:00")
            for (index, supplement) in row.supplements.enumerated() {
                let unit: NutrientUnit = supplement.unit == "IU" ? .iu : .ug
                let product = try bench.product("Вітамін D \(index)", category: .supplement, panel: IngredientPanel(
                    servingUnits: supplement.serving_units,
                    lines: [IngredientLine(.vitaminD, StatedAmount(supplement.per_serving, unit))]
                ))
                try bench.apply(try bench.recorder.recordAsNeeded(
                    product.id, units: supplement.taken_units, operationID: UUID()
                ))
            }
            var food = Sample.food("Їжа", [100, nil, nil, nil], basis: Measure(1, .serving))
            food = FoodSnapshot(name: food.name, basis: food.basis, nutrients: {
                var nutrients = food.nutrients
                nutrients[.vitaminD] = row.food_ug.map { NutrientAmount($0) }
                return nutrients
            }())
            let meal = Sample.meal([MealComponent(food: food, quantity: EnteredQuantity(1, .serving))],
                                   at: at("2026-12-21", "13:00"))
            let amount = try bench.intake("2026-12-21", food: [meal])[.vitaminD]
            #expect(amount.combined.known == row.expected_known_ug, "\(row.id)")
            #expect((amount.combined.coverage == .partial) == row.partial, "\(row.id) coverage")
            #expect(amount.combined.completeValue == (row.partial ? nil : row.expected_known_ug), "\(row.id)")
            #expect(amount.food.knownValue == row.food_ug, "\(row.id) food")
        }
    }
}
