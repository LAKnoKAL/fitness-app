import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ProductStrengthTests {
    /// pills-42. Read as one number, "875/125" would be 7.
    @Test(arguments: [
        ("500", ["500"]), ("0,0625", ["0.0625"]), ("875/125", ["875", "125"]), ("10 / 160 / 12,5", ["10", "160", "12.5"]),
        ("1 000", ["1000"]), ("875/", nil), ("/125", nil), ("500 мг", nil), ("", nil), ("5-10", nil),
        // panel-11: a thousand or one, nobody can tell.
        ("1,250", nil), ("5,000", nil), ("1.000", nil), ("0,125", ["0.125"]), ("3,125", ["3.125"]), ("1000,5", ["1000.5"]),
    ] as [(String, [String]?)])
    func printedNumbersAreReadOneByOne(_ text: String, _ expected: [String]?) {
        #expect(ProductStrength.values(in: text)?.map(\.canonicalText) == expected, "\(text)")
    }

    /// panel-11 and words-7: "5,000 IU" typed as printed was stored as 5.
    @Test func theUnitSaysWhetherASeparatorGroupsThousands() {
        #expect(TypedAmount("5,000", unit: .iu) == .value(5000) && TypedAmount("10.000", unit: .iu)?.value == 10_000)
        #expect(TypedAmount("1,000", unit: .mg) == .unclear(thousands: 1000, decimal: 1))
        #expect(TypedAmount("1,250") == .unclear(thousands: 1250, decimal: "1.25") && TypedAmount("1,250")?.value == nil)
        for (text, value) in [("0,125", "0.125"), ("12,5", "12.5"), ("3,125", "3.125"), ("2,50", "2.5"), ("1 000", "1000"), ("½", "0.5")] {
            #expect(TypedAmount(text, unit: .mg)?.value?.canonicalText == value, "\(text)")
        }
        #expect(TypedAmount("") == nil && TypedAmount("1,000,000") == nil && TypedAmount("5 мг") == nil)
        #expect(ProductStrength.values(in: "5,000", unit: "МО") == [5000] && ProductStrength.values(in: "5,000", unit: "мг") == nil)
    }

    @Test func aCombinedStrengthIsStoredWithAllItsParts() throws {
        let combined = ProductStrength(875, others: [125], "мг")
        #expect(combined.values == [875, 125] && combined != ProductStrength(875, "мг"))
        #expect(try JSONDecoder().decode(ProductStrength.self, from: try JSONEncoder().encode(combined)) == combined)
        // Products saved before stay the same, byte for byte.
        let stored = Data(#"{"unit":"мг","value":"500"}"#.utf8)
        let single = try JSONDecoder().decode(ProductStrength.self, from: stored)
        #expect(single == ProductStrength(500, "мг"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(single) == stored)
        let product = MedicationProduct(label: ProductLabel(
            category: .medication, name: "Амоксицилін і клавуланова кислота", strength: ProductStrength(875, others: [0], "мг"), unit: .tablet
        ))
        #expect(product.problems == [.strengthNotPositive])
    }
}
