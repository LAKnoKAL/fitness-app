import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// Planned doses in the app: what the schedule form makes of its rows, the hours of the day, trips, and alerts that are
/// answered at a bad moment.
@MainActor
@Suite struct PillPlanTests {
    private final class Clock: TimeSource, @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private nonisolated static let kyiv = TimeZone(identifier: "Europe/Kyiv")!, london = TimeZone(identifier: "Europe/London")!
    private nonisolated static let newYork = TimeZone(identifier: "America/New_York")!
    private nonisolated static let monday = LocalDate(iso: "2026-12-21")!

    private nonisolated static func at(_ time: String, on day: LocalDate = monday, in zone: TimeZone = kyiv) -> Date {
        ReportingCalendar(zoneID: zone.identifier).instant(on: day, at: LocalTime(text: time)!)
    }

    /// A diary with one product, on a Monday.
    @MainActor private struct Desk {
        let app: AppModel
        let clock: Clock
        let product = MedicationProduct(label: ProductLabel(category: .supplement, name: "Магній", form: .tablet, unit: .tablet))

        init(at now: Date) async throws {
            clock = Clock(now)
            var configuration = LaunchConfiguration(
                storeDirectory: URL.temporaryDirectory.appending(path: "plan-tests-" + UUID().uuidString, directoryHint: .isDirectory)
            )
            configuration.clock = clock
            configuration.usesFakeServices = true
            app = AppModel(configuration: configuration)
            await app.open()
            let product = product
            try await edit { try $0.save(product) }
        }

        @discardableResult
        func edit(_ plan: @escaping @Sendable (MedicationEditor) throws -> DiaryTransaction) async throws -> TransactionReceipt? {
            let clock = clock, zone = app.reminders.deviceZone
            let receipt = try await app.update { try plan(MedicationEditor(reader: $0, clock: clock, deviceZone: zone)) }
            await app.reminders.synchronize()
            return receipt
        }

        func schedule(_ parts: [DosePart]) async throws {
            let plan = PillPlanTests.plan(parts.map { DoseSlot($0, units: 1, hours: ReminderPreferences()) }), id = product.id
            try await edit { try $0.addSchedule(plan, productID: id).transaction }
        }

        func doses(on day: LocalDate = PillPlanTests.monday) async throws -> [Occurrence] {
            try await app.load { try $0.fetch(Occurrence.self, RecordQuery(days: DayRange(day: day))).map(\.value) }
                .filter { $0.standing == .active }.sorted { $0.instant < $1.instant }
        }

        /// What the system hands back for the alert of a dose.
        func response(for dose: Occurrence, _ action: ReminderAction) async throws -> ReminderResponse {
            let clock = FixedTimeSource(dose.instant.addingTimeInterval(-60)), zone = app.reminders.deviceZone, preferences = app.preferences
            let alerts = try await app.load {
                try ReminderPlanner(reader: $0, clock: clock, deviceZone: zone, preferences: preferences).plan().requests
            }
            let alert = try #require(alerts.first { $0.fireDate == dose.instant })
            return ReminderResponse(id: alert.id, fingerprint: alert.fingerprint, action: action.rawValue)
        }
    }

    private nonisolated static func plan(_ slots: [DoseSlot]) -> SchedulePlan {
        SchedulePlan(recurrence: .daily, slots: slots, firstDay: monday, zone: .followLocal)
    }

    private static func draft(diary: TimeZone = kyiv, phone: TimeZone = kyiv) -> ScheduleDraft {
        ScheduleDraft(today: monday, hours: ReminderPreferences(), zoneIDs: [diary.identifier, phone.identifier])
    }

    private static func version(_ plan: SchedulePlan, madeIn zone: TimeZone = kyiv) -> ScheduleRevision {
        ScheduleRevision(scheduleID: UUID(), revision: 1, productID: UUID(), effectiveFrom: at("06:00"), zoneID: zone.identifier, plan: plan)
    }

    // MARK: Schedule form

    @Test func aNewScheduleStartsEmptyAndSaysWhatIsMissing() {
        var draft = Self.draft()
        #expect(draft.slots.map(\.part) == [.morning, .midday, .evening] && draft.plan.problems == [.noTimes])
        draft.slots[2].isChosen = true
        #expect(draft.plan.problems == [.amountNotPositive(LocalTime(text: "19:00")!)])
        draft.slots[2].units = Rational(1, 2)
        #expect(draft.plan.problems.isEmpty && draft.plan.slots.map(\.part) == [.evening])
    }

