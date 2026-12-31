import Foundation

/// Something that was entered about one dose.
public struct DoseStep: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// An answer, or a correction of the one before.
        case answered(DoseEvent)
        /// The answer was taken back.
        case withdrawn
        /// The alert was put off until this moment.
        case snoozed(until: Date)
    }

    public let kind: Kind
    /// When it was entered.
    public let at: Date
    /// Place in the list.
    public let id: Int
}

extension StoreEngine {
    /// Everything entered about a dose, oldest first, also what was corrected or taken back later. `occurrenceID` is
    /// `nil` for an intake outside the plan.
    public func steps(ofDose doseID: UUID?, occurrenceID: UUID?) throws -> [DoseStep] {
        let plan = try occurrenceID.map { try history(of: Occurrence.self, $0).map(\.record) } ?? []
        var found: [(kind: DoseStep.Kind, at: Date)] = []
        var snooze: Date?
        for version in plan {
            if let alert = version.value.snoozedUntil, alert != snooze { found.append((.snoozed(until: alert), version.updatedAt)) }
            snooze = version.value.snoozedUntil
        }
        // An answer that was taken back and given again is another record.
        let answers = (plan.compactMap(\.value.doseID) + [doseID].compactMap { $0 }).reduce(into: [UUID]()) { ids, id in
            if !ids.contains(id) { ids.append(id) }
        }
        for id in answers {
            var last: DoseEvent?
            for version in try history(of: DoseEvent.self, id).map(\.record) {
                if version.isDeleted {
                    found.append((.withdrawn, version.updatedAt))
                    last = nil
                } else if last.map({ version.value.saysTheSame(as: $0) }) != true {
                    found.append((.answered(version.value), version.updatedAt))
                    last = version.value
                }
            }
        }
        return found.sorted { $0.at < $1.at }.enumerated().map { DoseStep(kind: $0.element.kind, at: $0.element.at, id: $0.offset) }
    }
}

extension DoseEvent {
    /// A link to Apple Health changes the record and nothing a person sees in it.
    fileprivate func saysTheSame(as other: DoseEvent) -> Bool {
        status == other.status && units == other.units && instant == other.instant && part == other.part
            && reason == other.reason && note == other.note
    }
}
