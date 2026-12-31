import Foundation
import SwiftData
import TrackerDomain

/// Row access for `StoreEngine`. Contains no rules of its own.
final class SwiftDataBackend: RecordBackend {
    private let context: ModelContext
    private let encoder = RecordCoding.encoder()
    private let decoder = RecordCoding.decoder()

    /// Rows written since the last commit. A fetch would compare every one of them for every lookup, which takes
    /// minutes for an import of a few thousand records.
    private var pending: [String: StoredRecord] = [:]

    init(context: ModelContext) { self.context = context }

    func envelope(for key: RecordKey) throws -> RecordEnvelope? {
        try row(for: key).map(envelope(from:))
    }

    func envelopes(of kind: RecordKind, matching query: RecordQuery) throws -> [RecordEnvelope] {
        let kindName = kind.rawValue
        let includeRemoved = query.includeDeleted
        let lowerInstant = query.instants?.lowerBound ?? .distantPast
        let upperInstant = query.instants?.upperBound ?? .distantFuture
        let lowerDay = query.days?.start.dayNumber ?? .min
        let upperDay = query.days?.end.dayNumber ?? .max
        let predicate: Predicate<StoredRecord>
        if let linked = query.linkedTo?.uuidString {
            predicate = #Predicate { row in
                row.kind == kindName && (includeRemoved || !row.isRemoved) && row.links.contains(linked)
            }
        } else if let group = query.group?.uuidString {
            predicate = #Predicate { row in
                row.kind == kindName && (includeRemoved || !row.isRemoved) && row.groupID == group
            }
        } else {
            predicate = #Predicate { row in
                row.kind == kindName && (includeRemoved || !row.isRemoved)
                    && row.instant >= lowerInstant && row.instant <= upperInstant
                    && row.dayNumber >= lowerDay && row.dayNumber <= upperDay
            }
        }
        // The predicate narrows the rows; the domain query has the final word on exact bounds.
        return try context.fetch(FetchDescriptor(predicate: predicate))
            .map(envelope(from:)).filter(query.matches)
    }

    func write(_ envelope: RecordEnvelope, operationID: UUID) throws {
        let row: StoredRecord
        if let existing = try self.row(for: envelope.key) {
            row = existing
        } else {
            row = StoredRecord(
                key: envelope.key.description, kind: envelope.key.kind.rawValue, recordID: envelope.key.id
            )
            context.insert(row)
        }
        pending[envelope.key.description] = row
        row.revision = envelope.revision
        row.stateID = envelope.stateID
        row.isRemoved = envelope.isDeleted
        row.updatedAt = envelope.updatedAt
        row.instant = envelope.index.instant ?? .distantPast
        row.dayNumber = envelope.index.day?.dayNumber ?? .min
        row.groupID = envelope.index.group?.uuidString ?? ""
        row.status = envelope.index.status ?? ""
        row.links = envelope.index.links.map(\.uuidString).sorted().joined(separator: " ")
        row.payloadVersion = envelope.payloadVersion
        row.payload = envelope.payload
        row.indexPayload = try encoder.encode(envelope.index)
        context.insert(StoredRevision(
            key: Self.revisionKey(envelope.key, envelope.revision), recordKey: envelope.key.description,
            revision: envelope.revision, operationID: operationID, envelope: try encoder.encode(envelope)
        ))
    }

    func revision(_ revision: Int, of key: RecordKey) throws -> RecordEnvelope? {
        try revisionRow(revision, of: key).map { try decoder.decode(RecordEnvelope.self, from: $0.envelope) }
    }

    func revisions(of key: RecordKey) throws -> [(envelope: RecordEnvelope, operationID: UUID)] {
        let wanted = key.description
        let descriptor = FetchDescriptor<StoredRevision>(
            predicate: #Predicate { $0.recordKey == wanted }, sortBy: [SortDescriptor(\.revision)]
        )
        return try context.fetch(descriptor).map {
            (try decoder.decode(RecordEnvelope.self, from: $0.envelope), $0.operationID)
        }
    }

    func operation(_ id: UUID) throws -> OperationEntry? {
        try operationRow(id).map { try decoder.decode(OperationEntry.self, from: $0.entry) }
    }

    func operations(limit: Int) throws -> [OperationEntry] {
        var descriptor = FetchDescriptor<StoredOperation>(sortBy: [SortDescriptor(\.sequence, order: .reverse)])
        descriptor.fetchLimit = limit
        return try context.fetch(descriptor).map { try decoder.decode(OperationEntry.self, from: $0.entry) }
    }

    func lastSequence() throws -> Int {
        var descriptor = FetchDescriptor<StoredOperation>(sortBy: [SortDescriptor(\.sequence, order: .reverse)])
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.sequence ?? 0
    }

    func save(_ operation: OperationEntry) throws {
        let payload = try encoder.encode(operation)
        if let row = try operationRow(operation.id) {
            row.entry = payload
        } else {
            context.insert(StoredOperation(operationID: operation.id, sequence: operation.sequence, entry: payload))
        }
    }

    func remove(_ key: RecordKey) throws -> Set<UUID> {
        guard let row = try row(for: key) else { return [] }
        var authors: Set<UUID> = []
        // Versions are numbered without gaps, and looking one up by its number does not read all others.
        for number in stride(from: 1, through: row.revision, by: 1) {
            guard let version = try revisionRow(number, of: key) else { continue }
            authors.insert(version.operationID)
            context.delete(version)
        }
        context.delete(row)
        pending[key.description] = nil
        return authors
    }

    func removeOperation(_ id: UUID) throws {
        if let row = try operationRow(id) { context.delete(row) }
    }

    func commit() throws {
        try context.save()
        pending = [:]
    }

    func rollback() {
        context.rollback()
        pending = [:]
    }

    func eraseEverything() throws {
        pending = [:]
        try context.delete(model: StoredRecord.self)
        try context.delete(model: StoredRevision.self)
        try context.delete(model: StoredOperation.self)
        try context.delete(model: StoredHealthCache.self)
    }

    // MARK: Rows

    private static func revisionKey(_ key: RecordKey, _ revision: Int) -> String { "\(key.description)#\(revision)" }

    private func row(for key: RecordKey) throws -> StoredRecord? {
        let wanted = key.description
        if let row = pending[wanted] { return row }
        var descriptor = FetchDescriptor<StoredRecord>(predicate: #Predicate { $0.key == wanted })
        descriptor.fetchLimit = 1
        descriptor.includePendingChanges = false
        return try context.fetch(descriptor).first
    }

    private func revisionRow(_ revision: Int, of key: RecordKey) throws -> StoredRevision? {
        let wanted = Self.revisionKey(key, revision)
        var descriptor = FetchDescriptor<StoredRevision>(predicate: #Predicate { $0.key == wanted })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func operationRow(_ id: UUID) throws -> StoredOperation? {
        var descriptor = FetchDescriptor<StoredOperation>(predicate: #Predicate { $0.operationID == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func envelope(from row: StoredRecord) throws -> RecordEnvelope {
        guard let kind = RecordKind(rawValue: row.kind) else { throw DatabaseError.unknownKind(row.kind) }
        return RecordEnvelope(
            key: RecordKey(kind, row.recordID), revision: row.revision, stateID: row.stateID,
            isDeleted: row.isRemoved, updatedAt: row.updatedAt,
            index: try decoder.decode(RecordIndex.self, from: row.indexPayload), payloadVersion: row.payloadVersion,
            payload: row.payload
        )
    }
}

public enum DatabaseError: Error, Sendable, Equatable {
    /// A row that only a newer version of the app can have written.
    case unknownKind(String)
    /// The whole file was last written by a newer version. Opening it here would lose what this one does not know.
    case newerVersion
}
