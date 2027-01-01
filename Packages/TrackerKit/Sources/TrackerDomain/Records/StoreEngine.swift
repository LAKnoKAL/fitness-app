import Foundation

/// Storage primitives. An implementation only reads and writes rows; every rule lives in `StoreEngine`.
public protocol RecordBackend: AnyObject {
    func envelope(for key: RecordKey) throws -> RecordEnvelope?
    /// Current rows of one kind that match the query, in any order.
    func envelopes(of kind: RecordKind, matching query: RecordQuery) throws -> [RecordEnvelope]
    /// Inserts or replaces the current row and appends the same content to the revision history.
    func write(_ envelope: RecordEnvelope, operationID: UUID) throws
    func revision(_ revision: Int, of key: RecordKey) throws -> RecordEnvelope?
    /// Oldest first.
    func revisions(of key: RecordKey) throws -> [(envelope: RecordEnvelope, operationID: UUID)]
    func operation(_ id: UUID) throws -> OperationEntry?
    /// Newest first.
    func operations(limit: Int) throws -> [OperationEntry]
    func lastSequence() throws -> Int
    func save(_ operation: OperationEntry) throws
    /// Deletes a record with every version of it, and names the operations that wrote them.
    func remove(_ key: RecordKey) throws -> Set<UUID>
    func removeOperation(_ id: UUID) throws
    /// Makes everything since the last commit durable at once.
    func commit() throws
    /// Forgets everything since the last commit.
    func rollback()
    func eraseEverything() throws
}

/// Read access handed to planners and view models.
public protocol RecordReading {
    func find<R: DiaryRecord>(_ type: R.Type, _ id: UUID) throws -> Versioned<R>?
    func fetch<R: DiaryRecord>(_ type: R.Type, _ query: RecordQuery) throws -> [Versioned<R>]
}

/// One place for transactions, retry safety, conflict checks, soft deletion, history and undo.
/// Not thread-safe on purpose: an actor owns it.
public final class StoreEngine: RecordReading {
    /// Compares the records before an undo with what it would leave, and throws to refuse it. Rules between records, such
    /// as "a shake is drunk once", belong to the diary, so the diary supplies this.
    public typealias UndoCheck = (_ touched: Set<RecordKey>, _ before: RecordReading, _ after: RecordReading) throws -> Void

    private let backend: RecordBackend
    private let clock: TimeSource
    private let checkUndo: UndoCheck

    public init(backend: RecordBackend, clock: TimeSource, checkingUndo checkUndo: @escaping UndoCheck) {
        self.backend = backend
        self.clock = clock
        self.checkUndo = checkUndo
    }

    // MARK: Reading

    /// Returns `nil` for deleted records. Use `findIncludingDeleted` for history screens.
    public func find<R: DiaryRecord>(_ type: R.Type, _ id: UUID) throws -> Versioned<R>? {
        guard let found = try findIncludingDeleted(type, id), !found.isDeleted else { return nil }
        return found
    }

    public func findIncludingDeleted<R: DiaryRecord>(_ type: R.Type, _ id: UUID) throws -> Versioned<R>? {
        try backend.envelope(for: RecordKey(R.kind, id)).map { try RecordCoding.decode(type, from: $0) }
    }

    public func fetch<R: DiaryRecord>(_ type: R.Type, _ query: RecordQuery = .all) throws -> [Versioned<R>] {
        try backend.envelopes(of: R.kind, matching: query)
            .map { try RecordCoding.decode(type, from: $0) }
    }

    /// Current rows of every kind, for export.
    public func envelopes(of kind: RecordKind, includeDeleted: Bool = false) throws -> [RecordEnvelope] {
        try backend.envelopes(of: kind, matching: RecordQuery(includeDeleted: includeDeleted))
    }

    public struct HistoryItem<R: DiaryRecord>: Sendable {
        public let record: Versioned<R>
        public let operation: OperationEntry?
    }

    /// Every saved version, oldest first.
    public func history<R: DiaryRecord>(of type: R.Type, _ id: UUID) throws -> [HistoryItem<R>] {
        try backend.revisions(of: RecordKey(R.kind, id)).map { row in
            HistoryItem(
                record: try RecordCoding.decode(type, from: row.envelope),
                operation: try backend.operation(row.operationID)
            )
        }
    }

    public func operation(_ id: UUID) throws -> OperationEntry? { try backend.operation(id) }
    public func operations(limit: Int) throws -> [OperationEntry] { try backend.operations(limit: limit) }

    // MARK: Writing

    /// Applies all changes or none. Repeating an operation ID returns the first result unchanged.
    @discardableResult
    public func apply(_ transaction: DiaryTransaction) throws -> TransactionReceipt {
        if let existing = try backend.operation(transaction.operationID) {
            return TransactionReceipt(operation: existing, wasReplay: true)
        }
        guard !transaction.changes.isEmpty else { throw StoreError.emptyTransaction }
        do {
            var touches: [OperationEntry.Touch] = []
            for change in transaction.changes {
                touches.append(try write(change, operationID: transaction.operationID))
            }
            let entry = try record(
                id: transaction.operationID, action: transaction.action, subject: transaction.subject,
                isUserVisible: transaction.isUserVisible, touches: touches, undoes: nil
            )
            try backend.commit()
            return TransactionReceipt(operation: entry, wasReplay: false)
        } catch {
            backend.rollback()
            throw error
        }
    }