    /// Another identity would be another dose, and today could get two.
    @Test func aRowSwitchedOffAndOnStaysTheSameDose() {
        let plan = Self.plan([DoseSlot(.morning, units: 2, hours: ReminderPreferences())])
        var draft = Self.draft()
        draft.read(Self.version(plan))
        #expect(draft.plan == plan)
        draft.slots[0].isChosen = false
        #expect(draft.plan.slots.isEmpty)
        draft.slots[0].isChosen = true
        #expect(draft.plan == plan)
    }

    @Test func anExactTimeFromAnImportStaysUntilItIsRemoved() {
        let exact = DoseSlot(time: LocalTime(text: "21:30")!, units: 1)
        let plan = Self.plan([DoseSlot(.morning, units: 1, hours: ReminderPreferences()), exact])
        var draft = Self.draft()
        draft.read(Self.version(plan))
        #expect(draft.plan == plan)
        #expect(draft.slots.filter { $0.part == nil }.map(\.id) == [exact.id])
        draft.slots.removeAll { $0.id == exact.id }
        #expect(draft.plan.slots.map(\.part) == [.morning])
    }

    /// The phone is in London. Following the clock at home has to mean Kyiv, also after an edit made on the trip.
    @Test func aTripStillOffersTheClockAtHome() {
        let plan = Self.plan([DoseSlot(.morning, units: 1, hours: ReminderPreferences())])
        for zone in [Self.kyiv, Self.london] {
            var draft = Self.draft(phone: Self.london)
            draft.read(Self.version(plan, madeIn: zone))
            #expect(draft.zoneIDs == ["Europe/Kyiv", "Europe/London"])
            draft.fixedZoneID = draft.zoneIDs[0]
            #expect(draft.plan.zone == .fixed("Europe/Kyiv"))
        }
        #expect(Self.draft().zoneIDs == ["Europe/Kyiv"])
    }

    @Test func rareDosesNeedAnIntervalTheDomainKnows() {
        var draft = Self.draft()
        (draft.slots[0].isChosen, draft.slots[0].units, draft.pattern, draft.interval) = (true, 1, .everyDays, nil)
        #expect(draft.plan.problems == [.invalidInterval(0)])
        draft.interval = 84
        #expect(draft.plan.problems.isEmpty && draft.plan.recurrence == .everyDays(84, anchor: Self.monday))
    }

    // MARK: Hours

    @Test func newHoursReachTheSettingsAndTheNextAlertAndCanBeUndone() async throws {
        let desk = try await Desk(at: Self.at("10:00"))
        try await desk.schedule([.midday, .evening])
        #expect(desk.app.reminders.nextAlert?.date == Self.at("13:00"))
        let change = try #require(try await desk.edit { try $0.changeHours { $0.set(LocalTime(text: "14:30")!, for: .midday) } })
        #expect(desk.app.preferences.reminders.midday.text == "14:30")
        #expect(desk.app.reminders.nextAlert?.date == Self.at("14:30"))
        try await desk.app.undo(change.operation.id)
        await desk.app.reminders.synchronize()
        #expect(desk.app.preferences.reminders.midday.text == "13:00" && desk.app.reminders.nextAlert?.date == Self.at("13:00"))
    }

    /// Somebody looks here to learn why nothing rang. "Next: today, 19:00" would be a promise nobody keeps.
    @Test func withoutPermissionNoNextReminderIsNamed() async throws {
        let desk = try await Desk(at: Self.at("10:00"))
        try await desk.schedule([.evening])
        #expect(desk.app.reminders.nextAlert?.date == Self.at("19:00"))
        await desk.app.reminders.fake.deny()
        await desk.app.reminders.synchronize()
        #expect(desk.app.reminders.status?.scheduled == 0 && desk.app.reminders.nextAlert == nil)
    }

    // MARK: The list

