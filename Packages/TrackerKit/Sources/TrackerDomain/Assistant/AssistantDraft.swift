import Foundation

/// A picture or file kept next to a draft. Only its name is stored here, never its bytes.
public struct DraftAsset: Sendable, Hashable, Codable, Identifiable {
    /// Matches the input ID evidence refers to, for example "img-1".
    public let id: String
    public let fileName: String
    /// Tells one set of pixels from another. A cropped picture keeps its name and is still another picture.
    public let mark: String?

    /// `nil` unless `fileName` is a bare name inside the drafts folder. Names can arrive from another app or an
    /// imported file, and "../" must not reach anything else.
    public init?(id: String, fileName: String, mark: String? = nil) {
        let isPath = fileName.contains { $0 == "/" || $0 == "\\" || $0 == "\0" }
        guard !fileName.isEmpty, !fileName.hasPrefix("."), !isPath else { return nil }
        self.id = id
        self.fileName = fileName
        self.mark = mark
    }

    private enum CodingKeys: String, CodingKey { case id, fileName, mark }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let asset = DraftAsset(
            id: try container.decode(String.self, forKey: .id),
            fileName: try container.decode(String.self, forKey: .fileName), mark: try container.decodeIfPresent(String.self, forKey: .mark)
        ) else {
            throw DecodingError.dataCorruptedError(
                forKey: .fileName, in: container, debugDescription: "Not a file name"
            )
        }
        self = asset
    }
}

/// Which provider, model and rules produced a set of proposals.
public struct AnalysisProvenance: Sendable, Hashable, Codable {
    public let requestID: UUID
    public let provider: ProviderDescriptor.Kind
    public let model: String?
    public let extractionVersion: String

    public init(
        requestID: UUID, provider: ProviderDescriptor.Kind, model: String? = nil,
        extractionVersion: String = FoodExtraction.version
    ) {
        self.requestID = requestID
        self.provider = provider
        self.model = model
        self.extractionVersion = extractionVersion
    }
}

public enum AssistantDraftError: Error, Sendable, Hashable {
    /// Applied and discarded drafts no longer change.
    case closed
    /// The prepared change was not made for this version of the draft.
    case operationMismatch
}

/// Food on its way into the diary, from a photo, a shared file or a note. Lives only on this phone and never
/// counts as intake.
///
/// The person can edit it at any time, also while an analysis runs. An answer fills the draft only if nobody
/// touched it since the question was sent. Otherwise it waits in `comparison` until the person takes it.
public struct AssistantDraft: TemporaryRecord, Hashable {
    public static let kind = RecordKind.draft
    /// Elapsed time, not calendar days. Afterwards the app deletes the draft and its pictures.
    public static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    public enum Status: Sendable, Hashable {
        /// Nothing to confirm yet.
        case editing
        case analysing
        /// There are proposals to review.
        case ready
        case failed(AnalysisFailure.Code)
        case applied(operationID: UUID)
        case discarded
    }

    /// The part the person edits.
    public struct Content: Sendable, Hashable, Codable {
        public var mode: AssistantMode
        public var note: String?
        /// What was said about it after the first message, oldest first. The conversation goes on with it when it is opened again.
        public var laterWords: [String]
        /// Day that was on screen. `nil` for something another app shared, which belongs to the day it came.
        public var day: LocalDate?
        public var assets: [DraftAsset]
        public var proposals: DraftProposals

        public init(
            mode: AssistantMode, note: String? = nil, laterWords: [String] = [], day: LocalDate? = nil, assets: [DraftAsset] = [],
            proposals: DraftProposals = .init()
        ) {
            self.mode = mode
            self.note = note
            self.laterWords = laterWords
            self.day = day
            self.assets = assets
            self.proposals = proposals
        }
    }

