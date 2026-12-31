import Foundation

/// Groups a person can choose to export. This file is the one place that decides what may leave the diary
/// and what an import accepts back.
///
/// Health totals, tokens, consents and pending alerts are not diary records, so an export cannot reach them.
public enum ArchiveSection: String, Sendable, Hashable, Codable, CaseIterable {
    case food, goals, weight, medication, preferences

    /// `nil` for kinds that are never exported. The switch is exhaustive on purpose: a new kind does not
    /// compile until someone decides whether it may leave the phone.
    public init?(_ kind: RecordKind) {
        switch kind {
        case .meal, .food, .recipe, .batch, .dayReview, .habit: self = .food
        case .goal, .goalOverride: self = .goals
        case .weight: self = .weight
        case .product, .schedule, .occurrence, .dose, .stock: self = .medication
        case .preferences: self = .preferences
        case .draft, .message: return nil
        }
    }

    /// Whether this record may be in a file at all. Some records stay behind although their kind can be exported.
    static func accepts(_ envelope: RecordEnvelope) -> Bool {
        guard ArchiveSection(envelope.key.kind) != nil, !envelope.isDeleted else { return false }
        switch envelope.key.kind {
        case .meal:
            return envelope.index.status.flatMap(MealState.init(rawValue:))?.isPartOfDiary == true
        case .weight:
            // A copy of a Health sample. The app reads it again after a restore.
            return envelope.index.status != WeightEntry.Source.health.rawValue
        default:
            return true
        }
    }

    /// Planned doses among `records` that stay out of a file written at `moment`.
    ///
    /// The plan ahead is worked out again from the schedules. What the file carries is history: planned doses that
    /// a recorded one answers, and those that were due and got no answer. Without the second group a restore would
    /// forget every missed dose, and 17 of 20 would turn into 17 of 17.
    static func plansLeftOut(of records: [RecordEnvelope], at moment: Date) -> Set<RecordKey> {
        let answered = records.reduce(into: Set<UUID>()) { found, record in
            if record.key.kind == .dose { found.formUnion(record.index.links) }
        }
        return Set(records.filter { record in
            guard record.key.kind == .occurrence, !answered.contains(record.key.id) else { return false }
            let isDue = record.index.instant.map { $0 <= moment } ?? false
            return !isDue || record.index.status != Occurrence.Standing.active.rawValue
        }.map(\.key))
    }
}

extension MealState {
    /// Drafts and suggestions were never confirmed, and a voided meal is one the person removed.
    var isPartOfDiary: Bool {
        switch self {
        case .planned, .consumed, .skipped: true
        case .draft, .proposed, .voided: false
        }
    }
}
