import Foundation

/// What the person asked the assistant to do. Always visible and always their choice.
public enum AssistantMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// "What should I order?"
    case menu
    case log
    case label
    case correction
}

public enum FoodExtraction {
    /// Version of the schema and checks in this app. The instructions for the model live on the server that talks
    /// to it, which reports a longer version of its own.
    public static let version = "food-draft-1"
}

/// The only thing a provider ever receives.
///
/// There is no field for a profile, goals, Health values, doses, supplements or diary entries, and no
/// free-form one to slip them into. A new field here is a privacy decision: a test lists the allowed ones.
public struct FoodAnalysisRequest: Sendable, Hashable, Identifiable {
    /// Says nothing about the person or the content. Repeating it must not create a second analysis.
    public let id: UUID
    public let mode: AssistantMode
    /// Language for names and the question.
    public let language: AppLanguage
    public let note: String?
    public let inputs: [Input]

    public struct Input: Sendable, Hashable, Identifiable {
        public enum Content: Sendable, Hashable {
            case picture(JPEGImage)
            /// Text read on the phone. Usually enough for a label, and the picture then stays here.
            case text(String)
        }

        /// Scoped to this request, for example "img-1". The answer cites it as evidence.
        public let id: String
        public let content: Content

        public init(id: String, content: Content) {
            self.id = id
            self.content = content
        }

        public init(_ recognized: RecognizedImage) {
            self.init(id: recognized.id, content: .text(recognized.lines.map(\.text).joined(separator: "\n")))
        }
    }

    public enum Problem: Error, Sendable, Hashable {
        case nothingToSend
        case tooManyInputs
        case noteTooLong
        case invalidInputID(String)
        case emptyText(inputID: String)
        case textTooLong(inputID: String)
        case pictureTooLarge(inputID: String)
        case picturesTooLarge
    }

    /// Defaults of the server, so that it does not turn down what the app let through. Lengths are in UTF-16
    /// units, because that is how the server counts.
    public enum Limits {
        /// Seven overlapping menu screenshots have to fit.
        public static let inputs = 10
        public static let noteLength = 1000
        public static let textLength = 8000
        public static let pictureBytes = 2_000_000
        public static let picturePixels = 12_500_000
        /// Base64 adds a third, and the whole body may have 16 MB.
        public static let allPictureBytes = 11_000_000
    }

    /// Evidence with this input ID refers to the person's note instead of a picture.
    public static let noteInputID = "note"

    /// The identifier as it is sent and expected back.
    public var wireID: String { id.uuidString.lowercased() }

    public init(
        id: UUID = UUID(), mode: AssistantMode, language: AppLanguage, note: String?, inputs: [Input]
    ) throws {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty || !inputs.isEmpty else { throw Problem.nothingToSend }
        guard trimmed.utf16.count <= Limits.noteLength else { throw Problem.noteTooLong }
        guard inputs.count <= Limits.inputs else { throw Problem.tooManyInputs }
        var seen: Set<String> = [Self.noteInputID]
        var pictureBytes = 0
        for input in inputs {
            guard Self.isPlainID(input.id), seen.insert(input.id).inserted else {
                throw Problem.invalidInputID(input.id)
            }
            switch input.content {
            case .text(let text):
                guard text.contains(where: { !$0.isWhitespace }) else { throw Problem.emptyText(inputID: input.id) }
                guard text.utf16.count <= Limits.textLength else { throw Problem.textTooLong(inputID: input.id) }
            case .picture(let picture):
                guard picture.data.count <= Limits.pictureBytes,
                      picture.width * picture.height <= Limits.picturePixels else {
                    throw Problem.pictureTooLarge(inputID: input.id)
                }
                pictureBytes += picture.data.count
            }
        }
        guard pictureBytes <= Limits.allPictureBytes else { throw Problem.picturesTooLarge }
        self.id = id
        self.mode = mode
        self.language = language
        self.note = trimmed.isEmpty ? nil : trimmed
        self.inputs = inputs
    }

    /// Short ASCII names only, so a file name such as "Olena clinic visit.jpg" cannot become an identifier.
    private static func isPlainID(_ id: String) -> Bool {
        (1...32).contains(id.utf8.count) && id.utf8.allSatisfy {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                || $0 == UInt8(ascii: "-")
        }
    }
}

/// Body of `POST /v1/food-drafts`, see `backend/openapi.yaml`. Written by hand so that adding a stored property
/// never widens what is sent. The server refuses fields it does not know.
extension FoodAnalysisRequest: Encodable {
    private enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case mode, locale, note, inputs
    }

    private enum InputKeys: String, CodingKey {
        case id, type, text, data
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(wireID, forKey: .requestID)
        try container.encode(mode, forKey: .mode)
        try container.encode(language, forKey: .locale)
        try container.encode(note, forKey: .note)
        var list = container.nestedUnkeyedContainer(forKey: .inputs)
        for input in inputs {
            var item = list.nestedContainer(keyedBy: InputKeys.self)
            try item.encode(input.id, forKey: .id)
            switch input.content {
            case .picture(let picture):
                try item.encode("image_jpeg", forKey: .type)
                try item.encode(picture.data.base64EncodedString(), forKey: .data)
            case .text(let text):
                try item.encode("text", forKey: .type)
                try item.encode(text, forKey: .text)
            }
        }
    }
}

/// Exactly what would leave the phone, to whom and on what terms.
///
/// The consent screen shows this value and `FoodAnalysisService` sends this value, so the two cannot differ.
public struct OutboundPreview: Sendable, Hashable {
    public enum Item: Sendable, Hashable {
        /// The task, which is also the purpose shown to the person.
        case mode(AssistantMode)
        case language(AppLanguage)
        case note(String)
        case picture(id: String, JPEGImage)
        case text(id: String, String)
    }

    public let request: FoodAnalysisRequest
    /// Recipient, model, retention and price.
    public let provider: ProviderDescriptor

    public init(request: FoodAnalysisRequest, provider: ProviderDescriptor) {
        self.request = request
        self.provider = provider
    }

    /// Saved with the draft, so every entry can say which provider and model proposed it.
    public var provenance: AnalysisProvenance {
        AnalysisProvenance(
            requestID: request.id, provider: provider.kind, model: provider.model,
            extractionVersion: provider.extractionVersion
        )
    }

    /// The same with the model and the instructions that were really used, if the server says so.
    public func provenance(of answer: InterpretedAnswer) -> AnalysisProvenance {
        AnalysisProvenance(
            requestID: request.id, provider: provider.kind, model: answer.model ?? provider.model,
            extractionVersion: answer.extractionVersion ?? provider.extractionVersion
        )
    }

    /// Everything in the request except its random identifier.
    public var items: [Item] {
        [.mode(request.mode), .language(request.language)] + (request.note.map { [.note($0)] } ?? [])
            + request.inputs.map { input in
                switch input.content {
                case .picture(let picture): .picture(id: input.id, picture)
                case .text(let text): .text(id: input.id, text)
                }
            }
    }

    /// Size of the pictures and texts, before transport encoding.
    public var byteCount: Int {
        items.map { item in
            switch item {
            case .mode, .language: 0
            case .note(let text), .text(_, let text): text.utf8.count
            case .picture(_, let picture): picture.data.count
            }
        }.reduce(0, +)
    }
}
