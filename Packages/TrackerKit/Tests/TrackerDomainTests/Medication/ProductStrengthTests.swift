import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ProductStrengthTests {
    /// pills-42. Read as one number, "875/125" would be 7.
    @Test(arguments: [
        ("500", ["500"]), ("0,0625", ["0.0625"]), ("875/125", ["875", "125"]), ("10 / 160 / 12,5", ["10", "160", "12.5"]),
        ("1 000", ["1000"]), ("875/", nil), ("/125", nil), ("500 мг", nil), ("", nil), ("5-10", nil),
    ] as [(String, [String]?)])
    func printedNumbersAreReadOneByOne(_ text: String, _ expected: [String]?) {
        #expect(ProductStrength.values(in: text)?.map(\.canonicalText) == expected, "\(text)")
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
