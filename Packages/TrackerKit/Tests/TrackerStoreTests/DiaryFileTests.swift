import Foundation
import SQLite3
import SwiftData
import Testing
import TrackerDomain
@testable import TrackerStore

/// The layout a later version of the app might have: one more column.
private enum LaterSchema: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 1, 0)
    static var models: [any PersistentModel.Type] {
        [StoredRecord.self, TrackerSchemaV1.StoredRevision.self, TrackerSchemaV1.StoredOperation.self, TrackerSchemaV1.StoredHealthCache.self]
    }

    @Model final class StoredRecord {
        @Attribute(.unique) var key: String
        var kind: String
        var recordID: UUID
        var revision: Int
        var stateID: UUID
        var isRemoved: Bool
        var updatedAt: Date
        var instant: Date
        var dayNumber: Int
        var groupID: String
        var status: String
        var links: String
        var payloadVersion: Int
        var payload: Data
        var indexPayload: Data
        var addedLater: String = "nothing yet"

        init(key: String) {
            self.key = key
            (kind, recordID, revision, stateID, isRemoved) = ("weight", UUID(), 1, UUID(), false)
            (updatedAt, instant, dayNumber, groupID, status, links) = (.distantPast, .distantPast, 0, "", "", "")
            (payloadVersion, payload, indexPayload) = (1, Data(), Data())
        }
    }
}

@Suite struct DiaryFileTests {
    private let clock = FixedTimeSource(ReportingCalendar().instant(on: LocalDate(iso: "2026-12-21")!, at: .noon))
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: "diary-file-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var store: URL { directory.appending(path: "diary.store") }

    private func open() async throws -> DiaryDatabase { try await DiaryDatabase.open(.directory(directory), clock: clock) }

    private func log(_ count: Int, in database: DiaryDatabase) async throws {
        var transaction = DiaryTransaction(action: .logWeight)
        for number in 0..<count {
            try transaction.create(WeightEntry(kilograms: Rational(60 + number % 30), instant: clock.now, zoneID: "Europe/Kyiv"))
        }
        try await database.apply(transaction)
    }

    private func weights(in database: DiaryDatabase) async throws -> Int { try await database.read { try $0.fetch(WeightEntry.self).count } }

    // MARK: Version

    /// Installed again after a newer version had used the diary, the app once opened it and dropped the new column.
    @Test func aDiaryOfANewerVersionIsLeftAlone() async throws {
        defer { try? ProtectedDirectory.remove(directory) }
        func later() throws -> ModelContext {
            let schema = Schema(versionedSchema: LaterSchema.self)
            return ModelContext(try ModelContainer(
                for: schema, configurations: ModelConfiguration(schema: schema, url: store, cloudKitDatabase: .none)
            ))
        }
        do { try await log(1, in: try await open()) }
        do {
            let context = try later()
            for row in try context.fetch(FetchDescriptor<LaterSchema.StoredRecord>()) { row.addedLater = "written by the newer app" }
            try context.save()
        }
        await #expect(throws: DatabaseError.newerVersion) { try await open() }
        #expect(await !DiaryDatabase.isDamaged(in: directory))
        #expect(try later().fetch(FetchDescriptor<LaterSchema.StoredRecord>()).map(\.addedLater) == ["written by the newer app"])
    }

    // MARK: Damage

    enum Damage: CaseIterable { case header, half, pages }

    /// What a power loss or a failing chip can leave behind. SwiftData fails with the same words for all of it, and for a
    /// locked phone as well, so the file is asked itself.
    @Test(arguments: Damage.allCases)
    func aDamagedDiaryIsRecognisedAndSetAside(_ damage: Damage) async throws {
        defer { try? ProtectedDirectory.remove(directory) }
        do { try await log(400, in: try await open()) }
        // On a busy machine the first database closes late. Until then its changes stand in the second file, where they
        // are safe from what happens to the store.
        DiaryFile(directory: directory).mergeChanges()
        #expect(await !DiaryDatabase.isDamaged(in: directory))
        var bytes = try Data(contentsOf: store)
        switch damage {
        case .header: bytes.replaceSubrange(0..<100, with: Data(repeating: 0x41, count: 100))
        case .half: bytes = bytes.prefix(bytes.count / 2)
        case .pages: bytes.replaceSubrange((8 * 4096)..., with: Data(repeating: 0x5A, count: bytes.count - 8 * 4096))
        }
        try bytes.write(to: store)
        #expect(await DiaryDatabase.isDamaged(in: directory))
        #expect(DiaryDatabase.files(in: directory, isSetAside: false).map(\.lastPathComponent).first == "diary.store")

        try await DiaryDatabase.setAside(in: directory, at: clock.now)
        let fresh = try await open()
        #expect(try await weights(in: fresh) == 0)
        try await log(2, in: fresh)
        #expect(try await weights(in: fresh) == 2)
        #expect(await !DiaryDatabase.isDamaged(in: directory))
        // The old file is still there, byte for byte, and nothing copies it into a backup.
        let kept = try #require(DiaryDatabase.files(in: directory, isSetAside: true).first)
        #expect(try Data(contentsOf: kept).count == bytes.count && kept.lastPathComponent == "diary.store")
        #expect(try ProtectedDirectory.isExcludedFromBackup(directory))
        try DiaryDatabase.removeDamagedFiles(in: directory)
        #expect(DiaryDatabase.files(in: directory, isSetAside: true).isEmpty)
        #expect(try await weights(in: fresh) == 2)
    }

