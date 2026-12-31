import Foundation

/// One line of the conversation thread. Kept on the phone, never sent to a provider.
public struct AssistantMessage: TemporaryRecord, Hashable {
    public static let kind = RecordKind.message
    /// Elapsed time, not calendar days. The conversation shows its lines for this long, and then the app removes them.
    public static let lifetime: TimeInterval = 2 * 24 * 60 * 60

    public enum Role: String, Sendable, Hashable, Codable, CaseIterable { case person, assistant }

    public let id: UUID
    public let role: Role
    public let text: String
    /// Draft this line belongs to, so the thread can show its review card.
    public let draftID: UUID?
    public let createdAt: Date

    public init(id: UUID = UUID(), role: Role, text: String, draftID: UUID? = nil, createdAt: Date) {
        self.id = id
        self.role = role
        self.text = text
        self.draftID = draftID
        self.createdAt = createdAt
    }

    public var index: RecordIndex { RecordIndex(instant: createdAt, group: draftID, status: role.rawValue) }

    public func isExpired(at now: Date) -> Bool { now >= createdAt.addingTimeInterval(Self.lifetime) }
}
