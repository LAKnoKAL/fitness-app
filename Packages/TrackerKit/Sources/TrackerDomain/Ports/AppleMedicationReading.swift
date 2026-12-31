import Foundation

/// Optional read-only view of the Medications list in Apple Health. The app's own diary and reminders never need it.
public protocol AppleMedicationReading: Sendable {
    /// False on systems without the medications API.
    var isSupported: Bool { get }
    /// Shows the system screen on which the person picks each medication to share.
    func requestAccess() async throws
    /// Only what was shared. An empty list does not say why it is empty.
    func medications() async throws -> [AppleMedication]
    func doses(in interval: Range<Date>) async throws -> [AppleDose]
}
