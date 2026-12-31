import Foundation

/// Every persisted type. The raw value is stored, so cases may be added but never renamed.
public enum RecordKind: String, Sendable, Hashable, Codable, CaseIterable {
    case meal, food, recipe, batch, dayReview, weight
    case goal, goalOverride
    case product, schedule, occurrence, dose, stock
    case draft, habit, message, preferences
}

extension RecordKind {
    /// Learned from entries on the side: what words mean, a product from its label, the weight of a spoon. What came later
    /// never stands in the way of taking an earlier entry back.
    var isLearned: Bool { self == .habit || self == .food }
}

public struct RecordKey: Sendable, Hashable, Codable, CustomStringConvertible {
    public let kind: RecordKind
    public let id: UUID

    public init(_ kind: RecordKind, _ id: UUID) {
        self.kind = kind
        self.id = id
    }

    public var description: String { "\(kind.rawValue)/\(id.uuidString)" }
}

/// Columns a store can filter on without decoding the payload.
public struct RecordIndex: Sendable, Hashable, Codable {
    public var instant: Date?
    public var day: LocalDate?
    /// Owning record, for example the product of a dose or the meal plan of a draft.
    public var group: UUID?
    public var status: String?
    /// Other records this one refers to, such as the batches a meal draws from.
    public var links: Set<UUID>

    public init(
        instant: Date? = nil, day: LocalDate? = nil, group: UUID? = nil, status: String? = nil, links: Set<UUID> = []
    ) {
        self.instant = instant
        self.day = day
        self.group = group
        self.status = status
        self.links = links
    }
}

/// A value the diary owns. Records are plain values; revision and deletion live outside them.
public protocol DiaryRecord: Codable, Sendable, Equatable, Identifiable where ID == UUID {
    static var kind: RecordKind { get }
    /// Bump when the coded shape changes, and teach `migrate` to read the older one.
    static var payloadVersion: Int { get }
    static func migrate(payload: Data, from version: Int) throws -> Data
    var id: UUID { get }
    var index: RecordIndex { get }
}

extension DiaryRecord {
    public static var payloadVersion: Int { 1 }
    public static func migrate(payload: Data, from version: Int) throws -> Data { payload }
    public var index: RecordIndex { RecordIndex() }
    public var key: RecordKey { RecordKey(Self.kind, id) }
}

/// A record that is no part of the diary, such as a draft. It can be removed for good, with its history. Everything else
/// is only hidden when it is deleted.
public protocol TemporaryRecord: DiaryRecord {}

/// A record together with the bookkeeping used for conflict checks.
public struct Versioned<Value: DiaryRecord>: Sendable, Equatable, Identifiable {
    public let value: Value
    /// Increases on every change, including undo.
    public let revision: Int
    public let isDeleted: Bool
    public let updatedAt: Date

    public var id: UUID { value.id }

    public init(value: Value, revision: Int, isDeleted: Bool, updatedAt: Date) {
        self.value = value
        self.revision = revision
        self.isDeleted = isDeleted
        self.updatedAt = updatedAt
    }
}

/// Type-erased stored form.
public struct RecordEnvelope: Sendable, Equatable, Codable {
    public var key: RecordKey
    public var revision: Int
    /// Identity of the content. Undo restores the earlier identity, which is how a chain of undos
    /// can tell "nothing changed since" apart from "someone edited this later".
    public var stateID: UUID
    public var isDeleted: Bool
    public var updatedAt: Date
    public var index: RecordIndex
    public var payloadVersion: Int
    public var payload: Data

    public init(
        key: RecordKey, revision: Int, stateID: UUID, isDeleted: Bool, updatedAt: Date, index: RecordIndex,
        payloadVersion: Int, payload: Data
    ) {
        self.key = key
        self.revision = revision
        self.stateID = stateID
        self.isDeleted = isDeleted
        self.updatedAt = updatedAt
        self.index = index
        self.payloadVersion = payloadVersion
        self.payload = payload
    }
}

public enum RecordCoding {
    /// Sorted keys make equal values produce equal bytes, which duplicate detection relies on.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            // Milliseconds are exact in this form and survive export and import unchanged.
            try container.encode(Int64((date.timeIntervalSince1970 * 1000).rounded()))
        }
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let milliseconds = try decoder.singleValueContainer().decode(Int64.self)
            return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        }
        return decoder
    }

    static func encode<R: DiaryRecord>(_ value: R) throws -> Data { try encoder().encode(value) }

    public static func decode<R: DiaryRecord>(_ type: R.Type, from envelope: RecordEnvelope) throws -> Versioned<R> {
        guard envelope.key.kind == R.kind else { throw StoreError.kindMismatch(envelope.key) }
        guard envelope.payloadVersion <= R.payloadVersion else {
            throw StoreError.newerPayload(envelope.key, envelope.payloadVersion)
        }
        var payload = envelope.payload
        if envelope.payloadVersion < R.payloadVersion {
            payload = try R.migrate(payload: payload, from: envelope.payloadVersion)
        }
        return Versioned(
            value: try decoder().decode(R.self, from: payload), revision: envelope.revision,
            isDeleted: envelope.isDeleted, updatedAt: envelope.updatedAt
        )
    }
}

public struct RecordQuery: Sendable, Hashable {
    public var instants: Range<Date>?
    public var days: DayRange?
    public var group: UUID?
    public var linkedTo: UUID?
    public var statuses: Set<String>?
    public var includeDeleted: Bool

    public init(
        instants: Range<Date>? = nil, days: DayRange? = nil, group: UUID? = nil, linkedTo: UUID? = nil,
        statuses: Set<String>? = nil, includeDeleted: Bool = false
    ) {
        self.instants = instants
        self.days = days
        self.group = group
        self.linkedTo = linkedTo
        self.statuses = statuses
        self.includeDeleted = includeDeleted
    }

    public static let all = RecordQuery()

    public func matches(_ envelope: RecordEnvelope) -> Bool {
        if envelope.isDeleted && !includeDeleted { return false }
        if let instants {
            guard let instant = envelope.index.instant, instants.contains(instant) else { return false }
        }
        if let days {
            guard let day = envelope.index.day, days.contains(day) else { return false }
        }
        if let group, envelope.index.group != group { return false }
        if let linkedTo, !envelope.index.links.contains(linkedTo) { return false }
        if let statuses {
            guard let status = envelope.index.status, statuses.contains(status) else { return false }
        }
        return true
    }
}