    /// What taps decided about a menu. Words are in `laterWords`. Nothing read from the pictures: dishes are named, not copied.
    public struct OrderNotes: Sendable, Hashable, Codable {
        public var declined: [DeclinedOption] = []
        public var size: OrderSize?
        public var hoursToNextMeal: Rational?
        /// Grams.
        public var proteinGoal: Rational?

        public init() {}
    }

    /// A diary record this draft wants to change, as it was when the person started.
    public struct BaseRevision: Sendable, Hashable, Codable {
        public let key: RecordKey
        public let revision: Int

        public init(key: RecordKey, revision: Int) {
            self.key = key
            self.revision = revision
        }
    }

    /// An answer that came after the person had changed the draft.
    public struct Comparison: Sendable, Hashable, Codable {
        public let proposals: DraftProposals
        public let provenance: AnalysisProvenance
    }

    private struct Attempt: Sendable, Hashable, Codable {
        let provenance: AnalysisProvenance
        let editCount: Int
    }

    public let id: UUID
    /// How the draft came in: `.photo`, `.shared`, `.conversation` and so on.
    public let origin: EntryOrigin.Kind
    public let createdAt: Date
    public let expiresAt: Date
    public private(set) var status: Status
    public private(set) var content: Content
    /// Text and barcodes read on the phone, one per picture.
    public private(set) var recognized: [RecognizedImage]
    public private(set) var baseRevisions: [BaseRevision]
    /// Who made the current proposals. `nil` when the person did.
    public private(set) var provenance: AnalysisProvenance?
    public private(set) var comparison: Comparison?
    public private(set) var order: OrderNotes?
    private var attempt: Attempt?
    private var editCount: Int
    private var hasEditedProposals: Bool

    public init(
        id: UUID = UUID(), origin: EntryOrigin.Kind, content: Content, baseRevisions: [BaseRevision] = [],
        createdAt: Date
    ) {
        self.id = id
        self.origin = origin
        self.createdAt = createdAt
        self.expiresAt = createdAt.addingTimeInterval(Self.lifetime)
        self.content = content
        self.baseRevisions = baseRevisions
        status = content.proposals.items.isEmpty ? .editing : .ready
        recognized = []
        editCount = 0
        hasEditedProposals = !content.proposals.items.isEmpty
    }

    public var index: RecordIndex {
        RecordIndex(
            instant: createdAt, group: baseRevisions.first?.key.id, status: status.name,
            links: Set(baseRevisions.map(\.key.id))
        )
    }

    /// Values of `index.status` for drafts that still need the person.
    public static let openStatuses: Set<String> = ["editing", "analysing", "ready", "failed"]

    public var isOpen: Bool { Self.openStatuses.contains(status.name) }
    public func isExpired(at now: Date) -> Bool { now >= expiresAt }

    /// Pictures are temporary: they go as soon as the draft is finished or has expired.
    public func needsAssets(at now: Date) -> Bool { isOpen && !isExpired(at: now) }

    /// Expected revision for the edit, so a change made in the diary meanwhile is never overwritten.
    public func expectedRevision(of key: RecordKey) -> Int? { baseRevisions.first { $0.key == key }?.revision }

    /// For the meal this draft becomes.
    public var entryOrigin: EntryOrigin {
        guard let provenance, provenance.provider != .localOnly else { return EntryOrigin(origin, requestID: id) }
        return EntryOrigin(
            // The mock never leaves the phone, so its entries do not claim a cloud. Its name stays visible.
            provenance.provider.cloudService == nil ? origin : .cloudAnalysis, requestID: provenance.requestID,
            provider: provenance.provider.rawValue, model: provenance.model,
            extractionVersion: provenance.extractionVersion
        )
    }

    // MARK: Editing

    /// A change made by the person. Works in every open state, also during an analysis or after a failure.
    public mutating func edit(_ change: (inout Content) -> Void) throws {
        guard isOpen else { throw AssistantDraftError.closed }
        var edited = content
        change(&edited)
        guard edited != content else { return }
        if edited.proposals != content.proposals { hasEditedProposals = true }
        content = edited
        editCount += 1
        if status != .analysing { settle() }
    }

