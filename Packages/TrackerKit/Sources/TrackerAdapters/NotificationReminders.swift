#if os(iOS)
import Foundation
import TrackerDomain
import UserNotifications

/// Local notifications through the system. The diary never depends on one being delivered.
public struct NotificationReminders: ReminderScheduling {
    /// Localised text of an alert. The app supplies it, because the language is chosen inside the app.
    public struct Text: Sendable {
        public let title: String
        public let body: String

        public init(title: String, body: String) {
            self.title = title
            self.body = body
        }
    }

    private static let doseCategory = "dose"
    private static let fingerprintKey = "fingerprint"

    private let text: @Sendable (ReminderContent) -> Text
    private var center: UNUserNotificationCenter { .current() }

    public init(text: @escaping @Sendable (ReminderContent) -> Text) { self.text = text }

    // MARK: Permission

    public func authorization() async -> ReminderAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .ephemeral: .authorized
        case .provisional: .provisional
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    public func requestAuthorization() async throws -> ReminderAuthorization {
        _ = try await center.requestAuthorization(options: [.alert, .sound])
        return await authorization()
    }

    /// What the system lets this app do beyond the plain permission, for the diagnostics screen.
    public func delivery() async -> Delivery {
        let settings = await center.notificationSettings()
        return Delivery(
            showsAlerts: settings.alertSetting == .enabled, playsSound: settings.soundSetting == .enabled,
            showsOnLockScreen: settings.lockScreenSetting == .enabled,
            isBatched: settings.scheduledDeliverySetting == .enabled
        )
    }

    public struct Delivery: Sendable, Hashable {
        public let showsAlerts: Bool
        public let playsSound: Bool
        public let showsOnLockScreen: Bool
        /// Scheduled Summary holds alerts back until its next delivery.
        public let isBatched: Bool
    }

    // MARK: Requests

    public func pending() async -> [PendingReminder] { await center.pendingNotificationRequests().map(Self.held) }

    public func delivered() async -> [PendingReminder] { await center.deliveredNotifications().map { Self.held($0.request) } }

    private static func held(_ request: UNNotificationRequest) -> PendingReminder {
        PendingReminder(id: request.identifier, fingerprint: request.content.userInfo[fingerprintKey] as? String)
    }

    public func add(_ request: ReminderRequest) async throws {
        let text = text(request.content)
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        content.userInfo = [Self.fingerprintKey: request.fingerprint]
        switch request.content {
        case .generic, .named: content.categoryIdentifier = Self.doseCategory
        case .refreshNeeded: break
        case .notDone:
            // The person has just touched the phone, so this one only has to be there.
            content.sound = nil
            content.interruptionLevel = .passive
        }
        // A notice about something that has just happened comes at once.
        let isImmediate = if case .notDone = request.content { true } else { false }
        try await center.add(UNNotificationRequest(
            identifier: request.id, content: content, trigger: isImmediate ? nil : Self.trigger(at: request.fireDate)
        ))
    }

    public func cancel(_ ids: [String]) async { center.removePendingNotificationRequests(withIdentifiers: ids) }

    public func removeDelivered(_ ids: [String]) async { center.removeDeliveredNotifications(withIdentifiers: ids) }

    /// Notices that a button did not work. The dose they are about is in the list of the app.
    public func removeNotices() async {
        await removeDelivered(await delivered().map(\.id).filter(ReminderIntent.isNotice))
    }

    /// For deleting everything the app holds.
    public func removeAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    /// Written in UTC, so the alert stays at the same moment when the phone changes its zone.
    static func trigger(at date: Date) -> UNCalendarNotificationTrigger {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.calendar = calendar
        components.timeZone = .gmt
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    // MARK: Buttons

    /// Names of the buttons on a dose alert.
    public struct ButtonTitles: Sendable {
        public let taken: String
        public let snooze: String
        public let skip: String

        public init(taken: String, snooze: String, skip: String) {
            self.taken = taken
            self.snooze = snooze
            self.skip = skip
        }
    }

    /// Call at launch and after a change of language or of the "record from the notification" setting.
    ///
    /// Every button needs an unlocked phone: the diary is encrypted while it is locked, and a pocket must not
    /// record a dose. Unless the person allowed recording from the alert, "Taken" and "Skip" open the app.
    public func registerButtons(_ titles: ButtonTitles, recordsDirectly: Bool) {
        let answer: UNNotificationActionOptions = recordsDirectly ? .authenticationRequired : .foreground
        let actions = [
            UNNotificationAction(identifier: ReminderAction.taken.rawValue, title: titles.taken, options: answer),
            UNNotificationAction(
                identifier: ReminderAction.snooze.rawValue, title: titles.snooze, options: .authenticationRequired
            ),
            UNNotificationAction(identifier: ReminderAction.skip.rawValue, title: titles.skip, options: answer),
        ]
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.doseCategory, actions: actions, intentIdentifiers: []
        )])
    }

    /// Exactly what came back, still unchecked.
    public static func response(_ response: UNNotificationResponse) -> ReminderResponse {
        let request = response.notification.request
        let action = switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier: ReminderAction.open.rawValue
        case UNNotificationDismissActionIdentifier: ReminderAction.dismiss.rawValue
        default: response.actionIdentifier
        }
        return ReminderResponse(
            id: request.identifier, fingerprint: request.content.userInfo[fingerprintKey] as? String, action: action
        )
    }
}
#endif
