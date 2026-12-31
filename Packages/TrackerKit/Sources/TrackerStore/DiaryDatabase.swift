import Foundation
import SwiftData
import TrackerDomain

public enum StoreLocation: Sendable {
    /// Directory that holds the database and its sidecar files, and nothing else.
    case directory(URL)
    case inMemory
}

/// The diary on disk. All access goes through this actor, so a read never sees half a change and two
/// edits can never interleave.
public actor DiaryDatabase: ModelActor {
    public nonisolated let modelContainer: ModelContainer
    public nonisolated let modelExecutor: any ModelExecutor
    private let engine: StoreEngine
    private let file: DiaryFile?
    private let onCommit: @Sendable (TransactionReceipt) -> Void

    /// Opens or creates the store. Runs off the main thread so launch stays responsive. When it fails, `isDamaged` tells
    /// whether trying again can help.
    public static func open(
        _ location: StoreLocation, clock: TimeSource = SystemTimeSource(),
        onCommit: @escaping @Sendable (TransactionReceipt) -> Void = { _ in }
    ) async throws -> DiaryDatabase {
        try await Task.detached(priority: .userInitiated) {
            do {
                return try DiaryDatabase(location: location, clock: clock, onCommit: onCommit)
            } catch {
                // An app that iOS ends leaves its newest changes in a second file. When the first page of the store is
                // broken, a good copy of it is often there. SQLite reads it, and SwiftData looks at the store alone.
                guard case .directory(let directory) = location, !(error is DatabaseError) else { throw error }
                let file = DiaryFile(directory: directory)
                guard file.condition == .whole else { throw error }
                file.mergeChanges()
                return try DiaryDatabase(location: location, clock: clock, onCommit: onCommit)
            }
        }.value
    }

    private init(
        location: StoreLocation, clock: TimeSource, onCommit: @escaping @Sendable (TransactionReceipt) -> Void
    ) throws {
        let schema = Schema(versionedSchema: CurrentSchema.self)
        let configuration: ModelConfiguration
        switch location {
        case .inMemory:
            file = nil
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        case .directory(let directory):
            let file = DiaryFile(directory: directory)
            try ProtectedDirectory.prepare(directory, protection: .afterFirstUnlock)
            try file.refuseNewerVersion(than: CurrentSchema.versionIdentifier)
            self.file = file
            // Personal health data stays on this device: no CloudKit, no automatic backup.
            configuration = ModelConfiguration(schema: schema, url: file.store, cloudKitDatabase: .none)
        }
        modelContainer = try ModelContainer(
            for: schema, migrationPlan: TrackerMigrationPlan.self, configurations: configuration
        )
        // SwiftData picks a class for its files by itself. This one is chosen, not found.
        try file?.protect(.afterFirstUnlock)
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        modelExecutor = DefaultSerialModelExecutor(modelContext: context)
        engine = StoreEngine(backend: SwiftDataBackend(context: context), clock: clock)
        self.onCommit = onCommit
    }

    /// Runs a consistent read.
    public func read<T: Sendable>(_ body: @Sendable (StoreEngine) throws -> T) throws -> T {
        try body(engine)
    }

    @discardableResult
    public func apply(_ transaction: DiaryTransaction) throws -> TransactionReceipt {
        try notify(try engine.apply(transaction))
    }

    /// Plans and applies against the same state, with nothing in between.
    @discardableResult
    public func update(_ plan: @Sendable (StoreEngine) throws -> DiaryTransaction?) throws -> TransactionReceipt? {
        guard let transaction = try plan(engine) else { return nil }
        return try notify(try engine.apply(transaction))
    }

    @discardableResult
    public func undo(_ operationID: UUID, as newOperationID: UUID = UUID()) throws -> TransactionReceipt {
        try notify(try engine.undo(operationID, as: newOperationID))
    }

    public func eraseEverything() throws { try engine.eraseEverything() }

    /// Removes for good what is no part of the diary and no longer needed. Chosen and removed in one step, so a draft
    /// that comes back in the same moment is not lost.
    public func purge<R: TemporaryRecord>(_ type: R.Type, where isGone: @Sendable (R) -> Bool) throws {
        let ids = try engine.fetch(type, RecordQuery(includeDeleted: true)).filter { $0.isDeleted || isGone($0.value) }.map(\.id)
        guard !ids.isEmpty else { return }
        try engine.purge(type, ids)
        file?.wipeRemovedRows()
    }

    /// A repeat changes nothing and is no error, unless the change was taken back since. Then nothing is stored, and
    /// nobody may be told that it was saved.
    private func notify(_ receipt: TransactionReceipt) throws -> TransactionReceipt {
        if !receipt.wasReplay {
            onCommit(receipt)
        } else if receipt.operation.undoneBy != nil {
            throw StoreError.alreadyUndone(receipt.operation.id)
        }
        return receipt
    }

    // MARK: A damaged file

    /// Whether the file itself is broken, so that opening it again cannot help. A phone that is locked or full is no
    /// damage, and a file of a newer version is not either.
    public static func isDamaged(in directory: URL) async -> Bool {
        await Task.detached {
            let file = DiaryFile(directory: directory)
            switch file.condition {
            case .damaged: return true
            case .unreadable: return false
            case .whole:
                // SwiftData keeps notes about its tables in the file. SQLite cannot tell when they make no sense.
                do {
                    _ = try DiaryDatabase(location: .directory(directory), clock: SystemTimeSource(), onCommit: { _ in })
                    return false
                } catch {
                    return !(error is DatabaseError) && file.hasRoom
                }
            }
        }.value
    }

    /// Moves a damaged database into a folder of its own next to the diary. The next `open` starts an empty one. The files
    /// stay on the phone, encrypted and out of backups, until `removeDamagedFiles` or until the diary is erased.
    public static func setAside(in directory: URL, at moment: Date) async throws {
        try await Task.detached { try DiaryFile(directory: directory).setAside(at: moment) }.value
    }

    /// Files a person can hand to somebody who knows how to repair them: the store and the changes not merged into it yet.
    /// `isSetAside` chooses between those moved away earlier, newest first, and the ones the diary uses now.
    public static func files(in directory: URL, isSetAside: Bool) -> [URL] {
        let file = DiaryFile(directory: directory)
        return isSetAside ? file.filesSetAside : file.filesInUse
    }

    public static func removeDamagedFiles(in directory: URL) throws { try DiaryFile(directory: directory).removeFilesSetAside() }

    // MARK: Disposable Health cache

    public func cachedHealth(_ keys: [String]) throws -> [String: Data] {
        var found: [String: Data] = [:]
        for row in try modelContext.fetch(FetchDescriptor<StoredHealthCache>(
            predicate: #Predicate { keys.contains($0.key) }
        )) { found[row.key] = row.payload }
        return found
    }

    /// Replaces cached values. Totals are overwritten, never added to.
    public func cacheHealth(_ values: [String: Data], at date: Date) throws {
        for (key, payload) in values {
            var descriptor = FetchDescriptor<StoredHealthCache>(predicate: #Predicate { $0.key == key })
            descriptor.fetchLimit = 1
            if let row = try modelContext.fetch(descriptor).first {
                row.payload = payload
                row.refreshedAt = date
            } else {
                modelContext.insert(StoredHealthCache(key: key, payload: payload, refreshedAt: date))
            }
        }
        try modelContext.save()
    }

    public func clearHealthCache() throws {
        try modelContext.delete(model: StoredHealthCache.self)
        try modelContext.save()
    }
}