    /// The diary keeps the time of Kyiv, where it is past midnight already. In New York tonight's dose is still ahead.
    @Test func theListGoesByTheClockOfThePhone() async throws {
        let desk = try await Desk(at: Self.at("07:00", in: Self.newYork)), app = desk.app
        await app.reminders.pretendTravel(to: Self.newYork)
        try await desk.schedule([.morning, .midday, .evening])
        desk.clock.now = Self.at("18:00", in: Self.newYork)
        await app.becameActive()
        #expect(app.today.iso == "2026-12-22" && app.reminders.today == Self.monday)
        let list = try #require(app.reminders.plan).due(
            on: app.reminders.today, now: app.reminders.moment, calendar: app.reminders.calendar, preferences: app.preferences.reminders
        )
        #expect(list.items.map(\.entry.occurrence.part) == [.morning, .midday, .evening])
        #expect(list.items.map(\.state) == [.overdue, .overdue, .later])
    }

    @Test func theLastIntakeStandsNextToTheDoseThatWaits() async throws {
        let desk = try await Desk(at: Self.at("07:00"))
        try await desk.schedule([.morning, .evening])
        desk.clock.now = Self.at("08:05")
        let morning = try #require(try await desk.doses().first), clock = desk.clock
        try await desk.app.update { try DoseRecorder(reader: $0, clock: clock, zoneID: "Europe/Kyiv").record(.taken(), for: morning.id) }
        await desk.app.reminders.synchronize()
        #expect(desk.app.reminders.plan?.lastIntakes[desk.product.id]?.instant == Self.at("08:05"))
    }

    /// Doses are planned in an operation of their own, right after the import.
    @Test func undoingAnImportLeavesNoDoseInTheList() async throws {
        let other = try await Desk(at: Self.at("07:00", on: Self.monday.adding(days: -10))), clock = other.clock
        try await other.schedule([.morning, .evening])
        let archive = try await other.app.load {
            try DiaryArchive(exporting: Set(ArchiveSection.allCases), from: $0, calendar: ReportingCalendar(), at: clock.now)
        }
        let desk = try await Desk(at: Self.at("12:00"))
        let imported = try #require(try await desk.app.update { store in
            let preview = try ImportPreview(of: archive, against: store, calendar: ReportingCalendar())
            return try preview.transaction(
                Dictionary(uniqueKeysWithValues: preview.items.map { ($0.id, .takeImported) }), remindingHere: true
            )
        })
        await desk.app.reminders.synchronize()
        #expect(try await desk.doses().count == 2 && desk.app.reminders.nextAlert != nil)
        try await desk.app.undo(imported.operation.id)
        await desk.app.reminders.synchronize()
        #expect(desk.app.reminders.plan?.ledger.entries.isEmpty == true && desk.app.reminders.nextAlert == nil)
    }

    // MARK: Alerts

    @Test func aTappedAlertWaitsForAnOpenForm() async throws {
        let desk = try await Desk(at: Self.at("07:00")), app = desk.app
        try await desk.schedule([.morning])
        let dose = try #require(try await desk.doses().first), tap = try await desk.response(for: dose, .taken)
        desk.clock.now = Self.at("08:01")
        app.router.present(.productEditor(nil))
        await app.reminders.answer(tap, givenAt: desk.clock.now, in: app)
        #expect(app.router.sheet == .productEditor(nil))
        // The notice that reminders run out wants to show the list. It waits for nobody, and takes nothing away.
        await app.reminders.answer(ReminderResponse(id: "refresh", fingerprint: tap.fingerprint, action: "open"), givenAt: desk.clock.now, in: app)
        #expect(app.router.sheet == .productEditor(nil))
        app.router.sheet = nil
        #expect(app.router.sheet == .dose(dose.id))
        #expect(app.reminders.takeChosenAction(for: dose.id) == .taken)
    }

    /// Yesterday's alert is still in the notification list, and quick recording is on.
    @Test func anOldAlertOpensItsDoseAndRecordsNothing() async throws {
        let desk = try await Desk(at: Self.at("07:00")), app = desk.app
        try await app.changePreferences {
            $0.reminders.recordsFromNotification = true
            $0.reminders.showsNamesOnLockScreen = true
        }
        try await desk.schedule([.morning])
        let dose = try #require(try await desk.doses().first), old = try await desk.response(for: dose, .taken)
        desk.clock.now = Self.at("08:02", on: Self.monday.adding(days: 1))
        await app.reminders.answer(old, givenAt: desk.clock.now, in: app)
        #expect(app.router.sheet == .dose(dose.id))
        #expect(try await app.load { try $0.fetch(DoseEvent.self).isEmpty })
    }

    // MARK: Words

    /// «Об одинадцятій», and «о» before every other hour, on one line with it. Words that end in «о» stay as they are.
    @Test func elevenOClockTakesItsOwnPreposition() {
        Localizer.use(.ukrainian)
        #expect(tr("dose.state.takenAt", "11:05") == "прийнято об\u{00A0}11:05" && tr("dose.state.takenAt", "08:05") == "прийнято о\u{00A0}08:05")
        #expect(tr("reminder.hours.taken", "11:00").hasPrefix("Об\u{00A0}11:00") && tr("dose.remindAt", "21:11") == "Нагадати о\u{00A0}21:11")
        #expect(tr("schedule.today.dropped", "було 11:00") == "Сьогодні вже не буде: було 11:00.")
    }

    @Test func onlyWordsLoseTheirCapitalInTheMiddleOfASentence() {
        #expect("Сьогодні, вечір".lowercasedFirst == "сьогодні, вечір" && "Tomorrow, morning".lowercasedFirst == "tomorrow, morning")
        #expect("Fri 25 December, evening".lowercasedFirst == "Fri 25 December, evening")
        #expect("Morning".lowercasedFirst == "morning" && "Ранок (Київ)".lowercasedFirst == "ранок (Київ)")
    }
}
