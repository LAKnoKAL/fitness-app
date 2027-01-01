import Foundation
import Observation
import SwiftUI
import TrackerDomain
import TrackerInbox
import TrackerStore

/// Shared state and the only path from screens to the diary.
///
/// Screens read with `load`, prepare edits with `preview`, and write with `apply` or `perform`.
/// Every committed change bumps `changeCount`; screens reload with `.task(id:)` on it.
@Observable
final class AppModel {
    enum Phase: Equatable {
        case opening, ready
        case failed(String)
    }

    struct UndoOffer: Equatable, Identifiable {
        let id: UUID
        let action: OperationAction
        let subject: String?
    }

    private(set) var phase = Phase.opening
    /// Why the diary failed: its file is broken. Trying again cannot help then, `startAgain` can.
    private(set) var isDamaged = false
    private(set) var preferences = Preferences()
    private(set) var changeCount = 0
    private(set) var undoOffer: UndoOffer?
    /// The current day in the diary's zone. Stored, so that open screens follow when it changes.
    private(set) var today: LocalDate
    /// Day shown on Today and preselected when adding.
    var selectedDay: LocalDate
    var appearance: Appearance {
        didSet {
            SharedChoices.appearance = appearance
            appearance.apply()
        }
    }
    let clock: any TimeSource
    let router = Router()
    let health = HealthModel()
    let reminders = ReminderModel()
    let drafts = DraftModel()
    let cloud: CloudModel
    private let exports = ExportService()
    private var services: [any DiaryService] { [health, reminders, cloud, drafts, exports] }

    private let configuration: LaunchConfiguration
    private var database: DiaryDatabase?
    private var opening: Task<Void, Never>?
    private var settingChange: Task<Void, any Error>?
    private var preferencesRevision: Int?
    private var midnight: Task<Void, Never>?

    init(configuration: LaunchConfiguration = .current()) {
        self.configuration = configuration
        appearance = configuration.appearance ?? SharedChoices.appearance
        clock = configuration.clock
        cloud = CloudModel(transport: configuration.serverTransport)
        #if DEBUG
        if configuration.damagesStore {
            // The newest changes stand in a second file, and a store that is broken alone is repaired from them.
            for name in ["diary.store", "diary.store-wal"] {
                let file = configuration.storeDirectory.appending(path: name, directoryHint: .notDirectory)
                try? Data(repeating: 0x21, count: 16_384).write(to: file)
            }
        }
        #endif
        let today = Preferences().calendar.localDate(of: configuration.clock.now)
        self.today = today
        selectedDay = today
    }

    /// Decides which day an entry counts for.
    var calendar: ReportingCalendar { preferences.calendar }
    /// Zone the phone is in now. New entries keep it, so that lunch abroad stays lunch at one o'clock.
    var zoneID: String { reminders.deviceZone.identifier }
    /// What a clock on the wall shows here. A meal gets its name from it, also on a trip, where the zone of the diary goes
    /// on deciding the day.
    func localTime(of moment: Date) -> LocalTime { ReportingCalendar(zoneID: zoneID).localTime(of: moment) }
    var display: Display { Display(preferences: preferences) }
    var usesFakeServices: Bool { configuration.usesFakeServices }
    var diaryDirectory: URL { configuration.storeDirectory }
    /// What the Share extension leaves for the app. Tests have their own, so they never see a real one.
    var sharedInbox: SharedInbox? {
        guard !usesFakeServices else {
            return SharedInbox(directory: configuration.storeDirectory.appending(path: "Inbox", directoryHint: .isDirectory))
        }
        return (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String).flatMap(SharedInbox.init(appGroup:))
    }

    // MARK: Start-up

    /// Opens the diary once. A call while it is opening waits for the same result, an open diary stays as it is, and
    /// after a failure it is tried again. A button on an alert starts the app without any screen, so the start of the
    /// app calls this and not the first screen.
    func open() async {
        if let opening { return await opening.value }
        guard phase != .ready else { return }
        let task = Task {
            await openDiary()
            opening = nil
        }
        opening = task
        await task.value
    }

    private func openDiary() async {
        phase = .opening
        do {
            if configuration.resetsStore { try ProtectedDirectory.remove(configuration.storeDirectory) }
            let database = try await DiaryDatabase.open(.directory(configuration.storeDirectory), clock: clock)
            self.database = database
            try await reloadPreferences()
            if let language = configuration.language, language != preferences.language {
                var changed = preferences
                changed.language = language
                try await save(changed)
            }
            #if DEBUG
            if let demo = configuration.demo { try await DemoData.load(demo, into: database, clock: clock) }
            try await reloadPreferences()
            #endif
            followToday()
            selectedDay = today
            changeCount += 1
            phase = .ready
            for service in services { await service.start(in: self) }
            #if DEBUG
            if let screen = configuration.screen { await DebugScreens.open(screen, in: self) }
            #endif
        } catch {
            // The settings are in the diary that did not open. The language is also known without it.
            if let language = SharedChoices.language.flatMap(AppLanguage.init(rawValue:)) {
                preferences.language = language
                Localizer.use(language)
            }
            if await !stopIfDamaged() { phase = .failed(UserMessage.text(for: error, otherwise: tr("error.notOpened"))) }
        }
    }

