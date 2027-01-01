import Foundation
import Testing
@testable import TrackerDomain

/// A notification centre that behaves like the system: same identifier replaces, only the soonest requests stay.
private actor FakeCenter: ReminderScheduling {
    var state: ReminderAuthorization
    private(set) var waiting: [String: ReminderRequest] = [:]
    private(set) var shown: [String: PendingReminder] = [:]
    private(set) var additions = 0
    var refuses: Set<String> = []
    let limit: Int

    init(_ state: ReminderAuthorization = .authorized, limit: Int = 64) {
        self.state = state
        self.limit = limit
    }

    func set(_ state: ReminderAuthorization) { self.state = state }
    func refuse(_ ids: Set<String>) { refuses = ids }
    /// The moment of these alerts has come. One that never waited here came from an earlier life of the app.
    func deliver(_ ids: [String]) {
        for id in ids { shown[id] = PendingReminder(id: id, fingerprint: waiting.removeValue(forKey: id)?.fingerprint) }
    }

    func authorization() -> ReminderAuthorization { state }
    func requestAuthorization() -> ReminderAuthorization { state }
    func pending() -> [PendingReminder] { waiting.values.map { PendingReminder(id: $0.id, fingerprint: $0.fingerprint) } }

    func add(_ request: ReminderRequest) throws {
        struct Refused: Error {}
        if refuses.contains(request.id) { throw Refused() }
        additions += 1
        waiting[request.id] = request
        if waiting.count > limit, let last = waiting.values.max(by: { $0.fireDate < $1.fireDate }) {
            waiting[last.id] = nil
        }
    }

    func cancel(_ ids: [String]) { for id in ids { waiting[id] = nil } }
    func delivered() -> [PendingReminder] { Array(shown.values) }
    func removeDelivered(_ ids: [String]) { for id in ids { shown[id] = nil } }

    var fireDates: [Date] { waiting.values.filter { $0.content != .refreshNeeded }.map(\.fireDate).sorted() }
}

@Suite struct ReminderTests {
    private func id(_ occurrence: Occurrence) -> String { ReminderIntent.id(for: occurrence.id) }

    // MARK: What is scheduled

    @Test func alertsArePrivateUnlessNamesWereAllowed() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product("Еутирокс")
        _ = try bench.schedule(bench.plan(["08:00"], units: 2), for: product)
        let quiet = try #require(try bench.reminders.plan().requests.first)
        #expect(quiet.content == .generic)
        #expect(quiet.fireDate == at("2026-12-21", "08:00"))
        #expect(!"\(quiet)".contains("Еутирокс") && !quiet.id.contains(product.id.uuidString))

