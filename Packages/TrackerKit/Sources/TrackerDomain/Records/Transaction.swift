import Foundation

/// What a transaction did, for the undo banner and the history screen. Raw values are stored.
public enum OperationAction: String, Sendable, Hashable, Codable, CaseIterable {
    case logMeal, editPortion, editMeal, removeComponent, addComponent, moveMeal, confirmPlan, planMeal
    case voidMeal, skipMeal, reviewDay
    case saveFood, deleteFood, saveRecipe, createBatch, editBatch, logBatchPortion, discardBatch
    case logWeight, deleteWeight
    case setGoal, setGoalOverride, removeGoal
    case saveProduct, archiveProduct, saveSchedule, planOccurrences, recordDose, correctDose, withdrawDose, snoozeDose, adjustStock
    case linkHealthMedication, unlinkHealthMedication, declineHealthDose, stopSchedule, pauseSchedule, resumeSchedule
    case saveDraft, discardDraft, applyProposal, saveMessage, learnHabit, forgetHabit
    case savePreferences, importData, undo
}

public struct DiaryTransaction: Sendable, Equatable {
    /// Retry identity. Sending the same transaction twice changes the diary once.
    public let operationID: UUID
    public let action: OperationAction
    /// Short name of the thing that changed ("Fish in tomato sauce"). Never contains medication names.
    public var subject: String?
    /// Background bookkeeping should not appear in the undo banner.
    public var isUserVisible: Bool
    public private(set) var changes: [Change] = []
    private var keys: Set<RecordKey> = []

    public struct Change: Sendable, Equatable {
        enum Kind: Sendable, Equatable {
            case create, update(expected: Int), delete(expected: Int)
            /// Brings a deleted record back with new content.
            case restore(expected: Int)
        }

        public let key: RecordKey
        let kind: Kind
        let payload: Data?
        let payloadVersion: Int
        let index: RecordIndex
    }

    public init(
        operationID: UUID = UUID(), action: OperationAction, subject: String? = nil, isUserVisible: Bool = true
    ) {
        self.operationID = operationID
        self.action = action
        self.subject = subject
        self.isUserVisible = isUserVisible
    }

    public var isEmpty: Bool { changes.isEmpty }

    /// Fails if the record is there. One that was removed or undone comes back with the new content.
    public mutating func create<R: DiaryRecord>(_ value: R) throws {
        try append(value, kind: .create)
    }

    /// `revision` is the one the edit was based on. The write fails if the record moved on since.
    public mutating func update<R: DiaryRecord>(_ value: R, expecting revision: Int) throws {
        try append(value, kind: .update(expected: revision))
    }

    public mutating func delete<R: DiaryRecord>(_ record: Versioned<R>) throws {
        try append(record.value, kind: .delete(expected: record.revision))
    }

    private mutating func append<R: DiaryRecord>(_ value: R, kind: Change.Kind) throws {
        // The second change would be based on a revision that the first one replaces.
        guard keys.insert(value.key).inserted else { throw StoreError.repeatedChange(value.key) }
        changes.append(Change(
            key: value.key, kind: kind, payload: try RecordCoding.encode(value), payloadVersion: R.payloadVersion,
            index: value.index
        ))
    }

    /// Raw change for restoring a backup, where the payload is already encoded.
    /// `current` is the row that is here, deleted or not.
    mutating func appendImported(_ envelope: RecordEnvelope, replacing current: RecordEnvelope?) {
        let kind: Change.Kind = current.map {
            $0.isDeleted ? .restore(expected: $0.revision) : .update(expected: $0.revision)
        } ?? .create
        keys.insert(envelope.key)
        changes.append(Change(
            key: envelope.key, kind: kind, payload: envelope.payload, payloadVersion: envelope.payloadVersion,
            index: envelope.index
        ))
    }
}

/// Journal line. Kept forever, so undo works after a relaunch and history stays auditable.
public struct OperationEntry: Sendable, Equatable, Codable, Identifiable {
    public struct Touch: Sendable, Equatable, Codable {
        public var key: RecordKey
        public var beforeRevision: Int?
        public var beforeState: UUID?
        public var afterRevision: Int
        public var afterState: UUID
    }

    public var id: UUID
    public var sequence: Int
    public var action: OperationAction
    public var subject: String?
    public var isUserVisible: Bool
    public var committedAt: Date
    public var touches: [Touch]
    /// Operation that reverted this one, if any.
    public var undoneBy: UUID?
    /// Operation this one reverts, when it is an undo.
    public var undoes: UUID?

    public init(
        id: UUID, sequence: Int, action: OperationAction, subject: String?, isUserVisible: Bool, committedAt: Date,
        touches: [Touch], undoneBy: UUID? = nil, undoes: UUID? = nil
    ) {
        self.id = id
        self.sequence = sequence
        self.action = action
        self.subject = subject
        self.isUserVisible = isUserVisible
        self.committedAt = committedAt
        self.touches = touches
        self.undoneBy = undoneBy
        self.undoes = undoes
    }
}

public struct TransactionReceipt: Sendable, Equatable {
    public let operation: OperationEntry
    /// True when this operation had already been applied and nothing changed now.
    public let wasReplay: Bool
}

public enum StoreError: Error, Sendable, Equatable {
    /// The record changed since the edit was prepared.
    case conflict(RecordKey, expected: Int, actual: Int)
    case alreadyExists(RecordKey)
    case notFound(RecordKey)
    case unknownOperation(UUID)
    case alreadyUndone(UUID)
    /// Undo is refused because a later edit would be lost.
    case newerChangeExists([RecordKey])
    case emptyTransaction
    /// One transaction changes a record once.
    case repeatedChange(RecordKey)
    case kindMismatch(RecordKey)
    /// Written by a newer version of the app.
    case newerPayload(RecordKey, Int)
}
