import Foundation
import SwiftData
import TrackerDomain

/// On-disk layout, version 1.
///
/// Rows hold a coded domain value plus the few columns needed for filtering. Changes to a domain type are
/// handled by `DiaryRecord.migrate`, so a new SwiftData schema version is only needed when columns change.
enum TrackerSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] {
        [StoredRecord.self, StoredRevision.self, StoredOperation.self, StoredHealthCache.self]
    }

    /// Current version of a record.
    @Model final class StoredRecord {
        @Attribute(.unique) var key: String
        var kind: String
        var recordID: UUID
        var revision: Int
        var stateID: UUID
        /// Soft deletion. (`isDeleted` is taken by SwiftData.)
        var isRemoved: Bool
        var updatedAt: Date
        /// Filter columns use sentinels instead of optionals, which keeps the predicates plain SQL.
        var instant: Date
        var dayNumber: Int
        var groupID: String
        var status: String
        var links: String
        var payloadVersion: Int
        var payload: Data
        /// Index exactly as the domain wrote it.
        var indexPayload: Data

        init(key: String, kind: String, recordID: UUID) {
            self.key = key
            self.kind = kind
            self.recordID = recordID
            revision = 0
            stateID = UUID()
            isRemoved = false
            updatedAt = .distantPast
            instant = .distantPast
            dayNumber = .min
            groupID = ""
            status = ""
            links = ""
            payloadVersion = 1
            payload = Data()
            indexPayload = Data()
        }
    }

    /// Immutable copy of every version ever saved.
    @Model final class StoredRevision {
        @Attribute(.unique) var key: String
        var recordKey: String
        var revision: Int
        var operationID: UUID
        var envelope: Data

        init(key: String, recordKey: String, revision: Int, operationID: UUID, envelope: Data) {
            self.key = key
            self.recordKey = recordKey
            self.revision = revision
            self.operationID = operationID
            self.envelope = envelope
        }
    }

    @Model final class StoredOperation {
        @Attribute(.unique) var operationID: UUID
        var sequence: Int
        var entry: Data

        init(operationID: UUID, sequence: Int, entry: Data) {
            self.operationID = operationID
            self.sequence = sequence
            self.entry = entry
        }
    }

    /// Health totals copied for speed. Disposable: never exported, never journaled, rebuilt from Health.
    @Model final class StoredHealthCache {
        @Attribute(.unique) var key: String
        var payload: Data
        var refreshedAt: Date

        init(key: String, payload: Data, refreshedAt: Date) {
            self.key = key
            self.payload = payload
            self.refreshedAt = refreshedAt
        }
    }
}

enum TrackerMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [TrackerSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

/// The layout this version of the app writes.
typealias CurrentSchema = TrackerSchemaV1
typealias StoredRecord = TrackerSchemaV1.StoredRecord
typealias StoredRevision = TrackerSchemaV1.StoredRevision
typealias StoredOperation = TrackerSchemaV1.StoredOperation
typealias StoredHealthCache = TrackerSchemaV1.StoredHealthCache
