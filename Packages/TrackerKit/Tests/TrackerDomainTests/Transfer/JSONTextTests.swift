import Foundation
import Testing
@testable import TrackerDomain

@Suite struct JSONTextTests {
    private func accepts(_ text: String) -> Bool { (try? JSONText(Data(text.utf8))) != nil }

    @Test func followsTheGrammar() {
        for good in ["{}", "[]", " [ ] ", "0", "-0.5e+10", "1E3", #""a\u00e9\n\/""#, "null", "[true,false,null]",
                     #"{"a":{"b":[1,2,{"c":"д"}]}}"#, "\u{FEFF}{}"] {
            #expect(accepts(good), "\(good)")
        }
        for bad in ["", " ", "{", "[1,]", #"{"a":1,}"#, "{a:1}", #"{"a" 1}"#, "01", "1.", ".5", "+1", "1e", "-", "nul",
                    "tru e", #""a"#, #""\x""#, #""\u12g4""#, "\"a\nb\"", "[1 2]", "{} {}", "'a'", "]", "NaN"] {
            #expect(!accepts(bad), "\(bad)")
        }
    }

    @Test func tellsACutFileFromABrokenOne() throws {
        let whole = #"{"a":[1,"б\u0041",true],"b":{"c":null}}"#
        for length in 1..<whole.utf8.count {
            #expect(throws: JSONText.Failure.endsEarly) { try JSONText(Data(whole.utf8.prefix(length))) }
        }
        #expect(throws: JSONText.Failure.invalid) { try JSONText(Data(#"{"a":x}"#.utf8)) }
        // A lone byte of a two-byte letter.
        #expect(throws: JSONText.Failure.invalid) { try JSONText(Data([0x22, 0xD0, 0x22])) }
    }

    @Test func refusesFilesMadeToExhaustTheApp() {
        #expect(accepts(String(repeating: "[", count: 60) + String(repeating: "]", count: 60)))
        #expect(!accepts(String(repeating: "[", count: 100_000)))
        #expect(accepts("\"" + String(repeating: "7", count: 500) + "\""))
        #expect(!accepts("\"" + String(repeating: "7", count: 100_000) + "\""))
        #expect(accepts("\"" + String(repeating: "7 ", count: 50_000) + "\""), "Long notes are fine")
    }

    /// Spreading a value over lines and folding it back returns the same bytes.
    @Test(arguments: 0..<20) func layoutIsReversible(seed: Int) throws {
        var generator = SeededGenerator(seed: seed)
        let compact = Data(RandomJSON.value(depth: 5, using: &generator).utf8)
        let indented = JSONText.indented(compact)
        let read = try JSONText(indented)
        #expect(read.compact(read.root) == compact)
        let same = try JSONSerialization.jsonObject(with: compact, options: .fragmentsAllowed) as? NSObject
        #expect(try JSONSerialization.jsonObject(with: indented, options: .fragmentsAllowed) as? NSObject == same)
    }

    /// Whatever passes here must also be readable for the decoders that see it next.
    @Test(arguments: 0..<20) func neverAcceptsWhatFoundationRejects(seed: Int) {
        var generator = SeededGenerator(seed: seed)
        let original = Array(RandomJSON.value(depth: 4, using: &generator).utf8)
        // No exponents: 5E391 is good JSON that no Swift number can hold.
        let alphabet = Array("{}[],:\"\\0123456789.-+trufalsn \n\u{1}".utf8)
        var accepted = 0
        for _ in 0..<300 {
            var bytes = original
            for _ in 0..<Int.random(in: 1...2, using: &generator) where !bytes.isEmpty {
                let position = Int.random(in: 0..<bytes.count, using: &generator)
                switch Int.random(in: 0..<3, using: &generator) {
                case 0: bytes.remove(at: position)
                case 1: bytes.insert(alphabet.randomElement(using: &generator)!, at: position)
                default: bytes[position] = alphabet.randomElement(using: &generator)!
                }
            }
            let isAccepted = (try? JSONText(Data(bytes))) != nil
            let isReadable = (try? JSONDecoder().decode(AnyValue.self, from: Data(bytes))) != nil
            if isAccepted { accepted += 1 }
            #expect(!isAccepted || isReadable, "\(String(decoding: bytes, as: UTF8.self))")
        }
        #expect(accepted > 0 && accepted < 300)
    }

    @Test func splitsOneMemberOff() throws {
        let text = try JSONText(Data(#"{ "a" : 1, "payload": {"x": [1, 2]}, "b": "два рядки" }"#.utf8))
        let (rest, value) = try #require(text.split(text.root, at: "payload"))
        #expect(String(decoding: rest, as: UTF8.self) == #"{"a":1,"b":"два рядки"}"#)
        #expect(String(decoding: text.compact(value), as: UTF8.self) == #"{"x":[1,2]}"#)
        #expect(text.split(text.root, at: "missing") == nil)
        #expect(text.elements(text.root) == nil)
        let repeated = try JSONText(Data(#"{"a":1,"payload":2,"a":3}"#.utf8))
        #expect(repeated.split(repeated.root, at: "payload") == nil)
    }
}

/// Decodes any JSON, looking at every value.
private struct AnyValue: Decodable {
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        if let object = try? decoder.container(keyedBy: Key.self) {
            for key in object.allKeys { _ = try object.decode(AnyValue.self, forKey: key) }
        } else if var array = try? decoder.unkeyedContainer() {
            while !array.isAtEnd { _ = try array.decode(AnyValue.self) }
        } else {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() || (try? single.decode(Bool.self)) != nil { return }
            if (try? single.decode(String.self)) != nil { return }
            _ = try single.decode(Double.self)
        }
    }
}

enum RandomJSON {
    static func value(depth: Int, using generator: inout SeededGenerator) -> String {
        switch Int.random(in: 0..<(depth > 0 ? 9 : 6), using: &generator) {
        case 0: return ["true", "false", "null"].randomElement(using: &generator)!
        case 1: return String(Int.random(in: -9999...9999, using: &generator))
        case 2: return "0.\(Int.random(in: 0...999, using: &generator))0"
        case 3, 4, 5: return string(using: &generator)
        case 6: return "[" + children(depth, &generator).joined(separator: ",") + "]"
        default:
            let members = children(depth, &generator).enumerated().map { "\"k\($0.offset)\":\($0.element)" }
            return "{" + members.joined(separator: ",") + "}"
        }
    }

    private static func children(_ depth: Int, _ generator: inout SeededGenerator) -> [String] {
        (0..<Int.random(in: 0...4, using: &generator)).map { _ in value(depth: depth - 1, using: &generator) }
    }

    private static func string(using generator: inout SeededGenerator) -> String {
        let pieces = ["а", "ї", "z", " ", "{", "}", "[", ":", ",", #"\""#, #"\\"#, #"\n"#, #"\u0007"#, #"\/"#, "/", "🥟"]
        return "\"" + (0..<Int.random(in: 0...6, using: &generator))
            .map { _ in pieces.randomElement(using: &generator)! }.joined() + "\""
    }
}
