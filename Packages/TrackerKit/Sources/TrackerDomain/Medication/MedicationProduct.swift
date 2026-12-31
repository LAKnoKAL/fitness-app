import Foundation

/// What one counted unit is.
public enum DoseUnit: String, Sendable, Hashable, Codable, CaseIterable {
    case tablet, capsule, softgel
    case milliliter = "ml"
    case drop, scoop, sachet, spray, other
}

public enum DosageForm: String, Sendable, Hashable, Codable, CaseIterable {
    case tablet, capsule, softgel, liquid, drops, powder, spray, other
}

/// Active substance in one unit as printed, for example "500 mg". It is shown next to the number of units and
/// never multiplied with it, so strength and quantity cannot be mixed up.
public struct ProductStrength: Sendable, Hashable, Codable {
    public var value: Rational
    /// Further substances of a combined product in printed order: 125 for "875/125 mg".
    public var others: [Rational]
    public var unit: String

    public init(_ value: Rational, others: [Rational] = [], _ unit: String) {
        self.value = value
        self.others = others
        self.unit = unit
    }

    public var values: [Rational] { [value] + others }

    /// The numbers of "500", "0,0625" or "875/125". `nil` when the text says anything else.
    public static func values(in text: String) -> [Rational]? {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map { part -> Rational? in
            let written = TextNormalizer.normalize(String(part)).filter { $0 != " " }
            let numbers = NumberScanner.scan(written)
            guard numbers.count == 1, numbers[0].range == 0..<written.count else { return nil }
            return numbers[0].value
        }
        return parts.contains(nil) ? nil : parts.compactMap { $0 }
    }

    private enum CodingKeys: CodingKey { case value, others, unit }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(Rational.self, forKey: .value)
        others = try container.decodeIfPresent([Rational].self, forKey: .others) ?? []
        unit = try container.decode(String.self, forKey: .unit)
    }

    /// A single substance is written the way it always was, so equal products keep equal bytes.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        if !others.isEmpty { try container.encode(others, forKey: .others) }
        try container.encode(unit, forKey: .unit)
    }
}

/// What the package says. A dose embeds the label it was recorded with, so a new label never changes the past.
public struct ProductLabel: Sendable, Hashable, Codable {
    public enum Category: String, Sendable, Hashable, Codable, CaseIterable { case medication, supplement }

    public var category: Category
    public var name: String
    public var strength: ProductStrength?
    public var form: DosageForm
    /// What one unit of quantity means in schedules, doses and stock.
    public var unit: DoseUnit
    /// Name of the unit when `unit` is `.other`.
    public var customUnit: String?
    public var panel: IngredientPanel?

    public init(
        category: Category, name: String, strength: ProductStrength? = nil, form: DosageForm = .other,
        unit: DoseUnit, customUnit: String? = nil, panel: IngredientPanel? = nil
    ) {
        self.category = category
        self.name = name
        self.strength = strength
        self.form = form
        self.unit = unit
        self.customUnit = customUnit
        self.panel = panel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        category = try container.decode(Category.self, forKey: .category)
        name = try container.decode(String.self, forKey: .name)
        strength = try container.decodeIfPresent(ProductStrength.self, forKey: .strength)
        form = try container.decodeIfPresent(DosageForm.self, forKey: .form) ?? .other
        unit = try container.decode(DoseUnit.self, forKey: .unit)
        customUnit = try container.decodeIfPresent(String.self, forKey: .customUnit)
        panel = try container.decodeIfPresent(IngredientPanel.self, forKey: .panel)
    }
}

public struct StockTracking: Sendable, Hashable, Codable {
    /// Warn at or below this many units. `nil` tracks the amount without a warning.
    public var refillThreshold: Rational?

    public init(refillThreshold: Rational? = nil) { self.refillThreshold = refillThreshold }
}

/// Connection to a medication in Apple Health, made only after the person confirmed it.
public struct AppleHealthLink: Sendable, Hashable, Codable {
    public var medicationID: String
    /// Apple doses the person chose to leave out. They are not proposed again.
    public private(set) var declinedDoseIDs: [String]

    public init(medicationID: String, declinedDoseIDs: [String] = []) {
        self.medicationID = medicationID
        // Sorted, so equal links always have equal bytes.
        self.declinedDoseIDs = Set(declinedDoseIDs).sorted()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            medicationID: try container.decode(String.self, forKey: .medicationID),
            declinedDoseIDs: try container.decodeIfPresent([String].self, forKey: .declinedDoseIDs) ?? []
        )
    }

    public func declining(_ doseID: String) -> AppleHealthLink {
        AppleHealthLink(medicationID: medicationID, declinedDoseIDs: declinedDoseIDs + [doseID])
    }
}

/// A medication or supplement the person entered. The app never derives one from a photo or a message.
public struct MedicationProduct: DiaryRecord, Hashable {
    public static let kind = RecordKind.product

    public var id: UUID
    public var label: ProductLabel
    /// The person's own words from the prescription or the package. Shown as they are, never interpreted.
    public var directions: String?
    public var isArchived: Bool
    /// `nil` when stock is not tracked.
    public var stock: StockTracking?
    public var healthLink: AppleHealthLink?

    public init(
        id: UUID = UUID(), label: ProductLabel, directions: String? = nil, isArchived: Bool = false,
        stock: StockTracking? = nil, healthLink: AppleHealthLink? = nil
    ) {
        self.id = id
        self.label = label
        self.directions = directions
        self.isArchived = isArchived
        self.stock = stock
        self.healthLink = healthLink
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        label = try container.decode(ProductLabel.self, forKey: .label)
        directions = try container.decodeIfPresent(String.self, forKey: .directions)
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        stock = try container.decodeIfPresent(StockTracking.self, forKey: .stock)
        healthLink = try container.decodeIfPresent(AppleHealthLink.self, forKey: .healthLink)
    }

    public var index: RecordIndex { RecordIndex(status: isArchived ? "archived" : "active") }

    /// What has to be fixed before the product can be saved.
    public var problems: [Problem] {
        var found: [Problem] = []
        if label.name.allSatisfy(\.isWhitespace) { found.append(.nameMissing) }
        if label.strength?.values.allSatisfy(\.isPositive) == false { found.append(.strengthNotPositive) }
        if stock?.refillThreshold?.isNegative == true { found.append(.thresholdNegative) }
        for issue in label.panel?.issues ?? [] {
            switch issue {
            case .servingSizeMissing, .negativeAmount: found.append(.panel(issue))
            // Unclear lines may stay. What cannot be read counts as unknown, not as zero.
            case .notConvertible, .statementsDisagree, .repeatedNutrient, .mineralFormMissing: break
            }
        }
        return found
    }

    public enum Problem: Sendable, Hashable {
        case nameMissing, strengthNotPositive, thresholdNegative
        case panel(PanelIssue)
    }
}
