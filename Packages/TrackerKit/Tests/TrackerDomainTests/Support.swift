import Foundation
import Testing
@testable import TrackerDomain

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: data(name))
    }
}

/// Rationals written as JSON numbers in the supplied fixtures.
struct Acceptance: Decodable {
    struct Item: Decodable {
        let basis: Rational, unit: String, per: [Rational?], amount: Rational, fraction: [Int]?
        var share: Rational { fraction.map { Rational($0[0], $0[1]) } ?? 1 }
    }
    struct Nutrition: Decodable {
        let id: String, name: String, items: [Item], expected: [Rational?]
        let display: [Rational]?, consumed_parts: [[Int]]?, expected_parts: [[Rational?]]?, available_fraction: [Int]?
    }
    struct Energy: Decodable {
        let id: String, rest: Rational?, active: Rational?, workout_included: Rational, steps: Rational
        let intake: Rational, target: Rational, usable: Bool, burn: Rational?, balance: Rational?, remaining: Rational
    }
    struct Resting: Decodable {
        let id: String, kg: Rational, cm: Rational, years: Int, coefficient: Int, expected: Rational
    }
    struct Report: Decodable {
        let id: String, intake: [Rational?], complete: [Bool], burn: [Rational?]
        let actual: Rational?, complete_mean: Rational?, paired: Int, balance: Rational?
    }
    struct Goal: Decodable {
        let id: String, days: Int, daily: Rational, special: [String: Rational]
        let override: Rational?, rolled: Rational, effective: Rational
    }
    struct Doses: Decodable {
        struct Expected: Decodable { let taken: Int, partial: Int, skipped: Int, unlogged: Int, ratio: Rational? }
        let id: String, due: [String], actions: [[String]], expected: Expected
    }
    struct VitaminD: Decodable {
        struct Supplement: Decodable {
            let per_serving: Rational, unit: String, serving_units: Rational, taken_units: Rational
        }
        let id: String, food_ug: Rational?, supplements: [Supplement], expected_known_ug: Rational, partial: Bool
    }

    let nutrition: [Nutrition], energy: [Energy], resting: [Resting], reports: [Report], goals: [Goal]
    let doses: [Doses], vitamin_d: [VitaminD]

    static func load() throws -> Acceptance { try Fixture.decode(Acceptance.self, "acceptance.json") }
}

let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv", weekStart: .monday)

func day(_ iso: String) -> LocalDate { LocalDate(iso: iso)! }

func at(_ iso: String, _ time: String, _ calendar: ReportingCalendar = kyiv) -> Date {
    calendar.instant(on: day(iso), at: LocalTime(text: time)!)
}

/// Clock a test can move by hand.
final class TestClock: TimeSource, @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

struct Workbench {
    let backend = InMemoryBackend()
    let clock: TestClock
    let engine: StoreEngine
    var calendar = kyiv

    init(now: Date = at("2026-12-21", "20:00")) {
        clock = TestClock(now)
        engine = StoreEngine(backend: backend, clock: clock)
    }

    var editor: DiaryEditor { DiaryEditor(reader: engine, calendar: calendar, clock: clock) }

    @discardableResult
    func commit(_ preview: ChangePreview) throws -> TransactionReceipt { try engine.apply(preview.transaction) }

    func ledger(_ period: ReportPeriod, _ iso: String) throws -> IntakeLedger {
        let range = calendar.range(period, containing: day(iso))
        return IntakeLedger(
            range: range, calendar: calendar,
            meals: try engine.fetch(MealEntry.self, RecordQuery(instants: calendar.interval(of: range))).map(\.value),
            reviews: try engine.fetch(DayReview.self).map(\.value)
        )
    }

    func energy(_ period: ReportPeriod, _ iso: String) throws -> Rational? { try ledger(period, iso).energy }
}

enum Sample {
    static func food(
        _ name: String, _ per: [Rational?], basis: Measure = .per100g, packaging: Packaging = .none
    ) -> FoodSnapshot {
        FoodSnapshot(
            name: name, basis: basis,
            nutrients: NutrientVector(energy: per[0], protein: per[1], fat: per[2], carbohydrate: per[3]),
            packaging: packaging
        )
    }

    static let fish = food("Риба в томатному соусі", [130, "5.2", "8.1", "8.3"], packaging: Packaging(netWeight: 500))
    static let powder = food("Протеїн", [375, 72, "5.8", "6.1"])
    static let milk = food("Молоко безлактозне 0,2%", [36, "3.4", "0.2", 5], basis: .per100ml)

    static func meal(
        _ components: [MealComponent], at instant: Date, slot: MealSlot = .lunch, state: MealState = .consumed,
        title: String? = nil
    ) -> MealEntry {
        MealEntry(title: title, slot: slot, state: state, instant: instant, zoneID: "Europe/Kyiv", components: components)
    }

    static func shake(createdAt: Date) -> Batch {
        Batch(name: "Протеїновий коктейль", createdAt: createdAt, zoneID: "Europe/Kyiv", ingredients: [
            MealComponent(food: powder, quantity: EnteredQuantity(40, .gram)),
            MealComponent(food: milk, quantity: EnteredQuantity(500, .milliliter)),
        ])
    }
}