    private func write(_ change: DiaryTransaction.Change, operationID: UUID) throws -> OperationEntry.Touch {
        let current = try backend.envelope(for: change.key)
        var isDeleted = false
        switch change.kind {
        case .create:
            // Some identities follow from the content: the review of a day, the meaning of a phrase. After an undo
            // the same record may be made again, and its history goes on.
            if let current, !current.isDeleted { throw StoreError.alreadyExists(change.key) }
        case .restore(let expected):
            guard let current, current.isDeleted else { throw StoreError.alreadyExists(change.key) }
            guard current.revision == expected else {
                throw StoreError.conflict(change.key, expected: expected, actual: current.revision)
            }
        case .update(let expected), .delete(let expected):
            guard let current, !current.isDeleted else { throw StoreError.notFound(change.key) }
            guard current.revision == expected else {
                throw StoreError.conflict(change.key, expected: expected, actual: current.revision)
            }
            if case .delete = change.kind { isDeleted = true }
        }
        let next = RecordEnvelope(
            key: change.key, revision: (current?.revision ?? 0) + 1, stateID: UUID(), isDeleted: isDeleted,
            updatedAt: clock.now, index: change.index, payloadVersion: change.payloadVersion,
            payload: change.payload ?? current?.payload ?? Data()
        )
        try backend.write(next, operationID: operationID)
        return OperationEntry.Touch(
            key: change.key, beforeRevision: current?.revision, beforeState: current?.stateID,
            afterRevision: next.revision, afterState: next.stateID
        )
    }

    private func record(
        id: UUID, action: OperationAction, subject: String?, isUserVisible: Bool, touches: [OperationEntry.Touch],
        undoes: UUID?
    ) throws -> OperationEntry {
        let entry = OperationEntry(
            id: id, sequence: try backend.lastSequence() + 1, action: action, subject: subject,
            isUserVisible: isUserVisible, committedAt: clock.now, touches: touches, undoes: undoes
        )
        try backend.save(entry)
        return entry
    }

    // MARK: Undo

    /// Restores the exact earlier content of every record the operation touched.
    /// Undoing an undo brings the change back.
    @discardableResult
    public func undo(_ operationID: UUID, as newOperationID: UUID = UUID()) throws -> TransactionReceipt {
        if let existing = try backend.operation(newOperationID) {
            return TransactionReceipt(operation: existing, wasReplay: true)
        }
        guard var target = try backend.operation(operationID) else { throw StoreError.unknownOperation(operationID) }
        guard target.undoneBy == nil else { throw StoreError.alreadyUndone(operationID) }

        var changes: [(current: RecordEnvelope, restored: RecordEnvelope)] = [], blocked: [RecordKey] = []
        for touch in target.touches {
            if let current = try backend.envelope(for: touch.key), current.stateID == touch.afterState {
                changes.append((current, try content(before: touch, replacing: current, bringingBack: target.undoes)))
            } else if !touch.key.kind.isLearned {
                blocked.append(touch.key)
            }
        }
        guard blocked.isEmpty, !changes.isEmpty else {
            throw StoreError.newerChangeExists(blocked.isEmpty ? target.touches.map(\.key) : blocked)
        }
        let restored = Dictionary(uniqueKeysWithValues: changes.map { ($0.restored.key, $0.restored) })
        try checkUndo(Set(restored.keys), self, RecordsAfterUndo(current: backend, restored: restored))

        do {
            var touches: [OperationEntry.Touch] = []
            for (current, restored) in changes {
                try backend.write(restored, operationID: newOperationID)
                touches.append(OperationEntry.Touch(
                    key: restored.key, beforeRevision: current.revision, beforeState: current.stateID,
                    afterRevision: restored.revision, afterState: restored.stateID
                ))
            }
            let entry = try record(
                id: newOperationID, action: .undo, subject: target.subject, isUserVisible: target.isUserVisible,
                touches: touches, undoes: operationID
            )
            target.undoneBy = newOperationID
            try backend.save(target)
            if let originalID = target.undoes, var original = try backend.operation(originalID) {
                original.undoneBy = nil
                try backend.save(original)
            }
            try backend.commit()
            return TransactionReceipt(operation: entry, wasReplay: false)
        } catch {
            backend.rollback()
            throw error
        }
    }

