import Foundation

/// What an assistant says it saw in the pictures and the note. A proposal and nothing more: the app owns
/// every calculation, every write and every link to a saved record.
///
/// Mirrors `FoodDraft.schema.json` key by key. `FoodDraftSchemaTests` compares the two, so change both.
public struct FoodDraft: Sendable, Hashable {
    public var requestID: String
    public var mode: Mode
    public var candidates: [Candidate] = []
    /// One question in the person's language.
    public var question: String?
    public var warnings: [String] = []

    public enum Mode: String, Sendable, Hashable, CaseIterable {
        case menu, log, label, correction
        case outOfScope = "out_of_scope"
    }

    public struct Candidate: Sendable, Hashable {
        /// Means something inside this one answer only. Never an identifier of a saved record.
        public var candidateID: String
        public var name: String
        public var role: Role = .unknown
        public var availability: Availability = .unknown
        public var price: Rational?
        public var currency: String?
        public var portion: Portion
        public var portionMeaning: PortionMeaning = .unknown
        /// Stated part of `portion` that was eaten. Empty when `portion` already is the eaten amount.
        public var consumedFraction: Rational?
        public var packageNetGrams: Rational?
        public var piecesPerPackage: Rational?
        public var dairy: Dairy = .unknown
        public var facts: [Facts] = []
        public var observations: [Observation] = []
        public var assumptions: [String] = []
    }

    public struct Portion: Sendable, Hashable {
        public var low: Rational?
        public var value: Rational?
        public var high: Rational?
        public var unit: PortionUnit = .unknown
        public var source: PortionSource = .unknown
        public var state: PreparationState = .unknown
    }

    /// One column of a nutrition label.
    public struct Facts: Sendable, Hashable {
        public var basisValue: Rational?
        public var basisUnit: BasisUnit = .unknown
        public var servingGrams: Rational?
        public var values: [Fact] = []
    }

    public struct Fact: Sendable, Hashable {
        public var nutrient: String
        public var value: Rational?
        public var unit: FactUnit = .unknown
        public var qualifier: Qualifier = .unknown
        public var visibleText: String
    }

    public struct Observation: Sendable, Hashable {
        public var inputID: String
        public var evidence: String
    }

    public enum Role: String, Sendable, Hashable, Codable, CaseIterable {
        case menuOption = "menu_option"
        case mealComponent = "meal_component"
        case packagedProduct = "packaged_product"
        case recipeIngredient = "recipe_ingredient"
        case beverage, unknown
    }

    public enum Availability: String, Sendable, Hashable, CaseIterable {
        case available, unknown
        case soldOut = "sold_out"
    }

    public enum PortionUnit: String, Sendable, Hashable, CaseIterable {
        case g, ml, piece, package, serving, tbsp, tsp, scoop, unknown
        case fractionOfBatch = "fraction_of_batch"
    }

    public enum PortionSource: String, Sendable, Hashable, CaseIterable {
        case user, label, menu, unknown
        case visualEstimate = "visual_estimate"
    }

    public enum PortionMeaning: String, Sendable, Hashable, Codable, CaseIterable {
        case served, consumed, planned, unknown
        case packageNet = "package_net"
    }

    public enum Dairy: String, Sendable, Hashable, CaseIterable {
        case explicit, possible, unknown
        case notListed = "not_listed"
    }

    public enum BasisUnit: String, Sendable, Hashable, CaseIterable {
        case g, ml, serving, piece, package, unknown
    }

    public enum FactUnit: String, Sendable, Hashable, CaseIterable {
        case kcal, kJ, g, mg, ug, unknown
        case iu = "IU"
        case percentDV = "percent_DV"
    }

    public enum Qualifier: String, Sendable, Hashable, CaseIterable {
        case equals, approximate, unknown
        case lessThan = "less_than"
    }
}

// MARK: - Reading

extension FoodDraft {
    /// Why an answer could not be read. Names positions and keys, never the values found there.
    public struct FormatError: Error, Sendable, Hashable {
        public enum Problem: String, Sendable, Hashable, CaseIterable {
            case notJSON, repeatedKey, unknownKey, missingKey, wrongType, unknownValue, numberOutOfRange
        }

        public let problem: Problem
        /// Position in the answer, such as `candidates[0].portion.unit`.
        public let path: String

