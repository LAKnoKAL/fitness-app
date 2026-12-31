import Foundation

/// Batches the file has portions of, and what was taken from them here.
///
/// Eaten and thrown-away parts never add up to more than the whole. An import has to keep that rule as well,
/// because `DiaryEditor` refuses every later edit of a batch that breaks it.
struct BatchAccounts: Sendable, Equatable {
    /// The version here, or the one in the file for a batch that is not here.
    private let batches: [UUID: Batch]
    private let meals: [UUID: MealEntry]

    init(for archive: DiaryArchive, stored: [RecordKey: RecordEnvelope]) throws {
        let current = stored.values.filter { !$0.isDeleted }
        let batches = try archive.records.decoded(Batch.self) + current.decoded(Batch.self)
        self.batches = Dictionary(batches.map { ($0.id, $0.value) }, uniquingKeysWith: { _, here in here })
        let portions = try current.filter { !$0.index.links.isEmpty }.decoded(MealEntry.self)
        meals = Dictionary(uniqueKeysWithValues: portions.map { ($0.id, $0.value) })
    }

    /// Share of each batch that nobody has eaten or thrown away.
    var available: [UUID: Rational] { Self.available(batches, meals) }

    /// A batch that would be eaten more than once over if `records` were saved.
    func overdrawn(by records: [RecordEnvelope]) throws -> RecordKey? {
        var batches = batches, meals = meals
        for batch in try records.decoded(Batch.self) { batches[batch.id] = batch.value }
        for meal in try records.decoded(MealEntry.self) { meals[meal.id] = meal.value }
        let before = available
        return Self.available(batches, meals)
            .filter { id, left in left.isNegative && left < before[id] ?? 1 }
            .map { RecordKey(.batch, $0.key) }.min { $0.id.uuidString < $1.id.uuidString }
    }

    private static func available(_ batches: [UUID: Batch], _ meals: [UUID: MealEntry]) -> [UUID: Rational] {
        var portions: [UUID: [MealEntry]] = [:]
        for meal in meals.values {
            for id in Set(meal.components.compactMap { $0.link?.batchID }) { portions[id, default: []].append(meal) }
        }
        return batches.mapValues { BatchLedger(batch: $0, meals: portions[$0.id] ?? []).available }
    }
}