    /// Stores what the phone read from a picture. Evidence, not an edit.
    public mutating func attach(_ image: RecognizedImage) throws {
        guard isOpen else { throw AssistantDraftError.closed }
        recognized.removeAll { $0.id == image.id }
        recognized.append(image)
    }

    /// Decisions about a menu are no edit: an answer that is on its way still fills the draft.
    public mutating func remember(_ notes: OrderNotes) throws {
        guard isOpen else { throw AssistantDraftError.closed }
        order = notes
    }

    /// The person looked at the newer record and wants to change that one instead.
    public mutating func rebase(_ base: BaseRevision) throws {
        guard isOpen else { throw AssistantDraftError.closed }
        baseRevisions.removeAll { $0.key == base.key }
        baseRevisions.append(base)
    }

    public mutating func discard() throws {
        guard isOpen else { throw AssistantDraftError.closed }
        attempt = nil
        comparison = nil
        status = .discarded
    }

    private mutating func settle() { status = content.proposals.items.isEmpty ? .editing : .ready }

    // MARK: Analysis

    /// Starts waiting for one answer. A newer request replaces the older one, whose answer is then ignored.
    /// On-device reading goes the same way with `.localOnly`, because it also takes time.
    public mutating func startAnalysis(_ provenance: AnalysisProvenance) throws {
        guard isOpen else { throw AssistantDraftError.closed }
        attempt = Attempt(provenance: provenance, editCount: editCount)
        comparison = nil
        status = .analysing
    }

    /// Back to the draft as the person left it. An answer that still arrives is ignored.
    public mutating func cancelAnalysis() {
        guard status == .analysing else { return }
        attempt = nil
        settle()
    }

    /// Records why there was no answer. Nothing else changes, and an answer that comes late is still welcome.
    public mutating func failAnalysis(_ code: AnalysisFailure.Code, for requestID: UUID) {
        guard status == .analysing, attempt?.provenance.requestID == requestID else { return }
        status = .failed(code)
    }

    public enum Arrival: Sendable, Hashable {
        case accepted
        /// The person changed the draft meanwhile. Their version stays and the answer waits in `comparison`.
        case heldForComparison
        /// Cancelled, replaced by a newer request, already received, or the draft is closed.
        case ignored
    }

    /// `reported` names the model that really answered. Without it the one that was asked is kept.
    @discardableResult
    public mutating func receive(_ proposals: DraftProposals, for requestID: UUID, from reported: AnalysisProvenance? = nil) -> Arrival {
        guard isOpen, let attempt, attempt.provenance.requestID == requestID else { return .ignored }
        let source = reported.flatMap { $0.requestID == requestID ? $0 : nil } ?? attempt.provenance
        self.attempt = nil
        // Edits made before the request count as well: asking for an opinion is not permission to replace work.
        guard attempt.editCount == editCount, !hasEditedProposals else {
            comparison = Comparison(proposals: proposals, provenance: source)
            settle()
            return .heldForComparison
        }
        content.proposals = proposals
        provenance = source
        settle()
        return .accepted
    }

    /// The person prefers the late answer over their own version.
    public mutating func useComparison() throws {
        guard isOpen else { throw AssistantDraftError.closed }
        guard let comparison else { return }
        content.proposals = comparison.proposals
        provenance = comparison.provenance
        hasEditedProposals = false
        editCount += 1
        self.comparison = nil
        settle()
    }

    public mutating func dismissComparison() { comparison = nil }

    // MARK: Applying

    fileprivate func applied(by operationID: UUID) -> AssistantDraft {
        var copy = self
        copy.status = .applied(operationID: operationID)
        copy.attempt = nil
        copy.comparison = nil
        return copy
    }
}

