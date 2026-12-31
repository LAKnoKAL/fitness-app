import Foundation
import Testing
@testable import TrackerDomain

/// Keeps `FoodDraft` and `FoodDraft.schema.json` the same thing. A change to only one of them fails here.
@Suite struct FoodDraftSchemaTests {
    private typealias Fix = AssistantFixture

    let schema: StrictJSON
    /// Every property filled in, at least one element in every list.
    let full: StrictJSON

    init() throws {
        schema = try DraftSchema.load()
        full = try StrictJSON(Self.fullDraft.json)
    }

    private static let fullDraft = FoodDraft(
        requestID: "r1", mode: .log,
        candidates: [AssistantFixture.candidate {
            $0.price = 239
            $0.currency = "UAH"
            $0.consumedFraction = "0.5"
            $0.packageNetGrams = 500
            $0.piecesPerPackage = 3
            $0.facts[0].servingGrams = 30
            $0.assumptions = ["Олія не врахована"]
        }],
        question: "Скільки?", warnings: ["Фото розмите"]
    )

    @Test func everyObjectHasTheSameKeys() throws {
        var objects = 0
        DraftSchema.walk(schema) { path, node in
            let properties = Set(DraftSchema.properties(node).keys)
            guard !properties.isEmpty else { return }
            objects += 1
            #expect(DraftSchema.required(node) == properties, "\(path): the contract makes every key required")
            let steps = path.split(separator: ".").flatMap { part -> [StrictJSON.Step] in
                part.hasSuffix("[]") ? [.key(String(part.dropLast(2))), .index(0)] : [.key(String(part))]
            }
            guard case .object(let written) = full[steps] else {
                Issue.record("Swift writes no object at \(path)")
                return
            }
            #expect(Set(written.keys) == properties, "\(path)")
        }
        #expect(objects == 6)
    }

    /// A stored property that is never written would be invisible to the key comparison.
    @Test func everyStoredPropertyIsPartOfTheContract() throws {
        let candidate = Self.fullDraft.candidates[0]
        for (value, path) in [
            (Self.fullDraft as Any, ""), (candidate, "candidates[]"), (candidate.portion, "candidates[].portion"),
            (candidate.facts[0], "candidates[].facts[]"), (candidate.facts[0].values[0], "candidates[].facts[].values[]"),
            (candidate.observations[0], "candidates[].observations[]"),
        ] {
            var count = 0
            DraftSchema.walk(schema) { if $0 == path { count = DraftSchema.properties($1).count } }
            #expect(Mirror(reflecting: value).children.count == count, "\(path)")
        }
    }

