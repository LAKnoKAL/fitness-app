import Foundation
import SQLite3
import Testing
import TrackerDomain
import TrackerStore
@testable import Tracker

/// The state every screen shares: which day it is, and that a changed setting reaches everything at once.
@MainActor
@Suite struct AppModelTests {
    /// Clock a test can move by hand.
    private final class Clock: TimeSource, @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv")

    private func at(_ iso: String, _ time: String) -> Date { kyiv.instant(on: LocalDate(iso: iso)!, at: LocalTime(text: time)!) }

    /// The app before its diary is open. The same directory again is the same diary after a relaunch.
    private func model(_ clock: Clock, in directory: URL? = nil) -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: directory
                ?? URL.temporaryDirectory.appending(path: "app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.clock = clock
        configuration.usesFakeServices = true
        return AppModel(configuration: configuration)
    }

    private func open(_ clock: Clock, in directory: URL? = nil) async -> AppModel {
        let app = model(clock, in: directory)
        await app.open()
        return app
    }

    /// The app often stays in memory overnight. Breakfast must not land in yesterday.
    @Test func theNextMorningOpensOnTheNewDay() async throws {
        let clock = Clock(at("2026-12-28", "21:00")), app = await open(clock)
        #expect(app.phase == .ready && app.today.iso == "2026-12-28" && app.selectedDay == app.today)
        clock.now = at("2026-12-29", "08:00")
        await app.becameActive()
        #expect(app.today.iso == "2026-12-29" && app.selectedDay.iso == "2026-12-29")
        #expect(app.calendar.localDate(of: app.blankMeal().instant).iso == "2026-12-29")
    }

    @Test func aDayPickedOnPurposeStays() async throws {
        let clock = Clock(at("2026-12-28", "21:00")), app = await open(clock)
        app.selectedDay = LocalDate(iso: "2026-12-20")!
        clock.now = at("2026-12-29", "08:00")
        await app.becameActive()
        #expect(app.today.iso == "2026-12-29" && app.selectedDay.iso == "2026-12-20")
    }

    /// 00:30 in Kyiv is still the evening before in New York.
    @Test func aNewZoneMovesTheDayAndEverythingThatFollowsIt() async throws {
        let app = await open(Clock(at("2026-12-28", "00:30")))
        let changes = app.changeCount
        try await app.changePreferences { $0.reportingZoneID = "America/New_York" }
        #expect(app.today.iso == "2026-12-27" && app.selectedDay.iso == "2026-12-27")
        #expect(app.changeCount > changes, "Screens load again with the new days")
    }

    @Test func settingsSurviveAReopenedDiary() async throws {
        let clock = Clock(at("2026-12-28", "12:00")), app = await open(clock)
        try await app.changePreferences { $0.energyUnit = .kJ }
        #expect(await open(clock, in: app.diaryDirectory).preferences.energyUnit == .kJ)
    }

    /// Two switches turned one right after the other. The second was once refused, because the first was still on its way.
    @Test func settingsChangedTogetherAllCount() async throws {
        let app = await open(Clock(at("2026-12-28", "12:00")))
        try await app.changePreferences { $0.hasFinishedOnboarding = true }
        let changes: [(inout Preferences) -> Void] = [
            { $0.diet.isLactoseIntolerant = true }, { $0.diet.hasMilkAllergy = true }, { $0.diet.hasMilkAllergy = false },
            { $0.energyUnit = .kJ },
        ]
        let running = changes.map { change in Task { try await app.changePreferences(change) } }
        for task in running { try await task.value }
        let saved = app.preferences
        #expect(saved.diet.isLactoseIntolerant && !saved.diet.hasMilkAllergy && saved.energyUnit == .kJ && saved.hasFinishedOnboarding)
        #expect(try await app.load { try $0.find(Preferences.self, Preferences.recordID)?.value } == saved)
    }

