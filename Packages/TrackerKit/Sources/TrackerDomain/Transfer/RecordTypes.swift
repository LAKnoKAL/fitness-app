import Foundation

/// How an import reads each kind. A new record type belongs in `all`. Until it is there, its records still travel
/// unchanged, but a payload that this app cannot read would only be noticed when a screen tries to show it.
enum RecordTypes {
    private static let all: [any DiaryRecord.Type] = [
        MealEntry.self, FoodItem.self, Recipe.self, Batch.self, DayReview.self, FoodHabit.self, WeightEntry.self,
        GoalRevision.self, GoalOverride.self, Preferences.self,
        MedicationProduct.self, ScheduleRevision.self, Occurrence.self, DoseEvent.self, StockEntry.self,
    ]

    static let byKind = Dictionary(uniqueKeysWithValues: all.map { ($0.kind, $0) })

    /// Decodes the payload and rejects values that cannot be true. The index is rebuilt from the payload, so
    /// a hand-edited index can never hide a record from queries.
    static func checked(_ envelope: RecordEnvelope) throws(ArchiveProblem.Reason) -> RecordEnvelope {
        var result = envelope
        if let type = byKind[envelope.key.kind] { result.index = try index(of: type, in: envelope) }
        guard result.index.instant?.isPlausible != false, result.index.day?.isPlausible != false else {
            throw .impossibleValue("index")
        }
        return result
    }

    private static func index<R: DiaryRecord>(
        of type: R.Type, in envelope: RecordEnvelope
    ) throws(ArchiveProblem.Reason) -> RecordIndex {
        let value: R
        do {
            value = try RecordCoding.decode(type, from: envelope).value
        } catch StoreError.newerPayload(_, let version) {
            throw .newerPayload(version)
        } catch {
            throw .undecodable
        }
        guard value.id == envelope.key.id else { throw .impossibleValue("id") }
        if let field = (value as? any PlausibilityChecked)?.impossibleField { throw .impossibleValue(field) }
        return value.index
    }

    /// Equal content, even when an older app version wrote one of the two with fewer fields.
    static func haveSameContent(_ a: RecordEnvelope, _ b: RecordEnvelope) -> Bool {
        if a.payloadVersion == b.payloadVersion, a.payload == b.payload { return true }
        guard let type = byKind[a.key.kind] else { return false }
        return areEqual(type, a, b)
    }

    private static func areEqual<R: DiaryRecord>(_ type: R.Type, _ a: RecordEnvelope, _ b: RecordEnvelope) -> Bool {
        guard let first = try? RecordCoding.decode(type, from: a).value,
              let second = try? RecordCoding.decode(type, from: b).value else { return false }
        if let first = first as? ScheduleRevision, let second = second as? ScheduleRevision {
            return first.saysTheSame(as: second)
        }
        return first == second
    }
}

extension Sequence<RecordEnvelope> {
    /// The records of one type, in the same order.
    func decoded<R: DiaryRecord>(_ type: R.Type) throws -> [Versioned<R>] {
        try filter { $0.key.kind == R.kind }.map { try RecordCoding.decode(type, from: $0) }
    }
}
