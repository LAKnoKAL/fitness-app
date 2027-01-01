import Foundation

/// Something outside the phone that can receive data. Each has its own switch, off until the person agrees.
public enum CloudService: String, Sendable, Hashable, Codable, CaseIterable {
    case chatGPTPlan
    case openAIResponses
    /// Food names and barcodes sent to look up a composition.
    case foodLookup
}

extension ProviderDescriptor.Kind {
    /// `nil` for the kinds that never send anything.
    public var cloudService: CloudService? {
        switch self {
        case .localOnly, .mock: nil
        case .chatGPTPlan: .chatGPTPlan
        case .openAIResponses: .openAIResponses
        }
    }
}

/// What the person was told when they agreed. If any of it changes, they are asked again.
public struct CloudDisclosure: Sendable, Hashable, Codable {
    /// Bump when the wording on the consent screen changes its meaning. 2 names a flagged picture, which is kept longer,
    /// and the country that goes along with a barcode.
    public static let currentTextVersion = 2

    public let service: CloudService
    public let recipient: ProviderDescriptor.Recipient
    public let retentionDays: Int?
    public let textVersion: Int

    public init(
        service: CloudService, recipient: ProviderDescriptor.Recipient, retentionDays: Int?,
        textVersion: Int = CloudDisclosure.currentTextVersion
    ) {
        self.service = service
        self.recipient = recipient
        self.retentionDays = retentionDays
        self.textVersion = textVersion
    }

    /// `nil` when there is nothing to agree to, because the provider cannot send anything.
    public init?(_ provider: ProviderDescriptor) {
        guard let service = provider.kind.cloudService, let recipient = provider.recipient else { return nil }
        self.init(service: service, recipient: recipient, retentionDays: provider.retentionDays)
    }

    public init(_ lookup: any FoodLookup) {
        self.init(service: .foodLookup, recipient: lookup.recipient, retentionDays: lookup.retentionDays)
    }
}

public struct CloudConsent: Sendable, Hashable, Codable {
    public let disclosure: CloudDisclosure
    public let grantedAt: Date
    public fileprivate(set) var revokedAt: Date?
}

/// Every yes and every withdrawal, kept on this device.
///
/// Deliberately not a `DiaryRecord`: agreeing on one phone says nothing about another one, so an export must
/// not be able to carry it.
public struct CloudConsents: Sendable, Hashable, Codable {
    /// Oldest first.
    public private(set) var history: [CloudConsent] = []

    public init() {}

    public func current(_ service: CloudService) -> CloudConsent? {
        history.last { $0.disclosure.service == service && $0.revokedAt == nil }
    }

    /// True only for the exact recipient, retention and text the person agreed to.
    public func allows(_ disclosure: CloudDisclosure) -> Bool {
        current(disclosure.service)?.disclosure == disclosure
    }

    /// A provider that keeps everything on the phone needs no consent. A cloud provider without a stated
    /// recipient can never have one.
    public func allows(_ provider: ProviderDescriptor) -> Bool {
        guard provider.kind.cloudService != nil else { return true }
        return CloudDisclosure(provider).map(allows) ?? false
    }

    public mutating func grant(_ disclosure: CloudDisclosure, at now: Date) {
        guard !allows(disclosure) else { return }
        revoke(disclosure.service, at: now)
        history.append(CloudConsent(disclosure: disclosure, grantedAt: now))
    }

    public mutating func revoke(_ service: CloudService, at now: Date) {
        for index in history.indices
        where history[index].disclosure.service == service && history[index].revokedAt == nil {
            history[index].revokedAt = now
        }
    }
}
