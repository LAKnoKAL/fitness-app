import Foundation

/// A medication as Apple Health describes it. Holds no HealthKit types, so it works on every OS version.
public struct AppleMedication: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    /// Apple reminds about this medication. It says nothing about times or amounts, so no schedule is ever built
    /// from it.
    public let hasSchedule: Bool
    public let isArchived: Bool

    public init(id: String, name: String, hasSchedule: Bool, isArchived: Bool = false) {
        self.id = id
        self.name = name
        self.hasSchedule = hasSchedule
        self.isArchived = isArchived
    }
}

public struct AppleDose: Sendable, Hashable, Identifiable {
    public enum Status: String, Sendable, Hashable, CaseIterable {
        case taken, skipped
        case snoozed, notInteracted, notificationNotSent, notLogged
        /// Added by a later OS version.
        case unrecognized

        /// Only an explicit answer says anything. A notification nobody touched, a snooze and "not logged" are not
        /// evidence of a missed dose, let alone of a taken one.
        public var answer: DoseEvent.Status? {
            switch self {
            case .taken: .taken
            case .skipped: .skipped
            case .snoozed, .notInteracted, .notificationNotSent, .notLogged, .unrecognized: nil
            }
        }
    }

    public let id: String
    public let medicationID: String
    public let status: Status
    /// `nil` for a dose taken as needed.
    public let scheduledAt: Date?
    public let instant: Date
    /// Units taken, when Apple Health states them in the same unit as the product.
    public let units: Rational?

    public init(id: String, medicationID: String, status: Status, scheduledAt: Date?, instant: Date, units: Rational?) {
        self.id = id
        self.medicationID = medicationID
        self.status = status
        self.scheduledAt = scheduledAt
        self.instant = instant
        self.units = units
    }
}

/// What the person has to decide. Nothing in here was combined or imported.
public struct AppleMedicationReview: Sendable, Equatable {
    /// A product with a similar name. It becomes a link only when the person confirms it.
    public struct PossibleLink: Sendable, Hashable {
        public let medication: AppleMedication
        /// Best match first.
        public let productIDs: [UUID]
    }

    public struct ProposedDose: Sendable, Hashable, Identifiable {
        public enum Match: Sendable, Hashable {
            /// Probably the dose that is already recorded here. Confirming links the two and adds nothing.
            case recorded(doseID: UUID)
            /// Probably the answer to a planned dose that is still open here.
            case planned(occurrenceID: UUID)
            /// Nothing here looks like it. Confirming adds a separate dose.
            case new
        }

        public let dose: AppleDose
        public let productID: UUID
        public let match: Match
        public var id: String { dose.id }
    }

    /// Both this app and Apple Health would remind about the same product.
    public struct DoubleReminder: Sendable, Hashable {
        public let productID: UUID
        public let medicationID: String
        /// False while the match between the two is only a guess.
        public let isLinked: Bool
    }

    public let possibleLinks: [PossibleLink]
    /// Nothing similar exists here.
    public let unmatched: [AppleMedication]
    public let doses: [ProposedDose]
    public let doubleReminders: [DoubleReminder]
}

/// Compares Apple Health medications with the diary. Exact links the person made earlier come first; everything
/// else is a question.
public enum AppleMedicationReconciler {
    /// Two entries for one dose are rarely made at the same minute. A wider window would start to join separate
    /// doses.
    static let sameDoseWindow: TimeInterval = 60 * 60
    /// How far an actual time may be from an open planned dose to be offered as its answer.
    static let openDoseWindow: TimeInterval = 4 * 60 * 60
    static let nameThreshold = 0.6

    /// `ledger` should cover the same days as `doses`, with one day on either side.
    public static func review(
        medications: [AppleMedication], doses: [AppleDose], products: [MedicationProduct],
        schedules: [ScheduleRevision], ledger: DoseLedger, now: Date
    ) -> AppleMedicationReview {
        let linked = Dictionary(
            products.compactMap { product in product.healthLink.map { ($0.medicationID, product) } },
            uniquingKeysWith: { first, _ in first }
        )
        let free = products.filter { $0.healthLink == nil && !$0.isArchived }
        let reminding = Set(
            ScheduleRevision.running(in: schedules, at: now)
                .filter { $0.plan.remindersEnabled && $0.plan.recurrence != .asNeeded }.map(\.productID)
        )

        var possible: [AppleMedicationReview.PossibleLink] = []
        var unmatched: [AppleMedication] = []
        var double: [AppleMedicationReview.DoubleReminder] = []
        for medication in medications where !medication.isArchived {
            var candidates: [UUID] = []
            if let product = linked[medication.id] {
                candidates = [product.id]
            } else {
                candidates = NameMatcher.matches(medication.name, in: free, threshold: nameThreshold) { [$0.label.name] }
                    .map(\.id)
                if candidates.isEmpty { unmatched.append(medication) } else {
                    possible.append(.init(medication: medication, productIDs: candidates))
                }
            }
            if medication.hasSchedule, let product = candidates.first(where: reminding.contains) {
                double.append(.init(
                    productID: product, medicationID: medication.id, isLinked: linked[medication.id] != nil
                ))
            }
        }
        return AppleMedicationReview(
            possibleLinks: possible, unmatched: unmatched,
            doses: linked.filter { !$0.value.isArchived }.flatMap { medicationID, product in
                propose(doses.filter { $0.medicationID == medicationID }, for: product, ledger: ledger)
            }.sorted { ($0.dose.instant, $0.id) < ($1.dose.instant, $1.id) },
            doubleReminders: double
        )
    }