    /// An import, or the hours of the day in the pills settings, are saved in the same moment.
    @Test func aSettingSavedFromElsewhereMeanwhileStaysToo() async throws {
        let app = await open(Clock(at("2026-12-28", "12:00")))
        try await app.changePreferences { $0.hasFinishedOnboarding = true }
        let elsewhere = Task {
            try await app.update { store in
                guard let stored = try store.find(Preferences.self, Preferences.recordID) else { return nil }
                var changed = stored.value
                changed.market = "PL"
                var transaction = DiaryTransaction(action: .savePreferences, isUserVisible: false)
                try transaction.update(changed, expecting: stored.revision)
                return transaction
            }
        }
        let here = Task { try await app.changePreferences { $0.energyUnit = .kJ } }
        _ = try await (elsewhere.value, here.value)
        #expect(app.preferences.market == "PL" && app.preferences.energyUnit == .kJ)
    }

    // MARK: Drafts

    private func logMeal(from draftID: UUID, in app: AppModel) async throws -> UUID {
        let food = FoodSnapshot(name: "Риба", nutrients: NutrientVector(energy: 130, protein: nil, fat: nil, carbohydrate: nil))
        var meal = app.blankMeal()
        meal.components = [MealComponent(food: food, quantity: EnteredQuantity(200, .gram))]
        let entry = EntryConfirmation(meal: meal, isPlan: false, operationID: UUID(), draftID: draftID)
        return try #require(try await app.perform { try entry.preview(with: $0) }).operation.id
    }

    /// Logged from photos, the conversation closed, and taken back on Today: the draft is there again, photos included.
    @Test func anEntryTakenBackAtOnceBringsItsDraftWithThePictures() async throws {
        let app = await open(Clock(at("2026-12-28", "12:00"))), draftID = UUID()
        // Two pasted photos once got the same name, and the app ended.
        await app.drafts.keep(draftID, mode: .log, note: "обід", pictures: [("img-1", Data([1])), ("img-1", Data([2]))], in: app)
        let operation = try await logMeal(from: draftID, in: app)
        await app.drafts.tidy(in: app)
        #expect(app.undoOffer?.id == operation)
        #expect(try await app.drafts.content(of: draftID, in: app) == nil, "It has become an entry")
        try await app.undo(operation)
        let content = try #require(try await app.drafts.content(of: draftID, in: app))
        #expect(content.pictures.map(\.data) == [Data([2])] && content.draft.content.note == "обід")
    }

    /// Later nothing is left of it, while the entry can still be taken back in the diary.
    @Test func aFinishedDraftIsRemovedForGoodOnceTheOfferHasEnded() async throws {
        let app = await open(Clock(at("2026-12-28", "12:00"))), draftID = UUID()
        await app.drafts.keep(draftID, mode: .log, note: "обід", pictures: [("img-1", Data([1]))], in: app)
        let operation = try await logMeal(from: draftID, in: app)
        app.dismissUndoOffer(operation)
        await app.drafts.undoOfferEnded(in: app)
        #expect(try await app.load { try $0.findIncludingDeleted(AssistantDraft.self, draftID) } == nil)
        #expect(!FileManager.default.fileExists(atPath: app.diaryDirectory.appending(path: "Drafts/" + draftID.uuidString).path()))
        try await app.undo(operation)
        #expect(try await app.load { try $0.fetch(MealEntry.self).count } == 0)
    }

