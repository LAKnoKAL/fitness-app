import Foundation
import TrackerAdapters
import TrackerDomain
import UserNotifications

/// What alerts say. By default nothing on the lock screen tells which product it is about.
enum AlertText {
    static let testID = "test"

    static func all(for contents: [ReminderContent], in display: Display?) -> [ReminderContent: NotificationReminders.Text] {
        guard let display else { return [:] }
        return Dictionary(contents.map { ($0, text(for: $0, display)) }, uniquingKeysWith: { first, _ in first })
    }

    static func text(for content: ReminderContent, _ display: Display) -> NotificationReminders.Text {
        switch content {
        case .generic: .init(title: tr("reminder.alert.title"), body: tr("reminder.alert.body"))
        case .named(let product, let units, let unit, let customUnit):
            .init(title: product, body: tr("reminder.alert.named", display.units(units, unit, customUnit)))
        case .refreshNeeded: .init(title: tr("reminder.refresh.title"), body: tr("reminder.refresh.body"))
        case .notDone(let action): notDone(action)
        }
    }

    static func notDone(_ action: ReminderAction) -> NotificationReminders.Text {
        .init(title: tr(action == .snooze ? "reminder.notDone.snooze" : "reminder.notDone.record"), body: tr("reminder.notDone.body"))
    }
}

/// Receives answers to alerts. The system calls it on a queue of its own choice.
nonisolated final class AlertAnswers: NSObject, UNUserNotificationCenterDelegate, Sendable {
    @MainActor var receive: ((ReminderResponse) async -> Void)?

    @MainActor func listen() { UNUserNotificationCenter.current().delegate = self }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let answer = NotificationReminders.response(response)
        // Called once and on the main thread, which UIKit needs and the compiler cannot see.
        nonisolated(unsafe) let finish = completionHandler
        Task { @MainActor in
            await receive?(answer)
            finish()
        }
    }

    /// An open app shows the reminder as well.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

#if DEBUG
/// Stands in for the system in UI tests: no permission prompt and nothing on the lock screen.
actor FakeReminders: ReminderScheduling {
    private var state = UserDefaults.standard.string(forKey: "uiTestReminders").flatMap(ReminderAuthorization.init(rawValue:)) ?? .authorized
    private var waiting: [String: ReminderRequest] = [:]

    func authorization() -> ReminderAuthorization { state }

    func requestAuthorization() -> ReminderAuthorization {
        if state == .notDetermined { state = .authorized }
        return state
    }

    func deny() { state = .denied }

    func pending() -> [PendingReminder] { waiting.values.map { PendingReminder(id: $0.id, fingerprint: $0.fingerprint) } }
    func delivered() -> [PendingReminder] { [] }
    func add(_ request: ReminderRequest) { waiting[request.id] = request }
    func cancel(_ ids: [String]) { for id in ids { waiting[id] = nil } }
    func removeDelivered(_ ids: [String]) {}
    func removeAll() { waiting = [:] }
}
#endif