        init(_ problem: Problem, at path: String = "") {
            self.problem = problem
            self.path = path
        }
    }

    /// Reads exactly what the schema allows: every key present, no others, known enum values, plain numbers.
    /// Throws `FormatError`.
    public init(json data: Data) throws {
        do {
            try self.init(StrictJSON(data))
        } catch let failure as StrictJSON.Failure {
            switch failure {
            case .syntax, .tooDeep: throw FormatError(.notJSON)
            case .repeatedKey(let key): throw FormatError(.repeatedKey, at: key)
            case .numberOutOfRange: throw FormatError(.numberOutOfRange)
            }
        }
    }

    private init(_ json: StrictJSON) throws {
        var object = try ObjectReader(json, at: "")
        requestID = try object.string("request_id")
        mode = try object.choice("mode")
        candidates = try object.list("candidates", Candidate.init)
        question = try object.optionalString("question")
        warnings = try object.strings("warnings")
        try object.finish()
    }
}

extension FoodDraft.Candidate {
    fileprivate init(_ json: StrictJSON, at path: String) throws {
        var object = try ObjectReader(json, at: path)
        candidateID = try object.string("candidate_id")
        name = try object.string("name")
        role = try object.choice("role")
        availability = try object.choice("availability")
        price = try object.optionalNumber("price")
        currency = try object.optionalString("currency")
        portion = try object.read("portion", FoodDraft.Portion.init)
        portionMeaning = try object.choice("portion_meaning")
        consumedFraction = try object.optionalNumber("consumed_fraction")
        packageNetGrams = try object.optionalNumber("package_net_g")
        piecesPerPackage = try object.optionalWholeNumber("pieces_per_package")
        dairy = try object.choice("dairy")
        facts = try object.list("facts", FoodDraft.Facts.init)
        observations = try object.list("observations", FoodDraft.Observation.init)
        assumptions = try object.strings("assumptions")
        try object.finish()
    }
}

extension FoodDraft.Portion {
    fileprivate init(_ json: StrictJSON, at path: String) throws {
        var object = try ObjectReader(json, at: path)
        low = try object.optionalNumber("low")
        value = try object.optionalNumber("value")
        high = try object.optionalNumber("high")
        unit = try object.choice("unit")
        source = try object.choice("source")
        state = try object.choice("state")
        try object.finish()
    }
}

extension FoodDraft.Facts {
    fileprivate init(_ json: StrictJSON, at path: String) throws {
        var object = try ObjectReader(json, at: path)
        basisValue = try object.optionalNumber("basis_value")
        basisUnit = try object.choice("basis_unit")
        servingGrams = try object.optionalNumber("serving_g")
        values = try object.list("values", FoodDraft.Fact.init)
        try object.finish()
    }
}

extension FoodDraft.Fact {
    fileprivate init(_ json: StrictJSON, at path: String) throws {
        var object = try ObjectReader(json, at: path)
        nutrient = try object.string("nutrient")
        value = try object.optionalNumber("value")
        unit = try object.choice("unit")
        qualifier = try object.choice("qualifier")
        visibleText = try object.string("visible_text")
        try object.finish()
    }
}

extension FoodDraft.Observation {
    fileprivate init(_ json: StrictJSON, at path: String) throws {
        var object = try ObjectReader(json, at: path)
        inputID = try object.string("input_id")
        evidence = try object.string("evidence")
        try object.finish()
    }
}

/// Reads one object key by key. `finish` fails if anything was left unread, which is how unknown keys are found.
private struct ObjectReader {
    private var members: [String: StrictJSON]
    private let path: String

    init(_ json: StrictJSON, at path: String) throws {
        guard case .object(let members) = json else { throw FoodDraft.FormatError(.wrongType, at: path) }
        self.members = members
        self.path = path
    }

    func finish() throws {
        if let extra = members.keys.min() { throw FoodDraft.FormatError(.unknownKey, at: position(extra)) }
    }

    private func position(_ key: String) -> String { path.isEmpty ? key : path + "." + key }

    private mutating func take(_ key: String) throws -> StrictJSON {
        // Null must be written out. A key that is simply absent means the answer was cut or improvised.
        guard let value = members.removeValue(forKey: key) else {
            throw FoodDraft.FormatError(.missingKey, at: position(key))
        }
        return value
    }