    @Test func everyEnumHasTheSameValues() {
        var expected: [String: Set<String>] = [:]
        DraftSchema.walk(schema) { path, node in
            guard case .object(let rules) = node, rules["enum"] != nil else { return }
            expected[path] = Set(DraftSchema.strings(rules["enum"]))
        }
        func values<T: CaseIterable & RawRepresentable<String>>(_ type: T.Type) -> Set<String> {
            Set(T.allCases.map(\.rawValue))
        }
        #expect(expected == [
            "mode": values(FoodDraft.Mode.self),
            "candidates[].role": values(FoodDraft.Role.self),
            "candidates[].availability": values(FoodDraft.Availability.self),
            "candidates[].portion.unit": values(FoodDraft.PortionUnit.self),
            "candidates[].portion.source": values(FoodDraft.PortionSource.self),
            "candidates[].portion.state": values(PreparationState.self),
            "candidates[].portion_meaning": values(FoodDraft.PortionMeaning.self),
            "candidates[].dairy": values(FoodDraft.Dairy.self),
            "candidates[].facts[].basis_unit": values(FoodDraft.BasisUnit.self),
            "candidates[].facts[].values[].unit": values(FoodDraft.FactUnit.self),
            "candidates[].facts[].values[].qualifier": values(FoodDraft.Qualifier.self),
        ])
    }

    /// The mapper crosses over by raw value, so a renamed case would quietly turn into "unknown".
    @Test func wireValuesHaveDomainCounterparts() {
        #expect(FoodDraft.PortionUnit.allCases.filter { MeasureUnit(rawValue: $0.rawValue) == nil } == [.unknown])
        #expect(FoodDraft.FactUnit.allCases.filter { NutrientUnit(rawValue: $0.rawValue) == nil } == [.unknown])
        #expect(FoodDraft.Qualifier.allCases.filter { NutrientAmount.Qualifier(rawValue: $0.rawValue) == nil } == [.unknown])
        #expect(FoodDraft.Dairy.allCases.allSatisfy { DairyStatus(rawValue: $0.rawValue) != nil })
        #expect(FoodDraft.PortionSource.allCases.allSatisfy { QuantityEvidence.Source(rawValue: $0.rawValue) != nil })
        #expect(AssistantMode.allCases.allSatisfy { FoodDraft.Mode(rawValue: $0.rawValue) != nil })
    }

    @Test func exampleReadsExactlyAndSurvivesARoundTrip() throws {
        let example = try FoodDraft(json: Fixture.data("example-draft.json"))
        #expect(example.requestID == "test-pair" && example.mode == .label)
        #expect(example.candidates.map(\.candidateID) == ["f1"])
        #expect(example.candidates[0].facts[0].values.map(\.value) == [130, "5.2", "8.1", "8.3"])
        #expect(example.candidates[0].portionMeaning == .packageNet)
        #expect(try FoodDraft(json: example.json) == example)
        #expect(try StrictJSON(example.json) == StrictJSON(Fixture.data("example-draft.json")))
    }

    // MARK: Strictness

    private func problem(_ json: StrictJSON) -> FoodDraft.FormatError? {
        do {
            _ = try FoodDraft(json: json.data)
            return nil
        } catch { return error as? FoodDraft.FormatError }
    }

    @Test func eachDeviationIsNamed() {
        let candidate: [StrictJSON.Step] = [.key("candidates"), .index(0)]
        #expect(problem(full) == nil)
        #expect(problem(full.replacing([.key("write_to_diary")], with: .bool(true))) == .init(.unknownKey, at: "write_to_diary"))
        #expect(problem(full.replacing(candidate + [.key("price")], with: nil)) == .init(.missingKey, at: "candidates[0].price"))
        #expect(problem(full.replacing([.key("mode")], with: .string("prescribe"))) == .init(.unknownValue, at: "mode"))
        #expect(problem(full.replacing(candidate + [.key("price")], with: .string("239"))) == .init(.wrongType, at: "candidates[0].price"))
        #expect(problem(full.replacing(candidate + [.key("pieces_per_package")], with: .number("2.5")))
            == .init(.wrongType, at: "candidates[0].pieces_per_package"))
        #expect(problem(full.replacing(candidate + [.key("portion"), .key("unit")], with: .null))
            == .init(.wrongType, at: "candidates[0].portion.unit"))
    }

    /// The decoder and an independent reading of the schema must agree on thousands of damaged drafts.
    @Test func decoderAcceptsExactlyWhatTheSchemaAccepts() throws {
        var random = AssistantFixture.Generator(20_261_227)
        let example = try StrictJSON(Fixture.data("example-draft.json"))
        let values: [StrictJSON] = [
            .null, .bool(true), .number(3), .number("3.5"), .number(-1), .string(""), .string("g"), .string("unknown"),
            .string("menu"), .array([]), .array([.string("x")]), .object([:]),
        ]
        var accepted = 0, rejected = 0
        for round in 0..<3000 {
            var json = round.isMultiple(of: 2) ? full : example
            for _ in 0..<Int.random(in: 1...2, using: &random) {
                let path = json.paths.randomElement(using: &random)!
                switch Int.random(in: 0..<4, using: &random) {
                case 0 where !path.isEmpty: json = json.replacing(path, with: nil)
                case 1:
                    if case .object = json[path] { json = json.replacing(path + [.key("extra")], with: .null) }
                default: json = json.replacing(path, with: values.randomElement(using: &random)!)
                }
            }
            let isValid = DraftSchema.accepts(json, schema)
            #expect((problem(json) == nil) == isValid, "\(String(decoding: json.data, as: UTF8.self))")
            if isValid { accepted += 1 } else { rejected += 1 }
        }
        #expect(accepted > 300 && rejected > 300, "Both outcomes have to be exercised")
    }
}