extension Versioned where Value == AssistantDraft {
    /// Operation ID for saving this version of the draft. Tapping twice or retrying after a timeout repeats the
    /// same operation, which changes the diary once. After an undo the draft has a new revision and a new ID.
    public var applyOperationID: UUID { StableID.make("apply-draft", value.id.uuidString, String(revision)) }

    /// The prepared diary change plus "this draft is done", saved together or not at all.
    /// `change` must have been prepared with `applyOperationID`.
    public func applying(_ change: ChangePreview) throws -> DiaryTransaction {
        guard value.isOpen else { throw AssistantDraftError.closed }
        guard change.transaction.operationID == applyOperationID else { throw AssistantDraftError.operationMismatch }
        var transaction = change.transaction
        try transaction.update(value.applied(by: applyOperationID), expecting: revision)
        return transaction
    }
}

// MARK: - Coding

extension AssistantDraft.Content {
    private enum CodingKeys: String, CodingKey { case mode, note, laterWords, day, assets, proposals }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mode: try container.decode(AssistantMode.self, forKey: .mode),
            note: try container.decodeIfPresent(String.self, forKey: .note),
            laterWords: try container.decodeIfPresent([String].self, forKey: .laterWords) ?? [],
            day: try container.decodeIfPresent(LocalDate.self, forKey: .day),
            assets: try container.decodeIfPresent([DraftAsset].self, forKey: .assets) ?? [],
            proposals: try container.decodeIfPresent(DraftProposals.self, forKey: .proposals) ?? DraftProposals()
        )
    }
}

extension AssistantDraft.Status: Codable {
    private enum CodingKeys: String, CodingKey { case name, code, operationID }

    var name: String {
        switch self {
        case .editing: "editing"
        case .analysing: "analysing"
        case .ready: "ready"
        case .failed: "failed"
        case .applied: "applied"
        case .discarded: "discarded"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .name) {
        case "editing": self = .editing
        case "analysing": self = .analysing
        case "ready": self = .ready
        case "failed": self = .failed(try container.decode(AnalysisFailure.Code.self, forKey: .code))
        case "applied": self = .applied(operationID: try container.decode(UUID.self, forKey: .operationID))
        case "discarded": self = .discarded
        default:
            throw DecodingError.dataCorruptedError(forKey: .name, in: container, debugDescription: "Unknown status")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        switch self {
        case .failed(let code): try container.encode(code, forKey: .code)
        case .applied(let operationID): try container.encode(operationID, forKey: .operationID)
        case .editing, .analysing, .ready, .discarded: break
        }
    }
}

extension AssistantDraft {
    private enum CodingKeys: String, CodingKey {
        case id, origin, createdAt, expiresAt, status, content, recognized, baseRevisions, provenance, comparison, order
        case attempt, editCount, hasEditedProposals
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        origin = try container.decode(EntryOrigin.Kind.self, forKey: .origin)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        expiresAt = try container.decode(Date.self, forKey: .expiresAt)
        status = try container.decode(Status.self, forKey: .status)
        content = try container.decode(Content.self, forKey: .content)
        recognized = try container.decodeIfPresent([RecognizedImage].self, forKey: .recognized) ?? []
        baseRevisions = try container.decodeIfPresent([BaseRevision].self, forKey: .baseRevisions) ?? []
        provenance = try container.decodeIfPresent(AnalysisProvenance.self, forKey: .provenance)
        comparison = try container.decodeIfPresent(Comparison.self, forKey: .comparison)
        order = try container.decodeIfPresent(OrderNotes.self, forKey: .order)
        attempt = try container.decodeIfPresent(Attempt.self, forKey: .attempt)
        editCount = try container.decodeIfPresent(Int.self, forKey: .editCount) ?? 0
        // Without the flag it is safer to assume the proposals were edited than to let an answer replace them.
        hasEditedProposals = try container.decodeIfPresent(Bool.self, forKey: .hasEditedProposals)
            ?? !content.proposals.items.isEmpty
    }
}