    @Test func discardedAndOldThingsLeaveNoWordsBehind() async throws {
        let clock = Clock(at("2026-12-20", "12:00")), app = await open(clock)
        let discarded = UUID(), forgotten = UUID()
        for id in [discarded, forgotten] { await app.drafts.keep(id, mode: .log, note: "обід", pictures: [("img-1", Data([1]))], in: app) }
        func say(_ text: String) async throws {
            let line = AssistantMessage(role: .person, text: text, createdAt: clock.now)
            try await app.update(isUpkeep: true) { _ in
                var transaction = DiaryTransaction(action: .saveMessage, isUserVisible: false)
                try transaction.create(line)
                return transaction
            }
        }
        try await say("гречка 200 г")
        await app.drafts.discard(discarded, in: app)
        #expect(app.drafts.open.map(\.id) == [forgotten])
        #expect(try await app.load { try $0.fetch(AssistantDraft.self, RecordQuery(includeDeleted: true)).map(\.id) } == [forgotten])

        clock.now = at("2026-12-28", "12:00")
        try await say("рис 100 г")
        await app.becameActive()
        #expect(app.drafts.open.isEmpty)
        let left = try await app.load { store in
            (try store.fetch(AssistantDraft.self, RecordQuery(includeDeleted: true)).count, try store.fetch(AssistantMessage.self).map(\.value.text))
        }
        #expect(left.0 == 0 && left.1 == ["рис 100 г"])
    }

    // MARK: Opening

    /// A button on an alert starts the app without a screen, and the first screen comes later.
    @Test func openingTheDiaryAgainChangesNothing() async throws {
        let app = model(Clock(at("2026-12-28", "12:00")))
        async let first: Void = app.open()
        async let second: Void = app.open()
        _ = await (first, second)
        #expect(app.phase == .ready)
        app.selectedDay = LocalDate(iso: "2026-12-20")!
        let changes = app.changeCount
        await app.open()
        #expect(app.phase == .ready && app.changeCount == changes && app.selectedDay.iso == "2026-12-20")
    }

    /// Before the first unlock after a restart no file can be read. The diary opens by itself once the app is looked at.
    @Test func aDiaryThatCouldNotBeReadOpensWhenTheAppComesToTheFront() async throws {
        let clock = Clock(at("2026-12-28", "12:00")), directory = await open(clock).diaryDirectory
        let path = directory.path(percentEncoded: false), files = FileManager.default
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        let app = await open(clock, in: directory)
        #expect(app.phase == .failed(tr("error.notOpened")))
        await app.becameActive()
        #expect(app.phase == .failed(tr("error.notOpened")) && !app.isDamaged, "Nothing changed, so it cannot open yet")

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        await app.becameActive()
        #expect(app.phase == .ready)
    }

    /// The directory of a diary that opens, although the pages with its weights are broken.
    private func partlyBrokenDiary(_ clock: Clock) async throws -> URL {
        let whole = await open(clock), directory = whole.diaryDirectory
        try await whole.changePreferences { $0.hasFinishedOnboarding = true }
        do {
            let database = try await DiaryDatabase.open(.directory(directory), clock: clock)
            var transaction = DiaryTransaction(action: .logWeight)
            for number in 0..<600 {
                try transaction.create(WeightEntry(kilograms: Rational(60 + number % 30), instant: clock.now, zoneID: "Europe/Kyiv"))
            }
            try await database.apply(transaction)
        }
        let store = directory.appending(path: "diary.store")
        // As long as the first app is open, the newest changes are in the second file only. They belong in the first one
        // before that is broken.
        var connection: OpaquePointer?
        #expect(sqlite3_open(store.path(percentEncoded: false), &connection) == SQLITE_OK)
        #expect(sqlite3_exec(connection, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(connection)
        #expect(try Data(contentsOf: directory.appending(path: "diary.store-wal")).isEmpty)
        // Only pages with weights are broken. The one with the settings stays whole.
        var bytes = try Data(contentsOf: store), broken = 0
        for start in stride(from: 4096, to: bytes.count, by: 4096) {
            let page = start..<min(start + 4096, bytes.count)
            guard bytes[page].range(of: Data("kilograms".utf8)) != nil,
                  bytes[page].range(of: Data("hasFinishedOnboarding".utf8)) == nil else { continue }
            bytes.replaceSubrange(page, with: Data(repeating: 0x5A, count: page.count))
            broken += 1
        }
        #expect(broken > 5)
        try bytes.write(to: store)
        return directory
    }

