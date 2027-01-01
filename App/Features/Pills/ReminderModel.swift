import Foundation
import Observation
import TrackerAdapters
import TrackerDomain
import UIKit

/// Keeps the planned doses and their alerts in step with the diary.
///
/// The due list is read from the diary, never from the alerts. When notifications are denied, silenced or lost, the
/// Pills tab and Today still show every planned dose.
@Observable
final class ReminderModel: DiaryService {
    /// Doses of the last days and everything planned ahead. `nil` until the first check.
    private(set) var plan: DosePlan?
    /// Ticks every minute, because a dose becomes due without anything being saved.
    private(set) var now = Date.distantPast
    /// What the last check found.
    private(set) var status: ReminderStatus?
    private(set) var delivery: NotificationReminders.Delivery?
    private(set) var checkedAt: Date?
    private(set) var nextAlert: NextAlert?
    struct NextAlert: Equatable {
        let date: Date
        /// Exactly what the lock screen will show.
        let title: String
    }
    /// The phone changed its zone and the planned doses wait for an answer. Nothing moves before that.
    private(set) var travel: PlanChange?
    /// Why the last check or the last answer from an alert did not work.
    private(set) var failure: String?
    /// Screens of the Pills tab that have no route of their own.
    var sheet: PillsSheet?

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var answers = AlertAnswers()
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherRun = false
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// Answers that came before the diary was open, each with the moment it was given.
    @ObservationIgnored private var waiting: [(response: ReminderResponse, givenAt: Date)] = []
    /// Read-only access to the Medications list of Apple Health, created when somebody opens that screen.
    @ObservationIgnored private(set) lazy var appleMedications: any AppleMedicationReading = {
        #if DEBUG
        if let app, app.usesFakeServices { return PillsDemo.appleMedications(now: app.clock.now) }
        #endif
        return AppleMedicationReader()
    }()
    /// Button pressed on the alert that opened a dose. The sheet starts with it, and nothing is recorded yet.
    @ObservationIgnored private var chosen: [UUID: ReminderAction] = [:]
    /// A dose that waits until the form on the screen is closed.
    @ObservationIgnored private var opening: Task<Void, Never>?
    #if DEBUG
    @ObservationIgnored let fake = FakeReminders()
    @ObservationIgnored private var fakeZone = UserDefaults.standard.string(forKey: "uiTestZone").flatMap(TimeZone.init(identifier:))
    #endif

    init() {
        // A tap can launch the app, so the delegate has to be there before the launch is over.
        guard !LaunchConfiguration.current().usesFakeServices else { return }
        answers.receive = { [weak self] in await self?.receive($0) }
        answers.listen()
    }

    // MARK: Diary service

    func start(in app: AppModel) async {
        self.app = app
        observeClock()
        keepTime()
        await clearNotices()
        await synchronize()
        // Removed only after it was handled, because the system waits for exactly that.
        while let next = waiting.first {
            await answer(next.response, givenAt: next.givenAt, in: app)
            waiting.removeAll { $0.givenAt == next.givenAt }
        }
    }

    func diaryChanged(in app: AppModel) async { await synchronize() }

    func becameActive(in app: AppModel) async {
        now = app.clock.now
        await clearNotices()
        await synchronize()
    }

    func erase() async throws {
        await running?.value
        ticking?.cancel()
        plan = nil
        status = nil
        checkedAt = nil
        nextAlert = nil
        travel = nil
        failure = nil
        sheet = nil
        waiting = []
        chosen = [:]
        opening?.cancel()
        #if DEBUG
        if app?.usesFakeServices == true { return await fake.removeAll() }
        #endif
        system().removeAll()
    }

    // MARK: Clock

    /// Zone the phone is in now. The diary has its own zone, which decides only which day an entry belongs to.
    var deviceZone: TimeZone {
        #if DEBUG
        if let app, app.usesFakeServices { return fakeZone ?? app.calendar.zone }
        #endif
        return .current
    }

    /// The moment screens go by: it ticks every minute, and a dose saved a second ago is not ahead of it.
    var moment: Date { max(now, app?.clock.now ?? SystemTimeSource().now) }
    /// Doses go by the clock of the phone. On a trip its date can differ from the one of the diary.
    var calendar: ReportingCalendar { ReportingCalendar(zoneID: deviceZone.identifier) }
    var today: LocalDate { calendar.localDate(of: moment) }

    #if DEBUG
    func pretendTravel(to zone: TimeZone) async {
        fakeZone = zone
        await synchronize()
    }
    #endif