    mutating func string(_ key: String) throws -> String {
        guard case .string(let text) = try take(key) else { throw FoodDraft.FormatError(.wrongType, at: position(key)) }
        return text
    }

    mutating func optionalString(_ key: String) throws -> String? {
        switch try take(key) {
        case .null: return nil
        case .string(let text): return text
        default: throw FoodDraft.FormatError(.wrongType, at: position(key))
        }
    }

    mutating func optionalNumber(_ key: String) throws -> Rational? {
        switch try take(key) {
        case .null: return nil
        case .number(let value): return value
        default: throw FoodDraft.FormatError(.wrongType, at: position(key))
        }
    }

    mutating func optionalWholeNumber(_ key: String) throws -> Rational? {
        let value = try optionalNumber(key)
        guard value?.isWhole ?? true else { throw FoodDraft.FormatError(.wrongType, at: position(key)) }
        return value
    }

    mutating func choice<Choice: RawRepresentable<String>>(_ key: String) throws -> Choice {
        guard let choice = Choice(rawValue: try string(key)) else {
            throw FoodDraft.FormatError(.unknownValue, at: position(key))
        }
        return choice
    }

    mutating func read<Value>(_ key: String, _ body: (StrictJSON, String) throws -> Value) throws -> Value {
        try body(take(key), position(key))
    }

    mutating func list<Value>(_ key: String, _ body: (StrictJSON, String) throws -> Value) throws -> [Value] {
        guard case .array(let elements) = try take(key) else {
            throw FoodDraft.FormatError(.wrongType, at: position(key))
        }
        return try elements.enumerated().map { try body($1, "\(position(key))[\($0)]") }
    }

    mutating func strings(_ key: String) throws -> [String] {
        try list(key) { element, position in
            guard case .string(let text) = element else { throw FoodDraft.FormatError(.wrongType, at: position) }
            return text
        }
    }
}

// MARK: - Writing

extension FoodDraft {
    /// The form a provider answers in. Every key is written, unknown values as null.
    public var json: Data {
        StrictJSON.object([
            "request_id": .string(requestID), "mode": .string(mode.rawValue),
            "candidates": .array(candidates.map(\.json)), "question": .optional(question),
            "warnings": .array(warnings.map { .string($0) }),
        ]).data
    }
}

extension StrictJSON {
    fileprivate static func optional(_ text: String?) -> StrictJSON { text.map { .string($0) } ?? .null }
    fileprivate static func optional(_ number: Rational?) -> StrictJSON { number.map { .number($0) } ?? .null }
}

extension FoodDraft.Candidate {
    fileprivate var json: StrictJSON {
        .object([
            "candidate_id": .string(candidateID), "name": .string(name), "role": .string(role.rawValue),
            "availability": .string(availability.rawValue), "price": .optional(price), "currency": .optional(currency),
            "portion": .object([
                "low": .optional(portion.low), "value": .optional(portion.value), "high": .optional(portion.high),
                "unit": .string(portion.unit.rawValue), "source": .string(portion.source.rawValue),
                "state": .string(portion.state.rawValue),
            ]),
            "portion_meaning": .string(portionMeaning.rawValue), "consumed_fraction": .optional(consumedFraction),
            "package_net_g": .optional(packageNetGrams), "pieces_per_package": .optional(piecesPerPackage),
            "dairy": .string(dairy.rawValue), "facts": .array(facts.map(\.json)),
            "observations": .array(observations.map {
                .object(["input_id": .string($0.inputID), "evidence": .string($0.evidence)])
            }),
            "assumptions": .array(assumptions.map { .string($0) }),
        ])
    }
}

extension FoodDraft.Facts {
    fileprivate var json: StrictJSON {
        .object([
            "basis_value": .optional(basisValue), "basis_unit": .string(basisUnit.rawValue),
            "serving_g": .optional(servingGrams),
            "values": .array(values.map {
                .object([
                    "nutrient": .string($0.nutrient), "value": .optional($0.value), "unit": .string($0.unit.rawValue),
                    "qualifier": .string($0.qualifier.rawValue), "visible_text": .string($0.visibleText),
                ])
            }),
        ])
    }
}