    private static func propose(
        _ doses: [AppleDose], for product: MedicationProduct, ledger: DoseLedger
    ) -> [AppleMedicationReview.ProposedDose] {
        let recorded = ledger.doses.filter { $0.productID == product.id }
        let settled = Set(recorded.compactMap(\.externalID)).union(product.healthLink?.declinedDoseIDs ?? [])
        let new = doses.filter { $0.status.answer != nil && !settled.contains($0.id) }

        // An equal planned time says more than a close actual one. Within each group a recorded dose comes before an
        // open one, because linking adds nothing.
        var pairs: [Pair] = []
        for dose in new {
            for local in recorded where local.externalID == nil && local.status != .closedUnlogged
                && local.status.isIntake == (dose.status == .taken) {
                let distance = abs(dose.instant.timeIntervalSince(local.instant))
                let isSamePlan = isSameMinute(dose.scheduledAt, local.planned?.instant)
                // "In the evening" stands for hours, and the stored moment is only the usual one. Further away than an hour
                // it says no more than an open dose, so the nearer of the two wins.
                if isSamePlan || distance <= (local.part == nil ? sameDoseWindow : openDoseWindow) {
                    pairs.append(Pair(
                        rank: isSamePlan ? 0 : distance <= sameDoseWindow ? 2 : 3, distance: distance, dose: dose.id, target: local.id,
                        match: .recorded(doseID: local.id)
                    ))
                }
            }
            for entry in ledger.entries where entry.occurrence.productID == product.id && entry.dose == nil {
                let distance = abs(dose.instant.timeIntervalSince(entry.occurrence.instant))
                let isSamePlan = isSameMinute(dose.scheduledAt, entry.occurrence.instant)
                if isSamePlan || distance <= openDoseWindow {
                    pairs.append(Pair(
                        rank: isSamePlan ? 1 : 3, distance: distance, dose: dose.id, target: entry.id,
                        match: .planned(occurrenceID: entry.id)
                    ))
                }
            }
        }

        // Each entry is used once, so two doses taken an hour apart stay two.
        var matches: [String: AppleMedicationReview.ProposedDose.Match] = [:]
        var used: Set<UUID> = []
        for pair in pairs.sorted(by: { $0.order < $1.order })
            where matches[pair.dose] == nil && !used.contains(pair.target) {
            matches[pair.dose] = pair.match
            used.insert(pair.target)
        }
        return new.compactMap { dose in
            // A skip with no plan here to answer says nothing.
            if matches[dose.id] == nil, dose.status != .taken { return nil }
            return .init(dose: dose, productID: product.id, match: matches[dose.id] ?? .new)
        }
    }

    private struct Pair {
        let rank: Int
        let distance: TimeInterval
        let dose: String
        let target: UUID
        let match: AppleMedicationReview.ProposedDose.Match

        var order: (Int, TimeInterval, String, String) { (rank, distance, dose, target.uuidString) }
    }

    private static func isSameMinute(_ date: Date?, _ other: Date?) -> Bool {
        guard let date, let other else { return false }
        return abs(date.timeIntervalSince(other)) < 60
    }
}

extension DoseRecorder {
    /// Applies one confirmed proposal. `units` fills in an amount Apple Health does not state; without one the dose
    /// is refused rather than guessed. `nil` when there is nothing left to do.
    public func confirm(
        _ proposal: AppleMedicationReview.ProposedDose, units: Rational? = nil, operationID: UUID = UUID()
    ) throws -> DiaryTransaction? {
        let dose = proposal.dose
        guard let status = dose.status.answer else { throw DoseError.nothingToChange }
        func amount() throws -> Rational {
            guard let amount = units ?? dose.units else { throw DoseError.amountNotPositive }
            return amount
        }
        switch proposal.match {
        case .recorded(let doseID):
            return try link(doseID, toAppleDose: dose.id, operationID: operationID)
        case .planned(let occurrenceID):
            return try record(
                status == .taken ? .taken(units: try amount()) : .skipped, for: occurrenceID, at: dose.instant,
                via: .appleHealth(doseID: dose.id)
            )
        case .new:
            guard status == .taken else { return nil }
            return try recordAsNeeded(
                proposal.productID, units: try amount(), at: dose.instant, via: .appleHealth(doseID: dose.id),
                operationID: operationID
            )
        }
    }
}
