import Foundation

/// Why there is nothing to review. The draft stays as it was, and manual entry always works.
public struct AnalysisFailure: Error, Sendable, Hashable {
    public enum Code: String, Sendable, Hashable, Codable, CaseIterable {
        // Decided on the phone. Nothing was sent.
        case consentRequired, notEligible, notConfigured, unsupportedInput
        // Reported by the provider or the connection.
        case offline, unauthorized, planScopeMissing, refused, timeout, rateLimited, spendLimit, malformed, tooLarge, cancelled
        case providerSpendLimit
        case providerFailure
        // An answer came back and was discarded.
        case invalidAnswer, outOfScope, nothingFound
    }

    public let code: Code
    public let retryAfterSeconds: Int?
    /// What was wrong with a discarded answer.
    public let issues: [FoodDraftIssue]

    public init(_ code: Code, retryAfterSeconds: Int? = nil, issues: [FoodDraftIssue] = []) {
        self.code = code
        self.retryAfterSeconds = retryAfterSeconds
        self.issues = issues
    }

    init(reportedBy provider: InterpreterError) {
        var seconds: Int?
        let code: Code = switch provider {
        case .notConfigured: .notConfigured
        case .offline: .offline
        case .unauthorized: .unauthorized
        case .planScopeMissing: .planScopeMissing
        case .refused: .refused
        case .timeout: .timeout
        case .rateLimited: .rateLimited
        case .spendLimit: .spendLimit
        case .providerSpendLimit: .providerSpendLimit
        case .malformed: .malformed
        case .tooLarge: .tooLarge
        case .cancelled: .cancelled
        case .providerFailure: .providerFailure
        }
        switch provider {
        case .rateLimited(let wait), .spendLimit(let wait): seconds = wait
        default: break
        }
        self.init(code, retryAfterSeconds: seconds)
    }
}

public enum AnalysisOutcome: Sendable, Hashable {
    /// The checked answer and who gave it.
    case answered(ValidatedFoodDraft, AnalysisProvenance)
    case failed(AnalysisFailure)
}

/// The only door to a provider: checks consent, sends what the preview showed, and checks what comes back.
///
/// It calls the provider named in the preview once. When that fails the failure is returned. It never retries
/// and never tries another provider, because the other one may cost money or belong to someone else.
public struct FoodAnalysisService: Sendable {
    /// Larger than any real menu.
    public static let maxAnswerBytes = 1_000_000

    private let interpreters: [any FoodInterpreting]

    public init(_ interpreters: [any FoodInterpreting]) { self.interpreters = interpreters }

    /// Every choice for the settings screen, including those that cannot be used and the reason.
    public var providers: [ProviderDescriptor] {
        ProviderDescriptor.Kind.allCases.compactMap { kind in
            if let configured = interpreters.map(\.descriptor).first(where: { $0.kind == kind }) { return configured }
            return switch kind {
            case .localOnly: .localOnly
            case .chatGPTPlan: .chatGPTPlan
            case .openAIResponses: .openAIResponsesNotConfigured
            case .mock: nil
            }
        }
    }

    public func analyze(_ preview: OutboundPreview, consents: CloudConsents) async -> AnalysisOutcome {
        let provider = preview.provider
        if case .unavailable(let reason) = provider.availability {
            return .failed(AnalysisFailure(reason == .notEligible ? .notEligible : .notConfigured))
        }
        // The whole description has to match: a new recipient or retention needs a new preview.
        guard let interpreter = interpreters.first(where: { $0.descriptor == provider }) else {
            return .failed(AnalysisFailure(.notConfigured))
        }
        guard consents.allows(provider) else { return .failed(AnalysisFailure(.consentRequired)) }
        guard provider.capabilities.isSuperset(of: preview.request.neededCapabilities) else {
            return .failed(AnalysisFailure(.unsupportedInput))
        }

        let answer: InterpretedAnswer
        do {
            try Task.checkCancellation()
            answer = try await interpreter.interpret(preview.request)
            try Task.checkCancellation()
        } catch let error as InterpreterError {
            return .failed(AnalysisFailure(reportedBy: error))
        } catch is CancellationError {
            return .failed(AnalysisFailure(.cancelled))
        } catch {
            return .failed(AnalysisFailure(.providerFailure))
        }
        return Self.check(answer.draft, for: FoodDraftExpectation(preview.request), from: preview.provenance(of: answer))
    }

    /// Decodes and validates an untrusted answer.
    static func check(_ answer: Data, for expectation: FoodDraftExpectation, from provenance: AnalysisProvenance) -> AnalysisOutcome {
        guard answer.count <= maxAnswerBytes else { return .failed(AnalysisFailure(.tooLarge)) }
        guard let draft = try? FoodDraft(json: answer) else { return .failed(AnalysisFailure(.malformed)) }
        let review = FoodDraftValidator.review(draft, for: expectation)
        if let accepted = review.accepted { return .answered(accepted, provenance) }
        let code: AnalysisFailure.Code = switch review.fatal.map(\.code) {
        case [.outOfScope]: .outOfScope
        case [.nothingFound]: .nothingFound
        default: .invalidAnswer
        }
        return .failed(AnalysisFailure(code, issues: review.fatal))
    }
}

extension FoodAnalysisRequest {
    fileprivate var neededCapabilities: Set<ProviderDescriptor.Capability> {
        var needed: Set<ProviderDescriptor.Capability> = note == nil ? [] : [.text]
        for input in inputs {
            switch input.content {
            case .picture: needed.insert(.pictures)
            case .text: needed.insert(.text)
            }
        }
        return needed
    }
}
