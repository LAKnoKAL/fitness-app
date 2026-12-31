import Foundation

/// One amount found in a text, with the words it came from.
public struct QuantityMention: Sendable, Hashable {
    public enum Role: String, Sendable, Hashable, Codable, CaseIterable {
        /// An amount of food that was eaten, served or ordered.
        case consumed
        /// What one pack holds: "500 г упаковка". Never an eaten amount.
        case packageNet
        /// How many pieces or servings one pack holds: "по 3 в упаковці". The unit tells which.
        case perPackageCount
        /// Size of one of the things counted just before it: "3 котлети по 80 г", "порція (350 г)". Without a count, as in
        /// "кожна 80 г", the things were named in an earlier message.
        case each
        /// Explains, repeats or replaces another number and must not be added to it: "130 ккал на 100 г",
        /// "3 oz (85 g)", the first amount in "не 200 г, а 150 г".
        case context
        /// May be a total, a single piece, a glass of unknown size or something not eaten. Ask.
        case unclear
    }

    public var quantity: EnteredQuantity
    public var role: Role
    /// Other units the same words allow, likeliest first. "Ложка" is a tablespoon or a teaspoon; "половину" is half
    /// of a serving, a pack or a batch. The caller picks the one the food can resolve, or asks.
    public var alternativeUnits: [MeasureUnit]
    /// "Близько 200 г".
    public var isApproximate: Bool
    /// Why this much was not eaten: "залишив 50 г", "з них 50 г кістки". Such an amount is never `consumed`.
    public var deduction: PortionDeduction.Reason?
    public var range: Range<String.Index>
}

/// Everything about amounts in one text. Prices and percentages are never quantities.
public struct QuantityReading: Sendable, Hashable {
    /// A number without a unit: "200" as an answer to "how many grams?".
    public struct BareNumber: Sendable, Hashable {
        public var value: Rational
        public var low: Rational?
        public var high: Rational?
        public var isApproximate = false
        public var deduction: PortionDeduction.Reason?
        public var range: Range<String.Index>
    }

    public struct Percentage: Sendable, Hashable {
        public var value: Rational
        /// The words tie it to dairy or say "fat". Otherwise it may be cocoa, juice or a discount.
        public var isFat: Bool
        public var range: Range<String.Index>
    }

    /// "350 ккал", "2200 кДж", "20 г білка": a fact about a food and never an amount of one.
    public struct StatedNutrient: Sendable, Hashable {
        public var fact: LabelFact
        /// "На 100 г", "на порцію". `nil` when the words only name the value.
        public var basis: Measure?
        /// "По 220 ккал", "220 kcal each"
        public var isPerThing = false
        public var range: Range<String.Index>
    }

    /// "Чайні, не столові": only the measure changes, never the weight behind it.
    public struct UnitCorrection: Sendable, Hashable {
        public var from: MeasureUnit
        public var to: MeasureUnit
        public var range: Range<String.Index>
    }

    public var mentions: [QuantityMention] = []
    public var bareNumbers: [BareNumber] = []
    public var percentages: [Percentage] = []
    public var nutrients: [StatedNutrient] = []
    public var unitCorrection: UnitCorrection?
    /// "Решту", "the rest". Only the batch knows how much that is.
    public var remainders: [Range<String.Index>] = []
    /// "Не доїв", "трохи залишив": something was left, and nobody said how much.
    public var openLeftovers: [Range<String.Index>] = []
    /// "З кістками", "зі шкаралупою": the weight next to it is more than what can be eaten.
    public var weightsWithBones: [Range<String.Index>] = []
    /// The words left after amounts, prices, percentages, dates, meals and eating verbs. They name the foods.
    public var names: [Range<String.Index>] = []
    /// The same words as one text.
    public var remainingText = ""

    public init() {}

    /// Pieces in one pack, when the text says so and does not contradict itself.
    public var piecesPerPackage: Rational? {
        let counts = Set(mentions.filter { $0.role == .perPackageCount && $0.quantity.unit != .serving }.map(\.quantity.value))
        return counts.count == 1 ? counts.first : nil
    }

    /// Fat content of milk, kefir or cheese in percent.
    public var fatPercentage: Rational? {
        let values = Set(percentages.filter(\.isFat).map(\.value))
        return values.count == 1 ? values.first : nil
    }
}

/// Reads amounts from Ukrainian, English, Polish and mixed text.
///
/// It reports what was said, not what it weighs: pieces, spoons and packs keep their unit until the food's own
/// facts resolve them. Only units with a fixed size are converted (kg, l, oz, lb).
public enum QuantityParser {
    public static func parse(_ text: String) -> QuantityReading {
        var scanner = QuantityScanner(TokenizedText(text))
        return scanner.read()
    }
}