    /// Asks the file itself. When it is broken, the start screen takes over from whatever is open and offers a way out.
    @discardableResult
    private func stopIfDamaged() async -> Bool {
        isDamaged = await DiaryDatabase.isDamaged(in: configuration.storeDirectory)
        if isDamaged { phase = .failed(tr("error.damaged")) }
        return isDamaged
    }

    /// Sets a damaged diary aside and starts an empty one. The damaged files stay on this phone, see `damagedFiles`.
    func startAgain() async throws {
        guard isDamaged else { return }
        database = nil
        undoOffer = nil
        router.reset()
        try await DiaryDatabase.setAside(in: configuration.storeDirectory, at: clock.now)
        isDamaged = false
        await open()
    }

    /// Files of a damaged diary to share: the ones that do not open now, and after `startAgain` those that were set aside.
    var damagedFiles: [URL] { DiaryDatabase.files(in: configuration.storeDirectory, isSetAside: !isDamaged) }

    func removeDamagedFiles() throws {
        try DiaryDatabase.removeDamagedFiles(in: configuration.storeDirectory)
        changeCount += 1
    }

    private func reloadPreferences() async throws {
        let stored = try await load { try $0.find(Preferences.self, Preferences.recordID) }
        // An empty diary after a damaged or an erased one: the person still reads the same language.
        var fresh = Preferences()
        fresh.language = preferences.language
        preferences = stored?.value ?? fresh
        preferencesRevision = stored?.revision
        Localizer.use(preferences.language)
        SharedChoices.language = preferences.language.rawValue
    }

    /// Midnight, a trip, or a morning after the app slept through the night. Whoever was looking at the current day goes
    /// on looking at it, and a day picked on purpose stays.
    func followToday() {
        let current = calendar.localDate(of: clock.now)
        if current != today {
            if selectedDay == today { selectedDay = current }
            today = current
            changeCount += 1
        }
        midnight?.cancel()
        let wait = calendar.startOfDay(current.adding(days: 1)).timeIntervalSince(clock.now)
        midnight = Task { [weak self] in
            // A sleep that ends early or while the phone was off is harmless: the day is compared again.
            try? await Task.sleep(for: .seconds(max(1, wait + 1)))
            if !Task.isCancelled { await self?.becameActive() }
        }
    }

    // MARK: Reading and writing

    /// Every access to the diary. A file can open and still have a part that nobody can read or write any more.
    private func access<T: Sendable>(_ body: (DiaryDatabase) async throws -> T) async throws -> T {
        guard let database else { throw AppError.notReady }
        do {
            return try await body(database)
        } catch {
            if phase == .ready, DatabaseTrouble(error) == .damaged { await stopIfDamaged() }
            throw error
        }
    }

    func load<T: Sendable>(_ body: @escaping @Sendable (StoreEngine) throws -> T) async throws -> T {
        try await access { try await $0.read(body) }
    }

    /// Works out an edit without saving anything.
    func preview(_ plan: @escaping @Sendable (DiaryEditor) throws -> ChangePreview) async throws -> ChangePreview {
        let calendar = calendar, clock = clock, zoneID = zoneID
        return try await load { engine in
            try plan(DiaryEditor(reader: engine, calendar: calendar, clock: clock, zoneID: zoneID))
        }
    }

    /// Saves a prepared edit. Fails with a conflict if the diary changed since the preview was made.
    @discardableResult
    func apply(_ transaction: DiaryTransaction) async throws -> TransactionReceipt {
        let receipt = try await access { try await $0.apply(transaction) }
        try await finish(receipt)
        return receipt
    }

    /// Plans and saves in one step, for actions the person just confirmed by tapping them.
    @discardableResult
    func perform(_ plan: @escaping @Sendable (DiaryEditor) throws -> ChangePreview) async throws -> TransactionReceipt? {
        let calendar = calendar, clock = clock, zoneID = zoneID
        let receipt = try await access {
            try await $0.update { try plan(DiaryEditor(reader: $0, calendar: calendar, clock: clock, zoneID: zoneID)).transaction }
        }
        if let receipt { try await finish(receipt) }
        return receipt
    }

