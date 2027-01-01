import Foundation

/// The words a fact was read from and the picture they are in.
public struct LabelEvidence: Sendable, Hashable, Codable {
    public var imageID: String
    public var text: String

    public init(imageID: String, text: String) {
        self.imageID = imageID
        self.text = text
    }
}

/// One fact on a pack, for pointing at what has to be checked.
public enum LabelField: Sendable, Hashable {
    /// Grams.
    case netWeight, drainedWeight, pieceWeight
    /// Millilitres.
    case netVolume
    case pieces, servings, servingSize, barcode
    /// `basis` tells the columns of a table apart.
    case nutrient(NutrientID, basis: Measure?)
}

/// A printed value that text recognition probably got wrong. It is never corrected silently.
public struct UnreadableField: Sendable, Hashable {
    public enum Reason: String, Sendable, Hashable, Codable, CaseIterable {
        /// "O,5 g", "l2 g"
        case letterInNumber
        /// "5,29" where the other rows end with "g".
        case unitReadAsDigit
        /// "5, 2 g", or "1,000 mg" that may be one or a thousand.
        case unclearSeparator
        /// "52 g" where only 5.2 agrees with the stated energy.
        case missingSeparator
        case missingUnit
        /// More grams than the food weighs, or more energy than pure fat has.
        case exceedsBasis
        /// Stated kcal and kJ disagree, and the other values support only one of them.
        case contradictsEnergy
        /// "5,8 g" per 100 g and "17 g" per 30 g: the columns of one table disagree.
        case contradictsColumn
        /// The table has several columns and the value cannot be tied to one.
        case unclearColumn
        /// The nutrient is printed, but no value was recognised next to it.
        case missingValue
        /// The name only resembles the nutrient: "Tłuszoz 27 g".
        case misspelledName
    }

    public var field: LabelField
    public var evidence: LabelEvidence
    public var reason: Reason
    /// What it most likely says. Offer it, do not apply it.
    public var suggestion: Rational?
    public var unit: NutrientUnit?
}

public struct NutrientMention: Sendable, Hashable {
    public var nutrient: NutrientID
    public var evidence: LabelEvidence
}

/// Two places that state different values for the same fact. Neither is used.
public struct LabelConflict: Sendable, Hashable {
    public struct Claim: Sendable, Hashable {
        /// `nil` for barcodes, which are told apart by the evidence.
        public var value: Rational?
        public var unit: NutrientUnit?
        public var evidence: LabelEvidence
    }

    public var field: LabelField
    public var claims: [Claim]
}

/// One column of nutrition facts.
public struct NutritionPanel: Sendable, Hashable {
    /// What the values refer to: 100 g, 100 ml, a serving of 30 g, two capsules. `nil` when the label does not say,
    /// for example because the heading was cut off. Never assume 100 g.
    public var basis: Measure?
    /// "Po przygotowaniu" and "po odsączeniu" columns describe another state than the product in the pack.
    public var state: PreparationState
    public var carbohydrateConvention: CarbohydrateConvention
    /// As printed. A value that looks misread is in `LabelReading.unreadable` instead.
    public var facts: [LabelFact]
    public var imageIDs: [String]
}

/// Everything the pictures of one physical product say. All of it is evidence to review, nothing was eaten yet.
public struct LabelReading: Sendable, Hashable, Identifiable {
    /// Why several pictures were taken for one product.
    public enum Grouping: String, Sendable, Hashable, Codable, CaseIterable {
        case single, statedByCaller, barcode, sharedText
        /// One picture shows the front and the other the nutrition facts, and nothing contradicts it. Worth asking.
        case complementary
    }

    public var imageIDs: [String]
    public var grouping: Grouping
    /// Likeliest first. Words that can be either are in both lists.
    public var names: [LabelEvidence]
    public var brands: [LabelEvidence]
    /// Product codes with a valid check digit. More than one means that the pictures may show different products.
    public var barcodes: [String]
    /// What the pack holds. Never an eaten amount.
    public var packaging: Packaging
    public var calibrations: [SpoonCalibration]
    public var dairy: DairyStatus
    public var dairyEvidence: LabelEvidence?
    public var panels: [NutritionPanel]
    public var unreadable: [UnreadableField]
    public var conflicts: [LabelConflict]
    /// Vitamins and minerals named in a table without a value that could be read. They ask nothing on food. A supplement lists
    /// them without an amount, or it would seem not to have them.
    public var withoutValue: [NutrientMention] = []
    /// Where the packaging facts were read.
    public var evidence: [LabelField: LabelEvidence]

    public var id: String { imageIDs.first ?? "" }
}
