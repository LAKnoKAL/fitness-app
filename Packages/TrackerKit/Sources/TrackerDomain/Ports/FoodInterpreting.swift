import Foundation

/// Reads food pictures, recognised text and a note, and answers with a `FoodDraft` in JSON.
///
/// The answer is untrusted, so an implementation hands over the raw bytes and `FoodAnalysisService` decodes
/// and checks them. It makes one attempt, never calls another provider, and throws `InterpreterError`.
public protocol FoodInterpreting: Sendable {
    var descriptor: ProviderDescriptor { get }
    func interpret(_ request: FoodAnalysisRequest) async throws -> InterpretedAnswer
}

public struct InterpretedAnswer: Sendable, Hashable {
    /// Still unchecked.
    public let draft: Data
    /// Who really wrote it. A name such as "gpt-6-luna" can stand for a newer model tomorrow. `nil` when nobody said.
    public let model: String?
    public let extractionVersion: String?

    public init(_ draft: Data, model: String? = nil, extractionVersion: String? = nil) {
        self.draft = draft
        self.model = model
        self.extractionVersion = extractionVersion
    }
}

public enum InterpreterError: Error, Sendable, Hashable {
    case notConfigured
    case offline
    case unauthorized
    /// Signed in, but the account did not allow this app to use the plan. Identity alone is not permission.
    case planScopeMissing
    case refused
    case timeout
    case rateLimited(retryAfterSeconds: Int?)
    /// The server's own daily budget is used up. It starts anew the next day.
    case spendLimit(retryAfterSeconds: Int?)
    /// The limit or the money at the provider is used up. Waiting does not help.
    case providerSpendLimit
    case malformed
    case tooLarge
    case cancelled
    case providerFailure
}

/// Who would analyse food, and on what terms.
public struct ProviderDescriptor: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        /// On-device reading only. Always there, needs no consent.
        case localOnly
        /// Fixed rules instead of a model, for tests and demos.
        case mock
        case chatGPTPlan
        case openAIResponses
    }

    public enum Capability: String, Sendable, Hashable, CaseIterable { case text, pictures }

    public enum Availability: Sendable, Hashable {
        case available
        case unavailable(Reason)

        public enum Reason: String, Sendable, Hashable, CaseIterable { case notEligible, notConfigured }
    }

    public struct Recipient: Sendable, Hashable, Codable {
        /// Who reads the data in the end, for example "OpenAI".
        public let organization: String
        /// Server the phone talks to on the way there.
        public let host: String

        public init(organization: String, host: String) {
            self.organization = organization
            self.host = host
        }
    }

    /// Published price per million tokens.
    public struct TokenPrice: Sendable, Hashable {
        public let input: Rational
        public let output: Rational
        /// ISO 4217 code.
        public let currency: String
        /// Day the price was checked. `nil` when whoever runs the server set it.
        public let asOf: LocalDate?
        /// `nil` for a server that does not say it.
        public let ceiling: Ceiling?

        /// The most one request can cost, in parts that add up.
        public struct Ceiling: Sendable, Hashable {
            public let request: Rational
            public let picture: Rational
            public let text: Rational
            /// Each started thousand characters of the note and the texts.
            public let thousandCharacters: Rational

            public init(request: Rational, picture: Rational, text: Rational, thousandCharacters: Rational) {
                self.request = request
                self.picture = picture
                self.text = text
                self.thousandCharacters = thousandCharacters
            }
        }

        public init(input: Rational, output: Rational, currency: String, asOf: LocalDate?, ceiling: Ceiling? = nil) {
            self.input = input
            self.output = output
            self.currency = currency
            self.asOf = asOf
            self.ceiling = ceiling
        }

        /// The most this very request can cost. People care about that, and nobody can picture a million tokens.
        public func most(for request: FoodAnalysisRequest) -> Rational? {
            guard let ceiling else { return nil }
            var characters = request.note?.utf16.count ?? 0, pictures = 0, texts = 0
            for input in request.inputs {
                switch input.content {
                case .picture: pictures += 1
                case .text(let text): (texts, characters) = (texts + 1, characters + text.utf16.count)
                }
            }
            return ceiling.request + Rational(pictures) * ceiling.picture + Rational(texts) * ceiling.text
                + Rational((characters + 999) / 1000) * ceiling.thousandCharacters
        }
    }

    public let kind: Kind
    /// `nil` when nothing leaves the phone.
    public let recipient: Recipient?
    public let model: String?
    /// Longest time the recipient may keep what it received. `nil` means nobody stated it, not zero.
    public let retentionDays: Int?
    public let price: TokenPrice?
    /// Which instructions and schema produce the answers. Saved with every entry the provider proposed.
    public let extractionVersion: String
    public let capabilities: Set<Capability>
    public let availability: Availability

    public var id: Kind { kind }

    // Not public: only the combinations below make sense, and a new recipient should be a deliberate change.
    init(
        kind: Kind, recipient: Recipient? = nil, model: String? = nil, retentionDays: Int? = nil,
        price: TokenPrice? = nil, extractionVersion: String = FoodExtraction.version,
        capabilities: Set<Capability> = [], availability: Availability = .available
    ) {
        self.kind = kind
        self.recipient = recipient
        self.model = model
        self.retentionDays = retentionDays
        self.price = price
        self.extractionVersion = extractionVersion
        self.capabilities = capabilities
        self.availability = availability
    }

    public static let localOnly = ProviderDescriptor(kind: .localOnly)

    public static let mock = ProviderDescriptor(kind: .mock, model: "mock", capabilities: [.text])

    /// Checked on 2026-12-27: OpenAI documents plan inference for open-source and locally hosted apps and for
    /// selected partners. A private, closed-source native app is none of these, so this choice is listed, says
    /// why it is off, and never sends anything.
    public static let chatGPTPlan = ProviderDescriptor(kind: .chatGPTPlan, availability: .unavailable(.notEligible))

    /// The OpenAI API behind the person's own server, which holds the key and is billed separately.
    ///
    /// `retentionDays` defaults to the 30 days OpenAI keeps abuse-monitoring logs, which switching off
    /// storage does not shorten. `extractionVersion` is the one the server reports. A server that answers with
    /// sample data passes nothing on, so there `organization` is the server itself.
    public static func openAIResponses(
        host: String, organization: String = "OpenAI", model: String, price: TokenPrice?, retentionDays: Int? = 30,
        extractionVersion: String = FoodExtraction.version, capabilities: Set<Capability> = [.text, .pictures]
    ) -> ProviderDescriptor {
        ProviderDescriptor(
            kind: .openAIResponses, recipient: Recipient(organization: organization, host: host), model: model,
            retentionDays: retentionDays, price: price, extractionVersion: extractionVersion,
            capabilities: capabilities
        )
    }

    public static let openAIResponsesNotConfigured = ProviderDescriptor(
        kind: .openAIResponses, availability: .unavailable(.notConfigured)
    )
}