    /// Same as `perform` for records that are not meals. A service that writes its own bookkeeping passes
    /// `isUpkeep`, so that it is not told about its own change.
    @discardableResult
    func update(
        isUpkeep: Bool = false, _ plan: @escaping @Sendable (StoreEngine) throws -> DiaryTransaction?
    ) async throws -> TransactionReceipt? {
        let receipt = try await access { try await $0.update(plan) }
        if let receipt { try await finish(receipt, isUpkeep: isUpkeep) }
        return receipt
    }

    /// Removes for good what is no part of the diary, such as finished drafts. No screen shows a difference.
    func purge<R: TemporaryRecord>(_ type: R.Type, where isGone: @escaping @Sendable (R) -> Bool) async throws {
        try await access { try await $0.purge(type, where: isGone) }
    }

    private func finish(_ receipt: TransactionReceipt, isUpkeep: Bool = false) async throws {
        guard !receipt.wasReplay else { return }
        // Settings can come with an import too. The services hear of a change once the new values apply. Told earlier,
        // they would go on with the old zone.
        if receipt.operation.touches.contains(where: { $0.key.kind == Preferences.kind }) {
            try await reloadPreferences()
            followToday()
        }
        changeCount += 1
        if !isUpkeep { tellServices() }
        let operation = receipt.operation
        if operation.isUserVisible, operation.action != .undo {
            undoOffer = UndoOffer(id: operation.id, action: operation.action, subject: operation.subject)
        }
    }

    func undo(_ operationID: UUID) async throws {
        try await access { _ = try await $0.undo(operationID) }
        if undoOffer?.id == operationID { undoOffer = nil }
        try await reloadPreferences()
        followToday()
        changeCount += 1
        tellServices()
    }

    private func tellServices() {
        Task { for service in services { await service.diaryChanged(in: self) } }
    }

    /// The app came to the front: catch up with whatever happened meanwhile.
    func becameActive() async {
        // An alert can start the app before the phone was unlocked for the first time, when no file can be read yet.
        if case .failed = phase, !isDamaged { return await open() }
        guard phase == .ready else { return }
        followToday()
        for service in services { await service.becameActive(in: self) }
    }

    func dismissUndoOffer(_ id: UUID) {
        guard undoOffer?.id == id else { return }
        undoOffer = nil
        Task { await drafts.undoOfferEnded(in: self) }
    }

    // MARK: Preferences

    func save(_ changed: Preferences) async throws {
        guard changed != preferences || preferencesRevision == nil else { return }
        let revision = preferencesRevision
        try await update { _ in
            var transaction = DiaryTransaction(action: .savePreferences, isUserVisible: false)
            if let revision {
                try transaction.update(changed, expecting: revision)
            } else {
                try transaction.create(changed)
            }
            return transaction
        }
    }

    /// Applies a change to what is stored. Changes wait for each other, so two switches turned quickly both count, and of
    /// two taps on one switch the last one does.
    func changePreferences(_ change: @escaping (inout Preferences) -> Void) async throws {
        let earlier = settingChange
        let task = Task {
            _ = await earlier?.result
            while true {
                var changed = preferences
                change(&changed)
                do {
                    return try await save(changed)
                } catch StoreError.conflict, StoreError.alreadyExists {
                    // Something else changed the settings meanwhile, such as an import. The change is made again on top.
                    try await reloadPreferences()
                }
            }
        }
        settingChange = task
        try await task.value
    }

    // MARK: Erase

    /// Removes the diary and everything next to it from this phone. Apple Health is not touched.
    ///
    /// The files go as a whole and before anything else. Removing single records needs free space and a file in order, and
    /// this has to work on a full phone and with a broken diary too.
    func eraseDiary() async throws {
        guard let database else { throw AppError.notReady }
        undoOffer = nil
        // For whoever is still waiting to read, such as the reminders. They must not bring anything back.
        try? await database.eraseEverything()
        self.database = nil
        var trouble = tr("settings.eraseIncomplete")
        do {
            try ProtectedDirectory.remove(configuration.storeDirectory)
            var leftover: (any Error)?
            for service in services {
                do { try await service.erase() } catch { leftover = leftover ?? error }
            }
            if let leftover { throw leftover }
            trouble = tr("error.notOpened")
            self.database = try await DiaryDatabase.open(.directory(configuration.storeDirectory), clock: clock)
            try await reloadPreferences()
        } catch {
            // Without a diary no screen works. The start screen says what happened and opens it again.
            phase = .failed(trouble)
            throw error
        }
        isDamaged = false
        phase = .ready
        router.reset()
        followToday()
        selectedDay = today
        changeCount += 1
        for service in services { await service.start(in: self) }
    }
}

enum AppError: Error { case notReady }