    /// A larger diary often still opens, because only some of its pages are broken. Then no screen shows anything.
    @Test func aDiaryThatIsPartlyBrokenLeadsToTheSameWayOut() async throws {
        let clock = Clock(at("2026-12-28", "12:00")), app = await open(clock, in: try await partlyBrokenDiary(clock))
        #expect(app.preferences.hasFinishedOnboarding, "It opened, and the settings are in the part that is left")
        await #expect(throws: (any Error).self) { try await app.load { try $0.fetch(WeightEntry.self).count } }
        #expect(app.isDamaged && app.phase == .failed(tr("error.damaged")))
        try await app.startAgain()
        #expect(app.phase == .ready)
        #expect(try await app.load { try $0.fetch(WeightEntry.self).count } == 0)
    }

    /// The file was broken by a power loss. The person gets a new diary, and the old file stays for whoever can repair it.
    @Test func aDamagedDiaryCanBeSetAsideAndStartedAgain() async throws {
        let clock = Clock(at("2026-12-28", "12:00")), directory = await open(clock).diaryDirectory
        // A store that is broken alone is repaired from the newest changes, which stand in the second file.
        for name in ["diary.store", "diary.store-wal"] {
            try Data(repeating: 0x41, count: 5000).write(to: directory.appending(path: name), options: .atomic)
        }
        let app = await open(clock, in: directory)
        #expect(app.isDamaged && app.phase == .failed(tr("error.damaged")))
        await app.becameActive()
        #expect(app.isDamaged, "Looking at the app again repairs nothing")
        #expect(app.damagedFiles.first?.deletingLastPathComponent().path() == directory.path())

        try await app.startAgain()
        #expect(app.phase == .ready && !app.isDamaged && !app.preferences.hasFinishedOnboarding)
        let kept = try #require(app.damagedFiles.first)
        #expect(try Data(contentsOf: kept) == Data(repeating: 0x41, count: 5000))
        try await app.changePreferences { $0.hasFinishedOnboarding = true }
        #expect(await open(clock, in: directory).preferences.hasFinishedOnboarding)
        try app.removeDamagedFiles()
        #expect(app.damagedFiles.isEmpty)
    }

    /// Single records cannot be removed from a broken file, and on a full phone there is no room to. The files still can.
    @Test func aPartlyBrokenDiaryCanBeErased() async throws {
        let clock = Clock(at("2026-12-28", "12:00")), app = await open(clock, in: try await partlyBrokenDiary(clock))
        try await app.eraseDiary()
        #expect(app.phase == .ready && !app.isDamaged && !app.preferences.hasFinishedOnboarding && app.damagedFiles.isEmpty)
        #expect(try await app.load { try $0.fetch(WeightEntry.self, .all).count } == 0)
        #expect(await open(clock, in: app.diaryDirectory).phase == .ready)
    }

    /// Lunch at one o'clock in New York is lunch, although it is evening in Kyiv.
    @Test func theClockOfThePhoneNamesTheMealOnATrip() async throws {
        let clock = Clock(at("2026-12-28", "20:00")), app = await open(clock)
        await app.reminders.pretendTravel(to: TimeZone(identifier: "America/New_York")!)
        #expect(app.localTime(of: clock.now).text == "13:00")
    }

    @Test func erasingLeavesNothingOfTheDiary() async throws {
        let app = await open(Clock(at("2026-12-28", "12:00")))
        try await app.changePreferences { $0.hasFinishedOnboarding = true }
        _ = try await app.update { _ in
            var transaction = DiaryTransaction(action: .logWeight)
            try transaction.create(WeightEntry(kilograms: 80, instant: .now, zoneID: "Europe/Kyiv"))
            return transaction
        }
        try await app.eraseDiary()
        #expect(app.phase == .ready && !app.preferences.hasFinishedOnboarding && app.undoOffer == nil)
        #expect(try await app.load { try $0.fetch(WeightEntry.self, .all).count + $0.operations(limit: 10).count } == 0)
    }
}