        bench.preferences.reminders.showsNamesOnLockScreen = true
        let named = try #require(try bench.reminders.plan().requests.first)
        #expect(named.content == .named(product: "Еутирокс", units: 2, unit: .tablet, customUnit: nil))
        #expect(!named.id.contains("Еутирокс") && !named.fingerprint.contains("Еутирокс"))
        // Same dose, other text: the waiting request has to be replaced. So does a change of language.
        #expect(named.id == quiet.id && named.fingerprint != quiet.fingerprint)
        bench.preferences.language = .english
        #expect(try bench.reminders.plan().requests.first?.fingerprint != named.fingerprint)
    }

    @Test func onlyOpenDosesAheadGetAnAlert() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product()
        _ = try bench.schedule(bench.plan(["08:00", "12:00", "16:00", "20:00"], through: "2026-12-21"), for: product)
        _ = try bench.schedule(bench.plan(["13:00"], reminders: false), for: product)
        _ = try bench.schedule(bench.plan([], .asNeeded), for: product)
        bench.go("2026-12-21", "12:30")
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "20:00").id))
        let plan = try bench.reminders.plan()
        #expect(plan.requests.map(\.fireDate) == [at("2026-12-21", "16:00")])
        #expect(plan.coverage == .complete, "The schedule ends today, so there is nothing left to refresh")
        #expect(plan.outdatedDelivered == ["refresh"], "Alerts of the two unanswered doses may stay")
    }

    @Test func capacityKeepsTheSoonestAlertsAndRoomForSnoozes() throws {
        let bench = PillBench("2026-12-21", "05:00")
        let product = try bench.product()
        _ = try bench.schedule(bench.plan(["06:00", "10:00", "14:00", "18:00", "22:00"]), for: product)
        let plan = try bench.reminders.plan()
        let doses = plan.requests.filter { $0.content == .generic }
        #expect(doses.count == 64 - 6 - 1)
        #expect(doses.map(\.fireDate) == doses.map(\.fireDate).sorted())
        // 57 alerts at five a day end with the second dose of the twelfth day.
        #expect(doses.last?.fireDate == at("2027-01-01", "10:00"))
        #expect(plan.coverage == .until(at("2027-01-01", "14:00")))
        #expect(plan.requests.filter { $0.content == .refreshNeeded }.map(\.fireDate) == [at("2026-12-31", "14:00")])

        // Snoozed doses use the reserve and never push the total over the limit.
        bench.go("2026-12-21", "22:01")
        for dose in try bench.doses("2026-12-21") {
            try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-21", "22:16")))
        }
        let snoozed = try bench.reminders.plan()
        #expect(snoozed.requests.prefix(5).allSatisfy { $0.fireDate == at("2026-12-21", "22:16") })
        #expect(snoozed.requests.count == 5 + 57 + 1)
        #expect(snoozed.outdatedDelivered.count == 5 + 1)
    }

    @Test func theNoticeComesBeforeTheLastPlannedDay() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        // 36 stored days fit, and the first unplanned dose is the one after them.
        let plan = try bench.reminders.plan()
        #expect(plan.requests.count == 37)
        #expect(plan.coverage == .until(at("2027-01-26", "08:00")))
        #expect(plan.requests.first { $0.content == .refreshNeeded }?.fireDate == at("2027-01-25", "08:00"))
        try bench.apply(try bench.editor.pauseSchedule(scheduleID))
        #expect(try bench.reminders.plan().requests == [])
        #expect(try bench.reminders.plan().coverage == .complete)
        // A pause with an end keeps the alerts after it.
        try bench.apply(try bench.editor.resumeSchedule(scheduleID))
        try bench.apply(try bench.editor.pauseSchedule(scheduleID, until: at("2026-12-24", "00:00")))
        #expect(try bench.reminders.plan().requests.first?.fireDate == at("2026-12-24", "08:00"))
    }

    /// "Pause for a week" ends at a fraction of a second, here right after a dose of that day.
    @Test func aPauseThatEndsWithinTheSecondOfADoseIsNoEndlessSearch() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        let end = at("2027-01-26", "08:00").addingTimeInterval(0.4)
        try bench.apply(try bench.editor.pauseSchedule(scheduleID, until: end))
        // The last stored dose is on January 25, so the search for the next one starts inside the pause.
        #expect(try bench.reminders.plan().coverage == .until(at("2027-01-27", "08:00")))
    }

    // MARK: Reconciling with the system

    @Test func theSystemFollowsEveryKindOfChange() async throws {
        let bench = PillBench("2026-12-21", "06:00")
        let center = FakeCenter()
        let product = try bench.product(stock: 30)
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"], zone: .followLocal), for: product)
        func sync() async throws -> ReminderStatus {
            try bench.refresh()
            return await center.synchronize(with: try bench.reminders.plan())
        }
        func nextAlert() async -> Date? { await center.fireDates.first }

        var status = try await sync()
        #expect(status.scheduled == 57 && status.failed.isEmpty)
        #expect(await center.fireDates.count == 57)
        // Force quit and restart: the same plan adds nothing.
        let additions = await center.additions
        _ = try await sync()
        #expect(await center.additions == additions)

        // Taking a dose early removes its alert, undo brings it back.
        let morning = try bench.dose("2026-12-21", "08:00")
        let taken = try #require(try bench.apply(try bench.recorder.record(.taken(), for: morning.id)))
        _ = try await sync()
        #expect(await nextAlert() == at("2026-12-21", "20:00"))
        try bench.engine.undo(taken.operation.id)
        _ = try await sync()
        #expect(await nextAlert() == at("2026-12-21", "08:00"))

        // Snoozing replaces the request and clears the alert that was shown.
        bench.go("2026-12-21", "08:01")
        await center.deliver([id(morning)])
        try bench.apply(try bench.recorder.snooze(morning.id, until: at("2026-12-21", "08:16")))
        _ = try await sync()
        #expect(await nextAlert() == at("2026-12-21", "08:16"))
        #expect(await center.shown.isEmpty)
        try bench.apply(try bench.recorder.record(.taken(), for: morning.id))
        _ = try await sync()
        #expect(await nextAlert() == at("2026-12-21", "20:00"))

        // An edited time leaves no alert at the old one.
        var plan = try bench.currentPlan(scheduleID)
        plan.slots[1].time = LocalTime(text: "21:00")!
        try bench.apply(try bench.editor.editSchedule(scheduleID, to: plan).transaction)
        _ = try await sync()
        #expect(await center.fireDates.prefix(2) == [at("2026-12-21", "21:00"), at("2026-12-22", "08:00")])
        #expect(await center.fireDates.allSatisfy { bench.calendar.localTime(of: $0).text != "20:00" })

        // Travel keeps the old moments until it is confirmed, then replaces the same requests.
        let before = await Set(center.waiting.keys)
        bench.zone = TimeZone(identifier: "Europe/London")!
        _ = try await sync()
        #expect(await nextAlert() == at("2026-12-21", "21:00"))
        try bench.apply(try bench.planner.travelChange()?.transaction)
        _ = try await sync()
        #expect(await nextAlert() == at("2026-12-21", "21:00", bench.calendar))
        #expect(await Set(center.waiting.keys) == before)
        bench.zone = TimeZone(identifier: "Europe/Kyiv")!
        try bench.apply(try bench.planner.travelChange()?.transaction)

        // Pausing silences everything, resuming restores it. The notice about running out goes once the app is open.
        await center.deliver(["refresh"])
        try bench.apply(try bench.editor.pauseSchedule(scheduleID))
        status = try await sync()
        #expect(status.scheduled == 0)
        #expect(await center.waiting.isEmpty)
        #expect(await center.shown.isEmpty)
        try bench.apply(try bench.editor.resumeSchedule(scheduleID))
        _ = try await sync()
        #expect(await center.fireDates.count == 57)

        // After a restore or reinstall the system holds nothing, or requests of a diary that is gone.
        let stale = ReminderRequest(
            id: ReminderIntent.id(for: UUID()), fireDate: at("2026-12-22", "03:00"), fingerprint: "?", content: .generic
        )
        await center.cancel(Array(center.waiting.keys))
        try await center.add(stale)
        _ = try await sync()
        #expect(await center.waiting[stale.id] == nil)
        #expect(await center.fireDates.count == 57)
    }

    /// S12: denied notifications change nothing in the diary, and permission granted later catches up.
    @Test func withoutPermissionTheInAppListStillWorks() async throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product()
        _ = try bench.schedule(bench.plan(["08:00"]), for: product)
        let center = FakeCenter()
        _ = await center.synchronize(with: try bench.reminders.plan())
        await center.set(.denied)
        let status = await center.synchronize(with: try bench.reminders.plan())
        #expect(status == ReminderStatus(authorization: .denied, scheduled: 0, coverage: .off, failed: []))
        #expect(await center.waiting.isEmpty)

        bench.go("2026-12-21", "08:20")
        let list = DueList(
            day: day("2026-12-21"), ledger: try bench.ledger("2026-12-21", "2026-12-22"), products: [product],
            now: bench.clock.now, calendar: bench.calendar, preferences: ReminderPreferences()
        )
        #expect(list.items.map(\.state) == [.due])
        try bench.apply(try bench.recorder.record(.taken(), for: try #require(list.next).id))
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(taken: 1))

        await center.set(.authorized)
        #expect(await center.synchronize(with: try bench.reminders.plan()).scheduled == 35)
        #expect(await center.fireDates.first == at("2026-12-22", "08:00"))
    }

    @Test func aRefusedRequestShortensThePromisedCoverage() async throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        let center = FakeCenter()
        let third = try bench.dose("2026-12-23", "08:00")
        await center.refuse([id(third)])
        let status = await center.synchronize(with: try bench.reminders.plan())
        #expect(status.failed.map(\.id) == [id(third)])
        #expect(status.scheduled == 35)
        #expect(status.coverage == .until(at("2026-12-23", "08:00")))
    }

    /// Somebody looks over the shoulder, and the person switches the names off. The alert that is there already goes too.
    @Test func switchingNamesOffClearsAlertsThatShowOne() async throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00", "20:00"]), for: try bench.product("Еутирокс"))
        let center = FakeCenter()
        func sync() async throws { _ = await center.synchronize(with: try bench.reminders.plan()) }
        bench.preferences.reminders.showsNamesOnLockScreen = true
        try await sync()
        let morning = try bench.dose("2026-12-21", "08:00"), evening = try bench.dose("2026-12-21", "20:00")
        await center.deliver([id(morning)])
        bench.go("2026-12-21", "08:01")
        try await sync()
        #expect(await center.shown.keys.sorted() == [id(morning)], "As long as names are allowed it stays")

        bench.preferences.reminders.showsNamesOnLockScreen = false
        try await sync()
        #expect(await center.shown.isEmpty)
        #expect(try bench.dose("2026-12-21", "08:00").isOpen)
        // An alert that names nothing stays, also after the language was changed.
        await center.deliver([id(evening)])
        bench.go("2026-12-21", "20:01")
        bench.preferences.language = .english
        try await sync()
        #expect(await center.shown.keys.sorted() == [id(evening)])
    }

    // MARK: Responses

    @Test func recordingFromTheLockScreenNeedsTheSetting() throws {
        let bench = PillBench("2026-12-21", "06:00")
        bench.preferences.reminders.showsNamesOnLockScreen = true
        _ = try bench.schedule(bench.plan(["08:00"], units: 2), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "08:00")
        let taken = try bench.response(dose, .taken), skip = try bench.response(dose, .skip)
        let tap = try bench.response(dose, .open), dismiss = try bench.response(dose, .dismiss)
        bench.go("2026-12-21", "08:02")

        guard case .open(let prompt, action: .taken) = try bench.press(taken) else {
            Issue.record("Without the setting, Taken must open the dose")
            return
        }
        #expect(prompt.requestedUnits == 2 && prompt.recorded == nil)
        #expect(try bench.press(skip) == .open(prompt, action: .skip))
        #expect(try bench.press(tap) == .open(prompt, action: .open))
        #expect(try bench.press(dismiss) == .nothing)
        #expect(try bench.events().isEmpty)

        bench.preferences.reminders.recordsFromNotification = true
        #expect(try bench.press(dismiss) == .nothing)
        #expect(try bench.events().isEmpty, "Dismissing is not an answer")
        guard case .apply = try bench.press(skip) else {
            Issue.record("Skip must be recorded")
            return
        }
        #expect(try bench.press(taken) == .nothing, "The dose is answered already")
        #expect(try bench.events().map(\.status) == [.skipped])
    }

    /// Yesterday's alert was never touched and stands in the list next to the one of today. They look the same.
    @Test func anAlertFromAFinishedDayRecordsNothing() throws {
        let bench = PillBench("2026-12-20", "06:00")
        bench.recordsFromAlerts()
        let product = try bench.product(stock: 10)
        _ = try bench.schedule(bench.plan(["08:00"]), for: product)
        let yesterday = try bench.dose("2026-12-20", "08:00"), old = try bench.response(yesterday, .taken)
        let oldSkip = try bench.response(yesterday, .skip)
        bench.go("2026-12-21", "07:59")
        let new = try bench.response(try bench.dose("2026-12-21", "08:00"), .taken)
        bench.go("2026-12-21", "08:02")
        for (press, action) in [(old, ReminderAction.taken), (oldSkip, .skip)] {
            guard case .open(let prompt, action: action) = try bench.press(press) else {
                Issue.record("An old alert has to open its dose")
                return
            }
            #expect(prompt.occurrence?.id == yesterday.id)
        }
        #expect(try bench.events().isEmpty)
        try bench.press(new)
        #expect(try bench.events().map(\.planned?.slot.date) == [day("2026-12-21")])
        #expect(try bench.stock(product) == 9)
    }

    /// Two products at one hour and no names: nobody can tell which alert belongs to which tablet.
    @Test func recordingDirectlyNeedsAnAlertThatNamedTheProduct() throws {
        let bench = PillBench("2026-12-21", "06:00")
        var product = try bench.product("Магній", stock: 10)
        _ = try bench.schedule(bench.plan(["08:00"]), for: product)
        _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product("Залізо"))
        let dose = try #require(try bench.doses("2026-12-21").first { $0.productID == product.id })
        func opensTheDose(_ response: ReminderResponse) throws -> Bool {
            if case .open(let prompt, action: .taken) = try bench.press(response) { prompt.occurrence?.id == dose.id } else { false }
        }
        bench.preferences.reminders.recordsFromNotification = true
        #expect(bench.preferences.reminders.recordsDirectly == false)
        let quiet = try bench.response(dose, .taken)
        bench.go("2026-12-21", "08:01")
        #expect(try opensTheDose(quiet))
        // Names are allowed now, but the alert that is already there does not have one.
        bench.recordsFromAlerts()
        #expect(try opensTheDose(quiet))

        // The alert named a product that has another name and unit by now.
        bench.go("2026-12-21", "07:00")
        let named = try bench.response(dose, .taken)
        product.label.unit = .capsule
        try bench.apply(try bench.editor.save(product))
        bench.go("2026-12-21", "08:01")
        #expect(try opensTheDose(named))
        #expect(try bench.events().isEmpty)
        product.label.unit = .tablet
        try bench.apply(try bench.editor.save(product))
        try bench.press(named)
        #expect(try bench.events().map(\.productID) == [product.id])
    }

    /// The button works in the background, where no message would be seen.
    @Test func aButtonThatCouldNotDoItsWorkSaysSoWithoutNamingTheProduct() throws {
        let bench = PillBench("2026-12-21", "06:00")
        bench.recordsFromAlerts()
        _ = try bench.schedule(bench.plan(["21:00"]), for: try bench.product("Еутирокс"))
        let dose = try bench.dose("2026-12-21", "21:00"), snooze = try bench.response(dose, .snooze)
        bench.go("2026-12-22", "08:00")
        #expect(try bench.press(snooze) == .refused(.tooLateToSnooze(dose.id)))
        let notice = try #require(ReminderRequest.notDone(snooze, at: bench.clock.now, language: .ukrainian))
        #expect(notice.content == .notDone(.snooze) && !"\(notice)".contains("Еутирокс"))

        // Planning leaves it alone, and touching it opens the dose.
        let changes = try bench.reminders.plan().changes(
            from: [PendingReminder(id: notice.id, fingerprint: notice.fingerprint)],
            delivered: [PendingReminder(id: notice.id, fingerprint: notice.fingerprint)], authorization: .authorized
        )
        #expect(!changes.cancel.contains(notice.id) && !changes.clearDelivered.contains(notice.id))
        let tap = ReminderResponse(id: notice.id, fingerprint: notice.fingerprint, action: "open")
        #expect(try bench.press(tap) == .open(try bench.recorder.prompt(for: dose.id), action: .open))
        #expect(ReminderRequest.notDone(ReminderResponse(id: "refresh", fingerprint: nil, action: "open"), at: .now, language: .english) == nil)
    }

    @Test func snoozeFromAnAlertRepeatsHarmlesslyAndIsIgnoredAfterCompletion() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        bench.recordsFromAlerts()
        let dose = try bench.dose("2026-12-21", "08:00")
        let snooze = try bench.response(dose, .snooze)
        bench.go("2026-12-21", "08:01")
        try bench.press(snooze)
        #expect(try bench.dose("2026-12-21", "08:00").snoozedUntil == at("2026-12-21", "08:16"))
        bench.go("2026-12-21", "08:05")
        try bench.press(snooze)
        #expect(try bench.dose("2026-12-21", "08:00").snoozedUntil == at("2026-12-21", "08:16"))

        // The second alert is a new one, and its button works.
        let again = try bench.response(dose, .snooze), taken = try bench.response(dose, .taken)
        bench.go("2026-12-21", "08:16")
        try bench.press(again)
        #expect(try bench.dose("2026-12-21", "08:00").snoozedUntil == at("2026-12-21", "08:31"))
        #expect(try bench.press(taken) == .refused(.staleAlert(dose.id)), "That alert was for 08:16, the dose now waits for 08:31")
        try bench.press(try bench.response(dose, .taken))
        #expect(try bench.events().map(\.status) == [.taken])
        #expect(try bench.press(snooze) == .nothing)
        #expect(try bench.dose("2026-12-21", "08:00").doseID != nil)
    }

    /// S12: an alert that was already on the lock screen when the schedule changed.
    @Test func anAlertFromAnEarlierScheduleIsRefusedWithAReason() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try bench.product(stock: 10)
        let scheduleID = try bench.schedule(bench.plan(["20:00"]), for: product)
        bench.recordsFromAlerts()
        let old = try bench.dose("2026-12-21", "20:00")
        let response = try bench.response(old, .taken)
        var plan = try bench.currentPlan(scheduleID)
        plan.slots[0].time = LocalTime(text: "21:00")!
        try bench.apply(try bench.editor.editSchedule(scheduleID, to: plan).transaction)
        let new = try bench.dose("2026-12-21", "21:00")

        bench.go("2026-12-21", "20:01")
        #expect(try bench.press(response) == .refused(.superseded(old.id, replacement: new.id)))
        #expect(throws: DoseError.superseded(old.id, replacement: new.id)) {
            _ = try bench.recorder.record(.taken(), for: old.id)
        }
        #expect(try bench.events().isEmpty)
        #expect(try bench.stock(product) == 10)
        try bench.apply(try bench.recorder.record(.taken(), for: new.id))
        #expect(try bench.press(response) == .refused(.superseded(old.id, replacement: new.id)))
        #expect(try bench.events().count == 1)
        #expect(try bench.stock(product) == 9)
    }

    @Test func malformedResponsesNeverReachTheDiary() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        bench.recordsFromAlerts()
        let good = try bench.response(try bench.dose("2026-12-21", "08:00"), .taken)
        bench.go("2026-12-21", "08:00")
        let fingerprint = try #require(good.fingerprint)
        let bad: [ReminderResponse] = [
            .init(id: "", fingerprint: fingerprint, action: "taken"),
            .init(id: "dose.", fingerprint: fingerprint, action: "taken"),
            .init(id: "dose.123", fingerprint: fingerprint, action: "taken"),
            .init(id: String(good.id.dropFirst(5)), fingerprint: fingerprint, action: "taken"),
            .init(id: good.id.lowercased(), fingerprint: fingerprint, action: "taken"),
            .init(id: good.id + " ", fingerprint: fingerprint, action: "taken"),
            .init(id: good.id, fingerprint: nil, action: "taken"),
            .init(id: good.id, fingerprint: "", action: "taken"),
            .init(id: good.id, fingerprint: "yesterday/" + UUID().uuidString, action: "taken"),
            .init(id: good.id, fingerprint: String(fingerprint.dropLast()), action: "taken"),
            .init(id: good.id, fingerprint: "+" + fingerprint, action: "taken"),
            .init(id: good.id, fingerprint: fingerprint.lowercased(), action: "taken"),
            .init(id: good.id, fingerprint: fingerprint, action: "takenTwice"),
            .init(id: good.id, fingerprint: fingerprint, action: ""),
        ]
        for response in bad { #expect(try bench.press(response) == .refused(.malformedReminder), "\(response)") }
        // Well formed, for a moment no clock will reach.
        let absurd = ReminderResponse(id: good.id, fingerprint: "\(Int64.max)/\(UUID().uuidString)", action: "taken")
        #expect(try bench.press(absurd) == .refused(.staleAlert(try bench.dose("2026-12-21", "08:00").id)))
        let unknown = UUID()
        #expect(try bench.press(.init(id: ReminderIntent.id(for: unknown), fingerprint: fingerprint, action: "taken"))
            == .refused(.unknownOccurrence(unknown)))
        #expect(try bench.events().isEmpty)
        #expect(try bench.press(.init(id: "refresh", fingerprint: fingerprint, action: "open")) == .showList)
        try bench.press(good)
        #expect(try bench.events().count == 1)
    }

    /// The last dose of a course was taken early, and then its time changed. Nothing is left to plan, so nothing
    /// may ask the person to open the app.
    @Test func aCourseAnsweredToItsEndNeedsNoRefresh() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(
            bench.plan(["20:00", "21:00"], through: "2026-12-21"), for: try bench.product()
        )
        bench.go("2026-12-21", "12:00")
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "21:00").id))
        bench.go("2026-12-21", "12:30")
        var plan = try bench.currentPlan(scheduleID)
        plan.slots[1].time = LocalTime(text: "23:00")!
        try bench.apply(try bench.editor.editSchedule(scheduleID, to: plan).transaction)
        let reminders = try bench.reminders.plan()
        #expect(reminders.coverage == .complete)
        #expect(reminders.requests.map(\.fireDate) == [at("2026-12-21", "20:00")])
    }

    /// The alert was put off, and then the person changed the schedule. Whether it still rings is their latest choice.
    @Test func aSnoozedAlertFollowsTheLatestSchedule() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "08:00")
        func edit(_ change: (inout SchedulePlan) -> Void) throws {
            var plan = try bench.currentPlan(scheduleID)
            change(&plan)
            try bench.apply(try bench.editor.editSchedule(scheduleID, to: plan).transaction)
        }
        func alert() throws -> Date? {
            try bench.reminders.plan().requests.first { $0.id == ReminderIntent.id(for: dose.id) }?.fireDate
        }
        bench.go("2026-12-21", "08:05")
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-21", "09:00")))
        try edit { $0.slots[0].time = LocalTime(text: "10:00")! }
        #expect(try alert() == at("2026-12-21", "09:00"))
        bench.go("2026-12-21", "08:10")
        try bench.apply(try bench.editor.pauseSchedule(scheduleID))
        #expect(try alert() == nil)
        bench.go("2026-12-21", "08:15")
        try bench.apply(try bench.editor.resumeSchedule(scheduleID))
        #expect(try alert() == at("2026-12-21", "09:00"))
        try edit { $0.remindersEnabled = false }
        #expect(try alert() == nil)
    }

    /// Put off at 08:01, stopped at 08:05. The dose stays in the list, and nothing rings for a schedule that is over.
    @Test func stoppingASchedulePutsItsSnoozedAlertToRest() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00"]), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "08:00")
        func alerts() throws -> [Date] { try bench.reminders.plan().requests.prefix(1).map(\.fireDate) }
        bench.go("2026-12-21", "08:01")
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-21", "08:16")))
        bench.go("2026-12-21", "08:05")
        let stop = try #require(try bench.apply(try bench.editor.stopSchedule(scheduleID)))
        #expect(try alerts() == [] && bench.times("2026-12-21") == ["08:00"])
        try bench.engine.undo(stop.operation.id)
        #expect(try alerts() == [at("2026-12-21", "08:16")])
        // Asked for after the stop it is a new wish.
        try bench.apply(try bench.editor.stopSchedule(scheduleID))
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-21", "08:20")))
        #expect(try alerts() == [at("2026-12-21", "08:20")])
    }

    /// "Today follows the old schedule", and the old one has alerts.
    @Test func alertsSwitchedOffFromTomorrowStillRingTonight() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let scheduleID = try bench.schedule(bench.plan(["08:00", "20:00"]), for: try bench.product())
        bench.go("2026-12-21", "12:00")
        var plan = try bench.currentPlan(scheduleID)
        plan.slots.removeLast()
        plan.remindersEnabled = false
        try bench.apply(try bench.editor.editSchedule(scheduleID, to: plan, startingTomorrow: true).transaction)
        #expect(try bench.reminders.plan().requests.map(\.fireDate) == [at("2026-12-21", "20:00")])
    }

    /// Tonight's alert was put off by half an hour in Kyiv. In London the dose itself is two hours later.
    @Test func confirmedTravelDropsASnoozeForTheOldMoment() throws {
        let bench = PillBench("2026-12-21", "20:00")
        _ = try bench.schedule(bench.plan(["21:00"], zone: .followLocal), for: try bench.product())
        let dose = try bench.dose("2026-12-21", "21:00")
        try bench.apply(try bench.recorder.snooze(dose.id, until: at("2026-12-21", "21:30")))
        #expect(try bench.reminders.plan().requests.first?.fireDate == at("2026-12-21", "21:30"))
        bench.zone = TimeZone(identifier: "Europe/London")!
        try bench.apply(try bench.planner.travelChange()?.transaction)
        #expect(try bench.reminders.plan().requests.first?.fireDate == bench.moment("2026-12-21", "21:00"))
    }

    /// Travel was confirmed, but the alert for the old moment was already waiting and rings anyway.
    @Test func anAlertForAnEarlierMomentOpensTheReview() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try bench.schedule(bench.plan(["21:00"], zone: .followLocal), for: try bench.product())
        bench.recordsFromAlerts()
        let dose = try bench.dose("2026-12-21", "21:00")
        let response = try bench.response(dose, .taken)
        bench.zone = TimeZone(identifier: "Europe/London")!
        try bench.apply(try bench.planner.travelChange()?.transaction)
        bench.clock.now = at("2026-12-21", "21:00")
        #expect(try bench.press(response) == .refused(.staleAlert(dose.id)))
        #expect(try bench.events().isEmpty)
    }
}