    private func keepTime() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while !Task.isCancelled, let clock = self?.app?.clock {
                self?.now = clock.now
                let seconds = clock.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                try? await Task.sleep(for: .seconds(60 - seconds))
            }
        }
    }

    private func observeClock() {
        guard observers.isEmpty else { return }
        observers = [Notification.Name.NSSystemTimeZoneDidChange, UIApplication.significantTimeChangeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    NSTimeZone.resetSystemTimeZone()
                    guard let self, let app = self.app else { return }
                    await self.becameActive(in: app)
                }
            }
        }
    }

    // MARK: Keeping alerts in line

    /// Plans what is missing and brings the system's alerts in line. A call during a run asks for one more run, so
    /// two of them never overlap and the last change is never missed.
    func synchronize() async {
        needsAnotherRun = true
        if let running { return await running.value }
        let task = Task {
            while needsAnotherRun {
                needsAnotherRun = false
                await runOnce()
            }
            running = nil
        }
        running = task
        await task.value
    }

    private func runOnce() async {
        guard let app else { return }
        let clock = app.clock, zone = deviceZone, calendar = calendar
        now = clock.now
        do {
            let preferences = try await settings(of: app)
            for operation in try await app.load({ try $0.planningToTakeBack() }) { try? await app.undo(operation) }
            try await app.update(isUpkeep: true) {
                try OccurrencePlanner(reader: $0, clock: clock, deviceZone: zone).refresh()
            }
            let (alerts, travel, plan) = try await app.load { store in
                (
                    try ReminderPlanner(reader: store, clock: clock, deviceZone: zone, preferences: preferences).plan(),
                    try OccurrencePlanner(reader: store, clock: clock, deviceZone: zone).travelChange(),
                    try DosePlan.load(from: store, now: clock.now, calendar: calendar)
                )
            }
            self.plan = plan
            self.travel = travel
            let scheduler = scheduler(saying: alerts.requests.map(\.content))
            registerButtons(preferences.reminders)
            let status = await scheduler.synchronize(with: alerts)
            self.status = status
            // Without permission nothing rings, and neither does what the system refused.
            let ringing = status.authorization.canDeliver ? alerts.requests.filter { !status.failed.contains($0) } : []
            nextAlert = ringing.first { $0.content != .refreshNeeded }.map {
                NextAlert(date: $0.fireDate, title: AlertText.text(for: $0.content, app.display).title)
            }
            delivery = await (scheduler as? NotificationReminders)?.delivery()
            checkedAt = clock.now
            failure = nil
        } catch {
            failure = PillMessage.text(for: error)
        }
    }

    /// Settings are stored a moment before the app reads them back. Alerts wait for that. Otherwise a product name
    /// that was just switched off would stay on the lock screen, and the old language on the buttons.
    private func settings(of app: AppModel) async throws -> Preferences {
        guard let stored = try await app.load({ try $0.find(Preferences.self, Preferences.recordID)?.value }) else { return app.preferences }
        for _ in 0..<40 where app.preferences != stored { try? await Task.sleep(for: .milliseconds(25)) }
        return stored
    }

    /// The texts are looked up now, because the system asks for them away from the main actor.
    private func scheduler(saying contents: [ReminderContent] = []) -> any ReminderScheduling {
        #if DEBUG
        if app?.usesFakeServices == true { return fake }
        #endif
        return system(texts: AlertText.all(for: contents, in: app?.display))
    }

    private func system(texts: [ReminderContent: NotificationReminders.Text] = [:]) -> NotificationReminders {
        NotificationReminders { texts[$0] ?? NotificationReminders.Text(title: "", body: "") }
    }

    private func registerButtons(_ preferences: ReminderPreferences) {
        guard let app, !app.usesFakeServices else { return }
        system().registerButtons(
            .init(
                taken: tr("reminder.button.taken"), snooze: tr("reminder.button.snooze", preferences.snoozeMinutes),
                skip: tr("reminder.button.skip")
            ),
            recordsDirectly: preferences.recordsDirectly
        )
    }

    // MARK: Permission

    var authorization: ReminderAuthorization? { status?.authorization }

    /// Asks only when it was never answered. A refusal is respected and shown with the way to iPhone settings.
    func requestPermission() async {
        let scheduler = scheduler()
        if await scheduler.authorization() == .notDetermined { _ = try? await scheduler.requestAuthorization() }
        await synchronize()
    }

    /// One alert ten seconds from now, to see and hear what a reminder looks like on this phone.
    func sendTestAlert() async -> Bool {
        guard let app else { return false }
        let text = NotificationReminders.Text(title: tr("reminder.test.title"), body: tr("reminder.test.body"))
        var scheduler: any ReminderScheduling = NotificationReminders { _ in text }
        #if DEBUG
        if app.usesFakeServices { scheduler = fake }
        #endif
        do {
            try await scheduler.add(ReminderRequest(
                id: AlertText.testID, fireDate: app.clock.now.addingTimeInterval(10), fingerprint: AlertText.testID,
                content: .refreshNeeded
            ))
            return true
        } catch {
            return false
        }
    }

    // MARK: Answers from an alert

    /// Button that opened this dose, once.
    func takeChosenAction(for occurrenceID: UUID) -> ReminderAction? { chosen.removeValue(forKey: occurrenceID) }

    private func receive(_ response: ReminderResponse) async {
        let givenAt = SystemTimeSource().now
        if let app, app.phase == .ready { return await answer(response, givenAt: givenAt, in: app) }
        waiting.append((response, givenAt))
        // The system gives an answer about half a minute. The diary opens in less than a second.
        for _ in 0..<200 where !waiting.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        // It did not open. A later start would answer in the name of somebody who has moved on.
        guard let index = waiting.firstIndex(where: { $0.givenAt == givenAt }) else { return }
        waiting.remove(at: index)
        await sayNotDone(response)
    }

    func answer(_ response: ReminderResponse, givenAt: Date, in app: AppModel) async {
        guard response.id != AlertText.testID else { return }
        let preferences = app.preferences.reminders, zoneID = deviceZone.identifier
        // The clock of the diary, unless the answer had to wait for it to open.
        let clock: any TimeSource = app.usesFakeServices ? app.clock : FixedTimeSource(givenAt)
        do {
            let outcome = try await app.load {
                try DoseRecorder(reader: $0, clock: clock, zoneID: zoneID).respond(to: response, preferences: preferences)
            }
            switch outcome {
            case .nothing: break
            case .showList: showList(in: app)
            case .open(let prompt, let action):
                guard let id = prompt.occurrence?.id else { return showList(in: app) }
                // A tap on the notice below opens the dose with the button that did not work.
                if action != .open || chosen[id] == nil { chosen[id] = action }
                present(id, in: app)
                await sayNotDone(response)
            case .apply(let transaction):
                try await app.apply(transaction)
                // The next alert has to be in place before the system puts the app back to sleep.
                await synchronize()
            case .refused(let error):
                show(error, in: app)
                await sayNotDone(response)
            }
        } catch {
            failure = PillMessage.text(for: error)
            showList(in: app)
            await sayNotDone(response)
        }
    }

    /// An outdated alert never records anything. The dose itself explains what changed.
    private func show(_ error: DoseError, in app: AppModel) {
        switch error {
        case .superseded(let id, let replacement): present(replacement ?? id, in: app)
        case .cancelled(let id), .staleAlert(let id), .tooLateToSnooze(let id): present(id, in: app)
        default: showList(in: app)
        }
    }

    /// Not while something is being typed. Changing the tab would throw it away.
    private func showList(in app: AppModel) {
        if app.router.sheet?.holdsInput != true, !isCovered { app.router.show(.pills) }
    }

    /// Shows a dose without taking away what is being typed. The router waits for its own forms. One that belongs to a
    /// screen, such as the schedule of a product, or that stands on another sheet, would be closed by SwiftUI without a word,
    /// and the dose would not come either.
    private func present(_ id: UUID, in app: AppModel) {
        opening?.cancel()
        if app.router.sheet?.holdsInput == true || makeRoom() { return app.router.presentPolitely(.dose(id)) }
        opening = Task {
            while !makeRoom() {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
            }
            app.router.presentPolitely(.dose(id))
        }
    }

    /// Closes a sheet that holds nothing, but never together with a form that stands on it. True when nothing is in the way.
    private func makeRoom() -> Bool {
        if openSheets < 2, sheet?.holdsInput == false { sheet = nil }
        return !isCovered
    }

    /// Something is open that the router does not know about: over the tabs, or over the one sheet of the router.
    private var isCovered: Bool { openSheets > (app?.router.sheet == nil ? 0 : 1) }

    /// How many sheets stand on each other.
    var openSheets: Int {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map { window in
            var count = 0, top = window.rootViewController?.presentedViewController
            while let sheet = top { (count, top) = (count + 1, sheet.presentedViewController) }
            return count
        }.max() ?? 0
    }

    /// "Remind me later" and quick recording work while the app stays closed. Nobody sees a screen then, so a button that
    /// could not do its work says so with a quiet notice, which names no product and opens the dose.
    private func sayNotDone(_ response: ReminderResponse) async {
        guard let action = ReminderAction(rawValue: response.action) else { return }
        let recordsDirectly = app?.preferences.reminders.recordsDirectly ?? true
        let isUnseen = action == .snooze || recordsDirectly && [.taken, .skip].contains(action)
        guard isUnseen, UIApplication.shared.applicationState != .active,
              let notice = ReminderRequest.notDone(response, at: SystemTimeSource().now, language: Localizer.language) else { return }
        let text = AlertText.notDone(action)
        try? await NotificationReminders { _ in text }.add(notice)
    }

    /// Whoever opened the app sees the dose itself.
    private func clearNotices() async {
        guard app?.usesFakeServices == false, UIApplication.shared.applicationState != .background else { return }
        await system().removeNotices()
    }

    // MARK: Travel

    /// Moves the doses ahead to the new local time, after the person saw how.
    func confirmTravel() async throws {
        guard let app, let travel else { return }
        try await app.apply(travel.transaction)
        await synchronize()
    }
}

/// Sheets opened from the Pills tab.
enum PillsSheet: Hashable, Identifiable {
    case travel
    case diagnostics
    case appleMedications
    /// A new product with only its name filled in.
    case newProduct(name: String)
    #if DEBUG
    case schedule(product: UUID, schedule: UUID?)
    case panel(ProductLabel)
    case settings
    #endif
    var id: Self { self }

    /// Closing it by force would throw away something the person is typing.
    var holdsInput: Bool {
        switch self {
        case .travel, .diagnostics, .appleMedications: false
        default: true
        }
    }
}
