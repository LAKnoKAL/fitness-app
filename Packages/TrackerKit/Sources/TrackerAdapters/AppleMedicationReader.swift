#if os(iOS)
import CryptoKit
import Foundation
import HealthKit
import TrackerDomain

public struct AppleMedicationReader: AppleMedicationReading {
    private let store: HKHealthStore

    public init(store: HKHealthStore = HKHealthStore()) { self.store = store }

    public var isSupported: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return HKHealthStore.isHealthDataAvailable()
    }

    public func requestAccess() async throws {
        guard #available(iOS 26.0, *) else { throw HealthReadError.unavailable }
        try await translatingErrors {
            try await store.requestPerObjectReadAuthorization(for: .userAnnotatedMedicationType(), predicate: nil)
        }
    }

    public func medications() async throws -> [AppleMedication] {
        guard #available(iOS 26.0, *) else { throw HealthReadError.unavailable }
        return try await translatingErrors {
            try await HKUserAnnotatedMedicationQueryDescriptor().result(for: store)
        }.map { item in
            AppleMedication(
                id: Self.id(item.medication.identifier), name: item.nickname ?? item.medication.displayText,
                hasSchedule: item.hasSchedule, isArchived: item.isArchived
            )
        }
    }

    public func doses(in interval: Range<Date>) async throws -> [AppleDose] {
        guard #available(iOS 26.0, *) else { throw HealthReadError.unavailable }
        let samples = HKQuery.predicateForSamples(
            withStart: interval.lowerBound, end: interval.upperBound, options: .strictStartDate
        )
        return try await translatingErrors {
            try await HKSampleQueryDescriptor(
                predicates: [HKSamplePredicate<HKSample>.sample(type: .medicationDoseEventType(), predicate: samples)],
                sortDescriptors: [SortDescriptor(\.startDate)]
            ).result(for: store)
        }.compactMap { $0 as? HKMedicationDoseEvent }.map { event in
            AppleDose(
                id: event.uuid.uuidString, medicationID: Self.id(event.medicationConceptIdentifier),
                status: Self.status(event.logStatus),
                scheduledAt: event.scheduleType == .schedule ? event.scheduledDate : nil, instant: event.startDate,
                // Only a plain count can be compared with tablets. Anything else is left for the person to state.
                units: event.unit == .count() ? event.doseQuantity.flatMap(Rational.init(measured:)) : nil
            )
        }
    }

    /// The system gives no text for a medication's identity, only an object that can be compared and archived.
    @available(iOS 26.0, *)
    private static func id(_ identifier: HKHealthConceptIdentifier) -> String {
        let archive = try? NSKeyedArchiver.archivedData(withRootObject: identifier, requiringSecureCoding: true)
        return SHA256.hash(data: archive ?? Data(identifier.description.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @available(iOS 26.0, *)
    private static func status(_ status: HKMedicationDoseEvent.LogStatus) -> AppleDose.Status {
        switch status {
        case .taken: .taken
        case .skipped: .skipped
        case .snoozed: .snoozed
        case .notInteracted: .notInteracted
        case .notificationNotSent: .notificationNotSent
        case .notLogged: .notLogged
        @unknown default: .unrecognized
        }
    }

    private func translatingErrors<Value>(_ work: () async throws -> Value) async throws -> Value {
        do {
            return try await work()
        } catch let error as HKError {
            throw HealthReadError(error)
        }
    }
}
#endif
