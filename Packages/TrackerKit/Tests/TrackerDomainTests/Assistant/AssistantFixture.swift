import Foundation
import Testing
@testable import TrackerDomain

/// Synthetic drafts, requests and providers. Names are nested so they cannot clash with other suites.
enum AssistantFixture {
    static let now = at("2026-12-21", "13:00")

    static func request(
        _ mode: AssistantMode = .log, note: String? = nil, texts: [String: String] = ["img-1": "Скляна курка"]
    ) throws -> FoodAnalysisRequest {
        try FoodAnalysisRequest(
            mode: mode, language: .ukrainian, note: note,
            inputs: texts.sorted { $0.key < $1.key }.map { .init(id: $0.key, content: .text($0.value)) }
        )
    }

    static func expectation(
        _ mode: AssistantMode = .log, note: String? = nil, inputs: Set<String> = ["img-1"], id: String = "r1"
    ) -> FoodDraftExpectation {
        FoodDraftExpectation(requestID: id, mode: mode, inputIDs: inputs, note: note)
    }

    /// 200 g of fish in tomato sauce, seen on a plate, with a readable label.
    static func candidate(
        _ id: String = "c1", name: String = "Риба в томатному соусі", _ change: (inout FoodDraft.Candidate) -> Void = { _ in }
    ) -> FoodDraft.Candidate {
        var candidate = FoodDraft.Candidate(
            candidateID: id, name: name, role: .mealComponent, availability: .unknown,
            portion: .init(low: 150, value: 200, high: 260, unit: .g, source: .visualEstimate),
            portionMeaning: .consumed, facts: [fishColumn], observations: [.init(inputID: "img-1", evidence: "Ryba po grecku")]
        )
        change(&candidate)
        return candidate
    }

    static let fishColumn = FoodDraft.Facts(basisValue: 100, basisUnit: .g, values: [
        fact("energy", 130, .kcal), fact("protein", "5.2", .g), fact("fat", "8.1", .g), fact("carbohydrate", "8.3", .g),
    ])

    static func fact(_ nutrient: String, _ value: Rational?, _ unit: FoodDraft.FactUnit) -> FoodDraft.Fact {
        .init(nutrient: nutrient, value: value, unit: unit, qualifier: .equals, visibleText: nutrient)
    }

    static func draft(
        _ candidates: [FoodDraft.Candidate] = [candidate()], mode: FoodDraft.Mode = .log, id: String = "r1",
        question: String? = nil
    ) -> FoodDraft {
        FoodDraft(requestID: id, mode: mode, candidates: candidates, question: question)
    }