    /// The record as it was before the operation touched it. One that the operation created is hidden, and its content
    /// stays in history. `redone` is the operation that an undo of its undo brings back.
    private func content(
        before touch: OperationEntry.Touch, replacing current: RecordEnvelope, bringingBack redone: UUID?
    ) throws -> RecordEnvelope {
        var touch = touch
        // Entries can be taken back in any order. What an entry taught that is gone itself is not brought back.
        while touch.key.kind.isLearned, let state = touch.beforeState,
              let teacher = try backend.revisions(of: touch.key).first(where: { $0.envelope.stateID == state })?.operationID,
              let operation = try backend.operation(teacher), operation.undoneBy != nil, teacher != redone,
              let earlier = operation.touches.first(where: { $0.key == touch.key }) {
            touch = earlier
        }
        var restored = current
        if let revision = touch.beforeRevision, let state = touch.beforeState,
           let before = try backend.revision(revision, of: touch.key) {
            restored = before
            restored.stateID = state
        } else {
            restored.isDeleted = true
            restored.stateID = UUID()
        }
        restored.revision = current.revision + 1
        restored.updatedAt = clock.now
        return restored
    }

    /// Most recent change the person can still take back.
    public func latestUndoable(within limit: Int = 50) throws -> OperationEntry? {
        try backend.operations(limit: limit).first {
            $0.isUserVisible && $0.undoneBy == nil && $0.action != .undo
        }
    }

    // MARK: Removing for good

    /// Removes records as if they had never been there, with their earlier versions and their lines in the journal. An
    /// operation that did something else as well keeps the rest: an entry made from a draft can still be taken back.
    public func purge<R: TemporaryRecord>(_ type: R.Type, _ ids: [UUID]) throws {
        do {
            for (number, key) in ids.map({ RecordKey(R.kind, $0) }).enumerated() {
                for id in try backend.remove(key) {
                    guard var operation = try backend.operation(id) else { continue }
                    operation.touches.removeAll { $0.key == key }
                    if operation.touches.isEmpty { try backend.removeOperation(id) } else { try backend.save(operation) }
                }
                // Nothing needs all of them to go at once, and lookups slow down with every change that is not saved yet.
                if number % 100 == 99 { try backend.commit() }
            }
            try backend.commit()
        } catch {
            backend.rollback()
            throw error
        }
    }

    public func eraseEverything() throws {
        do {
            try backend.eraseEverything()
            try backend.commit()
        } catch {
            backend.rollback()
            throw error
        }
    }
}

/// The records as an undo would leave them. Nothing is written for it.
private struct RecordsAfterUndo: RecordReading {
    let current: RecordBackend
    let restored: [RecordKey: RecordEnvelope]

    func find<R: DiaryRecord>(_ type: R.Type, _ id: UUID) throws -> Versioned<R>? {
        let key = RecordKey(R.kind, id)
        guard let envelope = try restored[key] ?? current.envelope(for: key), !envelope.isDeleted else { return nil }
        return try RecordCoding.decode(type, from: envelope)
    }

    func fetch<R: DiaryRecord>(_ type: R.Type, _ query: RecordQuery) throws -> [Versioned<R>] {
        let untouched = try current.envelopes(of: R.kind, matching: query).filter { restored[$0.key] == nil }
        let changed = restored.values.filter { $0.key.kind == R.kind && query.matches($0) }
        return try (untouched + changed).map { try RecordCoding.decode(type, from: $0) }
    }
}

/// Reference backend for tests and previews.
public final class InMemoryBackend: RecordBackend {
    private struct State {
        var current: [RecordKey: RecordEnvelope] = [:]
        var history: [RecordKey: [(envelope: RecordEnvelope, operationID: UUID)]] = [:]
        var operations: [UUID: OperationEntry] = [:]
    }

    private var state = State()
    private var committed = State()
    /// Set by tests to prove that a failed commit leaves nothing behind.
    public var commitFailure: Error?

    public init() {}

    public func envelope(for key: RecordKey) -> RecordEnvelope? { state.current[key] }

    public func envelopes(of kind: RecordKind, matching query: RecordQuery) -> [RecordEnvelope] {
        state.current.values.filter { $0.key.kind == kind && query.matches($0) }
    }

    public func write(_ envelope: RecordEnvelope, operationID: UUID) {
        state.current[envelope.key] = envelope
        state.history[envelope.key, default: []].append((envelope, operationID))
    }

    public func revision(_ revision: Int, of key: RecordKey) -> RecordEnvelope? {
        state.history[key]?.first { $0.envelope.revision == revision }?.envelope
    }

    public func revisions(of key: RecordKey) -> [(envelope: RecordEnvelope, operationID: UUID)] {
        state.history[key] ?? []
    }

    public func operation(_ id: UUID) -> OperationEntry? { state.operations[id] }

    public func operations(limit: Int) -> [OperationEntry] {
        Array(state.operations.values.sorted { $0.sequence > $1.sequence }.prefix(limit))
    }

    public func lastSequence() -> Int { state.operations.values.map(\.sequence).max() ?? 0 }
    public func save(_ operation: OperationEntry) { state.operations[operation.id] = operation }

    public func remove(_ key: RecordKey) -> Set<UUID> {
        state.current[key] = nil
        return Set((state.history.removeValue(forKey: key) ?? []).map(\.operationID))
    }

    public func removeOperation(_ id: UUID) { state.operations[id] = nil }

    public func commit() throws {
        if let commitFailure { throw commitFailure }
        committed = state
    }

    public func rollback() { state = committed }
    public func eraseEverything() { state = State() }
}