@Suite struct StrictJSONTests {
    private func parse(_ text: String) throws -> StrictJSON { try StrictJSON(Data(text.utf8)) }

    private func failure(_ text: String) -> StrictJSON.Failure? {
        do {
            _ = try parse(text)
            return nil
        } catch { return error as? StrictJSON.Failure }
    }

    @Test func numbersStayExact() throws {
        #expect(try parse("0.1") == .number(Rational(1, 10)))
        #expect(try parse("-12.50e1") == .number(-125))
        #expect(try parse("1E-3") == .number(Rational(1, 1000)))
        #expect(try parse("-0") == .number(0))
        // Foundation cuts this after 38 digits.
        let long = "0." + String(repeating: "6", count: 60)
        #expect(try parse(long) == .number(Rational(canonical: long)!))
    }

    @Test(arguments: [
        "", " ", "{", "[1,2", "{\"a\":1,}", "[1,]", "{\"a\" 1}", "{a:1}", "01", "1.", ".5", "+5", "1e", "-", "NaN", "Infinity",
        "-Infinity", "nul", "tru", "{\"a\":1} x", "{\"a\":1}{\"a\":1}", "\"abc", "\"\\x\"", "\"\\ud800\"",
        "\"\\ud800\\u0041\"", "\"\\ud800\\ud800\"",
        "\"\\udc00\"", "\"line\nbreak\"", "'a'", "// comment", "\u{FEFF}{}", "\"\\u12g4\"", "\"\\u+123\"",
    ])
    func brokenTextIsRejected(_ text: String) { #expect(failure(text) == .syntax) }

    @Test func ambiguousOrAbsurdInputIsRejected() {
        #expect(failure("{\"value\":200,\"value\":2000}") == .repeatedKey("value"))
        #expect(failure("{\"a\":1,\"\\u0061\":2}") == .repeatedKey("a"))
        #expect(failure("1e400") == .numberOutOfRange)
        #expect(failure("1e99999999999999999999") == .numberOutOfRange)
        #expect(failure(String(repeating: "9", count: 101)) == .numberOutOfRange)
        #expect(failure(String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000)) == .tooDeep)
        #expect(throws: StrictJSON.Failure.syntax) { try StrictJSON(Data([0x22, 0xFF, 0x22])) }
    }

    @Test func textSurvivesEscaping() throws {
        #expect(try parse("\"\\u0436\\ud83c\\udf55 \\\"\\\\\\/\\n\\t\"") == .string("ж🍕 \"\\/\n\t"))
        var random = AssistantFixture.Generator(7)
        let alphabet = Array("aж🍕\"\\/\n\t\u{0}\u{1F}é ₴")
        for _ in 0..<300 {
            let text = String((0..<Int.random(in: 0...20, using: &random)).map { _ in alphabet.randomElement(using: &random)! })
            let json = StrictJSON.object([text: .array([.string(text), .number("0.25"), .null, .bool(false)])])
            #expect(try StrictJSON(json.data) == json)
            // Foundation reads the same thing, so the writer is not only consistent with its own reader.
            let object = try JSONSerialization.jsonObject(with: json.data) as? [String: [Any]]
            #expect(object?[text]?.first as? String == text)
        }
    }

    @Test func fractionsAreWrittenTheWayAModelWould() {
        #expect(String(decoding: StrictJSON.number(Rational(2, 3)).data, as: UTF8.self) == "0.666667")
        #expect(String(decoding: StrictJSON.number(Rational(1, 8)).data, as: UTF8.self) == "0.125")
    }
}
