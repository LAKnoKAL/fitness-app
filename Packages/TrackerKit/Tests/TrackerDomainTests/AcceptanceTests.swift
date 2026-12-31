import Foundation
import Testing
@testable import TrackerDomain

/// The numeric cases supplied in `acceptance.json`, run through the real diary types.
@Suite struct AcceptanceTests {
    let fixtures: Acceptance

    init() throws { fixtures = try Acceptance.load() }

    private let core: [NutrientID] = [.energy, .protein, .fat, .carbohydrate]

    private func component(_ item: Acceptance.Item) -> MealComponent {
        let unit: MeasureUnit = item.unit == "batch" ? .batch : MeasureUnit(rawValue: item.unit)!
        return MealComponent(
            food: Sample.food("fixture", item.per, basis: Measure(item.basis, unit)),
            quantity: EnteredQuantity(item.amount, unit, fraction: item.share)
        )
    }

    @Test func nutritionCases() throws {
        #expect(fixtures.nutrition.count == 9)
        for row in fixtures.nutrition {
            var totals = NutrientTotals()
            let components = row.items.map(component)
            for component in components { totals.add(component.contribution) }
            #expect(core.map { totals[$0].completeValue } == row.expected, "\(row.id)")
            if let display = row.display {
                let shown = zip(core, [0, 1, 1, 1]).map { totals[$0].known.rounded(places: $1) }
                #expect(shown == display, "\(row.id) display")
            }
            guard let parts = row.consumed_parts, let expected = row.expected_parts else { continue }
            let batch = Batch(name: row.name, createdAt: at("2026-12-20", "18:00"), zoneID: "Europe/Kyiv",
                              ingredients: components)
            let meals = parts.enumerated().map { index, part in
                Sample.meal([DiaryEditor.component(of: batch, EnteredQuantity(1, .batch, fraction: Rational(part[0], part[1])))],
                            at: at("2026-12-20", "19:00").addingTimeInterval(Double(index) * 86_400))
            }
            for (meal, values) in zip(meals, expected) {
                #expect(core.map { meal.totals[$0].completeValue } == values, "\(row.id) part")
            }
            let available = row.available_fraction.map { Rational($0[0], $0[1]) } ?? 0
            #expect(BatchLedger(batch: batch, meals: meals).available == available, "\(row.id) available")
        }
    }

    @Test func energyCases() throws {
        #expect(fixtures.energy.count == 5)
        for row in fixtures.energy {
            let coverage: MetricCoverage = row.usable ? .usable : .partial
            let burn = EnergyMath.burn(
                resting: MetricReading(value: row.rest, coverage: coverage),
                active: MetricReading(value: row.active, coverage: coverage)
            )
            #expect(burn == row.burn, "\(row.id) burn")
            #expect(EnergyMath.balance(intake: row.intake, burn: burn) == row.balance, "\(row.id) balance")
            #expect(EnergyMath.remaining(target: row.target, intake: row.intake) == row.remaining, "\(row.id)")
        }
    }

    @Test func restingCases() throws {
        for row in fixtures.resting {
            let coefficient = try #require(RestingEstimate.Coefficient(rawValue: row.coefficient))
            #expect(RestingEstimate.kilocaloriesPerDay(
                kilograms: row.kg, centimeters: row.cm, years: row.years, coefficient: coefficient
            ) == row.expected, "\(row.id)")
        }
    }

    @Test func goalCases() throws {
        for row in fixtures.goals {
            // Months of the matching length, so the fixture's day numbers are real dates.
            let start = switch row.days {
            case 7: day("2026-12-21")
            case 29: day("2024-02-01")
            default: day("2026-12-01")
            }
            let period: ReportPeriod = row.days == 7 ? .week : .month
            let range = kyiv.range(period, containing: start)
            #expect(range.count == row.days)
            let base = GoalRevision(metric: .energyIntake, period: .day, target: GoalTarget(.atMost, row.daily),
                                    effectiveFrom: start.adding(days: -100), createdAt: at("2023-01-01", "10:00"))
            var overrides = row.special.map { number, value in
                GoalOverride(metric: .energyIntake, period: .day, start: start.adding(days: Int(number)! - 1),
                             target: GoalTarget(.atMost, value))
            }
            if let explicit = row.override {
                overrides.append(GoalOverride(metric: .energyIntake, period: period, start: start,
                                              target: GoalTarget(.atMost, explicit)))
            }
            let target = GoalBook(revisions: [base], overrides: overrides)
                .periodTarget(.energyIntake, period: period, range: range)
            #expect(target.rolled?.value == row.rolled, "\(row.id) rolled")
            #expect(target.effective?.value == row.effective, "\(row.id) effective")
        }
    }

    @Test func reportIntakeCases() throws {
        for row in fixtures.reports {
            let start = day("2026-12-21")
            let range = DayRange(start: start, end: start.adding(days: row.intake.count))
            var meals: [MealEntry] = []
            var reviews: [DayReview] = []
            for (offset, value) in row.intake.enumerated() {
                let date = start.adding(days: offset)
                if let value {
                    let food = Sample.food("Їжа", [value, nil, nil, nil], basis: Measure(1, .serving))
                    meals.append(Sample.meal([MealComponent(food: food, quantity: EnteredQuantity(1, .serving))],
                                             at: at(date.iso, "13:00")))
                }
                if row.complete[offset] { reviews.append(DayReview(date: date, intakeComplete: true)) }
            }
            let ledger = IntakeLedger(range: range, calendar: kyiv, meals: meals, reviews: reviews)
            #expect(ledger.energy == row.actual, "\(row.id) actual")
            #expect(ledger.completeDayMean == row.complete_mean, "\(row.id) mean")
            let pairs = zip(ledger.days, row.burn).compactMap { intake, burn -> Rational? in
                intake.isComplete ? EnergyMath.balance(intake: intake.energy, burn: burn) : nil
            }
            #expect(pairs.count == row.paired, "\(row.id) paired")
            #expect((pairs.isEmpty ? nil : pairs.sum()) == row.balance, "\(row.id) balance")
        }
    }
}