    /// The whole path an answer takes before a person sees it.
    static func proposals(
        _ candidates: [FoodDraft.Candidate], _ mode: AssistantMode = .log, note: String? = nil,
        question: String? = nil
    ) throws -> DraftProposals {
        let review = FoodDraftValidator.review(
            draft(candidates, mode: FoodDraft.Mode(rawValue: mode.rawValue)!, question: question),
            for: expectation(mode, note: note)
        )
        return DraftMapper.proposals(from: try #require(review.accepted, "\(review.fatal)"))
    }

    /// Food typed in by the person.
    static func ownEntry(_ food: FoodSnapshot, _ amount: Rational, _ unit: MeasureUnit) -> DraftProposal {
        DraftProposal(MealComponent(food: food, quantity: EnteredQuantity(amount, unit)))
    }

    // MARK: Providers

    static let cloud = ProviderDescriptor.openAIResponses(
        host: "tracker.example", model: "vision-test",
        price: .init(input: "0.10", output: "0.50", currency: "USD", asOf: day("2026-12-27")),
        extractionVersion: "food-draft-1.a1b2c3d4"
    )

    /// What the plan provider would look like if this app were eligible.
    static let plan = ProviderDescriptor(
        kind: .chatGPTPlan, recipient: .init(organization: "OpenAI", host: "api.openai.com"), model: "plan-test",
        capabilities: [.text, .pictures]
    )

    static func consents(_ providers: ProviderDescriptor...) -> CloudConsents {
        var consents = CloudConsents()
        for provider in providers { CloudDisclosure(provider).map { consents.grant($0, at: now) } }
        return consents
    }

    /// Remembers every request it was given.
    actor Spy: FoodInterpreting {
        nonisolated let descriptor: ProviderDescriptor
        private let respond: @Sendable (FoodAnalysisRequest) async throws -> Data
        private(set) var requests: [FoodAnalysisRequest] = []

        init(_ descriptor: ProviderDescriptor, _ respond: @escaping @Sendable (FoodAnalysisRequest) async throws -> Data) {
            self.descriptor = descriptor
            self.respond = respond
        }

        func interpret(_ request: FoodAnalysisRequest) async throws -> InterpretedAnswer {
            requests.append(request)
            return InterpretedAnswer(try await respond(request))
        }
    }

    /// A provider that answers with these candidates.
    static func spy(
        _ descriptor: ProviderDescriptor = cloud, mode: FoodDraft.Mode? = nil,
        finding candidates: [FoodDraft.Candidate] = [candidate()]
    ) -> Spy {
        Spy(descriptor) { request in
            draft(candidates, mode: mode ?? FoodDraft.Mode(rawValue: request.mode.rawValue)!, id: request.wireID).json
        }
    }

    // MARK: Randomness

    /// SplitMix64: the same seed always gives the same cases.
    struct Generator: RandomNumberGenerator {
        var state: UInt64

        init(_ seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

/// The parts of JSON Schema that `FoodDraft.schema.json` uses, checked without the Swift types.
enum DraftSchema {
    static func load() throws -> StrictJSON { try StrictJSON(Fixture.data("FoodDraft.schema.json")) }

    static func accepts(_ value: StrictJSON, _ schema: StrictJSON) -> Bool {
        guard case .object(let rules) = schema else { return false }
        guard types(rules).contains(where: { matches(value, $0) }) else { return false }
        if case .array(let allowed) = rules["enum"], !allowed.contains(value) { return false }
        switch value {
        case .object(let members):
            let known = properties(schema)
            return required(schema).allSatisfy { members[$0] != nil }
                && (rules["additionalProperties"] != .bool(false) || members.keys.allSatisfy { known[$0] != nil })
                && members.allSatisfy { key, member in known[key].map { accepts(member, $0) } ?? true }
        case .array(let elements):
            guard let items = rules["items"] else { return true }
            return elements.allSatisfy { accepts($0, items) }
        default:
            return true
        }
    }

    static func properties(_ schema: StrictJSON) -> [String: StrictJSON] {
        guard case .object(let rules) = schema, case .object(let known) = rules["properties"] else { return [:] }
        return known
    }

    static func required(_ schema: StrictJSON) -> Set<String> {
        guard case .object(let rules) = schema else { return [] }
        return Set(strings(rules["required"]))
    }

    static func types(_ rules: [String: StrictJSON]) -> [String] {
        if case .string(let one) = rules["type"] { return [one] }
        return strings(rules["type"])
    }

    static func strings(_ json: StrictJSON?) -> [String] {
        guard case .array(let elements) = json else { return [] }
        return elements.compactMap { if case .string(let text) = $0 { text } else { nil } }
    }

    private static func matches(_ value: StrictJSON, _ type: String) -> Bool {
        switch (value, type) {
        case (.null, "null"), (.bool, "boolean"), (.string, "string"), (.number, "number"), (.array, "array"),
             (.object, "object"): true
        case (.number(let number), "integer"): number.isWhole
        default: false
        }
    }

    /// Every object and enum in the schema by dotted path. Array elements share the path of their array.
    static func walk(_ schema: StrictJSON, path: String = "", _ visit: (String, StrictJSON) -> Void) {
        visit(path, schema)
        for (key, child) in properties(schema) { walk(child, path: path.isEmpty ? key : path + "." + key, visit) }
        if case .object(let rules) = schema, let items = rules["items"] { walk(items, path: path + "[]", visit) }
    }
}

extension StrictJSON {
    enum Step: Hashable { case key(String), index(Int) }

    var paths: [[Step]] {
        switch self {
        case .object(let members):
            [[]] + members.sorted { $0.key < $1.key }.flatMap { key, value in value.paths.map { [.key(key)] + $0 } }
        case .array(let elements): [[]] + elements.enumerated().flatMap { index, value in value.paths.map { [.index(index)] + $0 } }
        default: [[]]
        }
    }

    subscript(_ path: some Collection<Step>) -> StrictJSON? {
        guard let step = path.first else { return self }
        switch (self, step) {
        case (.object(let members), .key(let key)): return members[key]?[path.dropFirst()]
        case (.array(let elements), .index(let index)): return elements.indices.contains(index) ? elements[index][path.dropFirst()] : nil
        default: return nil
        }
    }

    /// Copy with one node replaced, or removed when `value` is `nil`.
    func replacing(_ path: some Collection<Step>, with value: StrictJSON?) -> StrictJSON {
        guard let step = path.first else { return value ?? .null }
        let rest = path.dropFirst()
        switch (self, step) {
        case (.object(var members), .key(let key)):
            members[key] = rest.isEmpty ? value : members[key]?.replacing(rest, with: value)
            return .object(members)
        case (.array(var elements), .index(let index)):
            if rest.isEmpty, value == nil {
                elements.remove(at: index)
            } else {
                elements[index] = elements[index].replacing(rest, with: value)
            }
            return .array(elements)
        default:
            return self
        }
    }
}
