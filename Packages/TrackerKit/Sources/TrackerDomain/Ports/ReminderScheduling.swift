import Foundation

public enum ReminderAuthorization: String, Sendable, Hashable, CaseIterable {
    case notDetermined, denied, authorized
    /// Delivered quietly, without sound or a banner.
    case provisional

    public var canDeliver: Bool { self == .authorized || self == .provisional }
}

/// What an alert says. The adapter turns it into localised text.
public enum ReminderContent: Sendable, Hashable {
    /// "Time for a planned dose" and nothing that identifies it. This is the default.
    case generic
    /// Only when the person allowed names on the lock screen.
    case named(product: String, units: Rational, unit: DoseUnit, customUnit: String?)
    /// Reminders will run out unless the app is opened.
    case refreshNeeded
    /// The button that was pressed on an alert could not do its work. Shown without a sound.
    case notDone(ReminderAction)

    static func named(_ label: ProductLabel, units: Rational) -> ReminderContent {
        .named(product: label.name, units: units, unit: label.unit, customUnit: label.customUnit)
    }
}

/// Buttons on a dose alert, plus the two gestures every alert has. The raw value is the action identifier.
public enum ReminderAction: String, Sendable, Hashable, CaseIterable {
    case taken, snooze, skip
    /// The body was tapped.
    case open
    /// Swiped away. It never says anything about the dose.
    case dismiss

    public static let buttons: [ReminderAction] = [.taken, .snooze, .skip]
}

public struct ReminderRequest: Sendable, Hashable, Identifiable {
    /// Opaque and tied to one dose. Adding a request with the same identifier replaces the earlier one.
    public let id: String
    /// A moment in time. The trigger must not move when the phone changes its zone.
    public let fireDate: Date
    /// Changes with the time and the text. Store it with the request and hand it back in `PendingReminder` and
    /// `ReminderResponse`.
    public let fingerprint: String
    public let content: ReminderContent

    public init(id: String, fireDate: Date, fingerprint: String, content: ReminderContent) {
        self.id = id
        self.fireDate = fireDate
        self.fingerprint = fingerprint
        self.content = content
    }
}

/// An alert the system holds, waiting or already shown.
public struct PendingReminder: Sendable, Hashable {
    public let id: String
    public let fingerprint: String?

    public init(id: String, fingerprint: String?) {
        self.id = id
        self.fingerprint = fingerprint
    }
}

/// What came back from an alert, exactly as the system delivered it. Untrusted until `ReminderIntent` reads it.
public struct ReminderResponse: Sendable, Hashable {
    public let id: String
    public let fingerprint: String?
    public let action: String

    public init(id: String, fingerprint: String?, action: String) {
        self.id = id
        self.fingerprint = fingerprint
        self.action = action
    }
}

/// Local notifications. An alert is a convenience: nothing in the diary depends on it being delivered.
public protocol ReminderScheduling: Sendable {
    func authorization() async -> ReminderAuthorization
    /// Shows the system prompt when it was never answered, and returns the resulting state.
    func requestAuthorization() async throws -> ReminderAuthorization
    func pending() async -> [PendingReminder]
    /// Alerts that were shown and are still in the notification list.
    func delivered() async -> [PendingReminder]
    /// Replaces a pending request that has the same identifier.
    func add(_ request: ReminderRequest) async throws
    func cancel(_ ids: [String]) async
    /// Takes alerts that were already shown out of the notification list.
    func removeDelivered(_ ids: [String]) async
}
