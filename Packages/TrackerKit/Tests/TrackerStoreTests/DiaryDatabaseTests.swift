import Foundation
import Testing
import TrackerDomain
@testable import TrackerStore

@Suite struct DiaryDatabaseTests {
    private let calendar = ReportingCalendar()
    private let clock = FixedTimeSource(ReportingCalendar().instant(on: LocalDate(iso: "2026-12-21")!, at: .noon))

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "tracker-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func fish(grams: Rational = 200, on iso: String = "2026-12-21") -> MealEntry {
        let food = FoodSnapshot(
            name: "Риба", nutrients: NutrientVector(energy: 130, protein: "5.2", fat: "8.1", carbohydrate: "8.3"),
            packaging: Packaging(netWeight: 500)
        )
        return MealEntry(
            slot: .lunch, state: .consumed, instant: calendar.instant(on: LocalDate(iso: iso)!, at: .noon),
            zoneID: "Europe/Kyiv", components: [MealComponent(food: food, quantity: EnteredQuantity(grams, .gram))]
        )
    }

    private func energy(_ database: DiaryDatabase, _ period: ReportPeriod, _ iso: String) async throws -> Rational? {
        let calendar = calendar
        return try await database.read { engine in
            let range = calendar.range(period, containing: LocalDate(iso: iso)!)
            let meals = try engine.fetch(MealEntry.self, RecordQuery(instants: calendar.interval(of: range)))
            return IntakeLedger(range: range, calendar: calendar, meals: meals.map(\.value), reviews: []).energy
        }
    }

    private func edit(_ database: DiaryDatabase, _ body: @escaping @Sendable (DiaryEditor) throws -> ChangePreview)
        async throws -> TransactionReceipt {
        let calendar = calendar, clock = clock
        return try #require(try await database.update { engine in
            try body(DiaryEditor(reader: engine, calendar: calendar, clock: clock)).transaction
        })
    }

    /// Log, edit, close the app, open it again, undo.
    @Test func entriesAndUndoSurviveARelaunch() async throws {
        let directory = temporaryDirectory()
        defer { try? ProtectedDirectory.remove(directory) }
        let meal = fish()
        let editID: UUID
        do {
            let database = try await DiaryDatabase.open(.directory(directory), clock: clock)
            _ = try await edit(database) { try $0.add(meal, as: .consumed) }
            let receipt = try await edit(database) {
                try $0.setPortion(mealID: meal.id, componentID: meal.components[0].id, to: EnteredQuantity(100, .gram))
            }
            editID = receipt.operation.id
            #expect(try await energy(database, .day, "2026-12-21") == 130)
        }
        let reopened = try await DiaryDatabase.open(.directory(directory), clock: clock)
        #expect(try await energy(reopened, .month, "2026-12-21") == 130)
        #expect(try await reopened.read { try $0.latestUndoable()?.id } == editID)
        try await reopened.undo(editID)
        #expect(try await energy(reopened, .day, "2026-12-21") == 260)

        let again = try await DiaryDatabase.open(.directory(directory), clock: clock)
        #expect(try await energy(again, .week, "2026-12-21") == 260)
        let versions = try await again.read { engine in
            try engine.history(of: MealEntry.self, meal.id).map { $0.record.value.totals[.energy].known }
        }
        #expect(versions == [260, 130, 260])
    }

    /// A year of entries in one transaction, like a restored backup. Looking every row up among all unsaved ones once
    /// took minutes, so the limit is what this test is about.
    @Test(.timeLimit(.minutes(1))) func aYearIsWrittenAndTakenBackAtOnce() async throws {
        let directory = temporaryDirectory()
        defer { try? ProtectedDirectory.remove(directory) }
        let database = try await DiaryDatabase.open(.directory(directory), clock: clock)
        let first = LocalDate(iso: "2026-01-01")!
        let meals = (0..<1500).map { fish(on: first.adding(days: $0 % 350).iso) }
        let receipt = try await edit(database) { try $0.add(meals, action: .importData) }
        #expect(try await database.read { try $0.fetch(MealEntry.self).count } == 1500)
        try await database.undo(receipt.operation.id)
        #expect(try await database.read { try $0.fetch(MealEntry.self).count } == 0)
    }

    @Test func storeDirectoryIsLeftOutOfBackups() async throws {
        let directory = temporaryDirectory()
        defer { try? ProtectedDirectory.remove(directory) }
        let database = try await DiaryDatabase.open(.directory(directory), clock: clock)
        let meal = fish()
        _ = try await edit(database) { try $0.add(meal, as: .consumed) }
        #expect(try ProtectedDirectory.isExcludedFromBackup(directory))
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        #expect(files.contains("diary.store"))
    }

    @Test func rejectedChangeRollsBackOnDisk() async throws {
        let database = try await DiaryDatabase.open(.inMemory, clock: clock)
        let meal = fish(), other = fish(on: "2026-12-20")
        _ = try await edit(database) { try $0.add(meal, as: .consumed) }
        var broken = DiaryTransaction(action: .logMeal)
        try broken.create(other)
        try broken.update(meal, expecting: 9)
        await #expect(throws: StoreError.conflict(meal.key, expected: 9, actual: 1)) { try await database.apply(broken) }
        #expect(try await database.read { try $0.fetch(MealEntry.self).count } == 1)
        #expect(try await energy(database, .week, "2026-12-20") == nil)
        // The context stays usable afterwards.
        _ = try await edit(database) { try $0.add(other, as: .consumed) }
        #expect(try await energy(database, .week, "2026-12-20") == 260)
    }

    @Test func concurrentDuplicatesProduceOneEntry() async throws {
        let commits = Counter()
        let database = try await DiaryDatabase.open(.inMemory, clock: clock) { _ in commits.increment() }
        let meal = fish()
        var transaction = DiaryTransaction(action: .logMeal)
        try transaction.create(meal)
        let copy = transaction
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask { try await database.apply(copy) } }
            try await group.waitForAll()
        }
        #expect(try await database.read { try $0.fetch(MealEntry.self).count } == 1)
        #expect(commits.value == 1)
    }

    /// The second dish of an order was once reported as saved although the store had only recognised the operation
    /// that was taken back before.
    @Test func repeatingWhatWasTakenBackIsRefusedAloud() async throws {
        let commits = Counter()
        let database = try await DiaryDatabase.open(.inMemory, clock: clock) { _ in commits.increment() }
        let meal = fish(), undo = UUID()
        var transaction = DiaryTransaction(action: .logMeal)
        try transaction.create(meal)
        let logged = transaction
        try await database.apply(logged)
        #expect(try await database.apply(logged).wasReplay)
        try await database.undo(logged.operationID, as: undo)
        let refused = StoreError.alreadyUndone(logged.operationID)
        await #expect(throws: refused) { try await database.apply(logged) }
        await #expect(throws: refused) { try await database.update { _ in logged } }
        #expect(try await database.read { try $0.fetch(MealEntry.self).isEmpty } && commits.value == 2)
        // Once the undo is undone the entry is there again, and the repeat is as harmless as before.
        try await database.undo(undo)
        #expect(try await database.apply(logged).wasReplay)
    }

    @Test func queriesMatchTheReferenceBackend() async throws {
        let database = try await DiaryDatabase.open(.inMemory, clock: clock)
        let reference = StoreEngine(backend: InMemoryBackend(), clock: clock)
        let batch = Batch(name: "Суп", createdAt: clock.now, zoneID: "Europe/Kyiv", ingredients: fish().components)
        var meals = (0..<30).map { fish(grams: Rational($0 + 1), on: LocalDate(iso: "2026-12-01")!.adding(days: $0).iso) }
        meals.append(MealEntry(slot: .dinner, state: .planned, instant: clock.now, zoneID: "Europe/Kyiv", components: [
            DiaryEditor.component(of: batch, EnteredQuantity(1, .batch, fraction: Rational(1, 2))),
        ]))
        for meal in meals {
            var transaction = DiaryTransaction(action: .logMeal)
            try transaction.create(meal)
            try await database.apply(transaction)
            try reference.apply(transaction)
        }
        for date in ["2026-12-05", "2026-12-24"] {
            var review = DiaryTransaction(action: .reviewDay)
            try review.create(DayReview(date: LocalDate(iso: date)!, intakeComplete: true))
            try await database.apply(review)
            try reference.apply(review)
        }
        let week = calendar.interval(of: calendar.week(containing: LocalDate(iso: "2026-12-10")!))
        let queries: [RecordQuery] = [
            .all, RecordQuery(instants: week), RecordQuery(linkedTo: batch.id), RecordQuery(statuses: ["planned"]),
            RecordQuery(instants: week.lowerBound..<week.lowerBound), RecordQuery(group: UUID()),
        ]
        for query in queries {
            let stored = try await database.read { try Set($0.fetch(MealEntry.self, query).map(\.id)) }
            #expect(stored == Set(try reference.fetch(MealEntry.self, query).map(\.id)))
        }
        let days = RecordQuery(days: DayRange(start: LocalDate(iso: "2026-12-05")!, end: LocalDate(iso: "2026-12-24")!))
        #expect(try await database.read { try $0.fetch(DayReview.self, days).count } == 1)
    }

    @Test func eraseRemovesEverything() async throws {
        let directory = temporaryDirectory()
        defer { try? ProtectedDirectory.remove(directory) }
        let database = try await DiaryDatabase.open(.directory(directory), clock: clock)
        let meal = fish()
        _ = try await edit(database) { try $0.add(meal, as: .consumed) }
        try await database.cacheHealth(["steps/2026-12-21": Data("8000".utf8)], at: clock.now)
        try await database.eraseEverything()
        #expect(try await database.read { try $0.fetch(MealEntry.self, RecordQuery(includeDeleted: true)).isEmpty })
        #expect(try await database.read { try $0.operations(limit: 5).isEmpty })
        #expect(try await database.cachedHealth(["steps/2026-12-21"]).isEmpty)
        _ = try await edit(database) { try $0.add(meal, as: .consumed) }
        #expect(try await energy(database, .day, "2026-12-21") == 260)
    }

    @Test func healthCacheReplacesInsteadOfAdding() async throws {
        let database = try await DiaryDatabase.open(.inMemory, clock: clock)
        for value in ["2600", "2600", "2400"] {
            try await database.cacheHealth(["burn": Data(value.utf8)], at: clock.now)
        }
        #expect(try await database.cachedHealth(["burn", "missing"]) == ["burn": Data("2400".utf8)])
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