    /// iOS ended the app with its newest changes still in the second file, and the first page of the store broke. A good
    /// copy of that page is among the changes. SwiftData does not look there and refuses the file.
    @Test func aBrokenFirstPageIsReplacedFromTheNewestChanges() async throws {
        let ended = directory.appending(path: "ended", directoryHint: .isDirectory)
        defer { try? ProtectedDirectory.remove(directory) }
        let running = try await open()
        try await log(400, in: running)
        try FileManager.default.createDirectory(at: ended, withIntermediateDirectories: true)
        for name in ["diary.store", "diary.store-wal", "diary.store-shm"] {
            try FileManager.default.copyItem(at: directory.appending(path: name), to: ended.appending(path: name))
        }
        #expect(try await weights(in: running) == 400)
        var bytes = try Data(contentsOf: ended.appending(path: "diary.store"))
        bytes.replaceSubrange(0..<100, with: Data(repeating: 0x41, count: 100))
        try bytes.write(to: ended.appending(path: "diary.store"))
        #expect(try await weights(in: try await DiaryDatabase.open(.directory(ended), clock: clock)) == 400)
    }

    /// Every page is in its place, and what SwiftData wrote about its own tables is gone. SQLite finds nothing wrong.
    @Test func aFileThatOnlySwiftDataCannotReadIsDamagedToo() async throws {
        defer { try? ProtectedDirectory.remove(directory) }
        do { try await log(3, in: try await open()) }
        DiaryFile(directory: directory).mergeChanges()
        var connection: OpaquePointer?
        #expect(sqlite3_open(store.path(percentEncoded: false), &connection) == SQLITE_OK)
        #expect(sqlite3_exec(connection, "UPDATE Z_METADATA SET Z_PLIST = x'00'", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(connection)
        #expect(await DiaryDatabase.isDamaged(in: directory))
        try await DiaryDatabase.setAside(in: directory, at: clock.now)
        #expect(try await weights(in: try await open()) == 0)
    }

    @Test func severalDamagedDiariesAreListedNewestFirst() async throws {
        defer { try? ProtectedDirectory.remove(directory) }
        for minutes in 0..<3 {
            do { try await log(1, in: try await open()) }
            try await DiaryDatabase.setAside(in: directory, at: clock.now.addingTimeInterval(Double(minutes) * 60))
        }
        let folders = DiaryDatabase.files(in: directory, isSetAside: true)
            .filter { $0.lastPathComponent == "diary.store" }.map { $0.deletingLastPathComponent().lastPathComponent }
        #expect(folders.count == 3 && folders == folders.sorted(by: >))
    }

    /// Before the first unlock after a restart no file can be read. That passes, and nothing may be set aside for it.
    @Test func aDiaryThatCannotBeReadNowIsNotDamaged() async throws {
        defer { try? ProtectedDirectory.remove(directory) }
        #expect(await !DiaryDatabase.isDamaged(in: directory), "No diary yet")
        do { try await log(1, in: try await open()) }
        let path = store.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        #expect(await !DiaryDatabase.isDamaged(in: directory))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try await weights(in: try await open()) == 1)
    }

    // MARK: Removing for good

    private func holdsAnywhere(_ words: String) throws -> Bool {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .contains { try Data(contentsOf: $0).range(of: Data(words.utf8)) != nil }
    }

    /// Words of a deleted draft and of old lines once stayed in the file for good, where nobody could see them.
    @Test func whatIsPurgedLeavesTheFiles() async throws {
        defer { try? ProtectedDirectory.remove(directory) }
        let draft = AssistantDraft(origin: .photo, content: .init(mode: .log, note: "записка-7731"), createdAt: clock.now)
        let line = AssistantMessage(role: .person, text: "речення-4402", createdAt: clock.now.addingTimeInterval(-3 * 86_400))
        let recent = AssistantMessage(role: .person, text: "речення-9915", createdAt: clock.now)
        do {
            let database = try await open()
            for number in 0..<3 {
                var changed = draft
                try changed.edit { $0.note = "записка-7731, версія \(number)" }
                var transaction = DiaryTransaction(action: .saveDraft, isUserVisible: false)
                if number == 0 { try transaction.create(changed) } else { try transaction.update(changed, expecting: number) }
                try await database.apply(transaction)
            }
            var said = DiaryTransaction(action: .saveMessage, isUserVisible: false)
            try said.create(line)
            try said.create(recent)
            try await database.apply(said)
        }
        let database = try await open(), now = clock.now
        #expect(try holdsAnywhere("записка-7731") && holdsAnywhere("речення-4402"))
        try await database.purge(AssistantDraft.self) { _ in true }
        try await database.purge(AssistantMessage.self) { $0.isExpired(at: now) }
        #expect(try !holdsAnywhere("записка-7731") && !holdsAnywhere("речення-4402"))
        #expect(try await database.read { try $0.fetch(AssistantMessage.self).map(\.value) } == [recent])
        #expect(try await database.read { try $0.operations(limit: 10).map(\.touches.count) } == [1], "Only the line that is left")
        try await log(1, in: database)
        #expect(try await weights(in: try await open()) == 1)
    }

    /// Years of lines, removed when the app starts for the first time after the update.
    @Test(.timeLimit(.minutes(1))) func manyOldLinesGoAtOnce() async throws {
        defer { try? ProtectedDirectory.remove(directory) }
        let database = try await open()
        for number in 0..<1500 {
            var transaction = DiaryTransaction(action: .saveMessage, isUserVisible: false)
            try transaction.create(AssistantMessage(role: .person, text: "рядок \(number)", createdAt: clock.now))
            try await database.apply(transaction)
        }
        try await database.purge(AssistantMessage.self) { _ in true }
        #expect(try await database.read { try $0.fetch(AssistantMessage.self).count + $0.operations(limit: 20).count } == 0)
    }
}
