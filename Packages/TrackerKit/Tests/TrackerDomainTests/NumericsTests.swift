import Foundation
import Testing
@testable import TrackerDomain

@Suite struct NumericsTests {
    struct Case: Decodable {
        let a: String, b: String, sum: String, difference: String, product: String, quotient: String
        let less: Bool, places: Int, rounded: String
    }

    @Test func matchesPythonFractions() throws {
        for row in try Fixture.decode([Case].self, "rational-cases.json") {
            let a = try #require(Rational(canonical: row.a)), b = try #require(Rational(canonical: row.b))
            #expect(a + b == Rational(canonical: row.sum), "\(row.a) + \(row.b)")
            #expect(a - b == Rational(canonical: row.difference), "\(row.a) - \(row.b)")
            #expect(a * b == Rational(canonical: row.product), "\(row.a) * \(row.b)")
            #expect(a / b == Rational(canonical: row.quotient), "\(row.a) / \(row.b)")
            #expect((a < b) == row.less)
            #expect(a.text(places: row.places) == row.rounded, "\(row.a) to \(row.places) places")
            #expect(Rational(canonical: a.canonicalText) == a)
        }
    }

    @Test func splittingNeverLosesAnything() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let total = Rational(Int.random(in: 1...9_999_999, using: &generator), 1000)
            let parts = Int.random(in: 2...37, using: &generator)
            let weights = (0..<parts).map { _ in Int.random(in: 1...500, using: &generator) }
            let whole = weights.reduce(0, +)
            #expect(weights.map { total * Rational($0, whole) }.sum() == total)
        }
    }

    @Test func roundsHalfAwayFromZero() {
        #expect(Rational("187.5").text(places: 0) == "188")
        #expect(Rational("3.05").text(places: 1) == "3.1")
        #expect(Rational("-0.5").text(places: 0) == "-1")
        #expect(Rational("-0.04").text(places: 1) == "0.0")
        #expect(Rational("0.449999999999999999999").text(places: 1) == "0.4")
        #expect(Rational(1, 3).rounded(places: 2) == "0.33")
        #expect(Rational("12.340").text(places: 4, trimmingZeros: true) == "12.34")
    }

    @Test func canonicalText() {
        #expect(Rational("130").canonicalText == "130")
        #expect(Rational("-5.20").canonicalText == "-5.2")
        #expect(Rational(2, 3).canonicalText == "2/3")
        #expect(Rational(1, 8).canonicalText == "0.125")
        #expect(Rational("0.001").canonicalText == "0.001")
        for bad in ["", "-", ".", "1.", "1/0", "1/2/3", "1,5", "abc", "1.2.3", "1e3", " 1"] {
            #expect(Rational(canonical: bad) == nil, "\(bad)")
        }
        #expect(Rational(canonical: ".5") == nil || Rational(canonical: ".5") == Rational(1, 2))
    }

    @Test func decimalConversionIsExact() {
        #expect(Rational(Decimal(string: "0.1")!) == Rational(1, 10))
        #expect(Rational(Decimal(string: "-1234567.8901")!) == "-1234567.8901")
        #expect(Rational(Decimal(1200)) == 1200)
        #expect(Rational(Decimal(string: "1e6")!) == 1_000_000)
        #expect(Rational(Decimal(0)) == 0)
    }

    @Test func codesAsText() throws {
        let value: [Rational] = ["5.2", Rational(2, 3), 0]
        let data = try JSONEncoder().encode(value)
        #expect(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/") == #"["5.2","2/3","0"]"#)
        #expect(try JSONDecoder().decode([Rational].self, from: data) == value)
        #expect(try JSONDecoder().decode([Rational].self, from: Data("[5.2, 100]".utf8)) == ["5.2", 100])
    }

    @Test func localisedNumbers() {
        #expect(NumberStyle.ukrainian.string("1234.56", places: 1) == "1234,6")
        #expect(NumberStyle.ukrainian.string(12345, places: 0) == "12\u{00A0}345")
        #expect(NumberStyle.english.string(1234567, places: 0) == "1,234,567")
        #expect(NumberStyle.ukrainian.string(-500, places: 0) == "\u{2212}500")
        #expect(NumberStyle.ukrainian.string("-0.3", places: 0) == "0")
        #expect(NumberStyle.ukrainian.string(90, places: 0, alwaysShowSign: true) == "+90")
        #expect(NumberStyle.ukrainian.string("10.40", places: 1, trimmingZeros: true) == "10,4")
        #expect(NumberStyle.ukrainian.string("10.0", places: 1, trimmingZeros: true) == "10")
    }

    @Test func hashingMatchesPublishedVectors() {
        #expect(SHA256Digest.hexString(Data("abc".utf8))
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SHA256Digest.hexString(Data())
            == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256Digest.hexString(Data(String(repeating: "a", count: 200).utf8))
            == "c2a908d98f5df987ade41b5fce213067efbcc21ef2240212a41e54b5e7c28ae5")
        #expect(StableID.make("a", "bc") == StableID.make("a", "bc"))
        #expect(StableID.make("a", "b", "c") != StableID.make("a", "bc"))
        #expect(StableID.make("ab", "c") != StableID.make("a", "bc"))
    }
}
