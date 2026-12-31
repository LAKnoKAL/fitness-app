import Foundation
import Testing
@testable import TrackerDomain

/// Repeatable randomness, so a failing seed can be run again.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: Int) { state = UInt64(bitPattern: Int64(seed)) &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Stand-in for a record kind whose real type the transfer module does not know.
protocol OtherKind: Sendable { static var kind: RecordKind { get } }

struct OtherRecord<Kind: OtherKind>: DiaryRecord {
    static var kind: RecordKind { Kind.kind }
    var id = UUID()
    var text: String
    var instant: Date?
    var owner: UUID?
    var links: Set<UUID> = []
    /// A number the archive must not reformat.
    var measured = 0.1 + 0.2

    var index: RecordIndex { RecordIndex(instant: instant, group: owner, links: links) }
}

enum DraftKind: OtherKind { static let kind = RecordKind.draft }
enum MessageKind: OtherKind { static let kind = RecordKind.message }

extension Workbench {
    func save<R: DiaryRecord>(_ records: R...) throws {
        var transaction = DiaryTransaction(action: .editMeal)
        for record in records { try transaction.create(record) }
        try engine.apply(transaction)
    }

    func change<R: DiaryRecord>(_ type: R.Type, _ id: UUID, _ edit: (inout R) -> Void) throws {
        let current = try #require(try engine.find(type, id))
        var value = current.value
        edit(&value)
        var transaction = DiaryTransaction(action: .editMeal)
        try transaction.update(value, expecting: current.revision)
        try engine.apply(transaction)
    }

    func remove<R: DiaryRecord>(_ type: R.Type, _ id: UUID) throws {
        var transaction = DiaryTransaction(action: .editMeal)
        try transaction.delete(#require(try engine.find(type, id)))
        try engine.apply(transaction)
    }

    func export(_ sections: Set<ArchiveSection> = Set(ArchiveSection.allCases)) throws -> DiaryArchive {
        try DiaryArchive(exporting: sections, from: engine, calendar: calendar, at: clock.now)
    }

    func preview(_ file: Data) throws -> ImportPreview {
        try ImportPreview(of: DiaryArchive(reading: file), against: engine, calendar: calendar)
    }

    @discardableResult
    func importing(
        _ file: Data, _ choices: [RecordKey: ImportChoice] = [:], reminding: Bool = false
    ) throws -> TransactionReceipt? {
        try preview(file).transaction(choices, remindingHere: reminding, at: clock.now, in: calendar.zone).map { try engine.apply($0) }
    }

    /// Payload bytes of every record, by identity.
    func payloads(includeDeleted: Bool = false) throws -> [RecordKey: Data] {
        var found: [RecordKey: Data] = [:]
        for kind in RecordKind.allCases {
            for envelope in try engine.envelopes(of: kind, includeDeleted: includeDeleted) {
                found[envelope.key] = envelope.payload
            }
        }
        return found
    }

    var goals: GoalBook {
        get throws {
            GoalBook(revisions: try engine.fetch(GoalRevision.self).map(\.value),
                     overrides: try engine.fetch(GoalOverride.self).map(\.value))
        }
    }
}

extension ImportPreview {
    func status(of id: UUID) -> Status? { items.first { $0.id.id == id }?.status }
    var statuses: [Status: Int] { Dictionary(grouping: items, by: \.status).mapValues(\.count) }
}

extension Sample {
    static func weight(_ value: Rational, _ iso: String, _ time: String = "08:00",
                       source: WeightEntry.Source = .manual) -> WeightEntry {
        WeightEntry(kilograms: value, instant: at(iso, time), zoneID: "Europe/Kyiv", source: source)
    }

    static func goal(_ value: Rational, from iso: String, period: ReportPeriod = .day,
                     metric: GoalMetric = .energyIntake) -> GoalRevision {
        GoalRevision(metric: metric, period: period, target: GoalTarget(.atMost, value), effectiveFrom: day(iso),
                     createdAt: at(iso, "07:00"))
    }

    static func fishMeal(_ grams: Rational = 200, _ iso: String = "2026-12-21", _ time: String = "13:00",
                         state: MealState = .consumed) -> MealEntry {
        meal([MealComponent(food: fish, quantity: EnteredQuantity(grams, .gram))], at: at(iso, time), state: state)
    }

    static func half(of batch: Batch, _ iso: String, _ time: String, state: MealState = .consumed) -> MealEntry {
        meal([DiaryEditor.component(of: batch, EnteredQuantity(1, .batch, fraction: Rational(1, 2)))],
             at: at(iso, time), slot: .dinner, state: state)
    }
}
